import AVFoundation
import SwiftUI
import UIKit

/// The Coach tab, voice first: the coach's body in the middle, what was just
/// said underneath, one big button to talk. Typing and the full conversation
/// are one tap away but no longer the default.
///
/// A voice turn: tap → listen → pause (or tap) → send to the real coach (plan
/// tools, memory, safety) → the reply is captioned and read aloud. Tapping
/// while Coach speaks cuts it off and listens — the orb yields.
struct CoachStageView: View {
    @EnvironmentObject private var appModel: AppModel
    @ObservedObject var voiceInput: VoiceInputEngine
    @ObservedObject var voice: CoachVoice
    @ObservedObject var director: BodyDirector
    /// Live voice (beta): Gemini Live instead of the regular loop, outside
    /// a workout, when switched on in Your coach.
    @StateObject private var live = LiveVoiceSession()
    var askedForWorkout = 0
    /// The latest typed message — handled exactly like the same words said
    /// out loud (set logging, workout changes, rest day, style…).
    var typed: TypedLine? = nil
    @Binding var showKeyboard: Bool

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("coachSpeaksReplies") private var speaksReplies = true
    /// How much Coach says, and how — set by what you tell it.
    @AppStorage(CoachingStyle.tipsKey) private var tipsSetting = CoachingStyle.Tips.full.rawValue
    @AppStorage(CoachingStyle.toneKey) private var toneSetting = CoachingStyle.Tone.hype.rawValue
    private var tips: CoachingStyle.Tips { CoachingStyle.Tips(rawValue: tipsSetting) ?? .full }
    private var tone: CoachingStyle.Tone { CoachingStyle.Tone(rawValue: toneSetting) ?? .hype }
    /// The lift being taught out loud: what the body does on each spoken line.
    @State private var lessonPlan: LessonPlan?
    /// The beat the body is acting out right now.
    @State private var lessonCue: LessonCue?
    /// When Coach last stopped talking — a bare "stop" right after means
    /// "stop talking"; long after, it's a lyric.
    @State private var voiceStoppedAt: Date?
    /// The "noisy? turn on Voice Isolation" tip, shown the first couple of
    /// workouts unless it's already on.
    @State private var showIsolationTip = false
    /// "Skip your rest day?" — asked on screen, and out loud when it was
    /// asked for out loud.
    @State private var askingSkipRestDay = false
    /// The day a missed session was last mentioned on opening: once a day.
    @AppStorage("missedSessionOfferedOn") private var missedOfferedOn = ""
    /// Start is swapping out a stale session; that's not the workout ending.
    @State private var restartingWorkout = false
    /// A short on-screen note under the coach ("Your workout's ready…"),
    /// for when it isn't spoken, or as well as.
    @State private var notice: String?
    /// Captions mode (Coach doesn't talk): the last reply, on screen above
    /// what you're saying, since it isn't heard.
    @State private var captionReply: String?
    /// The Sound sheet: voice on/off, Coach's level, how much music dips.
    @State private var showSound = false
    /// Captions mode: tap the caption for the whole thread; pull down to close.
    @State private var showThread = false
    /// The message being handled was typed, not said.
    @State private var typedTurn = false
    /// Message ids that existed when a typed message went out; the first new
    /// finished coach message after that is the reply to show as text.
    @State private var typedReplyAfter: Set<String>?
    /// A typed-to reply, written out under the coach until you move on.
    @State private var textReply: CoachMessage?
    /// When it started writing out, so it doesn't re-type when redrawn.
    @State private var textReplyShownAt = Date()
    /// When the app was last opened; replies from before it stay in the thread.
    @State private var openedAt = Date()
    @State private var leftAt: Date?
    /// When the open question (swap offer, rest day) was put to you; spoken
    /// answers only count for a little while after. Taps always do.
    @State private var questionAskedAt: Date?
    /// "Swap the bench": alternatives on offer for one lift.
    @State private var swapChoice: SwapChoice?
    /// The welcome already said, so it's said once (not on every launch).
    @AppStorage("welcomeHeardId") private var welcomeHeardId = ""
    /// The welcome, shown as its own title card (not a chat reply) until
    /// you start, talk or type. Holds the name it greeted you by, if any.
    @State private var welcomeCard: String??
    /// Before the first workout: why MYO wants the mic, before iOS asks.
    @State private var askingMicPermission = false
    /// Explained once; after a "Not now", iOS asks the first time you talk.
    @AppStorage("micPermissionExplained") private var micExplained = false
    /// The day the workout was going to start when the mic question came up.
    @State private var pendingStartDayKey: String?
    /// After a workout: "Want a nudge on training days?"
    @State private var showReminderSetup = false
    @State private var reminderTime = Date()
    @ObservedObject private var reminders = TrainingReminders.shared

    struct SwapChoice {
        let index: Int
        let from: String
        let options: [ExerciseSwapOption]
    }
    @AppStorage("voiceIsolationTipsShown") private var isolationTipsShown = 0
    /// When Coach last asked you something — mid-workout, an answer
    /// doesn't need "MYO" in front of it.
    @State private var askedAt: Date?
    /// Message ids that existed when a voice turn was sent; the first new
    /// finished coach message after that is the reply to read aloud.
    @State private var awaitingReplyAfter: Set<String>?
    /// When that question went out: a reply that turns up much later (the
    /// signal dropped) is shown, not spoken out of the blue.
    @State private var awaitingSince = Date()
    /// A hands-free conversation is running: listen → you pause → Coach
    /// thinks → Coach speaks → listen again, until you tap.
    @State private var conversationActive = false
    /// Last thing said either way, for ending a hands-free chat you've
    /// walked away from (ConversationIdlePolicy).
    @State private var lastTurnAt: Date?
    /// You talked over Coach (or tapped) — keep the words already heard.
    @State private var cutIn = false
    /// When listening last restarted on its own; three restarts inside ten
    /// seconds with nothing heard means the recognizer is failing — stop.
    @State private var silentRestarts: [Date] = []
    /// What you said while Coach was still answering, sent after.
    @State private var heldUtterances: [String] = []
    /// A reply that arrived while you were mid-sentence, or mid-count.
    @State private var heldReply: CoachMessage?
    @State private var heldReplyAt: Date?
    /// The set being counted out loud, if any. It's logged once, when the
    /// set ends — not when the count reaches the target.
    @State private var setCount: SetCount?
    /// The count's reps have stopped (the set may still take one more): the
    /// live coach's mic is open again.
    @State private var liveEarsReopened = false
    /// Reps counted so far in this set.
    private var repCount: Int { setCount?.count ?? 0 }
    /// Live voice: who has the mic and when live is tried again.
    @State private var livePolicy = LiveVoicePolicy()
    @State private var liveRetryTask: Task<Void, Never>?
    @State private var liveHandOverTask: Task<Void, Never>?
    /// When you last said something the mic caught (for the latency line).
    @State private var lastHeardAt: Date?
    /// Listening was stopped by a local workout command, which restarts it
    /// itself — the timeout handler shouldn't also restart it.
    @State private var restartHandledLocally = false
    @State private var restartMarks = 0
    /// One side of an each-side lift counted to target: its reps, while the
    /// other side is counted from one.
    private var firstSide: Int? { setCount?.firstSide }
    /// A weight read as something other than said ("80" holding 35s → 40
    /// each), asked back as "Right?": a "no" puts it as said.
    @State private var weightCheck: (exercise: Int, request: WeightRequest, at: Date)?
    /// The count reached before the current transcript began; counting
    /// carries across the recognizer's restarts.
    @State private var countBase = 0
    /// How much of the transcript had been read when the last number
    /// counted: what comes after it is the newest words.
    @State private var countedThrough = 0
    /// Where in the transcript the current count's words start. A fresh
    /// "one, two" for the other side arrives in the same transcript as the
    /// first side's numbers; 2026-12-09 the next word re-read "four… eight"
    /// and side two jumped straight to 8. Only words from here on count.
    @State private var countTextStart = 0
    /// Short things said mid-workout that were dropped as noise, last 20 s.
    @State private var recentDrops: [(at: Date, text: String)] = []
    private func countText(_ transcript: String) -> String {
        countTextStart > 0 ? String(transcript.dropFirst(min(countTextStart, transcript.count))) : transcript
    }
    /// Lifts you asked to count one side at a time ("count both sides"),
    /// on top of the ones known to be single-sided. Kept on the phone.
    @AppStorage("eachSideExercises") private var eachSideSaved = ""
    private func eachSide(_ name: String) -> Bool {
        WorkoutVoice.isEachSide(name) || eachSideSaved.split(separator: "|").contains { $0 == name }
    }
    /// The same for a lift in today's workout, where "10 reps each side" in
    /// the plan can turn it on too.
    private func eachSide(_ exercise: ActiveWorkoutExercise) -> Bool {
        WorkoutVoice.isEachSide(exercise) || eachSide(exercise.name)
    }

    /// "Count both sides", "each side please", "both arms at once".
    private func handleSidesRequest(_ text: String) -> Bool {
        guard let exercise = currentExercise else { return false }
        let t = text.lowercased()
        func says(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        guard t.split(separator: " ").count <= 12 else { return false }
        var names = Set(eachSideSaved.split(separator: "|").map(String.init))
        if says(#"\b(both (at once|together|at the same time)|not each side|not per side|same time)\b"#) {
            names.remove(exercise.name)
            eachSideSaved = names.sorted().joined(separator: "|")
            confirm("Got it. Both sides together on \(Self.short(exercise.name)).")
            return true
        }
        guard says(#"\b(count (off )?(both|each) sides?|(each|per|every) side|both sides|one side at a time|each arm|each leg|per arm|per leg)\b"#),
              !eachSide(exercise.name) else { return false }
        names.insert(exercise.name)
        eachSideSaved = names.sorted().joined(separator: "|")
        appModel.rememberFromUser(factId: "each-side-\(Self.slug(exercise.name))", category: "preference",
                                  content: "Does \(exercise.name) one side at a time and wants each side counted.")
        confirm("Got it. I'll count each side on \(Self.short(exercise.name)): \(exercise.targetReps) a side.")
        return true
    }

    /// Closes the count after a quiet stretch.
    @State private var closeCountTask: Task<Void, Never>?
    /// Resting between sets: when the rest ends. The status line counts it
    /// down and the blob breathes slow until "go".
    @State private var restEndsAt: Date?
    /// When the current rest began: the last rep of the set it follows.
    @State private var restStartedAt: Date?
    @State private var restTask: Task<Void, Never>?
    /// The live coach's context note waiting to go, and the last one sent.
    @State private var contextNoteTask: Task<Void, Never>?
    @State private var lastContextNote: String?
    /// A timed hold in progress (a plank, a carry): when it started and ends.
    @State private var holdStartedAt: Date?
    @State private var holdEndsAt: Date?
    @State private var holdTask: Task<Void, Never>?
    @State private var holdCountdownTask: Task<Void, Never>?
    /// What Coach says after a set: useful, never repeated, tuned by you.
    @State private var advisor = WorkoutCoaching.SetAdvisor()
    /// The last thing the advisor said, so "stop telling me that" and
    /// "that's helpful" know what you mean, and an answer to its question
    /// lands on the right lift.
    @State private var lastAdvice: (kind: WorkoutCoaching.SetAdvisor.Kind, text: String, exercise: Int, at: Date)?
    /// How the last set went (from reps, or what you said): sets the rest.
    @State private var lastEffort: WorkoutCoaching.Effort?
    /// "I can't do this set" — Coach asked what's wrong, for this lift.
    @State private var cantDoAskedFor: (exercise: Int, at: Date)?
    /// The last line Coach said out loud, for "stop telling me that".
    @State private var lastCoachLine = ""
    /// A warm-up or cooldown being walked through, one timed move at a time.
    @State private var guided: GuidedRoutine?
    @State private var guidedTask: Task<Void, Never>?
    /// The cooldown on offer after the top stretch was named: "want the rest?"
    @State private var cooldownOffer: [WorkoutCoaching.Move]?
    @State private var cooldownOfferedAt: Date?
    /// Sets done per lift, kept as the workout goes, for the cooldown after
    /// it's over (the workout itself is gone by then).
    @State private var workDone: [String: Int] = [:]
    @State private var workOrder: [String] = []
    /// The warm-up hasn't happened yet this workout: if it's cut short (the
    /// conversation restarts), it's offered again when the mic comes back.
    @State private var warmupPending = false

    struct GuidedRoutine: Equatable {
        enum Kind { case warmup, cooldown }
        let kind: Kind
        let moves: [WorkoutCoaching.Move]
        var index: Int
        var side: Int
        var endsAt: Date
        var move: WorkoutCoaching.Move { moves[index] }
    }
    /// What Coach hadn't said yet when you cut in — offered back once the
    /// set is logged ("want the rest of what I was saying?").
    @State private var interruptedSpeech: String?
    @State private var resumeOffered = false
    @State private var lastSpokenText = ""
    /// The body's resting place, measured from the layout.
    @State private var orbSlot: CGRect?
    /// Today's workout card, shown below the body (never over it) when you
    /// ask for your workout.
    @State private var showTodayCard = false
    /// The workout in progress: full card (body shrinks above it) or the
    /// minimized bar above the controls (body keeps its space).
    @State private var workoutExpanded = false

    /// The exercise you're on, as the coach's body demonstrates it.
    private var currentMotion: ExerciseMotion? {
        guard let index = appModel.currentExerciseIndex,
              let current = appModel.activeWorkout?.exercises[index] else { return nil }
        return ExerciseMotion.match(current.name)
    }

    /// The stage's size, for placing the body when nothing else is open.
    @State private var stageSize: CGSize = .zero
    /// Top of whatever sits at the bottom of the stage (the live workout
    /// card, else the controls), in the stage's own space. The caption
    /// pinned under the coach stops above it instead of running into it.
    @State private var bottomChromeTop: CGFloat?

    /// Nothing below the body: it sits near the middle of the screen with
    /// the status line pinned just under it.
    private var centered: Bool { !cardOpen && appModel.pendingPlanAdjustmentProposal == nil }
    /// Where the body rests. With a timer showing (rest, a hold, a warm-up
    /// move) it sits higher, so the clock and its buttons fit above the
    /// workout card instead of running into it.
    private var restFocus: CGPoint {
        CGPoint(x: stageSize.width / 2, y: stageSize.height * (timerPanel != nil ? 0.30 : 0.42))
    }
    private static let stageArea = "coachStageArea"
    /// Where the pinned caption starts: just under the coach's body.
    private var captionTop: CGFloat { restFocus.y + stageSize.width * 0.225 + 36 }
    /// Height left between that and the workout card / controls, less the
    /// Start button when it sits under the caption: a three-line recap
    /// pushed Start down over the mic and sound buttons.
    private var captionRoom: CGFloat? {
        let start: CGFloat = startButtonBelowCaption ? Self.startButtonHeight + MyoTheme.Spacing.lg : 0
        return bottomChromeTop.map { max(0, $0 - captionTop - MyoTheme.Spacing.sm - start) }
    }
    private var startButtonBelowCaption: Bool {
        showsStartButton && !askingSkipRestDay && !askingMicPermission
    }
    /// The Start capsule's height (see `startButton`).
    private static let startButtonHeight: CGFloat = 54

    private static func measureTop() -> some View {
        GeometryReader { geo in
            Color.clear.preference(key: BottomChromeKey.self, value: geo.frame(in: .named(stageArea)).minY)
        }
    }

    /// Any card that needs the space below the body.
    private var cardOpen: Bool { questionCardOpen || workoutCardOpen }
    // Split in two: one long || chain is slow for the type-checker.
    private var questionCardOpen: Bool {
        let effort = appModel.pendingEffortSessionId != nil && !inRoutine
        return swapChoice != nil || !appModel.pendingSessionChanges.isEmpty || effort || showsTrainingRecap
    }
    private var workoutCardOpen: Bool {
        let today = showTodayCard && appModel.activeWorkout == nil
        let live = appModel.activeWorkout != nil && workoutExpanded
        return !appModel.pendingBaselineSuggestions.isEmpty || !appModel.pendingRepSuggestions.isEmpty || showReminderSetup || today || live
    }
    /// What you're saying, as shown: the live coach's transcript when it
    /// has one (better in a noisy gym), else the phone's — and never a run
    /// of counted numbers.
    private var shownHeard: String {
        if live.isActive, !live.heard.trimmingCharacters(in: .whitespaces).isEmpty { return live.heard }
        return voiceInput.transcript
    }

    /// A warm-up or cooldown is on (or on offer): its panel, not a card.
    private var inRoutine: Bool { guided != nil || cooldownOffer != nil }

    /// The progress card after a workout (records, next time, streak).
    private var showsTrainingRecap: Bool {
        appModel.lastTrainingRecap != nil && appModel.activeWorkout == nil && !inRoutine
    }

    /// The newest coach reply already checked for a move, so history
    /// loading on launch never sets the body off.
    @State private var lastCueCheckedReplyId: String?

    private var phase: OrbPhase {
        if live.isActive {
            switch live.state {
            case .speaking: return .speaking
            case .connecting: return .thinking
            default: return .listening
            }
        }
        if voice.isSpeaking { return .speaking }
        // While Coach thinks the mic stays open; it only reads as listening
        // once you actually say something.
        if voiceInput.isListening, awaitingReplyAfter == nil || !voiceInput.transcript.isEmpty { return .listening }
        if appModel.isSending || awaitingReplyAfter != nil || typedReplyAfter != nil
            || appModel.messages.last?.isPendingCoachReply == true {
            return .thinking
        }
        return .rest
    }

    private var lastCoachMessage: CoachMessage? {
        appModel.messages.last { $0.role == .coach && !$0.isPendingCoachReply }
    }

    /// Captions mode keeps the last reply on screen; one from before you
    /// opened the app isn't a reply any more. Opening to the last thing
    /// Coach said, even minutes ago, read like an unexplained block of text.
    private static func isFresh(_ message: CoachMessage, openedAt: Date, now: Date = Date()) -> Bool {
        message.timestamp > openedAt
            && now.timeIntervalSince(message.timestamp) < 2 * 60 * 60
    }

    /// Away this long and coming back counts as opening the app again.
    private static let reopenAfter: TimeInterval = 60

    private static let space = "coachStage"
    @Namespace private var cardSpace

    /// The stage, demonstrating a lift when the live coach asks to show it.
    private var stageShowingOnRequest: some View {
        stage.onChange(of: appModel.showExerciseRequest) { _, request in
            if let request { demo(request.name) }
        }
        .onChange(of: live.heard) { _, heard in liveHeard(heard) }
        .modifier(LiveContextSync(
            restEndsAt: restEndsAt,
            contextNote: appModel.liveContextNote,
            extension: appModel.restExtensionRequest,
            noteRest: { appModel.noteRest(endsAt: $0, startedAt: restStartedAt) },
            push: { pushContextNote($0) },
            extend: { extendRest(by: $0) }
        ))
        .onReceive(WatchWorkoutLink.shared.$setDoneRequest) { request in
            guard request != nil else { return }
            WatchWorkoutLink.shared.setDoneRequest = nil
            logSetFromWatch()
        }
    }

    /// The stage, mentioning a missed session once a day when the app opens.
    /// Its own property so neither `body` nor `animatedStage` grows.
    private var stageWithOffers: some View {
        stageShowingOnRequest
            .onAppear { offerMissedSessionOnce() }
            .onChange(of: appModel.trainingHistory?.computedAt) { _, _ in offerMissedSessionOnce() }
            .onChange(of: appModel.currentWorkoutPlan == nil) { _, _ in offerMissedSessionOnce() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { offerMissedSessionOnce() }
            }
    }

    /// Set done on the Watch: a hold or cardio block ends now; otherwise the
    /// next set of this lift is logged at its target reps, and rest starts,
    /// as when you say "set done".
    private func logSetFromWatch() {
        if holdEndsAt != nil {
            finishHold(early: true)
            return
        }
        guard let index = currentExerciseIndex, let exercise = currentExercise,
              let set = appModel.completeNextSet(exerciseIndex: index, reps: exercise.targetReps) else { return }
        if restEndsAt != nil { cancelRest() }
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        confirm(afterSet("Set \(set) done.", exerciseIndex: index))
    }

    #if DEBUG
    /// MYO_LIFT=squat (any exercise name): demonstrate it on a loop, to tune
    /// the movement without starting a workout.
    private var debugLift: ExerciseMotion? {
        ProcessInfo.processInfo.environment["MYO_LIFT"].flatMap(ExerciseMotion.match)
    }
    /// MYO_REEL=1: the physics reel — stunts on loop, fake syllables as
    /// staged bloops every twelve seconds so bloop physics can be tuned.
    private static let reelOn = ProcessInfo.processInfo.environment["MYO_REEL"] == "1"
    #else
    private var debugLift: ExerciseMotion? { nil }
    private static let reelOn = false
    #endif

    /// The stage with its animations. Split from `body`, whose one long
    /// modifier chain had grown past what the compiler type-checks in time.
    private var animatedStage: some View {
        stageWithOffers
        #if DEBUG
        .overlay(alignment: .topTrailing) {
            if ProcessInfo.processInfo.environment["MYO_TUNER"] == "1" { OrbPhysicsTuner() }
        }
        #endif
        .coordinateSpace(name: Self.space)
        .animation(MyoTheme.Motion.fade, value: showTodayCard)
        .animation(.easeInOut(duration: 0.35), value: workoutExpanded)
        .animation(MyoTheme.Motion.fade, value: appModel.pendingBaselineSuggestions.isEmpty)
        .animation(MyoTheme.Motion.fade, value: appModel.pendingRepSuggestions.isEmpty)
        .animation(.easeInOut(duration: 0.35), value: appModel.activeWorkout?.sessionId)
        .onChange(of: askedForWorkout) { _, _ in askedForWorkoutCard() }
        .onPreferenceChange(OrbSlotKey.self) { orbSlot = $0 }
        .animation(MyoTheme.Motion.fade, value: askingSkipRestDay)
        .animation(MyoTheme.Motion.fade, value: askingMicPermission)
        .animation(MyoTheme.Motion.fade, value: appModel.pendingEffortSessionId)
        .animation(MyoTheme.Motion.fade, value: showReminderSetup)
        .animation(MyoTheme.Motion.fade, value: appModel.pendingPlanAdjustmentProposal?.id)
    }

    /// Outside a workout, a chat nobody's talking in ends itself: the mic,
    /// speech recognition and the always-on screen were running for hours
    /// on a phone left on the table. (Its own function: one more modifier
    /// on `body` is past what the type checker can manage.)
    private func idleWatched(_ content: some View) -> some View {
        content
        .onChange(of: conversationActive) { _, on in if on { lastTurnAt = Date() } }
        .onChange(of: live.heard) { _, _ in lastTurnAt = Date() }
        .onChange(of: live.caption) { _, _ in lastTurnAt = Date() }
        .task(id: conversationActive) {
            while conversationActive, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                let state = ConversationIdlePolicy.State(
                    conversationActive: conversationActive,
                    inWorkout: appModel.activeWorkout != nil,
                    inGuidedRoutine: guided != nil,
                    coachSpeaking: voice.isSpeaking || live.state == .speaking,
                    awaitingReply: awaitingReplyAfter != nil,
                    lastTurnAt: lastTurnAt)
                if ConversationIdlePolicy.shouldEndForIdle(state, now: Date()) {
                    AudioHub.log("conversation idle \(Int(ConversationIdlePolicy.idleLimit)) s: mic off")
                    endConversation()
                }
            }
        }
    }

    var body: some View {
        idleWatched(animatedStage)
        // The screen must not sleep mid-set: a locked phone drops the mic.
        .onChange(of: conversationActive) { _, _ in keepAwake() }
        .onChange(of: appModel.activeWorkout == nil) { _, _ in keepAwake() }
        .onChange(of: appModel.tappedSetDone) { _, tap in setTapped(tap) }
        .onChange(of: live.isActive) { _, _ in keepAwake() }
        .onChange(of: liveWorkoutNote) { _, note in
            // Connecting or standing by, it queues: the live coach is
            // current the moment it takes over.
            if live.isRunning, let note { live.note(note) }
        }
        .onDisappear {
            live.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            ScreenCover.shared.watch(false)
        }
        .onAppear {
            keepAwake()
            #if DEBUG
            startScreenshotFixture()
            #endif
            voiceInput.onPause = { text in
                if voice.isSpeaking {
                    if conversationActive { voiceInput.listen() }
                    return
                }
                handleUtterance(text)
            }
            voice.fetchAudio = { [appModel] text, engine in try await appModel.synthesizeSpeech(text, engine: engine) }
            // A line that can't be spoken in the coach's voice is shown
            // instead; the voice never switches to the phone's own.
            voice.onUnspoken = { text in show(notice: text) }
            voice.muted = !speaksReplies
            live.muted = !speaksReplies
            appModel.warmVoice()
            voiceInput.onFailure = { endConversation() }
            lastCueCheckedReplyId = lastCoachMessage?.id
            sayWelcomeIfNew()
            #if DEBUG
            // MYO_BODY_MOVE=pushups|plank: start a move on launch, to tune
            // the choreography without a conversation.
            if let raw = ProcessInfo.processInfo.environment["MYO_BODY_MOVE"],
               let move = BodyMove(rawValue: raw) {
                director.perform(move)
            }
            if Self.reelOn {
                Task { [meter = voiceInput.meter] in
                    var reading = VoiceReading()
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 12_000_000_000)
                        reading.active = true
                        reading.level = 0.5
                        for _ in 0..<7 {
                            reading.onsets += 1
                            reading.peak = Float.random(in: 0.45...0.95)
                            reading.presence = min(1, reading.presence + 0.35)
                            meter.set(reading)
                            try? await Task.sleep(nanoseconds: UInt64.random(in: 180_000_000...380_000_000))
                        }
                        try? await Task.sleep(nanoseconds: 900_000_000)
                        reading.active = false
                        reading.presence = 0
                        meter.set(reading)
                    }
                }
            }
            #endif
        }
        .onDisappear { endConversation() }
        // Audio was rebuilt (AirPods in/out, a call ended): listen again so
        // the mic matches the new route.
        .onReceive(NotificationCenter.default.publisher(for: AudioHub.resetNotification)) { _ in
            // Mid-workout the mic comes back after a call or Siri even if
            // it had stopped, so the coach is still there when you are.
            guard conversationActive, voiceInput.isListening || appModel.activeWorkout != nil, !live.isActive else { return }
            markRestartHandled()
            voiceInput.stop()
            resumeListening()
        }
        .onChange(of: appModel.messages) { _, messages in
            showTypedReplyIfReady(messages)
            speakReplyIfReady(messages)
            performMoveIfCoachNamedOne()
            sayWelcomeIfNew()
        }
        // A reply that never lands (backend down, app backgrounded) must not
        // leave the body thinking forever.
        .task(id: awaitingReplyAfter) {
            guard awaitingReplyAfter != nil else { return }
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            if !Task.isCancelled {
                awaitingReplyAfter = nil
                resumeListening()
            }
        }
        // Same for a typed message: never think forever.
        .task(id: typedReplyAfter) {
            guard typedReplyAfter != nil else { return }
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            if !Task.isCancelled { typedReplyAfter = nil }
        }
        .onChange(of: appModel.isSending) { _, sending in
            if !sending, appModel.errorMessage != nil { typedReplyAfter = nil }
            // The send itself failed — nothing is coming back to read.
            // A failed send ends the conversation — looping on an error helps no one.
            if !sending, appModel.errorMessage != nil {
                awaitingReplyAfter = nil
                endConversation()
            }
        }
        // Coach finished speaking: your turn again.
        .onChange(of: typed) { _, line in if let line { handleTyped(line.text) } }
        // The body acts out each line of a lesson as it's spoken.
        .onChange(of: voice.lineIndex) { _, line in actOutLesson(line: line) }
        // Finished an exercise: introduce the next one.
        .onChange(of: currentExerciseIndex) { previous, next in exerciseChanged(from: previous, to: next) }
        // A plan change went through: say what to do next.
        .onChange(of: appModel.planChangesAccepted) { _, _ in planChangeAccepted() }
        // The workout ended: the mic goes off with it.
        .onChange(of: appModel.activeWorkout == nil) { _, ended in if ended, !restartingWorkout { workoutEnded() } }
        .onChange(of: voice.isSpeaking) { _, speaking in
            if !speaking { voiceStoppedAt = Date() }
            if !speaking, let plan = lessonPlan {
                // Let the last "like this" reps finish, then hand back.
                Task {
                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                    if lessonPlan?.id == plan.id, !voice.isSpeaking { endLesson() }
                }
            }
            guard !speaking else { return }
            // Coach finished on its own: whatever the open mic caught under
            // it was echo or noise — start your turn clean. Unless it was
            // you: a count, or "set done", said under Coach is kept (and it
            // can't be Coach's own words — those fail the echo test). If
            // you cut in, keep what you're saying.
            if !cutIn, voiceInput.isListening {
                // Coach's own words out first: under it, your count is mixed in.
                let heard = Self.withoutEcho(voiceInput.transcript, of: voice.spokenText)
                let yours = (appModel.activeWorkout != nil && repCount > 0)
                    || (!heard.isEmpty && !Self.echoes(heard, of: voice.spokenText)
                        && (WorkoutVoice.looksLikeCounting(heard)
                            || (appModel.activeWorkout != nil && repCount > 0 && WorkoutVoice.saysSetDone(heard))))
                if !yours {
                    markRestartHandled()
                    voiceInput.stop()
                }
            }
            cutIn = false
            // A reply held for a count: now the set's logged and said, say
            // it — unless it's gone stale or you're counting again.
            if conversationActive, heldUtterances.isEmpty, repCount == 0, let reply = heldReply {
                heldReply = nil
                if let at = heldReplyAt, Date().timeIntervalSince(at) < 40 {
                    speak(reply)
                    return
                }
            }
            if conversationActive, !heldUtterances.isEmpty {
                // What you added while Coach was thinking, now that it has
                // answered the first part — one message, in order.
                // A reply still waiting is to something you've since talked
                // past: drop it, or the send is held behind it again.
                let text = heldUtterances.joined(separator: " ")
                heldUtterances = []
                heldReply = nil
                AudioHub.log("sending held: \"\(text.suffix(60))\"")
                send(text, spoken: true)
                return
            }
            resumeListening()
        }
        // Listening stopped without a send (the recognizer timed out on
        // silence): pick back up, unless it stopped on an error.
        // Counting reps out loud: the count updates as you say each number.
        .onChange(of: voiceInput.transcript) { _, heardAll in
            if !heardAll.isEmpty { lastHeardAt = Date() }
            // With no echo cancellation the mic hears Coach and you as one
            // stream: "four five <Coach's sentence> six". While Coach talks
            // (and just after), its own words come out before the count is
            // read, so your numbers still cut in and still count.
            let coachJustSpoke = voice.isSpeaking
                || (voiceStoppedAt.map { Date().timeIntervalSince($0) < 3 } ?? false)
            let transcript = coachJustSpoke && appModel.activeWorkout != nil
                ? Self.withoutEcho(heardAll, of: voice.spokenText) : heardAll
            // You started talking over Coach: Coach stops and listens. Two
            // ways in. Mid-workout, the next number of your count or "done"
            // cuts in on its own — one word, no waiting — and it can't be
            // Coach cutting itself off, because Coach saying "eight" only
            // counts if you were on seven. Otherwise two words that aren't
            // an echo of what Coach is saying. The echo test is what keeps
            // this safe without echo cancellation (speaker + music); the
            // on-device fallback voice can't be cancelled at all, so only
            // the count route is open under it.
            if voice.isSpeaking, conversationActive, !Self.echoes(heardAll, of: voice.spokenText)
                || (voice.isSpeaking && conversationActive && appModel.activeWorkout != nil && repCount > 0) {
                var counted = appModel.activeWorkout != nil
                    && WorkoutVoice.cutsIn(countText(transcript), repCount: repCount, countBase: countBase)
                // Starting a count from nothing is the one case a single
                // number can't prove is you: "one" is in half of Coach's
                // sentences. Without echo cancellation it takes "one, two".
                if counted, repCount == 0, !AudioHub.shared.canTalkOver,
                   WorkoutVoice.repCount(in: countText(transcript), from: countBase) < 2 {
                    counted = false
                }
                let spoke = !voice.speakingOnDevice && !Self.echoes(heardAll, of: voice.spokenText)
                    && heardAll.split(separator: " ").count >= 2
                if counted || spoke {
                    cutIn = true
                    AudioHub.log("cut in (\(counted ? "count" : "speech")): \"\(transcript.suffix(40))\" echo=\(AudioHub.shared.canTalkOver)")
                    // Counting over an instruction: keep the rest of it for
                    // after the set. Talking over it: you've moved on.
                    interruptedSpeech = counted ? voice.remainingSpeech : nil
                    voice.stop()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            }
            trackReps(in: transcript)
        }
        .onChange(of: voiceInput.isListening) { _, listening in
            if !listening, restartHandledLocally { restartHandledLocally = false; return }
            guard !listening, conversationActive, !voice.isSpeaking else { return }
            if awaitingReplyAfter != nil {
                // Coach is thinking: keep the mic open for anything you add.
                if voiceInput.errorMessage == nil { listenWhileThinking() }
                return
            }
            let now = Date()
            silentRestarts = silentRestarts.filter { now.timeIntervalSince($0) < 10 } + [now]
            if voiceInput.errorMessage != nil {
                endConversation()
            } else if silentRestarts.count >= 3 {
                // Mid-workout the mic stays on — quiet is normal between
                // sets — just back off a moment before listening again.
                // Outside one, a run of silence ends the conversation.
                if appModel.activeWorkout != nil {
                    Task {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        resumeListening()
                    }
                } else {
                    endConversation()
                }
            } else {
                resumeListening()
            }
        }
    }

    /// The body, the cards and the controls; `body` adds the behaviour.
    private var stage: some View {
        ZStack {
            // The body's layer runs edge to edge, past the safe area, so your
            // droplets can enter from outside the screen. It draws nothing
            // but the body; the paper shows through everywhere else.
            GeometryReader { geo in
                let origin = geo.frame(in: .named(Self.space)).origin
                OrbView(
                    phase: phase,
                    you: live.isActive ? live.youMeter : voiceInput.meter,
                    agent: live.isActive ? live.agentMeter : voice.meter,
                    focus: centered
                        ? CGPoint(x: restFocus.x - origin.x, y: restFocus.y - origin.y)
                        : orbSlot.map { CGPoint(x: $0.midX - origin.x, y: $0.midY - origin.y) },
                    director: director,
                    // Fit the body to its slot when a card squeezes it.
                    scale: centered ? 1 : orbSlot.map { min(1, max(0.4, $0.height / 460)) } ?? 1,
                    loop: currentMotion,
                    inWorkout: appModel.activeWorkout != nil,
                    demo: debugLift,
                    ambient: true,
                    lesson: lessonCue,
                    counting: repCount > 0,
                    youTalking: !voiceInput.transcript.isEmpty,
                    stagedBloops: Self.reelOn,
                    resting: restEndsAt != nil,
                    setsDone: appModel.activeWorkout?.exercises.reduce(0) { $0 + $1.completedSetCount } ?? 0,
                    // On the home floor it can break into a walk or a dance now and then.
                    showpieces: true
                )
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // Where the body rests, and the thing you tap to talk.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 150, maxHeight: cardOpen ? 190 : appModel.pendingPlanAdjustmentProposal == nil ? .infinity : 220)
                    .background {
                        GeometryReader { slot in
                            Color.clear.preference(key: OrbSlotKey.self, value: slot.frame(in: .named(Self.space)))
                        }
                    }
                    .contentShape(Rectangle())
                    // Only a tap on the coach itself — the empty space around
                    // it (where Start and cards sit) never turns the mic on.
                    .onTapGesture(coordinateSpace: .named(Self.space)) { location in
                        // While typing, a tap on the stage just puts the keyboard away.
                        if showKeyboard { showKeyboard = false } else if tapIsOnCoach(location) { talkTapped() }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Coach")
                    .accessibilityValue(statusLine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(hint)
                    .accessibilityAction { talkTapped() }

                if let choice = swapChoice {
                    swapCard(choice)
                        .padding(.horizontal, MyoTheme.Spacing.md)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if !appModel.pendingSessionChanges.isEmpty {
                    SessionChangesCard(changes: appModel.pendingSessionChanges)
                        .padding(.horizontal, MyoTheme.Spacing.md)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if appModel.pendingEffortSessionId != nil, !inRoutine {
                    EffortCard(onAnswer: answerEffort, onSkip: skipEffort)
                        .padding(.horizontal, MyoTheme.Spacing.md)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if !appModel.pendingBaselineSuggestions.isEmpty {
                    WeightFollowUpCard(suggestions: appModel.pendingBaselineSuggestions)
                        .padding(.horizontal, MyoTheme.Spacing.md)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if !appModel.pendingRepSuggestions.isEmpty {
                    RepFollowUpCard(suggestions: appModel.pendingRepSuggestions)
                        .padding(.horizontal, MyoTheme.Spacing.md)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if showsTrainingRecap, let recap = appModel.lastTrainingRecap {
                    TrainingRecapCard(recap: recap, onClose: closeTrainingRecap)
                        .padding(.horizontal, MyoTheme.Spacing.md)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if showReminderSetup {
                    ReminderSetupCard(
                        days: trainingDayNames,
                        time: $reminderTime,
                        onAccept: acceptReminders,
                        onDecline: declineReminders
                    )
                    .padding(.horizontal, MyoTheme.Spacing.md)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if let workout = appModel.activeWorkout, workoutExpanded {
                    LiveWorkoutCard(workout: workout, expanded: $workoutExpanded)
                        .matchedGeometryEffect(id: "workoutCard", in: cardSpace)
                        .padding(.horizontal, MyoTheme.Spacing.md)
                } else if showTodayCard, appModel.activeWorkout == nil {
                    TodayWorkoutCard(
                        onClose: { showTodayCard = false },
                        onBegin: { beginWorkout() }
                    )
                    .matchedGeometryEffect(id: "workoutCard", in: cardSpace)
                    .padding(.horizontal, MyoTheme.Spacing.md)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    if !centered {
                        caption
                            .padding(.horizontal, MyoTheme.Spacing.lg)
                    }
                    Spacer(minLength: 0)
                    if let workout = appModel.activeWorkout {
                        // Begin workout drops the card down to this bar.
                        LiveWorkoutCard(workout: workout, expanded: $workoutExpanded)
                            .matchedGeometryEffect(id: "workoutCard", in: cardSpace)
                            .padding(.horizontal, MyoTheme.Spacing.md)
                            .padding(.top, MyoTheme.Spacing.md)
                            .background { Self.measureTop() }
                    }
                }
                // A card under the coach: the controls stay at the bottom
                // instead of floating up under it.
                if cardOpen { Spacer(minLength: 0) }

                // While typing, the type bar takes this spot.
                controls
                    .padding(.leading, MyoTheme.Spacing.lg)
                    .padding(.top, MyoTheme.Spacing.md)
                    .padding(.bottom, MyoTheme.Spacing.sm)
                    .background { Self.measureTop() }
                    .opacity(showKeyboard ? 0 : 1)
                    .allowsHitTesting(!showKeyboard)
            }
        }
        .coordinateSpace(name: Self.stageArea)
        .onPreferenceChange(BottomChromeKey.self) { bottomChromeTop = $0 }
        .overlay {
            if centered {
                // Pinned just under the body (radius ≈ 0.45 of half the short side).
                VStack(spacing: 0) {
                    Color.clear.frame(height: captionTop)
                    // The rest-day question replaces the caption, so the card
                    // never pushes down over the controls.
                    if !askingSkipRestDay, !askingMicPermission {
                        caption
                            .padding(.horizontal, MyoTheme.Spacing.lg)
                            // Never past the workout card or the controls.
                            .frame(maxHeight: captionRoom, alignment: .top)
                            .clipped()
                    }
                    // A leftover from an earlier day doesn't block today's start.
                    if askingSkipRestDay {
                        skipRestDayCard
                            .padding(.top, MyoTheme.Spacing.lg)
                            .padding(.horizontal, MyoTheme.Spacing.lg)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else if askingMicPermission {
                        micPermissionCard
                            .padding(.top, MyoTheme.Spacing.lg)
                            .padding(.horizontal, MyoTheme.Spacing.lg)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else if showsStartButton {
                        startButton
                            .padding(.top, MyoTheme.Spacing.lg)
                            .transition(.opacity)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { stageSize = geo.size }
                    .onChange(of: geo.size) { _, size in stageSize = size }
            }
        }
        .onChange(of: scenePhase) { _, phase in scenePhaseChanged(phase) }
        .onChange(of: appModel.activeWorkout?.exercises.map(\.completedSetCount)) { _, _ in snapshotWork() }
    }

    /// Locked, or in another app: the workout keeps going (the audio
    /// session carries the app). Coming back, pick the mic up if it dropped
    /// while away.
    private func scenePhaseChanged(_ phase: ScenePhase) {
        noteReopen(phase)
        // Background audio is for workouts. Outside one, leaving the app
        // ends the chat, or the mic kept listening (orange dot) until iOS
        // killed the app.
        if phase == .background, ConversationIdlePolicy.shouldEndForBackground(
            conversationOrMicOn: conversationActive || voiceInput.isListening || live.isRunning,
            inWorkout: appModel.activeWorkout != nil, inGuidedRoutine: guided != nil) {
            AudioHub.log("left the app outside a workout: mic off")
            endConversation()
            return
        }
        guard appModel.activeWorkout != nil || guided != nil, conversationActive, !live.isActive else { return }
        switch phase {
        case .background:
            try? AudioHub.shared.start()
        case .active:
            if !voiceInput.isListening, !voice.isSpeaking { resumeListening() }
        default:
            break
        }
    }

    /// Back after a while away, outside a workout or conversation: a clean
    /// screen, not the reply you left on it.
    private func noteReopen(_ phase: ScenePhase) {
        switch phase {
        case .background:
            leftAt = Date()
        case .active:
            guard let left = leftAt else { return }
            leftAt = nil
            guard Date().timeIntervalSince(left) > Self.reopenAfter,
                  appModel.activeWorkout == nil, guided == nil, !conversationActive else { return }
            openedAt = Date()
            textReply = nil
        default:
            break
        }
    }

    // MARK: - Caption

    @ViewBuilder
    private var caption: some View {
        if let panel = timerPanel {
            panel
        } else {
            plainCaption
        }
    }

    /// Resting, holding, or in a warm-up/cooldown: the screen goes quiet
    /// and shows the clock.
    private var timerPanel: TimerPanel? {
        if paused {
            return TimerPanel(title: "Paused", endsAt: nil,
                              next: currentExercise.map { "Up next: " + Self.short($0.name) },
                              frozen: pausedRestLeft,
                              primary: ("Resume", { resumeWorkout() }), secondary: nil)
        }
        if let routine = guided {
            let move = routine.move
            let upNext = routine.index + 1 < routine.moves.count ? "Then: \(routine.moves[routine.index + 1].name)" : nil
            let side = move.eachSide ? (routine.side == 0 ? " · first side" : " · other side") : ""
            return TimerPanel(
                title: (routine.kind == .warmup ? "Warm-up" : "Cooldown") + " \(routine.index + 1) of \(routine.moves.count)",
                endsAt: routine.endsAt, next: move.name + side, note: upNext, pending: move.seconds,
                primary: ("Next", { advanceGuided() }),
                secondary: ("End", { finishGuided(skipped: true) }))
        }
        guard appModel.activeWorkout != nil else { return nil }
        if let holdEndsAt {
            let cardio = currentExercise.map { ExerciseKnowledge.isCardio($0.name) } ?? false
            return TimerPanel(title: cardio ? "Cardio" : "Hold", endsAt: holdEndsAt,
                              next: currentExercise.map { Self.short($0.name) },
                              primary: ("Done", { finishHold(early: true) }), secondary: nil)
        }
        if let restEndsAt {
            // Just the name: the workout card right below has the set, reps
            // and weight.
            return TimerPanel(title: "Rest", endsAt: restEndsAt, next: currentExercise.map { "Next: " + Self.short($0.name) },
                              primary: ("Skip", { _ = handleRestCommand("skip") }),
                              secondary: ("+30s", { _ = handleRestCommand("thirty more") }))
        }
        return nil
    }

    @ViewBuilder
    private var plainCaption: some View {
        VStack(spacing: MyoTheme.Spacing.sm) {
            // During a move the status line narrates it ("2 / 3 · Push away").
            // The welcome card is its own title; no "Tap to talk" over it.
            if welcomeCard == nil || phase == .listening {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(director.label ?? statusLine)
                    .myoStyle(.label)
                    .textCase(.uppercase)
                    .kerning(0.6)
                    .foregroundStyle(phase == .listening ? MyoColor.redPen : MyoColor.Text.tertiary.color)
                    .contentTransition(.opacity)
            }
            }

            if let proposal = appModel.pendingPlanAdjustmentProposal {
                PlanReviewCard(proposal: proposal)
                    .padding(.horizontal, -MyoTheme.Spacing.sm)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let name = welcomeCard, appModel.activeWorkout == nil,
                      phase == .rest || phase == .speaking {
                WelcomeCaption(name: name, trainingDays: trainingDayKeys)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                captionText
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Voice turned off mid-conversation: stop talking now; live voice
    /// only talks, so the regular coach takes over in captions.
    private func voiceSettingChanged(_ on: Bool) {
        // What was being said moves to the screen: read it before muting,
        // which stops the voice.
        let interrupted = !on && voice.isSpeaking ? voice.spokenText : nil
        voice.muted = !on
        live.muted = !on
        guard !on else { captionReply = nil; return }
        if let interrupted { captionReply = interrupted }
        // No live coach while the voice is off: no retry or restart brings
        // it back (applyLive keeps it to the regular coach).
        liveRetryTask?.cancel()
        liveRetryTask = nil
        if live.isRunning {
            endConversation()
            talkTapped(fromMic: true)
        } else if voice.isSpeaking {
            captionReply = voice.spokenText
            voice.stop()
        }
    }

    /// Under a caption: there's more above it.
    private var threadHint: some View {
        HStack(spacing: 4) {
            Image(systemName: "text.bubble").font(.caption2)
            Text("Thread")
        }
        .myoStyle(.label)
        .textCase(.uppercase)
        .foregroundStyle(MyoColor.Text.tertiary.color)
        .accessibilityLabel("Open the conversation")
    }

    /// The plan's training days, in week order ("Mon", "Wed"…).
    private var trainingDayKeys: [String] {
        ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].filter { key in
            appModel.currentWorkoutPlan?.days.contains { $0.dayKey == key && !$0.exercises.isEmpty } == true
        }
    }

    @ViewBuilder
    private var captionText: some View {
        switch phase {
        case .listening where repCount > 0 && countingExercise != nil:
            let exercise = countingExercise!
            VStack(spacing: 2) {
                Text("\(repCount)")
                    .font(.system(size: 64, weight: .semibold, design: .monospaced))
                    .foregroundStyle(repCount > exercise.targetReps ? MyoTheme.Colors.coachAmber : MyoColor.Text.primary.color)
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.15), value: repCount)
                Text(repCount > exercise.targetReps
                     ? "\(repCount - exercise.targetReps) past \(exercise.targetReps)"
                     : "of \(exercise.targetReps)\(firstSide != nil ? " · second side" : "") · \(exercise.name)")
                    .myoStyle(.label)
                    .textCase(.uppercase)
                    .foregroundStyle(MyoColor.Text.tertiary.color)
            }
            .frame(minHeight: 88, alignment: .top)
        case .rest where notice != nil, .listening where notice != nil && voiceInput.transcript.isEmpty:
            Text(notice ?? "")
                .myoStyle(.title)
                .foregroundStyle(MyoColor.Text.primary.color)
                .multilineTextAlignment(.center)
                .frame(minHeight: 88, alignment: .top)
                .transition(.opacity)
        case .listening where !speaksReplies && captionReply != nil:
            // Captions mode: Coach's answer, then what you're saying now.
            // A step under body size so a full answer fits; tap for the thread.
            VStack(spacing: MyoTheme.Spacing.sm) {
                Text(captionReply ?? "")
                    .font(.callout)
                    .foregroundStyle(MyoColor.Text.primary.color)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .lineLimit(9)
                    .minimumScaleFactor(0.85)
                if !voiceInput.transcript.isEmpty {
                    Text(voiceInput.transcript)
                        .font(.footnote)
                        .foregroundStyle(MyoColor.Text.secondary.color)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                threadHint
            }
            .frame(minHeight: 88, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { showThread = true }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Shows the whole conversation")
            .transition(.opacity)
        case .listening:
            // In live voice, Gemini's own hearing of you (it's better than the
            // phone's in a noisy gym); otherwise the phone's.
            Text(shownHeard.isEmpty ? " " : shownHeard)
                .myoStyle(.title)
                .foregroundStyle(MyoColor.Text.primary.color)
                .multilineTextAlignment(.center)
                .lineLimit(5)
                .frame(minHeight: 88, alignment: .top)
        case .thinking:
            // What you said, so you know it was heard, and a pulse so you
            // know it's working on it.
            VStack(spacing: MyoTheme.Spacing.sm) {
                Text(lastSpokenText.isEmpty ? " " : "\u{201C}\(lastSpokenText)\u{201D}")
                    .myoStyle(.body)
                    .foregroundStyle(MyoColor.Text.secondary.color)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                ThinkingDots()
            }
            .frame(minHeight: 88, alignment: .top)
        case .speaking:
            // A subtitle: only the sentence being said, gone when it's done.
            // The whole reply lives in Conversation.
            let said = live.isActive ? Self.lastSentence(of: live.caption) : voice.caption
            Text(said.isEmpty ? " " : said)
                .myoStyle(.title)
                .foregroundStyle(MyoColor.Text.primary.color)
                .multilineTextAlignment(.center)
                // A spoken chunk is up to two sentences: room for all of it.
                .lineLimit(5)
                .minimumScaleFactor(0.85)
                .frame(minHeight: 88, alignment: .top)
                .id(said)
                .transition(.opacity)
        case .rest where textReply != nil:
            TypedReplyText(message: textReply!, shownAt: textReplyShownAt)
                .onTapGesture { withAnimation(MyoTheme.Motion.fade) { textReply = nil } }
                .accessibilityAction(named: "Dismiss") { textReply = nil }
        case .rest:
            if !speaksReplies, let message = lastCoachMessage, Self.isFresh(message, openedAt: openedAt) {
                // Muted: text is the only way the reply reaches you.
                VStack(spacing: MyoTheme.Spacing.sm) {
                    ScrollView {
                        Text(message.content)
                            .font(.callout)
                            .lineSpacing(2)
                            .foregroundStyle(MyoColor.Text.primary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxHeight: 220)
                    .fixedSize(horizontal: false, vertical: true)
                    Button { showThread = true } label: { threadHint }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows the whole conversation")
                }
            } else if lastCoachMessage == nil {
                Text("Tell Coach how training's going, ask about today's session, or say what hurts.")
                    .myoStyle(.body)
                    .foregroundStyle(MyoColor.Text.secondary.color)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 88, alignment: .top)
            } else {
                Color.clear.frame(height: 4)
            }
        }
    }

    // MARK: - Controls

    // MARK: - Quick taps

    /// Ways to talk to MYO, as one-tap actions. Tap and it starts.
    private var quickTaps: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                if let index = currentExerciseIndex {
                    // Mid-workout: the things you reach for between sets.
                    // The set action first: the row is narrow beside the
                    // buttons, and "Explain again" first pushed "Set done"
                    // off the edge.
                    if currentExercise.map({ ExerciseKnowledge.isTimed($0.name) }) == true {
                        if holdEndsAt == nil {
                            quickTap(currentExercise.map { ExerciseKnowledge.isCardio($0.name) } == true ? "Start timer" : "Start hold",
                                     systemImage: "timer") { startHold() }
                        } else {
                            quickTap("Done", systemImage: "checkmark") { finishHold(early: true) }
                        }
                    } else {
                        quickTap("Set done", systemImage: "checkmark") { handleTyped("set done") }
                    }
                    quickTap("Explain again", systemImage: "arrow.counterclockwise") {
                        introduce(exercise: index, first: false, replay: true)
                    }
                } else {
                if appModel.isNewToTraining {
                    quickTap("What should I expect?", systemImage: "questionmark") {
                        talk("What should I expect from my first session?")
                    }
                } else {
                    quickTap("I missed a few workouts", systemImage: "arrow.uturn.backward") {
                        talk("I missed a few workouts.")
                    }
                }
                if appModel.activeWorkout == nil {
                    quickTap("Today's workout", systemImage: "list.bullet") { appModel.dismissTrainingRecap(); showTodayCard = true }
                }
                quickTap("Adjust my workout", systemImage: "slider.horizontal.3") {
                    talk("I need to adjust my workout.")
                }
                }
            }
            .padding(.trailing, MyoTheme.Spacing.lg)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    /// Says it for you, then keeps listening so you can answer out loud.
    private func talk(_ line: String) {
        conversationActive = true
        silentRestarts = []
        send(line, spoken: true)
    }

    /// The mic is hearing Coach's own voice (the speaker with no echo
    /// cancellation, a Bluetooth speaker, a car) rather than you: most of
    /// what it heard is in what Coach is saying. Compared against the WHOLE
    /// reply, not just the current sentence, and with number words left
    /// out — Coach's instructions are full of them ("three sets of eight"),
    /// and that made your own "one, two, three" look like echo.
    private static func echoes(_ heard: String, of spoken: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().components(separatedBy: CharacterSet.letters.inverted)
                .filter { $0.count > 2 && !WorkoutVoice.isNumberWord($0) }
        }
        let said = Set(words(spoken))
        let got = words(heard)
        guard !said.isEmpty, got.count >= 2 else { return false }
        return Double(got.filter(said.contains).count) / Double(got.count) >= 0.5
    }

    /// What you said, with the words Coach is saying taken out (numbers
    /// and set-done words stay: those are what a count is made of).
    private static func withoutEcho(_ heard: String, of spoken: String) -> String {
        let keep: Set<String> = ["done", "finished", "set", "that's", "last", "rep", "reps"]
        let said = Set(spoken.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 1 })
        return heard.split(separator: " ").filter { raw in
            let word = raw.lowercased().trimmingCharacters(in: CharacterSet.letters.union(.decimalDigits).union(["'"]).inverted)
            return WorkoutVoice.isNumberWord(word) || keep.contains(word) || !said.contains(word)
        }.joined(separator: " ")
    }

    /// Within the coach's body (with a little slack), wherever it rests.
    private func tapIsOnCoach(_ location: CGPoint) -> Bool {
        let center = centered ? restFocus : orbSlot.map { CGPoint(x: $0.midX, y: $0.midY) } ?? restFocus
        let reach = max(80, min(stageSize.width, stageSize.height) * 0.32)
        return hypot(location.x - center.x, location.y - center.y) <= reach
    }

    /// Start shows while nothing's in progress — no workout, an old one,
    /// or an empty one — at rest or while listening.
    private var showsStartButton: Bool {
        guard phase == .rest || phase == .listening else { return false }
        if appModel.activeWorkout == nil || appModel.activeWorkoutIsLeftover { return true }
        return !appModel.activeWorkoutHasProgress && appModel.currentExerciseIndex == nil
    }

    /// Real alternatives for a lift (same muscles, the server's ranking),
    /// offered as a card and out loud; the body shows the first.
    private func offerSwaps(for index: Int) {
        guard let workout = appModel.activeWorkout, workout.exercises.indices.contains(index) else { return }
        let name = workout.exercises[index].name
        Task {
            let outcome = await appModel.fetchSwapOptions(
                exerciseName: name, dayKey: workout.dayKey, sessionId: workout.sessionId, availableEquipment: nil)
            guard case .loaded(let options) = outcome, !options.isEmpty else {
                confirm("I couldn't pull up swaps right now. Tell me what you'd like instead.")
                return
            }
            let top = Array(options.prefix(3))
            swapChoice = SwapChoice(index: index, from: name, options: top)
            questionAskedAt = Date()
            askedAt = Date()
            demo(top[0].name)
            let names = top.map(\.name)
            let list = names.count > 1
                ? names.dropLast().joined(separator: ", ") + ", or " + names.last!
                : names[0]
            confirm("Instead of \(Self.short(name)), how about \(list)?")
        }
    }

    private func chooseSwap(_ option: ExerciseSwapOption?) {
        guard let choice = swapChoice else { return }
        swapChoice = nil
        guard let option else {
            confirm("Keeping \(Self.short(choice.from)).")
            return
        }
        let wasCurrent = choice.index == currentExerciseIndex
        let swapped = appModel.swapWorkoutExercise(choice.index, to: option.name, weight: option.suggestedWeightLb)
        if wasCurrent, swapped == choice.index {
            introduce(exercise: choice.index, first: false)
        } else if !wasCurrent {
            confirm("Swapped \(Self.short(choice.from)) for \(option.name).")
        }
        // (Sets already done on the old lift: the new one is added and
        // becomes current, which introduces it.)
    }

    /// Which offered swap you meant: "the first one", "two", a name, "yes".
    private static func pickSwap(_ text: String, from options: [ExerciseSwapOption]) -> ExerciseSwapOption?? {
        let t = text.lowercased()
        func says(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if says(#"\b(keep it|keep (the )?(original|same)|never ?mind|no thanks|nope|nah|cancel)\b"#) { return .some(nil) }
        // Ordinals, most specific first — "the second one" isn't "one".
        let bare = t.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let ordinals = [(2, #"\b(third|3rd|number three)\b"#, "three"), (1, #"\b(second|2nd|number two)\b"#, "two"),
                        (0, #"\b(first|1st|number one)\b"#, "one")]
        for (i, pattern, word) in ordinals where i < options.count && (says(pattern) || bare == word) { return options[i] }
        let words = Set(t.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 3 })
        if let named = options.first(where: { option in
            !Set(option.name.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 3 })
                .isDisjoint(with: words)
        }) { return named }
        if says(#"\b(yes|yeah|yep|sure|ok|okay|sounds good|do it|let's do it)\b"#) { return options.first }
        return nil
    }

    /// The body shows a lift for a few reps — something just suggested.
    private func demo(_ name: String) {
        guard let motion = ExerciseMotion.match(name) else { return }
        let cue = LessonCue(motion: motion, body: .reps, from: 0, startedAt: CACurrentMediaTime())
        lessonCue = cue
        Task {
            try? await Task.sleep(nanoseconds: UInt64(motion.repDuration * 2.5 * 1_000_000_000))
            if lessonCue == cue, lessonPlan == nil { lessonCue = nil }
        }
    }

    /// Alternatives for a lift, tap one or say it.
    private func swapCard(_ choice: SwapChoice) -> some View {
        VStack(spacing: MyoTheme.Spacing.sm) {
            Text("Swap \(Self.short(choice.from)) for…")
                .font(.title3.weight(.bold))
                .foregroundStyle(MyoColor.Text.primary.color)
            ForEach(choice.options) { option in
                Button { chooseSwap(option) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(option.name).font(.body.weight(.semibold)).foregroundStyle(MyoColor.Text.primary.color)
                        Text(option.reason).font(.caption).foregroundStyle(MyoColor.Text.secondary.color).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, MyoTheme.Spacing.md)
                    .padding(.vertical, 10)
                    .contentShape(RoundedRectangle(cornerRadius: 16))
                    .myoGlass(in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .simultaneousGesture(TapGesture().onEnded { demo(option.name) })
            }
            Button("Keep \(Self.short(choice.from))") { chooseSwap(nil) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MyoColor.Text.tertiary.color)
                .frame(minHeight: 40)
        }
        .padding(MyoTheme.Spacing.lg)
        .frame(maxWidth: .infinity)
        .myoCard()
    }

    /// "Skip your rest day?" — right where Start was, two clear answers.
    private var skipRestDayCard: some View {
        VStack(spacing: MyoTheme.Spacing.md) {
            VStack(spacing: 4) {
                Text("Skip your rest day?")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(MyoColor.Text.primary.color)
                Text(skipRestDayDetail)
                    .font(.subheadline)
                    .foregroundStyle(MyoColor.Text.secondary.color)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: MyoTheme.Spacing.sm) {
                Button { answerSkipRestDay(false) } label: {
                    Text("Not today")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoColor.Text.secondary.color)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .contentShape(Capsule())
                        .myoGlass()
                }
                .buttonStyle(.plain)
                Button { answerSkipRestDay(true) } label: {
                    Text(appModel.sessionOffer.map { "Yes, do \($0.day.name)" } ?? "Yes, build one")
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(MyoTheme.Colors.ink)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .contentShape(Capsule())
                        .myoGlass(tint: MyoTheme.Colors.coachAmber.opacity(0.35))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(MyoTheme.Spacing.lg)
        .frame(maxWidth: .infinity)
        .myoCard()
    }

    /// Under "Skip your rest day?": the session it would be, a missed one first.
    private var skipRestDayDetail: String {
        guard let offer = appModel.sessionOffer else { return "Coach will put together a workout for today." }
        if offer.missed != nil { return "You missed \(offer.spokenName). Do it today?" }
        return "You'd do \(offer.day.name) today instead."
    }

    /// The first session is on offer any day; after that, rest days ask.
    private var startTitle: String {
        if appModel.isNewToTraining { return "Start your first session" }
        if appModel.isRestDay, let run = appModel.todayRun { return "\(run.label) today · lift anyway?" }
        return appModel.isRestDay ? "Rest day · train anyway?" : "Start my workout"
    }

    /// The one big action, right under the coach: jump into today's session.
    private var startButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            beginWorkout()
        } label: {
            HStack(spacing: MyoTheme.Spacing.sm) {
                if appModel.isWorkoutBusy {
                    ProgressView().tint(MyoTheme.Colors.ink)
                } else {
                    Image(systemName: appModel.isRestDay && !appModel.isNewToTraining
                          ? (appModel.todayRun != nil ? "figure.run" : "moon.zzz.fill") : "play.fill")
                        .font(.footnote.weight(.bold))
                }
                Text(startTitle).font(.body.weight(.semibold))
            }
            .foregroundStyle(MyoTheme.Colors.ink)
            .padding(.horizontal, 28)
            .frame(height: Self.startButtonHeight)
            .contentShape(Capsule())
            .myoGlass(tint: MyoTheme.Colors.coachAmber.opacity(0.3))
            // Warm colour behind the glass for it to bend and blur.
            .background {
                Capsule()
                    .fill(LinearGradient(colors: [MyoTheme.Colors.coachAmber, MyoTheme.Colors.ochreLight.opacity(0.6)],
                                         startPoint: .leading, endPoint: .trailing))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 6)
                    .blur(radius: 14)
                    .opacity(0.75)
            }
            .shadow(color: MyoTheme.Colors.coachAmber.opacity(0.4), radius: 22, y: 8)
        }
        .buttonStyle(.plain)
        .disabled(appModel.isWorkoutBusy)
    }

    private func quickTap(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(MyoTheme.Colors.coachAmber)
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(MyoColor.Text.primary.color)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .contentShape(Capsule())
            .myoGlass()
        }
        .buttonStyle(.plain)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: MyoTheme.Spacing.sm) {
        // Not while a timer shows: it pushes the workout card up into it.
        if showIsolationTip, timerPanel == nil {
            isolationTip.transition(.opacity.combined(with: .move(edge: .bottom)))
        }
        if let liveBadge {
            Text(liveBadge)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(MyoColor.Text.secondary.color)
                .padding(.leading, 6)
                .accessibilityLabel("Voice: \(liveBadge)")
                .transition(.opacity)
        }
        HStack(alignment: .center, spacing: MyoTheme.Spacing.sm) {
            sideButton(systemImage: "keyboard", label: "Type instead") {
                endConversation()
                showKeyboard = true
            }
            // Scrolled pills slide under the keyboard's glass, not over it.
            .zIndex(1)
            micButton.zIndex(1)
            if appModel.activeWorkout != nil {
                sideButton(systemImage: pausedRestLeft != nil || paused ? "play.fill" : "pause.fill",
                           label: paused ? "Resume workout" : "Pause workout") {
                    if paused { resumeWorkout() } else { pauseWorkout() }
                }
                .zIndex(1)
            }
            soundButton.zIndex(1)
            // Mid-workout the mic is usually open, so the pills stay up then too.
            if phase == .rest || (phase == .listening && currentExerciseIndex != nil) {
                quickTaps.transition(.opacity)
            } else {
                Spacer()
            }
        }
        }
        .animation(MyoTheme.Motion.fade, value: showIsolationTip)
        .sheet(isPresented: $showSound) { SoundMixSheet(canRetake: !live.isActive) }
        // Pull down to close; the mic keeps listening underneath.
        .sheet(isPresented: $showThread) {
            NavigationStack { ConversationView() }
                .environmentObject(appModel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: speaksReplies) { _, on in voiceSettingChanged(on) }
    }

    /// Coach's voice against your music, one tap away mid-set. Shows
    /// captions when Coach is set not to talk.
    private var soundButton: some View {
        sideButton(systemImage: speaksReplies ? "speaker.wave.2" : "captions.bubble",
                   label: speaksReplies ? "Sound: Coach talks" : "Sound: captions only") {
            showSound = true
        }
    }

    /// iOS's Voice Isolation mic mode filters out everyone but you — kids,
    /// the gym, the music. Apps can't switch it on; this opens the system
    /// picker in one tap.
    private var isolationTip: some View {
        Button {
            showIsolationTip = false
            AVCaptureDevice.showSystemUserInterface(.microphoneModes)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.wave.2").font(.footnote.weight(.semibold))
                Text("Noisy around you? Turn on Voice Isolation")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(MyoTheme.Colors.ink)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .myoGlass(tint: MyoTheme.Colors.coachAmber.opacity(0.25))
        }
        .buttonStyle(.plain)
    }

    private func offerVoiceIsolation() {
        guard isolationTipsShown < 2, AVCaptureDevice.preferredMicrophoneMode != .voiceIsolation else { return }
        isolationTipsShown += 1
        showIsolationTip = true
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            showIsolationTip = false
        }
    }

    /// The mic, on or off at a glance. On means hands-free: MYO listens
    /// until you turn it off (it stays on through a workout).
    private var micButton: some View {
        // On means something is listening: the regular coach, or live.
        let on = micOn
        return Button {
            talkTapped(fromMic: true)
        } label: {
            Image(systemName: on ? "mic.fill" : "mic.slash")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(on ? MyoTheme.Colors.ink : MyoColor.Text.secondary.color)
                .symbolEffect(.pulse, isActive: on && phase == .listening)
                .frame(width: 52, height: 52)
                .contentShape(Circle())
                .myoGlass(tint: on ? MyoTheme.Colors.coachAmber.opacity(0.45) : nil, in: Circle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Voice Isolation…", systemImage: "person.wave.2") {
                AVCaptureDevice.showSystemUserInterface(.microphoneModes)
            }
            Divider()
            // Where audio is going right now — for telling us what happened.
            ForEach(AudioHub.shared.routeLines, id: \.self) { Text($0) }
        }
        .accessibilityLabel(on ? "Mic on" : "Mic off")
        .accessibilityHint(on ? "Turns the mic off" : "Turns the mic on so you can talk to MYO")
    }

    private func sideButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(MyoColor.Text.secondary.color)
                .frame(width: 52, height: 52)
                .contentShape(Circle())
                .myoGlass(in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var statusLine: String {
        if let holdEndsAt, appModel.activeWorkout != nil {
            let left = max(0, Int(holdEndsAt.timeIntervalSinceNow.rounded(.up)))
            let label = currentExercise.map { ExerciseKnowledge.isCardio($0.name) } == true ? "Cardio" : "Hold"
            return String(format: "%@ · %d:%02d", label, left / 60, left % 60)
        }
        if let restEndsAt, appModel.activeWorkout != nil {
            let left = max(0, Int(restEndsAt.timeIntervalSinceNow.rounded(.up)))
            return String(format: "Rest · %d:%02d", left / 60, left % 60)
        }
        switch phase {
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .speaking: return "Coach"
        case .rest: return conversationActive ? " " : "Tap to talk"
        }
    }

    private var hint: String {
        switch phase {
        case .rest where !conversationActive: return "Tap to start talking with Coach."
        default: return "Tap to end the conversation."
        }
    }

    // MARK: - Turn handling

    /// One tap starts a hands-free conversation; any tap ends it — while
    /// you're talking, while Coach thinks, or while Coach speaks.
    private func talkTapped(fromMic: Bool = false) {
        textReply = nil
        welcomeCard = nil
        AudioHub.log("talk tapped (mic button: \(fromMic))")
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // Live voice (beta): a tap starts or ends it. Outside a workout
        // only (counting stays on the regular loop for now). If it can't
        // connect, the regular coach takes over, so a tap always works.
        if live.isActive {
            endConversation()
            return
        }
        // Live voice only talks: in captions mode the regular coach listens.
        if LiveVoiceSession.enabled, speaksReplies, !conversationActive {
            startLive()
            return
        }
        if conversationActive, phase == .speaking, !fromMic {
            cutIn = true
            voice.stop()
            voiceInput.listen()
        } else if conversationActive {
            endConversation()
        } else {
            conversationActive = true
            silentRestarts = []
            voice.stop()
            director.rest()
            voiceInput.toggle()
        }
    }

    // MARK: - Live voice

    /// The mic is on: the regular coach is listening, or live has it.
    private var micOn: Bool { conversationActive || live.isActive }

    /// Above the controls with live voice on: who's listening right now.
    private var liveBadge: String? {
        guard LiveVoiceSession.enabled, micOn else { return nil }
        if live.isActive { return live.reconnecting ? "Reconnecting…" : "Live" }
        switch live.state {
        case .connecting, .standby: return "Connecting live…"
        default: return "Regular coach"
        }
    }

    /// Live voice. The regular coach opens the mic at once, so turning it
    /// on always listens within a second; live connects behind it and takes
    /// over when ready, between turns. Outside a workout live is then the
    /// whole conversation. In a workout the phone keeps its own ears on the
    /// same mic for counting and quick commands; the coach's mic is muted
    /// while you count, it gets a silent note each time the exercise or set
    /// changes, and app lines are said by the phone with live told of them.
    /// If live drops or fails, the regular coach is back on the mic at once
    /// and live is retried with backoff (LiveVoicePolicy).
    private func startLive() {
        voice.stop()
        director.rest()
        applyLive(livePolicy.micOn(liveWanted: true))
    }

    /// Live is fixed per session (voice, workout mode): start it over.
    private func restartLive() {
        applyLive(livePolicy.micOff())
        if live.isRunning { live.stop(releaseAudio: false) }
        startLive()
    }

    private func applyLive(_ effects: [LiveVoicePolicy.Effect]) {
        for effect in effects {
            switch effect {
            case .openRegularMic: openRegularMic()
            case .closeRegularMic: break // endConversation closes it
            case .connectLive: connectLive()
            case .handOverWhenIdle: handOverWhenIdle()
            case .dropLive:
                liveHandOverTask?.cancel()
                liveHandOverTask = nil
                if live.isRunning { live.stop(releaseAudio: false) }
            case .scheduleRetry(let after):
                liveRetryTask?.cancel()
                AudioHub.log("live: trying again in \(Int(after)) s; regular coach listening")
                liveRetryTask = Task {
                    try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    applyLive(livePolicy.retryDue())
                }
            case .cancelRetry:
                liveRetryTask?.cancel()
                liveRetryTask = nil
            }
        }
    }

    /// The regular coach takes (or keeps) the mic.
    private func openRegularMic() {
        voice.redirect = nil
        voiceInput.useExternalFeed(false)
        conversationActive = true
        silentRestarts = []
        if voiceInput.isListening {
            // It was listening through live's tap: restart on its own.
            markRestartHandled()
            voiceInput.stop()
        }
        voiceInput.listen()
        AudioHub.log("regular coach has the mic")
    }

    private func connectLive() {
        // Voice off: live only talks, so it isn't started at all; the
        // regular coach answers on screen.
        guard speaksReplies else {
            AudioHub.log("live: not starting, coach voice is off")
            openRegularMic()
            return
        }
        // After any reconnect or handover, the coach is told where you are.
        live.onReconnected = { [live] in
            if let note = liveWorkoutNote { live.note(note) }
        }
        live.onSafetyStop = { line in
            // The server's severe screen fired: the live session is over
            // and the regular voice says the stop line.
            endConversation()
            voice.speak(line, messageId: "live-safety-\(UUID().uuidString)")
        }
        live.onReady = { applyLive(livePolicy.liveReady()) }
        live.onEnded = { reason in liveEnded(reason) }
        // Failures come back through onEnded; notes queue until ready.
        Task { _ = await live.start(appModel.liveBackend) }
    }

    /// Live is ready: it takes the mic once you're between turns — not
    /// mid-sentence, not mid-count, not while Coach talks or thinks.
    private func handOverWhenIdle() {
        liveHandOverTask?.cancel()
        liveHandOverTask = Task {
            while !Task.isCancelled, live.state == .standby {
                if conversationActive, readyForHandOver {
                    handOverToLive()
                    return
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    private var readyForHandOver: Bool {
        // Quiet for a moment counts as between turns even if the open
        // mic's transcript isn't empty (music, a gym) — mid-workout the
        // phone's ears keep that transcript through the handover anyway.
        let quiet = voiceInput.transcript.isEmpty || lastHeardAt.map { Date().timeIntervalSince($0) > 2.5 } ?? true
        return !voice.isSpeaking && quiet && awaitingReplyAfter == nil
            && heldReply == nil && heldUtterances.isEmpty && repCount == 0 && closeCountTask == nil
            && !appModel.isSending && lessonPlan == nil && guided == nil
    }

    private func handOverToLive() {
        guard live.state == .standby else { return }
        if appModel.activeWorkout != nil {
            // The phone's ears stay on for counting, fed from live's tap.
            live.sideTap = voiceInput.audioSink
            voiceInput.useExternalFeed(true)
            guard live.takeMic() else { openRegularMic(); return }
            // App lines (set done, rest, next up) are said by the phone in
            // the same voice: Gemini re-wording them got them cut off,
            // late, or in the wrong language. Live stays quiet for them
            // and is told what was said, so the conversation keeps up.
            voice.redirect = { [live] text in live.yieldTo(text); return false }
            updateLiveUplink()
            if !voiceInput.isListening { voiceInput.listen() }
            if let note = liveWorkoutNote { live.note(note) }
            resumeWarmupIfPending()
        } else {
            conversationActive = false
            voiceInput.release()
            live.sideTap = nil
            // No mic for live: it has ended; the regular coach takes it back
            // (outside a workout nothing else would be listening).
            guard live.takeMic() else { openRegularMic(); return }
        }
        livePolicy.handedOver()
        // Rest, heart rate and rhythm (#44): live starts with them.
        lastContextNote = nil
        pushContextNote(appModel.liveContextNote)
        // Held the mic long enough to count as working: the backoff resets.
        let handedOverAt = Date()
        Task {
            try? await Task.sleep(nanoseconds: UInt64(LiveVoicePolicy.healthyAfter * 1_000_000_000))
            guard livePolicy.mode == .live, live.isActive else { return }
            AudioHub.log("live: healthy after \(Int(Date().timeIntervalSince(handedOverAt))) s")
            livePolicy.liveHealthy()
        }
    }

    /// Live ended without being asked: the regular coach is (back) on the
    /// mic, and the policy decides when to try live again.
    private func liveEnded(_ reason: LiveVoicePolicy.EndReason) {
        let hadMic = livePolicy.mode == .live
        applyLive(livePolicy.liveEnded(reason))
        // Said in the coach's own voice (it's prepared), so you know why the
        // chat went quiet, and that the workout itself hasn't.
        if hadMic, appModel.activeWorkout != nil, conversationActive {
            confirm(Self.lostSignalLine)
        }
    }

    static let lostSignalLine = "Lost signal for a sec. I've still got your count and your timer."

    /// Every line the app is likely to say today, built the same way it will
    /// be said, so each sentence can be made ready ahead of time. Variable
    /// bits (an exact rep count you stopped at) won't all be here; those are
    /// fetched when needed.
    private func todaysScript() -> [String] {
        guard let workout = appModel.activeWorkout else { return [] }
        var lines: [String] = [Self.lostSignalLine, "Go.", "Go!", "Ten seconds.", "Halfway. Breathe.", "3", "2", "1",
                               "Get in position.", "Hold time! Get in position.", "Okay.", "Got it. I'll stop.",
                               "Good to know. I'll keep that coming.", "That's okay.",
                               "Stop there. Never push through pain.", "Catch your breath, and go when you're ready.",
                               "Good. Same again.", "That's the spot.", "Perfect, keep it there.", "Take an extra thirty, then.",
                               "How did that feel? Easy, good, or hard?", "How was that one? Too light, about right, or tough?",
                               "Want me to take a little weight off for the next one?",
                               "Want me to cut the reps a little for the next one?", "Nice and steady.",
                               "Let's go!", "Strong!", "That's it!", "Nice work!", "Big set.", "Clean reps.",
                               "Nice.", "Good set.", "Solid.", "Steady.", "That's the one.",
                               "Strong work.", "That was solid.", "Nailed it.", "Good stuff.", "Good work.", "Well done.",
                               "That's the workout. Well done.", "That's a wrap! You crushed it.", "Done! That was a strong session.",
                               "Workout complete! Huge effort today.", "And that's the workout! Proud of you.",
                               "All done. Good, steady work today.", "Finished. That was solid work.",
                               "Count your reps out loud. I'll keep track.", "Switch sides.", "First side.", "Other side.",
                               "Breathe into it.", "Long exhale.", "Relax into it.", "Let your shoulders drop.",
                               "That's the cooldown. You'll thank yourself tomorrow!", "That's the cooldown. Good work today.",
                               "Okay. Good work today.", "Good work today. See you next time!"]
        for seconds in [45, 60, 75, 90, 105, 120, 150] {
            lines.append("Rest \(WorkoutCoaching.spokenDuration(seconds)).")
            lines.append("\(WorkoutCoaching.spokenDuration(seconds).capitalizingFirst) it is.")
        }
        for (i, exercise) in workout.exercises.enumerated() {
            let timed = ExerciseKnowledge.isTimed(exercise.name)
            let weight = appModel.workingWeight(for: exercise)
            let load = weight > 0 ? " at \(WeightLoad.number(weight))" : ""
            let side = eachSide(exercise.name) ? " each side" : ""
            for lead in i == 0 ? ["First up", "Let's go! First up", "Here it is again"] : ["Next up", "While you rest, next up", "Here it is again"] {
                lines.append(timed
                    ? "\(lead), \(exercise.name). \(exercise.targetSets) holds of \(exercise.targetReps) seconds\(side)\(load). I'll start the clock once you're in position."
                    : "\(lead), \(exercise.name). \(exercise.targetSets) sets of \(exercise.targetReps)\(side)\(load).")
            }
            if let motion = ExerciseMotion.match(exercise.name) {
                lines += ExerciseLesson.beats(for: motion).map(\.line)
            }
            for set in 1...max(1, exercise.targetSets) { lines.append("Set \(set) done.") }
            if timed, !ExerciseKnowledge.isCardio(exercise.name) { lines.append("Go. \(ExerciseKnowledge.seconds(exercise.name, target: exercise.targetReps)) seconds.") }
            lines += ExerciseKnowledge.lookup(exercise.name).cues.map { cue in
                "On the next set, " + cue.prefix(1).lowercased() + cue.dropFirst().trimmingCharacters(in: .punctuationCharacters) + "."
            }
            let short = Self.short(exercise.name).lowercased()
            lines.append("That's \(short) done.")
        }
        // The warm-up and the likely cooldown, move by move.
        let warmup = WorkoutCoaching.warmup(for: workout.exercises.map(\.name))
        let cooldown = WorkoutCoaching.cooldown(for: workout.exercises.map { ($0.name, $0.targetSets) })
        lines += ["Let's get warm first. About a minute and a half. Say skip if you're already warm.",
                  "A quick warm-up first, about a minute and a half. Say skip if you're already warm."]
        for routine in [warmup, cooldown] {
            for (i, move) in routine.enumerated() {
                let lead = i == 0 ? "" : i == routine.count - 1 ? "Last one. " : "Next, "
                lines.append(lead + WorkoutCoaching.spoken(move))
                lines.append(move.cue)
            }
        }
        return lines
    }

    /// The warm-up was cut short before any lifting: start it again.
    private func resumeWarmupIfPending() {
        guard warmupPending, guided == nil, !appModel.activeWorkoutHasProgress,
              let first = currentExerciseIndex else { return }
        introduce(exercise: first, first: true)
    }

    /// Where you are, for the live coach: "Now: Dumbbell Shoulder Press,
    /// set 2 of 3, 10 reps at 40 lb (exercise 2 of 5)."
    private var liveWorkoutNote: String? {
        guard let state = appModel.liveWorkoutState(), let exercise = state["exercise"] as? String else { return nil }
        let set = state["setNumber"] as? Int ?? 1, sets = state["totalSets"] as? Int ?? 1
        let reps = state["targetReps"] as? Int ?? 0
        let weight = (state["weightLb"] as? Double).map { " at \(WeightLoad.label($0, for: exercise))" } ?? ""
        let order = state["exerciseNumber"] as? Int ?? 1, count = (state["exercises"] as? [String])?.count ?? 1
        let side = state["eachSide"] as? Bool == true ? " each side" : ""
        return "Now: \(exercise), set \(set) of \(sets), \(reps) reps\(side)\(weight) (exercise \(order) of \(count))."
    }

    // MARK: - Workout voice

    private var currentExerciseIndex: Int? {
        appModel.currentExerciseIndex
    }

    private var currentExercise: ActiveWorkoutExercise? {
        currentExerciseIndex.flatMap { appModel.activeWorkout?.exercises[$0] }
    }

    /// The exercise "it" means in "I did it with 50": the current one if
    /// you've done a set of it, else the last one you did sets of.
    private var lastWorkedExerciseIndex: Int? {
        guard let exercises = appModel.activeWorkout?.exercises else { return nil }
        if let index = currentExerciseIndex, exercises[index].completedSets.contains(where: \.completed) { return index }
        let before = currentExerciseIndex ?? exercises.count
        return exercises.indices.last { $0 < before && exercises[$0].completedSets.contains(where: \.completed) }
            ?? currentExerciseIndex
    }

    private func correctDoneWeight(_ index: Int, to pounds: Double) {
        guard let exercise = appModel.activeWorkout?.exercises[index] else { return }
        appModel.setDoneSetsWeight(exerciseIndex: index, weight: pounds)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let done = exercise.completedSets.filter(\.completed).count
        confirm(done > 0
            ? "Got it. \(Self.short(exercise.name)) logged at \(WeightLoad.number(max(0, pounds))) pounds."
            : "\(Self.short(exercise.name)) at \(WeightLoad.number(max(0, pounds))) pounds.")
    }

    /// The exercise being counted: the one whose set this count closed, or
    /// the current one.
    private var countingExercise: ActiveWorkoutExercise? {
        (setCount?.exercise ?? currentExerciseIndex).flatMap { appModel.activeWorkout?.exercises[$0] }
    }

    /// Every finished utterance comes here. Mid-workout, counting and weight
    /// changes are handled on the phone; everything else goes to Coach.
    /// Typed: same handling as spoken. It's plainly meant for MYO, so it
    /// never needs "MYO" in front, and replies show on screen.
    private func handleTyped(_ line: String) {
        welcomeCard = nil
        typedTurn = true
        handleUtterance(line)
        typedTurn = false
    }

    private func handleUtterance(_ heard: String) {
        // "MYO, add curls" → "add curls". Mid-workout, saying MYO's name is
        // what sends a free-form question to the coach. Typing always is.
        let addressed = typedTurn || Self.addressesCoach(heard)
        let text = Self.addressesCoach(heard) ? Self.strippingAddress(heard) : heard
        if applyStyleChange(in: text) { return }
        if applyVoiceChange(in: text) { return }
        // "Want the rest of what I was saying?" — yes reads it, no drops it.
        if resumeOffered, questionIsFresh, let yes = Self.yesOrNo(text) {
            resumeOffered = false
            let rest = interruptedSpeech
            interruptedSpeech = nil
            if yes, let rest, !rest.isEmpty {
                markRestartHandled()
                voice.speak(rest, messageId: "local-\(UUID().uuidString)")
                try? AudioHub.shared.start()
                voiceInput.listen()
            } else {
                confirm(yes ? "Nothing more to add." : "Okay.")
            }
            return
        }
        if appModel.activeWorkout != nil, Self.asksToPause(text) {
            confirm("Paused. Tap play when you're back.")
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                for _ in 0..<20 where voice.isSpeaking { try? await Task.sleep(nanoseconds: 200_000_000) }
                pauseWorkout()
            }
            return
        }
        if handleGuidedCommand(text) { return }
        if swapChoice == nil, handleTuning(text) { return }
        if appModel.activeWorkout != nil, handleHoldCommand(text) { return }
        if appModel.activeWorkout != nil, handleRestCommand(text) { return }
        if appModel.activeWorkout != nil, handleCantDo(text, answerOnly: true) { return }
        if appModel.activeWorkout != nil, repCount == 0, handleSidesRequest(text) { return }
        if appModel.activeWorkout != nil, handleAdviceAnswer(text) { return }
        if let choice = swapChoice, questionIsFresh, let pick = Self.pickSwap(text, from: choice.options) {
            chooseSwap(pick)
            return
        }
        if askingSkipRestDay, questionIsFresh, let yes = Self.skipRestDayAnswer(text) {
            answerSkipRestDay(yes)
            return
        }
        // "40 each hand, 80 total. Right?" — "no" means the number as said.
        if let check = weightCheck {
            weightCheck = nil
            if Date().timeIntervalSince(check.at) < 20, WeightLoad.request(in: text) == nil,
               let yes = Self.yesOrNo(text) {
                if yes {
                    confirm("Got it.")
                } else if let exercises = appModel.activeWorkout?.exercises, exercises.indices.contains(check.exercise),
                          let fixed = appModel.applyWeightRequest(
                            WeightRequest(change: check.request.change, stated: nil), exerciseIndex: check.exercise, guess: false) {
                    let name = exercises[check.exercise].name
                    confirm(WeightLoad.confirmation(fixed, exercise: name, short: Self.short(name)))
                }
                return
            }
        }
        // Coach asked "up to what?": a bare number now is the weight, not a
        // count ("forty", "35 each").
        if let asked = appModel.weightQuestion, appModel.activeWorkout != nil, repCount == 0 {
            if Date().timeIntervalSince(asked.at) > 45 {
                appModel.weightQuestion = nil
            } else if text.split(separator: " ").count <= 6,
                      let value = WeightLoad.firstNumber(in: text.lowercased()), value >= 2.5,
                      let index = appModel.workoutExerciseIndex(named: asked.exerciseName) {
                appModel.weightQuestion = nil
                applyWeight(WeightLoad.request(in: text) ?? WeightRequest(change: .to(value), stated: nil),
                            exerciseIndex: index)
                return
            }
        }
        if !appModel.pendingSessionChanges.isEmpty, let keep = Self.yesOrNo(text) {
            let cooldown = appModel.activeWorkout == nil ? offerCooldown().map { " " + $0 } ?? "" : ""
            if keep {
                confirm("Done. I'll send it over to update your plan." + cooldown)
                Task { await appModel.keepSessionChanges() }
            } else {
                appModel.dismissSessionChanges()
                confirm("Just today, then." + cooldown)
            }
            return
        }
        // A long run of words with no pause is music or a conversation
        // nearby, not a command.
        let short = text.split(separator: " ").count <= 14
        // "Start my workout" / "let's go" — unless it's an answer to
        // something Coach just asked.
        let justAskedSomething = askedAt.map { Date().timeIntervalSince($0) < 12 } ?? false
        if !justAskedSomething, !appModel.activeWorkoutHasProgress, currentExerciseIndex == nil || appModel.activeWorkout == nil,
           Self.asksToStart(text) || appModel.isRestDay && Self.asksForWorkoutToday(text) {
            if appModel.isRestDay { askSkipRestDay(spoken: !typedTurn) } else { beginWorkout() }
            return
        }
        if let workout = appModel.activeWorkout, repCount == 0, short,
           let edit = WorkoutEdit.parse(text, exercises: workout.exercises, current: currentExerciseIndex) {
            apply(edit)
            return
        }
        // "I can't do this one", "my shoulder hurts" — after edits, so "add
        // pull-ups" is an edit, not an injury.
        if appModel.activeWorkout != nil, handleCantDo(text, answerOnly: false) { return }
        if appModel.activeWorkout != nil, repCount == 0, CoachingStyle.asksForDemo(text),
           let index = currentExerciseIndex {
            introduce(exercise: index, first: false, teach: true)
            return
        }
        if repCount == 0, Self.asksForRepeat(text), let index = currentExerciseIndex {
            introduce(exercise: index, first: false, replay: true)
            return
        }
        if appModel.activeWorkout != nil {
            // Bare numbers are a count, even one we couldn't follow ("two",
            // then "six, seven" after misses). They never go to Coach as a
            // message — that's what made Coach talk over you mid-set.
            if WorkoutVoice.isOnlyNumbers(text) {
                AudioHub.log("count words kept local: \"\(text.suffix(40))\" count=\(repCount)")
                markRestartHandled()
                resumeListening()
                return
            }
            // One-side-at-a-time lift: "left side done", "switching sides",
            // "right side now". Before "done", which would end the set.
            // Only mid-set: at rest "the left one" is just talk.
            if var tally = setCount, tally.eachSide, let change = WorkoutVoice.sideSwitch(in: text) {
                let switched = tally.switchSides(finished: change.finished)
                setCount = tally
                if switched {
                    switchSides()
                } else {
                    // Already on the second side (switched at the target):
                    // that only told us which side the first one was.
                    markRestartHandled()
                    resumeListening()
                }
                return
            }
            if repCount > 0 {
                // Mid-count: "set done" (tapped, typed or said) closes the
                // set at the count so far. A question or a request closes
                // the count too and is then handled like any other turn —
                // it used to be swallowed as "just a pause". Anything else
                // (a grunt, a stray word) is a pause.
                if WorkoutVoice.saysSetDone(text) || WorkoutVoice.setsLogged(in: text) != nil {
                    finishCount()
                    return
                }
                // "Going up to 50", "I have a 25 on each side" right after
                // the last rep: a weight call-out, not a breath. (Not when
                // the words are still mostly the count itself.)
                // Only a stated weight ("to 50", "25s a side", "40 pounds"): a
                // bare "lower" or "up" beside a rep number is cueing, and
                // must not move the weight by the count ("6 7 8 lower slowly").
                let callsWeight: Bool = {
                    guard short, !WorkoutVoice.looksLikeCounting(text), let request = weightRequest(in: text) else { return false }
                    let lower = text.lowercased()
                    let unit = lower.range(of: #"\b(pounds?|lbs?|kilos?|kg|plates?)\b"#, options: .regularExpression) != nil
                    if case .to = request.change {
                        return unit || request.perSide || request.stated != nil
                            || lower.range(of: #"\b(to|at)\s+\d"#, options: .regularExpression) != nil
                    }
                    return unit
                }()
                if !WorkoutVoice.isQuestionOrRequest(text), !callsWeight {
                    markRestartHandled()
                    resumeListening()
                    return
                }
                finishCount()
                if CoachingStyle.asksForDemo(text), let index = currentExerciseIndex {
                    introduce(exercise: index, first: false, teach: true)
                    return
                }
            }
            // Sides said, not counted: "10 left, 9 right", "set done, 10
            // each side". Logs the next set with both sides.
            if short, repCount == 0, firstSide == nil, let index = currentExerciseIndex, let exercise = currentExercise,
               WorkoutVoice.isEachSide(exercise), let said = WorkoutVoice.sideReps(in: text),
               said.left != said.right || WorkoutVoice.setsLogged(in: text) != nil,
               let set = appModel.completeNextSet(exerciseIndex: index, reps: min(said.left, said.right)) {
                appModel.recordSides(exerciseIndex: index, setNumber: set, left: said.left, right: said.right)
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                let head = said.left == said.right
                    ? "Set \(set) done, \(said.left) each side."
                    : "Set \(set): \(said.left) left, \(said.right) right."
                confirm(afterSet(head, exerciseIndex: index))
                return
            }
            if short, let logged = WorkoutVoice.setsLogged(in: text), let index = currentExerciseIndex,
                      let exercise = currentExercise {
                // You didn't count — "set done", "two sets done".
                // Sets still open (not targetSets − done: those can disagree
                // after sets are ticked out of order and the count changed).
                // "It was 2 sets at 10 with 50 pounds": the weight too.
                let weight: Double? = statedWeight(in: text, exerciseIndex: index)
                let left = exercise.completedSets.filter { !$0.completed }.count
                let count = max(0, min(logged.sets ?? left, left))
                guard count > 0 else {
                    if let weight, let done = lastWorkedExerciseIndex {
                        correctDoneWeight(done, to: weight)
                    } else {
                        confirm("\(Self.short(exercise.name)) is already done.")
                    }
                    return
                }
                if let weight { appModel.setWorkoutExerciseWeight(exerciseIndex: index, weight: weight) }
                var last: Int?
                for _ in 0..<count {
                    last = appModel.completeNextSet(exerciseIndex: index, reps: logged.reps ?? exercise.targetReps)
                }
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                let head = count == 1 ? "Set \(last ?? 1) done." : "\(count) sets logged."
                confirm(count == 1 ? afterSet(head, exerciseIndex: index) : head + restLine(afterSetOn: index))
                return
            } else if short, WorkoutVoice.isPastTense(text), let done = lastWorkedExerciseIndex,
                      let pounds = statedWeight(in: text, exerciseIndex: done) {
                // "I did it with a 50 pound kettlebell": the sets you've done
                // were at 50, so the log and the card say 50.
                correctDoneWeight(done, to: pounds)
                return
            } else if short, let request = weightRequest(in: text), let index = currentExerciseIndex {
                // An exact weight phrase ("bump it to 40", "add 5 pounds").
                // Looser ones ("I'm going up") go to Coach, whose
                // set_workout_weight tool lands in AppModel+WorkoutWeight.
                applyWeight(request, exerciseIndex: index)
                return
            }
            // "Can I do these seated?" — the lift you're on changes position
            // right away (the body sits, the log says Seated), and the
            // question still goes to Coach for a word on form.
            if short, let stance = WorkoutVoice.stanceRequest(text), let index = currentExerciseIndex,
               let exercise = currentExercise, ExerciseMotion.match(exercise.name)?.lift.canSitOrKneel == true {
                let renamed = WorkoutVoice.variant(of: exercise.name, stance)
                AudioHub.log("stance: \(exercise.name) → \(renamed)")
                appModel.renameWorkoutExercise(index, to: renamed)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            // Mid-workout the mic hears the whole gym — music, other people.
            // Only what's said to MYO (or an answer to its question) goes to
            // the coach; everything else is ignored, with a hint if it
            // sounded like it was meant for MYO.
            let justAsked = askedAt.map { Date().timeIntervalSince($0) < 12 } ?? false
            // Only long run-ons (music, people nearby) are dropped now;
            // anything you say to it gets through, "MYO" or not.
            // No hint for these: they're music or other people, not you.
            if currentExerciseIndex != nil, !addressed,
               !short || !WorkoutVoice.worthSendingMidWorkout(text, justAsked: justAsked) {
                if short {
                    recentDrops = recentDrops.filter { Date().timeIntervalSince($0.at) < 20 } + [(Date(), text)]
                    if WorkoutVoice.callsForAttention(recentDrops.map(\.text)) {
                        let said = recentDrops.map(\.text).joined(separator: " ")
                        recentDrops = []
                        AudioHub.log("calling for MYO: \(said.prefix(60))")
                        askedAt = nil
                        send(said, spoken: true)
                        return
                    }
                    AudioHub.log("dropped mid-workout: \(text.prefix(60))")
                }
                markRestartHandled()
                resumeListening()
                return
            }
        }
        recentDrops = []
        askedAt = nil
        send(text, spoken: !typedTurn)
    }

    /// Sets the weight for the sets left and says it back in the lift's
    /// convention ("Arnold Press: 35 pounds each hand."), checking only
    /// when a two-dumbbell number reads like a total.
    /// A weight phrase for the lift you're on. For a hold or a carry a bare
    /// number ("at 60", "make it 45") is its time, never a weight: only a
    /// weight word makes it one.
    private func weightRequest(in text: String) -> WeightRequest? {
        guard let request = WeightLoad.request(in: text) else { return nil }
        if let exercise = currentExercise, ExerciseKnowledge.isTimed(exercise.name),
           text.lowercased().range(of: #"\b(pounds?|lbs?|kg|kgs|kilos?|kilograms?|weight|plates?|heavier|lighter|dumbbells?|kettlebells?)\b"#,
                                   options: .regularExpression) == nil {
            return nil
        }
        return request
    }

    /// An exact weight said for a lift ("with 50 pounds", "25s on each
    /// side" = the bar and two plates), as the number the log holds.
    private func statedWeight(in text: String, exerciseIndex index: Int) -> Double? {
        guard let request = weightRequest(in: text), case .to = request.change,
              let exercises = appModel.activeWorkout?.exercises, exercises.indices.contains(index) else { return nil }
        return appModel.resolveWeight(request, for: exercises[index], guess: false).pounds
    }

    private func applyWeight(_ request: WeightRequest, exerciseIndex index: Int) {
        guard let exercises = appModel.activeWorkout?.exercises, exercises.indices.contains(index),
              let result = appModel.applyWeightRequest(request, exerciseIndex: index, guess: true) else { return }
        let name = exercises[index].name
        AudioHub.log("weight: \(name) \(request.change) → \(result.pounds) check=\(result.check)")
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        weightCheck = result.check ? (index, request, Date()) : nil
        confirm(WeightLoad.confirmation(result, exercise: name, short: Self.short(name)))
    }

    private static let addressPattern = #"^\W*(hey |hi |ok |okay |yo )?(myo|my o|my oh|mayo|mio|meo|miyo|maya|mya|mia|myah|meya|maia|coach)\b[\s,.!?]*"#

    /// Starts with MYO's name (as the recognizer tends to hear it) or "coach".
    private static func addressesCoach(_ text: String) -> Bool {
        text.lowercased().range(of: addressPattern, options: .regularExpression) != nil
    }

    private static func strippingAddress(_ text: String) -> String {
        let lower = text.lowercased()
        guard let range = lower.range(of: addressPattern, options: .regularExpression) else { return text }
        let cut = lower.distance(from: lower.startIndex, to: range.upperBound)
        return String(text.dropFirst(cut)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Live: each number you say moves the count, carrying across pauses.
    /// Reaching the target is acknowledged (two notes, a buzz) and the count
    /// keeps going; the set is logged when it ends.
    private func trackReps(in transcript: String) {
        guard appModel.activeWorkout != nil, guided == nil else { return }
        // A hold is timed, not counted: counting the seconds out loud isn't reps.
        if let exercise = currentExercise, ExerciseKnowledge.isTimed(exercise.name) { return }
        // A fresh transcript (the recognizer restarted): continue from here.
        if transcript.isEmpty { countBase = repCount; countedThrough = 0; countTextStart = 0; return }
        // The recognizer restarted straight into new words (no empty
        // transcript first) and the new transcript is shorter than where
        // side two began: that start belongs to the old one. (A revision
        // shortens it by a character or two, never back past the start.)
        if countTextStart > 0, transcript.count < countTextStart {
            countBase = repCount
            countedThrough = 0
            countTextStart = 0
        }
        guard voiceInput.isListening,
              let index = setCount?.exercise ?? currentExerciseIndex,
              let exercise = appModel.activeWorkout?.exercises[index] else { return }

        // "Left side done", "switching sides": the other side starts (this
        // must come before "done", which would end the whole set).
        if var tally = setCount, tally.firstSide == nil, let change = WorkoutVoice.sideSwitch(in: transcript),
           tally.switchSides(finished: change.finished) {
            setCount = tally
            switchSides()
            return
        }
        if repCount > 0, WorkoutVoice.saysSetDone(transcript) {
            finishCount()
            return
        }
        // "Add curls, 3 by 12" isn't counting, even though "12" reads as 1, 2.
        guard WorkoutVoice.looksLikeCounting(transcript, running: repCount > 0) else { return }
        // Each side: a fresh "one, two" after a pause is the other side.
        if var tally = setCount, tally.mayStartOtherSide {
            let newest = transcript.count >= countedThrough ? String(transcript.dropFirst(countedThrough)) : transcript
            let fresh = WorkoutVoice.repCount(in: newest, from: 0)
            if tally.startOtherSide(fresh: fresh, at: Date()) {
                AudioHub.log("other side: \(tally.firstSide ?? 0) on the first, now \(fresh) (heard: \(newest.suffix(30)))")
                setCount = tally
                countTextStart = transcript.count - newest.count
                countBase = 0
                countedThrough = transcript.count
                show(notice: tally.firstSideName.map { "\($0.other.rawValue.capitalized) side" } ?? "Other side")
                AudioHub.shared.play(cue: .tick)
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                closeCount(after: tally.quietWindow, reopenAfter: tally.repsStoppedAfter)
                return
            }
        }
        let heard = WorkoutVoice.countHeard(in: countText(transcript), base: countBase, running: repCount)
        var tally = setCount
            ?? SetCount(exercise: index, target: exercise.targetReps, eachSide: eachSide(exercise))
        let step = tally.advance(to: heard, at: Date())
        guard step != .ignored else { return }
        AudioHub.log("count \(repCount) → \(heard) (heard: \(transcript.suffix(40)))")
        countedThrough = transcript.count
        if live.isActive {
            // Every number, not just the first: the coach may have started
            // a late reply mid-count.
            live.hush()
        }
        setCount = tally
        // A new number: the coach's mic closes again until reps stop.
        liveEarsReopened = false
        updateLiveUplink()
        voiceInput.holdOpen = true
        // You're lifting again: the rest is over, quietly.
        if restEndsAt != nil { cancelRest() }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // A tick you can hear without looking; two notes at the target —
        // the only acknowledgement, so nothing talks over the next rep.
        AudioHub.shared.play(cue: step == .rep ? .tick : .target)
        switch step {
        case .switchSides:
            switchSides()
            return
        case .reachedTarget:
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .rep, .ignored:
            break
        }
        // Quiet for a while → the set's over. How long depends on where you
        // are (short of the target, a pause is a breath) and your pace.
        closeCount(after: tally.quietWindow, reopenAfter: tally.repsStoppedAfter)
    }

    /// Once reps stop (`reopenAfter`), the live coach hears you again — it
    /// isn't kept deaf for the whole close window. Another number mutes it
    /// again; talking to it closes the set right away (see `liveHeard`).
    private func closeCount(after seconds: TimeInterval, reopenAfter: TimeInterval? = nil) {
        closeCountTask?.cancel()
        closeCountTask = Task {
            var waited: TimeInterval = 0
            if let reopen = reopenAfter, reopen < seconds {
                try? await Task.sleep(nanoseconds: UInt64(reopen * 1_000_000_000))
                guard !Task.isCancelled else { return }
                liveEarsReopened = true
                updateLiveUplink()
                waited = reopen
            }
            try? await Task.sleep(nanoseconds: UInt64((seconds - waited) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // The first side of an each-side lift went quiet: that's a side,
            // not the set. Wait for the other one.
            if var tally = setCount, tally.mayStartOtherSide, tally.switchSides(finished: nil) {
                AudioHub.log("first side done at \(tally.firstSide ?? 0): waiting for the other")
                setCount = tally
                switchSides()
                return
            }
            finishCount()
        }
    }

    /// The live coach heard you while a set was still open (its mic reopens
    /// once reps stop): you're talking, not counting, so the set's over now.
    private func liveHeard(_ heard: String) {
        guard live.isActive, !live.uplinkMuted, setCount != nil,
              !heard.trimmingCharacters(in: .whitespaces).isEmpty,
              !WorkoutVoice.looksLikeCounting(heard, running: true) else { return }
        AudioHub.log("set closed: talking to the live coach")
        finishCount()
    }

    /// One side done on an each-side lift: count the other from one. If the
    /// other side never comes, the set is logged with the first side's reps.
    private func switchSides() {
        countBase = 0
        countedThrough = 0; countTextStart = 0
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        // "Right side." once they've said which side they did; else "Other side."
        let cue = setCount?.firstSideName.map { "\($0.other.rawValue.capitalized) side." } ?? "Other side."
        show(notice: String(cue.dropLast()))
        closeCount(after: setCount?.quietWindow ?? SetCount.quietBetweenSides)
        // A fresh transcript, so the other side's "one" counts as one.
        markRestartHandled()
        voiceInput.stop()
        updateLiveUplink()
        if tips == .quiet || !speaksReplies {
            resumeListening()
        } else {
            voice.speak(cue, messageId: "local-\(UUID().uuidString)")
        }
    }

    /// The count is over: the set is logged with the reps actually done —
    /// fewer, exact, or more than the target — and Coach says so briefly.
    /// A stray "one" or "two" that never became a set is dropped.
    /// A set ticked on the workout card: the same as a counted one — the
    /// rest starts and Coach says so. Tapping used to log the set silently,
    /// with no rest timer. A count running for it is closed without logging
    /// a second set.
    private func setTapped(_ tap: AppModel.TappedSet?) {
        // Paused: the tap only marks the set; no rest, nothing said.
        guard let tap, Date().timeIntervalSince(tap.at) < 2, appModel.activeWorkout != nil, guided == nil, !paused else { return }
        if setCount != nil {
            closeCountTask?.cancel()
            closeCountTask = nil
            setCount = nil
            countBase = 0
            countedThrough = 0; countTextStart = 0
            voiceInput.holdOpen = false
            liveEarsReopened = false
            updateLiveUplink()
            // The counted words mustn't start a new count or reach Coach.
            markRestartHandled()
            voiceInput.stop()
        }
        // A hold or its countdown running: the tap is that set, so the hold
        // must not log another when it ends.
        if holdEndsAt != nil || holdCountdownTask != nil { cancelHold() }
        if restEndsAt != nil { cancelRest() }
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        confirm(afterSet("Set \(tap.setNumber) done.", exerciseIndex: tap.exerciseIndex))
    }

    private func finishCount() {
        closeCountTask?.cancel()
        closeCountTask = nil
        let finished = setCount
        setCount = nil
        countBase = 0
        countedThrough = 0; countTextStart = 0
        voiceInput.holdOpen = false
        liveEarsReopened = false
        updateLiveUplink()
        // A stray "one, two" that never became a set: drop what was heard so
        // it isn't sent to Coach as a message when the pause check fires.
        func discardHeard() {
            guard voiceInput.isListening else { return }
            markRestartHandled()
            voiceInput.stop()
            resumeListening()
        }
        // An each-side lift logs the weaker side (or the first alone).
        guard let finished, let finalCount = finished.repsToLog,
              let setNumber = appModel.completeNextSet(exerciseIndex: finished.exercise, reps: finalCount) else {
            discardHeard()
            return
        }
        let target = finished.target
        let countedIndex: Int? = finished.exercise
        let sides = finished.sidesToLog
        let head: String
        if let sides, let index = countedIndex, let left = sides.left, let right = sides.right {
            appModel.recordSides(exerciseIndex: index, setNumber: setNumber, left: left, right: right)
            head = left == right
                ? "Set \(setNumber) done, \(left) each side."
                : "Set \(setNumber): \(left) left, \(right) right."
        } else if let sides, let index = countedIndex {
            // One side only: log it as that side, and say so.
            appModel.recordSides(exerciseIndex: index, setNumber: setNumber, left: sides.left, right: sides.right)
            head = "Set \(setNumber), \(finalCount) on the \(sides.left != nil ? "left" : "right") only."
        } else if finalCount > target {
            head = "Set \(setNumber) done. \(finalCount) reps, \(finalCount - target) over."
        } else if finalCount < target {
            head = "Set \(setNumber), \(finalCount) reps."
        } else {
            head = "Set \(setNumber) done."
        }
        var line = afterSet(head, exerciseIndex: countedIndex, since: finished.lastRepAt)
        if let interrupted = interruptedSpeech, !interrupted.isEmpty {
            line += " Want the rest of what I was saying?"
            resumeOffered = true
            askedAt = Date()
        }
        // Clear the counted words before Coach speaks, so they don't carry
        // into the next utterance.
        markRestartHandled()
        voiceInput.stop()
        confirm(line)
    }


    // MARK: - After a set

    /// Everything said once a set is logged: what happened, one useful
    /// thing (or nothing), the rest, and — last, so it's what you answer —
    /// a question if the advisor asked one.
    private func afterSet(_ head: String, exerciseIndex index: Int?, since: Date? = nil) -> String {
        var line = head
        var question: String?
        var tip: String?
        if let index, let exercise = appModel.activeWorkout?.exercises[index] {
            let reps = exercise.completedSets.last(where: \.completed)?.reps ?? exercise.targetReps
            let timed = ExerciseKnowledge.isTimed(exercise.name)
            lastEffort = timed ? nil : WorkoutCoaching.effort(reps: reps, target: exercise.targetReps)
            warmupPending = false
            let lastSet = exercise.completedSetCount >= exercise.targetSets
            // The last set of a lift is closed out on the way to the next
            // one; no tip for a set that isn't coming.
            if tips != .quiet, !lastSet || reps < exercise.targetReps - 1,
               let advice = advisor.line(exercise: exercise.name, set: exercise.completedSetCount,
                                         targetSets: exercise.targetSets, reps: reps, target: exercise.targetReps,
                                         timed: timed, hype: tone == .hype, tipsFull: tips == .full,
                                         weighted: appModel.workingWeight(for: exercise) > 0) {
                lastAdvice = (advice.kind, advice.text, index, Date())
                // A tip is for the next set, so it comes after the rest
                // ("Rest sixty seconds. On the next set, …"); a question
                // comes last, so it's what you answer.
                if advice.asks { question = advice.text } else if advice.kind == .cue { tip = advice.text } else { line += " " + advice.text }
            }
        }
        line += restLine(afterSetOn: index, since: since)
        if let tip { line += " " + tip }
        if let question {
            line += " " + question
            askedAt = Date()
            questionAskedAt = Date()
        }
        return line
    }

    /// Sets done per lift — however they were logged (counted, said,
    /// tapped) — kept for the cooldown, which comes after the workout is gone.
    private func snapshotWork() {
        guard let workout = appModel.activeWorkout else { return }
        let done = workout.exercises.filter { $0.completedSetCount > 0 }
        guard !done.isEmpty else { return }
        workOrder = done.map(\.name)
        workDone = Dictionary(done.map { ($0.name, $0.completedSetCount) }, uniquingKeysWith: +)
    }

    /// A fresh advisor for a new workout, carrying what you've told Coach
    /// before ("stop telling me that") from your memory.
    private func resetCoachingForWorkout() {
        var fresh = WorkoutCoaching.SetAdvisor()
        let tuned = WorkoutCoaching.tunings(fromFactIds: appModel.memoryFacts.filter { $0.state != "rejected" }.map(\.id))
        fresh.muted = tuned.muted
        fresh.liked = tuned.liked
        advisor = fresh
        lastAdvice = nil
        lastEffort = nil
        cantDoAskedFor = nil
        workDone = [:]
        workOrder = []
        warmupPending = true
    }

    /// Your answer to the advisor's question: "easy" → a bit more weight,
    /// "hard" → a longer rest; "yes" to a lighter weight → lighter.
    private func handleAdviceAnswer(_ text: String) -> Bool {
        guard let advice = lastAdvice, advice.kind == .question || advice.kind == .shortfall,
              Date().timeIntervalSince(advice.at) < 45,
              let workout = appModel.activeWorkout, workout.exercises.indices.contains(advice.exercise) else { return false }
        let exercise = workout.exercises[advice.exercise]
        let weight = appModel.workingWeight(for: exercise)
        if advice.kind == .shortfall {
            guard let yes = Self.yesOrNo(text) else { return false }
            lastAdvice = nil
            if yes, weight > 0 {
                let next = WorkoutCoaching.lighter(weight)
                appModel.setWorkoutExerciseWeight(exerciseIndex: advice.exercise, weight: next)
                confirm("\(WeightLoad.number(next)) pounds next set.")
            } else if yes {
                let reps = max(1, Int((Double(exercise.targetReps) * 0.75).rounded()))
                appModel.setWorkoutTargets(advice.exercise, sets: nil, reps: reps)
                confirm("Let's make it \(reps) reps.")
            } else {
                confirm(tone == .hype ? "Same weight. You've got this." : "Same weight, then.")
            }
            return true
        }
        guard let effort = WorkoutCoaching.effortAnswer(text) else { return false }
        lastAdvice = nil
        switch effort {
        case .easy:
            if weight > 0, !ExerciseKnowledge.isTimed(exercise.name) {
                let next = weight + (weight < 20 ? 2.5 : 5)
                appModel.setWorkoutExerciseWeight(exerciseIndex: advice.exercise, weight: next)
                confirm("Then let's go up. \(WeightLoad.number(next)) pounds next set.")
            } else {
                confirm("Good. Slow the lowering down to make it count.")
            }
        case .hard:
            if let ends = restEndsAt {
                setRest(endsAt: ends.addingTimeInterval(30))
                confirm("Take an extra thirty, then.")
            } else {
                confirm("Noted. Take your time between sets.")
            }
        case .right:
            confirm(["Good. Same again.", "That's the spot.", "Perfect, keep it there."].randomElement()!)
        }
        return true
    }

    // MARK: - "Stop telling me that" / "that's helpful"

    /// Feedback on what Coach just said, remembered for good: it shows in
    /// your memory (where you can remove it) and every coach reads it.
    private func handleTuning(_ text: String) -> Bool {
        guard let tuning = WorkoutCoaching.tuning(in: text) else { return false }
        let recent = lastAdvice.flatMap { Date().timeIntervalSince($0.at) < 90 ? $0 : nil }
        if let advice = recent {
            if tuning == .stop {
                advisor.muted.insert(advice.kind)
                advisor.liked.remove(advice.kind)
            } else {
                advisor.liked.insert(advice.kind)
                advisor.muted.remove(advice.kind)
            }
            appModel.rememberFromUser(
                factId: WorkoutCoaching.tuningFactId(tuning, advice.kind), category: "preference",
                content: WorkoutCoaching.tuningFactContent(tuning, advice.kind, example: advice.text))
            lastAdvice = nil
        } else {
            // Something else Coach said: remember the line itself.
            let said = lastCoachLine.isEmpty ? voice.spokenText : lastCoachLine
            guard !said.isEmpty else { return false }
            let id = "coach-tune-line-\(abs(said.lowercased().hashValue) % 1_000_000)"
            appModel.rememberFromUser(
                factId: id, category: "preference",
                content: tuning == .stop
                    ? "Doesn't want to hear things like: \"\(said.prefix(120))\". Say it differently or not at all."
                    : "Found this helpful, more like it: \"\(said.prefix(120))\".")
        }
        voice.stop()
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        if live.isActive {
            live.note(tuning == .stop
                      ? "The user asked you to stop saying what you just said. Don't say it or anything like it again."
                      : "The user found what you just said helpful. Do more of that.")
        }
        confirm(tuning == .stop ? "Got it. I'll stop." : "Good to know. I'll keep that coming.")
        return true
    }

    // MARK: - "I can't do this set"

    /// "I can't", "too heavy", "my shoulder hurts": Coach asks what's wrong
    /// if you didn't say, then adapts — lighter, a swap, or done for today.
    /// `answerOnly`: only an answer to "too heavy, or does something hurt?"
    /// is taken (this runs early, before edits); otherwise a fresh "I can't".
    private func handleCantDo(_ text: String, answerOnly: Bool) -> Bool {
        guard let index = currentExerciseIndex, let exercise = currentExercise else { return false }
        let asked = cantDoAskedFor.flatMap { $0.exercise == index && Date().timeIntervalSince($0.at) < 30 ? $0 : nil }
        if asked != nil, let reason = WorkoutCoaching.cantDoReason(text) {
            cantDoAskedFor = nil
            adapt(exercise: index, for: reason)
            return true
        }
        guard !answerOnly else { return false }
        let pain = WorkoutCoaching.saysPain(text) && text.split(separator: " ").count <= 14
        guard WorkoutCoaching.saysCantDo(text) || pain else { return false }
        // Whatever was about to start (a hold's countdown) waits.
        if holdEndsAt != nil { finishHold(early: true) }
        cancelHold()
        if repCount > 0 { finishCount() }
        let reason = pain ? WorkoutCoaching.cantDoReason(text) ?? .hurts("") : WorkoutCoaching.cantDoReason(text)
        if let reason {
            adapt(exercise: index, for: reason)
        } else {
            cantDoAskedFor = (index, Date())
            askedAt = Date()
            questionAskedAt = Date()
            confirm("That's okay. Is it too heavy, does something hurt, or are you done with \(Self.short(exercise.name)) for today?")
        }
        return true
    }

    private func adapt(exercise index: Int, for reason: WorkoutCoaching.CantDoReason) {
        guard let workout = appModel.activeWorkout, workout.exercises.indices.contains(index) else { return }
        let exercise = workout.exercises[index]
        let name = Self.short(exercise.name)
        switch reason {
        case .tooHeavy:
            let weight = appModel.workingWeight(for: exercise)
            if weight > 0, !ExerciseKnowledge.isTimed(exercise.name) {
                let next = WorkoutCoaching.lighter(weight)
                appModel.setWorkoutExerciseWeight(exerciseIndex: index, weight: next)
                appModel.rememberFromUser(
                    factId: "coach-heavy-\(Self.slug(exercise.name))", category: "exercise_response",
                    content: "\(exercise.name) at \(WeightLoad.number(weight)) lb was too heavy on \(Self.today); dropped to \(WeightLoad.number(next)) lb.")
                confirm("Let's drop it to \(WeightLoad.number(next)). Catch your breath, and go when you're ready.")
            } else {
                let reps = max(ExerciseKnowledge.isTimed(exercise.name) ? 10 : 1, Int((Double(exercise.targetReps) * 0.7).rounded()))
                appModel.setWorkoutTargets(index, sets: nil, reps: reps)
                let unit = ExerciseKnowledge.isTimed(exercise.name) ? "seconds" : "reps"
                confirm("Let's make it \(reps) \(unit). Catch your breath, and go when you're ready.")
            }
        case .hurts(let part):
            let what = part.isEmpty ? "something" : "your \(part)"
            appModel.rememberFromUser(
                factId: "coach-hurt-\(Self.slug(part.isEmpty ? exercise.name : part))", category: "safety_note",
                content: "Said \(part.isEmpty ? "something hurt" : "their \(part) hurt") during \(exercise.name) on \(Self.today). Go easy on it and check in before loading it.")
            if live.isActive { live.note("The user just said \(what) hurts during \(exercise.name). Stop that lift; don't push through pain.") }
            cancelRest()
            confirm("Stop there. Never push through pain. I'll remember \(what) is bothering you.")
            // The swap offer after the safety line, not over it.
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                for _ in 0..<40 where voice.isSpeaking { try? await Task.sleep(nanoseconds: 250_000_000) }
                guard currentExerciseIndex == index else { return }
                offerSwaps(for: index)
            }
        case .tired:
            let done = exercise.completedSetCount
            if done > 0 {
                appModel.setWorkoutTargets(index, sets: done, reps: nil)
            } else {
                appModel.skipWorkoutExercise(index)
            }
            cancelRest()
            confirm("No problem. That's enough \(name) for today.")
        }
    }

    private static var today: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private static func slug(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
    }

    // MARK: - Warm-up and cooldown

    /// "Skip", "next", "done" move through a routine; "stop" ends it.
    /// "Yes"/"no" answers the cooldown offer.
    private func handleGuidedCommand(_ text: String) -> Bool {
        if let offer = cooldownOffer {
            // Open for a minute after it's asked (the recap before it can run long).
            guard let asked = cooldownOfferedAt, Date().timeIntervalSince(asked) < 60 else {
                cooldownOffer = nil
                return false
            }
            let t = text.lowercased()
            guard !t.contains("don't know"), !t.contains("dont know"),
                  let yes = Self.yesOrNo(text) ?? (t.range(of: #"\b(all of them|all four|all three|let's do (it|them)|let's stretch|okay|ok)\b"#, options: .regularExpression) != nil ? true : nil)
            else { return false }
            cooldownOffer = nil
            if yes {
                startGuided(.cooldown, moves: offer)
            } else {
                confirm(tone == .hype ? "Good work today. See you next time!" : "Good work today.")
                endConversationAfterSpeaking()
            }
            return true
        }
        guard guided != nil else { return false }
        let t = text.lowercased()
        func says(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        guard t.split(separator: " ").count <= 6 else { return false }
        // "Skip" in a warm-up skips the warm-up (that's what Coach told you
        // to say); in a cooldown it moves to the next stretch.
        if says(#"\b(stop|skip (the )?(warm ?up|cooldown|stretch(es|ing)?)|i'm good|i'm warm|already warm|that's enough|end it|let's lift|start the workout)\b"#)
            || (guided?.kind == .warmup && says(#"^\W*(okay |ok )?skip( it)?\W*$"#)) {
            finishGuided(skipped: true)
            return true
        }
        if says(#"\b(next|skip|done|go on|move on)\b"#) {
            advanceGuided()
            return true
        }
        return false
    }

    private func startGuided(_ kind: GuidedRoutine.Kind, moves: [WorkoutCoaching.Move], intro: String? = nil) {
        guard !moves.isEmpty else { return }
        cancelRest()
        guided = GuidedRoutine(kind: kind, moves: moves, index: 0, side: 0, endsAt: .distantFuture)
        runGuidedStep(intro: intro)
    }

    /// Says the move, waits for Coach to finish, then times it — each side
    /// in turn — and moves on by itself.
    private func runGuidedStep(intro: String? = nil) {
        guard var routine = guided else { return }
        let move = routine.move
        let sideWord = move.eachSide ? (routine.side == 0 ? " First side." : " Other side.") : ""
        let line: String
        if routine.side == 1 {
            line = "Switch sides."
        } else {
            let lead = routine.index == 0 ? "" : routine.index == routine.moves.count - 1 ? "Last one. " : "Next, "
            line = (intro.map { $0 + " " } ?? "") + lead + WorkoutCoaching.spoken(move) + " " + move.cue + sideWord
        }
        routine.endsAt = .distantFuture
        guided = routine
        showGuided(move, kind: routine.kind)
        confirm(line)
        guidedTask?.cancel()
        guidedTask = Task {
            // Let the line finish before the clock starts.
            try? await Task.sleep(nanoseconds: 400_000_000)
            for _ in 0..<100 where voice.isSpeaking { try? await Task.sleep(nanoseconds: 200_000_000) }
            guard !Task.isCancelled, var current = guided, current.index == routine.index, current.side == routine.side else { return }
            let ends = Date().addingTimeInterval(TimeInterval(move.seconds))
            current.endsAt = ends
            guided = current
            AudioHub.shared.play(cue: .tick)
            var saidHalf = false
            while !Task.isCancelled, guided?.endsAt == ends {
                let left = Int(ends.timeIntervalSinceNow.rounded(.up))
                if left <= 0 { break }
                if left <= 3 {
                    AudioHub.shared.play(cue: .tick)
                } else if !saidHalf, move.seconds >= 30, left == move.seconds / 2, speaksReplies, tips != .quiet, !voice.isSpeaking {
                    saidHalf = true
                    voice.speak(["Breathe into it.", "Long exhale.", "Relax into it.", "Let your shoulders drop."].randomElement()!,
                                messageId: "local-\(UUID().uuidString)")
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, guided?.endsAt == ends else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            advanceGuided()
        }
    }

    private func advanceGuided() {
        guard var routine = guided else { return }
        guidedTask?.cancel()
        if routine.move.eachSide, routine.side == 0 {
            routine.side = 1
        } else if routine.index + 1 < routine.moves.count {
            routine.index += 1
            routine.side = 0
        } else {
            finishGuided(skipped: false)
            return
        }
        guided = routine
        runGuidedStep()
    }

    /// The body does the move while it's timed: a stretch is eased into and
    /// held, a warm-up shown as reps. Nothing for a move it doesn't know.
    private func showGuided(_ move: WorkoutCoaching.Move, kind: GuidedRoutine.Kind) {
        guard lessonPlan == nil else { return }
        guard let motion = ExerciseMotion.match(move.name) else {
            lessonCue = nil
            return
        }
        let moving = kind == .warmup || motion.spec?.tempo == .wave
        lessonCue = LessonCue(motion: motion, body: moving ? .reps : .hold(1), from: 0, startedAt: CACurrentMediaTime())
    }

    private func finishGuided(skipped: Bool) {
        guard let routine = guided else { return }
        guidedTask?.cancel()
        guidedTask = nil
        guided = nil
        if lessonPlan == nil { lessonCue = nil }
        switch routine.kind {
        case .warmup:
            warmupPending = false
            if let first = currentExerciseIndex {
                if !skipped { AudioHub.shared.play(cue: .target) }
                introduce(exercise: first, first: true, warmedUp: true)
            }
        case .cooldown:
            AudioHub.shared.play(cue: .target)
            confirm(skipped ? "Okay. Good work today." : (tone == .hype ? "That's the cooldown. You'll thank yourself tomorrow!" : "That's the cooldown. Good work today."))
            endConversationAfterSpeaking()
        }
    }

    /// The workout and its cooldown are over: let the last line finish,
    /// then the mic goes off (unless something new started meanwhile).
    private func endConversationAfterSpeaking() {
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            for _ in 0..<60 where voice.isSpeaking { try? await Task.sleep(nanoseconds: 250_000_000) }
            if guided == nil, cooldownOffer == nil, appModel.activeWorkout == nil, conversationActive { endConversation() }
        }
    }

    /// After the workout: the one stretch that matters most — "if you're in
    /// a rush, do this one" — then an offer to do the rest together.
    private func offerCooldown() -> String? {
        let work = workOrder.map { ($0, workDone[$0] ?? 0) }
        let moves = WorkoutCoaching.cooldown(for: work)
        guard let top = moves.first else { return nil }
        cooldownOffer = moves
        cooldownOfferedAt = Date()
        askedAt = Date()
        questionAskedAt = Date()
        let rest = moves.count > 1 ? " Want to do all \(moves.count) stretches with me? It's about \(max(2, moves.reduce(0) { $0 + $1.seconds * ($1.eachSide ? 2 : 1) } / 60)) minutes." : " Want to do it with me now?"
        return "If you're in a rush, the one thing to do is a \(top.name.lowercased()), \(top.seconds) seconds\(top.eachSide ? " each side" : "")." + rest
    }

    /// Live voice in a workout: the coach's mic is open while you rest and
    /// closed during a set, so a count ("two" heard as "to") is never taken
    /// as a question. "MYO, …" mid-set still reaches it (the phone passes
    /// it on). Outside a workout it's always open.
    /// While counting it's closed until your reps stop (SetCount's
    /// `repsStoppedAfter`); then it reopens so talking right after racking
    /// is heard, while the set stays open in case of one more rep (#46).
    private func updateLiveUplink() {
        guard live.isActive else { return }
        let inSet = appModel.activeWorkout != nil && currentExerciseIndex != nil && restEndsAt == nil
        let counting = setCount != nil && !liveEarsReopened
        live.setUplinkMuted((inSet && setCount == nil) || counting || holdEndsAt != nil)
        live.quietForCount = counting
    }

    // MARK: - Timed holds (planks, carries)

    /// "Go", "start", "ready" begin a hold; "done", "stop" end it early.
    /// Only for an exercise done for time.
    private func handleHoldCommand(_ text: String) -> Bool {
        guard let exercise = currentExercise, ExerciseKnowledge.isTimed(exercise.name) else { return false }
        let t = text.lowercased()
        // "Add a run now", "let's go for a run": an activity, not this timer.
        if holdEndsAt == nil, WorkoutEdit.namesActivity(t) { return false }
        func says(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        if holdEndsAt != nil {
            // A cardio block runs for minutes while you chat: only a clear
            // "done" ends it, not "I can't hear the music".
            if ExerciseKnowledge.isCardio(exercise.name) {
                guard t.split(separator: " ").count <= 6,
                      says(#"\b(done|finished|stop the timer|stop|that's it|that's all)\b"#) else { return false }
            } else {
                guard says(#"\b(done|stop|finished|that's it|that's all|enough|can't|cannot|i'm out|im out)\b"#) else { return false }
            }
            finishHold(early: true)
            return true
        }
        guard says(#"^\W*(okay |ok |alright )?(go|start|ready|begin|now|let's go|lets go|starting|start it|start the (clock|timer)|i'm ready|im ready)( now)?\W*$"#) else { return false }
        startHold()
        return true
    }

    private func startHold() {
        guard holdEndsAt == nil, let exercise = currentExercise, ExerciseKnowledge.isTimed(exercise.name) else { return }
        holdCountdownTask?.cancel()
        holdCountdownTask = nil
        if restEndsAt != nil { cancelRest() }
        let seconds = ExerciseKnowledge.seconds(exercise.name, target: exercise.targetReps)
        let cardio = ExerciseKnowledge.isCardio(exercise.name)
        let start = Date()
        let ends = start.addingTimeInterval(TimeInterval(seconds))
        holdStartedAt = start
        holdEndsAt = ends
        appModel.noteTimedBlock(.init(cardio: cardio, startedAt: start, plannedSec: seconds))
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        AudioHub.shared.play(cue: .tick)
        if let interval = ExerciseKnowledge.interval(exercise.name) {
            // Rounds run back to back: said once, then only the ticks.
            if exercise.completedSetCount == 0, speaksReplies, tips != .quiet {
                voice.speak("Go. \(interval.work) on, \(interval.rest) off, \(exercise.targetSets) rounds.",
                            messageId: "local-\(UUID().uuidString)")
            }
        } else if speaksReplies, tips != .quiet {
            let line = cardio ? "Go. \(ExerciseKnowledge.spokenDuration(seconds: seconds)). Say done when you're finished."
                : "Go. \(seconds) seconds."
            voice.speak(line, messageId: "local-\(UUID().uuidString)")
        }
        holdTask?.cancel()
        holdTask = Task {
            var saidHalfway = false
            while !Task.isCancelled, holdEndsAt == ends {
                let left = Int(ends.timeIntervalSinceNow.rounded(.up))
                if left <= 0 {
                    finishHold(early: false)
                    return
                }
                if left <= 5 {
                    // The last five, as ticks you can hear without looking.
                    AudioHub.shared.play(cue: .tick)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } else if !saidHalfway, seconds >= 30, left == seconds / 2, tips == .full, speaksReplies, !voice.isSpeaking {
                    saidHalfway = true
                    voice.speak(cardio ? "Halfway. Keep it steady." : "Halfway. Breathe.", messageId: "local-\(UUID().uuidString)")
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// The hold's over, on time or early: the set is logged with the seconds
    /// held, then rest.
    private func finishHold(early: Bool) {
        guard let started = holdStartedAt, let index = currentExerciseIndex, let exercise = currentExercise else {
            cancelHold()
            return
        }
        let target = ExerciseKnowledge.seconds(exercise.name, target: exercise.targetReps)
        let held = early ? max(1, min(target, Int(Date().timeIntervalSince(started).rounded()))) : target
        cancelHold()
        // Logged in seconds, holds and cardio alike (the server's durationSec).
        guard let set = appModel.completeNextSet(exerciseIndex: index, reps: held) else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        AudioHub.shared.play(cue: .target)
        let head: String
        if ExerciseKnowledge.isCardio(exercise.name) {
            head = "\(exercise.name) done, \(ExerciseKnowledge.spokenDuration(seconds: held)) logged."
        } else {
            head = held < target ? "Set \(set): \(held) seconds." : "Set \(set) done."
        }
        // Between interval rounds there are ten seconds, not time for a
        // sentence: the rest starts and the clock does the talking.
        if ExerciseKnowledge.interval(exercise.name) != nil, set < exercise.targetSets {
            _ = restLine(afterSetOn: index)
            return
        }
        let line = afterSet(head, exerciseIndex: index)
        markRestartHandled()
        voiceInput.stop()
        confirm(line)
    }

    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        holdEndsAt = nil
        holdStartedAt = nil
        holdCountdownTask?.cancel()
        holdCountdownTask = nil
        appModel.noteTimedBlock(nil)
    }

    /// A hold starts by itself: once Coach has finished talking, a few
    /// seconds to get in position ("three, two, one"), then the clock. Saying
    /// "go" starts it sooner; resting or moving on cancels it.
    private func autoStartHold(lead: String? = nil) {
        guard let index = currentExerciseIndex, let exercise = currentExercise,
              ExerciseKnowledge.isTimed(exercise.name), holdEndsAt == nil, restEndsAt == nil,
              exercise.completedSetCount < exercise.targetSets else { return }
        holdCountdownTask?.cancel()
        if let lead, conversationActive, speaksReplies, tips != .quiet {
            voice.speak(lead, messageId: "local-\(UUID().uuidString)")
        }
        holdCountdownTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            // Wait for whoever is talking: the phone's voice or the live
            // coach (it was only the phone's, so "Go" landed mid-sentence).
            for _ in 0..<150 where voice.isSpeaking || (live.isActive && live.state == .speaking) {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            // Time to get down into it.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            // Three ticks, not "three, two, one" spoken: each number was its
            // own line, fetched and played a second apart, so a slow one got
            // cut off by the next and each cut the live coach off too: a
            // jumble of false starts before "Go". Ticks are instant.
            for _ in 0..<3 {
                guard !Task.isCancelled, currentExerciseIndex == index, holdEndsAt == nil, restEndsAt == nil else { return }
                AudioHub.shared.play(cue: .tick)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled, currentExerciseIndex == index, holdEndsAt == nil, restEndsAt == nil else { return }
            startHold()
        }
    }

    // MARK: - Rest between sets


    /// Starts the rest if there's more work after this set, and returns the
    /// words for it. Nothing if the workout is done.
    /// `since`: when the set really ended (the last rep), so rest counts
    /// from there rather than from when the quiet stretch closed it.
    private func restLine(afterSetOn index: Int?, since: Date? = nil) -> String {
        guard let workout = appModel.activeWorkout, let index, workout.exercises.indices.contains(index) else { return "" }
        let exercise = workout.exercises[index]
        let moreOnThis = exercise.completedSetCount < exercise.targetSets
        let moreToCome = workout.exercises.indices.contains(index + 1)
        guard moreOnThis || moreToCome else { return "" }
        // Rest for what comes next: this lift's next set, or the next lift.
        let restFor = moreOnThis ? exercise.name : workout.exercises[index + 1].name
        // Between rounds of interval work the rest is the "off" on its
        // label (20 on / 10 off), not a lifting rest.
        if moreOnThis, let interval = ExerciseKnowledge.interval(exercise.name) {
            startRest(seconds: interval.rest, from: since ?? Date())
            return ""
        }
        let seconds = WorkoutCoaching.restSeconds(for: restFor, effort: moreOnThis ? lastEffort : nil)
        startRest(seconds: seconds, from: since ?? Date())
        return tips == .quiet ? "" : " Rest \(WorkoutCoaching.spokenDuration(seconds))."
    }

    private func startRest(seconds: Int, from start: Date = Date()) {
        let began = min(Date(), start)
        restStartedAt = began
        setRest(endsAt: began.addingTimeInterval(TimeInterval(seconds)))
    }

    /// Rests until `ends`: the countdown on screen and the lock screen, a
    /// heads-up ten seconds out, then "go" — or, for a hold, the hold
    /// starts by itself. Timed against the clock, so a rest that ran out
    /// while the app was in the background still ends on time.
    private func setRest(endsAt ends: Date) {
        restTask?.cancel()
        restEndsAt = ends
        // Rest mode: the card folds away so the clock is what you see.
        if workoutExpanded { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { workoutExpanded = false } }
        RestActivity.shared.show(endsAt: ends, next: restNextLabel)
        updateLiveUplink()
        restTask = Task {
            var warned = false
            while !Task.isCancelled, restEndsAt == ends {
                let left = ends.timeIntervalSinceNow
                if left <= 0 { break }
                if left <= 3.2, let exercise = currentExercise, ExerciseKnowledge.interval(exercise.name) != nil,
                   exercise.completedSetCount > 0 {
                    AudioHub.shared.play(cue: .tick)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                if !warned, left <= 10.5, left > 8, (currentExercise.map { ExerciseKnowledge.interval($0.name) == nil } ?? true), conversationActive, speaksReplies, tips == .full, !voice.isSpeaking {
                    warned = true
                    voice.speak("Ten seconds.", messageId: "local-\(UUID().uuidString)")
                }
                try? await Task.sleep(nanoseconds: UInt64(min(1, max(0.05, left)) * 1_000_000_000))
            }
            guard !Task.isCancelled, restEndsAt == ends else { return }
            restEndsAt = nil
            RestActivity.shared.end()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if let exercise = currentExercise, ExerciseKnowledge.interval(exercise.name) != nil, holdEndsAt == nil,
               exercise.completedSetCount > 0, exercise.completedSetCount < exercise.targetSets {
                // The next round starts on the clock, no "get in position".
                startHold()
            } else if let exercise = currentExercise, ExerciseKnowledge.isTimed(exercise.name), holdEndsAt == nil {
                autoStartHold(lead: tone == .hype ? "Hold time! Get in position." : "Get in position.")
            } else if conversationActive, speaksReplies, tips != .quiet {
                confirm(tone == .hype ? "Go!" : "Go.")
            }
        }
    }

    /// "Squat · set 2 of 3 · 135 lb" — what's after the rest.
    private var restNextLabel: String {
        guard let exercise = currentExercise else { return "" }
        let set = min(exercise.targetSets, exercise.completedSetCount + 1)
        let weight = appModel.workingWeight(for: exercise)
        let timed = ExerciseKnowledge.isTimed(exercise.name)
        var parts = [Self.short(exercise.name), "Set \(set) of \(exercise.targetSets)"]
        parts.append(timed ? "\(ExerciseKnowledge.seconds(exercise.name, target: exercise.targetReps)) s" : "\(exercise.targetReps) reps")
        if weight > 0 { parts.append("\(WeightLoad.number(weight)) lb") }
        return parts.joined(separator: " · ")
    }

    private func cancelRest() {
        restTask?.cancel()
        restTask = nil
        restEndsAt = nil
        RestActivity.shared.end()
        updateLiveUplink()
    }

    /// "Skip rest" / "go" / "ready" ends it; "thirty more" / "add a minute"
    /// extends it. Only while resting.
    private func handleRestCommand(_ text: String) -> Bool {
        guard restEndsAt != nil else { return false }
        let t = text.lowercased()
        // "Add 20 minutes on the bike", "let's go for a run": an activity, not the rest timer.
        if WorkoutEdit.namesActivity(t) { return false }
        func says(_ p: String) -> Bool { t.range(of: p, options: .regularExpression) != nil }
        // Only the bare command: "skip the squats" is an edit, not "skip rest".
        if says(#"^\W*(okay |ok |alright )?(skip|skip rest|skip the rest|go|ready|let's go|lets go|next set|i'm ready|im ready|ready to go)\W*$"#) {
            cancelRest()
            if let exercise = currentExercise, ExerciseKnowledge.isTimed(exercise.name) {
                autoStartHold(lead: "Get in position.")
            } else {
                confirm(tone == .hype ? "Go!" : "Go.")
            }
            return true
        }
        // "Give me two minutes" — the rest becomes that long, from now.
        if let length = WorkoutCoaching.restLength(in: text) {
            setRest(endsAt: Date().addingTimeInterval(TimeInterval(length)))
            confirm("\(WorkoutCoaching.spokenDuration(length).capitalizingFirst) it is.")
            return true
        }
        if let extra = WorkoutCoaching.restExtension(in: text) {
            setRest(endsAt: (restEndsAt ?? Date()).addingTimeInterval(TimeInterval(extra)))
            confirm(extra % 60 == 0 ? "\(WorkoutCoaching.spokenDuration(extra).capitalizingFirst) more." : "\(extra) more seconds.")
            return true
        }
        return false
    }

    /// Adds time to the rest running now — you asked, or the live coach
    /// did (its extend_rest tool; it says so itself). Nothing if not resting.
    private func extendRest(by extra: Int) {
        guard let current = restEndsAt else { return }
        // The same timer as any rest: lock screen, "ten seconds", then go.
        setRest(endsAt: current.addingTimeInterval(TimeInterval(extra)))
    }

    /// Tells the live voice coach the latest context, quietly. Waits for
    /// things to settle (a set logged starts a rest a beat later) and sends
    /// only the newest line, so a burst of changes is one note.
    private func pushContextNote(_ note: String?) {
        contextNoteTask?.cancel()
        guard live.isActive, let note else { return }
        contextNoteTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, live.isActive, note != lastContextNote else { return }
            lastContextNote = note
            live.note(note)
        }
    }

    /// A lift you called out: add, swap, skip, jump, new sets or reps, or
    /// finish. Says what changed in a few words.
    private func apply(_ edit: WorkoutEdit) {
        guard let workout = appModel.activeWorkout else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        switch edit {
        case .add(let name, let sets, let reps, let weight, let now):
            let s = sets ?? 3, r = reps ?? 10
            guard let index = appModel.addWorkoutExercise(name: name, sets: s, reps: r, weight: weight ?? 0) else { return }
            if now {
                appModel.focusExercise(index)
                confirm("Added \(name). Let's do it now.")
            } else {
                confirm("Added \(name), \(s) sets of \(r).")
            }
        case .addCardio(let name, let minutes, let now):
            guard let index = appModel.addCardioBlock(name: name, minutes: minutes) else { return }
            let length = ExerciseKnowledge.spokenDuration(seconds: minutes * 60)
            let lowered = name.prefix(1) + name.dropFirst().lowercased()
            if now || currentExerciseIndex == index {
                appModel.focusExercise(index)
                confirm("\(lowered), \(length). Let's do it now.")
            } else {
                confirm("Got it: \(lowered), \(length), added at the end.")
            }
        case .swap(let index, let name):
            let old = workout.exercises[index].name
            let wasCurrent = index == currentExerciseIndex
            let swapped = appModel.swapWorkoutExercise(index, to: name, weight: 0)
            if swapped != index, wasCurrent {
                // Sets were done on the old lift; the new one is now current
                // and gets introduced (see onChange).
                resumeListening()
            } else if swapped == index, wasCurrent {
                introduce(exercise: index, first: false)
            } else {
                confirm("Swapped \(Self.short(old)) for \(name).")
            }
        case .swapForSomething(let index):
            offerSwaps(for: index)
        case .skip(let index):
            let name = workout.exercises[index].name
            appModel.skipWorkoutExercise(index)
            confirm("Skipping \(Self.short(name)) today.")
        case .jump(let index):
            // Changing the current lift introduces it (see onChange).
            appModel.focusExercise(index)
            resumeListening()
        case .targets(let index, let sets, let reps, let eachSide):
            appModel.setWorkoutTargets(index, sets: sets, reps: reps)
            if eachSide { appModel.setEachSide(index, true) }
            if let updated = appModel.activeWorkout?.exercises[index] {
                let side = WorkoutVoice.isEachSide(updated) ? " each side" : ""
                confirm("\(Self.short(updated.name)): \(updated.targetSets) sets of \(updated.targetReps)\(side).")
            }
        case .finish where !appModel.activeWorkoutHasProgress:
            // Nothing logged: ending would record an empty workout.
            confirm("You haven't logged a set yet. Tap the workout card to end it, or say set done as you go.")
        case .finish:
            confirm(tone == .hype ? "Let's wrap it up!" : "Wrapping up.")
            Task { await appModel.finishActiveWorkout() }
        }
    }

    /// "Yeah", "keep them" → true; "no", "just today" → false.
    private static func yesOrNo(_ text: String) -> Bool? {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        guard t.split(separator: " ").count <= 8 else { return nil }
        if t.range(of: #"\b(no|nope|nah|just today|don't|do not|not now|skip it|forget it)\b"#, options: .regularExpression) != nil {
            return false
        }
        if t.range(of: #"\b(yes|yeah|yep|sure|keep|save|definitely|of course|do it|sounds good)\b"#, options: .regularExpression) != nil {
            return true
        }
        return nil
    }

    /// A short spoken acknowledgement, then straight back to listening.
    private func confirm(_ line: String) {
        lastCoachLine = line
        // Always on screen too, so a typed "set 2 done" visibly lands.
        show(notice: line)
        if typedTurn, !conversationActive {
            // Typed with the mic off: answer on screen, don't talk.
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            return
        }
        markRestartHandled()
        if tips == .quiet {
            // Quiet: a buzz says it was heard.
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            resumeListening()
        } else if speaksReplies {
            voice.speak(line, messageId: "local-\(UUID().uuidString)")
        } else {
            resumeListening()
        }
    }

    private static func short(_ name: String) -> String {
        name.replacingOccurrences(of: "Barbell ", with: "").replacingOccurrences(of: "Dumbbell ", with: "")
    }

    /// Mid-workout, asking for it opens the live card; otherwise today's plan.
    private func askedForWorkoutCard() {
        if appModel.activeWorkout != nil {
            workoutExpanded = true
        } else {
            // The progress card would sit in front of it.
            appModel.dismissTrainingRecap()
            showTodayCard = true
        }
    }

    /// The plan card drops down into the minimized live bar; the coach keeps
    /// its place and can keep talking.
    #if DEBUG
    /// Simulator captures for the App Store set (taps can't be scripted):
    /// with the preview session,
    ///   MYO_START_DAY=Wed   presses Start on that day's session, so the
    ///                       mic opens hands-free as it does from the button
    ///   MYO_SCREEN=sound    then opens the speaker button's Sound sheet
    ///                       (after MYO_SCREEN_AFTER seconds, default 2.5)
    ///   MYO_SCREEN=memory|history  opens You on that screen
    private func startScreenshotFixture() {
        let env = ProcessInfo.processInfo.environment
        guard appModel.isPreviewSession else { return }
        if env["MYO_SCREEN"] == "memory" || env["MYO_SCREEN"] == "history" {
            appModel.showProfile = true
        }
        guard let day = env["MYO_START_DAY"], appModel.activeWorkout == nil else { return }
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            beginWorkout(dayKey: day, micAsked: true)
            guard env["MYO_SCREEN"] == "sound" else { return }
            // MYO_SCREEN_AFTER=70: wait that many seconds (past the warm-up).
            let wait = env["MYO_SCREEN_AFTER"].flatMap(Double.init) ?? 2.5
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            showSound = true
        }
    }
    #endif

    /// `dayKey`: a different day's session to do today (skipping a rest
    /// day); nil for today's own.
    private func beginWorkout(dayKey: String? = nil, micAsked: Bool = false) {
        // The first session is on offer any day: no rest-day question, it
        // just pulls the next planned day forward.
        if dayKey == nil, appModel.isNewToTraining, appModel.isRestDay, let next = appModel.nextPlannedDay {
            beginWorkout(dayKey: next.dayKey, micAsked: micAsked)
            return
        }
        welcomeCard = nil
        // A rest day asks first.
        if dayKey == nil, appModel.isRestDay, !appModel.activeWorkoutHasProgress {
            askSkipRestDay(spoken: false)
            return
        }
        // Say why MYO wants the mic before iOS asks — here, not mid-set.
        if !micAsked, !micExplained, VoiceInputEngine.permissionsUndetermined {
            pendingStartDayKey = dayKey
            askingMicPermission = true
            return
        }
        textReply = nil
        Task {
            restartingWorkout = true
            defer { restartingWorkout = false }
            if appModel.activeWorkout != nil {
                if appModel.activeWorkoutHasProgress {
                    // An old session with sets in it is logged, not lost.
                    if appModel.activeWorkoutIsLeftover { await appModel.finishActiveWorkout() }
                } else {
                    // Nothing logged yet: start fresh, so it's always the
                    // latest plan (a session started before a plan change
                    // would be stale).
                    await appModel.discardActiveWorkout()
                }
                // Couldn't clear it (offline, busy): don't pretend we started.
                if appModel.activeWorkout != nil, appModel.activeWorkoutIsLeftover || !appModel.activeWorkoutHasProgress {
                    return
                }
            }
            if appModel.activeWorkout == nil {
                if let dayKey { await appModel.startWorkout(dayKey: dayKey) } else { await appModel.startTodaysWorkout() }
            }
            // A leftover finished on the way in isn't this workout's ending.
            _ = appModel.consumeRecap()
            appModel.skipEffortQuestion()
            appModel.dismissTrainingRecap()
            guard appModel.activeWorkout != nil else { return }
            askingSkipRestDay = false
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            workoutExpanded = false
            showTodayCard = false
            // Hands-free from here: the mic stays on so you can count out
            // loud, and Coach walks you into the first lift. Without the
            // mic, Coach still walks you in; you tap Set done.
            if live.isRunning, voice.redirect == nil {
                // Live was a plain conversation: the phone's own ears (for
                // counting) couldn't open beside it, and the failure ended
                // everything — warm-up included. Reconnect in workout mode.
                conversationActive = false
                restartLive()
            } else if !conversationActive, VoiceInputEngine.permissionsGranted {
                conversationActive = true
                silentRestarts = []
                director.rest()
            }
            resetCoachingForWorkout()
            // Everything predictable for today, made ready on the phone now,
            // so it's instant and survives losing signal.
            voice.prepare(todaysScript())
            // Today's lift names, so "inverted row" isn't heard as "inverted rope".
            VoiceInputEngine.extraWords = appModel.activeWorkout?.exercises.map(\.name) ?? []
            if let first = currentExerciseIndex { introduce(exercise: first, first: true) }
            offerVoiceIsolation()
        }
    }

    /// A plan change went through: say what to do next.
    private func planChangeAccepted() {
        guard appModel.activeWorkout == nil || !appModel.activeWorkoutHasProgress else { return }
        // A session started before this change is stale: clear it so Start
        // (and "let's go") loads the new plan.
        if appModel.activeWorkout != nil {
            Task {
                restartingWorkout = true
                await appModel.discardActiveWorkout()
                restartingWorkout = false
            }
        }
        let line = appModel.isRestDay
            ? "Done. Today's still a rest day."
            : "Done. Your workout's ready. Tap Start, or say let's go."
        if conversationActive, speaksReplies {
            markRestartHandled()
            voice.speak(line, messageId: "local-\(UUID().uuidString)")
        }
        show(notice: appModel.isRestDay ? "Today's still a rest day." : "Your workout's ready. Tap Start.")
    }

    /// Puts a note under the coach for a few seconds.
    private func show(notice text: String) {
        notice = text
        Task {
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            if notice == text { notice = nil }
        }
    }

    private func exerciseChanged(from previous: Int?, to next: Int?) {
        // An offer was for the old lift.
        if let choice = swapChoice, choice.index != next { swapChoice = nil }
        // The last set of the last lift: the workout's done. It used to just
        // sit there — never logged, so every session was "your first", the
        // next one was cut to a starter, and there was no recap or cooldown.
        if let previous, next == nil, let workout = appModel.activeWorkout, appModel.activeWorkoutHasProgress,
           workout.exercises.allSatisfy(\.exerciseDone) {
            finishAfterLastSet(closing: previous)
            return
        }
        guard previous != nil, let next, appModel.activeWorkout != nil else { return }
        // A hold on the old lift can't log onto the new one.
        cancelHold()
        // Let "set three done" finish first — and a count still going.
        Task {
            for _ in 0..<60 where voice.isSpeaking || repCount > 0 || setCount != nil {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard currentExerciseIndex == next else { return }
            introduce(exercise: next, first: false, closing: previous)
        }
    }

    // MARK: - Pause

    /// The workout is on hold: no clocks, no mic, no coach — until Resume.
    @State private var paused = false
    /// The rest that was running, so Resume picks it up where it was.
    @State private var pausedRestLeft: TimeInterval?

    private func pauseWorkout() {
        guard appModel.activeWorkout != nil, !paused else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        pausedRestLeft = restEndsAt.map { max(0, $0.timeIntervalSinceNow) }
        if repCount > 0 { finishCount() }
        cancelRest()
        cancelHold()
        guidedTask?.cancel()
        let wasTalking = conversationActive || live.isActive
        voice.stop()
        if wasTalking { endConversation() }
        paused = true
        AudioHub.log("workout paused")
    }

    private func resumeWorkout() {
        guard paused else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        paused = false
        let restLeft = pausedRestLeft
        pausedRestLeft = nil
        AudioHub.log("workout resumed")
        if LiveVoiceSession.enabled { startLive() } else if VoiceInputEngine.permissionsGranted {
            conversationActive = true
            silentRestarts = []
            voiceInput.toggle()
        }
        if let restLeft, restLeft > 3 {
            setRest(endsAt: Date().addingTimeInterval(restLeft))
            confirm("Back at it. \(WorkoutCoaching.spokenDuration(Int(restLeft.rounded()))) of rest left.")
        } else {
            confirm(tone == .hype ? "Back at it! Let's go." : "Back at it.")
            if let exercise = currentExercise, ExerciseKnowledge.isTimed(exercise.name) { autoStartHold() }
        }
    }

    /// "Pause the workout", "hold on, pause".
    private static func asksToPause(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.split(separator: " ").count <= 8
            && t.range(of: #"\b(pause( the| my)?( workout| session| it)?|hold on,? pause|take a break)\b"#, options: .regularExpression) != nil
            && t.range(of: #"\b(don't|do not|not)\b"#, options: .regularExpression) == nil
    }

    /// The close-out of the last lift, said just before the workout's finish.
    @State private var lastCloseOut: String?

    private func finishAfterLastSet(closing index: Int) {
        guard let workout = appModel.activeWorkout, workout.exercises.indices.contains(index) else { return }
        let done = workout.exercises[index]
        cancelRest()
        cancelHold()
        lastCloseOut = WorkoutCoaching.closeOut(exerciseName: done.name, short: Self.short(done.name).lowercased(),
                                                hype: tone == .hype)
        AudioHub.log("last set done: finishing the workout")
        Task {
            // Let "Set 2 done" finish first, and a count still going.
            for _ in 0..<40 where voice.isSpeaking || repCount > 0 || setCount != nil {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard appModel.activeWorkout?.sessionId == workout.sessionId else { return }
            await appModel.finishActiveWorkout()
        }
    }

    /// The workout ended. Coach says what you did and what's next (the
    /// recap), then asks about keeping changes if there were any — else the
    /// mic goes off and "How did that feel?" is on screen.
    private func workoutEnded() {
        paused = false
        pausedRestLeft = nil
        endLesson()
        cancelRest()
        cancelHold()
        if live.isActive { live.setUplinkMuted(false) }
        swapChoice = nil
        let recap = appModel.consumeRecap()
        let opener = Self.finishLine(hype: tone == .hype, first: recap?.firstWorkout == true)
        // Make it feel like a finish: the body cheers, a chime, a buzz.
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        director.rest()
        director.perform(.celebrate)
        try? AudioHub.shared.start()
        AudioHub.shared.play(cue: .fanfare)
        let headline = Self.progressHeadline(appModel.lastTrainingRecap, spoken: recap?.lines ?? [])
        let said = ((lastCloseOut.map { [$0] } ?? []) + [opener] + (recap?.lines ?? []) + (headline.map { [$0] } ?? []))
            .joined(separator: " ")
        lastCloseOut = nil
        if recap != nil { show(notice: recap?.lines.first ?? opener) }
        if !appModel.pendingSessionChanges.isEmpty, conversationActive {
            // Ask out loud too; "yes" / "just today" answers it.
            let line = said + " You changed a few things today. Want to keep them for next time?"
            askedAt = Date()
            if speaksReplies, tips != .quiet {
                voice.speak(line, messageId: "local-\(UUID().uuidString)")
            } else {
                resumeListening()
            }
        } else if conversationActive, let cooldown = offerCooldown() {
            // The cooldown, most important stretch first; "yes" walks you
            // through the rest. How it felt is on screen after.
            if speaksReplies, tips != .quiet {
                markRestartHandled()
                voice.speak(said + " " + cooldown, messageId: "local-\(UUID().uuidString)")
            } else {
                show(notice: cooldown)
                resumeListening()
            }
        } else {
            endConversation()
            // Said with the mic off: the answer to "how did that feel?" is a tap.
            if recap != nil, speaksReplies, tips != .quiet {
                voice.speak(said + " How did that feel?", messageId: "local-\(UUID().uuidString)")
            }
        }
    }

    /// One thing from the progress recap, said at the end: a weight that goes
    /// up next time, else a record the spoken recap didn't already name.
    private static func progressHeadline(_ progress: TrainingRecapModel?, spoken lines: [String]) -> String? {
        guard let progress else { return nil }
        if let up = progress.nextWeights.first(where: { $0.toLb > $0.fromLb }) {
            return "Up \(WeightLoad.number(up.toLb - up.fromLb)) on \(short(up.exerciseName)) next time."
        }
        if let record = progress.records.first, !lines.contains(where: { $0.contains("New best") }) {
            return "New best on \(short(record.exerciseName))."
        }
        return nil
    }

    /// The first thing said when a workout ends: a proper finish.
    private static func finishLine(hype: Bool, first: Bool) -> String {
        if first {
            return hype
                ? "That's your first MYO workout, done! The first one's the hardest, and you nailed it."
                : "That's your first MYO workout done. The first one's the hardest. Well done."
        }
        return (hype
            ? ["That's a wrap! You crushed it.", "Done! That was a strong session.", "Workout complete! Huge effort today.",
               "And that's the workout! Proud of you."]
            : ["That's the workout. Well done.", "All done. Good, steady work today.", "Finished. That was solid work."])
            .randomElement()!
    }

    // MARK: - After the workout

    private func answerEffort(_ effort: WorkoutEffort) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await appModel.rateWorkout(effort) }
        switch effort {
        case .easy: confirm("Good to know. Your weights go up as you hit your reps.")
        case .aboutRight: confirm("That's the spot.")
        case .tooMuch: confirm("Thanks for telling me. If anything hurt, tell me and we'll adjust.")
        }
        offerRemindersIfNotAsked()
    }

    private func skipEffort() {
        appModel.skipEffortQuestion()
        offerRemindersIfNotAsked()
    }

    private func closeTrainingRecap() {
        withAnimation(MyoTheme.Motion.fade) { appModel.dismissTrainingRecap() }
    }

    /// Once a day, opening the app with a session missed this week and
    /// nothing trained yet: one short offer. On a rest day it's the
    /// rest-day question; otherwise a note, since today has its own session.
    private func offerMissedSessionOnce() {
        guard let offer = appModel.missedSessionOffer, missedOfferedOn != appModel.todayISO,
              appModel.activeWorkout == nil, !appModel.trainedToday, !appModel.isNewToTraining,
              !conversationActive, !live.isActive, !voice.isSpeaking, !cardOpen,
              !askingSkipRestDay, !askingMicPermission, welcomeCard == nil
        else { return }
        missedOfferedOn = appModel.todayISO
        if appModel.isRestDay {
            withAnimation(MyoTheme.Motion.fade) { askSkipRestDay(spoken: false) }
        } else {
            show(notice: "You missed \(offer.spokenName). It's on your Plan if you want it today.")
        }
    }

    /// Once, after a workout: "Want a nudge on training days?" — at the time
    /// you just trained.
    private func offerRemindersIfNotAsked() {
        guard !reminders.hasAsked, !reminders.enabled, !trainingDayNames.isEmpty else { return }
        // The time they named in onboarding, else when they just trained.
        reminderTime = reminders.hasChosenTime
            ? reminders.time
            : TrainingReminders.suggestedTime(startedAt: appModel.lastWorkoutStartedAt)
        showReminderSetup = true
    }

    private func acceptReminders() {
        showReminderSetup = false
        Task {
            if await reminders.enable(at: reminderTime) {
                show(notice: "I'll nudge you on training days at \(reminderTime.formatted(date: .omitted, time: .shortened)).")
            } else {
                show(notice: "Notifications are off for MYO. You can turn them on in Settings.")
            }
        }
    }

    private func declineReminders() {
        reminders.markAsked()
        showReminderSetup = false
        show(notice: "No reminders. You can turn them on in Your coach.")
    }

    /// "Mon, Wed and Fri" — the plan's training days, for the reminder card.
    private var trainingDayNames: String {
        let order = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let days = order.filter { key in
            appModel.currentWorkoutPlan?.days.contains { $0.dayKey == key && !$0.exercises.isEmpty } == true
        }
        guard days.count > 1 else { return days.first ?? "" }
        return days.dropLast().joined(separator: ", ") + " and " + days.last!
    }

    /// The coach's first words after onboarding — said once, out loud, and
    /// left on screen. Only while it's fresh: a reinstall months later
    /// doesn't replay "your first session is today".
    private func sayWelcomeIfNew() {
        guard let welcome = appModel.messages.last(where: { $0.role == .coach && $0.id.hasPrefix("welcome_") }),
              welcome.id != welcomeHeardId,
              Date().timeIntervalSince(welcome.timestamp) < 6 * 3600,
              appModel.activeWorkout == nil, !conversationActive, !live.isActive, !voice.isSpeaking
        else { return }
        welcomeHeardId = welcome.id
        // "Welcome, Sam." → greet by name on the card too.
        let name = welcome.content.range(of: #"^Welcome, ([^.]{1,40})\."#, options: .regularExpression)
            .map { String(welcome.content[$0].dropFirst("Welcome, ".count).dropLast()) }
        withAnimation(.easeOut(duration: 0.5)) { welcomeCard = .some(name) }
        if speaksReplies, tips != .quiet {
            voice.speak(welcome.speech, messageId: welcome.id)
        }
    }

    /// Why MYO wants the mic, said before iOS asks.
    private var micPermissionCard: some View {
        VStack(spacing: MyoTheme.Spacing.md) {
            VStack(spacing: 4) {
                Text("I count your reps by listening")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(MyoColor.Text.primary.color)
                    .multilineTextAlignment(.center)
                Text("Count out loud and I'll keep track. iOS will ask to use the microphone next.")
                    .font(.subheadline)
                    .foregroundStyle(MyoColor.Text.secondary.color)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: MyoTheme.Spacing.sm) {
                Button { answerMicPermission(false) } label: {
                    Text("Not now")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoColor.Text.secondary.color)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .contentShape(Capsule())
                        .myoGlass()
                }
                .buttonStyle(.plain)
                Button { answerMicPermission(true) } label: {
                    Text("Continue")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoTheme.Colors.ink)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .contentShape(Capsule())
                        .myoGlass(tint: MyoTheme.Colors.coachAmber.opacity(0.35))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(MyoTheme.Spacing.lg)
        .frame(maxWidth: .infinity)
        .myoCard()
    }

    private func answerMicPermission(_ ask: Bool) {
        guard askingMicPermission else { return }
        askingMicPermission = false
        micExplained = true
        let dayKey = pendingStartDayKey
        pendingStartDayKey = nil
        Task {
            if ask { _ = await voiceInput.requestPermissionsIfNeeded() }
            beginWorkout(dayKey: dayKey, micAsked: true)
        }
    }

    /// "Today's a rest day. Want to skip it?" — yes starts your next
    /// planned session today.
    private func askSkipRestDay(spoken: Bool) {
        askingSkipRestDay = true
        askedAt = Date()
        questionAskedAt = Date()
        if spoken, speaksReplies {
            let line: String
            if let offer = appModel.sessionOffer, offer.missed != nil {
                line = "Today's a rest day. You missed \(offer.spokenName). Want to do it today?"
            } else {
                let offer = appModel.sessionOffer.map { "do \($0.day.name) instead" } ?? "have me build you a workout"
                line = "Today's a rest day. Want to skip it and \(offer)?"
            }
            markRestartHandled()
            voice.speak(line, messageId: "local-\(UUID().uuidString)")
        }
    }

    private func answerSkipRestDay(_ yes: Bool) {
        guard askingSkipRestDay else { return }
        askingSkipRestDay = false
        if yes, let offer = appModel.sessionOffer {
            beginWorkout(dayKey: offer.day.dayKey)
        } else if yes {
            // Nothing in the plan to pull forward: have Coach build one —
            // answered the way you asked (typed stays typed).
            let spoken = !typedTurn
            if spoken { conversationActive = true }
            send("It's a rest day but I want to train today. Give me a sensible workout for today.", spoken: spoken)
        } else {
            confirm(tone == .hype ? "Rest up. Back at it tomorrow!" : "Rest up.")
        }
    }

    /// The answer to "skip your rest day?" — "skip it" means yes here.
    private static func skipRestDayAnswer(_ text: String) -> Bool? {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        guard t.split(separator: " ").count <= 10 else { return nil }
        if t.range(of: #"\b(skip it|skip|yes|yeah|yep|sure|let'?s (go|do it|train)|do it|train|i'?m (good|fresh|ready))\b"#,
                   options: .regularExpression) != nil,
           t.range(of: #"\b(don't|do not|no skip)\b"#, options: .regularExpression) == nil {
            return true
        }
        if t.range(of: #"\b(no|nope|nah|rest|not today|i'?ll rest)\b"#, options: .regularExpression) != nil {
            return false
        }
        return nil
    }

    /// "Say that again", "repeat that", "explain again", "one more time".
    private static func asksForRepeat(_ text: String) -> Bool {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        guard t.split(separator: " ").count <= 8 else { return false }
        return t.range(of: #"\b(say (that|it) again|repeat( that| it)?|explain (that |it )?again|one more time|come again|what did you say|again please)\b"#,
                       options: .regularExpression) != nil
    }

    /// "Start my workout", "let's go", "I want to work out".
    private static func asksToStart(_ text: String) -> Bool {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        guard t.split(separator: " ").count <= 10 else { return false }
        if t.range(of: #"\b(start|begin)( my| a| the| today's)? (workout|session|training)\b|\blet'?s (go|work ?out|train|do (it|this))\b|\bi (want|wanna|need) to (work ?out|train|lift)\b|\bstart (it|now)\b"#,
                   options: .regularExpression) != nil { return true }
        return false
    }

    /// "Give me a workout for today", "I need a workout today", "work me out
    /// today", "build me a workout" — on a rest day, that's the rest-day
    /// question (on other days the coach shows today's card).
    private static func asksForWorkoutToday(_ text: String) -> Bool {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'")
        guard t.split(separator: " ").count <= 12 else { return false }
        return t.range(of: #"\b(give|get|build|make|work|find|need|want|do)( me| us)? (a |an |some )?(workout|session|training|work ?out)\b.*\b(today|now|right now)\b|\b(build|make|give) me a (workout|session)\b|\bwork me out\b|\b(workout|train) (for )?today\b"#,
                       options: .regularExpression) != nil
    }

    // MARK: - Teaching

    struct LessonPlan {
        let id: String
        let motion: ExerciseMotion?
        /// What the body does on each spoken line.
        let cues: [ExerciseLesson.BodyCue]
    }

    /// Names the lift and — with tips on — teaches it, the body stepping
    /// into each position as it's described. `teach` forces the walk-through
    /// (you asked to be shown).
    /// `replay`: you asked to hear it again — the whole thing, sets and form,
    /// whatever your tips setting.
    /// `warmedUp`: the warm-up is done (or skipped); the first lift's intro
    /// otherwise starts with one. `closing`: the lift you just finished,
    /// closed out before this one is named.
    private func introduce(exercise index: Int, first: Bool, teach: Bool = false, replay: Bool = false,
                           warmedUp: Bool = false, closing previous: Int? = nil) {
        guard let workout = appModel.activeWorkout, workout.exercises.indices.contains(index) else { return }
        let exercise = workout.exercises[index]
        let motion = ExerciseMotion.match(exercise.name)
        let style = teach || replay ? CoachingStyle.Tips.full : tips
        let timed = ExerciseKnowledge.isTimed(exercise.name)
        guard style != .quiet else {
            if timed, !teach { autoStartHold() }
            resumeListening()
            return
        }
        // Before the first lift: a short warm-up for what's planned, unless
        // you've already lifted today.
        if first, !teach, !replay, !warmedUp, !appModel.activeWorkoutHasProgress {
            startGuided(.warmup, moves: WorkoutCoaching.warmup(for: workout.exercises.map(\.name)),
                        intro: tone == .hype
                            ? "Let's get warm first. About a minute and a half. Say skip if you're already warm."
                            : "A quick warm-up first, about a minute and a half. Say skip if you're already warm.")
            return
        }
        var lines: [String] = []
        var cues: [ExerciseLesson.BodyCue] = []
        if !teach {
            let weight = appModel.workingWeight(for: exercise)
            var load = weight > 0 ? " at \(WeightLoad.spoken(weight, for: exercise.name))" : ""
            // One clause when the weight moved since last time: "up 5 from last time".
            if !replay, let step = appModel.weightChange(for: exercise.name, at: weight) {
                load += Self.weightStepClause(step)
            }
            // Said during the rest after the last lift: say so, or naming
            // the next move sounds like the rest is over.
            let lead = replay ? "Here it is again" : first ? (tone == .hype ? "Let's go! First up" : "First up")
                : restEndsAt != nil ? "While you rest, next up" : "Next up"
            let side = eachSide(exercise) ? " each side" : ""
            if ExerciseKnowledge.isCardio(exercise.name) {
                let length = ExerciseKnowledge.spokenDuration(seconds: ExerciseKnowledge.seconds(exercise.name, target: exercise.targetReps) * max(1, exercise.targetSets))
                lines.append("\(lead), \(exercise.name). \(length), easy pace: you should be able to talk. I'll start the clock when you're moving, or say go.")
            } else if timed {
                lines.append("\(lead), \(exercise.name). \(exercise.targetSets) holds of \(exercise.targetReps) seconds\(side)\(load). I'll start the clock once you're in position.")
            } else {
                lines.append("\(lead), \(exercise.name). \(exercise.targetSets) sets of \(exercise.targetReps)\(side)\(load).")
            }
            cues.append(.hold(0))
            // Close out the lift you just finished: well done, it's done.
            // Then next up. No stretches here: "do a couch stretch", then
            // straight into the next move, sounded like two instructions
            // at once. The cooldown at the end walks through them.
            if let previous, workout.exercises.indices.contains(previous) {
                let done = workout.exercises[previous]
                if done.completedSetCount > 0 {
                    lines.insert(WorkoutCoaching.closeOut(exerciseName: done.name, short: Self.short(done.name).lowercased(),
                                                          hype: tone == .hype),
                                 at: 0)
                    cues.insert(.hold(0), at: 0)
                }
            }
        }
        if style == .full, let motion {
            for beat in ExerciseLesson.beats(for: motion) {
                lines.append(beat.line)
                cues.append(beat.body)
            }
        }
        if first, !replay, !teach, appModel.isNewToTraining {
            lines.insert("Your first session. Today we find your numbers, so leave two or three reps in the tank.", at: 0)
            cues.insert(.hold(0), at: 0)
        }
        if first {
            lines.append(VoiceInputEngine.permissionsGranted
                ? "Count your reps out loud. I'll keep track."
                : "Tap Set done after each set.")
            cues.append(.reps)
        }
        let plan = LessonPlan(id: "lesson-\(UUID().uuidString)", motion: motion, cues: cues)
        lessonPlan = plan
        actOutLesson(line: 0)
        if voiceInput.isListening {
            markRestartHandled()
            voiceInput.stop()
        }
        if timed, !teach { autoStartHold() }
        if speaksReplies {
            voice.speak(lines: lines, messageId: plan.id)
            try? AudioHub.shared.start()
            // Only in talk mode — typing means the mic stays off.
            if conversationActive { voiceInput.listen() }
        } else {
            // Muted: the body still walks through it, a beat every few seconds.
            Task {
                for line in cues.indices.dropFirst() {
                    try? await Task.sleep(nanoseconds: 2_800_000_000)
                    guard lessonPlan?.id == plan.id else { return }
                    actOutLesson(line: line, force: true)
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if lessonPlan?.id == plan.id { endLesson() }
            }
            resumeListening()
        }
    }

    /// ", up 5 from last time" / ", down 5 to reset", after the weight.
    private static func weightStepClause(_ step: ProgressionEventModel) -> String {
        let delta = step.toLb - step.fromLb
        let amount = WeightLoad.number(abs(delta))
        return delta > 0 ? ", up \(amount) from last time" : ", down \(amount) to reset"
    }

    /// Moves the body to the beat for this spoken line.
    private func actOutLesson(line: Int, force: Bool = false) {
        guard let plan = lessonPlan, let motion = plan.motion, plan.cues.indices.contains(line) else { return }
        guard force || line == 0 || voice.speakingMessageId == plan.id else { return }
        let from: Float
        if let current = lessonCue, case .hold(let depth) = current.body { from = depth } else { from = 0 }
        lessonCue = LessonCue(motion: motion, body: plan.cues[line], from: from, startedAt: CACurrentMediaTime())
    }

    private func endLesson() {
        lessonPlan = nil
        lessonCue = nil
    }

    /// "Stop talking", "no tips", "coach me", "calm down", "hype me up":
    /// Coach changes how it talks, says so in a word (or not at all), and
    /// keeps listening. True when that's all you said.
    private func applyStyleChange(in text: String) -> Bool {
        let justSpoke = voice.isSpeaking || cutIn
            || (voiceStoppedAt.map { Date().timeIntervalSince($0) < 5 } ?? false)
        guard let change = CoachingStyle.change(in: text, coachJustSpoke: justSpoke) else { return false }
        switch change {
        case .hush:
            endLesson()
        case .tips(let level):
            tipsSetting = level.rawValue
            if level != .full { endLesson() }
        case .tone(let mood):
            toneSetting = mood.rawValue
        }
        voice.stop()
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        if let ack = CoachingStyle.acknowledgement(change), speaksReplies {
            markRestartHandled()
            voice.speak(ack, messageId: "local-\(UUID().uuidString)")
        } else {
            resumeListening()
        }
        return true
    }

    /// "Change your voice to a woman's", "sound calmer": Coach switches
    /// voice on the spot, says so in the new one, and remembers it.
    private func applyVoiceChange(in text: String) -> Bool {
        guard let request = CoachVoiceOption.request(in: text, current: CoachVoiceOption.current) else { return false }
        voice.stop()
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        switch request {
        case .unavailable(let accent):
            confirm("I don't have a \(accent) voice yet. I can sound warmer, calmer, firmer or more upbeat, as a man or a woman.")
        case .to(let name):
            UserDefaults.standard.set(name, forKey: CoachVoiceOption.storageKey)
            UserDefaults.standard.set(true, forKey: CoachVoiceOption.chosenKey)
            if appModel.activeWorkout != nil { voice.prepare(todaysScript()) }
            appModel.rememberFromUser(factId: "coach-voice", category: "preference",
                                      content: "Wants the coach to use the \(CoachVoiceOption.voice(named: name).feel.rawValue) \(CoachVoiceOption.voice(named: name).female ? "female" : "male") voice (asked for it by voice).")
            if live.isRunning {
                // Live voice is fixed per session: reconnect in the new one.
                conversationActive = false
                restartLive()
            } else {
                confirm(["How's this?", "Okay, this is me now. Better?", "Is this better?"].randomElement()!)
            }
        }
        return true
    }

    /// A spoken answer to the open question still counts (20 s).
    private var questionIsFresh: Bool {
        questionAskedAt.map { Date().timeIntervalSince($0) < 20 } ?? false
    }

    /// The next mic stop is ours (we're about to restart it), so the
    /// silence handler should leave it alone. Expires on its own, so a stop
    /// that never comes can't swallow a real one later.
    private func keepAwake() {
        UIApplication.shared.isIdleTimerDisabled = conversationActive || live.isActive || appModel.activeWorkout != nil
        ScreenCover.shared.watch(appModel.activeWorkout != nil)
    }

    /// The sentence being said now, from a live caption that grows as it's
    /// spoken.
    static func lastSentence(of caption: String) -> String {
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let body = trimmed.last.map { ".?!".contains($0) } == true ? String(trimmed.dropLast()) : trimmed
        guard let cut = body.lastIndex(where: { ".?!".contains($0) }) else { return trimmed }
        return String(trimmed[trimmed.index(after: cut)...]).trimmingCharacters(in: .whitespaces)
    }

    private func markRestartHandled() {
        restartHandledLocally = true
        restartMarks += 1
        let mark = restartMarks
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if restartMarks == mark { restartHandledLocally = false }
        }
    }

    private func endConversation() {
        cancelRest()
        guidedTask?.cancel()
        guidedTask = nil
        if guided != nil, lessonPlan == nil { lessonCue = nil }
        guided = nil
        cooldownOffer = nil
        interruptedSpeech = nil
        resumeOffered = false
        swapChoice = nil
        closeCountTask?.cancel()
        closeCountTask = nil
        setCount = nil
        countBase = 0
        countedThrough = 0; countTextStart = 0
        voiceInput.holdOpen = false
        conversationActive = false
        awaitingReplyAfter = nil
        heldUtterances = []
        heldReply = nil
        voiceInput.release()
        voiceInput.useExternalFeed(false)
        voice.redirect = nil
        voice.stop()
        applyLive(livePolicy.micOff())
        if live.isRunning { live.stop(releaseAudio: false) }
        AudioHub.shared.stop()
    }

    /// Back to listening for the next thing you say, after a short breath so
    /// the end of Coach's voice isn't caught by the mic.
    private func resumeListening() {
        guard conversationActive else { return }
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard conversationActive, !voiceInput.isListening, !voice.isSpeaking,
                  awaitingReplyAfter == nil else { return }
            voiceInput.toggle()
        }
    }

    private func send(_ text: String, spoken: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastTurnAt = Date()
        if live.isActive {
            // The live coach heard it already — unless its mic was muted for
            // a count when you said it, or you typed it: then pass it on.
            if !spoken || live.uplinkMuted || Date().timeIntervalSince(live.unmutedAt) < 4 {
                live.forwardUserText(trimmed)
            }
            // A question gets an answer: if none plays, it's asked again.
            if !spoken || WorkoutVoice.isQuestionOrRequest(trimmed) {
                live.expectAnswer(to: trimmed)
            }
            markRestartHandled()
            resumeListening()
            return
        }
        // Said while Coach is still answering the last thing: hold it, so
        // the two never cross (the second message would go without the
        // first reply in its history). It's sent once the answer is heard.
        if spoken, conversationActive, awaitingReplyAfter != nil || heldReply != nil {
            heldUtterances.append(trimmed)
            AudioHub.log("held while coach answers: \"\(trimmed.suffix(60))\"")
            if let reply = heldReply {
                heldReply = nil
                speak(reply)
            } else {
                listenWhileThinking()
            }
            return
        }
        if !spoken, applyStyleChange(in: trimmed) { return }
        // A new turn: the old typed reply has had its moment.
        textReply = nil
        lastSpokenText = trimmed
        // Asked for today's workout: show it as a card, not a recited list.
        if WorkoutAsk.matches(trimmed) { askedForWorkoutCard() }
        // You named a move: the body steps into it while Coach answers.
        if let move = MoveCue.move(in: trimmed) { director.perform(move) }
        if spoken, conversationActive {
            awaitingReplyAfter = Set(appModel.messages.map(\.id))
            awaitingSince = Date()
        } else if !spoken {
            // Typed: the answer comes back as text, not voice.
            typedReplyAfter = Set(appModel.messages.map(\.id))
        }
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        if spoken { CoachVoice.latencyClock = (lastHeardAt ?? Date(), Date()) }
        let counted = repCount
        Task { await appModel.sendCoachMessage(trimmed, spoken: spoken, repsCounted: counted) }
        // Keep listening while Coach thinks: anything you add is held.
        if spoken, conversationActive { listenWhileThinking() }
    }

    /// Opens the mic while Coach works on a reply, after a breath.
    private func listenWhileThinking() {
        guard conversationActive else { return }
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard conversationActive, awaitingReplyAfter != nil, !voiceInput.isListening, !voice.isSpeaking else { return }
            voiceInput.toggle()
        }
    }

    /// Coach named a move in a new reply: step into it. Once per reply, and
    /// never for a move already playing (yours from this turn, say).
    private func performMoveIfCoachNamedOne() {
        guard let reply = lastCoachMessage, reply.id != lastCueCheckedReplyId,
              [.complete, .blocked].contains(reply.status) else { return }
        lastCueCheckedReplyId = reply.id
        if let move = MoveCue.move(in: reply.content) {
            director.perform(move)
        } else if lessonPlan == nil {
            // Coach suggested a lift: show it.
            demo(reply.content)
        }
    }

    private func showTypedReplyIfReady(_ messages: [CoachMessage]) {
        guard let known = typedReplyAfter else { return }
        let finished: Set<CoachMessage.Status> = [.complete, .blocked, .error]
        guard let reply = messages.last(where: {
            $0.role == .coach && !known.contains($0.id) && finished.contains($0.status) && !$0.content.isEmpty
        }) else { return }
        typedReplyAfter = nil
        textReplyShownAt = Date()
        withAnimation(MyoTheme.Motion.fade) { textReply = reply }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func speakReplyIfReady(_ messages: [CoachMessage]) {
        guard let known = awaitingReplyAfter else { return }
        let finished: Set<CoachMessage.Status> = [.complete, .blocked, .error]
        guard let reply = messages.last(where: {
            $0.role == .coach && !known.contains($0.id) && finished.contains($0.status) && !$0.content.isEmpty
        }) else { return }
        awaitingReplyAfter = nil
        guard conversationActive else { return }
        if Date().timeIntervalSince(awaitingSince) > 20 {
            AudioHub.log("reply came late (\(Int(Date().timeIntervalSince(awaitingSince))) s): shown, not spoken")
            show(notice: String(reply.content.prefix(160)))
            resumeListening()
            return
        }
        // You're counting a set: the reply (often to the set before, a few
        // seconds late) waits until this one is logged, instead of talking
        // over the count and drowning it out.
        if appModel.activeWorkout != nil, repCount > 0 || closeCountTask != nil {
            heldReply = reply
            heldReplyAt = Date()
            AudioHub.log("reply waits: you're counting")
            return
        }
        if voiceInput.isListening {
            // You're mid-sentence: the reply waits for you to finish.
            // (It used to be dropped silently, which read as Coach losing
            // the thread.)
            if !voiceInput.transcript.isEmpty {
                heldReply = reply
                heldReplyAt = Date()
                AudioHub.log("reply waits: you're talking")
                return
            }
            markRestartHandled()
            voiceInput.stop()
        }
        speak(reply)
    }

    private func speak(_ reply: CoachMessage) {
        lastTurnAt = Date()
        if reply.content.contains("?") { askedAt = Date() }
        if speaksReplies {
            voice.speak(reply.speech, messageId: reply.id)
            // The mic stays open under Coach so you can cut in. Where its
            // voice is cancelled from the mic (echo cancellation on, or
            // headphones) that's clean; on the speaker with music playing
            // the mic hears Coach too, and the echo test in the transcript
            // handler is what tells you apart.
            try? AudioHub.shared.start()
            voiceInput.listen()
        } else {
            // Captions mode: the reply is on screen; straight back to listening.
            let shown = CoachVoice.speakable(reply.content)
            withAnimation(MyoTheme.Motion.fade) { captionReply = shown }
            // Long enough to read between reps, then out of the way.
            Task {
                try? await Task.sleep(nanoseconds: UInt64(min(45, 12 + Double(shown.count) / 12) * 1_000_000_000))
                if captionReply == shown { withAnimation(MyoTheme.Motion.fade) { captionReply = nil } }
            }
            resumeListening()
        }
    }
}

/// The topmost of the bottom-of-stage views that reported (card, controls).
private struct BottomChromeKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        guard let next = nextValue() else { return }
        value = value.map { min($0, next) } ?? next
    }
}

private struct OrbSlotKey: PreferenceKey {
    static var defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}


/// Three dots breathing in turn — Coach is working on a reply.
private struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 6) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(MyoTheme.Colors.coachAmber)
                        .frame(width: 8, height: 8)
                        .opacity(0.3 + 0.7 * max(0, sin(t * 4 - Double(i) * 0.7)))
                }
            }
        }
        .accessibilityLabel("Thinking")
    }
}




/// A typed message, with an id so sending the same words twice still counts.
struct TypedLine: Equatable {
    let id = UUID()
    let text: String
}


/// A reply to something you typed, written out a few words at a time —
/// MYO typing back. Scrolls if it's long; tap to put it away.
private struct TypedReplyText: View {
    let message: CoachMessage
    let shownAt: Date

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let words = message.content.split(separator: " ", omittingEmptySubsequences: false)
            let count = min(words.count, Int(context.date.timeIntervalSince(shownAt) * 28) + 1)
            ScrollView {
                Text(words.prefix(count).joined(separator: " "))
                    .myoStyle(.body)
                    .foregroundStyle(MyoColor.Text.primary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
        }
        .id(message.id)
        .accessibilityLabel(message.content)
    }
}


/// Keeps the coach's live context in step with the stage: the rest timer
/// into AppModel, context changes out to the live voice coach, and the live
/// coach's "more rest" back onto the timer.
private struct LiveContextSync: ViewModifier {
    let restEndsAt: Date?
    let contextNote: String?
    let `extension`: AppModel.RestExtension?
    let noteRest: (Date?) -> Void
    let push: (String?) -> Void
    let extend: (Int) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: restEndsAt) { _, ends in noteRest(ends) }
            .onChange(of: contextNote) { _, note in push(note) }
            .onChange(of: `extension`) { _, request in
                if let request { extend(request.seconds) }
            }
    }
}
