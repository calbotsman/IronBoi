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
        XCTAssertEqual(V.countHeard(in: "Uh. 30.", base: 0, running: 8), 8)   // ("No" at 8 is nine: testNoAfterEightIsNine)
        // Describing, not counting.
        XCTAssertLessThanOrEqual(V.countHeard(in: "it was 2 sets at 10 reps", base: 0, running: 8), 8)
        // Nothing running: same as before.
        XCTAssertEqual(V.countHeard(in: "No. 10.", base: 0, running: 0), V.repCount(in: "No. 10.", from: 0))
    }

    // 2026-12-08: the recogniser wrote "nine" as "No".
    func testNoAfterEightIsNine() {
        XCTAssertEqual(WorkoutVoice.repCount(in: "six seven eight no ten"), 10)
        XCTAssertEqual(WorkoutVoice.repCount(in: "No", from: 8), 9)
        XCTAssertEqual(WorkoutVoice.countHeard(in: "No. Ten. Eleven.", base: 0, running: 8), 11)
    }

    func testNoIsNeverASkipOrAStart() {
        XCTAssertEqual(WorkoutVoice.repCount(in: "no"), 0)
        XCTAssertEqual(WorkoutVoice.repCount(in: "no", from: 7), 7)   // only ever the very next number
        XCTAssertEqual(WorkoutVoice.repCount(in: "no", from: 5), 5)
        XCTAssertFalse(WorkoutVoice.isOnlyCounting("no"))
        XCTAssertFalse(WorkoutVoice.isOnlyCounting("no I don't know"))
    }

    // 2026-12-09, reverse lunge: side two's "one, two" shares a transcript
    // with side one's "four… eight". Read whole, it's 8; the stage reads
    // only from where side two began (CoachStageView.countText).
    func testOtherSideReadsOnlyItsOwnWords() {
        let whole = "Four. Five. Six. Seven. Eight. One. Two."
        XCTAssertEqual(V.countHeard(in: whole, base: 0, running: 2), 8)   // the bug
        let sideTwo = String(whole.dropFirst("Four. Five. Six. Seven. Eight.".count))
        XCTAssertEqual(V.countHeard(in: sideTwo, base: 0, running: 2), 2)
        XCTAssertEqual(V.countHeard(in: sideTwo + " three", base: 0, running: 2), 3)
    }

    // 2026-12-09: counting after a rest, with a stray word first.
    func testTwoNumbersInARowAreCountingWhateverCameFirst() {
        XCTAssertTrue(V.looksLikeCounting("What? Two, three."))
        XCTAssertTrue(V.looksLikeCounting("Well. Four. Five."))
        XCTAssertEqual(V.repCount(in: "What? Two, three."), 3)
        XCTAssertEqual(V.repCount(in: "Well. Four. Five."), 5)
        // Still talk: no run of numbers.
        XCTAssertFalse(V.looksLikeCounting("give me three sets of eight"))
        XCTAssertFalse(V.looksLikeCounting("It's about right, I guess."))
        XCTAssertFalse(V.looksLikeCounting("I did 3 sets"))
        // Review: quantities during a rest aren't a set starting.
        XCTAssertFalse(V.looksLikeCounting("give me 2 3 more minutes"))
        XCTAssertFalse(V.looksLikeCounting("rest 4 5 minutes"))
        XCTAssertFalse(V.looksLikeCounting("can I get 2 3 minutes"))
    }

    func testHeyHelloIsCallingForMYO() {
        XCTAssertTrue(V.callsForAttention(["So...", "Hey.", "Hello."]))
        XCTAssertTrue(V.callsForAttention(["Hey.", "Hello."]))
        XCTAssertFalse(V.callsForAttention(["Hey."]))              // once is the room
        XCTAssertFalse(V.callsForAttention(["Sucks.", "Fuck."]))   // no call
    }
}
