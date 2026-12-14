import Foundation
import os

// 12/24-hour date formatting for controls and status/history summaries.

/// Display formatting is independent of stored dates and the system's hour-cycle preference.
enum BackupTimeDisplay {
    static func archiveDayInterval(_ days: Int) -> String {
        let days = min(max(days, 1), 365)
        return "\(days) day\(days == 1 ? "" : "s")"
    }
    static func scheduleStart(_ config: BackupConfig, format: String) -> String {
        if let date = config.dailyStartDate { return dateTime(date, format: format) }
        if config.isLive { return "Continuous" }
        if config.isArchiveOnly { return "At the archival time" }
        // A recurring wall-clock time must not shift through today's DST gap.
        let hour = config.dailyHour, minute = config.dailyMinute
        let clock = format == "12"
            ? String(format: "%d:%02d %@", hour % 12 == 0 ? 12 : hour % 12, minute, hour < 12 ? "AM" : "PM")
            : String(format: "%02d:%02d", hour, minute)
        return "Daily at " + clock
    }

    static func dateTime(_ date: Date, format: String) -> String {
        let day = date.formatted(date: .abbreviated, time: .omitted)
        return "\(day) at \(time(date, format: format))"
    }

    // One bounded pair of formatters; the lock covers configuration and use.
    // Re-read the current zone on each call so system timezone changes still apply.
    private struct ClockFormatters {
        var zone: TimeZone
        let twelve: DateFormatter
        let twentyFour: DateFormatter
        init() {
            let currentZone = TimeZone.current
            zone = currentZone
            func make(_ pattern: String) -> DateFormatter {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = currentZone
                formatter.dateFormat = pattern
                return formatter
            }
            twelve = make("h:mm a")
            twentyFour = make("HH:mm")
        }
    }
    private static let clocks = OSAllocatedUnfairLock(initialState: ClockFormatters())

    static func time(_ date: Date, format: String, timeZone zone: TimeZone = .current) -> String {
        return clocks.withLock { state in
            if state.zone != zone {
                state.zone = zone
                state.twelve.timeZone = zone
                state.twentyFour.timeZone = zone
            }
            return (format == "12" ? state.twelve : state.twentyFour).string(from: date)
        }
    }
}
