import AuthenticationServices
import CryptoKit
import FirebaseAuth
import FirebaseFirestore
import FirebaseFunctions
import Foundation
import SwiftUI

@MainActor
final class AppModel: NSObject, ObservableObject {
    enum AppTab: Hashable {
        case coach
        case workout
        case progress
    }

    @Published private(set) var user: User?
    @Published private(set) var messages: [CoachMessage] = []
    /// The coach asked "up to what?" about a lift's weight (AppModel+WorkoutWeight).
    @Published var weightQuestion: WeightQuestion?
    @Published private(set) var onboardingMessages: [CoachMessage] = []
    @Published private(set) var onboardingStatus: OnboardingStatus = .notStarted
    /// False until the first profile snapshot lands. Until then the app
    /// can't know whether to show onboarding or the coach, and guessing
    /// flashed the onboarding screen at every launch.
    @Published private(set) var profileLoaded = false
    @Published private(set) var onboardingStep: String = "goals"
    @Published private(set) var onboardingMissingFields: [String] = []
    /// The answers so far (server-normalized), so onboarding can resume with
    /// its "your plan" stack filled in.
    @Published private(set) var onboardingDraft: [String: Any] = [:]
    @Published private(set) var pendingProgramProposal: ProgramProposalSummary?
    @Published private(set) var pendingPlanAdjustmentProposal: PlanAdjustmentProposalSummary?
    @Published private(set) var currentWorkoutPlan: WorkoutPlanSummary? {
        // Reminders follow the plan's training days.
        didSet {
            guard !inPreview, let days = currentWorkoutPlan?.days else { return }
            TrainingReminders.shared.update(trainingDays: days.filter { !$0.exercises.isEmpty }.map(\.dayKey))
            // A new or changed plan: bank its swaps and alternatives now, not mid-workout.
            if currentWorkoutPlan != oldValue { Task { await self.refreshAlternatives(force: true) } }
        }
    }
    @Published private(set) var activeWorkout: ActiveWorkoutSession? {
        didSet {
            saveLocalWorkout()
            if activeWorkout?.sessionId != oldValue?.sessionId {
                focusedExerciseIndex = nil
                sessionChanges = []
                skippedExercises = []
                sessionReplacement = nil
                addOnAsked = false
                // An old workout you never logged a set in isn't one you're
                // in the middle of — clear it rather than open on it. Nor is
                // one with nothing in it (started on a rest day).
                if let workout = activeWorkout, workout.status == .active,
                   workout.exercises.isEmpty
                    || (activeWorkoutIsLeftover && !workout.exercises.contains { $0.completedSets.contains(where: \.completed) }) {
                    let id = workout.sessionId
                    Task {
                        // Only the session that prompted this — not one started since.
                        guard self.activeWorkout?.sessionId == id, self.sessionReplacement == nil else { return }
                        await self.discardActiveWorkout()
                    }
                }
            }
        }
    }
    /// The lift you chose to do next, out of order ("let's do swings now").
    @Published private(set) var focusedExerciseIndex: Int?
    /// What you changed mid-workout, in words — asked about at the end.
    @Published private(set) var sessionChanges: [String] = [] { didSet { saveLocalWorkout() } }
    /// Lifts you skipped today; left out of the log.
    private var skippedExercises: Set<Int> = [] { didSet { saveLocalWorkout() } }
    /// Today's session switched for something else ("going for a run instead").
    @Published private(set) var sessionReplacement: SessionReplacement? { didSet { saveLocalWorkout() } }
    /// The one-time "want a few minutes of your usual after?" has been offered.
    private(set) var addOnAsked = false { didSet { saveLocalWorkout() } }
    /// Swaps and whole-session alternatives for the plan, cached on the phone.
    @Published private(set) var alternativesBank: AlternativesBank?
    private var alternativesRefreshedAt: Date?
    private var alternativesRefreshing = false
    /// The profile changed since the bank was built: swaps ask the server
    /// first, and only fall back to the bank when it can't be reached.
    private var alternativesStale = false
    /// Coach replies whose phone actions were already applied.
    private var appliedClientActionIds: [String] = UserDefaults.standard.stringArray(forKey: "coach.appliedClientActions") ?? []

    // MARK: - The workout in progress, kept on the phone

    /// Logged sets, added/swapped/skipped lifts live on the phone until you
    /// finish; this keeps them through the app being killed or evicted.
    private struct LocalWorkout: Codable {
        let workout: ActiveWorkoutSession
        let changes: [String]
        let skipped: [Int]
        var replacement: SessionReplacement?
        var addOnAsked: Bool?
    }

    private static let localWorkoutKey = "localActiveWorkout"

    private func saveLocalWorkout() {
        #if DEBUG
        if isPreviewSession { return }
        #endif
        guard let workout = activeWorkout, workout.status == .active else {
            UserDefaults.standard.removeObject(forKey: Self.localWorkoutKey)
            return
        }
        let local = LocalWorkout(workout: workout, changes: sessionChanges, skipped: Array(skippedExercises),
                                 replacement: sessionReplacement, addOnAsked: addOnAsked)
        if let data = try? JSONEncoder().encode(local) {
            UserDefaults.standard.set(data, forKey: Self.localWorkoutKey)
        }
    }

    /// The phone's copy of this session, if it's at least as new as the
    /// server's (the server only hears about a session at start and finish).
    private func localCopy(of server: ActiveWorkoutSession) -> LocalWorkout? {
        guard let data = UserDefaults.standard.data(forKey: Self.localWorkoutKey),
              let local = try? JSONDecoder().decode(LocalWorkout.self, from: data),
              local.workout.sessionId == server.sessionId,
              let localTime = Self.parseISO(local.workout.updatedAt),
              let serverTime = Self.parseISO(server.updatedAt),
              localTime >= serverTime
        else { return nil }
        return local
    }

    static func parseISO(_ string: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }
    /// After finishing: today's changes, waiting on "keep them?".
    @Published var pendingSessionChanges: [String] = []
    @Published private(set) var workoutLogs: [WorkoutLogSummary] = []
    /// The first snapshot of workoutLogs has arrived — until then an empty
    /// list means "not loaded", not "never trained".
    @Published private(set) var workoutLogsLoaded = false
    /// What the coach says as the workout that just finished ends; the coach
    /// screen takes it once (consumeRecap) when the workout closes.
    @Published private(set) var lastRecap: WorkoutRecap?
    /// Records, next-time weights and the streak from the workout that just
    /// finished: the card on the coach screen, until it's closed.
    @Published private(set) var lastTrainingRecap: TrainingRecapModel?
    /// The workout waiting on "How did that feel?".
    @Published private(set) var pendingEffortSessionId: String?
    /// When the workout that just finished started — the reminder card
    /// suggests that time.
    private(set) var lastWorkoutStartedAt: Date?
    @Published private(set) var progressSummary: ProgressSummaryModel?
    /// Streak, calendar, lift progress and records (derivedSummaries/training_history).
    @Published private(set) var trainingHistory: TrainingHistoryModel?
    /// Recovery from Apple Health (AppModel+Recovery), when reads are on.
    @Published var recovery: RecoveryBaseline.Summary?
    var recoveryReadAt: Date?
    /// The coach was cleared to offer a lighter session at this time; the
    /// offer counts as made once a reply after it actually says it.
    var lighterOfferPendingSince: Date?
    /// Everything Coach remembers, minus deleted/rejected facts. Unfiltered
    /// otherwise — the memory screen groups proposed / active / ended.
    @Published private(set) var memoryFacts: [MemoryFact] = []
    @Published private(set) var profile: UserProfile = .empty {
        didSet {
            // New gear, goals or session length: the banked swaps and
            // alternatives were built for the old ones. Stop trusting them
            // until a rebuild lands.
            guard !inPreview, oldValue != .empty, profile.equipment != oldValue.equipment
                || profile.goals != oldValue.goals || profile.preferences.trainingFocus != oldValue.preferences.trainingFocus
                || profile.schedule.sessionLengthMin != oldValue.schedule.sessionLengthMin else { return }
            alternativesStale = true
            Task { await self.refreshAlternatives(force: true) }
        }
    }
    @Published private(set) var isSending = false
    @Published private(set) var isOnboardingBusy = false
    @Published private(set) var isWorkoutBusy = false
    @Published private(set) var isSavingProfile = false
    // Rebaseline proposals from the workout that just finished, plus the
    // session they came from. Held together because applying them requires
    // the sessionId — the server uses it to verify the user actually
    // completed sets at those weights. Cleared when the card is dismissed.
    @Published var pendingBaselineSuggestions: [BaselineSuggestion] = []
    @Published private(set) var baselineSuggestionSessionId: String?
    /// The free week or the subscription, as the backend sees it. Nil until
    /// first read (and when it can't be read): nothing is blocked on nil.
    @Published private(set) var entitlement: EntitlementModel?
    /// Rep counts you settled on that weren't the plan's, to ask about after the workout.
    @Published var pendingRepSuggestions: [RepSuggestion] = []
    private var repSuggestionSessionId: String?
    @Published private(set) var isSwapBusy = false
    @Published var selectedTab: AppTab = .coach
    /// The You screen, opened from the profile icon in each tab's corner.
    @Published var showProfile = false
    @Published var errorMessage: String?

    private let sessionId = "general"

    // MARK: - Backend transport
    //
    // Every backend call is a Firebase SDK callable (onCall in
    // functions/src/index.ts). The SDK attaches the Auth ID token AND the
    // App Check token automatically. The bearer-token *Http transport that
    // predated the callable migration was retired on 2026-10-07 along with
    // its server twins; there is no rollback switch because there is
    // nothing to roll back to.
    // Same region + construction as deleteAccount always used.
    private lazy var callableFunctions = Functions.functions(region: "us-central1")

    private lazy var db = Firestore.firestore()
    private var authHandle: AuthStateDidChangeListenerHandle?
    private var messageListener: ListenerRegistration?
    private var onboardingMessageListener: ListenerRegistration?
    private var profileListener: ListenerRegistration?
    private var proposalListener: ListenerRegistration?
    private var planAdjustmentProposalListener: ListenerRegistration?
    private var workoutPlanListener: ListenerRegistration?
    private var activeWorkoutListener: ListenerRegistration?
    private var workoutLogListener: ListenerRegistration?
    private var progressListener: ListenerRegistration?
    private var trainingHistoryListener: ListenerRegistration?
    private var trainingHistoryForeground: NSObjectProtocol?
    private var memoryFactListener: ListenerRegistration?
    private var memoryBriefListener: ListenerRegistration?
    // Raw workoutPlans/current doc — kept so the derived summary (which
    // bakes in "today's" dailyOverride) can be recomputed when the calendar
    // date changes without a server round-trip.
    private var latestWorkoutPlanData: [String: Any]?
    private var currentNonce: String?

    deinit {
        if let authHandle {
            Auth.auth().removeStateDidChangeListener(authHandle)
        }
        messageListener?.remove()
        onboardingMessageListener?.remove()
        profileListener?.remove()
        proposalListener?.remove()
        planAdjustmentProposalListener?.remove()
        workoutPlanListener?.remove()
        activeWorkoutListener?.remove()
        workoutLogListener?.remove()
        progressListener?.remove()
        trainingHistoryListener?.remove()
        memoryFactListener?.remove()
        memoryBriefListener?.remove()
    }

    func start() {
        guard authHandle == nil else { return }
        WatchWorkoutLink.shared.configure(appModel: self)

        authHandle = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            Task { @MainActor in
                guard let self else { return }
                #if DEBUG
                // In a local preview session, ignore auth events so the
                // listeners don't clear the seeded data back to empty.
                if self.isPreviewSession { return }
                #endif
                if self.user?.uid != user?.uid { self.entitlement = nil }
                self.user = user
                self.listenForCoachMessages(userId: user?.uid)
                self.listenForOnboardingState(userId: user?.uid)
                self.listenForOnboardingMessages(userId: user?.uid)
                self.listenForPendingProposal(userId: user?.uid)
                self.listenForPendingPlanAdjustmentProposal(userId: user?.uid)
                self.listenForCurrentWorkoutPlan(userId: user?.uid)
                self.listenForActiveWorkout(userId: user?.uid)
                self.listenForWorkoutLogs(userId: user?.uid)
                self.listenForProgressSummary(userId: user?.uid)
                self.listenForTrainingHistory(userId: user?.uid)
                self.listenForMemoryFacts(userId: user?.uid)
                self.listenForMemoryBrief(userId: user?.uid)
            }
        }
    }

    func signInWithApple() {
        let nonce = Self.randomNonceString()
        currentNonce = nonce

        let provider = ASAuthorizationAppleIDProvider()
        let request = provider.createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = Self.sha256(nonce)

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }

    func signOut() {
        do {
            try Auth.auth().signOut()
            AudioHub.deleteLog()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    #if DEBUG
    // Simulator-friendly sign-in. Apple Sign-In on a simulator requires an
    // Apple ID logged into the sim and fails often; anonymous auth gives a
    // real Firebase uid against staging so the full flow (onboarding, plan,
    // coach) is testable. Compiled out of Release builds entirely.
    // Requires Anonymous auth enabled on the staging Firebase project
    // (Console → Authentication → Sign-in method → Anonymous).
    func signInAsDeveloper() async {
        do {
            let result = try await Auth.auth().signInAnonymously()
            user = result.user
        } catch {
            errorMessage = "Dev sign-in failed: \(error.localizedDescription) — is Anonymous auth enabled on staging?"
        }
    }

    /// Local-only preview: seeds a complete session (profile, plan, coach
    /// thread, history) so every tab is explorable on the simulator with NO
    /// Firebase backend, auth, or console toggles. Reads as a session via
    /// `hasSession`. Nothing here touches the network. Release-stripped.
    @Published private(set) var isPreviewSession = false

    func startPreviewSession() {
        isPreviewSession = true
        onboardingStatus = .complete
        profileLoaded = true
        profile = Self.previewProfile
        currentWorkoutPlan = Self.previewPlan
        // MYO_REST_DAY=1: today has nothing planned (as the backend stores a
        // rest day: the day, with no exercises).
        if ProcessInfo.processInfo.environment["MYO_REST_DAY"] == "1" {
            currentWorkoutPlan = Self.previewPlan(restingToday: true)
        }
        messages = Self.previewMessages
        workoutLogs = Self.previewLogs
        memoryFacts = Self.previewMemoryFacts
        // MYO_DEMO_PROPOSAL=1: a sample plan change, to check the review card.
        // MYO_EMPTY_WORKOUT=1: open on an empty session, like the one a rest
        // day used to create.
        if ProcessInfo.processInfo.environment["MYO_EMPTY_WORKOUT"] == "1" {
            let now = Self.isoString(from: Date())
            activeWorkout = ActiveWorkoutSession(
                userId: "preview", sessionId: "preview-empty", planId: "preview", dayKey: Self.currentDayKey(),
                workoutName: "Rest", status: .active, startedAt: now, updatedAt: now, completedAt: nil, exercises: [])
        }
        if ProcessInfo.processInfo.environment["MYO_DEMO_PROPOSAL"] == "1" {
            pendingPlanAdjustmentProposal = PlanAdjustmentProposalSummary(
                id: "demo", proposalId: "demo", category: "pain", riskLevel: "low",
                summary: "Swap overhead pressing for a shoulder-friendly push",
                rationale: "Your left shoulder is still sore on presses. Landmine press and push-ups keep the work without the overhead angle.",
                dayKey: "Wed", patchTitle: "Adjusted sessions", patchType: "day_patch", changes: [],
                dayPatchDetails: [
                    ProposalDayPatchDetail(dayKey: "Wed", name: "Upper Push", exerciseLines: [
                        "Landmine Press 4×8 @ 45 lb", "Incline DB Press 4×10 @ 50 lb", "Push-up 3×12",
                        "Cable Fly 3×12 @ 25 lb", "Triceps Pushdown 3×12 @ 40 lb"]),
                    ProposalDayPatchDetail(dayKey: "Fri", name: "Full Body", exerciseLines: [
                        "Goblet Squat 4×8 @ 50 lb", "Landmine Press 3×8 @ 45 lb", "Seated Row 3×10 @ 110 lb"]),
                ],
                safetyNotes: ["Stop if pain gets sharp or travels down the arm."],
                sourceCorpusEntryIds: [], requiresFollowUp: false, createdAt: "", scope: nil)
        }
    }
    #endif

    /// True when there's a usable session — a real Firebase user, or (DEBUG)
    /// the local preview. Views gate their populated states on this.
    var hasSession: Bool {
        #if DEBUG
        if isPreviewSession { return true }
        #endif
        return user != nil
    }

    // Phase 3 Task 3.1 — Account deletion.
    //
    // Calls the backend's `deleteAccount` onCall via the Firebase
    // Functions SDK. The SDK automatically attaches the App Check token
    // (Phase 3.2) and the Firebase Auth ID token. The backend tombstones
    // the account at deletedAccounts/{uid}, recursively wipes
    // users/{uid}/**, revokes refresh tokens so any other signed-in
    // sessions can't keep making calls, then deletes the sign-in record.
    //
    // After backend success we signOut locally — that triggers the auth
    // state listener which clears all subscriptions + cached state.
    //
    // Required by Apple App Store guideline 5.1.1(v).
    func deleteAccount() async {
        guard !isOnboardingBusy else { return }
        isOnboardingBusy = true
        defer { isOnboardingBusy = false }

        // Apple accounts: revoke the Apple tokens first (guideline 5.1.1(v)).
        // Backing out of Apple's sheet cancels the deletion; any other
        // failure is logged and deletion still goes ahead.
        switch await AppleTokenRevoker().revokeIfApple(Auth.auth().currentUser) {
        case .cancelled:
            return
        case .failed(let reason):
            print("[deleteAccount] Apple token revoke failed: \(reason)")
        case .notApple, .revoked:
            break
        }

        do {
            let callable = callableFunctions.httpsCallable("deleteAccount")
            _ = try await callable.call([:] as [String: Any])
            if let uid = Auth.auth().currentUser?.uid { AIConsent.clear(for: uid) }
            AudioHub.deleteLog()
            // Server wipe succeeded — locally drop the session. The auth
            // state listener attached in start() will fire user=nil and
            // tear down listeners + clear cached state.
            try? Auth.auth().signOut()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func resetMyData() async {
        guard !isOnboardingBusy else { return }
        isOnboardingBusy = true
        defer { isOnboardingBusy = false }

        do {
            try await callCallable("resetMyData", data: [:])
            AudioHub.deleteLog()
            if let userId = user?.uid { MemoryBriefCache.clear(userId: userId) }
            onboardingMessages = []
            messages = []
            onboardingStatus = .notStarted
            onboardingStep = "goals"
            onboardingMissingFields = []
            pendingProgramProposal = nil
            pendingPlanAdjustmentProposal = nil
            currentWorkoutPlan = nil
            activeWorkout = nil
            selectedTab = .coach
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Coach's voice for a sentence or two: WAV bytes from Cloud TTS.
    /// Live voice (beta), wired to the server: tokens with the whole coach
    /// brain locked in, every exchange saved to the shared conversation,
    /// tools run with the text coach's gates.
    var liveBackend: LiveVoiceSession.Backend {
        LiveVoiceSession.Backend(
            mint: { [weak self] handle, handover, briefBuiltAt in
                guard let self else { throw CancellationError() }
                var data: [String: Any] = ["clientDate": Self.currentDateISO(), "voice": CoachVoiceOption.current]
                if handover { data["handover"] = true }
                // Only when picked on the phone; otherwise the server's default.
                if let chosen = LiveVoiceSession.chosenProvider { data["provider"] = chosen.rawValue }
                if let handle { data["resumeHandle"] = handle }
                // We'll send our cached brief as the first [app] line, so the
                // server needn't read memory before minting.
                if let briefBuiltAt { data["memoryBriefBuiltAt"] = briefBuiltAt }
                // Recovery for the setup prompt; the lighter-session offer
                // goes to one session a day (a reconnect doesn't re-offer).
                if let recovery = self.recoveryPayload() {
                    data["recovery"] = recovery
                    if recovery["offerLighter"] as? Bool == true { self.noteLighterOfferCleared() }
                }
                return try await self.callCallable("startLiveCoachSession", data: data)
            },
            memoryBrief: { [weak self] in
                guard let userId = self?.user?.uid else { return nil }
                return MemoryBriefCache.load(userId: userId)
            },
            recordTurn: { [weak self] user, coach, startedAt, interrupted in
                guard let self else { throw CancellationError() }
                self.noteCoachSaid(coach, at: Date())
                return try await self.callCallable("recordLiveTurnCallable", data: [
                    "userText": String(user.prefix(4000)),
                    "coachText": String(coach.prefix(4000)),
                    "startedAt": Self.isoString(from: startedAt),
                    "interrupted": interrupted,
                    "clientDate": Self.currentDateISO(),
                ])
            },
            runTool: { [weak self] name, args, turnId, raw in
                guard let self else { throw CancellationError() }
                // Swapping a lift mid-workout happens here, on the phone that
                // holds the session — no review card, no weight to ask for.
                if name == "swap_workout_exercise" { return await self.liveSwap(args) }
                if name == "show_exercise" { return self.liveShow(args) }
                if name == "extend_rest" { return self.liveExtendRest(args) }
                if name == "replace_session" { return await self.liveReplaceSession(args) }
                if name == "add_session_add_on" { return self.addSessionAddOn() }
                // Banked swaps answer instantly; anything not banked asks the server.
                if name == "find_exercise_swaps", args["availableEquipment"] == nil, !self.alternativesStale,
                   let options = self.bankedSwaps(for: args["exerciseName"] as? String) {
                    return ["ok": true, "options": options.map {
                        ["name": $0.name, "primary": $0.primary, "equipment": $0.equipment, "reason": $0.reason] as [String: Any]
                    }]
                }
                if name == "set_workout_weight" { return self.liveSetWeight(args) }
                guard Auth.auth().currentUser != nil else { throw CoachAuthError.missingFirebaseUser }
                let result = try await self.callableFunctions.httpsCallable("coachLiveToolCallable").call([
                    "name": name,
                    "args": args,
                    "turnId": String(turnId.prefix(100)),
                    "rawUserText": String(raw.prefix(4000)),
                    "clientDate": Self.currentDateISO(),
                ])
                return result.data as? [String: Any] ?? [:]
            }
        )
    }

    /// Wakes the voice server before the coach's first line, so that line
    /// isn't 4 s late (a cold start). An empty request: it's turned away
    /// before any speech is made, so it costs nothing.
    private var voiceWarmedAt: Date?
    func warmVoice() {
        guard hasSession, voiceWarmedAt.map({ Date().timeIntervalSince($0) > 600 }) ?? true else { return }
        voiceWarmedAt = Date()
        Task { try? await callCallable("synthesizeSpeechCallable", data: ["text": "", "voice": CoachVoiceOption.current]) }
    }

    /// One line's audio, and which engine actually read it (the server
    /// falls back to Cloud TTS if the live engine's voice fails).
    func synthesizeSpeech(_ text: String, engine: String) async throws -> (Data, String) {
        struct Speech: Decodable { let audio: String; let engine: String? }
        let speech: Speech = try await callCallable("synthesizeSpeechCallable", data: [
            "text": text, "voice": CoachVoiceOption.current,
            // With live voice on, read in the live engine's own voice.
            "engine": engine,
        ], timeout: 10)
        guard let data = Data(base64Encoded: speech.audio) else { throw CocoaError(.coderReadCorrupt) }
        return (data, speech.engine ?? "chirp")
    }

    func sendCoachMessage(
        _ content: String,
        structuredAnswer: [String: Any]? = nil,
        spoken: Bool = false,
        repsCounted: Int? = nil
    ) async {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        #if DEBUG
        if isPreviewSession {
            await sendPreviewCoachMessage(trimmed)
            return
        }
        #endif

        isSending = true
        defer { isSending = false }

        do {
            let now = ISO8601DateFormatter().string(from: Date())
            var data: [String: Any] = [
                "sessionId": sessionId,
                "messageId": "ios_\(Int(Date().timeIntervalSince1970 * 1000))",
                "content": trimmed,
                "timestamp": now,
                "startedAt": now,
                "toolCallIds": [],
                "structuredAnswer": structuredAnswer ?? [:],
                // Spoken turns get short, list-free replies made for the ear.
                "inputMode": spoken ? "live_voice" : "text",
                // How you've asked Coach to talk ("no tips", "calm down").
                "coachTips": UserDefaults.standard.string(forKey: CoachingStyle.tipsKey) ?? CoachingStyle.Tips.full.rawValue,
                "coachTone": UserDefaults.standard.string(forKey: CoachingStyle.toneKey) ?? CoachingStyle.Tone.hype.rawValue,
                // Local calendar date — a chat-driven "yes, just today" keys
                // its override to the user's day, not the server timezone.
                "clientDate": Self.currentDateISO(),
            ]
            // Mid-workout: the exercise you're on, so "this one" means it.
            if let live = liveWorkoutState(repsCounted: repsCounted) { data["liveWorkout"] = live }
            // Rest, heart rate, recent training, how Coach is heard.
            let context = liveCoachContext()
            if !context.isEmpty { data["liveContext"] = context }
            try await callCallable("sendCoachMessage", data: data)
            // The coach was told it may offer a lighter session: once a day.
            if (context["recovery"] as? [String: Any])?["offerLighter"] as? Bool == true { noteLighterOfferCleared() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Where you are in the workout right now, for the coach. Strings are
    /// clipped to what the server accepts (80 characters, 30 exercises).
    func liveWorkoutState(repsCounted: Int? = nil) -> [String: Any]? {
        guard let workout = activeWorkout, let index = currentExerciseIndex,
              workout.exercises.indices.contains(index) else { return nil }
        let exercise = workout.exercises[index]
        func clip(_ s: String) -> String { String(s.prefix(80)) }
        let totalSets = max(1, min(exercise.targetSets, 30))
        var state: [String: Any] = [
            "exercise": clip(exercise.name),
            "exerciseNumber": min(index + 1, 30),
            "setNumber": max(1, min(exercise.completedSetCount + 1, totalSets)),
            "totalSets": totalSets,
            "targetReps": max(0, min(exercise.targetReps, 200)),
            "exercises": workout.exercises.prefix(30).map { clip($0.name) },
        ]
        if !workout.workoutName.isEmpty { state["workoutName"] = clip(workout.workoutName) }
        let weight = workingWeight(for: exercise)
        if weight > 0 { state["weightLb"] = min(weight, 2000) }
        if let repsCounted, repsCounted > 0 { state["repsCountedThisSet"] = min(repsCounted, 200) }
        if WorkoutVoice.isEachSide(exercise) { state["eachSide"] = true }
        return state
    }

    // MARK: - Coach live context (rest, heart rate, rhythm, delivery)

    /// The rest timer, as the workout screen runs it: when this rest
    /// started, how long it was meant to be, and when it ends now.
    private var restStartedAt: Date?
    private var restPlannedSec: Int?
    @Published private(set) var restEndsAt: Date?

    /// The workout screen's rest timer started, changed or ended (nil).
    /// `startedAt`: when the rest really began (the last rep of the set,
    /// which can be a few seconds before the set was closed).
    func noteRest(endsAt: Date?, startedAt: Date? = nil) {
        if let endsAt {
            if restEndsAt == nil {
                let start = min(startedAt ?? Date(), Date())
                restStartedAt = start
                restPlannedSec = Int(endsAt.timeIntervalSince(start).rounded())
                HeartRateHub.shared.noteRest(startedAt: start)
            }
        } else {
            restStartedAt = nil
            restPlannedSec = nil
            HeartRateHub.shared.noteRest(startedAt: nil)
        }
        restEndsAt = endsAt
    }

    /// A timed block the workout screen is running: a cardio block or a hold.
    struct TimedBlock: Equatable {
        let cardio: Bool
        let startedAt: Date
        let plannedSec: Int
    }
    @Published private(set) var timedBlock: TimedBlock?

    /// The workout screen's hold or cardio timer started, or ended (nil).
    func noteTimedBlock(_ block: TimedBlock?) {
        timedBlock = block
    }

    /// The live coach asked for more rest; the workout screen applies it.
    struct RestExtension: Equatable {
        let id = UUID()
        let seconds: Int
    }
    @Published var restExtensionRequest: RestExtension?

    func liveExtendRest(_ args: [String: Any]) -> [String: Any] {
        guard activeWorkout != nil else { return ["ok": false, "error": "no_active_workout"] }
        guard restEndsAt != nil else { return ["ok": false, "error": "not_resting", "hint": "Only while they rest between sets."] }
        let asked = (args["seconds"] as? Int) ?? (args["seconds"] as? Double).map { Int($0) } ?? 30
        let seconds = max(15, min(asked, 180))
        restExtensionRequest = RestExtension(seconds: seconds)
        return ["ok": true, "addedSeconds": seconds]
    }

    /// Everything the coach should know right now besides the exercise
    /// (see CoachContext). Keys mirror LiveCoachContext on the server.
    func liveCoachContext(now: Date = Date()) -> [String: Any] {
        var context: [String: Any] = [:]
        if let workout = activeWorkout {
            var session: [String: Any] = [
                "setsDone": min(workout.exercises.reduce(0) { $0 + $1.completedSetCount }, 300),
            ]
            if let started = Self.parseISO(workout.startedAt) {
                session["minutesIn"] = max(0, min(Int(now.timeIntervalSince(started) / 60), 600))
            }
            if restEndsAt != nil, let restStartedAt {
                session["restElapsedSec"] = max(0, min(Int(now.timeIntervalSince(restStartedAt)), 3600))
                if let restPlannedSec { session["restPlannedSec"] = max(0, min(restPlannedSec, 3600)) }
            }
            if let block = timedBlock {
                let cap = 4 * 3600
                session["timed"] = [
                    "kind": block.cardio ? "cardio" : "hold",
                    "elapsedSec": max(0, min(Int(now.timeIntervalSince(block.startedAt)), cap)),
                    "plannedSec": max(0, min(block.plannedSec, cap)),
                ] as [String: Any]
            }
            context["session"] = session
            let hub = HeartRateHub.shared
            if let heart = CoachContext.heart(hub.latest, zone: hub.zone, peak: hub.sessionPeak, now: now) {
                context["heart"] = heart
            }
        }
        if workoutLogsLoaded || inPreview {
            context["rhythm"] = CoachContext.rhythm(logs: workoutLogs, now: now)
        }
        context["delivery"] = CoachContext.delivery()
        if let switching = switchingContext() { context["switching"] = switching }
        if let recovery = recoveryPayload() { context["recovery"] = recovery }
        return context
    }

    /// The live context as one line for the live voice coach.
    var liveContextNote: String? { CoachContext.voiceNote(liveCoachContext()) }

    func askCoachAboutWorkout(
        dayKey: String,
        exercise: PlannedExercise,
        request: String
    ) async {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let context = [
            "kind": "workout_plan_adjustment",
            "dayKey": dayKey,
            "exerciseName": exercise.name,
            "currentSets": exercise.sets,
            "currentReps": exercise.reps,
            "currentWeight": exercise.weight,
        ] as [String: Any]
        let message = """
        Workout context: \(dayKey), \(exercise.name), currently \(exercise.sets)x\(exercise.reps)\(exercise.weight > 0 ? " at \(Int(exercise.weight)) lb" : " bodyweight").

        \(trimmed)
        """

        await sendCoachMessage(message, structuredAnswer: context)
        selectedTab = .coach
    }

    /// Returns the coach's reply when the answer changed the drafted week.
    @discardableResult
    func sendOnboardingAnswer(
        _ content: String,
        inputMode: CoachInputMode,
        structuredAnswer: [String: Any]? = nil,
        field: String? = nil
    ) async -> String? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || structuredAnswer?.isEmpty == false else { return nil }
        guard !isOnboardingBusy else { return nil }

        isOnboardingBusy = true
        defer { isOnboardingBusy = false }

        struct Reply: Decodable {
            struct Revision: Decodable { let reply: String }
            let revision: Revision?
        }
        do {
            let now = Self.isoString(from: Date())
            var data: [String: Any] = [
                "messageId": "ios_onboarding_\(Int(Date().timeIntervalSince1970 * 1000))",
                "content": trimmed,
                "timestamp": now,
                "inputMode": inputMode.rawValue,
                "structuredAnswer": structuredAnswer ?? [:],
            ]
            // Which answer the words are for, when it isn't the current question.
            if let field { data["field"] = field }
            let result: Reply = try await callCallable("sendOnboardingAnswer", data: data)
            return result.revision?.reply
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func acceptPendingProgramProposal() async {
        guard !isOnboardingBusy, let pendingProgramProposal else { return }

        isOnboardingBusy = true
        defer { isOnboardingBusy = false }

        do {
            try await callCallable("acceptProgramProposal", data: [
                "proposalId": pendingProgramProposal.proposalId,
                "decidedAt": Self.isoString(from: Date()),
            ])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // Backend accept failures arrive as fixed, server-chosen codes (see
    // ACCEPT_ERROR_STATUS in functions/src/index.ts). Before this mapping
    // every one of them surfaced as the literal string "INTERNAL", so a
    // proposal that had simply been replaced by a newer one was
    // indistinguishable from a crash — and the only way to find out was to
    // tap again.
    private static func planAdjustmentErrorMessage(from error: Error) -> String {
        // A callable HttpsError's `message` is what lands in
        // localizedDescription — for the *Http fallback path it's the
        // handler's named error string. Both carry the same codes.
        switch error.localizedDescription {
        case let code where code.contains("proposal_no_longer_pending"):
            return "Coach already replaced this suggestion with a newer one. Check the latest card."
        case let code where code.contains("proposal_not_found"):
            return "That suggestion is no longer available."
        case let code where code.contains("proposal_requires_review"):
            return "This change needs one more detail from you before it can be applied."
        case let code where code.contains("ramp_no_longer_applies"):
            return "This ease-back plan has passed its start date. Ask Coach for a fresh one."
        case let code where code.contains("workout_plan_not_found"),
             let code where code.contains("program_not_ready"):
            return "Your plan isn't ready yet. Try again in a moment."
        case let code where code.contains("proposal_not_yours"):
            return "That suggestion belongs to a different account."
        case let code where code.contains("target_day_not_found"),
             let code where code.contains("patch_not_supported"),
             let code where code.contains("patch_empties_day"):
            // Permanent failures — "try again in a moment" would be a lie
            // that sends the user tapping a button that can never work.
            return "Coach can't apply this suggestion to your current plan. Ask for a fresh one."
        default:
            return "Couldn't apply that change. Try again in a moment."
        }
    }

    // scope: "today" | "rest_of_week" | "going_forward" | "reentry_ramp", or
    // nil to use whatever scope the proposal already carries (e.g. legacy
    // proposals with a single implicit target day, and every ramp — a ramp
    // pins its own scope server-side).
    /// "Not now": marks Coach's pending plan change declined. Rules allow the
    /// owner to move a proposal from pending to rejected and nothing else.
    func declinePendingPlanAdjustmentProposal() async {
        guard let proposal = pendingPlanAdjustmentProposal else { return }
        #if DEBUG
        if isPreviewSession { pendingPlanAdjustmentProposal = nil; return }
        #endif
        guard let userId = user?.uid else { return }
        do {
            try await db.collection("users").document(userId)
                .collection("planAdjustmentProposals").document(proposal.id)
                .updateData(["decision": "rejected", "decidedAt": Self.isoString(from: Date())])
            pendingPlanAdjustmentProposal = nil
        } catch {
            errorMessage = "Couldn't dismiss that. \(error.localizedDescription)"
        }
    }

    func acceptPendingPlanAdjustmentProposal(scope: String? = nil) async {
        guard !isSending, let pendingPlanAdjustmentProposal else { return }

        isSending = true
        defer { isSending = false }
        #if DEBUG
        // Preview: accepting puts a session back on today.
        if isPreviewSession {
            self.pendingPlanAdjustmentProposal = nil
            currentWorkoutPlan = Self.previewPlan
            planChangesAccepted += 1
            return
        }
        #endif

        do {
            var data: [String: Any] = [
                "proposalId": pendingPlanAdjustmentProposal.proposalId,
                "decidedAt": Self.isoString(from: Date()),
                // The user's local calendar date — the backend keys a
                // today-scope override to this, not to the server's timezone.
                "clientDate": Self.currentDateISO(),
            ]
            if let scope {
                data["scope"] = scope
            }
            try await callCallable("acceptPlanAdjustmentProposal", data: data)
            try await refreshCurrentWorkoutPlan()
            planChangesAccepted += 1
        } catch {
            errorMessage = Self.planAdjustmentErrorMessage(from: error)
        }
    }

    // MARK: - Today

    /// Today's planned session (with any just-today adjustment folded in),
    /// or nil on a rest day.
    var todayPlanDay: PlannedWorkoutDay? {
        currentWorkoutPlan?.days.first { $0.dayKey == Self.currentDayKey() && !$0.exercises.isEmpty }
    }

    /// What today's session will actually be when you start it: the plan's
    /// day — or, on a very first session, the shorter starter the server
    /// trims it to (4 lifts, 2 sets each), so the preview never promises 4
    /// sets and starts 2.
    var todayPreviewDay: PlannedWorkoutDay? {
        guard let day = todayPlanDay else { return nil }
        guard todayIsStarter else { return day }
        let starter = day.exercises.filter { $0.sets > 0 }.prefix(4)
            .map { PlannedExercise(name: $0.name, sets: min($0.sets, 2), reps: $0.reps, weight: $0.weight) }
        return PlannedWorkoutDay(dayKey: day.dayKey, name: day.name, muscles: day.muscles, exercises: Array(starter))
    }

    /// Today will start as the first-session starter (same rule as the server).
    var todayIsStarter: Bool {
        guard let day = todayPlanDay else { return false }
        return isNewToTraining && !day.isAdjusted
    }

    /// Today's run, if the plan has one (lifting day or not).
    var todayRun: PlannedRun? {
        currentWorkoutPlan?.days.first { $0.dayKey == Self.currentDayKey() }?.runs.first
    }

    /// There's a plan, and nothing in it today.
    var isRestDay: Bool {
        currentWorkoutPlan != nil && todayPlanDay == nil
    }

    /// The next planned session after today — what "skip my rest day" does.
    var nextPlannedDay: PlannedWorkoutDay? {
        let order = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        guard let days = currentWorkoutPlan?.days, let index = order.firstIndex(of: Self.currentDayKey()) else { return nil }
        for offset in 1...7 {
            let key = order[(index + offset) % 7]
            if let day = days.first(where: { $0.dayKey == key && !$0.exercises.isEmpty }) { return day }
        }
        return nil
    }

    // MARK: - Training history, as the workout brain reads it

    /// This week's days from the training history (dayKey → day), or empty
    /// when the doc is missing or from another week.
    var thisWeekDays: [String: TrainingDay] {
        guard let history = trainingHistory, history.thisWeek.weekStart == Self.currentWeekStartISO() else { return [:] }
        // The doc is rebuilt when a workout finishes, so it can be days old:
        // a planned day that has since passed is missed, and today is today,
        // by the phone's date rather than the doc's.
        let today = Self.currentDateISO()
        var days: [String: TrainingDay] = [:]
        for day in history.calendar where day.date >= history.thisWeek.weekStart {
            var status = day.status
            if day.date < today, status == "planned" || status == "today" { status = "missed" }
            if day.date == today, status == "planned" { status = "today" }
            days[day.dayKey] = TrainingDay(date: day.date, dayKey: day.dayKey, status: status,
                                           name: day.name, sessionId: day.sessionId)
        }
        return days
    }

    /// A workout's already logged today (the history doc, or the logs, which
    /// can be newer than the doc).
    var trainedToday: Bool {
        if workoutLogs.contains(where: { $0.date == Self.currentDateISO() }) { return true }
        guard let today = thisWeekDays[Self.currentDayKey()] else { return false }
        return today.status == "done" || today.status == "extra"
    }

    /// A session to do today in place of a rest day (or on top of the week).
    struct SessionOffer: Equatable {
        let day: PlannedWorkoutDay
        /// Set when it's a session missed earlier this week.
        let missed: MissedSession?

        /// "Thursday's Upper Pull" for a missed one, else the session's name.
        var spokenName: String {
            guard let missed else { return day.name }
            return "\(AppModel.weekdayName(missed.dayKey))'s \(missed.name)"
        }
    }

    /// The most recent session missed this week that doesn't train what was
    /// trained yesterday or today, and is still in the plan.
    var missedSessionOffer: SessionOffer? {
        guard let history = trainingHistory, history.thisWeek.weekStart == Self.currentWeekStartISO(),
              let days = currentWorkoutPlan?.days else { return nil }
        let today = Self.currentDateISO()
        // "Yesterday and today" as of the doc's date: only trust it when the
        // doc is from today or yesterday.
        let fresh = history.today >= Self.isoDate(daysAgo: 1)
        let recent = fresh ? Set(history.recentMuscles.map { $0.lowercased() }) : []
        // Missed per the phone's date (thisWeekDays), most recent first: a
        // stale doc still lists a passed day as planned.
        let missedDays = thisWeekDays.values
            .filter { $0.status == "missed" && $0.date < today }
            .sorted { $0.date > $1.date }
        for missedDay in missedDays {
            guard let day = days.first(where: { $0.dayKey == missedDay.dayKey && !$0.exercises.isEmpty }) else { continue }
            let listed = history.missedThisWeek.first { $0.date == missedDay.date }
            let missed = listed ?? MissedSession(date: missedDay.date, dayKey: missedDay.dayKey,
                                                 name: missedDay.name ?? day.name, muscles: day.muscles)
            let muscles = missed.muscles.isEmpty ? day.muscles : missed.muscles
            if muscles.contains(where: { recent.contains($0.lowercased()) }) { continue }
            return SessionOffer(day: day, missed: missed)
        }
        return nil
    }

    /// What "skip my rest day" does: a missed session first, else the next
    /// planned one.
    var sessionOffer: SessionOffer? {
        missedSessionOffer ?? nextPlannedDay.map { SessionOffer(day: $0, missed: nil) }
    }

    /// The step the history says this lift took since it was last done
    /// (up a step, or a deload), when today's weight is that new weight.
    func weightChange(for exerciseName: String, at weight: Double) -> ProgressionEventModel? {
        guard weight > 0, let history = trainingHistory else { return nil }
        let name = exerciseName.lowercased()
        guard let lift = history.lifts.first(where: { $0.exerciseName.lowercased() == name }),
              let event = lift.events.first,
              ["session_up", "weekly_up", "deload"].contains(event.kind),
              // Since the last time it was done, and not done again today.
              event.date >= lift.lastDate, lift.lastDate < Self.currentDateISO(),
              abs(event.toLb - weight) < 0.5, abs(event.toLb - event.fromLb) >= 0.5
        else { return nil }
        return event
    }

    /// "Thu" → "Thursday".
    nonisolated static func weekdayName(_ dayKey: String) -> String {
        let names = ["Mon": "Monday", "Tue": "Tuesday", "Wed": "Wednesday", "Thu": "Thursday",
                     "Fri": "Friday", "Sat": "Saturday", "Sun": "Sunday"]
        return names[dayKey] ?? dayKey
    }

    /// A logged set anywhere in the session in progress.
    var activeWorkoutHasProgress: Bool {
        activeWorkout?.exercises.contains { $0.completedSets.contains(where: \.completed) } ?? false
    }

    /// Bumped when you accept a plan change, so the coach screen can say
    /// what to do next.
    @Published private(set) var planChangesAccepted = 0

    /// A set marked done by a tap (the workout card's set circles), so the
    /// coach screen does what it does for a counted set: rest, and say so.
    struct TappedSet: Equatable {
        let exerciseIndex: Int
        let setNumber: Int
        let at: Date
    }
    @Published private(set) var tappedSetDone: TappedSet?

    /// The no-backend preview (debug builds only); always false in Release.
    private var inPreview: Bool {
        #if DEBUG
        return isPreviewSession
        #else
        return false
        #endif
    }

    /// Signed up, plan accepted, no workout finished yet: the first session
    /// is a short starter, and it's on offer even on a rest day.
    var isNewToTraining: Bool {
        workoutLogsLoaded && workoutLogs.isEmpty && activeWorkoutIsFirstSessionCandidate
    }

    /// A workout already underway with sets logged isn't "new" any more.
    private var activeWorkoutIsFirstSessionCandidate: Bool {
        activeWorkout == nil || !activeWorkoutHasProgress
    }

    /// The recap for the workout that just ended, once.
    func consumeRecap() -> WorkoutRecap? {
        defer { lastRecap = nil }
        return lastRecap
    }

    func startTodaysWorkout() async {
        await startWorkout(dayKey: Self.currentDayKey())
    }

    func startWorkout(dayKey: String) async {
        guard !isWorkoutBusy else { return }
        isWorkoutBusy = true
        defer { isWorkoutBusy = false }
        // A new workout: no rest running, no heart readings from the last one,
        // no progress card from the last one.
        noteRest(endsAt: nil)
        lastTrainingRecap = nil
        noteTimedBlock(nil)
        HeartRateHub.shared.reset()
        Task { await self.refreshAlternatives(force: false) }
        Task { await self.refreshRecovery() }
        #if DEBUG
        // The preview has no backend: a small local session, enough to walk
        // through starting, teaching and counting.
        if isPreviewSession {
            let now = Self.isoString(from: Date())
            // The plan's own day when there is one — empty on a rest day,
            // as the backend does.
            let planned = currentWorkoutPlan?.days.first { $0.dayKey == dayKey }
            let lifts: [(String, Int, Int, Double)] = planned.map { day in
                day.exercises.map { ($0.name, $0.sets, $0.reps, $0.weight) }
            } ?? [("Goblet Squat", 3, 10, 35), ("Barbell Bench Press", 3, 8, 135), ("KB Swing", 3, 15, 35)]
            activeWorkout = ActiveWorkoutSession(
                userId: "preview", sessionId: "preview-\(UUID().uuidString)", planId: "preview", dayKey: dayKey,
                workoutName: planned?.name ?? "Full Body", status: .active, startedAt: now, updatedAt: now, completedAt: nil,
                exercises: lifts.enumerated().map { index, lift in
                    ActiveWorkoutExercise(exerciseIndex: index, name: lift.0, targetSets: lift.1, targetReps: lift.2,
                                          targetWeight: lift.3,
                                          completedSets: (0..<lift.1).map {
                                              ActiveWorkoutSet(setIndex: $0, completed: false, reps: nil, weight: nil)
                                          },
                                          exerciseDone: false, notes: nil)
                })
            return
        }
        #endif

        do {
            let now = Self.isoString(from: Date())
            let response: StartWorkoutResponse = try await callCallable("startWorkoutSessionCallable", data: [
                    "dayKey": dayKey,
                    "startedAt": now,
                    // Local calendar date — the backend uses it to resolve a
                    // "just today" dailyOverride for the day being started.
                    "clientDate": Self.currentDateISO(),
                    // The first-ever session is a short starter (the server
                    // checks it really is the first).
                    "starter": isNewToTraining,
                ]
            )
            activeWorkout = response.activeWorkout
            VoiceCache.shared.resetBackupVoice()
            // The Peloton moment: MYO opens on the Watch by itself, if there is one.
            startWatchWorkout()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Changing the workout mid-session

    /// The lift you're on: the one you jumped to, else the first not done.
    var currentExerciseIndex: Int? {
        guard let exercises = activeWorkout?.exercises else { return nil }
        if let focus = focusedExerciseIndex, exercises.indices.contains(focus), !exercises[focus].exerciseDone {
            return focus
        }
        return exercises.firstIndex { !$0.exerciseDone }
    }

    func focusExercise(_ index: Int) {
        guard let exercises = activeWorkout?.exercises, exercises.indices.contains(index) else { return }
        focusedExerciseIndex = index
    }

    /// Adds a lift to the end of today's workout. Returns its index.
    @discardableResult
    func addWorkoutExercise(name: String, sets: Int, reps: Int, weight: Double) -> Int? {
        guard var workout = activeWorkout else { return nil }
        let index = workout.exercises.count
        workout.exercises.append(ActiveWorkoutExercise(
            exerciseIndex: index, name: name, targetSets: sets, targetReps: reps, targetWeight: weight,
            completedSets: (0..<sets).map { ActiveWorkoutSet(setIndex: $0, completed: false, reps: nil, weight: nil) },
            exerciseDone: false, notes: nil))
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
        sessionChanges.append("Added \(name), \(sets)×\(reps)\(weight > 0 ? " at \(Self.poundsText(weight)) lb" : "")")
        return index
    }

    /// Adds a cardio block (a bike, a run) to today's workout: one timed
    /// "set" whose reps are seconds, like a plank. Returns its index.
    @discardableResult
    func addCardioBlock(name: String, minutes: Int) -> Int? {
        guard var workout = activeWorkout else { return nil }
        let minutes = max(1, min(minutes, 180))
        let index = workout.exercises.count
        workout.exercises.append(ActiveWorkoutExercise(
            exerciseIndex: index, name: name, targetSets: 1, targetReps: minutes * 60, targetWeight: 0,
            completedSets: [ActiveWorkoutSet(setIndex: 0, completed: false, reps: nil, weight: nil)],
            exerciseDone: false, notes: nil))
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
        sessionChanges.append("Added \(name), \(minutes) min")
        return index
    }

    /// The live coach asked the body to demonstrate a lift.
    struct ShowRequest: Equatable {
        let id = UUID()
        let name: String
    }
    @Published var showExerciseRequest: ShowRequest?

    func liveShow(_ args: [String: Any]) -> [String: Any] {
        let current = currentExerciseIndex.flatMap { activeWorkout?.exercises[$0].name }
        guard let name = (args["exerciseName"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) ?? current else {
            return ["ok": false, "error": "which_exercise"]
        }
        guard ExerciseMotion.match(name) != nil else {
            return ["ok": false, "error": "no_demo_for_this_one", "hint": "Describe it in words instead."]
        }
        showExerciseRequest = ShowRequest(name: name)
        return ["ok": true, "showing": name]
    }

    /// The live coach's swap: `replacementName` in for `exerciseName` (or the
    /// lift you're on), at the weight the swap list suggests for you.
    func liveSwap(_ args: [String: Any]) async -> [String: Any] {
        guard let workout = activeWorkout else { return ["ok": false, "error": "no_active_workout"] }
        guard let replacement = (args["replacementName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !replacement.isEmpty else { return ["ok": false, "error": "replacementName_required"] }
        // "Different workout", "something else": not an exercise. Ask for
        // a real one (find_exercise_swaps) rather than add a lift by that name.
        if replacement.lowercased().range(of: #"^(a |an |another |some )?(different|other|new|alternative|something|anything)( else)?( workout| exercise| one| lift| move)?$"#,
                                          options: .regularExpression) != nil {
            return ["ok": false, "error": "not_an_exercise_name: call find_exercise_swaps and offer real options"]
        }
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter } }
        let named = (args["exerciseName"] as? String).map(key)
        let index = named.flatMap { want in
            workout.exercises.firstIndex { key($0.name) == want }
                ?? workout.exercises.firstIndex { key($0.name).contains(want) || want.contains(key($0.name)) }
        } ?? currentExerciseIndex
        guard let index, workout.exercises.indices.contains(index) else {
            return ["ok": false, "error": "exercise_not_in_workout"]
        }
        let from = workout.exercises[index].name
        var weight = 0.0
        var name = replacement
        if case .loaded(let options) = await fetchSwapOptions(
            exerciseName: from, dayKey: workout.dayKey, sessionId: workout.sessionId, availableEquipment: nil),
           let match = options.first(where: { key($0.name) == key(replacement) })
            ?? options.first(where: { key($0.name).contains(key(replacement)) || key(replacement).contains(key($0.name)) }) {
            weight = match.suggestedWeightLb
            name = match.name
        }
        guard let swapped = swapWorkoutExercise(index, to: name, weight: weight) else {
            return ["ok": false, "error": "swap_failed"]
        }
        if swapped != index || currentExerciseIndex == index { focusedExerciseIndex = swapped }
        return ["ok": true, "swapped": from, "to": name, "weightLb": weight,
                "note": weight > 0 ? "Starting weight set." : "No starting weight known: they pick one."]
    }

    // MARK: - Switching the whole session

    /// Fetches the swap/alternatives bank for the plan and keeps it on disk.
    /// `force` skips the one-minute throttle (the plan just changed).
    func refreshAlternatives(force: Bool) async {
        #if DEBUG
        if isPreviewSession { return }
        #endif
        guard let userId = Auth.auth().currentUser?.uid else { return }
        if alternativesBank == nil { alternativesBank = SessionBank.load(userId: userId) }
        if alternativesRefreshing { return }
        if !force, let last = alternativesRefreshedAt, Date().timeIntervalSince(last) < 60 { return }
        alternativesRefreshing = true
        defer { alternativesRefreshing = false }
        do {
            let response: SessionAlternativesResponse = try await callCallable(
                "getSessionAlternativesCallable", data: ["clientDate": Self.currentDateISO()])
            alternativesBank = response.bank
            alternativesRefreshedAt = Date()
            alternativesStale = false
            SessionBank.save(response.bank, userId: userId)
        } catch {
            // The cached bank stays; it's still right for everything but a brand-new plan.
            AudioHub.log("alternatives refresh failed: \(error.localizedDescription)")
        }
    }

    /// Banked swaps for a lift in today's workout (or the plan), if any.
    func bankedSwaps(for exerciseName: String?) -> [ExerciseSwapOption]? {
        let name = exerciseName.flatMap { $0.isEmpty ? nil : $0 }
            ?? currentExerciseIndex.flatMap { activeWorkout?.exercises[$0].name }
        guard let name else { return nil }
        return SessionBank.swaps(in: alternativesBank, dayKey: activeWorkout?.dayKey, exerciseName: name,
                                 excluding: activeWorkout?.exercises.map(\.name) ?? [])
    }

    /// Today's banked alternatives, best fit first.
    var todaysAlternatives: [SessionAlternative] {
        alternativesBank?.day(activeWorkout?.dayKey ?? Self.currentDayKey())?.sessions ?? []
    }

    /// What the coach needs to switch the session (LiveCoachContext.switching).
    func switchingContext() -> [String: Any]? {
        guard let bank = alternativesBank else { return nil }
        var switching: [String: Any] = ["mainStyle": bank.mainStyle.rawValue, "addOnAsked": addOnAsked]
        if let addOn = bank.addOn {
            switching["addOn"] = ["style": addOn.style.rawValue, "equipment": addOn.equipment, "minutes": min(max(addOn.minutes, 1), 60)]
        }
        let options = todaysAlternatives.prefix(6).map { ["id": $0.id, "kind": $0.kind.rawValue, "minutes": min(max($0.minutes, 1), 240)] as [String: Any] }
        if !options.isEmpty { switching["options"] = Array(options) }
        if let replaced = sessionReplacement { switching["switchedTo"] = replaced.kind.rawValue }
        return switching
    }

    /// The live coach's replace_session.
    func liveReplaceSession(_ args: [String: Any]) async -> [String: Any] {
        guard let kind = (args["kind"] as? String).flatMap(SessionKind.init(rawValue:)) else {
            return ["ok": false, "error": "kind_required"]
        }
        let minutes = (args["minutes"] as? Int) ?? (args["minutes"] as? Double).map { Int($0) }
        return await replaceSession(kind: kind, minutes: minutes, alternativeId: args["alternativeId"] as? String, offerAddOn: nil)
    }

    /// Switches today's session for `kind`: a banked alternative when there
    /// is one, else a timed block of it. Sets already done stay logged.
    /// Starts today's workout first when none is running. `offerAddOn` nil
    /// decides here (live voice); the text coach's server already decided.
    func replaceSession(kind: SessionKind, minutes: Int?, alternativeId: String?, offerAddOn: Bool?) async -> [String: Any] {
        if activeWorkout == nil, alternativesBank != nil { await startWorkout(dayKey: Self.currentDayKey()) }
        guard var workout = activeWorkout else { return ["ok": false, "error": "no_active_workout"] }
        guard let bank = alternativesBank else {
            return ["ok": false, "error": "no_alternatives_yet", "hint": "Nothing is banked on the phone yet. Suggest they swap exercises one at a time for now."]
        }
        let sessions = bank.day(workout.dayKey)?.sessions ?? []
        let info = bank.kinds.first { $0.kind == kind }
        let banked = sessions.first { $0.id == alternativeId && $0.kind == kind } ?? sessions.first { $0.kind == kind }
        let alternative: SessionAlternative
        if let banked {
            alternative = SessionBank.resized(banked, minutes: minutes)
        } else if let info, let item = info.timedItem {
            // Not banked for today (yoga on a lifting day): one timed block,
            // as long as they said, else as long as the planned session.
            let length = minutes ?? sessions.first { $0.items.count == 1 && $0.items[0].timed }?.minutes
                ?? max(10, workout.exercises.reduce(0) { $0 + $1.targetSets } * 5 / 2)
            alternative = SessionAlternative(id: "\(workout.dayKey)_\(kind.rawValue)", kind: kind, style: info.style,
                                             activity: info.activity, title: item, minutes: length,
                                             items: [BankedItem(name: item, sets: 1, reps: length * 60, weight: 0, timed: true)])
        } else if kind == .shorter, let info {
            let left = workout.exercises.filter { !$0.exerciseDone && $0.completedSetCount == 0 }
            let keep = left.prefix(max(1, (left.count + 1) / 2))
            alternative = SessionAlternative(id: "\(workout.dayKey)_shorter", kind: kind, style: info.style, activity: info.activity,
                                             title: workout.workoutName, minutes: minutes ?? 0,
                                             items: keep.map { BankedItem(name: $0.name, sets: $0.targetSets, reps: $0.targetReps, weight: $0.targetWeight, timed: ExerciseKnowledge.isTimed($0.name)) })
        } else {
            return ["ok": false, "error": "not_banked_for_today", "options": sessions.map { ["id": $0.id, "kind": $0.kind.rawValue] }]
        }

        // What's been done stays logged; everything not started is replaced.
        let done = workout.exercises.filter { $0.completedSetCount > 0 }.map { exercise -> ActiveWorkoutExercise in
            var kept = exercise
            kept.completedSets = exercise.completedSets.filter(\.completed)
            kept.targetSets = kept.completedSets.count
            kept.exerciseDone = true
            return kept
        }
        let reindexed = done.enumerated().map { index, exercise in
            ActiveWorkoutExercise(exerciseIndex: index, name: exercise.name, targetSets: exercise.targetSets,
                                  targetReps: exercise.targetReps, targetWeight: exercise.targetWeight,
                                  completedSets: exercise.completedSets, exerciseDone: true, notes: exercise.notes)
        }
        workout.exercises = reindexed + SessionBank.exercises(alternative.items, from: reindexed.count)
        workout.updatedAt = Self.isoString(from: Date())
        skippedExercises = []
        // When lifting was done first, Health gets it as its own workout up to now.
        let switchedAt = reindexed.isEmpty ? nil : (sessionReplacement?.switchedAt ?? Self.isoString(from: Date()))
        sessionReplacement = SessionReplacement(kind: alternative.kind, style: alternative.style,
                                                activity: alternative.activity, title: alternative.title,
                                                switchedAt: switchedAt)
        activeWorkout = workout
        // Not a sessionChanges entry: a one-day switch isn't something to keep in the plan.
        focusedExerciseIndex = reindexed.count

        let offer: Bool
        if let offerAddOn { offer = offerAddOn } else {
            offer = !addOnAsked && bank.addOn != nil && alternative.style != bank.mainStyle
        }
        var result: [String: Any] = ["ok": true, "switchedTo": alternative.title, "kind": alternative.kind.rawValue,
                                     "minutes": alternative.minutes, "items": alternative.items.map(\.name)]
        if offer {
            addOnAsked = true
            if offerAddOn == nil, let addOn = bank.addOn {
                result["offerAddOn"] = ["equipment": addOn.equipment, "style": addOn.style.rawValue, "minutes": addOn.minutes]
                result["hint"] = "After confirming, offer this once in a few words. On yes call add_session_add_on; on no, drop it."
            }
        }
        return result
    }

    /// They said yes to the add-on: it goes on the end of today's session.
    func addSessionAddOn() -> [String: Any] {
        guard var workout = activeWorkout else { return ["ok": false, "error": "no_active_workout"] }
        guard let addOn = alternativesBank?.addOn, !addOn.items.isEmpty else { return ["ok": false, "error": "no_add_on"] }
        addOnAsked = true
        let first = workout.exercises.count
        workout.exercises += SessionBank.exercises(addOn.items, from: first)
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
        return ["ok": true, "added": addOn.items.map(\.name), "minutes": addOn.minutes]
    }

    /// Applies the phone actions on recent coach replies, each once.
    private func applyNewClientActions() async {
        let recent = messages.filter {
            $0.role == .coach && !$0.clientActions.isEmpty && $0.status == .complete
                && Date().timeIntervalSince($0.timestamp) < 10 * 60
                && !appliedClientActionIds.contains($0.id)
        }
        for message in recent {
            appliedClientActionIds.append(message.id)
            appliedClientActionIds = Array(appliedClientActionIds.suffix(50))
            UserDefaults.standard.set(appliedClientActionIds, forKey: "coach.appliedClientActions")
            for action in message.clientActions {
                switch action.type {
                case .replaceSession:
                    guard let kind = action.kind else { continue }
                    _ = await replaceSession(kind: kind, minutes: action.minutes, alternativeId: action.alternativeId,
                                             offerAddOn: action.offeredAddOn)
                case .addSessionAddOn:
                    _ = addSessionAddOn()
                case .setWeight, .askWeight:
                    // The text coach's set_workout_weight (AppModel+WorkoutWeight).
                    if let weight = action.weight { applyWorkoutAction(weight) }
                }
            }
        }
    }

    /// Replaces a lift with another, keeping its sets and reps. If sets were
    /// already done on the old lift they stay logged with it, and the new
    /// lift takes over only the sets left. Returns the new lift's index.
    @discardableResult
    func swapWorkoutExercise(_ index: Int, to name: String, weight: Double) -> Int? {
        guard var workout = activeWorkout, workout.exercises.indices.contains(index) else { return nil }
        let old = workout.exercises[index]
        let done = old.completedSets.filter(\.completed)
        let wasCurrent = currentExerciseIndex == index
        let target: Int
        if done.isEmpty {
            workout.exercises[index].name = name
            workout.exercises[index].targetWeight = weight
            workout.exercises[index].completedSets = (0..<old.targetSets).map {
                ActiveWorkoutSet(setIndex: $0, completed: false, reps: nil, weight: nil)
            }
            workout.exercises[index].exerciseDone = false
            target = index
        } else {
            workout.exercises[index].completedSets = done.enumerated().map { position, set in
                var kept = set
                kept = ActiveWorkoutSet(setIndex: position, completed: kept.completed, reps: kept.reps, weight: kept.weight)
                return kept
            }
            workout.exercises[index].targetSets = done.count
            workout.exercises[index].exerciseDone = true
            // Every set already done: the swap is a fresh lift at full sets.
            let left = old.targetSets > done.count ? old.targetSets - done.count : old.targetSets
            target = workout.exercises.count
            workout.exercises.append(ActiveWorkoutExercise(
                exerciseIndex: target, name: name, targetSets: left, targetReps: old.targetReps,
                targetWeight: weight,
                completedSets: (0..<left).map { ActiveWorkoutSet(setIndex: $0, completed: false, reps: nil, weight: nil) },
                exerciseDone: false, notes: nil))
            if wasCurrent { focusedExerciseIndex = target }
        }
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
        sessionChanges.append("Swapped \(old.name) for \(name)")
        return target
    }

    /// The same lift done another way (seated, kneeling): only the name
    /// changes. Sets done, sets left and the weight all carry over.
    func renameWorkoutExercise(_ index: Int, to name: String) {
        guard var workout = activeWorkout, workout.exercises.indices.contains(index) else { return }
        let old = workout.exercises[index].name
        guard old != name else { return }
        workout.exercises[index].name = name
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
        sessionChanges.append("Switched \(old) to \(name)")
    }

    /// Skips a lift today: it's crossed off and left out of the log.
    func skipWorkoutExercise(_ index: Int) {
        guard var workout = activeWorkout, workout.exercises.indices.contains(index) else { return }
        workout.exercises[index].exerciseDone = true
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
        skippedExercises.insert(index)
        if focusedExerciseIndex == index { focusedExerciseIndex = nil }
        sessionChanges.append("Skipped \(workout.exercises[index].name)")
    }

    /// New sets and/or reps for a lift; sets already done are kept.
    func setWorkoutTargets(_ index: Int, sets: Int?, reps: Int?) {
        guard var workout = activeWorkout, workout.exercises.indices.contains(index) else { return }
        var exercise = workout.exercises[index]
        let before = "\(exercise.targetSets)×\(exercise.targetReps)"
        if let reps, reps > 0 { exercise.targetReps = reps }
        if let sets, sets > 0 {
            exercise.targetSets = sets
            if exercise.completedSets.count < sets {
                exercise.completedSets += (exercise.completedSets.count..<sets).map {
                    ActiveWorkoutSet(setIndex: $0, completed: false, reps: nil, weight: nil)
                }
            } else {
                // Drop open sets past the new count; never drop a done one.
                let keep = max(sets, (exercise.completedSets.lastIndex(where: \.completed) ?? -1) + 1)
                exercise.completedSets = Array(exercise.completedSets.prefix(keep))
            }
        }
        exercise.exerciseDone = !exercise.completedSets.isEmpty && exercise.completedSets.allSatisfy(\.completed)
        workout.exercises[index] = exercise
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
        sessionChanges.append("\(exercise.name): \(exercise.targetSets)×\(exercise.targetReps) instead of \(before)")
    }

    private static func poundsText(_ weight: Double) -> String {
        weight.rounded() == weight ? String(Int(weight)) : String(format: "%.1f", weight)
    }

    /// "Keep them": Coach turns today's changes into a plan update for you
    /// to approve, the same way any plan change works.
    func keepSessionChanges() async {
        let changes = pendingSessionChanges
        pendingSessionChanges = []
        guard !changes.isEmpty else { return }
        let list = changes.joined(separator: "; ")
        await sendCoachMessage("Keep these changes from today's workout in my plan from now on: \(list).", spoken: true)
    }

    func dismissSessionChanges() {
        pendingSessionChanges = []
    }

    func toggleWorkoutSet(exerciseIndex: Int, setIndex: Int) {
        guard var workout = activeWorkout,
              workout.exercises.indices.contains(exerciseIndex),
              workout.exercises[exerciseIndex].completedSets.indices.contains(setIndex)
        else { return }

        workout.exercises[exerciseIndex].completedSets[setIndex].completed.toggle()

        // Stamp what was lifted at the moment the set is marked done. Without
        // this the set carries no weight or reps, finishWorkoutSession writes
        // `loadKg: undefined`, and progress/build.ts skips the set entirely —
        // which is why tonnage and the e1RM chart have always been empty.
        // Falling back to the prescription is the honest default: it is what
        // the user was told to lift, and it is what they lifted unless they
        // said otherwise via the weight control.
        if workout.exercises[exerciseIndex].completedSets[setIndex].completed {
            let exercise = workout.exercises[exerciseIndex]
            if workout.exercises[exerciseIndex].completedSets[setIndex].weight == nil {
                workout.exercises[exerciseIndex].completedSets[setIndex].weight = exercise.targetWeight
            }
            if workout.exercises[exerciseIndex].completedSets[setIndex].reps == nil {
                workout.exercises[exerciseIndex].completedSets[setIndex].reps = exercise.targetReps
            }
        }

        let allSetsDone = workout.exercises[exerciseIndex].completedSets.allSatisfy(\.completed)
        workout.exercises[exerciseIndex].exerciseDone = allSetsDone
        workout.updatedAt = Self.isoString(from: Date())
        let nowDone = workout.exercises[exerciseIndex].completedSets[setIndex].completed
        activeWorkout = workout
        if nowDone {
            tappedSetDone = TappedSet(exerciseIndex: exerciseIndex,
                                      setNumber: workout.exercises[exerciseIndex].completedSetCount, at: Date())
        }
    }

    /// Marks the next open set of an exercise done with the reps actually
    /// done (counted out loud) at the current working weight. Returns the
    /// set number completed (1-based), or nil if every set was already done.
    @discardableResult
    func completeNextSet(exerciseIndex: Int, reps: Int) -> Int? {
        guard var workout = activeWorkout,
              workout.exercises.indices.contains(exerciseIndex),
              let setIndex = workout.exercises[exerciseIndex].completedSets.firstIndex(where: { !$0.completed })
        else { return nil }
        let weight = workingWeight(for: workout.exercises[exerciseIndex])
        workout.exercises[exerciseIndex].completedSets[setIndex].completed = true
        workout.exercises[exerciseIndex].completedSets[setIndex].reps = max(1, reps)
        workout.exercises[exerciseIndex].completedSets[setIndex].weight = weight
        workout.exercises[exerciseIndex].exerciseDone =
            workout.exercises[exerciseIndex].completedSets.allSatisfy(\.completed)
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
        return setIndex + 1
    }

    // MARK: One side at a time (single-arm rows, split squats)

    /// Stores both sides of a logged set; its `reps` becomes the fewer, so
    /// progress never credits reps one side didn't do.
    func recordSides(exerciseIndex: Int, setNumber: Int, left: Int?, right: Int?) {
        let setIndex = setNumber - 1
        guard var workout = activeWorkout,
              workout.exercises.indices.contains(exerciseIndex),
              workout.exercises[exerciseIndex].completedSets.indices.contains(setIndex) else { return }
        let counted = [left, right].compactMap { $0 }
        guard let fewest = counted.min() else { return }
        workout.exercises[exerciseIndex].completedSets[setIndex].leftReps = left.map { max(0, $0) }
        workout.exercises[exerciseIndex].completedSets[setIndex].rightReps = right.map { max(0, $0) }
        workout.exercises[exerciseIndex].completedSets[setIndex].reps = max(1, fewest)
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
    }

    /// "10 reps each side": count this lift a side at a time from now on.
    func setEachSide(_ exerciseIndex: Int, _ on: Bool) {
        guard var workout = activeWorkout, workout.exercises.indices.contains(exerciseIndex) else { return }
        workout.exercises[exerciseIndex].eachSide = on
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
    }

    /// The weight the user is actually working at for this exercise.
    ///
    /// Applies to every set not already logged; sets already marked done keep
    /// what they were completed at, because changing them would rewrite
    /// history the user didn't ask to change. Clamped to a sane range —
    /// PlannedExercise/WorkoutLog reject negatives, and a fat-fingered 4000 is
    /// worse than useless in an e1RM series.
    func setWorkoutExerciseWeight(exerciseIndex: Int, weight: Double) {
        guard var workout = activeWorkout,
              workout.exercises.indices.contains(exerciseIndex)
        else { return }

        let clamped = min(max(weight, 0), 2000)
        workout.exercises[exerciseIndex].completedSets = workout.exercises[exerciseIndex].completedSets.map { set in
            guard !set.completed else { return set }
            var next = set
            next.weight = clamped
            return next
        }
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
    }

    /// "I did it with 50": the sets already done were at this weight, and the
    /// ones left are too.
    func setDoneSetsWeight(exerciseIndex: Int, weight: Double) {
        guard var workout = activeWorkout,
              workout.exercises.indices.contains(exerciseIndex)
        else { return }
        let clamped = min(max(weight, 0), 2000)
        workout.exercises[exerciseIndex].completedSets = workout.exercises[exerciseIndex].completedSets.map { set in
            var next = set
            next.weight = clamped
            return next
        }
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
    }

    /// Weight currently staged for the next set of this exercise — what the
    /// stepper shows. Falls back to the prescription before any edit.
    func workingWeight(for exercise: ActiveWorkoutExercise) -> Double {
        exercise.completedSets.first(where: { !$0.completed })?.weight
            ?? exercise.completedSets.last(where: { $0.completed })?.weight
            ?? exercise.targetWeight
    }

    func toggleExerciseDone(exerciseIndex: Int) {
        guard var workout = activeWorkout,
              workout.exercises.indices.contains(exerciseIndex)
        else { return }

        workout.exercises[exerciseIndex].exerciseDone.toggle()
        if workout.exercises[exerciseIndex].exerciseDone {
            workout.exercises[exerciseIndex].completedSets = workout.exercises[exerciseIndex].completedSets.map { set in
                var next = set
                next.completed = true
                return next
            }
        }
        workout.updatedAt = Self.isoString(from: Date())
        activeWorkout = workout
    }

    /// A workout started on an earlier day and never finished.
    var activeWorkoutIsLeftover: Bool {
        guard let started = activeWorkout?.startedAt else { return false }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = f.date(from: started) ?? ISO8601DateFormatter().date(from: started) else { return false }
        // Not touched for four hours — you're not still in it. (Not "started
        // another day": a workout that runs past midnight is still going.)
        let touched = activeWorkout.flatMap { f.date(from: $0.updatedAt) ?? ISO8601DateFormatter().date(from: $0.updatedAt) } ?? date
        return Date().timeIntervalSince(max(date, touched)) > 4 * 3600
    }

    /// Throws away the unfinished workout — nothing is logged.
    func discardActiveWorkout() async {
        guard !isWorkoutBusy, let workout = activeWorkout else { return }
        isWorkoutBusy = true
        defer { isWorkoutBusy = false }
        #if DEBUG
        if isPreviewSession { activeWorkout = nil; return }
        #endif
        do {
            let _: EmptyFunctionResponse = try await callCallable(
                "abandonWorkoutSessionCallable", data: ["sessionId": workout.sessionId])
            discardWatchWorkout(sessionId: workout.sessionId)
            activeWorkout = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func finishActiveWorkout() async {
        guard !isWorkoutBusy, let activeWorkout else { return }
        isWorkoutBusy = true
        defer { isWorkoutBusy = false }
        let changes = sessionChanges
        // Skipped lifts with nothing done aren't part of what you did.
        let performed = activeWorkout.exercises.filter {
            !skippedExercises.contains($0.exerciseIndex) || $0.completedSets.contains(where: \.completed)
        }
        lastWorkoutStartedAt = Self.parseISO(activeWorkout.startedAt)
        #if DEBUG
        if isPreviewSession {
            let sets = performed.reduce(0) { $0 + $1.completedSetCount }
            lastRecap = WorkoutRecap(lines: ["\(performed.count) moves, \(sets) sets."], firstWorkout: workoutLogs.isEmpty)
            // A sample card, enough to see it: the first lift with a weight goes up one step.
            let lifted = performed.first { $0.targetWeight > 0 }
            lastTrainingRecap = TrainingRecapModel(
                records: [], nextWeights: lifted.map {
                    [TrainingRecapModel.NextWeight(exerciseName: $0.name, fromLb: $0.targetWeight,
                                                   toLb: $0.targetWeight + 5, reason: "every rep hit")]
                } ?? [],
                comparedToLast: [], volumeLb: 0, previousVolumeLb: nil, streakWeeks: 2)
            pendingEffortSessionId = activeWorkout.sessionId
            self.activeWorkout = nil
            pendingSessionChanges = changes
            return
        }
        #endif

        do {
            let completedAt = Self.isoString(from: Date())
            var finish: [String: Any] = [
                "sessionId": activeWorkout.sessionId,
                "completedAt": completedAt,
                "clientDate": Self.currentDateISO(),
                "exercises": try Self.jsonObject(from: performed),
            ]
            // Switched for something else: logged as that kind of workout.
            if let replaced = sessionReplacement {
                finish["replacedWith"] = ["kind": replaced.kind.rawValue, "activity": replaced.activity,
                                          "title": String(replaced.title.prefix(80))]
            }
            let response: FinishWorkoutResponse = try await callCallable("finishWorkoutSessionCallable", data: finish)
            // Set before the workout closes: the coach screen reads it the
            // moment activeWorkout goes nil.
            lastRecap = response.recap
            lastTrainingRecap = response.trainingRecap.flatMap { $0.hasNews ? $0 : nil }
            pendingEffortSessionId = activeWorkout.sessionId
            TrainingReminders.shared.markTrainedToday()
            if let start = Self.parseISO(activeWorkout.startedAt), let end = Self.parseISO(completedAt) {
                let id = activeWorkout.sessionId
                if let replaced = sessionReplacement {
                    // A switched session is two workouts in Health, which the
                    // phone saves; the Watch recorded it as one, so its
                    // recording is discarded rather than saved alongside.
                    discardWatchWorkout(sessionId: id)
                    // What was lifted before the switch is strength; the rest is what they switched to.
                    let split = replaced.switchedAt.flatMap(Self.parseISO).flatMap { $0 > start && $0 < end ? $0 : nil }
                    let planned = activeWorkout.workoutName
                    Task {
                        if let split {
                            await HealthSync.shared.saveWorkout(sessionId: id, name: planned, start: start, end: split)
                        }
                        await HealthSync.shared.saveWorkout(sessionId: split == nil ? id : "\(id)-switched", name: replaced.title,
                                                            activity: replaced.activity, start: split ?? start, end: end)
                    }
                } else {
                    // Saved once: by the Watch when it ran this workout, else here.
                    saveFinishedWorkoutToHealth(sessionId: id, name: activeWorkout.workoutName, start: start, end: end)
                }
            }
            self.activeWorkout = response.activeWorkout.status == .active ? response.activeWorkout : nil
            pendingSessionChanges = changes
            // Surface the rebaseline card. Nothing has been written yet —
            // the server only proposes here, and applyBaselineSuggestions is
            // what commits.
            let suggestions = response.baselineSuggestions ?? []
            pendingBaselineSuggestions = suggestions
            baselineSuggestionSessionId = suggestions.isEmpty ? nil : activeWorkout.sessionId
            let repSuggestions = response.repSuggestions ?? []
            pendingRepSuggestions = repSuggestions
            repSuggestionSessionId = repSuggestions.isEmpty ? nil : activeWorkout.sessionId
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// "How did that feel?" — saved on the finished workout's log. The card
    /// goes away either way; the answer is a nice-to-have, not a gate.
    func rateWorkout(_ effort: WorkoutEffort) async {
        guard let sessionId = pendingEffortSessionId else { return }
        pendingEffortSessionId = nil
        #if DEBUG
        if isPreviewSession { return }
        #endif
        do {
            try await callCallable("rateWorkoutSessionCallable", data: [
                "sessionId": sessionId,
                "effort": effort.rawValue,
            ])
        } catch {
            AudioHub.log("effort not saved: \(error.localizedDescription)")
        }
    }

    func skipEffortQuestion() {
        pendingEffortSessionId = nil
    }

    /// The progress card was closed (or a new workout began).
    func dismissTrainingRecap() {
        lastTrainingRecap = nil
    }

    // MARK: - Exercise swaps

    /// Substitutes for `exerciseName` that train the same primary muscles.
    ///
    /// `availableEquipment` distinguishes "no constraint" (nil) from "I have
    /// nothing today" (empty array) — the latter is a real answer and filters
    /// the list to bodyweight movements.
    func fetchSwapOptions(
        exerciseName: String,
        dayKey: String?,
        sessionId: String?,
        availableEquipment: [String]?
    ) async -> SwapOptionsOutcome {
        #if DEBUG
        // The preview session's whole contract is that it touches NO network
        // (see startPreviewSession). Without this the swap sheet fired a real
        // callable, failed, and rendered "nothing matches that equipment" —
        // blaming the user's filter for an unreachable backend.
        if isPreviewSession {
            return .loaded(
                Self.previewSwapOptions(for: exerciseName, availableEquipment: availableEquipment)
            )
        }
        #endif

        // Banked on the phone: instant, and works with no signal. The bank
        // refreshes behind it.
        let banked = availableEquipment == nil
            ? SessionBank.swaps(in: alternativesBank, dayKey: dayKey, exerciseName: exerciseName,
                                excluding: activeWorkout?.exercises.map(\.name) ?? [])
            : nil
        if let banked, !alternativesStale {
            Task { await refreshAlternatives(force: false) }
            return .loaded(banked)
        }

        do {
            var data: [String: Any] = [
                "exerciseName": exerciseName,
                "clientDate": Self.currentDateISO(),
                "limit": 8,
            ]
            if let dayKey { data["dayKey"] = dayKey }
            if let sessionId { data["sessionId"] = sessionId }
            if let availableEquipment { data["availableEquipment"] = availableEquipment }

            let response: SwapOptionsResponse = try await callCallable("getExerciseSwapOptionsCallable", data: data
            )
            return .loaded(response.options)
        } catch {
            // Offline with a stale bank: older options beat none.
            if let banked { return .loaded(banked) }
            // Deliberately NOT surfaced through errorMessage: the sheet is
            // presented above the alert's host view, so the alert would be
            // invisible and the user would just see an empty list. The sheet
            // renders the failure itself, with a retry.
            return .failed
        }
    }

    /// Replaces `exerciseName` with `replacementName` at the requested scope.
    /// Returns true when the swap landed, so the sheet knows to dismiss.
    /// Returns nil on success, or a message to show inline in the swap sheet.
    /// A sheet is presented above the alert's host view, so routing this
    /// through `errorMessage` would show the user nothing at all.
    @discardableResult
    func swapExercise(
        dayKey: String,
        exerciseName: String,
        replacementName: String,
        scope: SwapScope,
        sessionId: String?
    ) async -> String? {
        guard !isSwapBusy else { return nil }
        isSwapBusy = true
        defer { isSwapBusy = false }

        #if DEBUG
        if isPreviewSession {
            return "Preview mode can't change a plan — sign in to swap for real."
        }
        #endif

        do {
            var data: [String: Any] = [
                "dayKey": dayKey,
                "exerciseName": exerciseName,
                "replacementName": replacementName,
                "scope": scope.rawValue,
                "clientDate": Self.currentDateISO(),
            ]
            if let sessionId { data["sessionId"] = sessionId }
            // For a session swap, ship the LIVE session state with the
            // request. Set toggles and weight edits exist only in this
            // process until finish — the server's copy always shows zero
            // completed sets, so a swap computed from it would replace the
            // whole exercise and the response would erase every set the
            // user has already done. Same trust model as finishing: the
            // client's exercises are the record of what happened.
            if scope == .session, let exercises = activeWorkout?.exercises {
                data["exercises"] = try Self.jsonObject(from: exercises)
            }

            let response: SwapExerciseResponse = try await callCallable("swapExerciseCallable", data: data
            )

            if let updated = response.activeWorkout {
                activeWorkout = updated
            }
            // A session-scoped swap deliberately leaves the plan alone, so
            // only the plan-scoped ones need the Train tab refreshed.
            if scope != .session {
                try await refreshCurrentWorkoutPlan()
            }
            return nil
        } catch {
            return Self.swapErrorMessage(from: error)
        }
    }

    /// Commits the rebaseline proposals the user accepted on the finish card.
    func applyBaselineSuggestions(_ suggestions: [BaselineSuggestion]) async {
        guard !suggestions.isEmpty, let sessionId = baselineSuggestionSessionId else { return }
        guard !isWorkoutBusy else { return }
        isWorkoutBusy = true
        defer { isWorkoutBusy = false }

        do {
            try await callCallable("applyExerciseBaselinesCallable", data: [
                    "sessionId": sessionId,
                    "clientDate": Self.currentDateISO(),
                    "baselines": suggestions.map { suggestion in
                        ["exerciseName": suggestion.exerciseName, "weightLb": suggestion.toLb]
                    },
                ]
            )
            try await refreshCurrentWorkoutPlan()
            dismissBaselineSuggestions()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func dismissBaselineSuggestions() {
        pendingBaselineSuggestions = []
        baselineSuggestionSessionId = nil
    }

    /// Makes the rep counts the user kept on the finish card the plan's.
    func applyRepSuggestions(_ suggestions: [RepSuggestion]) async {
        guard !suggestions.isEmpty, let sessionId = repSuggestionSessionId else { return }
        guard !isWorkoutBusy else { return }
        isWorkoutBusy = true
        defer { isWorkoutBusy = false }

        do {
            try await callCallable("applyRepTargetsCallable", data: [
                    "sessionId": sessionId,
                    "reps": suggestions.map { suggestion in
                        ["exerciseName": suggestion.exerciseName, "reps": suggestion.toReps]
                    },
                ]
            )
            try await refreshCurrentWorkoutPlan()
            dismissRepSuggestions()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func dismissRepSuggestions() {
        pendingRepSuggestions = []
        repSuggestionSessionId = nil
    }

    /// The server's swap rejections are contract violations, not user errors —
    /// translate the two the user could plausibly hit into something readable
    /// instead of surfacing `exercise_swap_not_equivalent`.
    private static func swapErrorMessage(from error: Error) -> String {
        let raw = error.localizedDescription
        if raw.contains("exercise_swap_not_equivalent") {
            return "That swap doesn't train the same muscles. Pick one of the suggested options."
        }
        if raw.contains("exercise_swap_target_not_in_day") {
            return "That exercise isn't in this workout anymore. Pull to refresh and try again."
        }
        if raw.contains("active_workout_session_mismatch") || raw.contains("active_workout_not_active") {
            return "This workout is no longer running. Start it again to swap an exercise."
        }
        return raw
    }

    /// Single entry point for every backend call. The Firebase SDK callable
    /// returns `{ok: ..., ...}` payloads that the Decodable models decode.
    private func callCallable(_ name: String, data: [String: Any]) async throws {
        let _: EmptyFunctionResponse = try await callCallable(name, data: data)
    }

    /// Reads what this account may use, handing the backend the phone's
    /// App Store entitlements when it has any (BillingStore gathers them).
    func refreshEntitlement(signedTransactions: [String]) async {
        guard let uid = user?.uid else { return }
        do {
            let response: EntitlementResponse = signedTransactions.isEmpty
                ? try await callCallable("getEntitlementCallable", data: [:], timeout: 20)
                : try await callCallable("syncAppStoreTransactionsCallable",
                                         data: ["signedTransactions": signedTransactions], timeout: 30)
            guard user?.uid == uid else { return }
            entitlement = response.entitlement
        } catch {
            // Offline, or a backend without billing yet: leave things as they are.
        }
    }

    private func callCallable<T: Decodable>(_ name: String, data: [String: Any], timeout: TimeInterval? = nil) async throws -> T {
        // Fail fast with a friendly message instead of an opaque
        // UNAUTHENTICATED from the backend. Also keeps `user` fresh.
        guard let currentUser = Auth.auth().currentUser else {
            throw CoachAuthError.missingFirebaseUser
        }
        user = currentUser

        // The SDK attaches the Auth ID token and App Check token itself —
        // this is the exact pattern deleteAccount has always used.
        let callable = callableFunctions.httpsCallable(name)
        if let timeout { callable.timeoutInterval = timeout }
        let result: HTTPSCallableResult
        do {
            result = try await callable.call(data)
        } catch {
            // The free week ran out while the app was open: re-read the
            // entitlement so the paywall shows instead of a bare error.
            if error.localizedDescription.contains("subscription_required") {
                Task { await BillingStore.shared.refresh() }
            }
            throw error
        }

        // Callables surface the function's return value as
        // `HTTPSCallableResult.data` (an `Any` of JSON-compatible values).
        // Round-trip it through JSONSerialization so the existing Decodable
        // models decode it exactly like an HTTP response body.
        let json = try JSONSerialization.data(withJSONObject: result.data, options: [.fragmentsAllowed])
        return try JSONDecoder().decode(T.self, from: json)
    }

    private func refreshCurrentWorkoutPlan() async throws {
        guard let userId = user?.uid else { return }
        let snapshot = try await db
            .collection("users")
            .document(userId)
            .collection("workoutPlans")
            .document("current")
            .getDocument()

        guard let data = snapshot.data() else {
            currentWorkoutPlan = nil
            return
        }

        currentWorkoutPlan = Self.makeWorkoutPlanSummary(from: data)
    }

    private func listenForCoachMessages(userId: String?) {
        messageListener?.remove()
        messages = []

        guard let userId else { return }

        messageListener = db
            .collection("users")
            .document(userId)
            .collection("coachSessions")
            .document(sessionId)
            .collection("messages")
            .order(by: "serverCreatedAt", descending: false)
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        self?.errorMessage = error.localizedDescription
                        return
                    }

                    self?.messages = snapshot?.documents.compactMap(Self.makeCoachMessage) ?? []
                    self?.noteLighterOfferInReplies()
                    await self?.applyNewClientActions()
                }
            }
    }

    private func listenForOnboardingState(userId: String?) {
        profileListener?.remove()
        onboardingStatus = .notStarted
        profileLoaded = false
        onboardingStep = "goals"
        onboardingMissingFields = []
        onboardingDraft = [:]

        guard let userId else { return }

        profileListener = db
            .collection("users")
            .document(userId)
            .collection("profile")
            .document("current")
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        self?.errorMessage = error.localizedDescription
                        // Don't strand them on the blank loading screen; the alert says what failed.
                        self?.profileLoaded = true
                        return
                    }

                    let data = snapshot?.data() ?? [:]
                    let rawStatus = data["onboardingStatus"] as? String ?? "not_started"
                    self?.onboardingStatus = OnboardingStatus(rawValue: rawStatus) ?? .notStarted
                    self?.profileLoaded = true
                    self?.onboardingStep = data["onboardingStep"] as? String ?? "goals"
                    self?.onboardingMissingFields = data["onboardingMissingFields"] as? [String] ?? []
                    self?.onboardingDraft = data["onboardingDraft"] as? [String: Any] ?? [:]
                    // A training time set elsewhere (onboarding, or told to the
                    // coach) moves the phone's reminders too.
                    if let time = data["preferredTime"] as? String {
                        TrainingReminders.shared.adoptServerTime(time)
                    }
                    // Full profile struct — Preferences view reads from this
                    // and pre-fills its form fields.
                    self?.profile = UserProfile.from(firestoreData: data)
                }
            }
    }

    // MARK: - Preferences / profile editing

    /// Send the entire profile to the upsertProfile callable. The backend
    /// (`functions/src/index.ts:upsertProfile`) validates the payload with
    /// the UserHealthProfile Zod schema and writes to
    /// `users/{uid}/profile/current`. The profile listener picks up the
    /// change and republishes via @Published.
    func upsertProfile(_ next: UserProfile) async {
        guard !isSavingProfile else { return }
        isSavingProfile = true
        defer { isSavingProfile = false }

        do {
            // createdAt/updatedAt are server-owned (injected by the
            // handler); the client never sends them. A "broken App Check
            // token" failure here means the debug token / App Attest
            // registration is missing — there is no auth-only fallback
            // transport any more.
            try await callCallable("upsertProfile", data: next.firestorePayload())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Server-side rebuild of the user's workoutPlans/current doc from
    /// their currently-saved profile. Used after editing days-per-week
    /// or preferredDays — the chat-based onboarding generates the plan
    /// the first time, this lets the user request a fresh one without
    /// re-running onboarding.
    /// Change what onboarding asked (goal, experience, equipment, days,
    /// time). The server saves it and rebuilds the plan when it should; the
    /// listeners bring the new profile and plan back.
    func updateTrainingSetup(_ change: [String: Any]) async -> TrainingSetupResult? {
        #if DEBUG
        if isPreviewSession { return nil }
        #endif
        do {
            return try await callCallable("updateTrainingSetupCallable", data: change)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func regenerateWorkoutPlan() async {
        guard !isWorkoutBusy else { return }
        isWorkoutBusy = true
        defer { isWorkoutBusy = false }

        do {
            try await callCallable("regenerateWorkoutPlan", data: [:])
            // The Firestore listener picks up the new plan and republishes
            // currentWorkoutPlan automatically — no local mutation needed.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func listenForOnboardingMessages(userId: String?) {
        onboardingMessageListener?.remove()
        onboardingMessages = []

        guard let userId else { return }

        onboardingMessageListener = db
            .collection("users")
            .document(userId)
            .collection("coachSessions")
            .document("onboarding")
            .collection("messages")
            .order(by: "serverCreatedAt", descending: false)
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        self?.errorMessage = error.localizedDescription
                        return
                    }

                    self?.onboardingMessages = snapshot?.documents.compactMap(Self.makeCoachMessage) ?? []
                }
            }
    }

    private func listenForPendingProposal(userId: String?) {
        proposalListener?.remove()
        pendingProgramProposal = nil

        guard let userId else { return }

        proposalListener = db
            .collection("users")
            .document(userId)
            .collection("programProposals")
            .whereField("source", isEqualTo: "onboarding")
            .whereField("decision", isEqualTo: "pending")
            .limit(to: 1)
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        self?.errorMessage = error.localizedDescription
                        return
                    }

                    self?.pendingProgramProposal = snapshot?.documents.compactMap(Self.makeProgramProposalSummary).first
                }
            }
    }

    private func listenForPendingPlanAdjustmentProposal(userId: String?) {
        planAdjustmentProposalListener?.remove()
        pendingPlanAdjustmentProposal = nil

        guard let userId else { return }

        planAdjustmentProposalListener = db
            .collection("users")
            .document(userId)
            .collection("planAdjustmentProposals")
            .whereField("decision", isEqualTo: "pending")
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        self?.errorMessage = error.localizedDescription
                        return
                    }

                    self?.pendingPlanAdjustmentProposal = snapshot?.documents
                        .compactMap(Self.makePlanAdjustmentProposalSummary)
                        .sorted(by: { $0.createdAt > $1.createdAt })
                        .first
                }
            }
    }

    private func listenForCurrentWorkoutPlan(userId: String?) {
        workoutPlanListener?.remove()
        currentWorkoutPlan = nil

        guard let userId else { return }

        workoutPlanListener = db
            .collection("users")
            .document(userId)
            .collection("workoutPlans")
            .document("current")
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        self?.errorMessage = error.localizedDescription
                        return
                    }

                    guard let data = snapshot?.data() else {
                        self?.latestWorkoutPlanData = nil
                        self?.currentWorkoutPlan = nil
                        return
                    }

                    // Keep the raw doc: the summary bakes in "today's"
                    // dailyOverride, so it must be re-derivable when the
                    // date changes without waiting for a server write
                    // (see recomputeCurrentWorkoutPlanForToday).
                    self?.latestWorkoutPlanData = data
                    self?.currentWorkoutPlan = Self.makeWorkoutPlanSummary(from: data)
                }
            }
    }

    // Firestore only re-emits on server changes — an app that stays
    // resident across midnight would otherwise keep yesterday's override
    // spliced into the wrong day. Views call this on scenePhase
    // reactivation to re-derive the summary from the cached raw doc.
    func recomputeCurrentWorkoutPlanForToday() {
        guard let latestWorkoutPlanData else { return }
        currentWorkoutPlan = Self.makeWorkoutPlanSummary(from: latestWorkoutPlanData)
        // Back in the app: roll the two-week reminder window forward.
        if !inPreview { Task { await TrainingReminders.shared.reschedule() } }
        // And re-read recovery (throttled), so this morning's sleep is in.
        Task { await refreshRecovery() }
    }

    private func listenForActiveWorkout(userId: String?) {
        activeWorkoutListener?.remove()
        activeWorkout = nil

        guard let userId else { return }

        activeWorkoutListener = db
            .collection("users")
            .document(userId)
            .collection("activeWorkout")
            .document("current")
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        self?.errorMessage = error.localizedDescription
                        return
                    }

                    guard let data = snapshot?.data(),
                          let workout = Self.makeActiveWorkout(from: data),
                          workout.status == .active
                    else {
                        self?.activeWorkout = nil
                        return
                    }

                    guard let self else { return }
                    if self.activeWorkout?.sessionId == workout.sessionId,
                       let mine = self.activeWorkout,
                       let mineTime = Self.parseISO(mine.updatedAt),
                       let serverTime = Self.parseISO(workout.updatedAt),
                       mineTime > serverTime {
                        // Our edits are newer than this snapshot; keep them.
                        return
                    }
                    if self.activeWorkout == nil, let local = self.localCopy(of: workout) {
                        // Relaunched mid-workout: pick up where you left off.
                        self.activeWorkout = local.workout
                        self.sessionChanges = local.changes
                        self.skippedExercises = Set(local.skipped)
                        self.sessionReplacement = local.replacement
                        self.addOnAsked = local.addOnAsked ?? false
                        return
                    }
                    self.activeWorkout = workout
                }
            }
    }

    private func listenForWorkoutLogs(userId: String?) {
        workoutLogListener?.remove()
        workoutLogs = []
        workoutLogsLoaded = false

        guard let userId else { return }

        workoutLogListener = db
            .collection("users")
            .document(userId)
            .collection("workoutLogs")
            .order(by: "date", descending: true)
            .limit(to: 60)
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        self?.errorMessage = error.localizedDescription
                        return
                    }
                    self?.workoutLogs = (snapshot?.documents ?? [])
                        .compactMap { Self.makeWorkoutLogSummary(from: $0.data()) }
                    self?.workoutLogsLoaded = true
                }
            }
    }

    private func listenForProgressSummary(userId: String?) {
        progressListener?.remove()
        progressSummary = nil

        guard let userId else { return }

        progressListener = db
            .collection("users")
            .document(userId)
            .collection("derivedSummaries")
            .document("progress_current")
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        // Deliberately quieter than sibling listeners: progress is an
                        // advisory surface, so a transient stream error keeps the
                        // last-known summary and logs instead of raising errorMessage.
                        NSLog("[IronBoi] Progress summary listener error: \(error.localizedDescription)")
                        return
                    }
                    guard let data = snapshot?.data() else {
                        self?.progressSummary = nil
                        return
                    }
                    self?.progressSummary = Self.makeProgressSummary(from: data)
                }
            }
    }

    private func listenForTrainingHistory(userId: String?) {
        trainingHistoryListener?.remove()
        trainingHistory = nil
        if let token = trainingHistoryForeground { NotificationCenter.default.removeObserver(token) }
        trainingHistoryForeground = nil
        guard let userId else { return }
        // The doc is built for a date: on open, and each time the app comes
        // back, ask the server to rebuild it if it's for another day, so
        // "missed" and "today" (and the once-a-day offer) are right.
        refreshTrainingHistory()
        trainingHistoryForeground = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshTrainingHistory() }
        }
        trainingHistoryListener = db
            .collection("users")
            .document(userId)
            .collection("derivedSummaries")
            .document("training_history")
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        // Advisory, like progress: keep the last copy.
                        NSLog("[IronBoi] Training history listener error: \(error.localizedDescription)")
                        return
                    }
                    self?.trainingHistory = snapshot?.data().flatMap(TrainingHistoryModel.init(firestore:))
                }
            }
    }

    /// Background refresh of the memory brief: the server rebuilds it after
    /// every workout and coach conversation, and each new copy is saved to
    /// disk for the next live session to open with (MemoryBriefCache).
    private func listenForMemoryBrief(userId: String?) {
        memoryBriefListener?.remove()
        guard let userId else { return }
        memoryBriefListener = db
            .collection("users")
            .document(userId)
            .collection("derivedSummaries")
            .document("memory_brief")
            .addSnapshotListener { snapshot, error in
                if let error {
                    // Advisory, like progress: keep the cached copy.
                    NSLog("[IronBoi] Memory brief listener error: \(error.localizedDescription)")
                    return
                }
                guard let data = snapshot?.data(), let brief = MemoryBrief(firestore: data) else { return }
                Task { @MainActor in
                    if MemoryBriefCache.save(brief, userId: userId) {
                        NotificationCenter.default.post(name: MemoryBriefCache.updated, object: brief)
                    }
                }
            }
    }

    private func listenForMemoryFacts(userId: String?) {
        memoryFactListener?.remove()
        memoryFacts = []

        guard let userId else { return }

        // The live cap is 100 facts; soft-deleted ones stay in the collection,
        // so read past the cap and filter client-side.
        memoryFactListener = db
            .collection("users")
            .document(userId)
            .collection("memoryFacts")
            .order(by: "createdAt", descending: true)
            .limit(to: 250)
            .addSnapshotListener { [weak self] snapshot, error in
                Task { @MainActor in
                    if let error {
                        // Advisory surface, like progress: keep the last list.
                        NSLog("[IronBoi] Memory facts listener error: \(error.localizedDescription)")
                        return
                    }
                    self?.memoryFacts = (snapshot?.documents ?? [])
                        .compactMap { MemoryFact.make(id: $0.documentID, data: $0.data()) }
                }
            }
    }

    /// The user's calendar date, YYYY-MM-DD — what a fact's `until` is
    /// compared against.
    var todayISO: String { Self.currentDateISO() }

    /// Keeps a proposed fact. The listener picks up the new state.
    func confirmMemoryFact(_ factId: String) async -> Bool {
        await mutateMemoryFact(callable: "confirmMemoryFact", factId: factId) { fact in
            MemoryFact(id: fact.id, category: fact.category, content: fact.content,
                       source: fact.source, state: "confirmed", happenedOn: fact.happenedOn,
                       until: fact.until, createdAt: fact.createdAt, expiresAt: nil)
        }
    }

    /// Something you told Coach about yourself mid-workout — "my knee
    /// hurts", "stop telling me that", "use a deeper voice" — kept as a
    /// confirmed fact, so every coach (regular and live) knows it next time.
    /// Shows up in the memory screen, where you can remove it. Best-effort:
    /// a failure here never interrupts the workout.
    func rememberFromUser(factId: String, category: String, content: String) {
        let fact = MemoryFact(id: factId, category: category, content: content, source: "user_stated",
                              state: "confirmed", happenedOn: nil, until: nil,
                              createdAt: Date(), expiresAt: nil)
        memoryFacts = memoryFacts.filter { $0.id != factId } + [fact]
        #if DEBUG
        if isPreviewSession { return }
        #endif
        Task {
            do {
                try await callCallable("upsertMemoryFact", data: [
                    "factId": factId, "category": category, "content": content,
                    "source": "user_stated", "confidence": 1,
                ])
            } catch {
                AudioHub.log("remember failed: \(error.localizedDescription)")
            }
        }
    }

    /// Soft-deletes a fact; Coach stops seeing it on the next reply.
    func deleteMemoryFact(_ factId: String) async -> Bool {
        await mutateMemoryFact(callable: "deleteMemoryFact", factId: factId) { _ in nil }
    }

    private func mutateMemoryFact(
        callable: String,
        factId: String,
        preview: (MemoryFact) -> MemoryFact?
    ) async -> Bool {
        #if DEBUG
        if isPreviewSession {
            memoryFacts = memoryFacts.compactMap { $0.id == factId ? preview($0) : $0 }
            return true
        }
        #endif
        do {
            let _: EmptyFunctionResponse = try await callCallable(callable, data: ["factId": factId])
            return true
        } catch {
            errorMessage = "Couldn't update Coach's memory. \(error.localizedDescription)"
            return false
        }
    }

    private static func makeProgressSummary(from data: [String: Any]) -> ProgressSummaryModel? {
        guard
            let adherenceRaw = data["adherence"] as? [String: Any],
            let volumeRaw = data["volume"] as? [String: Any],
            let bodyRaw = data["body"] as? [String: Any]
        else { return nil }

        let points: ([[String: Any]]) -> [ProgressPoint] = { raw in
            raw.compactMap { point in
                guard let date = point["date"] as? String,
                      let value = Self.makeDouble(from: point["value"] ?? point["kg"])
                else { return nil }
                return ProgressPoint(date: date, value: value)
            }
        }

        let lifts = (data["lifts"] as? [[String: Any]] ?? []).compactMap { raw -> ProgressLift? in
            guard let name = raw["exerciseName"] as? String else { return nil }
            return ProgressLift(
                exerciseName: name,
                e1rmSeries: points(raw["e1rmSeries"] as? [[String: Any]] ?? []),
                trendPct: Self.makeDouble(from: raw["trendPct"]) ?? 0
            )
        }

        // Optional on the contract: docs written before the lens slice have
        // no field, and the builder omits it (never []) when there is
        // nothing to frame — either way this parses to [] and the protocol
        // card stays hidden.
        let lensHighlights = (data["lensHighlights"] as? [[String: Any]] ?? [])
            .prefix(3)
            .compactMap { raw -> ProgressLensHighlight? in
                guard let metric = raw["metric"] as? String,
                      let framing = raw["framing"] as? String,
                      !framing.isEmpty
                else { return nil }
                return ProgressLensHighlight(
                    metric: metric,
                    framing: framing,
                    note: raw["note"] as? String ?? ""
                )
            }

        return ProgressSummaryModel(
            computedAt: data["computedAt"] as? String ?? "",
            adherence: ProgressAdherence(
                plannedSessions: adherenceRaw["plannedSessions"] as? Int ?? 0,
                completedSessions: adherenceRaw["completedSessions"] as? Int ?? 0,
                weeklyRate: (adherenceRaw["weeklyRate"] as? [Any] ?? []).compactMap(Self.makeDouble(from:)),
                streakWeeks: adherenceRaw["streakWeeks"] as? Int ?? 0
            ),
            volumeWeeklyTotals: (volumeRaw["weeklyTotals"] as? [Any] ?? []).compactMap(Self.makeDouble(from:)),
            volumeTrend: volumeRaw["trend"] as? String ?? "flat",
            lifts: lifts,
            body: ProgressBody(
                weightSeries: points(bodyRaw["weightSeries"] as? [[String: Any]] ?? []),
                rollingAvgKg: Self.makeDouble(from: bodyRaw["rollingAvgKg"]),
                trendPctPerWeek: Self.makeDouble(from: bodyRaw["trendPctPerWeek"]),
                goalDirection: bodyRaw["goalDirection"] as? String ?? "flat",
                withinSafeBand: bodyRaw["withinSafeBand"] as? Bool ?? true
            ),
            lensHighlights: lensHighlights
        )
    }

    private static func makeWorkoutLogSummary(from data: [String: Any]) -> WorkoutLogSummary? {
        guard let sessionId = data["sessionId"] as? String,
              let utcDate = data["date"] as? String else { return nil }
        // The day it was done where you are: `date` is the UTC day, so an
        // evening workout in the US landed on tomorrow. Older logs lack
        // localDate and keep the UTC day.
        let date = (data["localDate"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? utcDate

        // postSessionNotes is written as "dayKey: workoutName" — take the name.
        let notes = (data["postSessionNotes"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let title: String
        if let range = notes.range(of: ": ") {
            title = String(notes[range.upperBound...])
        } else {
            title = notes.isEmpty ? "Workout" : notes
        }

        let exercises = (data["exercises"] as? [[String: Any]] ?? []).map { ex -> LoggedExercise in
            let sets = (ex["sets"] as? [[String: Any]] ?? []).map { set in
                LoggedSet(reps: set["reps"] as? Int, loadKg: set["loadKg"] as? Double,
                          durationSec: set["durationSec"] as? Int)
            }
            return LoggedExercise(name: ex["name"] as? String ?? "Exercise", sets: sets)
        }

        return WorkoutLogSummary(
            sessionId: sessionId,
            date: date,
            title: title.isEmpty ? "Workout" : title,
            exercises: exercises,
            durationSec: data["durationSec"] as? Int,
            perceivedEffort: data["perceivedEffort"] as? Int
        )
    }

    private static func makeCoachMessage(from document: QueryDocumentSnapshot) -> CoachMessage {
        let data = document.data()
        let rawRole = data["role"] as? String ?? "coach"
        let rawStatus = data["status"] as? String ?? "unknown"
        let timestampString = data["timestamp"] as? String

        let sources = (data["sources"] as? [[String: Any]] ?? []).compactMap { raw -> CoachSource? in
            guard let entryId = raw["entryId"] as? String,
                  let label = raw["label"] as? String else { return nil }
            return CoachSource(
                entryId: entryId,
                label: label,
                title: raw["title"] as? String ?? label,
                url: (raw["sourceUrl"] as? String).flatMap(URL.init(string:))
            )
        }

        return CoachMessage(
            id: document.documentID,
            messageId: data["messageId"] as? String ?? document.documentID,
            role: CoachMessage.Role(rawValue: rawRole) ?? .coach,
            content: data["content"] as? String ?? "",
            status: CoachMessage.Status(rawValue: rawStatus) ?? .unknown,
            timestamp: timestampString.flatMap(Self.parseISODate) ?? Date(),
            riskLevel: data["riskLevel"] as? String,
            sources: sources,
            spokenContent: (data["spokenContent"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            clientActions: (data["clientActions"] as? [[String: Any]] ?? []).compactMap(CoachClientAction.init)
        )
    }

    private static func makeProgramProposalSummary(from document: QueryDocumentSnapshot) -> ProgramProposalSummary? {
        let data = document.data()
        guard
            let proposalId = data["proposalId"] as? String,
            let decision = data["decision"] as? String,
            let profile = data["profile"] as? [String: Any],
            let workoutPlan = data["workoutPlan"] as? [String: Any],
            let days = workoutPlan["days"] as? [String: Any],
            let nutritionTargets = data["nutritionTargets"] as? [String: Any]
        else { return nil }

        return ProgramProposalSummary(
            id: document.documentID,
            proposalId: proposalId,
            decision: decision,
            profile: makeProposalProfileSummary(from: profile),
            workoutDays: makeWorkoutDaySummaries(from: days),
            calories: makeRangeSummary(from: nutritionTargets["calories"]),
            proteinGrams: makeRangeSummary(from: nutritionTargets["proteinGrams"]),
            assumptions: nutritionTargets["assumptions"] as? [String] ?? [],
            safetyNotes: nutritionTargets["safetyNotes"] as? [String] ?? []
        )
    }

    private static func makePlanAdjustmentProposalSummary(from document: QueryDocumentSnapshot) -> PlanAdjustmentProposalSummary? {
        let data = document.data()
        guard
            let proposalId = data["proposalId"] as? String,
            let category = data["category"] as? String,
            let riskLevel = data["riskLevel"] as? String,
            let summary = data["summary"] as? String,
            let rationale = data["rationale"] as? String,
            let createdAt = data["createdAt"] as? String,
            let proposedPlanPatch = data["proposedPlanPatch"] as? [String: Any],
            let patchTitle = proposedPlanPatch["title"] as? String
        else { return nil }

        let appliesTo = data["appliesTo"] as? [String: Any]

        // Model-authored day patches: surface every exercise on the card so
        // the user sees exactly what a yes will write into the plan.
        let dayPatchDetails: [ProposalDayPatchDetail] = (proposedPlanPatch["dayPatches"] as? [[String: Any]] ?? []).compactMap { raw in
            guard
                let dayKey = raw["dayKey"] as? String,
                let replacementDay = raw["replacementDay"] as? [String: Any],
                let name = replacementDay["name"] as? String
            else { return nil }
            let exercises = (replacementDay["exercises"] as? [[String: Any]] ?? []).compactMap { exercise -> String? in
                guard let exerciseName = exercise["name"] as? String else { return nil }
                let sets = exercise["sets"] as? Int ?? 0
                let reps = exercise["reps"] as? Int ?? 0
                let weight = Self.makeDouble(from: exercise["weight"]) ?? 0
                let load = weight > 0 ? " @ \(Int(weight)) lb" : ""
                return "\(exerciseName) · \(sets)×\(reps)\(load)"
            }
            return ProposalDayPatchDetail(dayKey: dayKey, name: name, exerciseLines: exercises)
        }

        // A re-entry ramp carries its materialized sessions as `rampDays`
        // (date-keyed, spanning weeks) rather than `dayPatches` (weekday-keyed,
        // one week). Folded into the same detail list so the card renders every
        // exercise for a ramp too — "60% of normal" is not reviewable content
        // on its own, and the same "approve only what you can see" rule that
        // governs a substitution week governs this.
        let rampDayDetails: [ProposalDayPatchDetail] = (proposedPlanPatch["rampDays"] as? [[String: Any]] ?? []).compactMap { raw in
            guard
                let date = raw["date"] as? String,
                let day = raw["day"] as? [String: Any],
                let name = day["name"] as? String
            else { return nil }
            let exercises = (day["exercises"] as? [[String: Any]] ?? []).compactMap { exercise -> String? in
                guard let exerciseName = exercise["name"] as? String else { return nil }
                let sets = exercise["sets"] as? Int ?? 0
                let reps = exercise["reps"] as? Int ?? 0
                let weight = Self.makeDouble(from: exercise["weight"]) ?? 0
                let load = weight > 0 ? " @ \(Int(weight)) lb" : ""
                return "\(exerciseName) · \(sets)×\(reps)\(load)"
            }
            return ProposalDayPatchDetail(dayKey: date, name: name, exerciseLines: exercises)
        }

        return PlanAdjustmentProposalSummary(
            id: document.documentID,
            proposalId: proposalId,
            category: category,
            riskLevel: riskLevel,
            summary: summary,
            rationale: rationale,
            dayKey: appliesTo?["dayKey"] as? String,
            patchTitle: patchTitle,
            patchType: proposedPlanPatch["type"] as? String ?? "review_only",
            changes: proposedPlanPatch["changes"] as? [String] ?? [],
            dayPatchDetails: dayPatchDetails + rampDayDetails,
            safetyNotes: data["safetyNotes"] as? [String] ?? [],
            sourceCorpusEntryIds: data["sourceCorpusEntryIds"] as? [String] ?? [],
            requiresFollowUp: data["requiresFollowUp"] as? Bool ?? false,
            createdAt: createdAt,
            scope: appliesTo?["scope"] as? String
        )
    }

    private static func makeProposalProfileSummary(from profile: [String: Any]) -> ProposalProfileSummary {
        let schedule = profile["schedule"] as? [String: Any] ?? [:]
        let preferences = profile["preferences"] as? [String: Any] ?? [:]
        return ProposalProfileSummary(
            goals: profile["goals"] as? [String] ?? [],
            ageYears: profile["ageYears"] as? Int,
            sexOrGender: profile["sexOrGender"] as? String,
            heightCm: makeDouble(from: profile["heightCm"]),
            weightKg: makeDouble(from: profile["weightKg"]),
            trainingExperience: profile["trainingExperience"] as? String,
            equipment: profile["equipment"] as? [String] ?? [],
            daysPerWeek: schedule["daysPerWeek"] as? Int,
            sessionLengthMin: schedule["sessionLengthMin"] as? Int,
            trainingFocus: preferences["trainingFocus"] as? String,
            injuriesOrLimitations: profile["injuriesOrLimitations"] as? [String] ?? [],
            dietaryConstraints: profile["dietaryConstraints"] as? [String] ?? []
        )
    }

    private static func makeDouble(from value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    private static func makeWorkoutDaySummaries(from days: [String: Any]) -> [WorkoutDaySummary] {
        let dayOrder = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        return dayOrder.compactMap { dayKey in
            guard let rawDay = days[dayKey] as? [String: Any],
                  let name = rawDay["name"] as? String
            else { return nil }

            let rawExercises = rawDay["exercises"] as? [[String: Any]] ?? []
            return WorkoutDaySummary(
                id: dayKey,
                dayKey: dayKey,
                name: name,
                exerciseNames: rawExercises.compactMap { $0["name"] as? String }
            )
        }
    }

    private static func makeRangeSummary(from value: Any?) -> RangeSummary? {
        guard let raw = value as? [String: Any] else { return nil }
        let minValue = raw["min"] as? Int ?? Int(raw["min"] as? Double ?? 0)
        let maxValue = raw["max"] as? Int ?? Int(raw["max"] as? Double ?? 0)
        guard minValue > 0, maxValue > 0 else { return nil }
        return RangeSummary(min: minValue, max: maxValue, note: raw["note"] as? String)
    }

    private static func makeWorkoutPlanSummary(from data: [String: Any]) -> WorkoutPlanSummary? {
        guard
            let userId = data["userId"] as? String,
            let planId = data["planId"] as? String,
            let days = data["days"] as? [String: Any]
        else { return nil }

        // Temporary plan adjustments land in dailyOverrides keyed by ISO
        // date rather than in `days` (keyed by weekday), so they never bleed
        // into the repeating week. Resolve EVERY weekday card through its
        // next occurrence's override (the same rule the backend uses when
        // starting a workout) — a Wednesday adjustment for Wed→Sun must be
        // visible on those cards, not just today's.
        let dailyOverrides = data["dailyOverrides"] as? [String: Any] ?? [:]
        var resolvedDays = days
        var adjustedDayKeys = Set<String>()
        let today = Self.currentDateISO()
        for dayKey in ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"] {
            let overrideDate = Self.nextOccurrenceISO(of: dayKey, onOrAfter: today)
            if let override = dailyOverrides[overrideDate] {
                resolvedDays[dayKey] = override
                adjustedDayKeys.insert(dayKey)
            }
        }

        return WorkoutPlanSummary(
            userId: userId,
            planId: planId,
            source: data["source"] as? String ?? "coach_generated",
            updatedAt: data["updatedAt"] as? String ?? "",
            days: makePlannedWorkoutDays(from: resolvedDays, adjustedDayKeys: adjustedDayKeys)
        )
    }

    // ISO date (yyyy-MM-dd, Gregorian) of the next occurrence of `dayKey` on
    // or after the given local date — mirrors the backend's
    // nextOccurrenceOfWeekday so client and server agree on which override
    // a weekday card shows.
    private static func nextOccurrenceISO(of dayKey: String, onOrAfter isoDate: String) -> String {
        let order = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        guard let targetIndex = order.firstIndex(of: dayKey) else { return isoDate }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let start = formatter.date(from: isoDate) else { return isoDate }

        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let startWeekday = calendar.component(.weekday, from: start) - 1 // Sun=0
        let daysAhead = (targetIndex - startWeekday + 7) % 7
        guard let target = calendar.date(byAdding: .day, value: daysAhead, to: start) else {
            return isoDate
        }
        return formatter.string(from: target)
    }

    private static func makePlannedWorkoutDays(
        from days: [String: Any],
        adjustedDayKeys: Set<String> = []
    ) -> [PlannedWorkoutDay] {
        let dayOrder = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        return dayOrder.compactMap { dayKey in
            guard
                let rawDay = days[dayKey] as? [String: Any],
                let name = rawDay["name"] as? String
            else { return nil }

            let rawExercises = rawDay["exercises"] as? [[String: Any]] ?? []
            return PlannedWorkoutDay(
                dayKey: dayKey,
                name: name,
                muscles: rawDay["muscles"] as? [String] ?? [],
                exercises: rawExercises.compactMap(makePlannedExercise),
                isAdjusted: adjustedDayKeys.contains(dayKey),
                runs: (rawDay["runs"] as? [[String: Any]] ?? []).compactMap { raw in
                    guard let kind = raw["kind"] as? String else { return nil }
                    return PlannedRun(
                        kind: kind,
                        distanceMi: makeDouble(from: raw["distanceMi"]),
                        durationMin: (raw["durationMin"] as? NSNumber)?.intValue,
                        note: raw["note"] as? String
                    )
                }
            )
        }
    }

    private static func makePlannedExercise(from raw: [String: Any]) -> PlannedExercise? {
        guard
            let name = raw["name"] as? String,
            let sets = raw["sets"] as? Int,
            let reps = raw["reps"] as? Int
        else { return nil }

        return PlannedExercise(
            name: name,
            sets: sets,
            reps: reps,
            weight: makeDouble(from: raw["weight"]) ?? 0
        )
    }

    private static func parseISODate(_ value: String) -> Date? {
        ISO8601DateFormatter().date(from: value)
    }

    private static func isoString(from date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private static func currentDayKey() -> String {
        let weekday = Calendar.current.component(.weekday, from: Date())
        return ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][weekday - 1]
    }

    // Device-local calendar DATE (what day it is for the user), rendered as
    // a Gregorian/ISO string. The explicit iso8601 calendar + POSIX locale
    // matter: a device set to the Buddhist or Japanese calendar would
    // otherwise render e.g. 2569-07-14 and never match the backend's
    // Gregorian override keys. This value is also SENT to the backend
    // (clientDate) so override dates are keyed to the user's day, not the
    // server's timezone.
    private static func currentDateISO() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// This week's Monday (weeks run Monday to Sunday, as the history's do),
    /// as the same kind of ISO date.
    private static func currentWeekStartISO() -> String {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone.current
        let monday = calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: monday)
    }

    /// Rebuilds derivedSummaries/training_history server-side when it's stale
    /// or for another date; the listener picks up the new copy. Quiet on
    /// failure: History just shows the last copy.
    func refreshTrainingHistory() {
        guard user != nil, !inPreview else { return }
        let date = Self.currentDateISO()
        Task {
            do {
                try await callCallable("refreshTrainingHistoryCallable", data: ["clientDate": date])
            } catch {
                NSLog("[IronBoi] Training history refresh failed: \(error.localizedDescription)")
            }
        }
    }

    /// "2026-11-07" for one day ago, on the phone's calendar.
    static func isoDate(daysAgo: Int) -> String {
        let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func jsonObject<T: Encodable>(from value: T) throws -> Any {
        let data = try JSONEncoder().encode(value)
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func makeActiveWorkout(from data: [String: Any]) -> ActiveWorkoutSession? {
        guard
            let userId = data["userId"] as? String,
            let sessionId = data["sessionId"] as? String,
            let dayKey = data["dayKey"] as? String,
            let workoutName = data["workoutName"] as? String,
            let rawStatus = data["status"] as? String,
            let status = ActiveWorkoutSession.Status(rawValue: rawStatus),
            let startedAt = data["startedAt"] as? String,
            let updatedAt = data["updatedAt"] as? String
        else { return nil }

        return ActiveWorkoutSession(
            userId: userId,
            sessionId: sessionId,
            planId: data["planId"] as? String ?? "current",
            dayKey: dayKey,
            workoutName: workoutName,
            status: status,
            startedAt: startedAt,
            updatedAt: updatedAt,
            completedAt: data["completedAt"] as? String,
            exercises: makeActiveWorkoutExercises(from: data["exercises"])
        )
    }

    private static func makeActiveWorkoutExercises(from value: Any?) -> [ActiveWorkoutExercise] {
        guard let rawExercises = value as? [[String: Any]] else { return [] }
        return rawExercises.compactMap { raw in
            guard
                let exerciseIndex = raw["exerciseIndex"] as? Int,
                let name = raw["name"] as? String,
                let targetSets = raw["targetSets"] as? Int,
                let targetReps = raw["targetReps"] as? Int
            else { return nil }

            return ActiveWorkoutExercise(
                exerciseIndex: exerciseIndex,
                name: name,
                targetSets: targetSets,
                targetReps: targetReps,
                targetWeight: raw["targetWeight"] as? Double ?? 0,
                completedSets: makeActiveWorkoutSets(from: raw["completedSets"]),
                exerciseDone: raw["exerciseDone"] as? Bool ?? false,
                notes: raw["notes"] as? String
            )
        }
    }

    private static func makeActiveWorkoutSets(from value: Any?) -> [ActiveWorkoutSet] {
        guard let rawSets = value as? [[String: Any]] else { return [] }
        return rawSets.compactMap { raw in
            guard let setIndex = raw["setIndex"] as? Int else { return nil }
            return ActiveWorkoutSet(
                setIndex: setIndex,
                completed: raw["completed"] as? Bool ?? false,
                reps: raw["reps"] as? Int,
                weight: raw["weight"] as? Double
            )
        }
    }

    private static func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hashedData = SHA256.hash(data: inputData)
        return hashedData.map { String(format: "%02x", $0) }.joined()
    }

    private static func randomNonceString(length: Int = 32) -> String {
        precondition(length > 0)
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var result = ""
        var remainingLength = length

        while remainingLength > 0 {
            var randoms = [UInt8](repeating: 0, count: 16)
            let status = SecRandomCopyBytes(kSecRandomDefault, randoms.count, &randoms)
            precondition(status == errSecSuccess)

            randoms.forEach { random in
                if remainingLength == 0 { return }
                if random < charset.count {
                    result.append(charset[Int(random)])
                    remainingLength -= 1
                }
            }
        }

        return result
    }
}

private struct EmptyFunctionResponse: Decodable {}

private enum CoachAuthError: LocalizedError {
    case missingFirebaseUser
    case invalidFunctionResponse
    case functionFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingFirebaseUser:
            return "Firebase Auth is not ready yet. Sign out, sign back in, then try again."
        case .invalidFunctionResponse:
            return "Coach request failed before Firebase returned a response."
        case .functionFailed(let message):
            return message
        }
    }
}

extension AppModel: ASAuthorizationControllerDelegate {
    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard
            let appleCredential = authorization.credential as? ASAuthorizationAppleIDCredential,
            let identityToken = appleCredential.identityToken,
            let identityTokenString = String(data: identityToken, encoding: .utf8)
        else {
            Task { @MainActor in
                self.errorMessage = "Unable to read Apple identity token."
            }
            return
        }

        Task { @MainActor in
            guard let currentNonce else {
                errorMessage = "Missing Apple sign-in nonce."
                return
            }

            let credential = OAuthProvider.appleCredential(
                withIDToken: identityTokenString,
                rawNonce: currentNonce,
                fullName: appleCredential.fullName
            )

            do {
                _ = try await Auth.auth().signIn(with: credential)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        Task { @MainActor in
            self.errorMessage = error.localizedDescription
        }
    }
}

extension AppModel: ASAuthorizationControllerPresentationContextProviding {
    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow } ?? UIWindow()
        }
    }
}

#if DEBUG
// MARK: - Preview seed data (DEBUG only, never networked)

extension AppModel {
    /// Swap options for the preview session, which has no backend to ask.
    ///
    /// A small hand-seeded mirror of the server catalog covering the preview
    /// plan's own exercises — enough that the swap sheet demonstrates real
    /// behaviour (including the equipment filter) rather than showing an
    /// empty list. The SERVER catalog remains the only authority for a swap
    /// that actually changes a plan; nothing here can be applied.
    static func previewSwapOptions(
        for exerciseName: String,
        availableEquipment: [String]?
    ) -> [ExerciseSwapOption] {
        let all: [String: [ExerciseSwapOption]] = [
            "back squat": [
                .init(name: "Bodyweight Squat", primary: ["Quads", "Glutes"], secondary: ["Hamstrings", "Core"], equipment: ["none"], reason: "Quads + Glutes · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Bulgarian Split Squat", primary: ["Quads", "Glutes"], secondary: ["Hamstrings"], equipment: ["bench"], reason: "Quads + Glutes · bench", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Dumbbell Goblet Squat", primary: ["Quads", "Glutes"], secondary: ["Core"], equipment: ["dumbbell"], reason: "Quads + Glutes · dumbbell · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Step-ups", primary: ["Quads", "Glutes"], secondary: ["Hamstrings", "Calves"], equipment: ["bench"], reason: "Quads + Glutes · bench", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Reverse Lunge", primary: ["Quads", "Glutes"], secondary: ["Hamstrings", "Core"], equipment: ["none"], reason: "Quads + Glutes · no equipment", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Wall Sit", primary: ["Quads"], secondary: ["Glutes", "Core"], equipment: ["none"], reason: "Quads · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
            ],
            "romanian deadlift": [
                .init(name: "Single-leg Romanian Deadlift", primary: ["Hamstrings", "Glutes"], secondary: ["Core"], equipment: ["none"], reason: "Hamstrings + Glutes · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Glute Bridge", primary: ["Glutes"], secondary: ["Hamstrings", "Core"], equipment: ["none"], reason: "Glutes · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Dumbbell Romanian Deadlift", primary: ["Hamstrings", "Glutes"], secondary: ["Erectors"], equipment: ["dumbbell"], reason: "Hamstrings + Glutes · dumbbell · same movement", suggestedWeightLb: 65, weightFromBaseline: false),
                .init(name: "KB Swing", primary: ["Hamstrings", "Glutes"], secondary: ["Core", "Lats"], equipment: ["kettlebell"], reason: "Hamstrings + Glutes · kettlebell · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
            ],
            "walking lunge": [
                .init(name: "Reverse Lunge", primary: ["Quads", "Glutes"], secondary: ["Hamstrings", "Core"], equipment: ["none"], reason: "Quads + Glutes · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Bulgarian Split Squat", primary: ["Quads", "Glutes"], secondary: ["Hamstrings"], equipment: ["bench"], reason: "Quads + Glutes · bench · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Step-ups", primary: ["Quads", "Glutes"], secondary: ["Hamstrings", "Calves"], equipment: ["bench"], reason: "Quads + Glutes · bench · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Bodyweight Squat", primary: ["Quads", "Glutes"], secondary: ["Hamstrings"], equipment: ["none"], reason: "Quads + Glutes · no equipment", suggestedWeightLb: 0, weightFromBaseline: false),
            ],
            "bench press": [
                .init(name: "Push-ups", primary: ["Chest"], secondary: ["Triceps", "Front delts"], equipment: ["none"], reason: "Chest · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Dumbbell Bench Press", primary: ["Chest"], secondary: ["Triceps", "Front delts"], equipment: ["dumbbell", "bench"], reason: "Chest · dumbbell + bench · same movement", suggestedWeightLb: 60, weightFromBaseline: false),
                .init(name: "Dumbbell Floor Press", primary: ["Chest"], secondary: ["Triceps"], equipment: ["dumbbell"], reason: "Chest · dumbbell · same movement", suggestedWeightLb: 60, weightFromBaseline: false),
                .init(name: "Incline Push-ups", primary: ["Chest"], secondary: ["Triceps", "Front delts"], equipment: ["none"], reason: "Chest · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
            ],
            "overhead press": [
                .init(name: "Pike Push-ups", primary: ["Front delts", "Side delts"], secondary: ["Triceps"], equipment: ["none"], reason: "Front delts + Side delts · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Dumbbell Shoulder Press", primary: ["Front delts", "Side delts"], secondary: ["Triceps"], equipment: ["dumbbell"], reason: "Front delts + Side delts · dumbbell · same movement", suggestedWeightLb: 45, weightFromBaseline: false),
                .init(name: "Arnold Press", primary: ["Front delts", "Side delts"], secondary: ["Rear delts"], equipment: ["dumbbell"], reason: "Front delts + Side delts · dumbbell · same movement", suggestedWeightLb: 40, weightFromBaseline: false),
            ],
            "deadlift": [
                .init(name: "Single-leg Romanian Deadlift", primary: ["Hamstrings", "Glutes"], secondary: ["Core"], equipment: ["none"], reason: "Hamstrings + Glutes · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "KB Swing", primary: ["Hamstrings", "Glutes"], secondary: ["Core", "Lats"], equipment: ["kettlebell"], reason: "Hamstrings + Glutes · kettlebell · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
                .init(name: "Glute Bridge", primary: ["Glutes"], secondary: ["Hamstrings"], equipment: ["none"], reason: "Glutes · no equipment · same movement", suggestedWeightLb: 0, weightFromBaseline: false),
            ],
        ]

        let key = exerciseName.lowercased()
        let matches = all[key] ?? all.first { key.contains($0.key) || $0.key.contains(key) }?.value ?? []

        guard let availableEquipment else { return matches }
        let allowed = Set(availableEquipment)
        return matches.filter { option in
            option.equipment.allSatisfy { $0 == "none" || allowed.contains($0) }
        }
    }

    static var previewProfile: UserProfile {
        var p = UserProfile.empty
        p.ageYears = 32
        p.sexOrGender = .male
        p.heightCm = 180
        p.weightKg = 82
        p.goals = [.strength, .muscleGain]
        p.trainingExperience = .intermediate
        p.equipment = ["Barbell", "Dumbbells", "Pull-up bar"]
        p.injuriesOrLimitations = ["Left knee meniscus"]
        p.schedule.daysPerWeek = 4
        p.schedule.sessionLengthMin = 60
        p.preferences.coachingTone = .balanced
        p.preferences.trainingFocus = .strengthConditioning
        return p
    }

    static var previewPlan: WorkoutPlanSummary { previewPlan(restingToday: false) }

    /// `restingToday`: today's day is kept but emptied — a rest day.
    static func previewPlan(restingToday: Bool) -> WorkoutPlanSummary {
        let plan = basePreviewPlan
        guard restingToday else { return plan }
        let today = currentDayKey()
        var days = plan.days.map { day in
            day.dayKey == today ? PlannedWorkoutDay(dayKey: day.dayKey, name: "Rest", muscles: [], exercises: []) : day
        }
        if !days.contains(where: { $0.dayKey == today }) {
            days.append(PlannedWorkoutDay(dayKey: today, name: "Rest", muscles: [], exercises: []))
        }
        return WorkoutPlanSummary(userId: plan.userId, planId: plan.planId, source: plan.source,
                                  updatedAt: plan.updatedAt, days: days)
    }

    private static var basePreviewPlan: WorkoutPlanSummary {
        WorkoutPlanSummary(
            userId: "preview",
            planId: "current",
            source: "preview",
            updatedAt: "2026-06-22",
            days: [
                PlannedWorkoutDay(dayKey: "Mon", name: "Lower Body Strength", muscles: ["Quads", "Glutes", "Hamstrings"], exercises: [
                    PlannedExercise(name: "Back Squat", sets: 5, reps: 5, weight: 225),
                    PlannedExercise(name: "Romanian Deadlift", sets: 3, reps: 8, weight: 185),
                    PlannedExercise(name: "Walking Lunge", sets: 3, reps: 12, weight: 40),
                ]),
                PlannedWorkoutDay(dayKey: "Wed", name: "Upper Push", muscles: ["Chest", "Shoulders", "Triceps"], exercises: [
                    PlannedExercise(name: "Bench Press", sets: 5, reps: 5, weight: 185),
                    PlannedExercise(name: "Overhead Press", sets: 4, reps: 6, weight: 110),
                    PlannedExercise(name: "Incline Dumbbell Press", sets: 3, reps: 10, weight: 60),
                ]),
                PlannedWorkoutDay(dayKey: "Fri", name: "Pull Day", muscles: ["Back", "Biceps"], exercises: [
                    PlannedExercise(name: "Deadlift", sets: 4, reps: 3, weight: 315),
                    PlannedExercise(name: "Pull-up", sets: 4, reps: 8, weight: 0),
                    PlannedExercise(name: "Barbell Row", sets: 3, reps: 10, weight: 155),
                ]),
            ]
        )
    }

    /// Preview has no backend, so the coach answers locally — enough to
    /// exercise the voice loop (listen → think → speak) on the simulator.
    private func sendPreviewCoachMessage(_ content: String) async {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        messages.append(CoachMessage(id: "pu\(stamp)", messageId: "pu\(stamp)", role: .user,
            content: content, status: .complete, timestamp: Date(), riskLevel: nil))
        isSending = true
        try? await Task.sleep(nanoseconds: 1_400_000_000)
        isSending = false
        messages.append(CoachMessage(id: "pc\(stamp)", messageId: "pc\(stamp)", role: .coach,
            content: Self.previewReply(to: content),
            status: .complete, timestamp: Date(), riskLevel: nil))
    }

    /// A few realistic answers for the preview (screenshots, demos); anything
    /// else gets the honest "this is the preview" line.
    private static func previewReply(to content: String) -> String {
        let t = content.lowercased()
        if t.contains("focus") || t.contains("this week") {
            return "Deadlift. It's the lift that's been moving: 315 for 3 last week, and you hit every rep. Keep Tuesday's sets honest, lower slow, and we'll go 320 next week. Everything else is maintenance."
        }
        if t.contains("25 minutes") || t.contains("short on time") || t.contains("in a hurry") {
            return "Keep the deadlift, three sets of five. Drop the rows and the curls, keep two sets of hanging leg raises. That's twenty-two minutes with the warm-up."
        }
        if t.contains("knee") || t.contains("hurt") {
            return "Before we change anything: is it sharp or shooting? Any numbness or tingling? Does it start with a specific movement?"
        }
        return "Got it. You said \u{201C}\(content)\u{201D}. In the real app I'd answer that with your plan in front of me. This is the preview, so I'm just showing you how talking to me feels."
    }

    static var previewMessages: [CoachMessage] {
        let now = Date()
        return [
            CoachMessage(id: "m1", messageId: "m1", role: .user,
                content: "I only slept about 5 hours and my knee feels a little off. Should I still do legs today?",
                status: .complete, timestamp: now.addingTimeInterval(-600), riskLevel: nil),
            CoachMessage(id: "m2", messageId: "m2", role: .coach,
                content: "With that little sleep and the knee talking, let's pull it back today rather than push through. Drop the squat to 3 working sets and skip the lunges. We can make the volume up later in the week without losing the progress.",
                status: .complete, timestamp: now.addingTimeInterval(-560), riskLevel: nil),
            CoachMessage(id: "m3", messageId: "m3", role: .user,
                content: "Okay that works. What should I watch for in the knee?",
                status: .complete, timestamp: now.addingTimeInterval(-300), riskLevel: nil),
            CoachMessage(id: "m4", messageId: "m4", role: .coach,
                content: "Stop the set if you feel sharp pain on the inside of the joint or any catching. A dull ache that fades as you warm up is usually fine. Keep the tempo controlled on the way down — that's where the meniscus complains most.",
                status: .complete, timestamp: now.addingTimeInterval(-260), riskLevel: nil,
                sources: [
                    CoachSource(entryId: "myo_pain_injury_adjustment_v1",
                        label: "MYO reviewed coaching note — pain & injury",
                        title: "Pain and injury workout adjustment rule",
                        url: nil),
                ]),
        ]
    }

    static var previewMemoryFacts: [MemoryFact] {
        let now = Date()
        return [
            MemoryFact(id: "pf1", category: "safety_note",
                       content: "Tweaked my left shoulder last Tuesday, sore on overhead presses",
                       source: "user_stated", state: "confirmed", happenedOn: "2026-06-16", until: nil,
                       createdAt: now.addingTimeInterval(-86_400 * 4), expiresAt: nil),
            MemoryFact(id: "pf2", category: "equipment",
                       content: "Hotel gym with dumbbells only until the 30th",
                       source: "coach_inferred", state: "confirmed", happenedOn: nil, until: "2026-06-30",
                       createdAt: now.addingTimeInterval(-86_400 * 2), expiresAt: nil),
            MemoryFact(id: "pf3", category: "exercise_response",
                       content: "Seems to recover slowly from heavy deadlifts — RPE climbs on day 2",
                       source: "log_derived", state: "proposed", happenedOn: nil, until: nil,
                       createdAt: now.addingTimeInterval(-86_400), expiresAt: now.addingTimeInterval(86_400 * 13)),
            MemoryFact(id: "pf4", category: "preference",
                       content: "Prefers morning sessions before work",
                       source: "user_stated", state: "confirmed", happenedOn: nil, until: nil,
                       createdAt: now.addingTimeInterval(-86_400 * 9), expiresAt: nil),
            MemoryFact(id: "pf5", category: "plan_change",
                       content: "Swapped overhead press for landmine press for the rest of the week (shoulder)",
                       source: "coach_inferred", state: "confirmed", happenedOn: nil, until: nil,
                       createdAt: now.addingTimeInterval(-86_400 * 3), expiresAt: nil),
        ]
    }

    static var previewLogs: [WorkoutLogSummary] {
        [
            WorkoutLogSummary(sessionId: "p1", date: "2026-06-20", title: "Lower Body Strength",
                exercises: [
                    LoggedExercise(name: "Back Squat", sets: Array(repeating: LoggedSet(reps: 5, loadKg: 102), count: 5)),
                    LoggedExercise(name: "Romanian Deadlift", sets: Array(repeating: LoggedSet(reps: 8, loadKg: 84), count: 3)),
                    LoggedExercise(name: "Walking Lunge", sets: Array(repeating: LoggedSet(reps: 12, loadKg: 20), count: 3)),
                ], durationSec: 3300, perceivedEffort: 7),
            WorkoutLogSummary(sessionId: "p2", date: "2026-06-18", title: "Upper Push",
                exercises: [
                    LoggedExercise(name: "Bench Press", sets: Array(repeating: LoggedSet(reps: 5, loadKg: 84), count: 5)),
                    LoggedExercise(name: "Overhead Press", sets: Array(repeating: LoggedSet(reps: 6, loadKg: 50), count: 4)),
                ], durationSec: 2700, perceivedEffort: 6),
            WorkoutLogSummary(sessionId: "p3", date: "2026-06-16", title: "Pull Day",
                exercises: [
                    LoggedExercise(name: "Deadlift", sets: Array(repeating: LoggedSet(reps: 3, loadKg: 140), count: 4)),
                    LoggedExercise(name: "Pull-up", sets: Array(repeating: LoggedSet(reps: 8, loadKg: nil), count: 4)),
                ], durationSec: 3000, perceivedEffort: 8),
        ]
    }
}
#endif
