import SwiftUI
import Foundation

/// Dashboard presentation preference shared by its host, Settings and reset.
enum DashboardCopiedDataVisibility {
    static let preferenceKey = "dashboardShowCopiedData"
    static let defaultEnabled = true
}

/// Recorded logical file-copy bytes, never source size, retained storage or wire traffic.
enum DashboardCopiedData {
    enum Period: Int, CaseIterable, Identifiable, Sendable {
        case week = 7, month = 30, quarter = 90, halfYear = 180, year = 365
        var id: Int { rawValue }
        // 1Y is a rolling365 calendar-day window including today, even across
        // leap days and DST; it is not a fixed number of elapsed seconds.
        var title: String { "Last \(rawValue) days" }
        var compactTitle: String { self == .year ? "1Y" : "\(rawValue)D" }
        static var maximumDays: Int { allCases.map(\.rawValue).max() ?? 365 }
    }
    struct Plan: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let destinationName: String
        let sourcePath: String
        let destinationPath: String
        let directory: URL
        let revision: UInt64
        init(request: DashboardDataStore.Request) {
            id = request.schedule.id
            name = URL(fileURLWithPath: request.schedule.config.source).lastPathComponent
            destinationName = URL(fileURLWithPath: request.schedule.config.target).lastPathComponent
            sourcePath = request.schedule.config.source; destinationPath = request.schedule.config.target
            directory = request.logDirectory
            revision = request.revision
        }
        init(id: String, name: String, destinationName: String = "", sourcePath: String = "",
             destinationPath: String = "", directory: URL, revision: UInt64 = 0) {
            self.id = id; self.name = name; self.destinationName = destinationName
            self.sourcePath = sourcePath; self.destinationPath = destinationPath
            self.directory = directory; self.revision = revision
        }
    }
    /// A revision changes freshness, not the ownership of a displayed journal.
    static func sameScope(_ first: [Plan], _ second: [Plan]) -> Bool {
        func matches(_ a: Plan, _ b: Plan) -> Bool {
            a.id == b.id && a.name == b.name && a.destinationName == b.destinationName
                && a.sourcePath == b.sourcePath && a.destinationPath == b.destinationPath
                && a.directory == b.directory
        }
        func scopes(_ plans: [Plan]) -> [String: Plan]? {
            var result: [String: Plan] = [:]
            for plan in plans {
                if let previous = result[plan.id], !matches(previous, plan) { return nil }
                result[plan.id] = plan
            }
            return result
        }
        guard let first = scopes(first), let second = scopes(second), first.count == second.count else { return false }
        return first.allSatisfy { id, plan in second[id].map { matches(plan, $0) } ?? false }
    }
    struct History: Sendable {
        let planID: String
        let activity: SyncHistoryCopiedActivity
        let coverageStart: Date?
        let complete: Bool
        let unavailable: Bool
    }
    struct Snapshot: Sendable {
        let plans: [Plan]
        var histories: [History] = []
        var loadedAt: Date
    }
    struct PlanDay: Equatable {
        let id: String
        let name: String
        let bytes: Int64?
        let complete: Bool
        var sizeUnknown: Bool { bytes == nil || (bytes == 0 && !complete) }
        var compactLabel: String {
            guard !sizeUnknown, let bytes else { return "—" }
            let amount = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return complete ? amount : "≥ " + amount
        }
        var color: Color {
            let hash = id.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
            return Color(hue: Double(hash % 10_000) / 10_000, saturation: 0.54, brightness: 0.88)
        }
        var label: String {
            guard let bytes else { return "Size not captured" }
            let amount = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return complete ? amount : bytes == 0 ? "Size not captured" : "At least " + amount
        }
    }
    struct Day: Identifiable, Equatable {
        var id: Date { date }
        let date: Date
        let bytes: Int64?
        let complete: Bool
        var plans: [PlanDay] = []
        var orderedPlans: [PlanDay] {
            func rank(_ plan: PlanDay) -> Int { plan.sizeUnknown ? 2 : (plan.bytes ?? 0) > 0 ? 0 : 1 }
            return plans.sorted { first, second in
                let left = rank(first), right = rank(second)
                if left != right { return left < right }
                if left == 0, first.bytes != second.bytes { return (first.bytes ?? 0) > (second.bytes ?? 0) }
                let names = first.name.localizedStandardCompare(second.name)
                return names == .orderedSame ? first.id < second.id : names == .orderedAscending
            }
        }
        var hoverDetails: String {
            let dateLabel = date.formatted(date: .abbreviated, time: .omitted)
            let rows = plans.map { $0.name + ": " + $0.label }
            return ([dateLabel, "Total: " + label] + rows).joined(separator: "\n")
        }
        var label: String {
            guard let bytes else { return "No recorded copy size" }
            let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return complete ? size : bytes == 0 ? "Size not captured" : "At least " + size
        }
    }
    struct Summary: Equatable {
        let days: [Day]
        let bytes: Int64?
        let complete: Bool
        let unavailable: Bool
        let hasPlans: Bool
        var numericAmount: String? {
            guard let bytes, complete || bytes > 0 else { return nil }
            return bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        var hasLowerBound: Bool { bytes.map { $0 > 0 && !complete } ?? false }
        var showsUnrecordedQualifier: Bool {
            hasPlans && !unavailable && (bytes == nil || (bytes == 0 && !complete))
        }
        var displayAmount: String { showsUnrecordedQualifier ? "0 KB" : numericAmount ?? amount }
        var amount: String {
            guard hasPlans else { return "No plans yet" }
            guard let bytes else { return unavailable ? "History unavailable" : "0 KB · Data not recorded" }
            guard complete || bytes > 0 else { return unavailable ? "History unavailable" : "0 KB · Data not recorded" }
            let value = bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return complete ? value : "At least " + value
        }
        var coverage: String {
            if unavailable { return "Some copy history could not be read" }
            if !hasPlans { return "Add a plan to record copied data" }
            if bytes == nil { return "No measured copy history in this period" }
            return complete ? "Recorded file copies" : "Some copy history is missing."
        }
    }

    /// Canonical destination identity prevents an alias from duplicating one run.
    /// Plan identity and run identity stay separate: repeated copies and distinct
    /// destination copies are real work and are counted again.
    static func normalized(_ original: SyncHistoryStore.Snapshot) -> SyncHistoryStore.Snapshot {
        struct Identity: Hashable {
            let run: String; let date: Date; let destination: String
            let mode: String; let path: String?; let status: String
        }
        func copy(_ record: SyncHistoryRecord, destination: String, uncertain: Bool = false) -> SyncHistoryRecord {
            SyncHistoryRecord(id: record.id, runID: record.runID, date: record.date,
                planName: record.planName, mode: record.mode, destination: destination,
                filePath: record.filePath, sizeBytes: uncertain ? nil : record.sizeBytes,
                status: record.status, detail: uncertain ? "" : record.detail,
                runSizeKind: uncertain ? nil : record.runSizeKind, liveOutcome: uncertain ? nil : record.liveOutcome,
                controlAction: record.controlAction, diagnostic: uncertain ? nil : record.diagnostic,
                skipReason: uncertain ? nil : record.skipReason, globalControlIdentity: record.globalControlIdentity,
                notificationAliasIDs: record.notificationAliasIDs)
        }
        var snapshot = original, seen: [Identity: SyncHistoryRecord] = [:]
        var positions: [Identity: Int] = [:], records: [SyncHistoryRecord] = []
        for record in original.records {
            let destination = record.destination.isEmpty ? "" : BackupPaths.destinationIdentity(record.destination)
            let key = Identity(run: record.runID, date: record.date, destination: destination,
                mode: record.mode.rawValue, path: record.filePath, status: record.status.rawValue)
            if let previous = seen[key] {
                // Only identical accounting observations collapse. A conflicting
                // alias loses its measured amount, never chooses a larger value
                // and mislabels it a lower bound.
                if previous.sizeBytes != record.sizeBytes || previous.runSizeKind != record.runSizeKind
                    || previous.liveOutcome != record.liveOutcome || previous.controlAction != record.controlAction
                    || previous.skipReason != record.skipReason || previous.diagnostic != record.diagnostic
                    || previous.detail != record.detail {
                    snapshot.omittedRecords = snapshot.omittedRecords == Int.max ? Int.max : snapshot.omittedRecords + 1
                    if let index = positions[key] { records[index] = copy(previous, destination: destination, uncertain: true) }
                }
                continue
            }
            seen[key] = record; positions[key] = records.count
            records.append(copy(record, destination: destination))
        }
        snapshot.records = records
        return snapshot
    }

    static func summary(plans: [Plan], snapshot: Snapshot?, selectedID: String?, period: Period,
                        now: Date, calendar: Calendar = .current) -> Summary {
        let selected = Dictionary(plans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            .values.filter { selectedID == nil || $0.id == selectedID }.sorted { $0.id < $1.id }
        let current = snapshot.flatMap { sameScope($0.plans, plans) ? $0 : nil }
        let histories = Dictionary((current?.histories ?? []).map { ($0.planID, $0) }, uniquingKeysWith: { first, _ in first })
        let nameCounts = Dictionary(grouping: selected, by: \.name).mapValues { $0.count }
        let today = calendar.startOfDay(for: now)
        var days: [Day] = [], total: Int64 = 0, measured = false, allComplete = !selected.isEmpty, unavailable = false
        for offset in (0..<period.rawValue).reversed() {
            let date = calendar.date(byAdding: .day, value: -offset, to: today) ?? today
            var bytes: Int64 = 0, dayMeasured = false, complete = !selected.isEmpty
            var contributions: [PlanDay] = []
            for plan in selected {
                let ambiguousName = nameCounts[plan.name, default: 0] > 1
                let label = ambiguousName ? plan.name + " — " + plan.sourcePath + " → " + plan.destinationPath : plan.name
                guard let history = histories[plan.id] else {
                    contributions.append(.init(id: plan.id, name: label, bytes: nil, complete: false))
                    complete = false; continue
                }
                unavailable = unavailable || history.unavailable
                let covered = history.complete && history.coverageStart.map { date >= $0 } == true
                if let size = history.activity.days[date] {
                    contributions.append(.init(id: plan.id, name: label, bytes: size.bytes.flatMap { $0 >= 0 ? $0 : nil },
                        complete: size.complete && covered))
                    if let amount = size.bytes, amount >= 0 {
                        let sum = bytes.addingReportingOverflow(amount)
                        if sum.overflow { complete = false } else { bytes = sum.partialValue; dayMeasured = true }
                    } else { complete = false }
                    complete = complete && size.complete && covered
                } else if covered {
                    contributions.append(.init(id: plan.id, name: label, bytes: 0, complete: true))
                    dayMeasured = true // Readable, untrimmed journal proves no copies on this covered day.
                } else {
                    contributions.append(.init(id: plan.id, name: label, bytes: nil, complete: false))
                    complete = false
                }
            }
            days.append(.init(date: date, bytes: dayMeasured ? bytes : nil, complete: complete, plans: contributions))
            if dayMeasured {
                let sum = total.addingReportingOverflow(bytes)
                if sum.overflow { allComplete = false } else { total = sum.partialValue; measured = true }
            }
            allComplete = allComplete && complete
        }
        return Summary(days: days, bytes: measured ? total : nil, complete: allComplete,
            unavailable: unavailable, hasPlans: !selected.isEmpty)
    }
}

@MainActor
final class DashboardCopiedDataStore: ObservableObject {
    @Published private(set) var snapshot: DashboardCopiedData.Snapshot?
    @Published private(set) var loading = false
    @Published var selectedPlanID: String?
    @Published var period = DashboardCopiedData.Period.month
    private let loader: @Sendable ([DashboardCopiedData.Plan], Date) async -> DashboardCopiedData.Snapshot
    private var requestID = UUID()
    private var activeRead: Task<DashboardCopiedData.Snapshot, Never>?
    init(snapshot: DashboardCopiedData.Snapshot? = nil,
         loader: @escaping @Sendable ([DashboardCopiedData.Plan], Date) async -> DashboardCopiedData.Snapshot) {
        self.snapshot = snapshot; self.loader = loader
    }
    func refresh(_ plans: [DashboardCopiedData.Plan], now: Date) async {
        let id = UUID(); requestID = id
        if let snapshot, !DashboardCopiedData.sameScope(snapshot.plans, plans) { self.snapshot = nil }
        loading = snapshot == nil
        activeRead?.cancel()
        let load = loader
        let task = Task.detached(priority: .utility) { await load(plans, now) }
        activeRead = task
        let next = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard !Task.isCancelled, !task.isCancelled, requestID == id else { return }
        snapshot = next; loading = false; activeRead = nil
    }
}

/// Compact Dashboard strip. Header/profile/notices and existing status filters
/// retain their own layout. All displayed totals and bars share one summary.
struct DashboardCopiedDataCard: View {
    let plans: [DashboardCopiedData.Plan]
    let clock: @MainActor () -> Date
    @StateObject private var store: DashboardCopiedDataStore
    private var selectedPlanID: String? {
        get { store.selectedPlanID }
        nonmutating set { store.selectedPlanID = newValue }
    }
    private var period: DashboardCopiedData.Period {
        get { store.period }
        nonmutating set { store.period = newValue }
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    init(plans: [DashboardCopiedData.Plan], store: DashboardCopiedDataStore,
         clock: @escaping @MainActor () -> Date = { Date() }) {
        self.plans = plans; self.clock = clock
        _store = StateObject(wrappedValue: store)
    }
    private var effectiveSelectedID: String? {
        selectedPlanID.flatMap { id in plans.contains { $0.id == id } ? id : nil }
    }
    private var summary: DashboardCopiedData.Summary {
        DashboardCopiedData.summary(plans: plans, snapshot: store.snapshot, selectedID: effectiveSelectedID,
            period: period, now: store.snapshot?.loadedAt ?? clock())
    }
    private var isLoading: Bool { store.loading || store.snapshot.map { !DashboardCopiedData.sameScope($0.plans, plans) } != false }
    private var ink: Color { accentTheme.foreground(for: scheme) }
    private var secondary: Color { ElephantoSecondaryText.color(for: scheme) }
    private var selectionName: String { plans.first { $0.id == effectiveSelectedID }?.name ?? "All Plans" }
    private let explanation = "Data copied by Live and Snapshot plans. Repeated copies and each destination count separately."

    private func tooltipText(for value: DashboardCopiedData.Summary) -> String {
        let needsCoverage = value.unavailable || !value.hasPlans || value.bytes == nil || !value.complete
        return needsCoverage ? explanation + "\n\n" + value.coverage : explanation
    }

    var body: some View {
        let value = summary
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                totals(value).frame(width: 190, alignment: .leading)
                Rectangle().fill(ElephantoCardBorder.color(for: scheme)).frame(width: 1, height: 86)
                    .accessibilityHidden(true)
                    .background(NativeLayoutMarker("dashboard-copied-divider"))
                graph(value).frame(minWidth: 260)
            }
            VStack(alignment: .leading, spacing: 12) { totals(value); graph(value) }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .elephantoBalancedGlass(radius: 12)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(scheme == .dark ? Color(red: 0.10, green: 0.13, blue: 0.18) : .white)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(ElephantoCardBorder.color(for: scheme)))
        }
        .background(NativeLayoutMarker("dashboard-copied-data-card"))
        .task(id: plans) {
            repeat {
                await store.refresh(plans, now: clock())
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            } while !Task.isCancelled
        }
        .onChange(of: plans.map(\.id)) { ids in
            if let selectedPlanID, !ids.contains(selectedPlanID) { self.selectedPlanID = nil }
        }
        .zIndex(20)
    }
    private func totals(_ value: DashboardCopiedData.Summary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text("Data copied").font(.system(size: 14, weight: .semibold))
                    .background(NativeLayoutMarker("dashboard-copied-heading"))
                ElephantoInfoHelp(text: tooltipText(for: value), label: "About Data copied")
                    .background(NativeLayoutMarker("dashboard-copied-info"))
            }
            .background(NativeLayoutMarker("dashboard-copied-header"))
            ZStack(alignment: .leading) {
                // Keep loading, numeric and unknown values in one native line-height slot.
                Text("0 KB").font(.system(size: 31, weight: .bold))
                    .lineLimit(1).hidden().accessibilityHidden(true).allowsHitTesting(false)
                if isLoading {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Loading…").font(.system(size: 17, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.76)
                            .background(NativeLayoutMarker("dashboard-copied-amount"))
                        Text("Reading recorded copy history")
                            .font(.system(size: 10.5)).foregroundStyle(secondary)
                            .lineLimit(1).minimumScaleFactor(0.76)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(value.displayAmount)
                            .elephantoOdometer(value.numericAmount == nil ? nil : value.bytes.map(Double.init))
                            .font(.system(size: value.numericAmount != nil || value.showsUnrecordedQualifier ? 31 : 17,
                                weight: value.numericAmount != nil || value.showsUnrecordedQualifier ? .bold : .semibold))
                            .lineLimit(1).minimumScaleFactor(0.76)
                            .background(NativeLayoutMarker("dashboard-copied-amount"))
                        if value.showsUnrecordedQualifier {
                            Text("· Data not recorded").font(.system(size: 10.5)).foregroundStyle(secondary)
                                .lineLimit(1).minimumScaleFactor(0.76)
                                .background(NativeLayoutMarker("dashboard-copied-unrecorded"))
                        }
                        if value.hasLowerBound {
                            Text("At least").font(.system(size: 10, weight: .semibold)).foregroundStyle(ink)
                                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                .accessibilityHidden(true)
                                .background(NativeLayoutMarker("dashboard-copied-lower-bound"))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NativeLayoutMarker("dashboard-copied-metric-slot"))
                .accessibilityElement(children: .ignore).accessibilityLabel("Data copied")
                .accessibilityValue(isLoading ? "Loading" : value.amount)
                .accessibilityHint(Text(isLoading ? "Reading recorded copy history" : ""))
                .background(NativeLayoutMarker("dashboard-copied-total"))
            HStack(spacing: 6) {
                planMenu
                Text("· " + period.title).font(.system(size: 10.5)).foregroundStyle(secondary)
                    .fixedSize(horizontal: true, vertical: false).layoutPriority(1)
                    .background(NativeLayoutMarker("dashboard-copied-period-caption"))
            }
        }
    }
    private var planMenu: some View {
        KeyboardMenu(customLabel: true, popoverWidth: 300, choiceSpacing: 2, fitsContent: true) {
            KeyboardButton { selectedPlanID = nil } label: {
                ElephantoPickerChoiceRow(selected: effectiveSelectedID == nil, minimumHeight: 30) {
                    Text("All Plans").foregroundStyle(Color.primary)
                }
            }.buttonStyle(.plain).keyboardControlLabel("Copied data for All Plans")
            ForEach(plans) { plan in
                KeyboardButton { selectedPlanID = plan.id } label: {
                    ElephantoPickerChoiceRow(selected: effectiveSelectedID == plan.id, minimumHeight: 30) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plan.name).foregroundStyle(Color.primary).lineLimit(1)
                            if plans.filter({ $0.name == plan.name }).count > 1 {
                                Text(plan.sourcePath + " → " + plan.destinationPath)
                                    .font(.system(size: 11)).foregroundStyle(secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                }.buttonStyle(.plain)
                    .keyboardControlLabel("Copied data for " + plan.name + ", " + plan.sourcePath + " to " + plan.destinationPath + ", plan " + plan.id)
                    .accessibilityIdentifier("copied-data-plan-" + plan.id)
            }
        } label: {
            HStack(spacing: 6) {
                Text("All Plans").accessibilityHidden(true)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .hidden().allowsHitTesting(false)
            .overlay(alignment: .leading) {
                HStack(spacing: 6) {
                    Text(selectionName).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(ink)
                .padding(.horizontal, 8).frame(height: 25)
                .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 7, surface: .control)
                .background(accentTheme.subtleSurface(for: scheme), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(accentTheme.border(for: scheme).opacity(0.35)))
        }.keyboardControlLabel("Choose copied-data plan").accessibilityValue(selectionName)
            .disabled(plans.isEmpty)
    }
    private func graph(_ value: DashboardCopiedData.Summary) -> some View {
        DashboardCopiedDataGraph(value: value, selectedPlanID: effectiveSelectedID, planIDs: plans.map(\.id).sorted(),
            period: Binding(get: { period }, set: { period = $0 }))
    }
}

/// Painting, pointer hit testing and callout anchoring use the same gap budget.
enum DashboardCopiedChartHitMap {
    static func spacing(width: CGFloat, count: Int, preferred: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0, count > 1 else { return 0 }
        return min(max(0, preferred), width * 0.2 / CGFloat(count - 1))
    }
    static func barHeight(bytes: Int64?, peak: Int64, available: CGFloat) -> CGFloat {
        guard let bytes, bytes > 0, available.isFinite, available > 0 else { return 0 }
        return min(available, max(min(3, available), available * CGFloat(bytes) / CGFloat(max(1, peak))))
    }
    static func dayIndex(at point: CGPoint, in size: CGSize, count: Int, spacing: CGFloat) -> Int? {
        guard count > 0, point.x.isFinite, point.y.isFinite,
              size.width.isFinite, size.height.isFinite, spacing.isFinite,
              size.width > 0, size.height > 0, spacing >= 0,
              point.x >= 0, point.x < size.width, point.y >= 0, point.y < size.height else { return nil }
        let spaces = CGFloat(count - 1) * spacing
        guard spaces.isFinite else { return nil }
        let columnWidth = max(0, (size.width - spaces) / CGFloat(count))
        let pitch = columnWidth + spacing
        guard pitch > 0, pitch.isFinite else { return nil }
        let nearest = floor((point.x + spacing / 2) / pitch)
        guard nearest.isFinite else { return nil }
        if nearest >= CGFloat(count - 1) { return count - 1 }
        return max(0, Int(nearest))
    }
}

/// Paint the reflection inside the column so even narrow days keep their true extent.
struct DashboardCopiedBarGlass: View {
    let tint: Color
    let active: Bool
    let height: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.elephantoLiquidGlass) private var glass
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        let strength = (active ? 0.9 : 0.68) * glass.intensity
        shape.fill(height > 0 ? tint : .clear)
            .overlay {
                if enabled && height >= 6 && glass != .normal && !reduceTransparency && contrast != .increased {
                    shape.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(strength * (scheme == .dark ? 0.58 : 0.66)), location: 0),
                        .init(color: .white.opacity(strength * 0.16), location: 0.32),
                        .init(color: .clear, location: 0.48),
                        .init(color: .black.opacity(strength * 0.15), location: 0.84),
                        .init(color: .white.opacity(strength * 0.20), location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                }
            }
    }
}

/// Keep the shared button's hover, press and focus paint above the glass.
struct DashboardCopiedPeriodGlass: View {
    enum Layer { case track, selection }
    let layer: Layer
    @Environment(\.elephantoAccentTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.elephantoLiquidGlass) private var glass
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let selected = layer == .selection
        let dark = scheme == .dark
        let solid = reduceTransparency || contrast == .increased
        let shape = RoundedRectangle(cornerRadius: selected ? 12 : 14, style: .circular)
        let strength = (selected ? 0.68 : 0.32) * glass.intensity
        ZStack {
            if solid && !selected {
                shape.fill(dark ? Color(red: 0.073, green: 0.099, blue: 0.14) : .white)
            }
            shape.fill(selected ? theme.fill(for: scheme) : theme.subtleSurface(for: scheme))
            if solid {
                shape.strokeBorder(selected ? theme.onFill(for: scheme) : theme.foreground(for: scheme), lineWidth: 1)
            } else if enabled && glass != .normal {
                // Concentrate reflections along the rim, away from the small type.
                shape.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(strength * (dark ? 0.52 : 0.80)), location: 0),
                    .init(color: .clear, location: 0.28),
                    .init(color: .black.opacity(selected ? 0.07 * glass.intensity : 0), location: 0.68),
                    .init(color: .white.opacity(strength * 0.22), location: 1)
                ], startPoint: .top, endPoint: .bottom))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Only an intentional dwell on a single day opens the first pointer callout.
struct DashboardCopiedHoverIntent {
    struct Request: Equatable {
        let id = UUID()
        let date: Date
        let deadline: ContinuousClock.Instant
    }

    private(set) var hoveredDate: Date?
    private var pending: Request?
    private var pendingTickDate: Date?
    static let dwell: Duration = .milliseconds(MeasuredBarHoverTiming.firstTooltipMilliseconds)

    mutating func move(to date: Date, at now: ContinuousClock.Instant, detailsVisible: Bool) -> Request? {
        guard hoveredDate != date else { return nil }
        hoveredDate = date
        pendingTickDate = nil
        pending = detailsVisible ? nil : Request(date: date, deadline: now.advanced(by: Self.dwell))
        return pending
    }

    mutating func end() {
        hoveredDate = nil
        pending = nil
        pendingTickDate = nil
    }

    mutating func prepareTick(for date: Date) {
        pendingTickDate = hoveredDate == date ? date : nil
    }

    mutating func consumeTick(for presentedDate: Date) -> Bool {
        guard pendingTickDate == presentedDate else { return false }
        pendingTickDate = nil
        return true
    }

    func canReveal(_ request: Request, at now: ContinuousClock.Instant) -> Bool {
        pending == request && now >= request.deadline
    }
}

/// The callout is an overlay: its presence never changes card or page layout.
private struct DashboardCopiedDataGraph: View {
    let value: DashboardCopiedData.Summary
    let selectedPlanID: String?
    let planIDs: [String]
    @Binding var period: DashboardCopiedData.Period
    @Environment(\.colorScheme) private var scheme
    @Environment(\.elephantoAccentTheme) private var accentTheme
    @Environment(\.elephantoKeyboardNavigationActive) private var keyboardNavigationActive
    @Environment(\.isEnabled) private var enabled
    @State private var activeDate: Date?
    @State private var detailsPinned = false
    @State private var showsAllCalloutPlans = false
    @State private var hoveringChart = false
    @State private var hoveringCallout = false
    @State private var calloutHoverOwner = UUID()
    @State private var dismissTask: Task<Void, Never>?
    @State private var revealTask: Task<Void, Never>?
    @State private var hoverIntent = DashboardCopiedHoverIntent()
    private var motion = ElephantoMotion()
    private var ink: Color { accentTheme.foreground(for: scheme) }
    private var secondary: Color { ElephantoSecondaryText.color(for: scheme) }
    private var activeDay: DashboardCopiedData.Day? { value.days.first { $0.date == activeDate } }
    private var preferredColumnSpacing: CGFloat { period.rawValue >= 90 ? 2 : 4 }

    var body: some View {
        VStack(spacing: 6) {
            periodPicker
            chart
            HStack {
                Text(value.days.first?.date.formatted(.dateTime.month(.abbreviated).day()) ?? "")
                Spacer()
                Text(value.days.last?.date.formatted(.dateTime.month(.abbreviated).day()) ?? "")
            }.font(.system(size: 10.5)).foregroundStyle(secondary)
        }
        .onChange(of: period) { _ in dismissDetails() }
        .onChange(of: selectedPlanID) { _ in dismissDetails() }
        .onChange(of: planIDs) { _ in dismissDetails() }
        .onChange(of: keyboardNavigationActive) { active in if !active { dismissDetails() } }
        .onExitCommand { dismissDetails() }
        .onChange(of: enabled) { isEnabled in if !isEnabled { dismissDetails() } }
        .onDisappear { dismissDetails() }
        .background(NativeLayoutMarker("dashboard-copied-bars"))
    }

    private let periodWidth: CGFloat = 37
    private let periodSpacing: CGFloat = 2

    private func periodLabel(_ choice: DashboardCopiedData.Period) -> some View {
        Text(choice.compactTitle).font(.system(size: 11, weight: .semibold))
            .frame(width: periodWidth, height: 24)
    }

    // Move only the glass and its ink mask. Leading padding follows layout direction;
    // the five controls and the chart never inherit this animation transaction.
    private func glide<Paint: View>(_ paint: Paint, to index: Int) -> some View {
        paint.frame(width: periodWidth, height: 24)
            .padding(.leading, CGFloat(index) * (periodWidth + periodSpacing))
            .animation(motion.enabled ? .spring(response: 0.24, dampingFraction: 1) : nil, value: index)
            .id(motion.enabled)
    }

    private var periodPicker: some View {
        let choices = DashboardCopiedData.Period.allCases
        let selected = choices.firstIndex(of: period) ?? 1
        return HStack {
            Spacer(minLength: 0)
            HStack(spacing: periodSpacing) {
                ForEach(choices) { choice in
                    KeyboardButton { period = choice } label: {
                        periodLabel(choice).foregroundStyle(ink)
                            .contentShape(Capsule())
                            .background(NativeLayoutMarker("dashboard-copied-period-pill-" + String(choice.rawValue)))
                    }.onHorizontalMove { direction in
                        let index = choices.firstIndex(of: period) ?? 1
                        period = choices[min(max(index + direction, 0), choices.count - 1)]
                    }
                    .buttonStyle(.plain).elephantoClickableShape(cornerRadius: .infinity)
                    .keyboardControlLabel("Copied data for " + choice.title)
                    .accessibilityValue(period == choice ? "Selected" : "Not selected")
                }
            }
            .background(alignment: .leading) {
                glide(DashboardCopiedPeriodGlass(layer: .selection)
                    .background(NativeLayoutMarker("dashboard-copied-period-selection")), to: selected)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay {
                // Contrast follows the pill even while it crosses intermediate labels.
                HStack(spacing: periodSpacing) {
                    ForEach(choices) { choice in periodLabel(choice) }
                }
                .foregroundStyle(accentTheme.onFill(for: scheme))
                .mask(alignment: .leading) { glide(Capsule(style: .circular), to: selected) }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(2).background(DashboardCopiedPeriodGlass(layer: .track))
        }
    }

    private var chart: some View {
        GeometryReader { geometry in
            let peak = max(1, value.days.compactMap(\.bytes).max() ?? 0)
            let columnSpacing = DashboardCopiedChartHitMap.spacing(width: geometry.size.width,
                count: value.days.count, preferred: preferredColumnSpacing)
            KeyboardButton {
                showLatestDay(); detailsPinned.toggle()
            } label: {
                HStack(alignment: .bottom, spacing: columnSpacing) {
                    ForEach(value.days) { day in column(day, peak: peak, height: geometry.size.height - 5) }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(secondary.opacity(0.35)).frame(height: 1).accessibilityHidden(true)
                        .background(NativeLayoutMarker("dashboard-copied-bar-baseline"))
                }.contentShape(Rectangle())
            }
            .customPointerFeedback(showsHandCursor: true, onKeyboardFocus: { showLatestDay() })
            .onHorizontalMove { moveDay($0) }
            .onKeyboardActivate { showLatestDay(); detailsPinned = true }
            .buttonStyle(.plain).elephantoKeyboardFocusable()
            .accessibilityElement(children: .ignore)
            .keyboardControlLabel("Explore daily copied data")
            .accessibilityValue(activeDay?.hoverDetails ?? "Use Left and Right arrows to explore days, Return to keep details, and Escape to close them.")
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    guard enabled, let index = DashboardCopiedChartHitMap.dayIndex(
                        at: point, in: geometry.size, count: value.days.count, spacing: columnSpacing) else {
                        endChartHover()
                        scheduleDismissal()
                        return
                    }
                    let date = value.days[index].date
                    let changedDay = hoverIntent.hoveredDate != date
                    hoveringChart = true
                    dismissTask?.cancel()
                    if changedDay {
                        revealTask?.cancel()
                        let visible = activeDay != nil
                        let request = hoverIntent.move(to: date, at: .now, detailsVisible: visible)
                        if visible {
                            selectHoverDay(date)
                        } else if let request {
                            revealTask = Task { @MainActor in
                                do { try await Task.sleep(until: request.deadline, clock: .continuous) } catch { return }
                                guard enabled, hoveringChart, activeDay == nil,
                                      hoverIntent.canReveal(request, at: .now),
                                      value.days.contains(where: { $0.date == request.date }) else { return }
                                selectHoverDay(request.date)
                            }
                        }
                    }
                case .ended:
                    endChartHover()
                    scheduleDismissal()
                }
            }
            .disabled(value.days.isEmpty)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(NativeLayoutMarker("dashboard-copied-chart-control"))
            .background {
                if activeDay != nil {
                    DashboardCopiedHoverExitMonitor(owner: calloutHoverOwner, tracksPointerExit: !detailsPinned,
                        onBoundaryChange: { outside in
                            if outside {
                                endChartHover()
                                hoveringCallout = false
                                scheduleDismissal()
                            } else {
                                dismissTask?.cancel()
                            }
                        },
                        onKeyboardFocusLeft: dismissDetails)
                }
            }
            .overlay(alignment: .topLeading) {
                if let day = activeDay, let index = value.days.firstIndex(where: { $0.date == day.date }),
                   geometry.size.width >= 24 {
                    let width = min(230, max(0, geometry.size.width))
                    let spacing = columnSpacing
                    let columnWidth = max(0, (geometry.size.width - CGFloat(max(0, value.days.count - 1)) * spacing) / CGFloat(max(1, value.days.count)))
                    let center = (columnWidth + spacing) * CGFloat(index) + columnWidth / 2
                    let left = min(max(0, center - width / 2), max(0, geometry.size.width - width))
                    callout(day, pointer: min(max(center - left, 12), width - 12))
                        .frame(width: width).fixedSize(horizontal: false, vertical: true)
                        .offset(x: left, y: geometry.size.height + 8)
                        .zIndex(30)
                        .task(id: day.date) { @MainActor in
                            // Play only once the visual callout for this pointer day is mounted.
                            // Rapid passes, keyboard selection and click-only reveals are silent.
                            guard !Task.isCancelled, enabled, activeDate == day.date,
                                  hoverIntent.consumeTick(for: day.date) else { return }
                            StorageMapDialSound.play()
                        }
                }
            }
            .modifier(FinderPathCursor(enabled: !value.days.isEmpty))
        }.frame(height: 46).zIndex(30)
    }

    private func column(_ day: DashboardCopiedData.Day, peak: Int64, height: CGFloat) -> some View {
        let active = day.date == activeDate
        let barHeight = DashboardCopiedChartHitMap.barHeight(bytes: day.bytes, peak: peak, available: height)
        return DashboardCopiedBarGlass(tint: accentTheme.fill(for: scheme), active: active, height: barHeight)
            .background(NativeLayoutMarker("dashboard-copied-painted-bar-" + String(day.date.timeIntervalSince1970)))
            .scaleEffect(x: active && motion.enabled ? 1.16 : 1, y: active && motion.enabled ? 1.12 : 1, anchor: .bottom)
            .brightness(active ? 0.08 : 0)
            .animation(motion.feedback, value: active)
            .frame(height: barHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(active ? accentTheme.subtleSurface(for: scheme).opacity(0.7) : .clear)
            .contentShape(Rectangle())
            .background(NativeLayoutMarker("dashboard-copied-day-" + String(day.date.timeIntervalSince1970)))
            .accessibilityHidden(true)
    }

    private func callout(_ day: DashboardCopiedData.Day, pointer: CGFloat) -> some View {
        let orderedPlans = day.orderedPlans
        let displayedPlans = showsAllCalloutPlans ? orderedPlans : Array(orderedPlans.prefix(3))
        let remaining = max(0, orderedPlans.count - 3)
        let moreLabel = showsAllCalloutPlans ? "Show fewer plans" : "Show \(remaining) more " + (remaining == 1 ? "plan" : "plans")
        let panel = scheme == .dark ? Color(red: 0.065, green: 0.08, blue: 0.12) : Color.white
        let primaryInk = scheme == .dark ? Color(white: 0.92) : Color.primary
        let totalInk = scheme == .dark ? Color.white : Color.primary
        let mutedInk = scheme == .dark ? Color(white: 0.69) : secondary
        let unknownInk = scheme == .dark ? Color(white: 0.53) : secondary
        let headerSurface = scheme == .dark ? Color.white.opacity(0.035) : secondary.opacity(0.055)
        let edge = scheme == .dark ? Color.clear : secondary.opacity(0.18)
        let size = day.bytes.flatMap { $0 > 0 || day.complete ? $0 : nil }
        let amount = size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(day.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.system(size: 11)).foregroundStyle(mutedInk)
                    .lineLimit(1).minimumScaleFactor(0.9)
                Spacer(minLength: 0)
                Text(amount.map { day.complete ? $0 : "≥ " + $0 } ?? "—")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(totalInk)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Total: " + day.label)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(headerSurface, in: RoundedRectangle(cornerRadius: 7))
            .background(NativeLayoutMarker("dashboard-copied-callout-header"))
            ElephantoVerticalScrollView {
                VStack(spacing: 7) {
                    ForEach(displayedPlans, id: \.id) { plan in
                        HStack(spacing: 8) {
                            Circle().fill(plan.color).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(plan.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(plan.compactLabel).fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(plan.sizeUnknown ? unknownInk : primaryInk)
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(primaryInk)
                        .accessibilityElement(children: .ignore).accessibilityLabel(plan.name + ": " + plan.label)
                        .background(NativeLayoutMarker("dashboard-copied-callout-plan-" + plan.id))
                    }
                }
            }.frame(height: min(150, CGFloat(displayedPlans.count) * 21))
            if remaining > 0 {
                KeyboardButton {
                    dismissTask?.cancel(); detailsPinned = true
                    showsAllCalloutPlans.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Text(moreLabel).font(.system(size: 10.5, weight: .medium))
                        Image(systemName: showsAllCalloutPlans ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .semibold)).accessibilityHidden(true)
                    }
                    .foregroundStyle(accentTheme.foreground(for: scheme))
                    .frame(maxWidth: .infinity, minHeight: 23)
                    .elephantoBalancedGlass(tint: accentTheme.fill(for: scheme), radius: 6)
                    .background(scheme == .dark ? accentTheme.fill(for: scheme).opacity(0.10) : accentTheme.subtleSurface(for: scheme), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain).elephantoKeyboardFocusable()
                .keyboardControlLabel(moreLabel + " in daily copied data")
                .accessibilityValue(showsAllCalloutPlans ? "Expanded" : "Collapsed")
                .background(NativeLayoutMarker("dashboard-copied-callout-more-plans"))
            }
        }
        .padding(12)
        .background(panel, in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11).strokeBorder(edge, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            CopiedDataCalloutPointer().fill(panel)
                .overlay { CopiedDataCalloutPointer(closesPath: false).stroke(edge, lineWidth: 1) }
                .frame(width: 14, height: 8)
                .background(NativeLayoutMarker("dashboard-copied-callout-pointer"))
                .offset(x: pointer - 7, y: -8).accessibilityHidden(true)
        }
        .shadow(color: .black.opacity(0.2), radius: 12, y: 5)
        .onHover { inside in
            hoveringCallout = inside
            if inside { dismissTask?.cancel() } else { scheduleDismissal() }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Daily copied data details")
        .background(NativeLayoutMarker("dashboard-copied-active-details"))
        .background(NativeLayoutMarker("dashboard-copied-anchored-callout"))
        .background(ElephantoPointerHoverSurface(owner: calloutHoverOwner, cornerRadius: 11))
        .environment(\.elephantoPointerHoverOwner, calloutHoverOwner)
    }

    private func selectHoverDay(_ date: Date) {
        guard date != activeDate else { return }
        hoverIntent.prepareTick(for: date)
        selectDay(date)
    }

    private func selectDay(_ date: Date?) {
        guard activeDate != date else { return }
        showsAllCalloutPlans = false
        activeDate = date
    }
    private func showLatestDay() { if activeDate == nil { selectDay(value.days.last?.date) } }
    private func moveDay(_ direction: Int) {
        guard !value.days.isEmpty else { return }
        let current = value.days.firstIndex { $0.date == activeDate } ?? value.days.count - 1
        selectDay(value.days[min(max(current + direction, 0), value.days.count - 1)].date)
        detailsPinned = true; dismissTask?.cancel()
    }
    private func endChartHover() {
        hoveringChart = false
        hoverIntent.end()
        revealTask?.cancel()
        revealTask = nil
    }

    private func dismissDetails() {
        endChartHover()
        dismissTask?.cancel(); showsAllCalloutPlans = false; activeDate = nil; detailsPinned = false
        hoveringCallout = false
    }
    private func scheduleDismissal() {
        dismissTask?.cancel()
        guard !detailsPinned else { return }
        dismissTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard !hoveringChart, !hoveringCallout, !detailsPinned else { return }
            showsAllCalloutPlans = false; activeDate = nil
        }
    }
}

/// Keep a popup within its chart and keyboard controls. While it is open,
/// observe focus changes in this window. Pointer exit additionally monitors
/// only unpinned details and uses the painted popup bounds.
struct DashboardCopiedHoverExitState {
    private var outside = false

    mutating func update(inChart: Bool, inPopup: Bool) -> Bool? {
        let next = !inChart && !inPopup
        guard next != outside else { return nil }
        outside = next
        return next
    }
}

private struct DashboardCopiedHoverExitMonitor: NSViewRepresentable {
    let owner: UUID
    let tracksPointerExit: Bool
    let onBoundaryChange: (Bool) -> Void
    let onKeyboardFocusLeft: () -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }
    func updateNSView(_ view: PointerView, context: Context) {
        view.owner = owner
        view.onBoundaryChange = onBoundaryChange
        view.onKeyboardFocusLeft = onKeyboardFocusLeft
        view.tracksPointerExit = tracksPointerExit
    }
    static func dismantleNSView(_ view: PointerView, coordinator: ()) { view.stop() }

    final class PointerView: NSView {
        var owner: UUID?
        var tracksPointerExit = false {
            didSet { if oldValue != tracksPointerExit { state = DashboardCopiedHoverExitState() } }
        }
        var onBoundaryChange: ((Bool) -> Void)?
        var onKeyboardFocusLeft: (() -> Void)?
        private var monitor: Any?
        private var focusObserver: NSObjectProtocol?
        private var state = DashboardCopiedHoverExitState()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            window.acceptsMouseMovedEvents = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { [weak self, weak window] event in
                MainActor.assumeIsolated {
                    guard let self, self.tracksPointerExit, let owner = self.owner, let window, window.isVisible else { return }
                    let point = event.locationInWindow
                    let sameWindow = event.window === window
                    let inChart = sameWindow && !self.isHiddenOrHasHiddenAncestor &&
                        self.visibleRect.contains(self.convert(point, from: nil))
                    let inPopup = sameWindow &&
                        ElephantoPointerHoverRegistration.isInsideSurface(at: point, in: window, owner: owner)
                    if let outside = self.state.update(inChart: inChart, inPopup: inPopup) {
                        self.onBoundaryChange?(outside)
                    }
                }
                return event
            }
            focusObserver = NotificationCenter.default.addObserver(forName: .elephantoKeyboardFocusChanged,
                object: window, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated {
                        guard let self, let window = self.window,
                              let target = note.userInfo?["view"] as? NSView, target.window === window else { return }
                        let center = self.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), from: target)
                        let chartFocused = self.bounds.contains(center)
                        // Use ownership, not overlapping rectangles, for controls in the popup.
                        let popupFocused = self.owner != nil && (target as? KeyboardOutlineView)?.pointerHoverOwner == self.owner
                        if !chartFocused && !popupFocused { self.onKeyboardFocusLeft?() }
                    }
                }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
            monitor = nil
            focusObserver = nil
            state = DashboardCopiedHoverExitState()
        }
    }
}

struct CopiedDataCalloutPointer: Shape {
    var closesPath = true
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            if closesPath { path.closeSubpath() }
        }
    }
}
