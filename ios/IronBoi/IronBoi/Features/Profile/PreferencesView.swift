import StoreKit
import SwiftUI

/// The "You" tab — the training Dossier. Cream paper, typewriter labels,
/// brick/ochre selection, sticky save bar. No stock Form chrome.
/// Built to docs/design/myo-you-tab-layout-spec.md.
struct PreferencesView: View {
    /// Live voice: talk to the coach in real time. On by default (it's the
    /// fast voice); off falls back to the regular coach.
    @AppStorage(LiveVoiceSession.defaultsKey) private var liveVoiceBeta = true
    /// "" = the server's default engine; else Gemini Live or OpenAI Realtime.
    @AppStorage(LiveVoiceSession.providerKey) private var liveVoiceProvider = ""
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    /// Training-day nudges — on the phone, not part of the saved profile.
    @ObservedObject private var reminders = TrainingReminders.shared
    @State private var reminderNote: String?
    @State private var showManageSubscription = false
    @State private var showPlans = false

    /// "Free week: 5 days left" / "Subscribed · renews or ends Jan 2".
    static func subscriptionLine(_ entitlement: EntitlementModel) -> String {
        if entitlement.isSubscribed {
            guard let iso = entitlement.expiresAt, let date = AppModel.parseISO(iso) else { return "Subscribed" }
            return "Subscribed · renews or ends \(date.formatted(date: .abbreviated, time: .omitted))"
        }
        if entitlement.isTrial {
            return entitlement.trialDaysLeft == 1 ? "Free week: 1 day left" : "Free week: \(entitlement.trialDaysLeft) days left"
        }
        return "Free week over"
    }
    /// Saving finished workouts to Apple Health — also phone-only.
    @ObservedObject private var health = HealthSync.shared
    @ObservedObject private var strap = HeartStrapConnector.shared
    @State private var healthNote: String?

    // Local editing copy. Seeded from appModel.profile on appear and
    // refreshed if Firestore pushes a new version while we're not editing.
    @State private var draft: UserProfile = .empty
    @State private var newEquipment = ""
    @State private var newInjury = ""
    @State private var newDietaryConstraint = ""
    @State private var newDislikedExercise = ""
    @State private var showRegenerateConfirm = false
    @State private var regenerateMessage: String?
    @State private var lastSaveSucceeded: Bool?
    @State private var saveGeneration = 0
    @State private var contentVisible = false
    #if DEBUG
    @State private var shotPushed = false
    static let shotScreen: String? = ProcessInfo.processInfo.environment["MYO_SCREEN"]
        .flatMap { ["memory", "history"].contains($0) ? $0 : nil }
    #endif
    @State private var showDeleteAccountConfirm = false
    @State private var showStartOverConfirm = false
    @State private var showDeleteAccountFinalConfirm = false
    @AppStorage(CoachVoiceOption.storageKey) private var voiceName = CoachVoiceOption.defaultName
    /// Plays a line when you try a voice.
    @StateObject private var tryVoice = CoachVoice()

    private var hasLocalEdits: Bool { draft != appModel.profile }

    // The four fields that gate a "good first save" (spec §1).
    private var requiredFilled: Int {
        var n = 0
        if draft.ageYears != nil { n += 1 }
        if draft.trainingExperience != nil { n += 1 }
        if draft.schedule.daysPerWeek != nil { n += 1 }
        if draft.schedule.sessionLengthMin != nil { n += 1 }
        return n
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: MyoTheme.Spacing.xl) {
                    // What onboarding asked, editable with the same choices.
                    SetupCard()
                    trainingCard
                    whoYouAreCard
                    goalsCard
                    setupCard
                    coachCard
                    youColorCard
                    paperCard
                    limitsCard
                    MemorySummaryCard()
                    // Social prototype: draws nothing unless the flag is on.
                    SocialCard()
                    regenerateCard
                    accountCard
                }
                .padding(.horizontal, MyoTheme.Spacing.md)
                .padding(.top, MyoTheme.Spacing.lg)
                .padding(.bottom, MyoTheme.Spacing.md)
                .opacity(contentVisible ? 1 : 0)
            }
            .background(PaperBackground())
            .scrollDismissesKeyboard(.interactively)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { EmptyView() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                        .tint(MyoTheme.Colors.ink)
                }
            }
            .safeAreaInset(edge: .top) { header }
            .safeAreaInset(edge: .bottom) { saveBar }
            .onAppear {
                draft = appModel.profile
                withAnimation(.easeOut(duration: 0.2)) { contentVisible = true }
                #if DEBUG
                if Self.shotScreen != nil { shotPushed = true }
                #endif
            }
            #if DEBUG
            // MYO_SCREEN=memory|history: open on that screen, pushed from
            // here as a tap would, for simulator captures (App Store set).
            .navigationDestination(isPresented: $shotPushed) {
                if Self.shotScreen == "memory" { MemoryReviewView() } else { RecordView() }
            }
            #endif
            .onChange(of: appModel.profile) { previous, next in
                // Changed elsewhere (the setup card, the coach): follow it,
                // unless you were mid-edit here. Comparing with the PREVIOUS
                // profile — against the new one, every outside change looked
                // like an unsaved edit and lit up Save.
                if !appModel.isSavingProfile, draft == previous { draft = next }
            }
        }
    }

    // MARK: - Header (non-scrolling)

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This is how I see you, today.")
                .myoStyle(.display)
                .foregroundStyle(MyoColor.Text.primary.color)
                .fixedSize(horizontal: false, vertical: true)
                .minimumScaleFactor(0.72)

            HStack(spacing: MyoTheme.Spacing.sm) {
                completionPill
                if hasLocalEdits {
                    Circle()
                        .fill(MyoTheme.Colors.ochre)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel("Unsaved changes")
                }
            }

            Text("Coach uses this to write your plan. Keep it honest.")
                .myoStyle(.body)
                .foregroundStyle(MyoColor.Text.secondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MyoTheme.Spacing.md)
        .padding(.top, MyoTheme.Spacing.sm)
        .padding(.bottom, MyoTheme.Spacing.md)
        .background(MyoTheme.Colors.cream)
    }

    private var completionPill: some View {
        let complete = requiredFilled == 4
        return Text(complete ? "Profile complete" : "\(requiredFilled) of 4 required")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(complete ? MyoTheme.Colors.cream : MyoTheme.Colors.ink)
            .padding(.horizontal, MyoTheme.Spacing.md)
            .padding(.vertical, 6)
            .background(complete ? MyoTheme.Colors.ink : MyoTheme.Colors.ochreLight)
            .clipShape(Capsule())
    }

    // MARK: - Plan + History (formerly their own tabs)

    private var trainingCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Your training")
            navRow(title: "Plan", detail: planDetail, highlight: appModel.activeWorkout != nil,
                   systemImage: "checklist") { WorkoutView() }
            MyoHairline()
            navRow(title: "History", detail: historyDetail, highlight: false,
                   systemImage: "chart.bar") { RecordView() }
            MyoHairline()
            navRow(title: "Conversation", detail: conversationDetail, highlight: false,
                   systemImage: "text.bubble") { ConversationView() }
            MyoHairline()
            navRow(title: "Heart rate strap", detail: strap.pairedName ?? "Polar, Wahoo, Garmin broadcast",
                   highlight: false, systemImage: "heart") { HeartStrapView() }
            MyoHairline()
            navRow(title: "From your devices", detail: "Heart rate, recovery and sleep, in detail",
                   highlight: false, systemImage: "waveform.path.ecg") { HealthDetailsView() }
        }
    }

    private var planDetail: String {
        if appModel.activeWorkout != nil { return "Workout in progress" }
        return appModel.currentWorkoutPlan == nil ? "No plan yet" : "This week's sessions"
    }

    private var conversationDetail: String {
        let count = appModel.messages.count
        return count == 0 ? "Nothing yet" : "Everything you and Coach have said"
    }

    private var historyDetail: String {
        let count = appModel.workoutLogs.count
        return count == 0 ? "Nothing logged yet" : "\(count) session\(count == 1 ? "" : "s") logged"
    }

    private func navRow<Destination: View>(
        title: String,
        detail: String,
        highlight: Bool,
        systemImage: String,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: MyoTheme.Spacing.md) {
                Image(systemName: systemImage)
                    .font(.body.weight(.medium))
                    .foregroundStyle(MyoColor.Text.secondary.color)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoColor.Text.primary.color)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(highlight ? MyoTheme.Colors.ochre : MyoColor.Text.tertiary.color)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(MyoColor.Text.tertiary.color)
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Group 1: Who you are

    private var whoYouAreCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Your profile")

            MyoValueRow(label: "Age") {
                TextField("e.g. 32", value: $draft.ageYears, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 72)
            }

            MyoValueRow(label: "Sex / gender") {
                Picker("Sex / gender", selection: $draft.sexOrGender) {
                    Text("—").tag(UserSex?.none)
                    ForEach(UserSex.allCases) { Text($0.displayName).tag(UserSex?.some($0)) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            if draft.sexOrGender == .selfDescribed {
                TextField("Self-described", text: Binding(
                    get: { draft.sexOrGenderSelfDescription ?? "" },
                    set: { draft.sexOrGenderSelfDescription = $0.isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
            }

            MyoValueRow(label: "Height (cm)") {
                TextField("optional", value: $draft.heightCm, format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 96)
            }

            MyoValueRow(label: "Weight (kg)") {
                TextField("optional", value: $draft.weightKg, format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(maxWidth: 96)
            }
        }
    }

    // MARK: - Group 2: What you're after

    private var goalsCard: some View {
        MyoGroupCard {
            // The goal itself is in "Your setup" at the top.
            MyoSectionLabel(text: "A specific target")

            TextField(
                "Any specific target? e.g. squat 2× bodyweight",
                text: Binding(
                    get: { draft.goalNotes ?? "" },
                    set: { draft.goalNotes = $0.isEmpty ? nil : $0 }
                ),
                axis: .vertical
            )
            .textFieldStyle(.roundedBorder)
            .lineLimit(2...4)
        }
    }

    // MARK: - Group 3: Your setup

    private var setupCard: some View {
        MyoGroupCard {
            // Days and time are in "Your setup" at the top.
            MyoSectionLabel(text: "Sessions")

            Stepper(value: Binding(
                get: { draft.schedule.sessionLengthMin ?? 45 },
                set: { draft.schedule.sessionLengthMin = $0 }
            ), in: 15...180, step: 15) {
                MyoValueRow(label: "Session length") {
                    Text("\(draft.schedule.sessionLengthMin ?? 45) min")
                        .font(.body).monospacedDigit()
                        .foregroundStyle(MyoTheme.Colors.ink.opacity(0.65))
                }
            }

            MyoHairline().padding(.vertical, MyoTheme.Spacing.xs)

            MyoSectionLabel(text: "All your equipment")
            tagEditor(
                tags: $draft.equipment,
                draft: $newEquipment,
                placeholder: "Add equipment (e.g. barbell)",
                sentinel: "Bodyweight"
            )
            Text("Anything beyond the basics in Your setup — a pull-up bar, a rower. Coach picks exercises you can actually do.")
                .font(.caption)
                .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
        }
    }

    // MARK: - Group 4: Your coach

    // MARK: - Your colour

    @AppStorage(YouColor.storageKey) private var youHex = YouColor.defaultHex

    @AppStorage(CoachColor.storageKey) private var coachHex = CoachColor.defaultHex

    private var youColorCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Coach's color")
            CoachColorPicker(hex: $coachHex, swatch: true)

            MyoHairline().padding(.vertical, MyoTheme.Spacing.xs)

            MyoSectionLabel(text: "Your color")
            Text("What your words look like as they reach Coach.")
                .font(.caption)
                .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))

            HStack(spacing: MyoTheme.Spacing.md) {
                // A little preview: Coach's body and one of your droplets.
                ZStack(alignment: .bottomTrailing) {
                    Circle()
                        .fill(RadialGradient(colors: [MyoTheme.Colors.cream, Color(hex: coachHex)],
                                             center: .center, startRadius: 2, endRadius: 30))
                        .frame(width: 52, height: 52)
                    Circle()
                        .fill(Color(hex: youHex))
                        .frame(width: 20, height: 20)
                        .offset(x: 6, y: 4)
                }
                .accessibilityHidden(true)

                FlowLayout(spacing: MyoTheme.Spacing.sm) {
                    ForEach(YouColor.presets, id: \.hex) { preset in
                        Button {
                            withAnimation(MyoTheme.Motion.fade) { youHex = preset.hex }
                        } label: {
                            Circle()
                                .fill(Color(hex: preset.hex))
                                .frame(width: 30, height: 30)
                                .overlay(Circle().stroke(MyoTheme.Colors.ink, lineWidth: youHex == preset.hex ? 2 : 0).padding(-4))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(youHex == preset.hex ? [.isSelected] : [])
                    }
                    ColorPicker(
                        "Custom color",
                        selection: Binding(get: { Color(hex: youHex) }, set: { youHex = $0.hexString }),
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .frame(width: 44, height: 44)
                }
            }
        }
    }

    /// The paper the whole app is printed on.
    private var paperCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Paper")
            Text("The page everything sits on: background, type and shadows.")
                .font(.caption)
                .foregroundStyle(MyoColor.Text.tertiary.color)
            PaperPicker()
        }
    }

    private var coachCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Your coach")

            Text("Voice")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MyoColor.Text.secondary.color)
            CoachVoicePicker(name: $voiceName) { sample in
                tryVoice.fetchAudio = { [appModel] text, engine in try await appModel.synthesizeSpeech(text, engine: engine) }
                tryVoice.speak(sample, messageId: "try-voice-\(UUID().uuidString)", interrupt: true)
            }
            .padding(.bottom, MyoTheme.Spacing.xs)

            MyoValueRow(label: "Tone") {
                Picker("Tone", selection: $draft.preferences.coachingTone) {
                    ForEach(CoachingTone.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            // Coach's voice against your music; also on the speaker button
            // next to the mic during a workout.
            SoundMixControls()
                .padding(.bottom, MyoTheme.Spacing.xs)

            MyoValueRow(label: "Live voice") {
                Toggle("Live voice", isOn: $liveVoiceBeta).labelsHidden()
            }
            // Turning it on is the consent, so say what it does first.
            if liveVoiceBeta {
                MyoValueRow(label: "Voice engine") {
                    Picker("Voice engine", selection: $liveVoiceProvider) {
                        Text("Default").tag("")
                        ForEach(LiveVoiceSession.Provider.allCases, id: \.rawValue) { provider in
                            Text(provider.label).tag(provider.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 240)
                }
            }
            Text("Talk in real time. While it's on (the default), your voice goes straight from your phone to the voice engine you pick (Google's Gemini or OpenAI) to answer you; we don't keep the audio.")
                .font(.caption)
                .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)

            MyoValueRow(label: "Training-day reminders") {
                Toggle("Training-day reminders", isOn: Binding(
                    get: { reminders.enabled },
                    set: { on in
                        if on {
                            Task {
                                let ok = await reminders.enable(at: reminders.time)
                                reminderNote = ok ? nil : "Notifications are off for MYO in Settings."
                            }
                        } else {
                            reminders.disable()
                            reminderNote = nil
                        }
                    }
                ))
                .labelsHidden()
            }
            if reminders.enabled {
                MyoValueRow(label: "Reminder time") {
                    DatePicker("Reminder time", selection: Binding(
                        get: { reminders.time },
                        set: { time in Task { await reminders.enable(at: time) } }
                    ), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                }
            }
            if let reminderNote {
                Text(reminderNote)
                    .font(.footnote)
                    .foregroundStyle(MyoColor.Text.tertiary.color)
            }
            if health.isAvailable {
                MyoValueRow(label: "Save workouts to Apple Health") {
                    Toggle("Save workouts to Apple Health", isOn: Binding(
                        get: { health.enabled },
                        set: { on in
                            if on {
                                Task {
                                    let ok = await health.enable()
                                    healthNote = ok ? nil : "Turn on MYO in the Health app: Sharing → Apps → MYO."
                                }
                            } else {
                                health.disable()
                                healthNote = nil
                            }
                        }
                    ))
                    .labelsHidden()
                }
                Text(healthNote ?? "Each finished workout goes to Health with its time and type. With an Apple Watch or AirPods that measure it, MYO reads your heart rate during the workout to pace your rests.")
                    .font(.caption)
                    .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
                // Phase 4: asked here, when you turn it on, never at launch.
                MyoValueRow(label: "Coach reads recovery") {
                    Toggle("Coach reads recovery", isOn: Binding(
                        get: { health.recoveryEnabled },
                        set: { on in
                            Task {
                                if on {
                                    await health.enableRecovery()
                                } else {
                                    health.disableRecovery()
                                }
                                await appModel.refreshRecovery(force: true)
                            }
                        }
                    ))
                    .labelsHidden()
                }
                Text("Reads resting heart rate, HRV and sleep from Health (including what Whoop, Oura or Garmin sync there) and compares the last 24 hours with your own last four weeks. Only a short summary goes with your coach messages to the AI model that writes the reply (Google Gemini, or OpenAI with live voice). It isn't stored: it's deleted once the reply is written. On a clearly low day Coach offers a lighter session; nothing changes unless you say yes.")
                    .font(.caption)
                    .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if DEBUG
            Button("Send a test reminder in 10 seconds") {
                Task { await reminders.sendTest() }
            }
            .font(.footnote.weight(.semibold))
            .tint(MyoTheme.Colors.ink)
            #endif

            MyoValueRow(label: "Methodology") {
                Picker("Methodology", selection: $draft.preferences.trainingFocus) {
                    ForEach(TrainingFocus.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
    }

    // MARK: - Group 5: Limits + avoids

    private var limitsCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Your non-negotiables")

            MyoSectionLabel(text: "Injuries / limitations")
            tagEditor(
                tags: $draft.injuriesOrLimitations,
                draft: $newInjury,
                placeholder: "e.g. left knee meniscus",
                sentinel: "None right now"
            )
            Text("Coach avoids exercises that aggravate these.")
                .font(.caption)
                .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))

            MyoHairline().padding(.vertical, MyoTheme.Spacing.xs)

            MyoSectionLabel(text: "Dietary")
            tagEditor(
                tags: $draft.dietaryConstraints,
                draft: $newDietaryConstraint,
                placeholder: "e.g. vegetarian, lactose-free"
            )

            MyoHairline().padding(.vertical, MyoTheme.Spacing.xs)

            MyoSectionLabel(text: "Disliked exercises")
            tagEditor(
                tags: $draft.preferences.dislikedExercises,
                draft: $newDislikedExercise,
                placeholder: "e.g. burpees, deadlifts"
            )
            Text("Coach will try to avoid these unless you opt in.")
                .font(.caption)
                .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
        }
    }

    // MARK: - Rebuild plan

    private var regenerateCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Plan")
            Button {
                showRegenerateConfirm = true
            } label: {
                HStack(spacing: MyoTheme.Spacing.sm) {
                    if appModel.isWorkoutBusy { ProgressView().tint(MyoTheme.Colors.ink) }
                    Text("Rebuild my workout plan")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoTheme.Colors.ink)
                    Spacer()
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .disabled(appModel.isWorkoutBusy)

            Text("Replaces this week with a fresh plan built from your profile. Changes you made with Coach will be lost.")
                .font(.caption)
                .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))

            if let regenerateMessage {
                Text(regenerateMessage)
                    .font(.caption)
                    .foregroundStyle(MyoTheme.Colors.ink.opacity(0.65))
            }
        }
        .alert("Rebuild plan?", isPresented: $showRegenerateConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Rebuild", role: .destructive) { Task { await regenerate() } }
        } message: {
            Text("Replaces this week with a fresh plan built from your profile. Changes you made with Coach will be lost.")
        }
    }

    // MARK: - Account

    private var accountCard: some View {
        MyoGroupCard {
            MyoSectionLabel(text: "Account")
            Button {
                appModel.signOut()
            } label: {
                HStack {
                    Text("Sign out")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoTheme.Colors.ink)
                    Spacer()
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            MyoHairline()

            // Keeps the account, wipes everything the coach knows and the
            // plan, and runs onboarding again from the first question.
            Button {
                showStartOverConfirm = true
            } label: {
                HStack {
                    Text("Start over…")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoTheme.Colors.ink)
                    Spacer()
                    Image(systemName: "arrow.counterclockwise")
                        .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // The phone's voice log (what the mic heard, when the coach spoke,
            // what was dropped), to send when voice or counting misbehaves.
            // It stays on the phone until you share it.
            if let log = AudioHub.logFileURL {
                MyoHairline()
                ShareLink(item: log, preview: SharePreview("MYO voice log")) {
                    HStack {
                        Text("Share voice log")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(MyoTheme.Colors.ink)
                        Spacer()
                        Image(systemName: "waveform")
                            .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // Always there once known, so the plans can be found (and bought)
            // before the free week ends, and by App Review.
            if let entitlement = appModel.entitlement,
               BillingStore.sellingEnabled || entitlement.isSubscribed {
                MyoHairline()
                Button {
                    if entitlement.isSubscribed { showManageSubscription = true } else { showPlans = true }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entitlement.isSubscribed ? "Manage subscription" : "See subscription plans")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(MyoTheme.Colors.ink)
                            Text(Self.subscriptionLine(entitlement))
                                .font(.footnote)
                                .foregroundStyle(MyoColor.Text.secondary.color)
                        }
                        Spacer()
                        Image(systemName: "creditcard")
                            .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .manageSubscriptionsSheet(isPresented: $showManageSubscription)
                .sheet(isPresented: $showPlans) { PaywallView(dismissible: true) }
            }

            MyoHairline()

            Link(destination: MyoLinks.privacyPolicy) {
                HStack {
                    Text("Privacy policy")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoTheme.Colors.ink)
                    Spacer()
                    Image(systemName: "hand.raised")
                        .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }

            MyoHairline()

            Link(destination: MyoLinks.support) {
                HStack {
                    Text("Support")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoTheme.Colors.ink)
                    Spacer()
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(MyoTheme.Colors.ink.opacity(0.5))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }

            MyoHairline()

            // Apple guideline 5.1.1(v): deletion must be discoverable. Two
            // steps so an accidental tap can't wipe anything.
            Button {
                showDeleteAccountConfirm = true
            } label: {
                HStack {
                    Text("Delete account…")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MyoColor.State.danger.color)
                    Spacer()
                    Image(systemName: "trash")
                        .foregroundStyle(MyoColor.State.danger.color.opacity(0.7))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .alert("Start over?", isPresented: $showStartOverConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Start over", role: .destructive) {
                Task {
                    await appModel.resetMyData()
                    // The phone's own memory of you goes too: the welcome,
                    // the voice and style you picked, the tips already shown.
                    for key in ["welcomeHeardId", "micPermissionExplained", "voiceIsolationTipsShown",
                                CoachVoiceOption.storageKey, CoachVoiceOption.chosenKey,
                                CoachingStyle.tipsKey, CoachingStyle.toneKey] {
                        UserDefaults.standard.removeObject(forKey: key)
                    }
                    dismiss()
                }
            }
        } message: {
            Text("Keeps your account but wipes your plan, workouts, coach history and everything the coach remembers about you, then starts onboarding again.")
        }
        .alert("Delete account?", isPresented: $showDeleteAccountConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Continue", role: .destructive) {
                showDeleteAccountFinalConfirm = true
            }
        } message: {
            Text("This permanently deletes your MYO account and everything in it: your workouts, daily checks, coach history and what the coach remembers about you. This can't be undone."
                 + (appModel.entitlement?.isSubscribed == true
                    ? "\n\nYour App Store subscription is not cancelled by this. Cancel it in your Apple Account settings, or Apple will keep charging you." : ""))
        }
        .alert("Are you sure?", isPresented: $showDeleteAccountFinalConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Delete forever", role: .destructive) {
                Task { await appModel.deleteAccount() }
            }
        } message: {
            Text("Last chance. If you signed in with Apple, Apple asks you to confirm once more. Then MYO signs you out and wipes everything within the next few minutes.")
        }
    }

    // MARK: - Sticky save bar

    private var saveBar: some View {
        VStack(spacing: 0) {
            MyoHairline()
            Button {
                Task { await save() }
            } label: {
                Group {
                    if appModel.isSavingProfile {
                        ProgressView().tint(MyoTheme.Colors.cream)
                    } else if appModel.isWorkoutBusy {
                        Label("Updating plan…", systemImage: "arrow.triangle.2.circlepath")
                            .font(.body.weight(.semibold))
                    } else if let icon = saveIcon {
                        Label(saveLabel, systemImage: icon)
                            .font(.body.weight(.semibold))
                    } else {
                        Text(saveLabel)
                            .font(.body.weight(.semibold))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .tint(saveTint)
            .foregroundStyle(MyoTheme.Colors.cream)
            // Disabled unless there are edits to save, OR we're in the failed
            // state (so "tap to retry" works). The "Saved" confirmation is NOT
            // a CTA — disable it so it can't trigger a redundant re-save.
            .disabled(appModel.isSavingProfile || appModel.isWorkoutBusy || (!hasLocalEdits && lastSaveSucceeded != false))
            .padding(.horizontal, MyoTheme.Spacing.md)
            .padding(.vertical, MyoTheme.Spacing.sm)
        }
        .background(MyoTheme.Colors.cream)
    }

    private var saveLabel: String {
        if lastSaveSucceeded == true { return "Saved" }
        if lastSaveSucceeded == false { return "Failed — tap to retry" }
        return "Save"
    }

    /// Icon shown only for the success/failure states; nil keeps idle "Save" clean.
    private var saveIcon: String? {
        if lastSaveSucceeded == true { return "checkmark.circle.fill" }
        if lastSaveSucceeded == false { return "exclamationmark.triangle.fill" }
        return nil
    }

    private var saveTint: Color {
        if lastSaveSucceeded == false { return MyoColor.State.danger.color }
        if lastSaveSucceeded == true { return MyoColor.State.success.color }
        return MyoTheme.Colors.ink
    }

    // MARK: - Tag editor helper

    @ViewBuilder
    private func tagEditor(
        tags: Binding<[String]>,
        draft: Binding<String>,
        placeholder: String,
        sentinel: String? = nil
    ) -> some View {
        if !tags.wrappedValue.isEmpty {
            FlowLayout(spacing: MyoTheme.Spacing.sm) {
                ForEach(Array(tags.wrappedValue.enumerated()), id: \.offset) { idx, item in
                    MyoTagChip(label: item) { tags.wrappedValue.remove(at: idx) }
                }
            }
        }

        HStack(spacing: MyoTheme.Spacing.sm) {
            if let sentinel, tags.wrappedValue.isEmpty {
                MyoSelectChip(label: sentinel, isSelected: false) {
                    tags.wrappedValue.append(sentinel)
                }
            }
            TextField(placeholder, text: draft)
                .textFieldStyle(.roundedBorder)
            Button("Add") {
                let next = draft.wrappedValue.trimmingCharacters(in: .whitespaces)
                guard !next.isEmpty else { return }
                tags.wrappedValue.append(next)
                draft.wrappedValue = ""
            }
            .controlSize(.small)
            .tint(MyoColor.Action.primary.color)
            .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    // MARK: - Actions

    private func save() async {
        if lastSaveSucceeded == false { lastSaveSucceeded = nil }
        // Snapshot the currently-saved profile before the write so we can tell
        // whether the user changed anything that affects how the plan is built.
        let baseline = appModel.profile
        await appModel.upsertProfile(draft)
        let succeeded = appModel.errorMessage == nil
        withAnimation(MyoTheme.Motion.fade) { lastSaveSucceeded = succeeded }
        guard succeeded else { return }

        // If a plan-shaping field changed (days, length, focus, goals, gear,
        // experience), auto-rebuild the plan so the change actually takes effect
        // — no separate "Rebuild plan" tap. Protocol/tone are explanation-only
        // and the coach picks them up on the next message, so they skip this.
        if Self.programmingChanged(from: baseline, to: draft) {
            await regenerate()
        }

        // Generation guard: if another save fires during the 1.5s window, only
        // the latest one's reset should win — otherwise an earlier reset clears
        // a newer save's "Saved"/"Failed" state.
        saveGeneration += 1
        let generation = saveGeneration
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard generation == saveGeneration else { return }
        withAnimation(MyoTheme.Motion.fade) { lastSaveSucceeded = nil }
    }

    /// Fields that change how the weekly plan is generated. A change here means
    /// the user's current plan no longer matches their stated preferences.
    private static func programmingChanged(from old: UserProfile, to new: UserProfile) -> Bool {
        old.goals != new.goals
            || old.trainingExperience != new.trainingExperience
            || old.equipment != new.equipment
            || old.schedule.daysPerWeek != new.schedule.daysPerWeek
            || old.schedule.sessionLengthMin != new.schedule.sessionLengthMin
            || old.preferences.trainingFocus != new.preferences.trainingFocus
    }

    private func regenerate() async {
        regenerateMessage = nil
        await appModel.regenerateWorkoutPlan()
        if appModel.errorMessage == nil {
            regenerateMessage = "Plan rebuilt. Open Plan above to see it."
        }
    }
}

#Preview {
    PreferencesView()
        .environmentObject(AppModel())
}
