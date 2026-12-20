import Foundation
import CryptoKit
import CommonCrypto
import Security
import Darwin

/// A requested QA capability must never fall through to the user's real Trash.
/// Normal production invocations do not request this capability and keep their
/// existing recoverable macOS Trash path.
enum ArchiveQATrashIsolation {
    static let rejectionMarker = "ElephantoQATrashIsolation.REJECT.v1"
    #if DEBUG
    static let capabilityMarker = "ElephantoQATrashIsolation.DEBUG.v1"
    #endif
    static var requested: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["ELEPHANTO_BACKGROUND_QA"] == "1"
            || environment["ELEPHANTO_QA_TRASH_ROOT"] != nil
            || environment["ELEPHANTO_QA_TRASH_TOKEN"] != nil
            || environment["ELEPHANTO_QA_TRASH_SENTINEL"] != nil
            || environment["ELEPHANTO_UI_TEST_HOME"] != nil
            || (Bundle.main.bundleIdentifier?.hasPrefix("com.harishchandu.elephanto.qa.") == true)
            || CommandLine.arguments.contains("--qa-trash-capabilities")
            || CommandLine.arguments.contains("--qa-trash-preflight")
    }
    static func enforceWorkerPreflight() {
        guard requested else { return }
        do {
            #if DEBUG
            try validateWorkerIdentity()
            if CommandLine.arguments.contains("--qa-trash-capabilities") {
                let base = try trustedTemporary()
                try report(["capability": capabilityMarker, "debug": true,
                    "foundationTemporaryDirectory": base.physical,
                    "foundationTemporaryDirectoryRaw": base.raw,
                    "foundationTemporaryDirectoryIdentity": ["device": String(base.device), "inode": String(base.inode)],
                    "workerBundleIdentifier": Bundle.main.bundleIdentifier ?? ""])
                exit(0)
            }
            let context = try validatedContext()
            if CommandLine.arguments.contains("--qa-trash-preflight") {
                guard let path = ProcessInfo.processInfo.environment["ELEPHANTO_QA_TRASH_SENTINEL"],
                      URL(fileURLWithPath: path).deletingLastPathComponent().path == context.homePath,
                      URL(fileURLWithPath: path).lastPathComponent == ".qa-trash-sentinel-" + context.token,
                      try readPrivate(URL(fileURLWithPath: path)) == Data(context.token.utf8) else {
                    throw ArchiveSecurityError.unsafeOwnership
                }
                let source = URL(fileURLWithPath: path)
                let moved = try ArchiveIntegrity.moveUserItemToTrash(source)
                try report(["capability": capabilityMarker, "debug": true,
                    "home": context.homePath, "source": source.path, "moved": moved.path,
                    "sentinelSHA256": SHA256.hash(data: Data(context.token.utf8)).map { String(format: "%02x", $0) }.joined()])
                exit(0)
            }
            try validateInvocationPaths(context: context)
            guard try readPrivate(context.home.appendingPathComponent(".qa-trash-ready")) == Data(context.token.utf8) else {
                throw ArchiveSecurityError.unsafeOwnership
            }
            #else
            throw ArchiveSecurityError.unsafeOwnership
            #endif
        } catch {
            FileHandle.standardError.write(Data((rejectionMarker + ": requested QA Trash isolation is unavailable or invalid; no backup work was dispatched.\n").utf8))
            exit(78)
        }
    }

    /// Recheck resolved paths where the worker writes. Discovery and capacity
    /// checks may run long after the initial invocation was admitted.
    static func validateWorkerWritePaths(_ urls: URL...) throws {
        guard requested else { return }
        #if DEBUG
        let context = try validatedContext()
        for url in urls {
            guard url.isFileURL else { throw ArchiveSecurityError.unsafeOwnership }
            try validateOwnedPath(try generatedPhysicalPath(url.path, context: context), context: context)
        }
        #else
        throw ArchiveSecurityError.unsafeOwnership
        #endif
    }

    static func validateWorkerConfiguration(_ config: BackupConfig) throws {
        guard requested else { return }
        #if DEBUG
        try validateConfigurationPaths(config, context: validatedContext())
        #else
        throw ArchiveSecurityError.unsafeOwnership
        #endif
    }

    static func validateWorkerJob(_ job: ManagedScheduleJob) throws {
        guard requested else { return }
        #if DEBUG
        let context = try validatedContext()
        try validateInvocationPaths(context: context, environment: [:], arguments: job.arguments)
        try validateOwnedPath(job.outputURL.path, context: context)
        try validateOwnedPath(job.errorURL.path, context: context)
        #else
        throw ArchiveSecurityError.unsafeOwnership
        #endif
    }

    #if DEBUG
    struct Context {
        let rootPath: String; let homePath: String; let token: String
        var root: URL { URL(fileURLWithPath: rootPath) }
        var home: URL { URL(fileURLWithPath: homePath) }
    }
    private static func physicalPath(_ path: String) throws -> String {
        guard let pointer = realpath(path, nil) else { throw ArchiveSecurityError.unsafeOwnership }
        defer { free(pointer) }
        return String(cString: pointer)
    }
    private static func trustedTemporary() throws -> (raw: String, physical: String, device: dev_t, inode: ino_t) {
        let raw = NSTemporaryDirectory(), physical = try physicalPath(raw)
        var rawInfo = stat(), physicalInfo = stat()
        guard stat(raw, &rawInfo) == 0, stat(physical, &physicalInfo) == 0,
              rawInfo.st_dev == physicalInfo.st_dev, rawInfo.st_ino == physicalInfo.st_ino,
              physicalInfo.st_uid == geteuid(), physicalInfo.st_mode & S_IFMT == S_IFDIR else {
            throw ArchiveSecurityError.unsafeOwnership
        }
        return (raw, physical, physicalInfo.st_dev, physicalInfo.st_ino)
    }
    private static func validateWorkerIdentity() throws {
        guard let identifier = Bundle.main.bundleIdentifier,
              identifier.hasPrefix("com.harishchandu.elephanto.qa."),
              identifier.hasSuffix(".worker.debug") else { throw ArchiveSecurityError.unsafeOwnership }
    }
    static func validatedContext() throws -> Context {
        try validateWorkerIdentity()
        let environment = ProcessInfo.processInfo.environment
        guard let rootPath = environment["ELEPHANTO_QA_TRASH_ROOT"],
              let homePath = environment["ELEPHANTO_UI_TEST_HOME"],
              let token = environment["ELEPHANTO_QA_TRASH_TOKEN"], UUID(uuidString: token) != nil,
              rootPath.hasPrefix("/"), homePath.hasPrefix("/"),
              !rootPath.contains("\0"), !homePath.contains("\0") else { throw ArchiveSecurityError.unsafeOwnership }
        let base = try trustedTemporary()
        guard rootPath == (try physicalPath(rootPath)),
              (rootPath as NSString).deletingLastPathComponent == base.physical,
              (rootPath as NSString).lastPathComponent == "ElephantoWorkerQA-" + token,
              homePath.hasPrefix(rootPath + "/"), homePath == (try physicalPath(homePath)) else {
            throw ArchiveSecurityError.unsafeOwnership
        }
        try validateDirectories(from: rootPath, through: homePath)
        guard try readPrivate(URL(fileURLWithPath: rootPath).appendingPathComponent(".elephanto-qa-trash-owner")) == Data(token.utf8) else {
            throw ArchiveSecurityError.unsafeOwnership
        }
        return Context(rootPath: rootPath, homePath: homePath, token: token)
    }
    static func validateOwnedPath(_ path: String, context: Context) throws {
        let prefix = context.rootPath + "/"
        guard path.hasPrefix(prefix), !path.contains("\0") else { throw ArchiveSecurityError.unsafeOwnership }
        let components = path.dropFirst(prefix.count).split(separator: "/")
        guard !components.isEmpty, !components.contains("."), !components.contains("..") else {
            throw ArchiveSecurityError.unsafeOwnership
        }
        // Future output leaves may not exist. Stop before following a link in
        // any existing parent, and keep other users from replacing components.
        var current = context.rootPath
        for (index, component) in components.enumerated() {
            current += "/" + component
            var info = stat()
            if lstat(current, &info) == 0 {
                let kind = info.st_mode & S_IFMT
                guard info.st_uid == geteuid(),
                      kind == S_IFDIR && info.st_mode & 0o022 == 0
                        || index == components.count - 1 && kind == S_IFREG && info.st_nlink == 1 else {
                    throw ArchiveSecurityError.unsafeOwnership
                }
            } else if errno != ENOENT { throw ArchiveSecurityError.unsafeOwnership }
        }
    }

    /// Foundation may shorten its internally generated archive URLs to /var.
    /// Admit only that verified system alias, never resolve fixture symlinks or
    /// relax the physical config/environment/owner-token admission boundary.
    private static func generatedPhysicalPath(_ path: String, context: Context) throws -> String {
        guard !path.contains("\0"),
              !path.split(separator: "/").contains("."), !path.split(separator: "/").contains("..") else {
            throw ArchiveSecurityError.unsafeOwnership
        }
        guard path.hasPrefix("/var/") else { return path }
        var link = stat(), alias = stat(), physical = stat()
        guard context.rootPath.hasPrefix("/private/var/"),
              lstat("/var", &link) == 0, link.st_uid == 0, link.st_mode & S_IFMT == S_IFLNK,
              try physicalPath("/var") == "/private/var",
              stat("/var", &alias) == 0, lstat("/private/var", &physical) == 0,
              physical.st_uid == 0, physical.st_mode & S_IFMT == S_IFDIR,
              alias.st_dev == physical.st_dev, alias.st_ino == physical.st_ino else {
            throw ArchiveSecurityError.unsafeOwnership
        }
        let mapped = "/private" + path
        guard mapped.hasPrefix(context.rootPath + "/") else { throw ArchiveSecurityError.unsafeOwnership }
        return mapped
    }

    static func validateConfigurationPaths(_ config: BackupConfig, context: Context) throws {
        var paths = [config.source, config.target]
        paths += [config.secondaryTarget, config.archiveStorageFolder].compactMap { $0 }.filter { !$0.isEmpty }
        if let folders = config.archiveStorageFolders { paths.append(contentsOf: folders.values) }
        for (destination, lineage) in config.archiveDestinations ?? [:] {
            paths.append(destination)
            if let writeRoot = lineage.writeRoot { paths.append(writeRoot) }
            paths += lineage.locations.map(\.root)
            paths += (lineage.retiredLocations ?? []).map(\.root)
        }
        for path in paths { try validateOwnedPath(path, context: context) }
    }

    static func validateInvocationPaths(context: Context,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = Array(CommandLine.arguments.dropFirst())) throws {
        func value(after option: String) -> String? {
            guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        let environmentPaths = ["ELEPHANTO_CONFIG_PATH", "ELEPHANTO_TRANSFER_CONFIG_PATH", "ELEPHANTO_LEGACY_CONFIG_PATH",
            "ELEPHANTO_LOCK_DIRECTORY", "ELEPHANTO_EXCLUSIONS_PATH", "ELEPHANTO_DIAGNOSTIC_LOG_DIRECTORY",
            "ELEPHANTO_GLOBAL_CONTROL_PATH", "ELEPHANTO_RUNTIME_CONTROL_PATH", "ELEPHANTO_ACTIVITY_LOG_PATH",
            "ELEPHANTO_MANUAL_CANCEL_PATH"]
        for key in environmentPaths {
            if let path = environment[key] { try validateOwnedPath(path, context: context) }
        }
        let pathOptions: Set<String> = ["--config", "--exclusions", "--activity-log", "--permission-activity-log",
            "--archive-settings", "--sync-result-file", "--manual-cancel-file", "--manual-progress-file",
            "--diagnostic-log-directory", "--scheduler-root", "--legacy-agents", "--runtime-control",
            "--guarded-transfer", "--managed-result"]
        for index in arguments.indices where pathOptions.contains(arguments[index]) {
            guard arguments.indices.contains(index + 1) else { throw ArchiveSecurityError.unsafeOwnership }
            try validateOwnedPath(arguments[index + 1], context: context)
        }
        let scheduler = arguments.contains("--manage-schedules")
        let guardedTransfer = arguments.contains("--guarded-transfer")
        let ordinaryConfigPath = environment["ELEPHANTO_CONFIG_PATH"] ?? value(after: "--config")
        let transferConfigPath = environment["ELEPHANTO_TRANSFER_CONFIG_PATH"] ?? environment["ELEPHANTO_CONFIG_PATH"]
        if scheduler {
            guard value(after: "--scheduler-root") != nil, value(after: "--legacy-agents") != nil else {
                throw ArchiveSecurityError.unsafeOwnership
            }
        } else {
            guard let configPath = guardedTransfer ? transferConfigPath : ordinaryConfigPath else {
                throw ArchiveSecurityError.unsafeOwnership
            }
            try validateOwnedPath(configPath, context: context)
            try validateDirectories(from: context.rootPath, through: (configPath as NSString).deletingLastPathComponent)
            let fd = open(configPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw ArchiveSecurityError.unsafeOwnership }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
                  info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= 1_048_576 else {
                throw ArchiveSecurityError.unsafeOwnership
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let data = try handle.read(upToCount: 1_048_577), data.count == Int(info.st_size) else {
                throw ArchiveSecurityError.unsafeOwnership
            }
            try validateConfigurationPaths(JSONDecoder().decode(BackupConfig.self, from: data), context: context)
        }
    }

    static func validatePayload(_ url: URL, context: Context) throws {
        let path = try generatedPhysicalPath(url.path, context: context)
        guard path.hasPrefix(context.rootPath + "/") else {
            throw ArchiveSecurityError.unsafeOwnership
        }
        try validateDirectories(from: context.rootPath, through: (path as NSString).deletingLastPathComponent)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == geteuid(),
              [mode_t(S_IFREG), mode_t(S_IFDIR), mode_t(S_IFLNK)].contains(info.st_mode & S_IFMT) else {
            throw ArchiveSecurityError.unsafeOwnership
        }
    }
    private static func validateDirectories(from root: String, through leaf: String) throws {
        guard leaf == root || leaf.hasPrefix(root + "/") else { throw ArchiveSecurityError.unsafeOwnership }
        var current = leaf
        while true {
            var info = stat()
            guard lstat(current, &info) == 0, info.st_uid == geteuid(),
                  info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o022 == 0 else {
                throw ArchiveSecurityError.unsafeOwnership
            }
            if current == root {
                guard info.st_mode & 0o777 == 0o700 else { throw ArchiveSecurityError.unsafeOwnership }
                return
            }
            current = (current as NSString).deletingLastPathComponent
        }
    }
    private static func readPrivate(_ file: URL) throws -> Data {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw ArchiveSecurityError.unsafeOwnership }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              info.st_size > 0, info.st_size <= 128 else { throw ArchiveSecurityError.unsafeOwnership }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        let bytes = try handle.read(upToCount: 129) ?? Data()
        guard bytes.count == Int(info.st_size) else { throw ArchiveSecurityError.unsafeOwnership }
        return bytes
    }
    private static func report(_ value: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]); data.append(10)
        FileHandle.standardOutput.write(data)
    }
    #endif
}

/// Setup and replacement enforce the full policy. Verification fields use
/// the length bounds alone so earlier passwords need no special character.
enum NewPasswordPolicy {
    static let minimumCharacters = 8
    static let maximumCharacters = 32
    static let lengthDescription = "\(minimumCharacters)–\(maximumCharacters) characters"
    static let maximumUTF8Bytes = 4096
    static let specialCharacterGuidance = "Include a punctuation mark or symbol, such as !, @, # or $."
    private static let specialCharacters = CharacterSet.punctuationCharacters.union(.symbols)

    static func inputLimitError(_ password: String) -> ArchiveSecurityError? {
        // Bound work before counting grapheme clusters: one character may contain
        // arbitrarily many combining scalars. Never truncate the accepted value.
        if password.utf8.prefix(maximumUTF8Bytes + 1).count > maximumUTF8Bytes {
            return .oversizedPasswordText
        }
        if password.count > maximumCharacters { return .longPassword }
        return nil
    }
    private static func lengthError(_ password: String) -> ArchiveSecurityError? {
        if let error = inputLimitError(password) { return error }
        return password.count < minimumCharacters ? .shortPassword : nil
    }
    static func hasValidLength(_ password: String) -> Bool { lengthError(password) == nil }
    static func hasSpecialCharacter(_ password: String) -> Bool {
        password.unicodeScalars.contains { specialCharacters.contains($0) }
    }
    static func validationError(_ password: String) -> ArchiveSecurityError? {
        if let error = lengthError(password) { return error }
        return hasSpecialCharacter(password) ? nil : .missingSpecialCharacter
    }
    static func isValid(_ password: String) -> Bool { validationError(password) == nil }
    static func validate(_ password: String) throws {
        if let error = validationError(password) { throw error }
    }
}

/// Formatting spaces and hyphens do not consume recovery-key positions.
enum RecoveryKeyInputPolicy {
    static let maximumDigits = 64
    static let lengthDescription = "\(maximumDigits) hex digits"

    static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace || character == "-"
    }

    /// Use the same format check for button eligibility and actual verification.
    static func normalizedHex(_ text: String) -> String? {
        let hex = text.filter { !isSeparator($0) }
        guard hex.utf8.count == maximumDigits,
              hex.utf8.allSatisfy({ (0x30...0x39).contains($0)
                  || (0x41...0x46).contains($0) || (0x61...0x66).contains($0) })
        else { return nil }
        return hex
    }

    static func inputLimitError(_ text: String) -> ArchiveSecurityError? {
        var positions = 0
        for character in text where !isSeparator(character) {
            positions += 1
            if positions > maximumDigits { return .longRecoveryKey }
        }
        return nil
    }
}

/// Portable key wrapping; passwords and unwrapped keys never enter plan JSON or logs.
struct ArchiveKeyEnvelope: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let salt: Data
    let rounds: UInt32
    let passwordKey: Data
    let recoveryKey: Data
    let keyCheck: Data
    // Nil preserves compatibility with archives created with one recovery key.
    var additionalRecoveryKeys: [Data]? = nil
    // Public archive metadata, available before unlocking. Never store the password here.
    var passwordHint: String? = nil
    // Encryption-only material: unattended workers never need the private key.
    var encryptionPublicKey: Data? = nil
    var recoveryKeyCount: Int { 1 + (additionalRecoveryKeys?.count ?? 0) }

    func validate() throws {
        guard (passwordHint?.count ?? 0) <= 160, UUID(uuidString: id) != nil, salt.count == 16,
              (600_000...2_000_000).contains(rounds), passwordKey.count == 60,
              recoveryKey.count == 60, keyCheck.count == 28,
              (additionalRecoveryKeys?.count ?? 0) <= 4,
              (additionalRecoveryKeys ?? []).allSatisfy({ $0.count == 60 }),
              encryptionPublicKey == nil || encryptionPublicKey?.count == 32
        else { throw ArchiveSecurityError.invalidArchive }
    }
    static func create(password: String, hint: String? = nil) throws -> (envelope: Self, key: Data, recovery: String, recoveries: [String]) {
        try NewPasswordPolicy.validate(password)
        let hint = try normalizedHint(hint, password: password)
        let id = UUID().uuidString
        let key = try ArchiveCrypto.random(32)
        let salt = try ArchiveCrypto.random(16)
        let wrapping = try ArchiveCrypto.passwordKey(password, salt: salt, rounds: 600_000)
        let passwordBox = try AES.GCM.seal(key, using: wrapping,
            authenticating: Data((id + ":password").utf8)).combined!
        var recoveryBoxes: [Data] = []
        var recoveries: [String] = []
        for index in 0..<5 {
            let recovery = try ArchiveCrypto.random(32)
            let context = id + (index == 0 ? ":recovery" : ":recovery:\(index)")
            recoveryBoxes.append(try AES.GCM.seal(key, using: SymmetricKey(data: recovery),
                authenticating: Data(context.utf8)).combined!)
            let hex = recovery.map { String(format: "%02X", $0) }.joined()
            let groups = stride(from: 0, to: hex.count, by: 4).map { offset -> String in
                let start = hex.index(hex.startIndex, offsetBy: offset)
                return String(hex[start..<hex.index(start, offsetBy: 4)])
            }
            recoveries.append(groups.joined(separator: "-"))
        }
        let envelope = Self(id: id, salt: salt, rounds: 600_000,
            passwordKey: passwordBox, recoveryKey: recoveryBoxes[0],
            keyCheck: try AES.GCM.seal(Data(), using: SymmetricKey(data: key),
                authenticating: Data((id + ":key-check").utf8)).combined!,
            additionalRecoveryKeys: Array(recoveryBoxes.dropFirst()), passwordHint: hint,
            encryptionPublicKey: try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: key).publicKey.rawRepresentation)
        return (envelope, key, recoveries[0], recoveries)
    }
    /// Rewrap the existing master key. Keep its identity and recovery key so
    /// installed plans and earlier archives continue to use the same key.
    /// Earlier archive headers retain their original password wrapper.
    func replacingPassword(with password: String, key: Data, hint: String? = nil) throws -> Self {
        try NewPasswordPolicy.validate(password)
        let hint = try Self.normalizedHint(hint, password: password)
        try validateKey(key)
        let newSalt = try ArchiveCrypto.random(16)
        let wrapping = try ArchiveCrypto.passwordKey(password, salt: newSalt, rounds: rounds)
        let wrapped = try AES.GCM.seal(key, using: wrapping,
            authenticating: Data((id + ":password").utf8)).combined!
        return Self(id: id, salt: newSalt, rounds: rounds, passwordKey: wrapped,
                    recoveryKey: recoveryKey, keyCheck: keyCheck,
                    additionalRecoveryKeys: additionalRecoveryKeys, passwordHint: hint,
                    encryptionPublicKey: try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: key).publicKey.rawRepresentation)
    }
    static func normalizedHint(_ hint: String?, password: String) throws -> String? {
        let value = (hint ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !value.isEmpty else { return nil }
        guard value.count <= 160,
              value.range(of: password, options: [.caseInsensitive, .diacriticInsensitive]) == nil else {
            throw ArchiveSecurityError.invalidHint
        }
        return value
    }

    func validateKey(_ key: Data) throws {
        try validate()
        guard key.count == 32 else { throw ArchiveSecurityError.locked }
        do {
            let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: keyCheck),
                using: SymmetricKey(data: key), authenticating: Data((id + ":key-check").utf8))
            guard plain.isEmpty else { throw ArchiveSecurityError.locked }
            if let encryptionPublicKey {
                guard try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: key).publicKey.rawRepresentation == encryptionPublicKey
                else { throw ArchiveSecurityError.locked }
            }
        } catch { throw ArchiveSecurityError.locked }
    }
    func enablingAutomaticProtection(key: Data) throws -> Self {
        try validateKey(key)
        var next = self
        next.encryptionPublicKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: key).publicKey.rawRepresentation
        return next
    }
    func unlock(_ credential: String, recovery: Bool) throws -> Data {
        try validate()
        do {
            let wrapping: SymmetricKey
            if recovery {
                guard let text = RecoveryKeyInputPolicy.normalizedHex(credential) else {
                    throw ArchiveSecurityError.wrongCredential
                }
                var bytes = Data()
                for offset in stride(from: 0, to: RecoveryKeyInputPolicy.maximumDigits, by: 2) {
                    let start = text.index(text.startIndex, offsetBy: offset)
                    guard let byte = UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16) else {
                        throw ArchiveSecurityError.wrongCredential
                    }
                    bytes.append(byte)
                }
                wrapping = SymmetricKey(data: bytes)
            } else { wrapping = try ArchiveCrypto.passwordKey(credential, salt: salt, rounds: rounds) }
            if recovery {
                for (index, box) in ([recoveryKey] + (additionalRecoveryKeys ?? [])).enumerated() {
                    let context = id + (index == 0 ? ":recovery" : ":recovery:\(index)")
                    if let data = try? AES.GCM.open(AES.GCM.SealedBox(combined: box),
                        using: wrapping, authenticating: Data(context.utf8)),
                       (try? validateKey(data)) != nil { return data }
                }
                throw ArchiveSecurityError.wrongCredential
            }
            let data = try AES.GCM.open(AES.GCM.SealedBox(combined: passwordKey),
                using: wrapping, authenticating: Data((id + ":password").utf8))
            guard data.count == 32 else { throw ArchiveSecurityError.wrongCredential }
            try validateKey(data)
            return data
        } catch { throw ArchiveSecurityError.wrongCredential }
    }
}

enum ArchiveSecurityError: LocalizedError {
    case shortPassword, longPassword, oversizedPasswordText, missingSpecialCharacter, longRecoveryKey
    case invalidHint, wrongCredential, locked, protectionSetupRequired, invalidArchive, unsafeOwnership, keychain(OSStatus), cancelled
    var needsUnlock: Bool {
        switch self { case .locked, .keychain: return true; default: return false }
    }
    var errorDescription: String? {
        switch self {
        case .invalidHint: return "Use a hint of up to 160 characters without including your archive password."
        case .shortPassword: return "Use at least \(NewPasswordPolicy.minimumCharacters) characters."
        case .longPassword: return "Password is too long. Use \(NewPasswordPolicy.lengthDescription)."
        case .oversizedPasswordText: return "Password is too large. Use a shorter password."
        case .missingSpecialCharacter: return NewPasswordPolicy.specialCharacterGuidance
        case .longRecoveryKey: return "Recovery key is too long. Use \(RecoveryKeyInputPolicy.lengthDescription)."
        case .wrongCredential: return "The password or recovery key is incorrect."
        case .locked: return "This archive is locked. Enter its password or a recovery key to access its contents."
        case .protectionSetupRequired: return "Update Archive Protection in Preferences once with your existing password or a recovery key. Future encrypted archives will then be created automatically."
        case .unsafeOwnership: return "Archive ownership or hard-link identity could not be verified. Existing archives were kept. Review the archive location before choosing Retry archive."
        case .invalidArchive: return "The encrypted archive is incomplete, damaged, or unsupported. No files were restored."
        case .keychain(let status):
            let reason = status == errSecUserCanceled ? "The legacy Keychain request was cancelled." : "The saved legacy archive key is unavailable in macOS Keychain."
            return reason + " Update Archive Protection in Preferences using your existing password or a recovery key. (Keychain \(status))"
        case .cancelled: return "Archive operation cancelled."
        }
    }
}

struct ArchiveSecuritySettings: Codable {
    var currentKeyID: String?
    var envelopes: [ArchiveKeyEnvelope] = []
    static func read(at url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let input = try ArchiveCrypto.openRegularFile(url)
        defer { try? input.close() }
        let data = try input.read(upToCount: 1024 * 1024 + 1) ?? Data()
        guard data.count <= 1024 * 1024 else { throw ArchiveSecurityError.invalidArchive }
        let settings = try JSONDecoder().decode(Self.self, from: data)
        guard Set(settings.envelopes.map(\.id)).count == settings.envelopes.count,
              settings.currentKeyID == nil || settings.envelopes.contains(where: { $0.id == settings.currentKeyID })
        else { throw ArchiveSecurityError.invalidArchive }
        for envelope in settings.envelopes { try envelope.validate() }
        return settings
    }
    func save(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func envelope(id: String) throws -> ArchiveKeyEnvelope {
        guard let value = envelopes.first(where: { $0.id == id }) else { throw ArchiveSecurityError.locked }
        try value.validate()
        return value
    }
}

/// macOS file-based Keychain ACL explicitly includes the bundled worker. Background reads never prompt.
enum ArchiveKeychain {
    fileprivate struct SessionIdentity: Hashable, Sendable {
        let id: String
        let namespace: String
    }

    fileprivate struct SessionAuthorization: Equatable, Sendable {
        let identity: SessionIdentity
        let generation: UUID
    }

    fileprivate struct SessionCredential {
        let key: Data
        let generation = UUID()
    }

    private static let lock = NSLock()
    private static let keychainLock = NSLock()
    private static var sessionKeys: [SessionIdentity: SessionCredential] = [:]
    static func namespace(support: URL) -> String {
        "com.harishchandu.elephanto.archive." + SHA256.hash(data: Data(support.standardizedFileURL.path.utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
    }
    private static func query(id: String, namespace: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: namespace, kSecAttrAccount: id]
    }
    static func sessionKey(id: String, namespace: String) throws -> Data {
        try sessionCredential(for: SessionIdentity(id: id, namespace: namespace)).key
    }
    fileprivate static func sessionCredential(for identity: SessionIdentity) throws -> SessionCredential {
        lock.lock(); defer { lock.unlock() }
        guard let credential = sessionKeys[identity] else { throw ArchiveSecurityError.locked }
        return credential
    }
    fileprivate static func isCurrent(_ authorization: SessionAuthorization) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sessionKeys[authorization.identity]?.generation == authorization.generation
    }
    static func hasSessionCredentials(namespace: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sessionKeys.keys.contains { $0.namespace == namespace }
    }
    static func rememberSession(_ key: Data, id: String, namespace: String) {
        lock.lock(); defer { lock.unlock() }
        sessionKeys[SessionIdentity(id: id, namespace: namespace)] = SessionCredential(key: key)
    }
    static func clearSession(id: String, namespace: String) {
        lock.lock(); defer { lock.unlock() }
        sessionKeys.removeValue(forKey: SessionIdentity(id: id, namespace: namespace))
    }
    static func load(id: String, namespace: String, session: Bool = true) throws -> Data {
        if session {
            lock.lock(); let cached = sessionKeys[SessionIdentity(id: id, namespace: namespace)]?.key; lock.unlock()
            if let cached { return cached }
        }
        keychainLock.lock(); defer { keychainLock.unlock() }
        var blocked: Error?
        for account in try approvedAccounts(id: id, namespace: namespace) + [id] {
            do {
                if let key = try read(account: account, namespace: namespace), key.count == 32 { return key }
            } catch { blocked = error }
        }
        throw blocked ?? ArchiveSecurityError.locked
    }
    private static func read(account: String, namespace: String) throws -> Data? {
        var request = query(id: account, namespace: namespace)
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var result: Unmanaged<CFTypeRef>?
        let status = ElephantoArchiveCopyKey(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ArchiveSecurityError.keychain(status) }
        guard let key = result?.takeRetainedValue() as? Data else { throw ArchiveSecurityError.invalidArchive }
        return key
    }
    private static func approvedAccounts(id: String, namespace: String) throws -> [String] {
        // Attributes identify this envelope's entries without decrypting any key.
        let request: [CFString: Any] = [kSecClass: kSecClassGenericPassword,
            kSecAttrService: namespace, kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]
        var result: Unmanaged<CFTypeRef>?
        let status = ElephantoArchiveCopyKey(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw ArchiveSecurityError.keychain(status) }
        let items = result?.takeRetainedValue() as? [[CFString: Any]] ?? []
        return items.compactMap { $0[kSecAttrAccount] as? String }
            .filter { $0.hasPrefix(id + ":approved:") }.sorted()
    }
    static func approvedAccount(id: String, trustedPaths: [String]) throws -> String {
        var identifier: Unmanaged<CFString>?
        let status = ElephantoArchiveCopyTrustIdentifier(trustedPaths as CFArray, &identifier)
        guard status == errSecSuccess, let identifier = identifier?.takeRetainedValue() else {
            throw ArchiveSecurityError.keychain(status)
        }
        let digest = SHA256.hash(data: Data((identifier as String).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return id + ":approved:" + digest
    }
    /// Called only after the envelope verifies the archive password/recovery key.
    /// Reauthorization creates/reuses an entry trusted by the current app AND worker.
    static func save(_ key: Data, id: String, namespace: String, trustedPaths: [String],
                     reauthorize: Bool = false) throws {
        guard key.count == 32 else { throw ArchiveSecurityError.invalidArchive }
        keychainLock.lock(); defer { keychainLock.unlock() }
        func createAccess() throws -> SecAccess {
            var access: Unmanaged<SecAccess>?
            let status = ElephantoArchiveCreateAccess(trustedPaths as CFArray, &access)
            guard status == errSecSuccess, let access = access?.takeRetainedValue() else {
                throw ArchiveSecurityError.keychain(status)
            }
            return access
        }
        let account = reauthorize ? try approvedAccount(id: id, trustedPaths: trustedPaths) : id
        func insert(_ account: String) throws {
            var item = query(id: account, namespace: namespace)
            item[kSecValueData] = key
            item[kSecAttrAccess] = try createAccess()
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw ArchiveSecurityError.keychain(status) }
        }
        try persistVerifiedKey(key, reauthorize: reauthorize,
            read: { try read(account: id, namespace: namespace) },
            insert: { try insert(id) },
            readApproved: { try read(account: account, namespace: namespace) },
            approve: { try insert(account) })
        rememberSession(key, id: id, namespace: namespace)
    }

    static func persistVerifiedKey(_ key: Data, reauthorize: Bool,
        read: () throws -> Data?, insert: () throws -> Void,
        readApproved: () throws -> Data?, approve: () throws -> Void) throws {
        guard key.count == 32 else { throw ArchiveSecurityError.invalidArchive }
        var saved: Data?
        do { saved = try read() }
        catch ArchiveSecurityError.keychain(let status) where reauthorize &&
            (status == errSecInteractionNotAllowed || status == errSecAuthFailed) {
            // Only verified foreground credentials may create current-build
            // access. Never modify/delete an older build's blocked key or ACL.
        }
        if let saved, saved != key { throw ArchiveSecurityError.invalidArchive }
        if reauthorize {
            if let approved = try readApproved() {
                guard approved == key else { throw ArchiveSecurityError.invalidArchive }
            } else { try approve() }
            guard try readApproved() == key else { throw ArchiveSecurityError.locked }
        } else {
            if saved == nil { try insert() }
            guard try read() == key else { throw ArchiveSecurityError.locked }
        }
    }
    static func forget(id: String, namespace: String) throws {
        keychainLock.lock(); defer { keychainLock.unlock() }
        // Explicit Lock removes every approved generation as well as the
        // legacy entry; a stale copy must not keep a worker unlocked.
        for account in try approvedAccounts(id: id, namespace: namespace) + [id] {
            let status = ElephantoArchiveDeleteKey(query(id: account, namespace: namespace) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ArchiveSecurityError.keychain(status) }
        }
        clearSession(id: id, namespace: namespace)
    }
}

/// Version 1: bounded header, independently authenticated 1 MiB frames, authenticated terminal frame.
/// Per-archive HKDF key and monotonically numbered nonces prevent nonce reuse and frame reordering.
/// Header hash, counter, length and terminal flag are authenticated with every frame.
enum ArchiveCrypto {
    static let magic = Data("ELPHENC1".utf8)
    static let chunkSize = 1024 * 1024
    struct Header: Codable {
        let version: Int
        let envelope: ArchiveKeyEnvelope
        let archiveSalt: Data
        let noncePrefix: Data
        let chunkBytes: Int
        var ephemeralPublicKey: Data? = nil
    }
    static func random(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw ArchiveSecurityError.invalidArchive
        }
        return Data(bytes)
    }
    static func passwordKey(_ password: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        let bytes = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self), bytes.count,
                    saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &derived, derived.count)
            }
        }
        guard status == kCCSuccess else { throw ArchiveSecurityError.invalidArchive }
        return SymmetricKey(data: derived)
    }
    static func openRegularFile(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor); throw ArchiveSecurityError.invalidArchive
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
    /// Recovery material is private from creation, and an existing file is never replaced.
    static func exportRecovery(_ data: Data, to url: URL) throws {
        let descriptor = open(url.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.seek(toOffset: 0)
        guard try handle.readToEnd() == data else { throw ArchiveSecurityError.invalidArchive }
    }
    static func isEncrypted(_ url: URL) -> Bool { url.pathExtension.lowercased() == "elephanto" }
    static func isArchive(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix("Elephanto_") &&
            (url.lastPathComponent.hasSuffix(".tar.gz") || isEncrypted(url))
    }
    private static func number(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
    private static func read(_ handle: FileHandle, count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            let data = try handle.read(upToCount: count - result.count) ?? Data()
            guard !data.isEmpty else { throw ArchiveSecurityError.invalidArchive }
            result.append(data)
        }
        return result
    }
    private static func readHeader(_ handle: FileHandle) throws -> (Header, Data) {
        guard try read(handle, count: 8) == magic else { throw ArchiveSecurityError.invalidArchive }
        let raw = try read(handle, count: 4)
        let count = raw.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard (1...65536).contains(count) else { throw ArchiveSecurityError.invalidArchive }
        let data = try read(handle, count: Int(count))
        let header = try JSONDecoder().decode(Header.self, from: data)
        try header.envelope.validate()
        guard [1, 2].contains(header.version),
              (header.version == 1 ? header.ephemeralPublicKey == nil : header.ephemeralPublicKey?.count == 32 && header.envelope.encryptionPublicKey?.count == 32),
              header.archiveSalt.count == 32,
              header.noncePrefix.count == 8, header.chunkBytes == chunkSize else {
            throw ArchiveSecurityError.invalidArchive
        }
        return (header, Data(SHA256.hash(data: magic + raw + data)))
    }
    static func envelope(at url: URL) throws -> ArchiveKeyEnvelope {
        let handle = try openRegularFile(url); defer { try? handle.close() }
        return try readHeader(handle).0.envelope
    }
    private static func archiveKey(_ master: Data, header: Header) throws -> SymmetricKey {
        if header.version == 2 {
            try header.envelope.validateKey(master)
            let privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: master)
            let ephemeral = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: header.ephemeralPublicKey!)
            return try privateKey.sharedSecretFromKeyAgreement(with: ephemeral).hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: header.archiveSalt,
                sharedInfo: Data("Elephanto authenticated archive v2".utf8), outputByteCount: 32)
        }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: master), salt: header.archiveSalt,
            info: Data("Elephanto authenticated archive v1".utf8), outputByteCount: 32)
    }
    /// X25519 + HKDF + the existing authenticated stream: only the public
    /// recipient key is needed to create an archive. Return the one-time stream
    /// key solely for immediate read-back verification before destructive sync.
    static func encryptAutomatically(input: FileHandle, output: FileHandle, envelope: ArchiveKeyEnvelope,
                                     cancelled: () -> Bool = { false }) throws -> SymmetricKey {
        try envelope.validate()
        guard let publicBytes = envelope.encryptionPublicKey else { throw ArchiveSecurityError.protectionSetupRequired }
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicBytes)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let header = Header(version: 2, envelope: envelope, archiveSalt: try random(32),
            noncePrefix: try random(8), chunkBytes: chunkSize, ephemeralPublicKey: ephemeral.publicKey.rawRepresentation)
        let key = try ephemeral.sharedSecretFromKeyAgreement(with: recipient).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: header.archiveSalt,
            sharedInfo: Data("Elephanto authenticated archive v2".utf8), outputByteCount: 32)
        try encryptStream(input: input, output: output, header: header, key: key, cancelled: cancelled)
        return key
    }
    static func encrypt(input: FileHandle, output: FileHandle, envelope: ArchiveKeyEnvelope,
                        masterKey: Data, cancelled: () -> Bool = { false }) throws {
        try envelope.validateKey(masterKey)
        let header = Header(version: 1, envelope: envelope, archiveSalt: try random(32),
                            noncePrefix: try random(8), chunkBytes: chunkSize)
        try encryptStream(input: input, output: output, header: header,
                          key: archiveKey(masterKey, header: header), cancelled: cancelled)
    }
    private static func encryptStream(input: FileHandle, output: FileHandle, header: Header,
                                      key: SymmetricKey, cancelled: () -> Bool) throws {
        let encoded = try JSONEncoder().encode(header)
        let prefix = magic + number(UInt32(encoded.count)) + encoded
        try output.write(contentsOf: prefix)
        let digest = Data(SHA256.hash(data: prefix))
        var index: UInt32 = 0
        while true {
            if cancelled() { throw ArchiveSecurityError.cancelled }
            let plain = try input.read(upToCount: chunkSize) ?? Data()
            let terminal = plain.isEmpty
            let length = number(UInt32(plain.count))
            let aad = digest + number(index) + length + Data([terminal ? 1 : 0])
            let nonce = try AES.GCM.Nonce(data: header.noncePrefix + number(index))
            let box = try AES.GCM.seal(plain, using: key, nonce: nonce, authenticating: aad)
            try output.write(contentsOf: length + box.ciphertext + box.tag)
            if terminal { break }
            guard index < UInt32.max else { throw ArchiveSecurityError.invalidArchive }
            index += 1
        }
        try output.synchronize()
    }
    static func decrypt(input: FileHandle, masterKey: Data, consume: (Data) throws -> Void,
                        cancelled: () -> Bool = { false }) throws {
        let (header, digest) = try readHeader(input)
        guard masterKey.count == 32 else { throw ArchiveSecurityError.locked }
        try decryptStream(input: input, header: header, digest: digest,
                          key: archiveKey(masterKey, header: header), consume: consume, cancelled: cancelled)
    }
    private static func decryptStream(input: FileHandle, header: Header, digest: Data,
                                      key: SymmetricKey, consume: (Data) throws -> Void,
                                      cancelled: () -> Bool) throws {
        var index: UInt32 = 0
        while true {
            if cancelled() || Task<Never, Never>.isCancelled { throw ArchiveSecurityError.cancelled }
            let length = try read(input, count: 4)
            let count = length.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard count <= chunkSize else { throw ArchiveSecurityError.invalidArchive }
            let cipher = try read(input, count: Int(count))
            let tag = try read(input, count: 16)
            let terminal = count == 0
            let nonce = try AES.GCM.Nonce(data: header.noncePrefix + number(index))
            let plain: Data
            do {
                let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag)
                plain = try AES.GCM.open(box, using: key,
                    authenticating: digest + number(index) + length + Data([terminal ? 1 : 0]))
            } catch { throw ArchiveSecurityError.invalidArchive }
            if terminal {
                guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw ArchiveSecurityError.invalidArchive }
                return
            }
            try consume(plain)
            guard index < UInt32.max else { throw ArchiveSecurityError.invalidArchive }
            index += 1
        }
    }
    static func verify(_ url: URL, masterKey: Data) throws {
        let input = try openRegularFile(url); defer { try? input.close() }
        try decrypt(input: input, masterKey: masterKey) { _ in }
    }
    /// Explicit session unlock can authenticate pre-receipt backups. The worker
    /// never calls this path or obtains a decryption key to enforce retention.
    static func verifyLegacyForRetention(_ url: URL, namespace: String,
                                         cancelled: () -> Bool = { false }) throws {
        guard isEncrypted(url), ArchiveIntegrity.receiptIsMissing(for: url) else { return }
        guard url.standardizedFileURL.path == url.standardizedFileURL.resolvingSymlinksInPath().path,
              let before = ArchiveIntegrity.stamp(at: url) else { throw ArchiveSecurityError.invalidArchive }
        let envelope = try envelope(at: url)
        let key = try ArchiveKeychain.sessionKey(id: envelope.id, namespace: namespace)
        let input = try openRegularFile(url); defer { try? input.close() }
        try decrypt(input: input, masterKey: key, consume: { _ in }, cancelled: cancelled)
        guard !cancelled() else { throw ArchiveSecurityError.cancelled }
        try ArchiveIntegrity.recordAuthenticatedLegacyArchive(at: url, expected: before)
    }
    static func verifyProducedArchive(_ url: URL, streamKey: SymmetricKey) throws {
        let input = try openRegularFile(url); defer { try? input.close() }
        try verifyProducedArchive(input, streamKey: streamKey)
    }
    static func verifyProducedArchive(_ input: FileHandle, streamKey: SymmetricKey) throws {
        try input.seek(toOffset: 0)
        let (header, digest) = try readHeader(input)
        guard header.version == 2 else { throw ArchiveSecurityError.invalidArchive }
        try decryptStream(input: input, header: header, digest: digest, key: streamKey, consume: { _ in }, cancelled: { false })
    }
    struct SessionArchiveIdentity: Equatable, Sendable {
        fileprivate let stamp: ArchiveIntegrity.Stamp?
        fileprivate let headerDigest: Data
        fileprivate let authorization: ArchiveKeychain.SessionAuthorization

        var canCacheListing: Bool { stamp != nil }
        var isSessionCurrent: Bool { ArchiveKeychain.isCurrent(authorization) }
    }

    private static func listingStamp(_ input: FileHandle, at url: URL) -> ArchiveIntegrity.Stamp? {
        var opened = stat()
        guard fstat(input.fileDescriptor, &opened) == 0,
              opened.st_mode & S_IFMT == S_IFREG, opened.st_uid == geteuid(), opened.st_nlink == 1,
              let current = ArchiveIntegrity.stamp(at: url), current == ArchiveIntegrity.Stamp(opened) else { return nil }
        return current
    }

    /// A revisit may reuse a listing authenticated by this exact session only.
    /// On a miss decryption reads the same descriptor used for the identity check.
    static func withSessionArchive<T>(_ url: URL, namespace: String,
                                      input openedInput: FileHandle? = nil,
                                      read: (SessionArchiveIdentity, () throws -> FileHandle) throws -> T) throws -> T {
        let input = try openedInput ?? openRegularFile(url)
        defer { if openedInput == nil { try? input.close() } }
        let stamp = listingStamp(input, at: url)
        let (header, digest) = try readHeader(input)
        let identity = ArchiveKeychain.SessionIdentity(id: header.envelope.id, namespace: namespace)
        let credential = try ArchiveKeychain.sessionCredential(for: identity)
        let authorization = ArchiveKeychain.SessionAuthorization(identity: identity, generation: credential.generation)
        let archive = SessionArchiveIdentity(stamp: stamp, headerDigest: digest, authorization: authorization)
        let result = try read(archive) {
            try decryptedArchive(input, key: credential.key, cancelled: { Task.isCancelled })
        }
        try Task.checkCancellation()
        if let stamp, listingStamp(input, at: url) != stamp { throw ArchiveSecurityError.invalidArchive }
        guard archive.isSessionCurrent else { throw ArchiveSecurityError.locked }
        return result
    }

    static func readableArchive(_ url: URL, namespace: String, input openedInput: FileHandle? = nil) throws -> FileHandle? {
        guard isEncrypted(url) else { return nil }
        let input = try openedInput ?? openRegularFile(url)
        defer { if openedInput == nil { try? input.close() } }
        let (header, _) = try readHeader(input)
        let key = try ArchiveKeychain.sessionKey(id: header.envelope.id, namespace: namespace)
        return try decryptedArchive(input, key: key)
    }

    /// Anonymous scratch descriptor: nothing reaches tar before authentication.
    private static func decryptedArchive(_ input: FileHandle, key: Data,
                                         cancelled: () -> Bool = { false }) throws -> FileHandle {
        try input.seek(toOffset: 0)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(".elephanto-unlock-" + UUID().uuidString).path
        let descriptor = open(path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard unlink(path) == 0 else { try? output.close(); throw POSIXError(.EIO) }
        do {
            try decrypt(input: input, masterKey: key, consume: { try output.write(contentsOf: $0) }, cancelled: cancelled)
            try output.seek(toOffset: 0)
            return output
        } catch { try? output.close(); throw error }
    }
}

/// A checksum receipt records bytes that passed complete format/authentication
/// verification. Extra names are not corruption: readers use pinned descriptors
/// and immutable checksums; unproven files still require single-link ownership.
enum ArchiveIntegrity {
    struct Stamp: Codable, Equatable, Sendable {
        let device: Int32, inode: UInt64, size: Int64
        let modifiedSeconds: Int64, modifiedNanos: Int64, changedSeconds: Int64, changedNanos: Int64
        var physicalIdentity: String { "\(device):\(inode)" }
        init(_ info: stat) {
            device = info.st_dev; inode = UInt64(info.st_ino); size = info.st_size
            modifiedSeconds = Int64(info.st_mtimespec.tv_sec); modifiedNanos = Int64(info.st_mtimespec.tv_nsec)
            changedSeconds = Int64(info.st_ctimespec.tv_sec); changedNanos = Int64(info.st_ctimespec.tv_nsec)
        }
    }
    fileprivate struct Receipt: Codable, Equatable {
        let version: Int, size: Int64, sha256: String
    }
    /// Keeping this descriptor alive prevents inode reuse from making a
    /// replacement path appear to be the file that was actually verified.
    fileprivate final class BoundFile {
        let handle: FileHandle
        let identity: Stamp
        init(_ handle: FileHandle, at url: URL, requireSingleLink: Bool) throws {
            self.handle = handle
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), !requireSingleLink || info.st_nlink == 1 else {
                throw ArchiveSecurityError.unsafeOwnership
            }
            identity = Stamp(info)
            guard matchesIdentity(at: url) else { throw ArchiveSecurityError.invalidArchive }
        }
        deinit { try? handle.close() }
        func matchesIdentity(at url: URL) -> Bool {
            guard let current = ArchiveIntegrity.dataStamp(at: url) else { return false }
            return current.device == identity.device && current.inode == identity.inode
        }
        func metadata(at url: URL, requireSingleLink: Bool = false) throws -> stat {
            // A link operation between fstat and lstat can change ctime. Read
            // metadata again immediately, without waiting or retrying a backup.
            for _ in 0..<3 {
              var info = stat(), path = stat()
              guard fstat(handle.fileDescriptor, &info) == 0, lstat(url.path, &path) == 0,
                  info.st_mode & S_IFMT == S_IFREG, path.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), path.st_uid == geteuid(),
                  info.st_dev == identity.device, UInt64(info.st_ino) == identity.inode,
                  info.st_dev == path.st_dev, info.st_ino == path.st_ino,
                  !requireSingleLink || info.st_nlink == 1 else { throw ArchiveSecurityError.unsafeOwnership }
              if Stamp(info) == Stamp(path) { return info }
            }
            throw ArchiveSecurityError.invalidArchive
        }
    }
    /// Only O_EXCL creation can supply creation provenance. The worker writes,
    /// authenticates and hashes this same descriptor without reopening a path.
    final class CreatedArchive {
        fileprivate let bound: BoundFile
        let url: URL
        var output: FileHandle { bound.handle }
        init(at url: URL) throws {
            let descriptor = open(url.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            do { bound = try BoundFile(handle, at: url, requireSingleLink: false) }
            catch { try? handle.close(); throw error }
            self.url = url
        }
        func verify(checkCancellation: () throws -> Void = {},
                    format: (FileHandle) throws -> Void) throws -> PayloadProof {
            try output.synchronize()
            for _ in 0..<3 {
                try checkCancellation()
                let before = try bound.metadata(at: url)
                try output.seek(toOffset: 0)
                try format(output)
                let proof = try ArchiveIntegrity.proof(bound, at: url, requireSingleLink: false,
                    checkCancellation: checkCancellation)
                let after = try bound.metadata(at: url)
                if Stamp(before) == proof.stamp, proof.stamp == Stamp(after) { return proof }
                // Re-authenticate after ctime/link bookkeeping changes, including
                // add/remove cycles whose endpoint link counts are identical.
                // Never ignore a changed byte revision, owner or permissions.
                guard ArchiveIntegrity.permitsMetadataRevalidation(before, after) else { throw ArchiveSecurityError.invalidArchive }
            }
            throw ArchiveSecurityError.invalidArchive
        }
    }
    final class PayloadProof {
        fileprivate let bound: BoundFile
        fileprivate let receipt: Receipt
        let stamp: Stamp
        private var validatedStamp: Stamp
        fileprivate init(bound: BoundFile, receipt: Receipt, stamp: Stamp) {
            self.bound = bound; self.receipt = receipt; self.stamp = stamp; validatedStamp = stamp
        }
        /// Metadata changes trigger a fresh full hash against the original
        /// checksum, never a newly read (possibly replaced) receipt baseline.
        func matches(at url: URL, checkCancellation: () -> Void = {}) -> Bool {
            (try? validate(at: url, checkCancellation: checkCancellation)) ?? false
        }
        func validate(at url: URL, checkCancellation: () throws -> Void = {}) throws -> Bool {
            try checkCancellation()
            guard let current = try? bound.metadata(at: url) else { return false }
            if Stamp(current) == validatedStamp { return true }
            var cancellation: Error?
            let read = try? ArchiveIntegrity.proof(bound, at: url, requireSingleLink: false, checkCancellation: {
                do { try checkCancellation() } catch { cancellation = error; throw error }
            })
            if let cancellation { throw cancellation }
            guard let read, read.receipt == receipt else { return false }
            // Only the metadata cache advances. Identity and checksum remain
            // fixed; one rename need not cause a full hash for every old file.
            validatedStamp = read.stamp
            return true
        }
    }

    struct Verification {
        fileprivate let payload: PayloadProof
        fileprivate let evidence: PayloadProof?
        var stamp: Stamp { payload.stamp }
        var receiptSHA256: String? { evidence?.receipt.sha256 }
        func matches(at url: URL, checkCancellation: () -> Void = {}) -> Bool {
            (try? validate(at: url, checkCancellation: checkCancellation)) ?? false
        }
        func validate(at url: URL, checkCancellation: () throws -> Void = {}) throws -> Bool {
            guard try payload.validate(at: url, checkCancellation: checkCancellation) else { return false }
            return try evidence?.validate(at: ArchiveIntegrity.receiptURL(for: url), checkCancellation: checkCancellation) ?? true
        }
    }

    static func receiptURL(for url: URL) -> URL { url.appendingPathExtension("verified.json") }
    static func receiptIsMissing(for url: URL) -> Bool {
        var info = stat()
        return lstat(receiptURL(for: url).path, &info) != 0 && errno == ENOENT
    }
    struct RetentionRevision: Codable, Equatable {
        let payload: Stamp
        let receipt: Stamp?
    }
    static func retentionRevision(at url: URL) -> RetentionRevision? {
        guard let payload = dataStamp(at: url) else { return nil }
        let receipt = dataStamp(at: receiptURL(for: url))
        guard receipt != nil || receiptIsMissing(for: url) else { return nil }
        return .init(payload: payload, receipt: receipt)
    }
    private struct RetentionRejection: Codable {
        let marker: String
        let revision: RetentionRevision
    }
    private static let rejectionMarker = "ElephantoRetentionRejection.v1"
    private static func retentionRejectionURL(for url: URL) -> URL {
        url.appendingPathExtension("retention-rejected.json")
    }
    private static func readRetentionRejection(_ file: BoundFile, at path: URL) throws -> RetentionRejection {
        let before = try file.metadata(at: path, requireSingleLink: true)
        guard before.st_mode & 0o777 == 0o600, before.st_size >= 0, before.st_size <= 4096 else {
            throw ArchiveSecurityError.invalidArchive
        }
        try file.handle.seek(toOffset: 0)
        let data = try file.handle.read(upToCount: 4097) ?? Data()
        let value = try JSONDecoder().decode(RetentionRejection.self, from: data)
        guard value.marker == rejectionMarker, data.count == before.st_size,
              Stamp(try file.metadata(at: path, requireSingleLink: true)) == Stamp(before) else {
            throw ArchiveSecurityError.invalidArchive
        }
        return value
    }
    /// Display-only negative evidence from a real worker verification. It can
    /// never authorize deletion and ceases to apply when either file changes.
    static func recordRetentionRejection(at url: URL, revision: RetentionRevision?) {
        guard let revision, retentionRevision(at: url) == revision,
              let data = try? JSONEncoder().encode(RetentionRejection(marker: rejectionMarker, revision: revision)) else { return }
        let path = retentionRejectionURL(for: url)
        guard (try? ArchiveQATrashIsolation.validateWorkerWritePaths(path)) != nil else { return }
        if (try? ArchiveCrypto.exportRecovery(data, to: path)) != nil { return }
        // At most one record per archive. Never replace an unknown sidecar or
        // follow a link; updates stay on a pinned, validated bookkeeping inode.
        let descriptor = open(path.path, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        guard let file = try? BoundFile(handle, at: path, requireSingleLink: true),
              (try? readRetentionRejection(file, at: path)) != nil,
              retentionRevision(at: url) == revision else { return }
        try? handle.seek(toOffset: 0)
        guard ftruncate(descriptor, 0) == 0 else { return }
        try? handle.write(contentsOf: data)
        try? handle.synchronize()
    }
    static func clearRetentionRejection(at url: URL) {
        let path = retentionRejectionURL(for: url)
        guard (try? ArchiveQATrashIsolation.validateWorkerWritePaths(path)) != nil,
              let file = try? openBound(path, requireSingleLink: true),
              (try? readRetentionRejection(file, at: path)) != nil,
              (try? file.metadata(at: path, requireSingleLink: true)) != nil else { return }
        _ = unlink(path.path)
    }
    /// Navigation reads bounded receipt metadata, not the archive payload. A
    /// candidate is only a worker probe opportunity, never retirement authority.
    static func usableRetentionStamp(at url: URL) -> Stamp? {
        guard let revision = retentionRevision(at: url) else { return nil }
        let path = retentionRejectionURL(for: url)
        if let file = try? openBound(path, requireSingleLink: true),
           let rejected = try? readRetentionRejection(file, at: path), rejected.revision == revision {
            return nil
        }
        if revision.receipt == nil { return ArchiveCrypto.isEncrypted(url) ? nil : revision.payload }
        guard let (receipt, _) = try? readReceipt(at: url), receipt.size == revision.payload.size,
              retentionRevision(at: url) == revision else { return nil }
        return revision.payload
    }
    /// Metadata only, never authorization to publish, reuse or delete an archive.
    static func dataStamp(at url: URL) -> Stamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid() else { return nil }
        return Stamp(info)
    }
    static func stamp(at url: URL) -> Stamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else { return nil }
        return Stamp(info)
    }
    private static func openBound(_ url: URL, requireSingleLink: Bool) throws -> BoundFile {
        let input = try ArchiveCrypto.openRegularFile(url)
        do { return try BoundFile(input, at: url, requireSingleLink: requireSingleLink) }
        catch { try? input.close(); throw error }
    }
    private static func proof(_ file: BoundFile, at url: URL, requireSingleLink: Bool,
                              checkCancellation: () throws -> Void) throws -> PayloadProof {
      for _ in 0..<3 {
        let before = try file.metadata(at: url, requireSingleLink: requireSingleLink)
        try file.handle.seek(toOffset: 0)
        var hash = SHA256(), size: Int64 = 0
        while true {
            try checkCancellation()
            let bytes = try file.handle.read(upToCount: ArchiveCrypto.chunkSize) ?? Data()
            if bytes.isEmpty { break }
            hash.update(data: bytes)
            let next = size.addingReportingOverflow(Int64(bytes.count))
            guard !next.overflow else { throw ArchiveSecurityError.invalidArchive }
            size = next.partialValue
        }
        let after = try file.metadata(at: url, requireSingleLink: requireSingleLink)
        guard size == before.st_size else { throw ArchiveSecurityError.invalidArchive }
        if Stamp(before) == Stamp(after) {
            return PayloadProof(bound: file, receipt: Receipt(version: 1, size: size,
                sha256: hash.finalize().map { String(format: "%02x", $0) }.joined()), stamp: Stamp(after))
        }
        guard !requireSingleLink, permitsMetadataRevalidation(before, after) else { throw ArchiveSecurityError.invalidArchive }
      }
      throw ArchiveSecurityError.invalidArchive
    }
    private static func permitsMetadataRevalidation(_ before: stat, _ after: stat) -> Bool {
        before.st_dev == after.st_dev && before.st_ino == after.st_ino && before.st_size == after.st_size
            && before.st_mode == after.st_mode && before.st_uid == after.st_uid && before.st_gid == after.st_gid
            && before.st_flags == after.st_flags
            && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
            && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
    }
    /// Small, owned, read-only JSON. Aliases are harmless here; symlinks,
    /// changed reads, foreign ownership and unbounded input remain rejected.
    static func readOwnedMetadata(_ url: URL, limit: Int) throws -> Data {
        let file = try openBound(url, requireSingleLink: false)
      for _ in 0..<3 {
        try file.handle.seek(toOffset: 0)
        let before = try file.metadata(at: url)
        guard before.st_size >= 0, before.st_size <= limit else { throw ArchiveSecurityError.invalidArchive }
        let bytes = try file.handle.read(upToCount: limit + 1) ?? Data()
        let after = try file.metadata(at: url)
        guard bytes.count == before.st_size else { throw ArchiveSecurityError.invalidArchive }
        if Stamp(after) == Stamp(before) { return bytes }
        guard permitsMetadataRevalidation(before, after) else { throw ArchiveSecurityError.invalidArchive }
      }
      throw ArchiveSecurityError.invalidArchive
    }
    private static func readReceipt(at url: URL) throws -> (Receipt, PayloadProof) {
        let path = receiptURL(for: url), file = try openBound(path, requireSingleLink: false)
      for _ in 0..<3 {
        try file.handle.seek(toOffset: 0)
        let before = try file.metadata(at: path)
        guard before.st_size >= 0, before.st_size <= 4096 else { throw ArchiveSecurityError.invalidArchive }
        let data = try file.handle.read(upToCount: 4097) ?? Data()
        guard data.count == before.st_size else { throw ArchiveSecurityError.invalidArchive }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.version == 1, receipt.size >= 0, receipt.sha256.count == 64,
              receipt.sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw ArchiveSecurityError.invalidArchive }
        let evidence = try proof(file, at: path, requireSingleLink: false, checkCancellation: {})
        let after = try file.metadata(at: path)
        if evidence.stamp == Stamp(before), evidence.receipt.sha256 == checksum(data) { return (receipt, evidence) }
        guard permitsMetadataRevalidation(before, after) else { throw ArchiveSecurityError.invalidArchive }
      }
      throw ArchiveSecurityError.invalidArchive
    }
    private static func checksum(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func verifiedArchive(at url: URL, checkCancellation: () -> Void = {},
                                verifyLegacyPlain: () -> Bool) -> Verification? {
        try? verifiedArchiveCancellable(at: url, checkCancellation: checkCancellation, verifyLegacyPlain: verifyLegacyPlain)
    }
    static func verifiedArchiveCancellable(at url: URL, checkCancellation: () throws -> Void,
                                           verifyLegacyPlain: () -> Bool) throws -> Verification? {
        try checkCancellation()
        var info = stat()
        if lstat(receiptURL(for: url).path, &info) == 0 {
            guard let (saved, evidence) = try? readReceipt(at: url),
                  let file = try? openBound(url, requireSingleLink: false) else { return nil }
            let payload = try proof(file, at: url, requireSingleLink: false, checkCancellation: checkCancellation)
            guard saved == payload.receipt else { return nil }
            let verified = Verification(payload: payload, evidence: evidence)
            return try verified.validate(at: url, checkCancellation: checkCancellation) ? verified : nil
        }
        // Unproven legacy files retain the strict adoption boundary. Protected
        // legacy archives require an explicit authenticated unlock, never a key
        // obtained by an unattended worker.
        guard errno == ENOENT, let before = stamp(at: url), !ArchiveCrypto.isEncrypted(url), verifyLegacyPlain(),
              let file = try? openBound(url, requireSingleLink: true) else { return nil }
        let payload = try proof(file, at: url, requireSingleLink: true, checkCancellation: checkCancellation)
        guard payload.stamp == before else { return nil }
        return Verification(payload: payload, evidence: nil)
    }
    static func verifiedStamp(at url: URL, checkCancellation: () -> Void = {}, verifyLegacyPlain: () -> Bool) -> Stamp? {
        verifiedArchive(at: url, checkCancellation: checkCancellation, verifyLegacyPlain: verifyLegacyPlain)?.stamp
    }
    static func recordAuthenticatedLegacyArchive(at url: URL, expected: Stamp) throws {
        guard receiptIsMissing(for: url) else { return }
        guard stamp(at: url) == expected else { throw ArchiveSecurityError.invalidArchive }
        try recordVerifiedArchive(at: url, expected: expected)
        guard stamp(at: url) == expected else { throw ArchiveSecurityError.invalidArchive }
    }
    /// Strict API for existing/unproven paths. Only descriptor-bound creation
    /// provenance can publish a newly created file with external read aliases.
    static func recordVerifiedArchive(at url: URL, checkCancellation: () -> Void = {}, expected: Stamp? = nil,
                                      diagnostic: (String) -> Void = { _ in }) throws {
        let file = try openBound(url, requireSingleLink: true)
        let payload = try proof(file, at: url, requireSingleLink: true, checkCancellation: checkCancellation)
        if let expected, expected != payload.stamp { throw ArchiveSecurityError.invalidArchive }
        do { try ArchiveCrypto.exportRecovery(JSONEncoder().encode(payload.receipt), to: receiptURL(for: url)) }
        catch { diagnostic("Checksum receipt could not be written or read back."); throw error }
    }
    static func publishVerifiedArchive(from staged: URL, to final: URL, produced: PayloadProof? = nil,
                                       checkCancellation: () -> Void = {}, diagnostic: (String) -> Void = { _ in },
                                       validateProof: (URL, Verification) throws -> Void = { _, _ in },
                                       validatePublished: (URL) throws -> Void = { _ in }) throws {
        var existing = stat()
        for path in [final, receiptURL(for: final)] {
            if lstat(path.path, &existing) == 0 { throw POSIXError(.EEXIST) }
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        let payload: PayloadProof
        if let produced {
            guard produced.matches(at: staged, checkCancellation: checkCancellation) else { throw ArchiveSecurityError.invalidArchive }
            payload = produced
        } else {
            let file = try openBound(staged, requireSingleLink: true)
            payload = try proof(file, at: staged, requireSingleLink: true, checkCancellation: checkCancellation)
        }
        let stagedReceipt = receiptURL(for: staged), finalReceipt = receiptURL(for: final)
        let receipt = try CreatedArchive(at: stagedReceipt), data = try JSONEncoder().encode(payload.receipt)
        try receipt.output.write(contentsOf: data)
        let evidence = try receipt.verify { input in
            guard try input.read(upToCount: data.count + 1) == data else { throw ArchiveSecurityError.invalidArchive }
        }
        func moveExclusively(_ from: URL, _ to: URL) throws {
            guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        var movedReceipt = false, movedPayload = false
        do {
            checkCancellation()
            guard payload.matches(at: staged, checkCancellation: checkCancellation), evidence.matches(at: stagedReceipt) else {
                throw ArchiveSecurityError.invalidArchive
            }
            try moveExclusively(stagedReceipt, finalReceipt); movedReceipt = true
            try moveExclusively(staged, final); movedPayload = true
            guard payload.matches(at: final, checkCancellation: checkCancellation), evidence.matches(at: finalReceipt) else {
                throw ArchiveSecurityError.invalidArchive
            }
            try validateProof(final, Verification(payload: payload, evidence: evidence))
            try validatePublished(final)
            guard payload.matches(at: final, checkCancellation: checkCancellation), evidence.matches(at: finalReceipt) else {
                throw ArchiveSecurityError.invalidArchive
            }
        } catch {
            // Pinned creation identity is sufficient for rollback, never trust.
            // An extra name must not strand our own failed attempt as completed.
            if movedPayload, payload.bound.matchesIdentity(at: final) {
                do { try moveExclusively(final, staged) }
                catch { diagnostic("Failed to return the new archive to private staging; its bytes were preserved.") }
            }
            if movedReceipt, evidence.bound.matchesIdentity(at: finalReceipt) {
                do { try moveExclusively(finalReceipt, stagedReceipt) }
                catch { diagnostic("Failed to return the checksum receipt to private staging; its bytes were preserved.") }
            }
            throw error
        }
    }
    /// Retention keeps the verified payload and its checksum receipt recoverable.
    /// A Trash or receipt-move failure propagates; never fall back to unlink.
    static func moveExpiredArchiveToTrash(_ url: URL, verification: Verification,
                                         checkCancellation: () -> Void = {}) throws {
        checkCancellation()
        guard verification.matches(at: url, checkCancellation: checkCancellation) else {
            throw ArchiveSecurityError.invalidArchive
        }
        let moved = try moveUserItemToTrash(url)
        if let evidence = verification.evidence {
            let receipt = receiptURL(for: url)
            guard evidence.matches(at: receipt) else { throw ArchiveSecurityError.invalidArchive }
            // Keep the receipt beside the actual (possibly renamed) trashed payload.
            // If this fails, the payload remains in Trash and the receipt stays here.
            try FileManager.default.moveItem(at: receipt, to: receiptURL(for: moved))
        }
        clearRetentionRejection(at: url)
    }

    /// User payload removal is always recoverable. The QA worker substitutes
    /// only its explicit disposable Trash; production has no unlink fallback.
    static func moveUserItemToTrash(_ url: URL) throws -> URL {
        if ArchiveQATrashIsolation.requested {
            #if DEBUG
            let context = try ArchiveQATrashIsolation.validatedContext()
            try ArchiveQATrashIsolation.validatePayload(url, context: context)
            let trash = context.home.appendingPathComponent("ArchiveRetentionTrash", isDirectory: true)
            var info = stat()
            if lstat(trash.path, &info) != 0 {
                guard errno == ENOENT, mkdir(trash.path, 0o700) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            guard lstat(trash.path, &info) == 0, info.st_uid == geteuid(),
                  info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o022 == 0 else { throw ArchiveSecurityError.unsafeOwnership }
            let moved = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: moved)
            return moved
            #else
            throw ArchiveSecurityError.unsafeOwnership
            #endif
        }
        var moved: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &moved)
        guard let moved else { throw CocoaError(.fileWriteUnknown) }
        return moved as URL
    }

    static func removeReceipt(for url: URL) {
        let receipt = receiptURL(for: url)
        guard let (_, evidence) = try? readReceipt(at: url), evidence.matches(at: receipt) else { return }
        _ = unlink(receipt.path)
    }
}
