import SwiftUI
import Foundation

/// The production adapter is separate from the reusable card/aggregation, so
/// native fixtures can inject bounded history without copying a lookalike UI.
enum DashboardCopiedDataReader {
    /// One raw plan journal is counted once. Current/retired destination UI lanes
    /// intentionally overlap historical roles, so never sum those projections.
    static func read(_ plans: [DashboardCopiedData.Plan], now: Date, calendar: Calendar = .current) -> DashboardCopiedData.Snapshot {
        let today = calendar.startOfDay(for: now)
        let since = calendar.date(byAdding: .day, value: -(DashboardCopiedData.Period.maximumDays - 1), to: today) ?? today
        var result = DashboardCopiedData.Snapshot(plans: plans, loadedAt: now), seenPlans = Set<String>()
        let journalKeys = Dictionary(plans.map { plan in
            (plan.id, SyncHistoryStore.file(in: plan.directory).resolvingSymlinksInPath().standardizedFileURL.path)
        }, uniquingKeysWith: { first, _ in first })
        let owners = Dictionary(grouping: plans, by: { journalKeys[$0.id] ?? "" })
            .mapValues { Set($0.map(\.id)) }
        for plan in plans {
            guard !Task.isCancelled else { return result }
            guard seenPlans.insert(plan.id).inserted else { continue }
            guard let journal = journalKeys[plan.id], owners[journal]?.count == 1 else {
                // Ambiguous ownership never attributes the same journal to either plan.
                result.histories.append(.init(planID: plan.id, activity: .init(), coverageStart: nil,
                    complete: false, unavailable: true))
                continue
            }
            let loaded = SyncHistoryStore.copiedSnapshot(in: plan.directory, since: since, through: now)
            let snapshot = DashboardCopiedData.normalized(loaded.snapshot)
            result.histories.append(.init(planID: plan.id,
                activity: SyncHistoryCopiedActivity(snapshot: snapshot, calendar: calendar),
                coverageStart: loaded.coverageStart,
                complete: snapshot.omittedRecords == 0 && snapshot.unreadableFiles == 0 && snapshot.policyIssue == nil,
                unavailable: snapshot.unreadableFiles > 0 || snapshot.policyIssue != nil))
        }
        return result
    }

}

struct DashboardCopiedDataContainer: View {
    let plans: [DashboardCopiedData.Plan]
    let clock: @MainActor () -> Date
    let store: DashboardCopiedDataStore
    var body: some View { DashboardCopiedDataCard(plans: plans, store: store, clock: clock) }
}
