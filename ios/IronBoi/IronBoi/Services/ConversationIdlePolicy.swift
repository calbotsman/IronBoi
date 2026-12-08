import Foundation

/// When a hands-free conversation outside a workout should switch itself
/// off, so the mic, speech recognition, audio engine and an always-on
/// screen don't run for hours after you've walked away.
///
/// A workout or a guided warm-up/cooldown is never ended here: there the
/// mic staying open (even locked, in a pocket) is the point.
enum ConversationIdlePolicy {
    /// No turn (nothing said and sent, nothing said back) for this long:
    /// you've moved on. Long enough to think about an answer, look
    /// something up or be interrupted for a moment.
    static let idleLimit: TimeInterval = 120

    struct State {
        var conversationActive: Bool
        var inWorkout: Bool
        var inGuidedRoutine: Bool
        var coachSpeaking: Bool
        var awaitingReply: Bool
        var lastTurnAt: Date?
    }

    /// End it because nothing has happened for `idleLimit`.
    static func shouldEndForIdle(_ s: State, now: Date) -> Bool {
        guard s.conversationActive, !s.inWorkout, !s.inGuidedRoutine,
              !s.coachSpeaking, !s.awaitingReply, let last = s.lastTurnAt else { return false }
        return now.timeIntervalSince(last) >= idleLimit
    }

    /// End it because the app left the screen (locked, another app). The
    /// app keeps background audio for workouts only; outside one, a mic
    /// left open in the background is pure battery drain.
    static func shouldEndForBackground(conversationOrMicOn: Bool, inWorkout: Bool, inGuidedRoutine: Bool) -> Bool {
        conversationOrMicOn && !inWorkout && !inGuidedRoutine
    }
}
