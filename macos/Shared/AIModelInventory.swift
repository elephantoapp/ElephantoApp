import AppKit
import Darwin
import Foundation
import SwiftUI

/// Read-only model inventory. It never supplies targets to cache or scheduled cleanup.
struct AIModelInventory {
    typealias Scanner = @Sendable (URL, @Sendable (Snapshot) -> Void) throws -> Snapshot
    struct Model: Identifiable, Sendable, Equatable {
        let id: String
        let name: String
        let store: String
        let url: URL
        let bytes: Int64
        let exclusiveBytes: Int64?
        let note: String
    }
    struct Snapshot: Sendable, Equatable {
        var models: [Model] = []
        var issues: [String] = []
        var phase: String? = nil
        var measuredBytes: Int64 = 0
        var storeBytes: [String: Int64] = [:]
        // Map sectors partition physical bytes; inspection totals above may
        // overlap when two owning stores reference the same inode.
        var exclusiveStoreBytes: [String: Int64]? = nil
        var sharedStoreBytes: Int64 = 0
        var exclusiveModelBytes: [String: Int64] = [:]
        var sharedModelBytesByStore: [String: Int64] = [:]

        func hasSameMeasurement(as other: Self) -> Bool {
            var comparable = self
            comparable.phase = other.phase
            return comparable == other
        }
    }
    /// Only recognized owning Mac apps are eligible for native artwork.
    /// Libraries and unknown stores have no single owning application.
    static func owningApplicationName(for store: String) -> String? {
        switch store {
        case "Ollama", "LM Studio", "GPT4All", "Jan", "DiffusionBee", "Draw Things": store
        default: nil
        }
    }

    static func owningApplicationBundleIdentifier(for store: String) -> String? {
        store == "Ollama" ? "com.electron.ollama" : nil
    }

    private struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }
    private static let weights: Set<String> = ["gguf", "safetensors", "pt", "pth", "ckpt", "onnx", "mlmodel"]

    private struct Locations {
        let hubs: [URL]
        let swiftRoot: URL
        let ollama: URL
        let stores: [(String, URL)]
        let otherModelSearchRoots: [URL]

        init(home: URL, environment: [String: String]) {
            func path(_ relative: String) -> URL { home.appendingPathComponent(relative).standardized }
            func override(_ key: String, fallback: URL) -> URL {
                guard let value = environment[key], !value.isEmpty else { return fallback }
                if value.hasPrefix("~/") { return path(String(value.dropFirst(2))) }
                guard value.hasPrefix("/") else { return fallback }
                return URL(fileURLWithPath: value).standardized
            }
            let xdg = override("XDG_CACHE_HOME", fallback: path(".cache"))
            let hfHome = override("HF_HOME", fallback: xdg.appendingPathComponent("huggingface"))
            let hfHub = override("HF_HUB_CACHE", fallback: hfHome.appendingPathComponent("hub"))
            hubs = [hfHub, path(".cache/huggingface/hub"), path(".cache/hf/hub"),
                    path("Library/Caches/huggingface/hub"), path("Library/Caches/huggingface")]
            swiftRoot = path("Documents/huggingface/models")
            ollama = override("OLLAMA_MODELS", fallback: path(".ollama/models"))
            let torch = override("TORCH_HOME", fallback: xdg.appendingPathComponent("torch"))
            stores = [
                ("LM Studio", path(".lmstudio/models")), ("LM Studio", path(".cache/lm-studio/models")),
                ("PyTorch Hub", torch.appendingPathComponent("hub/checkpoints")), ("Whisper", xdg.appendingPathComponent("whisper")),
                ("GPT4All", path("Library/Application Support/nomic.ai/GPT4All")),
                ("Jan", path("Library/Application Support/Jan/data/llamacpp/models")),
                ("Jan", path("Library/Application Support/Jan/data/mlx/models")), ("Jan", path("jan/models")),
                ("DiffusionBee", path(".diffusionbee/downloads")),
                ("Draw Things", path("Library/Containers/com.liuliu.draw-things/Data/Documents/Models"))
            ]
            otherModelSearchRoots = [path("Library/Caches"), path("Library/Application Support"), path(".cache")]
        }
    }

    /// These paths and weight rules describe ownership without opening a model or manifest.
    struct CleanupProtection: Sendable {
        fileprivate let managedRoots: Set<String>
        fileprivate let otherModelSearchRoots: Set<String>

        func contains(canonicalPath path: String, logicalBytes: Int64) -> Bool {
            func under(_ roots: Set<String>) -> Bool {
                roots.contains { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") }
            }
            return under(managedRoots)
                || (AIModelInventory.isRecognizedLooseWeight(path, logicalBytes: logicalBytes) && under(otherModelSearchRoots))
        }

        /// Moving an ancestor also moves an owned store, including extensionless blobs.
        /// Unrelated siblings remain outside this delimiter-bounded intersection.
        func intersectsManagedRoot(canonicalPath path: String) -> Bool {
            managedRoots.contains { root in
                root == "/" || path == "/" || path == root
                    || path.hasPrefix(root + "/") || root.hasPrefix(path + "/")
            }
        }
    }

    static func cleanupProtection(home: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> CleanupProtection {
        let configured = Locations(home: home, environment: environment)
        let defaults = Locations(home: home, environment: [:])
        let known = [configured, defaults].flatMap { locations in
            locations.hubs + [locations.swiftRoot, locations.ollama] + locations.stores.map { $0.1 }
        }
        return CleanupProtection(managedRoots: Set(known.map { BackupSafety.canonicalPath($0.path) }),
            otherModelSearchRoots: Set(configured.otherModelSearchRoots.map { BackupSafety.canonicalPath($0.path) }))
    }

    private static func isRecognizedLooseWeight(_ path: String, logicalBytes: Int64) -> Bool {
        logicalBytes > 100_000_000 && weights.contains((path as NSString).pathExtension.lowercased())
    }

    static func scan(home: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
                     onFolderProgress: (@Sendable (Int) -> Void)? = nil,
                     progress: @Sendable (Snapshot) -> Void = { _ in }) throws -> Snapshot {
        try Task.checkCancellation()
        var result = Snapshot()
        var claimed: Set<String> = []
        var rowIDs: Set<String> = []
        var measuredFiles: Set<FileIdentity> = []
        var measuredStoreFiles: [String: Set<FileIdentity>] = [:]
        var physicalStores: [FileIdentity: Set<String>] = [:]
        var physicalBytes: [FileIdentity: Int64] = [:]
        var physicalModels: [FileIdentity: Set<String>] = [:]
        result.exclusiveStoreBytes = [:]
        let locations = Locations(home: home, environment: environment)
        var checkedDirectories = 0
        var nextDirectoryUpdate: TimeInterval = 0
        func recordDirectoryCheck() {
            guard let onFolderProgress else { return }
            checkedDirectories += 1
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= nextDirectoryUpdate else { return }
            nextDirectoryUpdate = now + 0.30
            onFolderProgress(checkedDirectories)
        }
        func issue(_ url: URL, _ detail: String) {
            let message = url.path.replacingOccurrences(of: home.path, with: "~") + ": " + detail
            if !result.issues.contains(message) { result.issues.append(message) }
        }
        func metadata(_ url: URL) -> stat? {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno != ENOENT && errno != ENOTDIR { issue(url, "Could not read this location.") }
                return nil
            }
            return info
        }
        // Reject linked ancestors, including a custom root, before any enumeration.
        func safeRoot(_ url: URL) -> Bool {
            var current = URL(fileURLWithPath: "/")
            for component in url.pathComponents.dropFirst() {
                current.appendPathComponent(component)
                guard let info = metadata(current) else { return false }
                if info.st_mode & S_IFMT == S_IFLNK { issue(url, "Linked location was not followed."); return false }
                guard info.st_mode & S_IFMT == S_IFDIR else { return false }
            }
            return true
        }
        func children(_ url: URL) throws -> [URL] {
            try Task.checkCancellation()
            do {
                let entries = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                recordDirectoryCheck()
                return entries.sorted { $0.path < $1.path }
            }
            catch { issue(url, "Could not list all contents."); return [] }
        }
        func files(_ root: URL) throws -> [(URL, stat)] {
            guard safeRoot(root) else { return [] }
            var pending = [root], values: [(URL, stat)] = []
            while let directory = pending.popLast() {
                for child in try children(directory) {
                    try Task.checkCancellation()
                    guard let info = metadata(child) else { continue }
                    switch info.st_mode & S_IFMT {
                    case S_IFDIR: pending.append(child)
                    case S_IFREG: values.append((child, info))
                    case S_IFLNK:
                        // Only repository snapshot links have known shared-blob semantics.
                        if !root.lastPathComponent.hasPrefix("models--") || !child.path.hasPrefix(root.appendingPathComponent("snapshots").path + "/") {
                            issue(child, "Linked content was not followed.")
                        }
                    default: break
                    }
                }
            }
            return values
        }
        func allocated(_ entries: [(URL, stat)], seen: inout Set<FileIdentity>) -> Int64 {
            var total: Int64 = 0
            for (_, info) in entries where seen.insert(FileIdentity(info)).inserted {
                let blocks = max(0, Int64(info.st_blocks))
                let bytes = min(blocks, Int64.max / 512) * 512
                total = total > Int64.max - bytes ? Int64.max : total + bytes
            }
            return total
        }
        func append(_ name: String, _ store: String, _ url: URL, _ entries: [(URL, stat)],
                    exclusive: [(URL, stat)]? = nil, note: String = "Manage downloads in the owning app. Removing files in Finder may leave its installed-model list unchanged.") {
            guard rowIDs.insert(url.path).inserted else { return }
            var modelFiles: Set<FileIdentity> = [], exclusiveFiles: Set<FileIdentity> = []
            let allBytes = allocated(entries, seen: &modelFiles)
            let exclusiveBytes = exclusive.map { allocated($0, seen: &exclusiveFiles) }
            result.models.append(Model(id: url.path, name: name, store: store, url: url,
                                       bytes: allBytes, exclusiveBytes: exclusiveBytes, note: note))
            let newBytes = allocated(entries, seen: &measuredFiles)
            let newStoreBytes = allocated(entries, seen: &measuredStoreFiles[store, default: []])
            result.measuredBytes = PersonalCacheReviewAccounting.total([result.measuredBytes, newBytes])
            result.storeBytes[store] = PersonalCacheReviewAccounting.total([result.storeBytes[store, default: 0], newStoreBytes])
            for (_, info) in entries {
                let identity = FileIdentity(info)
                let owners = physicalStores[identity, default: []]
                let models = physicalModels[identity, default: []]
                guard !models.contains(url.path) else { continue }
                let bytes = physicalBytes[identity] ?? min(max(0, Int64(info.st_blocks)), Int64.max / 512) * 512
                physicalBytes[identity] = bytes
                if owners.isEmpty {
                    let storeTotal = PersonalCacheReviewAccounting.total([result.exclusiveStoreBytes?[store] ?? 0, bytes])
                    result.exclusiveStoreBytes?[store] = storeTotal
                    result.exclusiveModelBytes[url.path] = PersonalCacheReviewAccounting.total([result.exclusiveModelBytes[url.path, default: 0], bytes])
                } else if owners == [store] {
                    if models.count == 1, let previous = models.first {
                        result.exclusiveModelBytes[previous] = max(0, result.exclusiveModelBytes[previous, default: 0] - bytes)
                        result.sharedModelBytesByStore[store] = PersonalCacheReviewAccounting.total([result.sharedModelBytesByStore[store, default: 0], bytes])
                    }
                } else if owners.count == 1, let previous = owners.first {
                    let remaining = max(0, (result.exclusiveStoreBytes?[previous] ?? 0) - bytes)
                    result.exclusiveStoreBytes?[previous] = remaining
                    result.sharedStoreBytes = PersonalCacheReviewAccounting.total([result.sharedStoreBytes, bytes])
                    if models.count == 1, let model = models.first {
                        result.exclusiveModelBytes[model] = max(0, result.exclusiveModelBytes[model, default: 0] - bytes)
                    } else {
                        result.sharedModelBytesByStore[previous] = max(0, result.sharedModelBytesByStore[previous, default: 0] - bytes)
                    }
                }
                physicalStores[identity, default: []].insert(store)
                physicalModels[identity, default: []].insert(url.path)
            }
        }
        result.phase = "Checking known model stores…"; progress(result)
        for hub in Set(locations.hubs) {
            guard safeRoot(hub) else { continue }
            for model in try children(hub) where model.lastPathComponent.hasPrefix("models--") {
                guard let info = metadata(model), info.st_mode & S_IFMT == S_IFDIR else { continue }
                claimed.insert(model.path)
                let name = String(model.lastPathComponent.dropFirst(8)).replacingOccurrences(of: "--", with: "/")
                append(name, "Hugging Face Hub", model, try files(model),
                       note: "Whole model cache, including its snapshots. Shared snapshot blobs count once. Manage removal through the library or app.")
            }
        }
        // swift-transformers materializes repositories separately from the Hub cache.
        let swiftRoot = locations.swiftRoot
        if safeRoot(swiftRoot) {
            for publisher in try children(swiftRoot) {
                guard let info = metadata(publisher), info.st_mode & S_IFMT == S_IFDIR else { continue }
                for model in try children(publisher) {
                    guard let info = metadata(model), info.st_mode & S_IFMT == S_IFDIR else { continue }
                    claimed.insert(model.path)
                    append(publisher.lastPathComponent + "/" + model.lastPathComponent, "swift-transformers", model, try files(model))
                }
            }
        }
        let ollama = locations.ollama
        let manifests = ollama.appendingPathComponent("manifests")
        if safeRoot(ollama) {
            claimed.insert(ollama.path)
            var parsed: [(URL, Set<String>)] = [], owners: [String: Int] = [:]
            let blobs = ollama.appendingPathComponent("blobs")
            func availableOllamaDirectory(_ location: URL) -> Bool {
                let before = result.issues.count
                let available = safeRoot(location)
                if !available, result.issues.count == before {
                    issue(location, "Ollama inventory directory is missing or not a directory.")
                }
                return available
            }
            let blobsReadable = availableOllamaDirectory(blobs)
            let manifestsReadable = availableOllamaDirectory(manifests)
            var allReadable = blobsReadable && manifestsReadable
            let before = result.issues.count
            for (manifest, info) in try manifestsReadable ? files(manifests) : [] {
                guard info.st_size <= 2_000_000 else { allReadable = false; issue(manifest, "Manifest is too large to inspect."); continue }
                do {
                    let descriptor = open(manifest.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
                    defer { close(descriptor) }
                    var opened = stat()
                    guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
                          opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
                          opened.st_size <= 2_000_000 else { throw CocoaError(.fileReadCorruptFile) }
                    var buffer = [UInt8](repeating: 0, count: 2_000_001)
                    var count = 0
                    while count < buffer.count {
                        try Task.checkCancellation()
                        let amount = buffer.withUnsafeMutableBytes { bytes in
                            read(descriptor, bytes.baseAddress!.advanced(by: count), bytes.count - count)
                        }
                        if amount < 0 && errno == EINTR { continue }
                        guard amount >= 0 else { throw CocoaError(.fileReadUnknown) }
                        if amount == 0 { break }
                        count += amount
                    }
                    guard count <= 2_000_000 else { throw CocoaError(.fileReadTooLarge) }
                    let data = Data(buffer.prefix(count))
                    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let config = json["config"] as? [String: Any], let layers = json["layers"] as? [[String: Any]] else {
                        allReadable = false; issue(manifest, "Unsupported manifest; shared-size accounting is incomplete."); continue
                    }
                    var refs: Set<String> = []
                    for object in [config] + layers {
                        guard let digest = object["digest"] as? String, digest.hasPrefix("sha256:"),
                              digest.count == 71, digest.dropFirst(7).allSatisfy({ "0123456789abcdef".contains($0) }) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        refs.insert(digest.replacingOccurrences(of: ":", with: "-"))
                    }
                    parsed.append((manifest, refs))
                    for ref in refs { owners[ref, default: 0] += 1 }
                } catch is CancellationError { throw CancellationError() }
                catch { allReadable = false; issue(manifest, "Could not read model references.") }
            }
            allReadable = allReadable && result.issues.count == before
            for (manifest, refs) in parsed {
                var entries: [(URL, stat)] = [], exclusive: [(URL, stat)] = []
                var complete = allReadable
                for ref in refs where blobsReadable {
                    let blob = blobs.appendingPathComponent(ref)
                    guard let info = metadata(blob), info.st_mode & S_IFMT == S_IFREG else {
                        complete = false; issue(blob, "Model blob is missing or linked."); continue
                    }
                    entries.append((blob, info))
                    if owners[ref] == 1 && info.st_nlink == 1 { exclusive.append((blob, info)) }
                }
                let relative = String(manifest.path.dropFirst(manifests.path.count + 1)).split(separator: "/").map(String.init)
                var name = relative.dropFirst().dropLast().joined(separator: "/")
                if name.hasPrefix("library/") { name = String(name.dropFirst(8)) }
                name += ":" + (relative.last ?? "unknown")
                append(name, "Ollama", manifest, entries, exclusive: complete ? exclusive : nil,
                       note: complete ? "Exclusive bytes exclude blobs referenced by another model. Use Ollama to remove this model safely."
                       : "Shared-size accounting is incomplete. Use Ollama to manage this model.")
            }
        }
        for (store, root) in locations.stores {
            guard safeRoot(root) else { continue }
            claimed.insert(root.path)
            let entries = try files(root).filter { Self.weights.contains($0.0.pathExtension.lowercased()) || $0.0.pathExtension.lowercased() == "bin" }
            // Sharded safetensors belong to a model directory; standalone weights retain installed filenames.
            let groups = Dictionary(grouping: entries) { entry in
                entry.0.pathExtension.lowercased() == "safetensors" && (entry.0.lastPathComponent == "model.safetensors"
                    || entry.0.lastPathComponent.range(of: "-[0-9]{5}-of-[0-9]{5}", options: .regularExpression) != nil)
                    ? entry.0.deletingLastPathComponent() : entry.0
            }
            for (url, weights) in groups {
                let name = String(url.path.dropFirst(root.path.count + 1))
                append(name.isEmpty ? url.lastPathComponent : name, store, url, weights)
            }
        }
        func isClaimed(_ directory: URL) -> Bool {
            var current = directory
            while current.path != "/" {
                if claimed.contains(current.path) { return true }
                current.deleteLastPathComponent()
            }
            return false
        }
        result.phase = "Looking for other model files…"; progress(result)
        var inspectedDirectories = 0
        // During this phase only appending a model or an issue changes the
        // measurement. Folder-only progress has its own throttled callback.
        var publishedModelCount = result.models.count
        var publishedIssueCount = result.issues.count
        // Prefetch entry types/sizes instead of issuing an lstat for every cache file.
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        // Unknown stores: identify weight files, never classify an entire app as disposable.
        for root in locations.otherModelSearchRoots {
            guard safeRoot(root) else { continue }
            var pending = [root], groups: [URL: [(URL, stat)]] = [:]
            while let directory = pending.popLast() {
                if isClaimed(directory) { continue }
                try Task.checkCancellation()
                let entries: [URL]
                do { entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) }
                catch { issue(directory, "Could not list all contents."); continue }
                for child in entries {
                    try Task.checkCancellation()
                    let values: URLResourceValues
                    do { values = try child.resourceValues(forKeys: keys) }
                    catch { issue(child, "Could not read this location."); continue }
                    if values.isSymbolicLink == true { continue }
                    if values.isDirectory == true { pending.append(child) }
                    else if values.isRegularFile == true,
                        Self.isRecognizedLooseWeight(child.path, logicalBytes: Int64(values.fileSize ?? 0)),
                        let info = metadata(child), info.st_mode & S_IFMT == S_IFREG {
                        groups[child.deletingLastPathComponent(), default: []].append((child, info))
                    }
                }
                inspectedDirectories += 1
                recordDirectoryCheck()
                // The phase is descriptive. The separately throttled count
                // covers the entire inventory and owns the only folder total.
                if inspectedDirectories.isMultiple(of: 256),
                   result.models.count != publishedModelCount || result.issues.count != publishedIssueCount {
                    publishedModelCount = result.models.count
                    publishedIssueCount = result.issues.count
                    progress(result)
                }
            }
            for (folder, weights) in groups {
                append(folder.lastPathComponent + " · model files", "Unrecognized store", folder, weights,
                       note: "Recognized weight files over 100 MB in this folder. Other app data is excluded from this size. Review ownership in Finder.")
            }
        }
        result.models.sort { $0.bytes == $1.bytes ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.bytes > $1.bytes }
        result.phase = nil
        return result
    }
}

// Adapt store-aware measurements to the existing read-only Explorer presentation.
extension AIModelInventory {
    static func explorerResult(_ snapshot: Snapshot, complete: Bool = true) -> LargestStorageFolders.Result {
        let rows = snapshot.models.map { model in
            LargestStorageFolders.Folder(url: model.url, bytes: model.exclusiveBytes ?? model.bytes,
                complete: complete, isDirectory: false, displayName: model.name)
        }
        return LargestStorageFolders.Result(folders: [], complete: complete && snapshot.issues.isEmpty,
            files: rows, modelInventory: snapshot, rootMeasuredBytes: snapshot.measuredBytes,
            sizeSortedItems: rows.sorted { $0.bytes > $1.bytes }, scannedFileCount: rows.count)
    }
}
