import XCTest

/// A hands-free chat outside a workout turns itself off when nobody's
/// using it; a workout never does.
final class ConversationIdlePolicyTests: XCTestCase {
    typealias P = ConversationIdlePolicy
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func state(_ idle: TimeInterval, workout: Bool = false, guided: Bool = false,
                       speaking: Bool = false, awaiting: Bool = false, active: Bool = true) -> P.State {
        .init(conversationActive: active, inWorkout: workout, inGuidedRoutine: guided,
              coachSpeaking: speaking, awaitingReply: awaiting, lastTurnAt: now.addingTimeInterval(-idle))
    }

    func testEndsAfterTwoQuietMinutes() {
        XCTAssertFalse(P.shouldEndForIdle(state(P.idleLimit - 1), now: now))
        XCTAssertTrue(P.shouldEndForIdle(state(P.idleLimit), now: now))
    }

    func testNeverEndsAWorkoutOrRoutine() {
        XCTAssertFalse(P.shouldEndForIdle(state(3600, workout: true), now: now))
        XCTAssertFalse(P.shouldEndForIdle(state(3600, guided: true), now: now))
        XCTAssertFalse(P.shouldEndForBackground(conversationOrMicOn: true, inWorkout: true, inGuidedRoutine: false))
        XCTAssertFalse(P.shouldEndForBackground(conversationOrMicOn: true, inWorkout: false, inGuidedRoutine: true))
    }

    func testWaitsForCoachToFinish() {
        XCTAssertFalse(P.shouldEndForIdle(state(3600, speaking: true), now: now))
        XCTAssertFalse(P.shouldEndForIdle(state(3600, awaiting: true), now: now))
    }

    func testNothingToEnd() {
        XCTAssertFalse(P.shouldEndForIdle(state(3600, active: false), now: now))
        XCTAssertFalse(P.shouldEndForBackground(conversationOrMicOn: false, inWorkout: false, inGuidedRoutine: false))
    }

    func testLeavingTheAppEndsAChat() {
        XCTAssertTrue(P.shouldEndForBackground(conversationOrMicOn: true, inWorkout: false, inGuidedRoutine: false))
    }
}
