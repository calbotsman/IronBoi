import XCTest

/// "From your devices": the screen must say what the coach thinks (same
/// RecoveryBaseline rules), and its words and trend must be honest about
/// missing data.
final class HealthDetailsTests: XCTestCase {
    typealias D = HealthDetails
    typealias Day = RecoveryBaseline.Daily

    private func days(_ value: Double, count: Int = 28, today: Double?) -> [Day] {
        (1...count).map { Day(daysAgo: $0, value: value) } + (today.map { [Day(daysAgo: 0, value: $0)] } ?? [])
    }

    func testMetricKeepsTwoWeeksOldestFirstButUsualFromAllFourWeeks() {
        let all = (1...28).map { Day(daysAgo: $0, value: $0 <= 13 ? 60 : 50) } + [Day(daysAgo: 0, value: 61)]
        let m = D.metric(all, flagged: false, sources: [])
        XCTAssertEqual(m.days.count, D.trendDays)
        XCTAssertEqual(m.days.first?.daysAgo, D.trendDays - 1)
        XCTAssertEqual(m.days.last?.daysAgo, 0)
        XCTAssertEqual(m.today, 61)
        XCTAssertEqual(m.usual, 50) // median of 13×60 and 15×50
    }

    func testBuildFlagsMatchTheCoach() {
        let d = D.build(restingHr: days(55, today: 63), hrv: days(50, today: 38),
                        sleep: [Day(daysAgo: 0, value: 7.5)], sources: ([], [], []), lastHeart: nil)
        XCTAssertTrue(d.restingHr.flagged)
        XCTAssertTrue(d.hrv.flagged)
        XCTAssertFalse(d.sleep.flagged)
        XCTAssertEqual(d.summary?.isLow, true)
        XCTAssertTrue(D.verdict(d.summary).hasPrefix("Recovery looks low today: resting heart rate is up and HRV is down"))
    }

    func testNothingIsNotNoSleep() {
        let d = D.build(restingHr: [], hrv: [], sleep: [], sources: ([], [], []), lastHeart: nil)
        XCTAssertFalse(d.hasData)
        XCTAssertNil(d.summary)
        XCTAssertFalse(d.sleep.flagged)
        XCTAssertEqual(D.verdict(nil), "Nothing from Health yet today.")
    }

    func testSleepUsualNeedsThreeNights() {
        XCTAssertNil(D.sleepMetric([Day(daysAgo: 0, value: 5), Day(daysAgo: 1, value: 7), Day(daysAgo: 2, value: 8)], sources: []).usual)
        let m = D.sleepMetric([Day(daysAgo: 0, value: 5), Day(daysAgo: 1, value: 7), Day(daysAgo: 2, value: 8), Day(daysAgo: 3, value: 6)], sources: [])
        XCTAssertEqual(m.usual, 7)
        XCTAssertTrue(m.flagged)
    }

    func testComparisonWords() {
        XCTAssertEqual(D.comparison(today: 62, usual: 55, unit: "bpm"), "7 bpm above your usual")
        XCTAssertEqual(D.comparison(today: 55.4, usual: 55, unit: "bpm"), "About your usual")
        XCTAssertEqual(D.comparison(today: 40, usual: 50, unit: "ms"), "10 ms below your usual")
        XCTAssertEqual(D.comparison(today: 6.2, usual: 7.5, unit: "h", decimals: 1), "1.3 h below your usual")
        XCTAssertEqual(D.comparison(today: 60, usual: nil, unit: "bpm"), "Not enough days for a usual yet")
        XCTAssertNil(D.comparison(today: nil, usual: 55, unit: "bpm"))
    }

    func testHoursMinutes() {
        XCTAssertEqual(D.hoursMinutes(7), "7 h")
        XCTAssertEqual(D.hoursMinutes(7.34), "7 h 20 m")
    }

    func testTopSourcesMostFrequentFirstCappedAtThree() {
        XCTAssertEqual(D.topSources(["Oura", "Apple Watch", "Apple Watch", "", "Whoop", "Garmin"]),
                       ["Apple Watch", "Oura", "Whoop"])
    }

    func testOneSignalIsNotLow() {
        let d = D.build(restingHr: days(55, today: 63), hrv: days(50, today: 50),
                        sleep: [], sources: ([], [], []), lastHeart: nil)
        XCTAssertEqual(D.verdict(d.summary), "One thing's off (resting heart rate is up), not enough to change today's plan.")
    }
}
