import XCTest

final class SetCountTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    /// Counts 1…`to` with `gap` seconds between numbers.
    private func counted(_ set: inout SetCount, to last: Int, gap: TimeInterval, from first: Int = 1,
                         startingAt t0: TimeInterval = 0) -> [SetCount.Step] {
        (first...last).enumerated().map { i, n in
            set.advance(to: n, at: start.addingTimeInterval(t0 + Double(i) * gap))
        }
    }

    func testReachingTargetDoesNotEndTheSet() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        let steps = counted(&set, to: 10, gap: 2)
        XCTAssertEqual(steps.last, .reachedTarget)
        XCTAssertEqual(steps.dropLast().filter { $0 != .rep }, [])
        // Counting on is just more reps.
        XCTAssertEqual(set.advance(to: 11, at: start.addingTimeInterval(22)), .rep)
        XCTAssertEqual(set.count, 11)
    }

    func testRepsPastTargetAreAllLogged() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = counted(&set, to: 13, gap: 2)
        XCTAssertEqual(set.repsToLog, 13)
    }

    func testFastConsecutiveNumbersAllCount() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = counted(&set, to: 10, gap: 2)
        // "eleven, twelve, thirteen" in one breath, each its own update.
        XCTAssertEqual(set.advance(to: 11, at: start.addingTimeInterval(18.3)), .rep)
        XCTAssertEqual(set.advance(to: 12, at: start.addingTimeInterval(18.6)), .rep)
        XCTAssertEqual(set.advance(to: 13, at: start.addingTimeInterval(18.9)), .rep)
        XCTAssertEqual(set.repsToLog, 13)
    }

    func testRepeatsAndStaleNumbersAreIgnored() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = counted(&set, to: 5, gap: 2)
        XCTAssertEqual(set.advance(to: 5, at: start.addingTimeInterval(9)), .ignored)
        XCTAssertEqual(set.advance(to: 3, at: start.addingTimeInterval(9)), .ignored)
        XCTAssertEqual(set.count, 5)
    }

    func testQuietWindowIsLongerShortOfTarget() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = counted(&set, to: 5, gap: 1)
        XCTAssertEqual(set.quietWindow, SetCount.quietShortOfTarget)
        _ = counted(&set, to: 10, gap: 1, from: 6, startingAt: 5)
        XCTAssertEqual(set.quietWindow, SetCount.quietPastTarget)
        XCTAssertLessThan(SetCount.quietPastTarget, SetCount.quietShortOfTarget)
    }

    func testGrindingRepsPastTargetGetMoreTime() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = counted(&set, to: 10, gap: 2)
        let brisk = set.quietWindow
        // A grinding rep, slower than the past-target floor allows for.
        let grind = SetCount.quietPastTarget
        _ = set.advance(to: 11, at: start.addingTimeInterval(18 + grind))
        XCTAssertEqual(set.quietWindow, min(SetCount.longestQuiet, grind * SetCount.paceAllowance))
        XCTAssertGreaterThan(set.quietWindow, brisk)
        // The next grind fits inside the window the last one opened.
        XCTAssertGreaterThan(set.quietWindow, grind)
    }

    func testQuietWindowIsCapped() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = set.advance(to: 1, at: start)
        _ = set.advance(to: 2, at: start.addingTimeInterval(SetCount.longestQuiet * 2))
        XCTAssertEqual(set.quietWindow, SetCount.longestQuiet)
    }

    func testDroppedWordSpreadsTheGapOverTheRepsItCovers() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = set.advance(to: 4, at: start)
        // "…four, [five lost], six" two reps in four seconds is 2 s a rep.
        _ = set.advance(to: 6, at: start.addingTimeInterval(4))
        XCTAssertEqual(set.slowestRep, 2, accuracy: 0.001)
    }

    func testStrayNumbersAreNotASet() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = counted(&set, to: 2, gap: 1)
        XCTAssertNil(set.repsToLog)
        _ = set.advance(to: SetCount.fewestToLog, at: start.addingTimeInterval(3))
        XCTAssertEqual(set.repsToLog, SetCount.fewestToLog)
    }

    func testSmallTargetLogsAtTarget() {
        var set = SetCount(exercise: 0, target: 2, eachSide: false)
        _ = counted(&set, to: 2, gap: 3)
        XCTAssertEqual(set.repsToLog, 2)
    }

    func testEachSideSwitchesAtTargetAndLogsTheWeakerSide() {
        var set = SetCount(exercise: 0, target: 8, eachSide: true)
        XCTAssertEqual(counted(&set, to: 8, gap: 2).last, .switchSides)
        XCTAssertEqual(set.firstSide, 8)
        XCTAssertEqual(set.count, 0)
        XCTAssertEqual(set.quietWindow, SetCount.quietBetweenSides)
        // The other side reaching the target doesn't switch again.
        XCTAssertEqual(counted(&set, to: 8, gap: 2, startingAt: 30).last, .reachedTarget)
        _ = set.advance(to: 9, at: start.addingTimeInterval(50))
        XCTAssertEqual(set.repsToLog, 8)
    }

    func testEachSideWithNoSecondSideLogsTheFirst() {
        var set = SetCount(exercise: 0, target: 8, eachSide: true)
        _ = counted(&set, to: 8, gap: 2)
        XCTAssertEqual(set.repsToLog, 8)
        // A stray "one" on the other side doesn't drag it down.
        _ = set.advance(to: 1, at: start.addingTimeInterval(40))
        XCTAssertEqual(set.repsToLog, 8)
    }

    func testMicReopensOnceRepsStopWhileSetStaysOpen() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = counted(&set, to: 11, gap: 1)
        XCTAssertEqual(set.repsStoppedAfter, SetCount.stoppedFloor)
        XCTAssertLessThan(set.repsStoppedAfter, set.quietWindow)
        XCTAssertEqual(set.lastRepAt, start.addingTimeInterval(10))
    }

    func testMicReopensLaterForSlowReps() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = counted(&set, to: 10, gap: 4)
        XCTAssertEqual(set.repsStoppedAfter, 4 * SetCount.stoppedAllowance, accuracy: 0.001)
        XCTAssertLessThanOrEqual(set.repsStoppedAfter, set.quietWindow)
    }

    func testMicNeverReopensAfterTheSetCloses() {
        var set = SetCount(exercise: 0, target: 10, eachSide: false)
        _ = set.advance(to: 1, at: start)
        _ = set.advance(to: 2, at: start.addingTimeInterval(SetCount.longestQuiet))
        XCTAssertEqual(set.repsStoppedAfter, set.quietWindow)
    }
}

/// What was said in the 2026-12-02 workout (the phone's own voice log, phone
/// mic a few feet away with AirPods in) that the app let go by.
final class CasualVoiceTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 0)

    /// The count the app would hold after these utterances, each its own
    /// transcript at `at` seconds — trackReps in CoachStageView, without the
    /// view: a normal count if the words make one, else the pickup.
    private func count(after heard: [(text: String, at: TimeInterval)]) -> Int {
        var count = 0
        var pickup = CountPickup()
        for (text, at) in heard {
            guard WorkoutVoice.looksLikeCounting(text, running: count > 0) else { continue }
            var next = WorkoutVoice.repCount(in: text, from: count)
            if count == 0, next == 0 {
                guard let number = WorkoutVoice.bareNumber(text),
                      let taken = pickup.hear(number, at: t0.addingTimeInterval(at)) else { continue }
                next = taken
            }
            pickup.reset()
            count = max(count, next)
        }
        return count
    }

    // MARK: Counts that never started

    func testRisingBareNumbersTakeUpTheCount() {
        // 9:50:44 "Four." 9:50:51 "Six." 9:50:57 "Hey." 9:51:06 "11.": stayed at 0.
        XCTAssertEqual(count(after: [("Four.", 0), ("Six.", 7)]), 6)
        XCTAssertEqual(count(after: [("Four.", 0), ("Six.", 7), ("Hey.", 13), ("11.", 22)]), 11)
        // 10:35:39 "Four." :45 "Six." :49 "Seven".
        XCTAssertEqual(count(after: [("Four.", 0), ("Six.", 6), ("Seven", 10)]), 7)
        // 9:46:09 "Six." 9:46:15 "Hey." 9:46:21 "10." 9:46:30 "13." (was logged as 3 reps).
        XCTAssertEqual(count(after: [("Six.", 0), ("Hey.", 6), ("10.", 12), ("13.", 21)]), 13)
        // 9:38:47 "Hey. four." then 9:38:51 "Six".
        XCTAssertEqual(count(after: [("Hey. four.", 0), ("Six", 4)]), 6)
        // 9:52:56 "Four. Four." then "Six. Seven": the old two-in-a-row rule still does it.
        XCTAssertEqual(count(after: [("Four. Four.", 0), ("Six. Seven", 5)]), 7)
    }

    func testOneStrayNumberNeverCounts() {
        XCTAssertEqual(count(after: [("Four.", 0)]), 0)
        XCTAssertEqual(count(after: [("Six.", 0)]), 0)
        XCTAssertEqual(count(after: [("11.", 0)]), 0)
        XCTAssertEqual(count(after: [("Hey.", 0)]), 0)
        XCTAssertEqual(count(after: [("Hey.", 0), ("Hey.", 5)]), 0)
    }

    func testNumbersThatAreNotACountAreLeftAlone() {
        // The same number twice, or falling.
        XCTAssertEqual(count(after: [("Four.", 0), ("Four.", 5)]), 0)
        XCTAssertEqual(count(after: [("Ten.", 0), ("Six.", 6)]), 0)
        // Said in one breath: a weight or a correction, not two reps.
        XCTAssertEqual(count(after: [("Four.", 0), ("Six.", 0.6)]), 0)
        XCTAssertEqual(count(after: [("20.", 0), ("25.", 1.5)]), 0)
        // Too far apart to be one set.
        XCTAssertEqual(count(after: [("Four.", 0), ("Six.", 40)]), 0)
        XCTAssertEqual(count(after: [("Four.", 0), ("Five.", 9)]), 0)
        // Too big a jump.
        XCTAssertEqual(count(after: [("Four.", 0), ("15.", 30)]), 0)
        // Weights: "forty", "45", "forty five", "45 pounds", "25 each".
        XCTAssertNil(WorkoutVoice.bareNumber("Forty."))
        XCTAssertNil(WorkoutVoice.bareNumber("45."))
        XCTAssertNil(WorkoutVoice.bareNumber("45 pounds"))
        XCTAssertNil(WorkoutVoice.bareNumber("25 each"))
        XCTAssertEqual(count(after: [("Forty.", 0), ("Forty five.", 4)]), 0)
        XCTAssertEqual(count(after: [("35.", 0), ("40.", 12)]), 0)
        // Sentences with numbers in them (Coach's own lines, the room).
        XCTAssertNil(WorkoutVoice.bareNumber("Set 2 done. Rest 60 seconds."))
        XCTAssertNil(WorkoutVoice.bareNumber("Six more to go"))
        XCTAssertNil(WorkoutVoice.bareNumber("I need to change your barbell back squad."))
        XCTAssertEqual(count(after: [("That's four.", 0), ("Six left.", 6)]), 0)
    }

    func testPickupKeepsTheFirstTimeForARepeatedPartial() {
        // The transcript grows as you speak: "Four" then "Four." a moment on.
        var pickup = CountPickup()
        XCTAssertNil(pickup.hear(4, at: t0))
        XCTAssertNil(pickup.hear(4, at: t0.addingTimeInterval(5)))
        XCTAssertEqual(pickup.hear(6, at: t0.addingTimeInterval(7)), 6)
    }

    func testThirteenIsNotOneThree() {
        // 9:46:30 and 9:53:19: `count 0 → 3 (heard: 13.)`.
        XCTAssertEqual(WorkoutVoice.repCount(in: "13."), 0)
        XCTAssertNil(WorkoutVoice.splitCount("13", expected: 1))
        XCTAssertEqual(WorkoutVoice.repCount(in: "13.", from: 10), 13)
        XCTAssertEqual(WorkoutVoice.repCount(in: "13.", from: 12), 13)
        XCTAssertEqual(WorkoutVoice.repCount(in: "11, 12", from: 10), 12)
        // Glued counts still split (10:06:14 "One 12", "One 123 34 five").
        XCTAssertEqual(WorkoutVoice.repCount(in: "12"), 2)
        XCTAssertEqual(WorkoutVoice.repCount(in: "One 12"), 2)
        XCTAssertEqual(WorkoutVoice.repCount(in: "One 123 34 five"), 5)
        XCTAssertEqual(WorkoutVoice.splitCount("12456", expected: 1), [1, 2, 4, 5, 6])
        XCTAssertEqual(WorkoutVoice.splitCount("8910", expected: 8), [8, 9, 10])
    }

    func testHeyIsEightOnlyWhereEightBelongs() {
        XCTAssertEqual(WorkoutVoice.repCount(in: "Hey.", from: 6), 8)
        XCTAssertEqual(WorkoutVoice.repCount(in: "Hey.", from: 7), 8)
        XCTAssertEqual(WorkoutVoice.repCount(in: "Hey."), 0)
        XCTAssertEqual(WorkoutVoice.repCount(in: "Hey.", from: 3), 3)
        XCTAssertEqual(WorkoutVoice.repCount(in: "Hey.", from: 9), 9)
        XCTAssertFalse(WorkoutVoice.isOnlyNumbers("Hey."))
    }

    // MARK: Said to the coach and dropped

    func testWhatAsksForARepeat() {
        // 9:45:54 "What", 10:35:30 "What?", 10:18:44 "Sorry, what the fuck?"
        for text in ["What", "What?", "Sorry, what the fuck?", "Huh?", "Wait, what?", "Say that again", "What was that?"] {
            XCTAssertTrue(WorkoutVoice.asksWhat(text), text)
        }
        for text in ["What? Two.", "What's next", "What weight should I use?", "There she is.", "Hey.", "Free.",
                     "what are you doing after this", "Four."] {
            XCTAssertFalse(WorkoutVoice.asksWhat(text), text)
        }
    }

    func testNeverMindTakesBack() {
        // 9:35:42 "Never mind." right after "I need to change your barbell back squad."
        for text in ["Never mind.", "Nevermind", "Oh, never mind", "Forget it.", "Actually, scratch that"] {
            XCTAssertTrue(WorkoutVoice.takesBack(text), text)
        }
        for text in ["Never", "Mind your step", "I never mind the heavy ones on leg day", "Forget", "Hey."] {
            XCTAssertFalse(WorkoutVoice.takesBack(text), text)
        }
    }

    func testGymNoiseIsStillDropped() {
        // The 2026-10-15 loop: none of these reach the coach, and none gets a caption.
        for text in ["E", "Hey", "There she is.", "uh", "Free.", "Never mind."] {
            XCTAssertFalse(WorkoutVoice.worthSendingMidWorkout(text, justAsked: false), text)
            XCTAssertFalse(WorkoutVoice.soundsMeantForCoach(text), text)
        }
        XCTAssertFalse(WorkoutVoice.worthSendingMidWorkout("What? Two.", justAsked: false))
        XCTAssertTrue(WorkoutVoice.soundsMeantForCoach("Sorry, what the fuck?"))
        XCTAssertTrue(WorkoutVoice.soundsMeantForCoach("What?"))
        XCTAssertFalse(WorkoutVoice.soundsMeantForCoach("Four. Six."))
    }

    // MARK: Plain words for a swap

    private func ex(_ name: String) -> ActiveWorkoutExercise {
        ActiveWorkoutExercise(exerciseIndex: 0, name: name, targetSets: 3, targetReps: 10, targetWeight: 135,
                              completedSets: [], exerciseDone: false, notes: nil, eachSide: nil)
    }

    func testPlainWordsForASwap() {
        let exercises = [ex("Walking Lunges"), ex("Barbell Back Squat"), ex("Hammer Curls")]
        func parse(_ text: String, current: Int? = 0) -> WorkoutEdit? {
            WorkoutEdit.parse(text, exercises: exercises, current: current)
        }
        // 9:35:33, as heard. It went to the text coach.
        XCTAssertEqual(parse("I need to change your barbell back squad."), .swapForSomething(1))
        // 9:38:12, as heard.
        XCTAssertEqual(parse("Let's swap that bar out back squad."), .swapForSomething(1))
        XCTAssertEqual(parse("I need to change the barbell back squat"), .swapForSomething(1))
        XCTAssertEqual(parse("can we do something else instead of squats"), .swapForSomething(1))
        XCTAssertEqual(parse("I want to swap the squats today"), .swapForSomething(1))
        XCTAssertEqual(parse("let's swap that out"), .swapForSomething(0))
        XCTAssertEqual(parse("Can we change this one?"), .swapForSomething(0))
        XCTAssertEqual(parse("can we do something else"), .swapForSomething(0))
        XCTAssertEqual(parse("I want a different exercise"), .swapForSomething(0))
        // Not a swap: nothing named that's in the workout, questions, "not",
        // other things people change.
        for text in ["I need to change my shoes", "I need to change", "let's swap that out", "change the music",
                     "I don't want to change the squat", "should I change the squat?", "what else can we do",
                     "I need to change the weight", "let's do something else after this workout",
                     "Or maybe not, I don't know.", "Never mind."] {
            let current: Int? = text == "let's swap that out" ? nil : 0
            XCTAssertNil(parse(text, current: current), text)
        }
    }
}
