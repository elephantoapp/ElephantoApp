import Foundation
import Darwin

/// Apple prices are a versioned, offline snapshot. Never scrape pricing during view rendering.
enum ICloudSavingsPricing {
    struct Plan: Equatable, Sendable {
        let gigabytes: Int64
        let monthlyCents: Int
        var currencyCode = "USD"
        var regionCode = "US"
        var monthlyText: String { ICloudSavingsPricing.region(regionCode).money(monthlyCents) }
        var annualText: String { ICloudSavingsPricing.region(regionCode).money(annualCents) }
        var label: String { gigabytes >= 1_000 ? "\(gigabytes / 1_000) TB" : "\(gigabytes) GB" }
        var annualCents: Int { monthlyCents * 12 }
    }
    /// Apple publishes some regions in USD; language alone never determines billing currency.
    struct RegionPricing: Equatable, Sendable {
        let regionCode: String
        let currencyCode: String
        let monthlyHundredths: [Int]
        let isFallback: Bool
        var regionName: String { Locale(identifier: "en_US").localizedString(forRegionCode: regionCode) ?? regionCode }
        var plans: [Plan] { zip([Int64(50), 200, 2_000, 6_000, 12_000], monthlyHundredths).map {
            Plan(gigabytes: $0.0, monthlyCents: $0.1, currencyCode: currencyCode, regionCode: regionCode)
        } }
        func plan(bytes: Int64) -> Plan? {
            guard bytes > 0 else { return nil }
            return plans.first { bytes <= $0.gigabytes * 1_000_000_000 }
        }
        func money(_ hundredths: Int) -> String {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_" + regionCode)
            formatter.numberStyle = .currency
            formatter.currencyCode = currencyCode
            return formatter.string(from: NSNumber(value: Double(hundredths) / 100)) ?? "\(currencyCode) \(Double(hundredths) / 100)"
        }
    }
    /// Offline snapshot of every explicit Apple row and its Euro pricing group.
    /// Unknown regions fall back to the full US row, including the displayed region/currency.
    static func region(_ identifier: String?) -> RegionPricing {
        let code = identifier?.uppercased() ?? ""
        if let entry = regionalPrices[code] {
            return RegionPricing(regionCode: code, currencyCode: entry.currency, monthlyHundredths: entry.prices, isFallback: false)
        }
        return RegionPricing(regionCode: "US", currencyCode: "USD", monthlyHundredths: [99,299,999,2999,5999], isFallback: true)
    }
    private static let regionalPrices: [String: (currency: String, prices: [Int])] = {
        var rows: [String: (currency: String, prices: [Int])] = [:]
        func add(_ codes: String, _ currency: String, _ prices: [Int]) {
            for code in codes.split(separator: " ") { rows[String(code)] = (currency, prices) }
        }
        add("AI AG AR BZ BM BO KY CR DM DO EC SV GD GT GY HN JM MS NI PA PY LC KN VC TT TC US UY VE VG AF DZ AO BA BW BF CV TD CD SZ GA GM GW IQ JO XK KW LB LR LY MG MW ML MR ME MA MZ NA NE MK OM RW ST RS SC SL TN UA YE BT BN FJ MO MV FM MN MM NR PW PG SB LK TO TM VU", "USD", [99, 299, 999, 2999, 5999])
        add("BS BH KH KG TJ UZ", "USD", [99, 299, 1099, 3299, 6499])
        add("BB SR AZ BJ CM CI GE GH KE MD SN UG ZM ZW NP", "USD", [99, 349, 1199, 3499, 6999])
        add("BR", "BRL", [590, 1990, 6690, 19990, 39990])
        add("CA", "CAD", [129, 399, 1299, 3999, 7999])
        add("CL", "CLP", [99000, 329000, 1099000, 3299000, 6499000])
        add("CO", "COP", [390000, 1290000, 4490000, 12990000, 26990000])
        add("MX", "MXN", [1700, 4900, 17900, 49900, 99900])
        add("PE", "PEN", [390, 1290, 4290, 12990, 25990])
        add("AL", "USD", [119, 359, 1199, 3499, 6999])
        add("AM BY MU CG", "USD", [119, 349, 1199, 3499, 6999])
        add("BG", "BGN", [199, 599, 2099, 6499, 12999])
        add("HR AT BE CY EE FI FR DE GR IE IT LV LT LU MT NL PT SK SI ES", "EUR", [99, 299, 999, 2999, 5999])
        add("CZ", "CZK", [2500, 7900, 24900, 74900, 149000])
        add("DK", "DKK", [900, 2500, 8900, 26900, 54900])
        add("EG", "EGP", [4999, 17999, 59999, 179999, 359999])
        add("HU", "HUF", [39900, 129000, 449000, 1299000, 2699000])
        add("IS", "USD", [119, 369, 1199, 3499, 6999])
        add("IL", "ILS", [390, 1190, 3990, 11990, 23990])
        add("NG", "NGN", [130000, 450000, 1490000, 3990000, 6690000])
        add("NO", "NOK", [1200, 3900, 12900, 39900, 79900])
        add("PL", "PLN", [499, 1499, 4999, 14999, 29999])
        add("QA", "QAR", [369, 1099, 3699, 10999, 21999])
        add("RO", "RON", [499, 1499, 4999, 14999, 29999])
        add("RU", "RUB", [5900, 14900, 59900, 349000, 699000])
        add("SA", "SAR", [399, 1299, 4499, 12999, 26999])
        add("ZA", "ZAR", [1499, 5999, 19999, 59999, 119999])
        add("SE", "SEK", [1200, 3900, 12900, 39900, 79900])
        add("CH", "CHF", [100, 300, 1000, 3000, 6000])
        add("TZ", "TZS", [250000, 890000, 2990000, 8990000, 17990000])
        add("TR", "TRY", [4999, 16999, 54999, 169999, 339999])
        add("AE", "AED", [399, 1199, 3999, 11999, 23999])
        add("GB", "GBP", [99, 299, 899, 2699, 5499])
        add("AU", "AUD", [149, 449, 1499, 4499, 8999])
        add("CN", "CNY", [600, 2100, 6800, 19800, 39800])
        add("HK", "HKD", [800, 2300, 7800, 23800, 46800])
        add("IN", "INR", [7500, 21900, 74900, 299900, 590000])
        add("ID", "IDR", [1500000, 5900000, 19900000, 59900000, 119900000])
        add("JP", "JPY", [18000, 54000, 180000, 550000, 1100000])
        add("KZ", "KZT", [49900, 149000, 499000, 1499000, 2999000])
        add("LA", "USD", [99, 329, 1099, 3299, 6499])
        add("MY", "MYR", [390, 1190, 4490, 12990, 26990])
        add("NZ", "NZD", [199, 599, 1999, 5999, 11999])
        add("PK", "PKR", [20000, 80000, 250000, 890000, 1790000])
        add("PH", "PHP", [5900, 19900, 69900, 199000, 399000])
        add("KR", "KRW", [110000, 440000, 1400000, 4400000, 8800000])
        add("SG", "SGD", [148, 398, 1398, 4298, 8498])
        add("TW", "TWD", [3000, 9000, 30000, 90000, 179000])
        add("TH", "THB", [3500, 9900, 39900, 119000, 239000])
        add("VN", "VND", [2500000, 8900000, 29900000, 89900000, 179900000])
        return rows
    }()
    static let plans = [Plan(gigabytes: 50, monthlyCents: 99), Plan(gigabytes: 200, monthlyCents: 299),
                        Plan(gigabytes: 2_000, monthlyCents: 999), Plan(gigabytes: 6_000, monthlyCents: 2999),
                        Plan(gigabytes: 12_000, monthlyCents: 5999)]
    static func plan(bytes: Int64) -> Plan? {
        guard bytes > 0 else { return nil }
        return plans.first { bytes <= $0.gigabytes * 1_000_000_000 }
    }
    static func size(_ bytes: Int64) -> String { bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

struct RetainedSavingsMeasurement: Codable, Equatable, Sendable {
    var liveBytes: Int64 = 0
    var archiveBytes: Int64 = 0
    var complete = true
    var localDestinationsOnly = true
    var scanPending = false
    var issues: [String] = []
    var totalBytes: Int64 { liveBytes + archiveBytes }
    var plan: ICloudSavingsPricing.Plan? { complete ? ICloudSavingsPricing.plan(bytes: totalBytes) : nil }
    var canEstimateFeeAvoided: Bool { complete && localDestinationsOnly && plan != nil }
}

/// Metadata-only, cancellation-aware measurement of retained copies, never transferred traffic.
/// A single budget covers every plan; an incomplete/offline scope cannot produce a price claim.
enum RetainedSavingsReader {
    static let pendingMessage = "Measurement is still in progress."
    struct Request: Sendable, Equatable {
        struct Destination: Sendable, Equatable {
            let target: String
            let includesLive: Bool
            let lineage: BackupArchiveLineage?
        }
        let id: String
        let name: String
        let destinations: [Destination]
    }
    struct Snapshot: Codable, Sendable {
        var individual: [String: RetainedSavingsMeasurement]
        var overall: RetainedSavingsMeasurement
        var measuredAt: Date
        /// A separately scoped, deduplicated comparison for the fully measured plans.
        var measuredOverall: RetainedSavingsMeasurement? = nil
        func hasSameMeasurements(as other: Self) -> Bool {
            individual == other.individual && overall == other.overall && measuredOverall == other.measuredOverall
        }
    }
    static func requests(_ schedules: [InstalledSchedule]) -> [Request] {
        schedules.map { schedule in
            Request(id: schedule.id, name: URL(fileURLWithPath: schedule.config.source).lastPathComponent,
                destinations: schedule.config.destinationTargets.map { target in
                    .init(target: target, includesLive: !schedule.config.isArchiveOnly,
                          lineage: schedule.config.archiveDestinations?[target])
                })
        }
    }
    /// The limits apply to each batch, rather than permanently truncating the retained stock.
    /// The synchronous entry point is used by metadata tests; app reads yield between batches.
    static func read(_ requests: [Request], maximumEntries: Int = 200_000,
                     maximumDuration: TimeInterval = 10) -> Snapshot {
        let cursor = Cursor(requests)
        guard maximumEntries > 0, maximumDuration > 0 else { return cursor.snapshot() }
        while !cursor.isFinished && !Task.isCancelled {
            autoreleasepool { cursor.advance(maximumEntries: maximumEntries, maximumDuration: maximumDuration) }
        }
        return cursor.snapshot()
    }

    static func readAll(_ requests: [Request], maximumEntries: Int = 4_096,
                        maximumDuration: TimeInterval = 0.1,
                        preferredID: String? = nil,
                        onProgress: (@Sendable (Snapshot) async -> Void)? = nil) async -> Snapshot {
        let ordered = preferredID.flatMap { preferred in requests.first(where: { $0.id == preferred }) }
            .map { preferred in [preferred] + requests.filter { $0.id != preferred.id } } ?? requests
        let cursor = Cursor(ordered)
        guard maximumEntries > 0, maximumDuration > 0 else { return cursor.snapshot() }
        var lastPublication = -Double.infinity
        while !cursor.isFinished && !Task.isCancelled {
            autoreleasepool { cursor.advance(maximumEntries: maximumEntries, maximumDuration: maximumDuration) }
            if cursor.isFinished {
                let result = cursor.snapshot()
                if !Task.isCancelled { await onProgress?(result) }
                return result
            }
            if let onProgress, !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                if cursor.publishImmediately || now - lastPublication >= 0.5 {
                    await onProgress(cursor.snapshot())
                    lastPublication = now
                }
            }
            await Task.yield()
        }
        return cursor.snapshot()
    }

    /// Owned by one read task. The enumerator, device/inode sets and completed branches
    /// survive a batch boundary; cancellation releases them when that owner returns.
    final class Cursor {
        private struct DirectoryJob {
            let planID: String
            let url: URL
            let archive: Bool
            let useBulk: Bool
        }
        private let requests: [Request]
        private var values: [String: RetainedSavingsMeasurement] = [:]
        private var overall = RetainedSavingsMeasurement()
        private struct FileIdentity: Hashable { let device: dev_t; let inode: ino_t }
        private struct FileFact { let bytes: Int64; let archive: Bool }
        // Overall includes pending plans. Price only the deduplicated, completed subset.
        private var measuredFiles = Set<FileIdentity>()
        private var measuredOverall: RetainedSavingsMeasurement?
        private(set) var publishImmediately = false
        private var reportedIssue = false
        private var globalFiles = Set<FileIdentity>()
        private var finishedPlans = Set<String>()
        // A single parked walk lets short plans finish behind an oversized
        // plan without running multiple scans or losing the open directory position.
        private final class PlanWalk {
            let index: Int
            var destinationIndex = 0
            var jobs: [DirectoryJob] = []
            var nextJob = 0
            var currentJob: DirectoryJob?
            var directories: [DirectoryStream] = []
            var files: [FileIdentity: FileFact] = [:]
            init(_ index: Int) { self.index = index }
        }
        private var walk = PlanWalk(0)
        private var parked: PlanWalk?
        private var nextPlan = 1

        private func startNextPlan() {
            walk = PlanWalk(nextPlan)
            nextPlan += 1
        }

        private final class DirectoryStream {
            static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            let descriptor: Int32
            let identity: FileIdentity
            private var stream: UnsafeMutablePointer<DIR>?
            private var buffer: UnsafeMutableRawPointer?
            private static let capacity = 16_384
            private var remaining = 0
            private var offset = 0
            private static let fields: attrlist = {
                var list = attrlist()
                list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
                list.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(
                    ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID)
                list.fileattr = UInt32(ATTR_FILE_DATALENGTH)
                return list
            }()

            init?(_ descriptor: Int32, expected: FileIdentity? = nil, bulk: Bool) {
                guard descriptor >= 0 else { return nil }
                var info = stat()
                guard fstat(descriptor, &info) == 0 else { close(descriptor); return nil }
                let identity = FileIdentity(device: info.st_dev, inode: info.st_ino)
                guard expected == nil || identity == expected else { close(descriptor); return nil }
                self.descriptor = descriptor
                self.identity = identity
                if bulk && faccessat(descriptor, ".", X_OK, 0) == 0 {
                    buffer = .allocate(byteCount: Self.capacity, alignment: 8)
                } else {
                    stream = fdopendir(descriptor)
                    guard stream != nil else { return nil }
                }
            }
            deinit {
                buffer?.deallocate()
                if let stream { closedir(stream) } else { close(descriptor) }
            }

            // The name borrows the stream's buffer only until the next call.
            // Batch regular file metadata. Directories still use fstatat/openat
            // so mount and firmlink boundaries get their actual device and inode.
            typealias Entry = (name: UnsafePointer<CChar>, length: Int, file: FileIdentity?, size: Int64)
            func next() throws -> Entry? {
                if let stream {
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 { throw POSIXError(.EIO) }
                        return nil
                    }
                    let raw = UnsafeRawPointer(entry)
                    let length = Int(raw.loadUnaligned(fromByteOffset: MemoryLayout<dirent>.offset(of: \.d_namlen)!, as: UInt16.self))
                    let record = Int(raw.loadUnaligned(fromByteOffset: MemoryLayout<dirent>.offset(of: \.d_reclen)!, as: UInt16.self))
                    guard length < record - Cursor.nameOffset else { throw POSIXError(.EIO) }
                    return (raw.advanced(by: Cursor.nameOffset).assumingMemoryBound(to: CChar.self), length, nil, 0)
                }
                guard let buffer else { throw POSIXError(.EIO) }
                if remaining == 0 {
                    var list = Self.fields
                    let count = getattrlistbulk(descriptor, &list, buffer, Self.capacity, UInt64(FSOPT_PACK_INVAL_ATTRS))
                    if count < 0 {
                        // Switch only before consuming the first record. Never
                        // publish a truncated directory if a later batch fails.
                        guard offset == 0, [EINVAL, ENOTSUP, ENOSYS].contains(errno),
                              lseek(descriptor, 0, SEEK_SET) >= 0,
                              let fallback = fdopendir(descriptor) else { throw POSIXError(.EIO) }
                        stream = fallback
                        return try next()
                    }
                    guard count > 0 else { return nil }
                    remaining = Int(count)
                    offset = 0
                }
                // Darwin packs fields in bitmap order on 4-byte boundaries:
                // length, returned set, error, name reference, device, type,
                // file ID and (for regular files) logical data length.
                guard offset <= Self.capacity - 52 else { throw POSIXError(.EIO) }
                let raw = UnsafeRawPointer(buffer.advanced(by: offset))
                let record = Int(raw.loadUnaligned(as: UInt32.self))
                guard record >= 52, record <= Self.capacity - offset else { throw POSIXError(.EIO) }
                offset += record
                remaining -= 1
                let valid = raw.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
                let reference = raw.loadUnaligned(fromByteOffset: 28, as: attrreference_t.self)
                let start = 28 + Int(reference.attr_dataoffset)
                let size = Int(reference.attr_length)
                guard valid.commonattr & UInt32(ATTR_CMN_NAME) != 0, start >= 52,
                      size > 0, size <= record - start else { throw POSIXError(.EIO) }
                let name = raw.advanced(by: start).assumingMemoryBound(to: CChar.self)
                let required = UInt32(ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_FILEID)
                guard raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self) == 0,
                      valid.commonattr & required == required, valid.fileattr & UInt32(ATTR_FILE_DATALENGTH) != 0,
                      raw.loadUnaligned(fromByteOffset: 40, as: UInt32.self) == 1, start >= 60 else {
                    return (name, size - 1, nil, 0)
                }
                let key = FileIdentity(device: raw.loadUnaligned(fromByteOffset: 36, as: dev_t.self),
                                       inode: raw.loadUnaligned(fromByteOffset: 44, as: ino_t.self))
                return (name, size - 1, key, raw.loadUnaligned(fromByteOffset: 52, as: Int64.self))
            }
        }
        private(set) var isFinished = false

        init(_ requests: [Request]) {
            self.requests = requests
            for request in requests { values[request.id] = .init() }
        }
        private func reportFirstIssue() {
            guard !reportedIssue else { return }
            reportedIssue = true
            publishImmediately = true
        }
        private func issue(_ message: String, planID: String) {
            reportFirstIssue()
            values[planID, default: .init()].complete = false
            if !values[planID, default: .init()].issues.contains(message) {
                values[planID, default: .init()].issues.append(message)
            }
        }
        private func classifyStorage(_ url: URL, planID: String) -> Bool {
            var ancestor = url.resolvingSymlinksInPath()
            let cloud = ancestor.path.contains("/Library/Mobile Documents/") || ancestor.path.contains("/Library/CloudStorage/")
            while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
                ancestor.deleteLastPathComponent()
            }
            let properties = try? ancestor.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey])
            let local = properties?.volumeIsLocal == true && properties?.isUbiquitousItem != true && !cloud
            values[planID, default: .init()].localDestinationsOnly = values[planID, default: .init()].localDestinationsOnly && local
            if !local {
                reportFirstIssue()
                let message = "Cloud or network storage fees are not known to Elephanto."
                if !values[planID, default: .init()].issues.contains(message) { values[planID, default: .init()].issues.append(message) }
            }
            return local
        }
        private func prepare(_ destination: Request.Destination, planID: String) {
            let target = URL(fileURLWithPath: destination.target).standardizedFileURL
            if destination.includesLive {
                if BackupSafety.savedVolumeIsMounted(for: target.path),
                   (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let canonical = target.resolvingSymlinksInPath()
                    let local = classifyStorage(canonical, planID: planID)
                    walk.jobs.append(.init(planID: planID, url: canonical, archive: false, useBulk: local))
                } else {
                    values[planID, default: .init()].localDestinationsOnly = false
                    issue("A live backup destination is unavailable.", planID: planID)
                }
            }
            let locations = destination.lineage?.locations ?? [.init(
                root: BackupPaths.archiveRoot(target: destination.target).path,
                identity: BackupPaths.destinationIdentity(destination.target))]
            for location in locations {
                guard !Task.isCancelled else { return }
                // Archive locations have their own mounted-volume/identity checks. A missing
                // live folder must not prevent reading a separate, still-accessible archive.
                guard BackupPaths.archiveLocationIsAvailable(location) else {
                    issue("An archive storage location is unavailable.", planID: planID); continue
                }
                let root = URL(fileURLWithPath: location.root)
                _ = classifyStorage(root, planID: planID)
                if FileManager.default.fileExists(atPath: root.path) {
                    do { _ = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) }
                    catch { issue("An archive storage location could not be read.", planID: planID); continue }
                }
                let oneLocation = BackupArchiveLineage(folder: nil, identity: location.identity, locations: [location])
                for directory in BackupPaths.archiveDirectories(target: destination.target, lineage: oneLocation) {
                    walk.jobs.append(.init(planID: planID, url: directory, archive: true, useBulk: false))
                }
            }
        }
        // Directory entries have variable-length records. Use the original
        // bounded name bytes for fstatat/openat, without building a URL or
        // looking up the entire parent path for every retained file.
        private static let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name)!
        private func readEntry(_ directory: DirectoryStream, job: DirectoryJob) {
            let item: DirectoryStream.Entry
            do {
                guard let next = try directory.next() else {
                    walk.directories.removeLast()
                    return
                }
                item = next
            } catch {
                issue(job.archive ? "Some retained archives are unreadable." : "Some retained contents are unreadable.", planID: job.planID)
                walk.directories.removeLast()
                return
            }
            let name = item.name, length = item.length
            guard length > 0, length < Int(MAXPATHLEN),
                  strnlen(name, length + 1) == length, memchr(name, 47, length) == nil else {
                issue("Some retained files could not be measured.", planID: job.planID); return
            }
            if name[0] == 46 && (length == 1 || (length == 2 && name[1] == 46)) { return }
            if job.archive {
                guard let component = String(validatingUTF8: name) else {
                    issue("Some retained archives are unreadable.", planID: job.planID); return
                }
                guard ArchiveCrypto.isArchive(job.url.appendingPathComponent(component, isDirectory: false)) else { return }
            }
            if let key = item.file {
                record(key, bytes: item.size, job: job)
                return
            }
            var info = stat()
            guard fstatat(directory.descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                issue("Some retained files could not be measured.", planID: job.planID); return
            }
            let key = FileIdentity(device: info.st_dev, inode: info.st_ino)
            if !job.archive, (info.st_mode & S_IFMT) == S_IFDIR {
                guard !walk.directories.contains(where: { $0.identity == key }),
                      let child = DirectoryStream(openat(directory.descriptor, name, DirectoryStream.flags), expected: key,
                                                  bulk: job.useBulk && walk.directories.count < 16 && key.device == directory.identity.device) else {
                    issue("Some retained contents are unreadable.", planID: job.planID); return
                }
                walk.directories.append(child)
                return
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else { return }
            record(key, bytes: Int64(info.st_size), job: job)
        }
        private func record(_ key: FileIdentity, bytes: Int64, job: DirectoryJob) {
            guard bytes >= 0 else { issue("Some retained sizes are unavailable.", planID: job.planID); return }
            guard walk.files[key] == nil else { return }
            guard values[job.planID, default: .init()].totalBytes <= Int64.max - bytes,
                  overall.totalBytes <= Int64.max - bytes else {
                issue("Retained size exceeds the supported range.", planID: job.planID); return
            }
            walk.files[key] = FileFact(bytes: bytes, archive: job.archive)
            if job.archive { values[job.planID, default: .init()].archiveBytes += bytes }
            else { values[job.planID, default: .init()].liveBytes += bytes }
            if globalFiles.insert(key).inserted {
                if job.archive { overall.archiveBytes += bytes } else { overall.liveBytes += bytes }
            }
        }
        private func finishPlan(_ id: String) -> Bool {
            guard let value = values[id], value.complete else { return true }
            if nextPlan == requests.count, parked == nil, !reportedIssue {
                // All plans succeeded. The global deduplicated union is exact.
                measuredOverall = overall
                return true
            }
            var measured = measuredOverall ?? RetainedSavingsMeasurement()
            let hadEstimate = measured.canEstimateFeeAvoided
            measured.localDestinationsOnly = measured.localDestinationsOnly && value.localDestinationsOnly
            for (key, fact) in walk.files {
                guard !Task.isCancelled else { return false }
                guard measuredFiles.insert(key).inserted else { continue }
                if fact.archive { measured.archiveBytes += fact.bytes }
                else { measured.liveBytes += fact.bytes }
            }
            measuredOverall = measured
            if !hadEstimate && measured.canEstimateFeeAvoided { publishImmediately = true }
            return true
        }
        func advance(maximumEntries: Int, maximumDuration: TimeInterval) {
            publishImmediately = false
            let started = ProcessInfo.processInfo.systemUptime
            var entries = 0
            while !Task.isCancelled, !publishImmediately, entries < maximumEntries,
                  maximumDuration > 0 {
                // Sample the clock per group of metadata records, and always at
                // directory transitions. Cancellation still runs on every entry.
                if entries % 64 == 0 || walk.directories.isEmpty,
                   ProcessInfo.processInfo.systemUptime - started >= maximumDuration { break }
                if let directory = walk.directories.last, let job = walk.currentJob {
                    entries += 1
                    readEntry(directory, job: job)
                    continue
                }
                if walk.nextJob < walk.jobs.count {
                    let job = walk.jobs[walk.nextJob]; walk.nextJob += 1; walk.currentJob = job
                    if let root = DirectoryStream(open(job.url.path, DirectoryStream.flags), bulk: job.useBulk) {
                        walk.directories.append(root)
                    } else {
                        issue("The retained copy could not be measured.", planID: job.planID)
                    }
                    continue
                }
                walk.currentJob = nil
                walk.jobs.removeAll(keepingCapacity: true); walk.nextJob = 0
                guard walk.index < requests.count else { isFinished = true; return }
                let request = requests[walk.index]
                if request.destinations.isEmpty {
                    values[request.id, default: .init()].localDestinationsOnly = false
                    issue("No backup destination is configured.", planID: request.id)
                }
                if walk.destinationIndex < request.destinations.count {
                    let destination = request.destinations[walk.destinationIndex]; walk.destinationIndex += 1
                    prepare(destination, planID: request.id)
                } else {
                    guard finishPlan(request.id) else { return }
                    finishedPlans.insert(request.id)
                    if nextPlan < requests.count {
                        if walk.index == 0 { publishImmediately = true }
                        startNextPlan()
                    } else if let parked {
                        walk = parked
                        self.parked = nil
                        // Publish the short plans before resuming a long traversal.
                        publishImmediately = true
                    } else {
                        walk.files = [:]
                        isFinished = true
                        return
                    }
                }
            }
            // Never interrupt the preferred plan. Bound retained state to one
            // unfinished slice and avoid parking deep descriptor stacks.
            if !publishImmediately, !Task.isCancelled, parked == nil,
               walk.index > 0, nextPlan < requests.count,
               !walk.directories.isEmpty, walk.directories.count <= 16 {
                parked = walk
                startNextPlan()
            }
        }
        func snapshot() -> Snapshot {
            var individual = values
            var combined = overall
            var issues = Set<String>()
            for request in requests {
                if !finishedPlans.contains(request.id) {
                    individual[request.id, default: .init()].complete = false
                    individual[request.id, default: .init()].scanPending = true
                    individual[request.id, default: .init()].issues.append(Task.isCancelled ? "Measurement cancelled." : RetainedSavingsReader.pendingMessage)
                }
                let value = individual[request.id, default: .init()]
                combined.complete = combined.complete && value.complete
                combined.scanPending = combined.scanPending || value.scanPending
                combined.localDestinationsOnly = combined.localDestinationsOnly && value.localDestinationsOnly
                issues.formUnion(value.issues)
            }
            combined.issues = issues.sorted()
            return Snapshot(individual: individual, overall: combined, measuredAt: Date(), measuredOverall: measuredOverall)
        }
    }
}

/// Profile-local durable receipts. Only confirmed moved bytes are counted, including a known
/// partial success. Operation IDs make repeated completion delivery idempotent across restarts.
struct CacheCleanupSavingsLedger {
    static let displayTitle = "Cache Cleaned Till Date by Elephanto"
    struct Receipt: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let date: Date
        let bytes: Int64
        let complete: Bool
        let folders: Int
        var skippedFolders: Int? = nil
        var incompleteFolders: Int? = nil
        var disposition: String? = nil
        var timing: PersonalCacheCleanupTiming? = nil
    }
    struct History: Codable, Equatable, Sendable {
        var version = 1
        var receipts: [Receipt] = []
        var totalBytes: Int64 { receipts.reduce(0) { $0 + $1.bytes } }
        var hasIncompleteMeasurement: Bool { receipts.contains { !$0.complete } }
    }
    static let didChange = Notification.Name("ElephantoCacheCleanupSavingsChanged")
    let url: URL
    static func url(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Elephanto/cache-cleanup-savings.json")
    }
    func read() throws -> History {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return History() }
            throw POSIXError(.EIO)
        }
        return try ElephantoLogFile.withLock(at: url, exclusive: false) { try load() }
    }
    @discardableResult func record(operation: UUID, result: PersonalCacheCleanResult, date: Date = Date()) throws -> History {
        guard result.cleanedBytes > 0 else { return try read() }
        return try ElephantoLogFile.withLock(at: url) {
            var history = try load()
            guard !history.receipts.contains(where: { $0.id == operation }) else { return history }
            guard history.totalBytes <= Int64.max - result.cleanedBytes else { throw POSIXError(.EOVERFLOW) }
            history.receipts.append(.init(id: operation, date: date, bytes: result.cleanedBytes,
                                         complete: result.cleanedSizeComplete, folders: result.cleanedFolders,
                                         skippedFolders: result.skippedFolders, incompleteFolders: result.incompleteFolders,
                                         disposition: "movedToTrash", timing: result.timing))
            let data = try JSONEncoder().encode(history)
            try ElephantoLogFile.write(String(decoding: data, as: UTF8.self), to: url)
            NotificationCenter.default.post(name: Self.didChange, object: url)
            return history
        }
    }
    /// Mutation receipts are committed before view reconciliation. Add its
    /// measured tail later without duplicating bytes or replacing the receipt.
    func recordTiming(operation: UUID, timing: PersonalCacheCleanupTiming) throws {
        try ElephantoLogFile.withLock(at: url) {
            var history = try load()
            guard let index = history.receipts.firstIndex(where: { $0.id == operation }) else { return }
            history.receipts[index].timing = timing
            let data = try JSONEncoder().encode(history)
            try ElephantoLogFile.write(String(decoding: data, as: UTF8.self), to: url)
        }
    }
    private func load() throws -> History {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return History() }
            throw POSIXError(.EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_size < 64_000_000 else { throw POSIXError(.EACCES) }
        let history = try JSONDecoder().decode(History.self, from: Data(contentsOf: url))
        guard history.version == 1, Set(history.receipts.map(\.id)).count == history.receipts.count else { throw POSIXError(.EINVAL) }
        var total: Int64 = 0
        for receipt in history.receipts {
            guard receipt.bytes > 0, total <= Int64.max - receipt.bytes else { throw POSIXError(.EINVAL) }
            total += receipt.bytes
        }
        return history
    }
}

/// A small, profile-local display cache. A saved snapshot is a previous measurement,
/// never evidence that an offline destination is currently available. Every cold/revised
/// visit refreshes it in the background; only a same-revision, recent memory hit is fresh.
struct RetainedSavingsStoredSnapshot {
    private struct Envelope: Codable {
        var version = 1
        let scope: String
        let snapshot: RetainedSavingsReader.Snapshot
    }
    let url: URL
    static func url(ledgerURL: URL) -> URL {
        ledgerURL.deletingLastPathComponent().appendingPathComponent("retained-savings-cache.json")
    }
    func read(_ requests: [RetainedSavingsReader.Request], now: Date = Date()) -> RetainedSavingsReader.Snapshot? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_size < 2_000_000,
              let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Envelope.self, from: data), saved.version == 1,
              saved.scope == String(describing: requests), !saved.snapshot.overall.scanPending,
              now.timeIntervalSince(saved.snapshot.measuredAt) >= 0,
              now.timeIntervalSince(saved.snapshot.measuredAt) < 7 * 24 * 60 * 60,
              Set(saved.snapshot.individual.keys) == Set(requests.map(\.id)),
              (Array(saved.snapshot.individual.values) + [saved.snapshot.overall] + [saved.snapshot.measuredOverall].compactMap { $0 }).allSatisfy({
                  $0.liveBytes >= 0 && $0.archiveBytes >= 0 && $0.liveBytes <= Int64.max - $0.archiveBytes && !$0.scanPending
              }) else { return nil }
        return saved.snapshot
    }
    func write(_ snapshot: RetainedSavingsReader.Snapshot, requests: [RetainedSavingsReader.Request]) throws {
        guard !snapshot.overall.scanPending else { return }
        let data = try JSONEncoder().encode(Envelope(scope: String(describing: requests), snapshot: snapshot))
        guard data.count < 2_000_000 else { return }
        try ElephantoLogFile.withLock(at: url) {
            try ElephantoLogFile.write(String(decoding: data, as: UTF8.self), to: url)
        }
    }
}

/// Bounded metadata cache prevents dashboard revisits from repeating a full walk.
/// Filesystem enumeration always runs on a utility task, outside the main actor.
actor RetainedSavingsCache {
    static let shared = RetainedSavingsCache()
    private var entries: [String: (TimeInterval, RetainedSavingsReader.Snapshot)] = [:]
    private func key(_ requests: [RetainedSavingsReader.Request], revision: String, cacheURL: URL?) -> String {
        (cacheURL?.path ?? "") + String(describing: requests) + revision
    }
    func cached(_ requests: [RetainedSavingsReader.Request], revision: String, cacheURL: URL) -> RetainedSavingsReader.Snapshot? {
        if let cached = entries[key(requests, revision: revision, cacheURL: cacheURL)],
           ProcessInfo.processInfo.systemUptime - cached.0 < 7 * 24 * 60 * 60 { return cached.1 }
        return RetainedSavingsStoredSnapshot(url: cacheURL).read(requests)
    }
    func read(_ requests: [RetainedSavingsReader.Request], revision: String, refresh: Bool,
              cacheURL: URL? = nil, preferredID: String? = nil,
              onProgress: (@Sendable (RetainedSavingsReader.Snapshot) async -> Void)? = nil) async -> RetainedSavingsReader.Snapshot {
        let key = key(requests, revision: revision, cacheURL: cacheURL)
        let now = ProcessInfo.processInfo.systemUptime
        // The card consumes one ordered stream, including the terminal value
        // even when a recent memory hit avoids a worker and a filesystem walk.
        if !refresh, let cached = entries[key], now - cached.0 < 60 {
            if !Task.isCancelled { await onProgress?(cached.1) }
            return cached.1
        }
        let worker = Task.detached(priority: .utility) {
            await RetainedSavingsReader.readAll(requests, preferredID: preferredID, onProgress: onProgress)
        }
        let measured = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled && !measured.overall.scanPending {
            if entries.count >= 4, let oldest = entries.min(by: { $0.value.0 < $1.value.0 })?.key { entries.removeValue(forKey: oldest) }
            entries[key] = (ProcessInfo.processInfo.systemUptime, measured)
            // A cache-write failure cannot erase a successful measurement or cleanup history.
            if let cacheURL { try? RetainedSavingsStoredSnapshot(url: cacheURL).write(measured, requests: requests) }
        }
        return measured
    }
}
