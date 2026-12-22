import SwiftUI
import AppKit

/// Existing calendar affordance with a small cost badge; its click target and label stay intact.
struct CalendarSavingsIcon: View {
    var size: CGFloat = 16
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Image(systemName: "calendar")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(scheme == .dark ? Color.white : Color.secondary)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "dollarsign.circle.fill")
                    .symbolRenderingMode(.palette).foregroundStyle(.white, Color.blue)
                    .font(.system(size: size * 0.70, weight: .semibold))
                    .background(Circle().fill(scheme == .dark ? Color(red: 0.08, green: 0.10, blue: 0.14) : .white))
                    .offset(x: size * 0.23, y: size * 0.14)
            }
            .padding(.trailing, size * 0.20).accessibilityHidden(true)
    }
}

/// Currency and an upward savings trend with separate, readable strokes.
struct EstimatedSavingsIcon: View {
    var body: some View {
        HStack(spacing: 1.5) {
            Image(systemName: "dollarsign").resizable().scaledToFit()
                .frame(width: 6, height: 12)
            Image(systemName: "chart.line.uptrend.xyaxis").resizable().scaledToFit()
                .frame(width: 12.5, height: 14)
        }.frame(width: 20, height: 20).accessibilityHidden(true)
    }
}

private struct CalendarSavingsDismissKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}
extension EnvironmentValues {
    var dismissCalendarSavings: (() -> Void)? {
        get { self[CalendarSavingsDismissKey.self] }
        set { self[CalendarSavingsDismissKey.self] = newValue }
    }
}

/// Presentation of measured plan states; never changes retained bytes or price eligibility.
struct SavingsMeasurementSummary {
    struct Plan: Identifiable, Equatable {
        let id: String
        let name: String
        let detail: String?
    }
    let total: Int
    let measured: Int
    let measuring: [Plan]
    let needsAttention: [Plan]
    var fraction: Double { total > 0 ? Double(measured) / Double(total) : 0 }
    var countText: String { "\(measured) of \(total) measured" }

    init(requests: [RetainedSavingsReader.Request], snapshot: RetainedSavingsReader.Snapshot?) {
        total = requests.count
        var completeCount = 0
        var pending: [Plan] = []
        var attention: [Plan] = []
        for request in requests {
            let value = snapshot?.individual[request.id]
            if value?.complete == true { completeCount += 1; continue }
            let isPending = value?.scanPending == true
                || (value == nil && (snapshot == nil || snapshot?.overall.scanPending == true))
            let detail = value?.issues.first { $0 != RetainedSavingsReader.pendingMessage }
            let plan = Plan(id: request.id, name: request.name,
                detail: detail ?? (isPending ? nil : "Not fully measured. Refresh to try again."))
            if isPending { pending.append(plan) } else { attention.append(plan) }
        }
        measured = completeCount; measuring = pending; needsAttention = attention
    }
}

/// Render the same fraction as the count in this transaction. The native
/// linear indicator can otherwise animate through a previous partial count.
private struct SavingsMeasurementProgressStyle: ProgressViewStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        let fraction = min(1, max(0, configuration.fractionCompleted ?? 0))
        return GeometryReader { geometry in
            Capsule().fill(tint.opacity(0.14))
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: geometry.size.width * fraction)
                }
        }
        .frame(height: 8)
        .transaction { $0.animation = nil }
    }
}

struct ElephantoSavingsCard: View {
    let requests: [RetainedSavingsReader.Request]
    let selectedID: String
    let ledgerURL: URL
    /// Changes after backup completion/configuration changes, not when the selected calendar day changes.
    var revision: String = ""
    var wide = false
    var initialSnapshot: RetainedSavingsReader.Snapshot? = nil
    var initialHistory: CacheCleanupSavingsLedger.History? = nil
    var measurementReader: (@Sendable () async -> RetainedSavingsReader.Snapshot)? = nil
    @Environment(\.locale) private var locale
    @Environment(\.dismissCalendarSavings) private var dismissSavings
    @Environment(\.colorScheme) private var scheme
    @State private var currentSnapshot: RetainedSavingsReader.Snapshot?
    @State private var savedSnapshot: RetainedSavingsReader.Snapshot?
    @State private var snapshotScope: MeasurementScope?
    @State private var history = CacheCleanupSavingsLedger.History()
    @State private var historyIssue: String?
    @State private var historyLoaded = false
    @State private var overallScope = false
    @State private var details = false
    @State private var refreshFeedback: String?
    @State private var refreshing = false
    @State private var refreshID = 0
    @State private var measurementRun = UUID()
    @Namespace private var scopeAnimation
    private var motion = ElephantoMotion()
    private var green: Color { scheme == .dark ? Color(red: 0.57, green: 0.85, blue: 0.63) : Color(red: 0.13, green: 0.39, blue: 0.24) }
    private var value: RetainedSavingsMeasurement? {
        overallScope ? snapshot?.overall : snapshot?.individual[selectedID]
    }
    private struct MeasurementScope: Equatable {
        let ledger: URL
        let requests: [RetainedSavingsReader.Request]
    }
    private struct MeasurementTask: Equatable {
        let scope: MeasurementScope
        let revision: String
        let refresh: Int
    }
    private var measurementScope: MeasurementScope { .init(ledger: ledgerURL, requests: requests) }
    private var taskID: MeasurementTask { .init(scope: measurementScope, revision: revision, refresh: refreshID) }

    // Never blend old per-plan numbers with fresh ones. The selected plan can
    // finish before All Elephantos and stop displaying its saved value first.
    private var showingSavedMeasurement: Bool {
        guard snapshotScope == measurementScope, let savedSnapshot else { return false }
        guard let currentSnapshot else { return true }
        let saved = overallScope ? savedSnapshot.overall : savedSnapshot.individual[selectedID]
        let current = overallScope ? currentSnapshot.overall : currentSnapshot.individual[selectedID]
        let savedSubset = overallScope && savedSnapshot.measuredOverall?.canEstimateFeeAvoided == true
        return current?.scanPending == true && (saved?.complete == true || savedSubset)
    }
    private var snapshot: RetainedSavingsReader.Snapshot? {
        guard snapshotScope == measurementScope else { return nil }
        return showingSavedMeasurement ? savedSnapshot : currentSnapshot
    }
    private var surface: Color { scheme == .dark ? Color(red: 0.12, green: 0.13, blue: 0.17) : Color(red: 0.97, green: 0.98, blue: 1) }
    private var liveColor: Color { Color(red: 0.39, green: 0.58, blue: 0.97) }
    private var archiveColor: Color { Color(red: 0.53, green: 0.43, blue: 0.79) }
    private var textInk: Color { scheme == .dark ? Color(red: 0.92, green: 0.95, blue: 1) : Color(red: 0.10, green: 0.16, blue: 0.25) }
    private var textSecondary: Color { scheme == .dark ? Color(red: 0.72, green: 0.79, blue: 0.89) : Color(red: 0.25, green: 0.34, blue: 0.46) }
    private var headingTint: Color { scheme == .dark ? Color(red: 0.64, green: 0.77, blue: 0.98) : Color(red: 0.16, green: 0.29, blue: 0.50) }
    private var blueAccent: Color { scheme == .dark ? Color(red: 0.52, green: 0.72, blue: 1) : Color(red: 0.10, green: 0.30, blue: 0.70) }
    private var pricing: ICloudSavingsPricing.RegionPricing { ICloudSavingsPricing.region(locale.region?.identifier) }
    private func pricedPlan(_ value: RetainedSavingsMeasurement) -> ICloudSavingsPricing.Plan? {
        value.complete ? pricing.plan(bytes: value.totalBytes) : nil
    }
    private var measuredPlanCount: Int {
        let individual = snapshot?.individual
        return requests.lazy.filter { individual?[$0.id]?.complete == true }.count
    }
    private func estimateValue(_ value: RetainedSavingsMeasurement) -> RetainedSavingsMeasurement {
        if overallScope, !value.complete, let measured = snapshot?.measuredOverall { return measured }
        return value
    }
    private var bodySize: CGFloat { 12 }
    private var sectionSpacing: CGFloat { 11 }
    private var cardInset: CGFloat { 12 }

    var body: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            if wide {
                HStack(spacing: 12) { savingsHeading; Spacer(minLength: 4); scopeSelector.frame(width: 272) }
            } else { savingsHeading; scopeSelector }
            if let value {
                if value.scanPending && value.totalBytes == 0 {
                    loadingSummary
                } else if !value.complete && value.totalBytes == 0 {
                    unavailableMeasurements
                } else {
                if wide {
                    HStack(alignment: .top, spacing: sectionSpacing) {
                        estimateSummary(value).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        retainedStorage(value).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }.fixedSize(horizontal: false, vertical: true)
                } else { estimateSummary(value); retainedStorage(value) }
                comparison(value)
                savingsInformation(value)
                }
                cleanupPanel
            } else {
                if snapshot != nil {
                    Text("Create an Elephanto to compare retained backups with iCloud+.")
                        .font(.system(size: bodySize)).foregroundStyle(textSecondary)
                } else {
                    loadingSummary
                }
                cleanupPanel
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(textInk)
        .animation(motion.enabled ? .easeInOut(duration: 0.18) : nil, value: overallScope)
        .animation(motion.enabled ? .easeOut(duration: 0.16) : nil, value: details)
        .animation(motion.enabled ? .easeOut(duration: 0.18) : nil, value: history.totalBytes)
        .keyboardNavigationScope {
            if details { details = false }
            else { dismissSavings?() }
        }
        .background(NativeLayoutMarker("calendar-savings-card"))
        .background(NativeLayoutMarker(overallScope ? "savings-scope-all" : "savings-scope-individual"))
        .onReceive(NotificationCenter.default.publisher(for: CacheCleanupSavingsLedger.didChange).receive(on: RunLoop.main)) { notification in
            guard notification.object as? URL == ledgerURL else { return }
            let url = ledgerURL
            Task {
                let result = await Task.detached(priority: .utility) { Result { try CacheCleanupSavingsLedger(url: url).read() } }.value
                switch result {
                case .success(let loaded): history = loaded; historyIssue = nil; historyLoaded = true
                case .failure: historyIssue = "Cleanup history could not be read. Existing records were preserved."
                }
            }
        }
        .task(id: ledgerURL.path + "-\(refreshID)") {
            if refreshID == 0, let initialHistory { history = initialHistory; historyLoaded = true; return }
            let url = ledgerURL
            let result = await Task.detached(priority: .utility) { Result { try CacheCleanupSavingsLedger(url: url).read() } }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let loaded): history = loaded; historyIssue = nil
            case .failure: historyIssue = "Cleanup history could not be read. Existing records were preserved."
            }
            historyLoaded = true
        }
        .task(id: taskID) {
            let run = UUID(); measurementRun = run
            if snapshotScope != measurementScope {
                currentSnapshot = nil; savedSnapshot = nil; snapshotScope = measurementScope
            }
            if let initialSnapshot, refreshID == 0 {
                currentSnapshot = initialSnapshot; savedSnapshot = nil; refreshing = false
                return
            }
            var refreshTransaction = Transaction()
            refreshTransaction.disablesAnimations = true
            withTransaction(refreshTransaction) {
                refreshing = true; refreshFeedback = nil
                if let currentSnapshot, !currentSnapshot.overall.scanPending {
                    savedSnapshot = currentSnapshot
                    self.currentSnapshot = nil
                }
            }
            let requests = requests
            let revision = revision
            let forceRefresh = refreshID > 0
            let measurementReader = measurementReader
            let cacheURL = RetainedSavingsStoredSnapshot.url(ledgerURL: ledgerURL)
            if savedSnapshot == nil, currentSnapshot == nil,
               let cached = await RetainedSavingsCache.shared.cached(requests, revision: revision, cacheURL: cacheURL) {
                guard !Task.isCancelled, measurementRun == run else { return }
                withTransaction(refreshTransaction) { savedSnapshot = cached }
            }
            let previousSnapshot = savedSnapshot ?? currentSnapshot
            let preferredID = selectedID
            // A busy frame must not stop the reader before the next plan.
            // Every snapshot is cumulative, so only the newest undrawn one
            // is needed. The same stream delivers the settled figures once.
            let (updates, sink) = AsyncStream<RetainedSavingsReader.Snapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let worker = Task.detached(priority: .utility) {
                defer { sink.finish() }
                if let measurementReader {
                    sink.yield(await measurementReader())
                    return
                }
                _ = await RetainedSavingsCache.shared.read(requests, revision: revision, refresh: forceRefresh,
                    cacheURL: cacheURL, preferredID: preferredID, onProgress: { sink.yield($0) })
            }
            defer { worker.cancel() }
            for await progress in updates {
                guard !Task.isCancelled, measurementRun == run else { return }
                withTransaction(refreshTransaction) {
                    currentSnapshot = progress
                    if !progress.overall.scanPending {
                        savedSnapshot = nil
                        if forceRefresh {
                            let unchanged = previousSnapshot.map { progress.hasSameMeasurements(as: $0) } == true
                            refreshFeedback = unchanged ? "Refreshed · No change" : "Refreshed · Updated"
                        }
                        refreshing = false
                    } else if progress.overall.issues.contains(where: { $0 != RetainedSavingsReader.pendingMessage }) {
                        savedSnapshot = nil
                    }
                }
            }
        }
    }
    private var loadingSummary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
            Image(systemName: "cylinder.split.1x2.fill")
                .font(.system(size: 20)).foregroundStyle(headingTint)
                .frame(width: 34, height: 34)
                .background(headingTint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Retained by Elephanto").font(.system(size: bodySize, weight: .semibold))
                Text("Calculating retained storage…").font(.system(size: 11.5)).foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
        }
        if overallScope, !requests.isEmpty { measurementProgressSummary }
        }.padding(cardInset + 2).frame(maxWidth: .infinity, alignment: .leading)
            .elephantoBalancedGlass(radius: 16)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.15)))
            .accessibilityElement(children: .combine)
            .background(NativeLayoutMarker("savings-loading-summary"))
    }

    private var savingsHeading: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Image(systemName: "dollarsign.circle.fill").symbolRenderingMode(.palette)
                    .foregroundStyle(scheme == .dark ? Color(red: 0.08, green: 0.12, blue: 0.10) : Color.white, green)
                    .font(.system(size: 24)).frame(width: 26, height: 26).accessibilityHidden(true)
                    .background(NativeLayoutMarker("savings-heading-icon"))
                Text("Savings with Elephanto").font(.system(size: 16.25, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .background(NativeLayoutMarker("savings-heading-title"))
                KeyboardButton { details.toggle() } label: { ElephantoInfoIcon() }
                    .elephantoPlainGlassButton(radius: 10).elephantoKeyboardFocusable().keyboardControlLabel("About savings estimates")
                    .accessibilityValue(details ? "Expanded" : "Collapsed")
            }
            Text(showingSavedMeasurement ? "Updating saved measurement…"
                : snapshot?.overall.scanPending == true ? "Measuring remaining backups…" : " ")
                .font(.system(size: 10.5)).foregroundStyle(textSecondary).frame(height: 12)
                .padding(.leading, 34)
                .accessibilityHidden(!showingSavedMeasurement && snapshot?.overall.scanPending != true)
                .background { if showingSavedMeasurement { NativeLayoutMarker("savings-cached-measurement-status") } }
        }
    }
    private var scopeSelector: some View {
        HStack(spacing: 0) { scopeButton("This Elephanto", all: false); scopeButton("All Elephantos", all: true) }
            .elephantoBalancedGlass(radius: 10, surface: .band)
            .background(scheme == .dark ? Color.black.opacity(0.25) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.12)).allowsHitTesting(false))
    }
    private func savingsInformation(_ value: RetainedSavingsMeasurement) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            calculationLink(estimateValue(value))
        }
            .elephantoBalancedGlass(radius: 16)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.15)))
            .background(NativeLayoutMarker("savings-calculation-panel"))
    }
    private var cleanupPanel: some View {
        cleanupSummary.frame(maxWidth: .infinity, alignment: .leading)
            .elephantoBalancedGlass(radius: 16)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.15)))
    }
    private func calculationLink(_ value: RetainedSavingsMeasurement) -> some View {
        KeyboardButton { details.toggle() } label: {
            calculationReason(value)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).elephantoKeyboardFocusable().keyboardControlLabel("View savings calculation details")
            .elephantoClickableShape(cornerRadius: 14).accessibilityValue(details ? "Expanded" : "Collapsed")
            .quickHelp("Compares the current live copies and retained archives with the smallest fitting paid iCloud+ plan. Repeated transfers are excluded. Open for calculation details.")
    }
    private func calculationReason(_ value: RetainedSavingsMeasurement) -> some View {
        HStack(spacing: 12) {
            ElephantoInfoIcon().frame(width: 24, height: 24).elephantoRowAdornment().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(pricedPlan(value).map { "Why \($0.label) Plan?" } ?? "How this is calculated")
                    .font(.system(size: bodySize, weight: .semibold))
                Text(details ? calculationDescription(value) : planExplanation(value))
                    .font(.system(size: 11.5)).foregroundStyle(textSecondary)
                    .background { if details { NativeLayoutMarker("savings-calculation-details") } }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
    private func scopeButton(_ title: String, all: Bool) -> some View {
        KeyboardButton { overallScope = all } label: {
            Text(title).font(.system(size: bodySize, weight: .semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 7).contentShape(Rectangle())
                .foregroundStyle(overallScope == all ? Color.white : headingTint)
                .background {
                    if overallScope == all {
                        RoundedRectangle(cornerRadius: 9).fill(Color(red: 0.23, green: 0.43, blue: 0.86))
                            .overlay(ElephantoBalancedGlass(tint: .blue, radius: 9, surface: .badge, drawsOutline: false))
                            .matchedGeometryEffect(id: "savings-scope-highlight", in: scopeAnimation).padding(2)
                    }
                }
        }.onHorizontalMove { direction in overallScope = direction > 0 }
            .buttonStyle(.plain).elephantoKeyboardFocusable().keyboardControlLabel("Savings: " + title)
            .elephantoClickableShape(cornerRadius: 9)
            .accessibilityValue(overallScope == all ? "Selected" : "Not selected")
    }

    private var measurementSummary: SavingsMeasurementSummary {
        SavingsMeasurementSummary(requests: requests, snapshot: snapshot)
    }
    private var incompleteMessage: String {
        guard overallScope, snapshot != nil else {
            return "Some destinations are unavailable or not fully measured. Refresh when accessible."
        }
        let summary = measurementSummary
        if summary.measured == summary.total {
            return value?.issues.first ?? "A savings estimate is unavailable for these destinations."
        }
        return summary.countText + ". " + [
            summary.measuring.isEmpty ? nil : "\(summary.measuring.count) measuring.",
            summary.needsAttention.isEmpty ? nil : "\(summary.needsAttention.count) need attention."
        ].compactMap { $0 }.joined(separator: " ")
    }
    private var measurementProgressSummary: some View {
        let summary = measurementSummary
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Measurements").font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(headingTint)
                Spacer(minLength: 0)
                Text(summary.countText).font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(blueAccent).monospacedDigit()
                    .background(NativeLayoutMarker("savings-measurement-count-\(summary.measured)-of-\(summary.total)"))
            }
            ProgressView(value: summary.fraction)
                .progressViewStyle(SavingsMeasurementProgressStyle(tint: blueAccent))
                .accessibilityLabel("Elephanto measurement progress").accessibilityValue(summary.countText)
            if !summary.measuring.isEmpty {
                measurementGroup("Measuring", plans: summary.measuring, symbol: "hourglass", tint: blueAccent,
                    marker: "savings-measurement-pending", rowPrefix: "savings-pending-plan-")
            }
            if !summary.needsAttention.isEmpty {
                measurementGroup("Needs attention", plans: summary.needsAttention, symbol: "exclamationmark.triangle",
                    tint: scheme == .dark ? Color(red: 0.97, green: 0.76, blue: 0.38) : Color(red: 0.57, green: 0.34, blue: 0.08),
                    marker: "savings-measurement-attention", rowPrefix: "savings-attention-plan-")
            }
            if summary.measuring.isEmpty && summary.needsAttention.isEmpty, value?.complete == false {
                Text(value?.issues.first ?? "Refresh to finish the combined measurement.")
                    .font(.system(size: 11)).foregroundStyle(textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(blueAccent.opacity(scheme == .dark ? 0.06 : 0.035), in: RoundedRectangle(cornerRadius: 10))
            .background(NativeLayoutMarker("savings-measurement-summary"))
    }
    private func measurementGroup(_ title: String, plans: [SavingsMeasurementSummary.Plan], symbol: String,
                                  tint: Color, marker: String, rowPrefix: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true)
                Text(title).font(.system(size: 11, weight: .semibold))
                Text("\(plans.count)").font(.system(size: 10, weight: .semibold)).monospacedDigit()
                    .padding(.horizontal, 5).padding(.vertical, 1).background(tint.opacity(0.1), in: Capsule())
            }.foregroundStyle(tint).accessibilityElement(children: .combine)
            ForEach(plans) { plan in
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(tint)
                        .frame(width: 14, height: 15).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(plan.name).font(.system(size: 11, weight: .medium)).foregroundStyle(textInk)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = plan.detail {
                            Text(detail).font(.system(size: 10.5)).foregroundStyle(textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.accessibilityElement(children: .combine)
                    .background(NativeLayoutMarker(rowPrefix + plan.id))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .background(NativeLayoutMarker(marker))
    }
    private var savingsRefresh: some View {
        KeyboardButton { if !refreshing { refreshID += 1 } } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(textSecondary)
                .rotationEffect(.degrees(refreshing && motion.enabled ? 360 : 0))
                .animation(refreshing && motion.enabled ? .linear(duration: 0.8).repeatForever(autoreverses: false) : nil, value: refreshing)
                .frame(width: 28, height: 28).contentShape(RoundedRectangle(cornerRadius: 7))
                .elephantoBalancedGlass(radius: 7, surface: .control)
        }.buttonStyle(.plain).elephantoKeyboardFocusable().keyboardControlLabel("Refresh savings measurements")
            .elephantoClickableShape(cornerRadius: 7).disabled(refreshing)
            .accessibilityValue(refreshing ? "Refreshing" : refreshFeedback ?? "Ready")
            .quickHelp(refreshFeedback ?? incompleteMessage)
            .background(NativeLayoutMarker("savings-refresh-control"))
            .background { if refreshFeedback != nil { NativeLayoutMarker("savings-refresh-feedback") } }
    }
    private var unavailableMeasurements: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                EstimatedSavingsIcon()
                Text("Estimated Savings").font(.system(size: bodySize, weight: .semibold))
                Spacer(minLength: 8)
                savingsRefresh
            }.foregroundStyle(headingTint)
            Text("No data available to estimate savings.")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(textInk)
                .fixedSize(horizontal: false, vertical: true)
                .background(NativeLayoutMarker("savings-no-data-message"))
            Text(details
                ? "Estimates compare measured backups and archives with a paid iCloud+ plan. Check the backup destinations, then refresh."
                : "Check the backup destinations, then refresh.")
                .font(.system(size: 11.5)).foregroundStyle(textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if overallScope, !requests.isEmpty { measurementProgressSummary }
        }.padding(cardInset + 2).frame(maxWidth: .infinity, alignment: .leading)
            .elephantoBalancedGlass(radius: 16)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.15)))
            .background(NativeLayoutMarker("savings-no-data-panel"))
    }
    private func retainedStorage(_ value: RetainedSavingsMeasurement) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label("Retained by Elephanto", systemImage: "cylinder.split.1x2.fill")
                        .font(.system(size: bodySize, weight: .semibold)).foregroundStyle(headingTint)
                    Spacer(minLength: 0)
                    syncedAmount(value)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Label("Retained by Elephanto", systemImage: "cylinder.split.1x2.fill")
                        .font(.system(size: bodySize, weight: .semibold)).foregroundStyle(headingTint)
                    syncedAmount(value)
                }
            }
            GeometryReader { proxy in
                let total = Double(max(0, value.totalBytes))
                let liveFraction = total > 0 ? min(1, max(0, Double(value.liveBytes) / total)) : 0
                HStack(spacing: value.liveBytes > 0 && value.archiveBytes > 0 ? 2 : 0) {
                    if value.liveBytes > 0 { Rectangle().fill(liveColor).frame(width: max(0, proxy.size.width - (value.archiveBytes > 0 ? 2 : 0)) * liveFraction) }
                    if value.archiveBytes > 0 { Rectangle().fill(archiveColor) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }.frame(height: 5).background(Color.secondary.opacity(0.10)).clipShape(Capsule()).accessibilityHidden(true)
                .background(NativeLayoutMarker("savings-retained-composition"))
            storageLegend(value)
            planUsage(value)
            if overallScope, let snapshot {
                Divider().padding(.vertical, 3)
                rollingAmount("\(requests.count) plans", value: Int64(requests.count)).font(.system(size: bodySize, weight: .semibold))
                let largest = snapshot.individual.values.lazy.filter(\.complete).map(\.totalBytes).max() ?? 0
                ForEach(requests, id: \.id) { request in
                    planBreakdown(request, snapshot: snapshot, total: largest)
                }
            }
        }.padding(cardInset + 2).frame(minHeight: wide ? 126 : nil, maxHeight: wide ? .infinity : nil, alignment: .topLeading)
            .elephantoBalancedGlass(radius: 16)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.15)))
            .background(NativeLayoutMarker("savings-retained-card"))
    }
    private func syncedAmount(_ value: RetainedSavingsMeasurement) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if !value.complete { Text("At least").font(.system(size: 11)).foregroundStyle(textSecondary) }
            rollingAmount(ICloudSavingsPricing.size(value.totalBytes), value: value.totalBytes)
                .font(.system(size: 25, weight: .bold)).lineLimit(1).minimumScaleFactor(0.55)
                .background(NativeLayoutMarker("savings-synced-total"))
        }
    }
    private func planBreakdown(_ request: RetainedSavingsReader.Request, snapshot: RetainedSavingsReader.Snapshot, total: Int64) -> some View {
        let measured = snapshot.individual[request.id]
        let complete = measured?.complete == true
        let bytes = measured?.totalBytes ?? 0
        let tint = complete ? textInk : (scheme == .dark ? Color(red: 0.94, green: 0.80, blue: 0.49) : Color(red: 0.48, green: 0.30, blue: 0.03))
        return HStack(spacing: 10) {
            Text(request.name).lineLimit(2).fixedSize(horizontal: false, vertical: true).quickHelp(request.name)
                .frame(width: wide ? 130 : 100, alignment: .leading)
            GeometryReader { proxy in
                if complete {
                    Capsule().fill(Color.secondary.opacity(0.10))
                    Capsule().fill(headingTint.opacity(0.8)).frame(width: total > 0 ? proxy.size.width * min(1, Double(bytes) / Double(total)) : 0)
                } else {
                    Capsule().stroke(tint.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }.frame(height: 5).accessibilityHidden(true)
            rollingAmount(complete ? ICloudSavingsPricing.size(bytes) : (bytes > 0 ? "≥ " + ICloudSavingsPricing.size(bytes) : "Partial"), value: bytes)
                .fontWeight(.semibold).fixedSize()
        }.font(.system(size: 11.5)).foregroundStyle(tint)
            .background(NativeLayoutMarker("savings-plan-" + request.id))
    }
    private func storageLegend(_ value: RetainedSavingsMeasurement) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { storageKey("Live", bytes: value.liveBytes, color: liveColor); storageKey("Archives", bytes: value.archiveBytes, color: archiveColor) }
            VStack(alignment: .leading, spacing: 5) { storageKey("Live", bytes: value.liveBytes, color: liveColor); storageKey("Archives", bytes: value.archiveBytes, color: archiveColor) }
        }.font(.system(size: bodySize))
    }
    private func storageKey(_ label: String, bytes: Int64, color: Color) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(label).foregroundStyle(label == "Live" ? blueAccent : (scheme == .dark ? Color(red: 0.77, green: 0.68, blue: 0.98) : Color(red: 0.36, green: 0.23, blue: 0.60)))
            rollingAmount(ICloudSavingsPricing.size(bytes), value: bytes).foregroundStyle(textInk)
        }.fixedSize()
    }
    @ViewBuilder private func planUsage(_ value: RetainedSavingsMeasurement) -> some View {
        if let plan = pricedPlan(value) {
            HStack(spacing: 4) {
                rollingAmount(String(format: "%.1f%%", Double(value.totalBytes) / (Double(plan.gigabytes) * 1_000_000_000) * 100),
                              value: value.totalBytes, numberLocale: Locale(identifier: "en_US_POSIX"))
                    .fontWeight(.semibold).foregroundStyle(blueAccent)
                    .background(NativeLayoutMarker("savings-usage-percent"))
                Text("of a").foregroundStyle(textInk)
                Text(plan.label).fontWeight(.semibold)
                    .foregroundStyle(scheme == .dark ? Color(red: 0.77, green: 0.68, blue: 0.98) : Color(red: 0.36, green: 0.23, blue: 0.60))
                Text("plan").foregroundStyle(textInk)
            }.font(.system(size: 11.5)).fixedSize().accessibilityElement(children: .combine)
        }
    }
    private var monthColumnWidth: CGFloat { wide ? 67.2 : 50.4 }
    private var yearColumnWidth: CGFloat { wide ? 107.1 : 71.4 }
    private func estimateSummary(_ value: RetainedSavingsMeasurement) -> some View {
        let priced = estimateValue(value)
        let plan = pricedPlan(priced)
        let available = priced.canEstimateFeeAvoided && plan != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                EstimatedSavingsIcon()
                Text("Estimated Savings").font(.system(size: bodySize, weight: .semibold))
                    .background(NativeLayoutMarker("savings-estimated-label-text"))
                Spacer(minLength: 8)
                savingsRefresh
            }.foregroundStyle(available ? green : headingTint)
            if overallScope, !value.complete, priced.complete {
                rollingAmount("Based on \(measuredPlanCount) of \(requests.count) Elephantos", value: Int64(measuredPlanCount))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(headingTint)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color.secondary.opacity(0.08), in: Capsule())
                    .background(NativeLayoutMarker("savings-complete-plan-subset"))
            }
            if available || !overallScope {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    rollingPrice(available ? plan!.annualText : "—", value: Int64(plan?.annualCents ?? 0))
                        .font(.system(size: 28, weight: .bold)).foregroundStyle(available ? green : textSecondary)
                        .lineLimit(1).minimumScaleFactor(0.45)
                        .background(NativeLayoutMarker("savings-estimated-year"))
                    Text("per year").font(.system(size: bodySize)).foregroundStyle(textSecondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Rectangle().fill(textSecondary.opacity(0.2)).frame(width: 1, height: 40)
                VStack(alignment: .leading, spacing: 4) {
                    rollingPrice(available ? plan!.monthlyText : "—", value: Int64(plan?.monthlyCents ?? 0))
                        .font(.system(size: 26, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.45)
                        .background(NativeLayoutMarker("savings-estimated-month"))
                    Text("per month").font(.system(size: bodySize)).foregroundStyle(textSecondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.background(NativeLayoutMarker(available ? "savings-estimate-available" : "savings-estimate-unavailable"))
            } else {
                Label(value.complete ? "Estimate unavailable" : "Estimate pending",
                      systemImage: value.complete ? "info.circle" : "clock")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(textInk)
                    .padding(.vertical, 4)
                    .background(NativeLayoutMarker("savings-estimate-unavailable"))
            }
            if overallScope, !value.complete, !requests.isEmpty {
                measurementProgressSummary
            } else if !available {
                Text(incompleteMessage).font(.system(size: 11.5)).foregroundStyle(textSecondary)
            }
        }.padding(cardInset + 2).frame(minHeight: wide ? 126 : nil, maxHeight: wide ? .infinity : nil, alignment: .topLeading)
            .elephantoBalancedGlass(radius: 16)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.15)))
            .background(NativeLayoutMarker("savings-estimated-panel"))
    }
    private func comparison(_ value: RetainedSavingsMeasurement) -> some View {
        let priced = estimateValue(value)
        let plan = pricedPlan(priced)
        let available = priced.canEstimateFeeAvoided && plan != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Label("How it adds up", systemImage: "chart.bar.fill").fontWeight(.semibold)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Text("Month").frame(width: monthColumnWidth, alignment: .trailing).background(NativeLayoutMarker("savings-month-header"))
                Text("Year").frame(width: yearColumnWidth, alignment: .trailing).background(NativeLayoutMarker("savings-year-header"))
            }.font(.system(size: 11.5)).foregroundStyle(headingTint)
            Divider()
            comparisonRow(plan.map { "iCloud+ \($0.label) plan" } ?? "iCloud+ comparison", month: plan?.monthlyText ?? "—", year: plan?.annualText ?? "—")
            Divider()
            comparisonRow("Elephanto", month: priced.localDestinationsOnly ? pricing.money(0) : "Unknown", year: priced.localDestinationsOnly ? pricing.money(0) : "Unknown")
            HStack(spacing: 7) {
                Label("Estimated Savings", systemImage: "dollarsign.circle.fill").fontWeight(.semibold)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                rollingPrice(available ? plan!.monthlyText : "—").fontWeight(.bold)
                    .frame(width: monthColumnWidth, alignment: .trailing)
                    .background(NativeLayoutMarker("savings-final-month"))
                rollingPrice(available ? plan!.annualText : "—").fontWeight(.bold)
                    .frame(width: yearColumnWidth, alignment: .trailing)
                    .background(NativeLayoutMarker("savings-final-year"))
            }.foregroundStyle(available ? green : headingTint)
                .padding(.vertical, 5).background(green.opacity(available ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 10))
            if value.complete && !priced.localDestinationsOnly {
                Text("Cloud/network storage fees are unknown.").font(.system(size: 11.5)).foregroundStyle(textSecondary)
            }
        }.font(.system(size: bodySize)).monospacedDigit().padding(cardInset)
            .background(NativeLayoutMarker("savings-comparison-panel"))
            .elephantoBalancedGlass(radius: 16)
            .background(surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.15)))
    }
    private func comparisonRow(_ label: String, month: String, year: String) -> some View {
        HStack(spacing: 7) {
            HStack(spacing: 6) {
                if label == "Elephanto" {
                    Image(ElephantoBranding.currentMarkAsset).renderingMode(.template).resizable().scaledToFit()
                        .foregroundStyle(blueAccent).frame(width: 26, height: 26).frame(width: 24, height: 24).accessibilityHidden(true)
                }
                if label.hasPrefix("iCloud+") {
                    Image(systemName: "icloud.fill").font(.system(size: 18)).foregroundStyle(blueAccent).frame(width: 24, height: 24).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iCloud+")
                        Text(label.replacingOccurrences(of: "iCloud+ ", with: "").replacingOccurrences(of: " plan", with: " Plan"))
                            .foregroundStyle(scheme == .dark ? Color(red: 0.77, green: 0.68, blue: 0.98) : Color(red: 0.36, green: 0.23, blue: 0.60))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                } else {
                    Text(label).lineLimit(1).minimumScaleFactor(0.65)
                        .background(NativeLayoutMarker("savings-elephanto-name"))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            rollingPrice(month).lineLimit(1).minimumScaleFactor(0.65).frame(width: monthColumnWidth, alignment: .trailing)
                .background { if label.hasPrefix("iCloud+") { NativeLayoutMarker("savings-cost-month") } }
            rollingPrice(year).lineLimit(1).minimumScaleFactor(0.65).frame(width: yearColumnWidth, alignment: .trailing)
                .background { if label.hasPrefix("iCloud+") { NativeLayoutMarker("savings-cost-year") } }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var cleanupSummary: some View {
        HStack(spacing: 12) {
                CacheReviewBroomIcon(size: 19)
                    .frame(width: 24, height: 24)
                    .background(Color.yellow.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 4) {
                    Text(CacheCleanupSavingsLedger.displayTitle).fontWeight(.semibold)
                    rollingAmount(historyIssue ?? (historyLoaded ? "\(history.receipts.count) recorded cleanups · moved to Trash" : "Loading cleanup history…"), value: Int64(history.receipts.count))
                        .font(.system(size: 11.5)).foregroundStyle(textSecondary)
                }.font(.system(size: bodySize)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                rollingAmount(cleanupAmount, value: history.totalBytes)
                    .font(.system(size: 20, weight: .bold)).lineLimit(1).minimumScaleFactor(0.65)
                    .background(NativeLayoutMarker("savings-cleanup-total"))
                    .background { if historyLoaded && historyIssue == nil { NativeLayoutMarker("savings-cleanup-recorded-bytes-\(history.totalBytes)") } }
        }.padding(.horizontal, 16).padding(.vertical, 10).accessibilityElement(children: .combine)
            .accessibilityLabel(CacheCleanupSavingsLedger.displayTitle + ", " + cleanupAmount).accessibilityValue(cleanupAmount)
            .background(NativeLayoutMarker("savings-cleanup-summary"))

    }
    private var cleanupAmount: String {
        guard historyIssue == nil else { return "Unavailable" }
        guard historyLoaded else { return "—" }
        return (history.hasIncompleteMeasurement ? "≥ " : "") + ICloudSavingsPricing.size(history.totalBytes)
    }
    private func planExplanation(_ value: RetainedSavingsMeasurement) -> String {
        guard value.complete else { return "Measurement incomplete. A price estimate needs a complete scan." }
        guard let plan = pricedPlan(value) else { return value.totalBytes == 0 ? "No retained backup data measured yet." : "Retained data exceeds Apple's 12 TB tier." }
        guard let index = pricing.plans.firstIndex(of: plan), index > 0 else { return "50 GB is the smallest paid iCloud+ plan." }
        return ICloudSavingsPricing.size(value.totalBytes) + " exceeds " + pricing.plans[index - 1].label + "."
    }
    private func calculationDescription(_ value: RetainedSavingsMeasurement) -> String {
        let overview = planExplanation(value) + " Counts current synced copies and archives; shared files count once and repeat transfers are excluded."
        let price = " Estimates use \(pricing.regionName) (\(pricing.currencyCode)) pricing."
        return overview + price + (value.issues.isEmpty ? "" : " " + value.issues.joined(separator: " "))
    }
    /// Refresh keeps the page transaction still; only changed digits roll locally.
    private func rollingAmount(_ text: String, value: Int64, numberLocale: Locale = .current) -> some View {
        RollingStorageSizeText(text: text, bytes: value, locale: numberLocale)
            .environment(\.storageCacheReduceMotionOverride, !motion.enabled)
            .transaction { transaction in
                if motion.enabled { transaction.disablesAnimations = false }
            }
    }

    private func rollingPrice(_ text: String, value: Int64 = 0) -> some View {
        rollingAmount(text, value: value, numberLocale: Locale(identifier: "en_" + pricing.regionCode))
            .id(pricing.currencyCode)
    }

}

/// Savings is a peer of the month/history presentation, with its own scope and disclosures.
struct DashboardSavingsSection: View {
    let requests: [RetainedSavingsReader.Request]
    let preferredID: String?
    let ledgerURL: URL
    var revision = ""
    @Environment(\.colorScheme) private var scheme
    private var selectedID: String {
        if let preferredID, requests.contains(where: { $0.id == preferredID }) { return preferredID }
        return requests.first?.id ?? ""
    }
    var body: some View {
        ElephantoSavingsCard(requests: requests, selectedID: selectedID, ledgerURL: ledgerURL, revision: revision,
            wide: true)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(scheme == .dark ? Color(red: 0.08, green: 0.09, blue: 0.12) : .white,
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.20)))
    }
}
