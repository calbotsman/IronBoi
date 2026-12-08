import XCTest

/// 2026-12-02: "HIIT Sprints (20s on/10s off)" ran like a lift, with a
/// one-minute rest between rounds. An exercise named by its clock is timed
/// rounds: 20 on the clock, 10 off.
final class IntervalTests: XCTestCase {
    func testReadsTheClockFromTheName() {
        let hiit = ExerciseKnowledge.interval("HIIT Sprints (20s on/10s off)")
        XCTAssertEqual(hiit?.work, 20)
        XCTAssertEqual(hiit?.rest, 10)
        XCTAssertEqual(ExerciseKnowledge.interval("Bike 30 on 30 off")?.rest, 30)
        XCTAssertEqual(ExerciseKnowledge.interval("Tabata: 20 sec on, 10 sec off")?.work, 20)
        XCTAssertEqual(ExerciseKnowledge.interval("Rower 40 seconds on / 20 seconds off")?.rest, 20)
    }

    func testOtherExercisesAreNotIntervals() {
        for name in ["Barbell Bench Press", "Plank", "Step-ups on a box", "Hands-off Push-ups", "Turn on 2 off"] {
            XCTAssertNil(ExerciseKnowledge.interval(name), name)
        }
    }

    /// The plan stores these as 8 sets of 1: the round is still 20 seconds.
    func testARoundIsItsWorkSeconds() {
        XCTAssertTrue(ExerciseKnowledge.isTimed("HIIT Sprints (20s on/10s off)"))
        XCTAssertEqual(ExerciseKnowledge.seconds("HIIT Sprints (20s on/10s off)", target: 1), 20)
        XCTAssertEqual(ExerciseKnowledge.seconds("Plank", target: 45), 45)
    }
}
