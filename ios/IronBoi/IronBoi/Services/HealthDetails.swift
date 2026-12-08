import Foundation

/// What MYO knows from your devices, shaped for the "From your devices"
/// screen: each recovery number against your own usual, two weeks of
/// days behind it, and where each number came from.
///
/// Pure (no HealthKit, no SwiftUI) so it's unit-tested. HealthSync reads
/// the samples (HealthSync+Details); the same RecoveryBaseline rules the
/// coach uses decide "usual" and "flagged", so the screen never says
/// something the coach doesn't think.
struct HealthDetails: Equatable {
    /// One recovery number: today, your usual, and the days behind them.
    struct Metric: Equatable {
        /// Oldest first, at most `HealthDetails.trendDays` long.
        var days: [RecoveryBaseline.Daily]
        var today: Double?
        var usual: Double?
        /// The coach counts this one against today's recovery.
        var flagged: Bool
        /// Apps and devices that wrote it to Health ("Apple Watch", "Oura").
        var sources: [String]

        var hasData: Bool { today != nil || !days.isEmpty }
    }

    /// The most recent heart rate Health has, from any device.
    struct LastHeart: Equatable {
        var bpm: Int
        var at: Date
        var source: String?
    }

    var restingHr: Metric
    var hrv: Metric
    var sleep: Metric
    var lastHeart: LastHeart?

    /// Days of history shown behind each number.
    static let trendDays = 14

    /// The coach's own read of today (RecoveryBaseline.summarize).
    var summary: RecoveryBaseline.Summary?

    var hasData: Bool { restingHr.hasData || hrv.hasData || sleep.hasData || lastHeart != nil }

    /// Built from the full reads: the 28-day series for resting HR and
    /// HRV, nightly sleep (daysAgo 0 = the last 24 h), and the sources.
    static func build(
        restingHr: [RecoveryBaseline.Daily], hrv: [RecoveryBaseline.Daily], sleep: [RecoveryBaseline.Daily],
        sources: (restingHr: [String], hrv: [String], sleep: [String]), lastHeart: LastHeart?
    ) -> HealthDetails {
        let summary = RecoveryBaseline.summarize(
            restingHr: restingHr, hrv: hrv, sleepHours: sleep.first { $0.daysAgo == 0 }?.value)
        return HealthDetails(
            restingHr: metric(restingHr, flagged: summary.signals.contains(.restingHrHigh), sources: sources.restingHr),
            hrv: metric(hrv, flagged: summary.signals.contains(.hrvLow), sources: sources.hrv),
            sleep: sleepMetric(sleep, sources: sources.sleep),
            lastHeart: lastHeart,
            summary: summary.hasData ? summary : nil)
    }

    /// Today and usual from the full 28-day read (RecoveryBaseline.split),
    /// with only the last `trendDays` kept for the chart, oldest first.
    static func metric(_ all: [RecoveryBaseline.Daily], flagged: Bool, sources: [String]) -> Metric {
        let split = RecoveryBaseline.split(all)
        let recent = all
            .filter { $0.value.isFinite && $0.value > 0 && $0.daysAgo < trendDays }
            .sorted { $0.daysAgo > $1.daysAgo }
        return Metric(days: recent, today: split.today, usual: split.baseline, flagged: flagged, sources: sources)
    }

    /// Sleep has no 28-day usual in RecoveryBaseline (it flags under 6 h
    /// flat), so its "usual" here is the median of the nights shown.
    static func sleepMetric(_ nights: [RecoveryBaseline.Daily], sources: [String]) -> Metric {
        let recent = nights.filter { $0.value.isFinite && $0.value > 0 && $0.daysAgo < trendDays }
            .sorted { $0.daysAgo > $1.daysAgo }
        let today = recent.first { $0.daysAgo == 0 }?.value
        let past = recent.filter { $0.daysAgo > 0 }.map(\.value)
        return Metric(
            days: recent, today: today,
            usual: past.count >= 3 ? RecoveryBaseline.median(past) : nil,
            flagged: today.map { $0 < RecoveryBaseline.shortSleepHours } ?? false,
            sources: sources)
    }

    // MARK: - Words

    /// "4 above your usual", "About your usual", "No usual yet".
    static func comparison(today: Double?, usual: Double?, unit: String, decimals: Int = 0) -> String? {
        guard let today else { return nil }
        guard let usual else { return "Not enough days for a usual yet" }
        let diff = today - usual
        let step = decimals == 0 ? 1.0 : 0.1
        if abs(diff) < step * 1.5 { return "About your usual" }
        let amount = decimals == 0 ? "\(Int(abs(diff).rounded()))" : String(format: "%.1f", abs(diff))
        return "\(amount) \(unit) \(diff > 0 ? "above" : "below") your usual"
    }

    /// Hours as "7 h 20 m".
    static func hoursMinutes(_ hours: Double) -> String {
        let total = Int((hours * 60).rounded())
        return total % 60 == 0 ? "\(total / 60) h" : "\(total / 60) h \(total % 60) m"
    }

    /// What the coach makes of today, in one line.
    static func verdict(_ summary: RecoveryBaseline.Summary?) -> String {
        guard let summary, summary.hasData else { return "Nothing from Health yet today." }
        if summary.isLow {
            return "Recovery looks low today: " + summary.signals.map(phrase).joined(separator: " and ")
                + ". Coach may offer a lighter session."
        }
        if let one = summary.signals.first {
            return "One thing's off (\(phrase(one))), not enough to change today's plan."
        }
        return "Recovery looks normal. Train as planned."
    }

    static func phrase(_ signal: RecoveryBaseline.Signal) -> String {
        switch signal {
        case .restingHrHigh: return "resting heart rate is up"
        case .hrvLow: return "HRV is down"
        case .sleepShort: return "sleep was short"
        }
    }

    /// Distinct source names, most frequent first, capped at three.
    static func topSources(_ names: [String]) -> [String] {
        var counts: [String: Int] = [:]
        var firstSeen: [String: Int] = [:]
        for (i, name) in names.enumerated() where !name.isEmpty {
            counts[name, default: 0] += 1
            if firstSeen[name] == nil { firstSeen[name] = i }
        }
        return counts.keys
            .sorted { (counts[$0]!, -firstSeen[$0]!) > (counts[$1]!, -firstSeen[$1]!) }
            .prefix(3).map { $0 }
    }
}
