import XCTest

/// Counting past the target when the recogniser starts a fresh transcript
/// mid-set. Transcripts are Josh's, verbatim, from 2026-12-08 9:29.
final class CountHeardTests: XCTestCase {
    typealias V = WorkoutVoice

    func testFreshTranscriptMidSetCarriesOnFromTheCount() {
        // At 8, the recogniser restarted: "nine" came out as "No".
        XCTAssertEqual(V.countHeard(in: "No. 10.", base: 0, running: 8), 10)
        XCTAssertEqual(V.countHeard(in: "No. 10.en. Eleven", base: 0, running: 8), 11)
        XCTAssertEqual(V.countHeard(in: "No. Ten... Eleven.", base: 0, running: 8), 11)
        // Before the fix: read from the transcript's start, nothing counted.
        XCTAssertLessThanOrEqual(V.repCount(in: "No. 10.", from: 0), 8)
    }

    func testOrdinaryCountUnchanged() {
        let whole = "Two... Three., four, five, six. seven, eight"
        XCTAssertEqual(V.countHeard(in: whole, base: 0, running: 0), V.repCount(in: whole, from: 0))
        XCTAssertEqual(V.countHeard(in: whole, base: 0, running: 7), 8)
        XCTAssertEqual(V.countHeard(in: "One. two. Three", base: 0, running: 2), 3)
    }

    func testNotCountingStaysNotCounting() {
        // A stray far-off number mid-set doesn't jump the count.
        XCTAssertEqual(V.countHeard(in: "No. 30.", base: 0, running: 8), 8)
        // Describing, not counting.
        XCTAssertLessThanOrEqual(V.countHeard(in: "it was 2 sets at 10 reps", base: 0, running: 8), 8)
        // Nothing running: same as before.
        XCTAssertEqual(V.countHeard(in: "No. 10.", base: 0, running: 0), V.repCount(in: "No. 10.", from: 0))
    }
}
