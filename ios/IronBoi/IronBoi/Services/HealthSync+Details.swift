import Foundation
import HealthKit

/// The reads behind "From your devices" (HealthDetailsView). Only what MYO
/// already has permission for: recovery types behind "Coach reads
/// recovery", heart rate behind "Save workouts to Apple Health". Nothing
/// here is sent anywhere; it's read for the screen and dropped.
extension HealthSync {
    func readDetails(now: Date = Date()) async -> HealthDetails? {
        guard isAvailable, recoveryEnabled || enabled else { return nil }
        let bpmUnit = HKUnit.count().unitDivided(by: .minute())
        let since = now.addingTimeInterval(-Double(HealthDetails.trendDays) * 86_400)

        var restingHr: [RecoveryBaseline.Daily] = []
        var hrv: [RecoveryBaseline.Daily] = []
        var sleep: [RecoveryBaseline.Daily] = []
        var sources: (restingHr: [String], hrv: [String], sleep: [String]) = ([], [], [])
        if recoveryEnabled {
            async let r = dailyAverages(.restingHeartRate, unit: bpmUnit, now: now)
            async let h = dailyAverages(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), now: now)
            async let s = nightlySleep(now: now)
            async let rs = sourceNames(HKQuantityType(.restingHeartRate), since: since, now: now)
            async let hs = sourceNames(HKQuantityType(.heartRateVariabilitySDNN), since: since, now: now)
            restingHr = await r
            hrv = await h
            let nights = await s
            sleep = nights.days
            sources = (await rs, await hs, nights.sources)
        }
        let lastHeart = enabled ? await latestHeartRate(unit: bpmUnit) : nil
        let details = HealthDetails.build(restingHr: restingHr, hrv: hrv, sleep: sleep,
                                          sources: sources, lastHeart: lastHeart)
        return details.hasData ? details : nil
    }

    /// Hours asleep in each 24 h window ending now (daysAgo 0 = the last
    /// 24 h), merged across sources (RecoveryBaseline.sleepHours).
    private func nightlySleep(now: Date) async -> (days: [RecoveryBaseline.Daily], sources: [String]) {
        let start = now.addingTimeInterval(-Double(HealthDetails.trendDays) * 86_400)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis),
                                         predicate: HKQuery.predicateForSamples(withStart: start, end: now))],
            sortDescriptors: [])
        do {
            let asleepValues = HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue)
            let asleep = try await descriptor.result(for: store).filter { asleepValues.contains($0.value) }
            let intervals = asleep.map { DateInterval(start: $0.startDate, end: max($0.startDate, $0.endDate)) }
            let days = (0..<HealthDetails.trendDays).compactMap { daysAgo -> RecoveryBaseline.Daily? in
                let end = now.addingTimeInterval(-Double(daysAgo) * 86_400)
                let window = DateInterval(start: end.addingTimeInterval(-86_400), end: end)
                return RecoveryBaseline.sleepHours(asleep: intervals, in: window).map { .init(daysAgo: daysAgo, value: $0) }
            }
            return (days, HealthDetails.topSources(asleep.map(\.sourceRevision.source.name)))
        } catch {
            AudioHub.log("health details sleep read failed: \(error.localizedDescription)")
            return ([], [])
        }
    }

    /// Which apps and devices wrote this type lately.
    private func sourceNames(_ type: HKQuantityType, since: Date, now: Date) async -> [String] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: HKQuery.predicateForSamples(withStart: since, end: now))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 200)
        let samples = (try? await descriptor.result(for: store)) ?? []
        return HealthDetails.topSources(samples.map(\.sourceRevision.source.name))
    }

    private func latestHeartRate(unit: HKUnit) async -> HealthDetails.LastHeart? {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.heartRate))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 1)
        guard let sample = try? await descriptor.result(for: store).first else { return nil }
        let bpm = Int(sample.quantity.doubleValue(for: unit).rounded())
        guard (25...250).contains(bpm) else { return nil }
        return .init(bpm: bpm, at: sample.endDate, source: sample.sourceRevision.source.name)
    }
}
