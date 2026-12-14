import Foundation
import CryptoKit
import Darwin

/// Content identity for precisely the tree selected for tar. Access/modification
/// times alone do not create a new restore point. Names, empty directories,
/// bytes, symlink targets, permissions, ownership, flags, ACLs and extended
/// attributes do, except macOS provenance bookkeeping. Inodes only reject an
/// unstable scan; replacing a file with identical bytes preserves its identity.
enum ArchiveContentIdentity {
    enum Failure: Error { case changed, unsupported, invalidState }
    struct Stamp: Equatable {
        let device: Int32, inode: UInt64, mode: UInt16, owner: UInt32, group: UInt32
        let size: Int64, links: UInt16, flags: UInt32
        let modifiedSeconds: Int64, modifiedNanos: Int64, changedSeconds: Int64, changedNanos: Int64
        init(_ info: stat) {
            device = info.st_dev; inode = UInt64(info.st_ino); mode = info.st_mode
            owner = info.st_uid; group = info.st_gid; size = info.st_size
            links = info.st_nlink; flags = info.st_flags
            modifiedSeconds = Int64(info.st_mtimespec.tv_sec); modifiedNanos = Int64(info.st_mtimespec.tv_nsec)
            changedSeconds = Int64(info.st_ctimespec.tv_sec); changedNanos = Int64(info.st_ctimespec.tv_nsec)
        }
    }
    struct ExtendedAttributeReader {
        /// Nil means the filesystem explicitly reports ENOTSUP, not an empty
        /// readable attribute list. Other failures must remain errors.
        let names: (URL) throws -> [Data]?
        let value: (URL, String) throws -> Data

        static let system = Self(names: { url in
            let count = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
            if count < 0 {
                let failure = errno
                if failure == ENOTSUP { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
            }
            guard count <= 16_777_216 else { throw Failure.unsupported }
            var names = [UInt8](repeating: 0, count: count)
            if count > 0 {
                guard listxattr(url.path, &names, names.count, XATTR_NOFOLLOW) == count else { throw Failure.changed }
            }
            return names.split(separator: 0).map { Data($0) }.sorted { $0.lexicographicallyPrecedes($1) }
        }, value: { url, key in
            let size = getxattr(url.path, key, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard size <= 16_777_216 else { throw Failure.unsupported }
            var value = Data(count: size)
            let actual = value.withUnsafeMutableBytes { getxattr(url.path, key, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
            guard actual == size else { throw Failure.changed }
            return value
        })
    }
    struct Snapshot {
        let sha256: String
        let entries: Int
        /// An unsupported metadata capability must not be mistaken for proof
        /// that an older archive still represents every current attribute.
        let metadataIsComplete: Bool
        fileprivate let observed: [(URL, Stamp)]
        fileprivate let selection: [String]?
        fileprivate let extendedAttributes: ExtendedAttributeReader
        /// Includes directory revisions, detecting new/deleted children and
        /// same-size edits even when an application restores the old mtime.
        func requireUnchanged(checkCancellation: () throws -> Void = {}) throws {
            for (url, expected) in observed {
                try checkCancellation()
                guard try ArchiveContentIdentity.stamp(url) == expected else { throw Failure.changed }
            }
        }
        /// Re-read bytes as well as stat revisions after tar. This also covers
        /// mounted filesystems whose timestamp precision is coarser than APFS.
        func requireSameContent(checkCancellation: () throws -> Void = {}) throws {
            try requireUnchanged(checkCancellation: checkCancellation)
            guard let root = observed.first?.0,
                  try ArchiveContentIdentity.capture(root: root, relativePaths: selection,
                    extendedAttributes: extendedAttributes,
                    checkCancellation: checkCancellation).sha256 == sha256 else { throw Failure.changed }
            try requireUnchanged(checkCancellation: checkCancellation)
        }
    }
    private struct State: Codable {
        let version: Int
        let context: String
        let content: String?
        let archive: String?
        let verifiedReceiptSHA256: String?
    }
    /// Validated while the archive input is still unchanged. The refresh may
    /// intentionally change that input before retention finishes; only the
    /// exact verified archive/receipt can be committed after the whole run.
    struct PreparedSuccess {
        fileprivate let root: URL
        fileprivate let archive: URL
        fileprivate let context: String
        fileprivate let content: String
        fileprivate let verifiedReceiptSHA256: String
        fileprivate let archiveProof: ArchiveIntegrity.Verification
        fileprivate let rootDevice: Int32
        fileprivate let rootInode: UInt64
        var verification: ArchiveIntegrity.Verification { archiveProof }
    }
    struct ReusedArchive {
        let archive: URL
        let verification: ArchiveIntegrity.Verification
    }
    private static let fm = FileManager.default
    static func key(_ context: String) -> String { hex(SHA256.hash(data: Data(context.utf8))) }
    /// Wrapper/public-key changes alter the credentials carried by a newly
    /// restorable archive, even when the selected file bytes are identical.
    static func protectionIdentity(_ envelope: ArchiveKeyEnvelope?) throws -> String {
        guard let envelope else { return "tar.gz/v1:plain" }
        try envelope.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return "elephanto/v2:" + hex(SHA256.hash(data: try encoder.encode(envelope)))
    }
    static func stateURL(root: URL, context: String) -> URL {
        root.appendingPathComponent(".elephanto-content-" + key(context) + ".json")
    }
    private static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
    private static func stamp(_ url: URL) throws -> Stamp {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return Stamp(info)
    }
    private static func field(_ data: Data, into hash: inout SHA256) {
        var size = UInt64(data.count).bigEndian
        withUnsafeBytes(of: &size) { hash.update(data: Data($0)) }
        hash.update(data: data)
    }
    private static func field(_ value: String, into hash: inout SHA256) { field(Data(value.utf8), into: &hash) }

    /// `relativePaths` comes from the same NUL-delimited, nonrecursive tar list
    /// used for Archive Only. Nil selects the complete destination safety tree.
    /// Every selected parent is required; paths cannot escape via an ancestor
    /// symlink, and a symbolic-link leaf is hashed without following it.
    static func capture(root: URL, relativePaths: [String]? = nil,
                        refreshedSelection: (() throws -> [String])? = nil,
                        extendedAttributes: ExtendedAttributeReader = .system,
                        checkCancellation: () throws -> Void = {}) throws -> Snapshot {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let rootBefore = try stamp(root)
        guard rootBefore.mode & S_IFMT == S_IFDIR else { throw Failure.unsupported }
        var observed: [(URL, Stamp)] = [(root, rootBefore)]
        var paths = [String]()
        if let relativePaths {
            guard Set(relativePaths).count == relativePaths.count, relativePaths.contains("") else { throw Failure.invalidState }
            paths = relativePaths
        } else {
            paths = [""]
            var enumerationError: Error?
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil,
                errorHandler: { _, error in enumerationError = error; return false }) else { throw Failure.unsupported }
            for case let url as URL in enumerator {
                try checkCancellation()
                let path = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path + "/" + url.lastPathComponent
                guard path.hasPrefix(root.path + "/") else { throw Failure.changed }
                paths.append(String(path.dropFirst(root.path.count + 1)))
            }
            if let enumerationError { throw enumerationError }
        }
        let selected = Set(paths)
        var hash = SHA256()
        var metadataIsComplete = true
        field("ElephantoArchiveContent/v1", into: &hash)
        // Tar stores the selected root's name as well as its children.
        field(root.lastPathComponent, into: &hash)
        for relative in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            try checkCancellation()
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard relative.isEmpty || (!relative.hasPrefix("/") && parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })) else { throw Failure.invalidState }
            var ancestor = ""
            for part in parts.dropLast() where !relative.isEmpty {
                ancestor += (ancestor.isEmpty ? "" : "/") + part
                guard selected.contains(ancestor), try stamp(root.appendingPathComponent(ancestor)).mode & S_IFMT == S_IFDIR else { throw Failure.changed }
            }
            let url = relative.isEmpty ? root : root.appendingPathComponent(relative)
            let before = try stamp(url)
            let kind = before.mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG || kind == S_IFLNK else { throw Failure.unsupported }
            field(relative, into: &hash)
            field("\(before.mode)|\(before.owner)|\(before.group)|\(before.flags)", into: &hash)
            if kind == S_IFREG {
                let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? input.close() }
                var opened = stat()
                guard fstat(descriptor, &opened) == 0, Stamp(opened) == before else { throw Failure.changed }
                var content = SHA256(), bytes: Int64 = 0
                while true {
                    try checkCancellation()
                    let chunk = try input.read(upToCount: 1_048_576) ?? Data()
                    if chunk.isEmpty { break }
                    content.update(data: chunk)
                    let next = bytes.addingReportingOverflow(Int64(chunk.count))
                    guard !next.overflow else { throw Failure.unsupported }; bytes = next.partialValue
                }
                guard fstat(descriptor, &opened) == 0, Stamp(opened) == before, bytes == before.size else { throw Failure.changed }
                field("\(bytes)", into: &hash); field(Data(content.finalize()), into: &hash)
            } else if kind == S_IFLNK {
                // POSIX readlink permits non-UTF8 targets; hash the actual bytes.
                var bytes = [UInt8](repeating: 0, count: max(4096, Int(before.size) + 1))
                let count = readlink(url.path, &bytes, bytes.count)
                guard count >= 0, count < bytes.count else { throw Failure.changed }
                field(Data(bytes.prefix(count)), into: &hash)
            }
            if try !appendMetadata(of: url, to: &hash, extendedAttributes: extendedAttributes,
                                   checkCancellation: checkCancellation) { metadataIsComplete = false }
            guard try stamp(url) == before else { throw Failure.changed }
            if !relative.isEmpty { observed.append((url, before)) }
        }
        let snapshot = Snapshot(sha256: hex(hash.finalize()), entries: paths.count,
            metadataIsComplete: metadataIsComplete, observed: observed, selection: relativePaths,
            extendedAttributes: extendedAttributes)
        if let relativePaths, let refreshedSelection {
            // The tar list may predate this scan. A new unexcluded child added
            // before rootBefore was captured would otherwise be invisible.
            let refreshed = try refreshedSelection()
            guard refreshed.count == relativePaths.count, Set(refreshed) == Set(relativePaths) else { throw Failure.changed }
        }
        try snapshot.requireUnchanged(checkCancellation: checkCancellation)
        return snapshot
    }

    private static func appendMetadata(of url: URL, to hash: inout SHA256,
                                       extendedAttributes: ExtendedAttributeReader,
                                       checkCancellation: () throws -> Void) throws -> Bool {
        try checkCancellation()
        let attributes = try extendedAttributes.names(url)
        // Preserve the old identity encoding for supported filesystems. An
        // explicit unsupported capability has its own tag and disables reuse,
        // while tar may still create and verify an ordinary archive.
        field(attributes == nil ? "xattrs-unsupported" : "xattrs", into: &hash)
        for name in attributes ?? [] {
            try checkCancellation()
            guard let key = String(data: name, encoding: .utf8) else { throw Failure.unsupported }
            // macOS can add/update this bookkeeping attribute without changing
            // the user's files. Keep it in tar's normal metadata handling, but
            // do not let it alone allocate another restore point. Every other
            // attribute, including Finder tags and resource forks, still counts.
            if key == "com.apple.provenance" { continue }
            let value = try extendedAttributes.value(url, key)
            field(name, into: &hash); field(value, into: &hash)
        }
        // ACLs are not necessarily included by listxattr on macOS.
        if let acl = acl_get_link_np(url.path, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var count = ssize_t()
            guard let text = acl_to_text(acl, &count), count >= 0 else { throw Failure.unsupported }
            defer { acl_free(text) }
            field(Data(bytes: text, count: count), into: &hash)
        } else {
            guard errno == ENOENT || errno == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            field(Data(), into: &hash)
        }
        return attributes != nil
    }

    private static func readPrivate(_ url: URL) throws -> Data {
        try ArchiveIntegrity.readOwnedMetadata(url, limit: 16_384)
    }

    private static func save(_ state: State, at url: URL) throws {
        // Atomic rename replaces only this state entry; it never follows an
        // existing symlink and does not rewrite any restore point or receipt.
        let parent = url.deletingLastPathComponent()
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        var bound = stat()
        guard fstat(directory, &bound) == 0 else { throw Failure.invalidState }
        let temporary = ".elephanto-content-" + UUID().uuidString + ".tmp"
        let descriptor = openat(directory, temporary, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close(); _ = unlinkat(directory, temporary, 0) }
        try file.write(contentsOf: JSONEncoder().encode(state)); try file.synchronize()
        var current = stat()
        guard lstat(parent.path, &current) == 0, current.st_dev == bound.st_dev, current.st_ino == bound.st_ino,
              current.st_mode & S_IFMT == S_IFDIR else { throw Failure.changed }
        guard renameat(directory, temporary, directory, url.lastPathComponent) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private static func matches(_ proof: ArchiveIntegrity.Verification, at archive: URL,
                                checkCancellation: () throws -> Void) throws -> Bool {
        try proof.validate(at: archive, checkCancellation: checkCancellation)
    }
    private static func verified(_ archive: URL, checkCancellation: () throws -> Void) throws -> ArchiveIntegrity.Verification? {
        var cancellation: Error?
        let verified = try? ArchiveIntegrity.verifiedArchiveCancellable(at: archive, checkCancellation: {
            do { try checkCancellation() } catch { cancellation = error; throw error }
        }, verifyLegacyPlain: { false })
        if let cancellation { throw cancellation }
        return verified
    }
    /// A failed/cancelled attempted archive must be retried, even if an older
    /// successful archive happens to have the same content.
    static func beginAttempt(root: URL, context: String) throws {
        guard root.standardizedFileURL.path == root.standardizedFileURL.resolvingSymlinksInPath().path else { throw Failure.invalidState }
        try save(State(version: 1, context: key(context), content: nil, archive: nil, verifiedReceiptSHA256: nil),
                 at: stateURL(root: root, context: context))
    }
    static func prepareSuccess(_ snapshot: Snapshot, archive: URL, root: URL, context: String,
                               expected: ArchiveIntegrity.Verification? = nil,
                               checkCancellation: () throws -> Void = {}) throws -> PreparedSuccess {
        try snapshot.requireUnchanged(checkCancellation: checkCancellation)
        guard root.standardizedFileURL.path == root.standardizedFileURL.resolvingSymlinksInPath().path else { throw Failure.invalidState }
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let archive = archive.standardizedFileURL.resolvingSymlinksInPath()
        let rootStamp = try stamp(root)
        guard archive.path.hasPrefix(root.path + "/"),
              let verified = try expected ?? verified(archive, checkCancellation: checkCancellation) else { throw Failure.invalidState }
        try checkCancellation()
        let receipt = try readPrivate(ArchiveIntegrity.receiptURL(for: archive))
        guard try matches(verified, at: archive, checkCancellation: checkCancellation), verified.receiptSHA256 == key(String(decoding: receipt, as: UTF8.self)) else { throw Failure.changed }
        try snapshot.requireUnchanged(checkCancellation: checkCancellation)
        return PreparedSuccess(root: root, archive: archive, context: context, content: snapshot.sha256,
            verifiedReceiptSHA256: key(String(decoding: receipt, as: UTF8.self)), archiveProof: verified,
            rootDevice: rootStamp.device, rootInode: rootStamp.inode)
    }
    /// Keep beginAttempt's on-disk pending marker until mirror and retention
    /// have both succeeded. A failed/cancelled run cannot become skippable just
    /// because its archive file was already complete.
    static func commit(_ prepared: PreparedSuccess, checkCancellation: () throws -> Void = {}) throws {
        try checkCancellation()
        guard prepared.root.path == prepared.root.resolvingSymlinksInPath().path else { throw Failure.invalidState }
        let rootStamp = try stamp(prepared.root)
        guard rootStamp.device == prepared.rootDevice, rootStamp.inode == prepared.rootInode,
              try matches(prepared.archiveProof, at: prepared.archive, checkCancellation: checkCancellation) else { throw Failure.changed }
        // Each read still requires stable metadata and the original checksum.
        // Benign metadata changes between prepare and commit do not change bytes.
        let receipt = try readPrivate(ArchiveIntegrity.receiptURL(for: prepared.archive))
        guard key(String(decoding: receipt, as: UTF8.self)) == prepared.verifiedReceiptSHA256,
              try matches(prepared.archiveProof, at: prepared.archive, checkCancellation: checkCancellation) else { throw Failure.changed }
        try checkCancellation()
        try save(State(version: 1, context: key(prepared.context), content: prepared.content,
                       archive: String(prepared.archive.path.dropFirst(prepared.root.path.count + 1)),
                       verifiedReceiptSHA256: prepared.verifiedReceiptSHA256),
                 at: stateURL(root: prepared.root, context: prepared.context))
    }
    private static func reuseCandidate(root: URL, context: String) -> (State, URL)? {
        guard root.standardizedFileURL.path == root.standardizedFileURL.resolvingSymlinksInPath().path else { return nil }
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        guard let data = try? readPrivate(stateURL(root: root, context: context)),
              let state = try? JSONDecoder().decode(State.self, from: data), state.version == 1,
              state.context == key(context), state.content != nil,
              let relative = state.archive, !relative.hasPrefix("/"),
              relative.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let receiptHash = state.verifiedReceiptSHA256 else { return nil }
        let archive = root.appendingPathComponent(relative)
        guard archive.standardizedFileURL.resolvingSymlinksInPath().path == archive.path,
              let receipt = try? readPrivate(ArchiveIntegrity.receiptURL(for: archive)),
              key(String(decoding: receipt, as: UTF8.self)) == receiptHash,
              ArchiveIntegrity.dataStamp(at: archive) != nil else { return nil }
        return (state, archive)
    }

    /// Metadata eligibility only: this never authorizes skipping or pruning.
    /// Without a completed candidate, check capacity before reading input bytes.
    static func hasReusableArchiveCandidate(root: URL, context: String) -> Bool {
        reuseCandidate(root: root, context: context) != nil
    }

    /// Missing/malformed state, missing/changed/redirected archive or receipt, and
    /// legacy archives without a creation-time receipt always require a run.
    static func canSkip(_ snapshot: Snapshot, root: URL, context: String,
                        checkCancellation: () throws -> Void = {}) throws -> Bool {
        try unchangedArchive(snapshot, root: root, context: context,
            checkCancellation: checkCancellation) != nil
    }

    /// Return the exact verified artifact so retention can protect it while
    /// expiring newly authenticated legacy history, without creating a duplicate.
    static func unchangedArchive(_ snapshot: Snapshot, root: URL, context: String,
                                 checkCancellation: () throws -> Void = {}) throws -> URL? {
        try unchangedVerifiedArchive(snapshot, root: root, context: context, checkCancellation: checkCancellation)?.archive
    }
    static func unchangedVerifiedArchive(_ snapshot: Snapshot, root: URL, context: String,
                                        checkCancellation: () throws -> Void = {}) throws -> ReusedArchive? {
        try checkCancellation()
        guard snapshot.metadataIsComplete,
              let (state, archive) = reuseCandidate(root: root, context: context),
              state.content == snapshot.sha256,
              let verified = try verified(archive, checkCancellation: checkCancellation) else { return nil }
        try checkCancellation()
        try snapshot.requireUnchanged(checkCancellation: checkCancellation)
        guard verified.receiptSHA256 == state.verifiedReceiptSHA256, try matches(verified, at: archive, checkCancellation: checkCancellation) else { return nil }
        return ReusedArchive(archive: archive, verification: verified)
    }
}
