import { z } from "zod";

export const ISODateTime = z.string().datetime();

export const SexOrGender = z.enum([
  "female",
  "male",
  "non_binary",
  "prefer_not_to_say",
  "self_described",
]);

export const TrainingExperience = z.enum([
  "new",
  "beginner",
  "intermediate",
  "advanced",
]);

export const TrainingFocus = z.enum([
  "myo_recommended",
  "muscle_split",
  "full_body",
  "strength_conditioning",
  "mobility_recovery",
  "endurance_conditioning",
]);

export const GoalType = z.enum([
  "strength",
  "muscle_gain",
  "fat_loss",
  "general_fitness",
  "mobility",
  "endurance",
  "habit_building",
  "return_to_training",
]);

// RETIRED. MYO no longer offers named coaching protocols (Huberman,
// Schoenfeld, Sims, Bryan Johnson / Blueprint) and always coaches in its own
// voice. The enum keeps the old values only so profiles saved before the
// change still parse; nothing reads them — onboarding writes "none", the
// prompt ignores the field, and the progress builder emits no lens
// highlights.
export const CoachingLens = z.enum([
  "none",
  "huberman", // recovery, circadian, nervous-system framing
  "schoenfeld", // hypertrophy mechanics: tension, volume, progression
  "sims", // female-physiology and cycle-aware framing
  "blueprint", // measurement-driven longevity, consistency (Bryan Johnson)
]);

export const DataCategory = z.enum([
  "profile",
  "coach_memory",
  "workout_logs",
  "manual_metrics",
  "healthkit_steps",
  "healthkit_workouts",
  "healthkit_active_energy",
  "healthkit_resting_heart_rate",
  "healthkit_sleep",
  "healthkit_body_weight",
  "healthkit_hrv",
  "conversation_history",
  // Social prototype: share "trained today" + weekly streak with friends
  // you connected with by invite, and let the coach mention theirs.
  "social_activity",
]);

export const RiskLevel = z.enum(["low", "medium", "high", "blocked"]);
export const CoachInputMode = z.enum(["text", "tap", "dictation", "live_voice"]);
/** How much the coach should talk ("full" = default, no style block). */
export const CoachTips = z.enum(["full", "brief", "quiet"]);
export type CoachTips = z.infer<typeof CoachTips>;
/** The coach's voice/energy; absent = default tone. */
export const CoachTone = z.enum(["hype", "calm"]);

/**
 * Where the user is in a workout at the moment they speak, sent by iOS with
 * every message while a session is open — so "can I do this one seated?"
 * means the exercise they're on. The user's own plan data; bounded so it
 * can't crowd the prompt.
 */
export const LiveWorkoutState = z.object({
  workoutName: z.string().max(80).optional(),
  exercise: z.string().min(1).max(80),
  exerciseNumber: z.number().int().min(1).max(30),
  setNumber: z.number().int().min(1).max(30),
  totalSets: z.number().int().min(1).max(30),
  targetReps: z.number().int().min(0).max(200),
  weightLb: z.number().min(0).max(2000).optional(),
  repsCountedThisSet: z.number().int().min(0).max(200).optional(),
  /** Reps are per side: the set is a left and a right. */
  eachSide: z.boolean().optional(),
  exercises: z.array(z.string().min(1).max(80)).max(30),
}).strict();
export type LiveWorkoutState = z.infer<typeof LiveWorkoutState>;

/**
 * Everything else the coach should know about right now, computed on the
 * phone and sent with each message: how the session is going (rest, pace),
 * the heart rate when a wearable is streaming, how training has gone lately,
 * and how the coach is being heard. Every field is optional — the phone only
 * sends what it actually knows; numbers only, no free text.
 * See docs/product/responsive-coach-plan.md.
 */
export const HeartSource = z.enum(["watch", "strap", "airpods"]);
/** What someone can switch today's session to (workouts/sessionAlternatives.ts). */
export const SessionKind = z.enum([
  "run", "walk", "cycle", "row", "swim", "hike", "yoga", "mobility", "bodyweight", "shorter",
]);
export type SessionKind = z.infer<typeof SessionKind>;
/** The broad kind of training someone mainly does. */
export const TrainingStyle = z.enum(["strength", "endurance", "mobility"]);
export type TrainingStyle = z.infer<typeof TrainingStyle>;
/** How a finished session is saved to Apple Health (ios HealthSync.activityType). */
export const SessionActivity = z.enum([
  "strength", "running", "walking", "cycling", "rowing", "swimming", "hiking", "yoga", "flexibility",
]);
export type SessionActivity = z.infer<typeof SessionActivity>;
/**
 * What the phone has banked for changing today's session, and whether the
 * one-time add-on has been offered. Ids and enums only, no free text.
 */
export const SessionSwitchContext = z.object({
  mainStyle: TrainingStyle,
  addOnAsked: z.boolean(),
  addOn: z.object({
    style: TrainingStyle,
    equipment: z.enum(["none", "dumbbell", "barbell", "kettlebell", "bench", "pullup_bar", "cable", "machine", "band", "club", "sandbag", "medball"]),
    minutes: z.number().int().min(1).max(60),
  }).strict().optional(),
  /** Today's banked whole-session alternatives, best fit first. */
  options: z.array(z.object({
    id: z.string().min(1).max(80).regex(/^[A-Za-z0-9_-]+$/),
    kind: SessionKind,
    minutes: z.number().int().min(1).max(240),
  }).strict()).max(6).optional(),
  /** Today's session has already been switched to this. */
  switchedTo: SessionKind.optional(),
}).strict();
export type SessionSwitchContext = z.infer<typeof SessionSwitchContext>;
export const EffortRating = z.enum(["easy", "about_right", "too_much"]);
export type EffortRating = z.infer<typeof EffortRating>;
/** Which recovery reading is off the person's own baseline today. */
export const RecoverySignal = z.enum(["resting_hr_high", "hrv_low", "sleep_short"]);
export type RecoverySignal = z.infer<typeof RecoverySignal>;
/**
 * Recovery from Apple Health (whatever the Watch, Oura, Whoop or Garmin
 * write there): the last 24 h against the person's own 28-day median,
 * computed on the phone (ios/.../Services/RecoveryBaseline.swift). Numbers
 * and flags only; absent when Health reads are off or there's no data.
 */
export const RecoveryContext = z.object({
  restingHr: z.number().int().min(25).max(150).optional(),
  restingHrBaseline: z.number().int().min(25).max(150).optional(),
  hrvMs: z.number().int().min(1).max(300).optional(),
  hrvBaselineMs: z.number().int().min(1).max(300).optional(),
  /** Hours asleep in the last 24 h (naps included), not "last night". */
  sleepHours: z.number().min(0).max(24).optional(),
  signals: z.array(RecoverySignal).max(3).default([]),
  /** Clearly low: two or more signals at once (the phone decides). */
  low: z.boolean(),
  /** The phone's once-a-day go-ahead to offer a lighter session now. */
  offerLighter: z.boolean().optional(),
}).strict();
export type RecoveryContext = z.infer<typeof RecoveryContext>;
export const LiveCoachContext = z.object({
  session: z.object({
    minutesIn: z.number().int().min(0).max(600).optional(),
    setsDone: z.number().int().min(0).max(300).optional(),
    /** Resting right now: seconds since the last set ended / seconds planned. */
    restElapsedSec: z.number().int().min(0).max(3600).optional(),
    restPlannedSec: z.number().int().min(0).max(3600).optional(),
    /** How long the last set took, start of count to logged. */
    lastSetSec: z.number().int().min(0).max(900).optional(),
    /** A timed block running right now: a cardio block (bike, run, rower) or a hold (plank). */
    timed: z.object({
      kind: z.enum(["cardio", "hold"]),
      elapsedSec: z.number().int().min(0).max(4 * 3600),
      plannedSec: z.number().int().min(0).max(4 * 3600),
    }).strict().optional(),
  }).strict().optional(),
  heart: z.object({
    source: HeartSource,
    bpm: z.number().int().min(30).max(240),
    /** How old the reading is. */
    ageSec: z.number().int().min(0).max(600),
    /** 1–5, from an estimated max heart rate. */
    zone: z.number().int().min(1).max(5).optional(),
    trend: z.enum(["rising", "steady", "falling"]).optional(),
    /** Beats dropped in the first minute of the current rest. */
    recoveryDrop60: z.number().int().min(-60).max(120).optional(),
    sessionPeak: z.number().int().min(30).max(240).optional(),
  }).strict().optional(),
  rhythm: z.object({
    sessionsLast7d: z.number().int().min(0).max(50),
    sessionsLast28d: z.number().int().min(0).max(200),
    /** Days since the last finished workout before today; absent = never. */
    daysSinceLast: z.number().int().min(0).max(3650).optional(),
    /** Most recent first. */
    recentEfforts: z.array(EffortRating).max(3).optional(),
  }).strict().optional(),
  delivery: z.object({
    /** False: the coach's replies are read on screen, not heard. */
    speaksReplies: z.boolean(),
    /** Their own music is playing under the coach. */
    musicPlaying: z.boolean().optional(),
    /** How much their music dips under the coach (Sound settings): none, light, full. */
    musicDip: z.enum(["none", "light", "full"]).optional(),
  }).strict().optional(),
  switching: SessionSwitchContext.optional(),
  recovery: RecoveryContext.optional(),
}).strict();
export type LiveCoachContext = z.infer<typeof LiveCoachContext>;
export type CoachTone = z.infer<typeof CoachTone>;
export const OnboardingStatus = z.enum([
  "not_started",
  "collecting",
  "proposal_ready",
  "complete",
]);
export const PlanAdjustmentCategory = z.enum([
  "time_limit",
  "equipment_limit",
  "skip_or_reschedule",
  "readiness_low",
  "style_preference",
  "injury_pain",
  "pregnancy_postpartum",
  "travel",
  "nutrition_context",
  "other",
]);
export const PlanAdjustmentDecision = z.enum([
  // Created mid-turn by a tool call, not yet shown to anyone. A coach turn
  // can call adapt_plan several times (the self-correcting loop explicitly
  // asks it to), so a proposal written straight to `pending` renders a card
  // the user can tap while the SAME turn is still running — and a later
  // adapt_plan in that turn then supersedes the card under their finger.
  // Drafts are invisible to the iOS listener and to findLatestPendingProposal;
  // publishDraftProposals flips exactly one to `pending` when the turn ends.
  "draft",
  "pending",
  "accepted",
  "rejected",
  "edited",
  // A newer proposal replaced this one before it was decided — happens when
  // the user asks the coach to revise ("make it lighter instead") and the
  // coach proposes again. Superseded proposals are terminal, like rejected.
  "superseded",
  // Still pending 7 days after creation — the context that produced it is
  // long gone, so the daily sweep (expireStalePendingProposals) retires it
  // rather than letting a stale patch be accepted weeks later. Terminal.
  "expired",
]);

// How far an accepted plan-adjustment patch reaches:
//   today          — the proposal's target day, this occurrence only
//                    (dailyOverrides keyed by ISO date); the repeating
//                    template is untouched, so the same weekday next week
//                    is unaffected.
//   rest_of_week   — the target days' remaining occurrences over the next
//                    7 calendar days, written as date-keyed dailyOverrides.
//                    They expire by date, so the plan reverts to the
//                    template automatically — no week-rollover machinery.
//   going_forward  — the target day in the template and every materialized
//                    week of the program from the active week onward.
//   reentry_ramp   — a GRADED return spanning several weeks. Each ramp week
//                    scales the user's own baseline template to a percentage
//                    of normal, written as date-keyed dailyOverrides across
//                    the whole ramp window. Like rest_of_week it expires by
//                    date and never touches the template, so the plan returns
//                    to 100% on its own — the difference is that it reaches
//                    past Sunday and steps back up week over week.
export const PlanAdjustmentScope = z.enum([
  "today",
  "rest_of_week",
  "going_forward",
  "reentry_ramp",
]);

// One week of a re-entry ramp. `intensityPct` scales the baseline day's sets
// and load; 100 means "your normal week" and materializes NO override at all
// (the template already says that). Bounded 40–100: below 40 the session
// stops resembling the user's program, and a ramp that goes UP past baseline
// would be the coach inventing load nobody approved.
export const ReentryRampWeek = z.object({
  intensityPct: z.number().int().min(40).max(100),
  note: z.string().min(1).max(120),
}).strict();

export const CoachAgentContract = z.object({
  id: z.literal("myo_coach"),
  version: z.string().min(1),
  identity: z.object({
    displayName: z.literal("MYO Coach"),
    role: z.string().min(1),
    productBoundary: z.literal("general_wellness_fitness"),
    notFor: z.array(z.string()).default([
      "diagnosis",
      "disease treatment",
      "emergency handling",
      "clinical decision support",
      "rehabilitation protocols without review",
    ]),
  }),
  soul: z.object({
    coachingPhilosophy: z.string().min(1),
    motivationalStyle: z.string().min(1),
    refusalStyle: z.string().min(1),
  }),
  brain: z.object({
    planningPrinciples: z.array(z.string()).min(1),
    memoryUseRules: z.array(z.string()).min(1),
    uncertaintyRules: z.array(z.string()).min(1),
  }),
  safetyPolicy: z.object({
    emergencyEscalation: z.string().min(1),
    medicalBoundary: z.string().min(1),
    blockedTopics: z.array(z.string()).min(1),
    clinicianEscalationTriggers: z.array(z.string()).min(1),
    populationAwareInputs: z.array(z.string()).min(1),
  }),
  memoryPolicy: z.object({
    userInspectable: z.literal(true),
    userEditable: z.literal(true),
    userDeletable: z.literal(true),
    defaultRetention: z.string().min(1),
    writeRequiresSource: z.literal(true),
    noCrossUserRetrieval: z.literal(true),
  }),
  retrievalPolicy: z.object({
    corpusRequiredFor: z.array(z.string()).min(1),
    allowedWithoutCorpus: z.array(z.string()).min(1),
    citationMode: z.enum(["internal", "user_visible_when_helpful"]),
    staleCorpusBehavior: z.enum(["answer_generic_only", "refuse"]),
  }),
  toolRegistry: z.array(z.string()).min(1),
  responseContract: z.object({
    defaultFormat: z.literal("coach_response_v1"),
    supportsToolCards: z.literal(true),
    requiresSafetyLabelForHighRisk: z.literal(true),
  }),
}).strict();

export const UserHealthProfile = z.object({
  userId: z.string().min(1),
  /** What the user wants to be called; set when they tell the coach. */
  preferredName: z.string().min(1).max(40).optional(),
  ageYears: z.number().int().min(13).max(120),
  sexOrGender: SexOrGender,
  sexOrGenderSelfDescription: z.string().optional(),
  heightCm: z.number().positive().optional(),
  weightKg: z.number().positive().optional(),
  goals: z.array(GoalType).min(1),
  goalNotes: z.string().optional(),
  trainingExperience: TrainingExperience,
  injuriesOrLimitations: z.array(z.string()).default([]),
  equipment: z.array(z.string()).default([]),
  /** How they run now (workouts/running.ts RunningSetup); runs in every plan built for them. */
  running: z.object({
    days: z.array(z.enum(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])).optional(),
    runsPerWeek: z.number().int().min(1).max(7).optional(),
    milesPerRun: z.number().min(0.25).max(30).optional(),
    minutesPerRun: z.number().int().min(5).max(240).optional(),
  }).strict().optional(),
  schedule: z.object({
    daysPerWeek: z.number().int().min(1).max(7).optional(),
    preferredDays: z.array(z.string()).default([]),
    sessionLengthMin: z.number().int().positive().optional(),
  }).strict(),
  preferences: z.object({
    coachingTone: z.enum(["direct", "warm", "balanced"]).default("balanced"),
    preferredWorkoutTime: z.enum(["morning", "afternoon", "evening", "flexible"]).default("flexible"),
    dislikedExercises: z.array(z.string()).default([]),
    trainingFocus: TrainingFocus.default("myo_recommended"),
    coachingLens: CoachingLens.default("none"),
  }).strict(),
  dietaryConstraints: z.array(z.string()).default([]),
  onboardingStatus: OnboardingStatus.default("complete"),
  onboardingStep: z.string().optional(),
  onboardingMissingFields: z.array(z.string()).default([]),
  createdAt: ISODateTime,
  updatedAt: ISODateTime,
}).strict();

// Phase 2 Task 2.3 — Memory proposal queue.
// Coach-inferred facts default to "proposed" and don't enter the prompt
// until confirmed (either by user_stated source on upsert, or by an
// explicit confirmMemoryFact call). "rejected" is reserved for future
// user-rejection UI; today the alternative is deleteMemoryFact.
export const CoachMemoryFactState = z.enum([
  "proposed",
  "confirmed",
  "rejected",
]);

export const CoachMemoryFact = z.object({
  userId: z.string().min(1),
  factId: z.string().min(1),
  category: z.enum([
    "preference",
    "constraint",
    "adherence_pattern",
    "exercise_response",
    "motivation",
    "schedule",
    "equipment",
    "safety_note",
    // Records what an accepted plan-adjustment proposal changed and why —
    // written by acceptPlanAdjustmentProposal (workouts/planAdjustments.ts)
    // so a later coach turn can reference past changes instead of re-asking.
    "plan_change",
  ]),
  content: z.string().min(1),
  source: z.enum([
    "user_stated",
    "coach_inferred",
    "log_derived",
    "healthkit_derived",
  ]),
  confidence: z.number().min(0).max(1),
  // Phase 2 Task 2.3 — proposal queue fields.
  // `state` is optional in the contract to keep client callers backward
  // compatible; the server upsert decides the final state based on `source`.
  state: CoachMemoryFactState.optional(),
  sourceMessageId: z.string().optional(),
  evidenceExcerpt: z.string().max(500).optional(),
  // Timeline fields, written by the coach's remember_user_fact tool. When
  // the user gave a time ("tweaked my shoulder last Tuesday", "travelling
  // until the 20th") it lands here so a later turn can reason "three weeks
  // ago" instead of treating every fact as current.
  happenedOn: z.string().date().optional(),
  until: z.string().date().optional(),
  expiresAt: ISODateTime.optional(),
  lastConfirmedAt: ISODateTime.optional(),
  createdAt: ISODateTime,
  lastReinforcedAt: ISODateTime.optional(),
  userEditable: z.literal(true),
  userDeletedAt: ISODateTime.optional(),
}).strict();

export const WorkoutLog = z.object({
  userId: z.string().min(1),
  sessionId: z.string().min(1),
  date: z.string().date(),
  source: z.enum(["manual", "healthkit_import", "coach_generated"]),
  exercises: z
    .array(
      z.object({
        name: z.string().min(1),
        sets: z
          .array(
            z.object({
              reps: z.number().int().nonnegative().optional(),
              loadKg: z.number().nonnegative().optional(),
              // One side at a time: each side's reps (`reps` is the fewer).
              leftReps: z.number().int().nonnegative().optional(),
              rightReps: z.number().int().nonnegative().optional(),
              durationSec: z.number().int().nonnegative().optional(),
              distanceM: z.number().nonnegative().optional(),
              rpe: z.number().min(1).max(10).optional(),
              notes: z.string().optional(),
            }).strict(),
          )
          .default([]),
      }).strict(),
    )
    .default([]),
  durationSec: z.number().int().nonnegative().optional(),
  perceivedEffort: z.number().min(1).max(10).optional(),
  postSessionNotes: z.string().optional(),
  createdAt: ISODateTime,
}).strict();

// How an exercise's load is meant to move over time. Until this existed,
// "progressive overload" was something the coach only ever SAID — every
// materialized program week held a byte-identical copy of the same days, so
// no prescribed weight ever changed on its own.
//
// The rule is deliberately tiny. It answers one question — "given an anchor
// weight and how many weeks have passed, what should be on the bar?" — and
// nothing else. Periodization, autoregulation, and rep progression are not
// modelled here; a plan with no `progression` behaves exactly as it did
// before (the prescribed weight simply stays put).
//
//   none      — hold the anchor. The default, and what every pre-existing
//               plan gets, so this field can never change what a current
//               user sees until a coach explicitly sets one.
//   linear_lb — add `amount` POUNDS every `everyWeeks` weeks.
//   percent   — add `amount` PERCENT of the anchor every `everyWeeks` weeks.
//               Linear on the anchor, not compounding: compounding turns a
//               modest 5%/week into a 63% jump over a 10-week program, which
//               is not what anyone means by "5% a week".
export const ExerciseProgression = z.object({
  mode: z.enum(["none", "linear_lb", "percent"]),
  // Bounded hard. This value is written by the model via the coach's
  // plan-authoring tool, and an unbounded number here is a prescription to
  // add 500 lb a week — the schema is the last place that can say no.
  amount: z.number().nonnegative().max(50).default(0),
  everyWeeks: z.number().int().min(1).max(8).default(1),
  // Ceiling on where progression can carry the anchor, as a multiple of it.
  // A program left running for a year must not silently prescribe triple the
  // weight the user ever actually lifted.
  capMultiple: z.number().min(1).max(3).default(1.5),
}).strict();

export const PlannedExercise = z.object({
  name: z.string().min(1),
  sets: z.number().int().nonnegative(),
  reps: z.number().int().nonnegative(),
  weight: z.number().nonnegative().default(0),
  progression: ExerciseProgression.optional(),
}).strict();

// The weight a user ACTUALLY works at for one exercise, and the date that
// weight was last true. This is the fact the plan's prescription is derived
// from — not the other way round.
//
// The distinction matters: if the plan said 60 lb and the user lifted 30,
// rewriting the plan to a flat 30 would also throw away the protocol that
// said "add 5 lb a week". Anchoring instead keeps both — the anchor moves to
// 30, the protocol keeps running from 30, and week three prescribes 40.
//
// Server-written only, and only from a workout the user finished and
// explicitly confirmed (see applyExerciseBaselines). A weight the user typed
// but never lifted never lands here.
export const ExerciseBaseline = z.object({
  userId: z.string().min(1),
  // normalizeExerciseKey(exerciseName) — lowercased, punctuation-stripped, so
  // "Single-arm DB Row" and "single arm db row" are one baseline, not two.
  exerciseKey: z.string().min(1),
  // Display name as last seen, for UI and coach context.
  exerciseName: z.string().min(1),
  anchorWeightLb: z.number().nonnegative().max(2000),
  // The date the anchor was set. Progression is measured FROM here, so
  // re-anchoring restarts the clock — which is the whole point: dropping to
  // 30 lb should not immediately re-apply eight weeks of accumulated
  // progression on top of the new number.
  anchorDate: z.string().date(),
  source: z.enum(["user_session", "coach", "plan_seed"]),
  lastSessionId: z.string().optional(),
  // Rep-gate bookkeeping (workouts/rollover.ts gateProgression). A week in
  // which the exercise was skipped or reps were missed does not advance the
  // step: holdWeeks is subtracted from the weeks elapsed since the anchor.
  // consecutiveHolds counts missed-rep holds only; two in a row deloads
  // (re-anchors 10% lower). lastGateWeekIndex makes a retried rollover a
  // no-op for the gate; lastGateDate bounds which sessions count as "since".
  holdWeeks: z.number().int().nonnegative().optional(),
  consecutiveHolds: z.number().int().nonnegative().optional(),
  lastGateWeekIndex: z.number().int().nonnegative().optional(),
  lastGateDate: z.string().date().optional(),
  updatedAt: ISODateTime,
}).strict();

// A run in the plan (workouts/running.ts). Distance or time, or both.
export const PlannedRun = z.object({
  kind: z.enum(["easy", "steady", "long", "intervals", "walk_run"]),
  distanceMi: z.number().positive().max(50).optional(),
  durationMin: z.number().int().positive().max(300).optional(),
  note: z.string().max(140).optional(),
}).strict();

export const PlannedWorkoutDay = z.object({
  name: z.string().min(1),
  muscles: z.array(z.string()).default([]),
  exercises: z.array(PlannedExercise).default([]),
  // Optional, so plans written before runs existed still parse.
  runs: z.array(PlannedRun).max(3).optional(),
}).strict();

export const ActiveWorkoutSet = z.object({
  setIndex: z.number().int().nonnegative(),
  completed: z.boolean().default(false),
  reps: z.number().int().nonnegative().optional(),
  weight: z.number().nonnegative().optional(),
  // A one-side-at-a-time lift: each side's reps (`reps` is the fewer).
  leftReps: z.number().int().nonnegative().max(500).optional(),
  rightReps: z.number().int().nonnegative().max(500).optional(),
}).strict();

export const ActiveWorkoutExercise = z.object({
  exerciseIndex: z.number().int().nonnegative(),
  name: z.string().min(1),
  targetSets: z.number().int().nonnegative(),
  targetReps: z.number().int().nonnegative(),
  targetWeight: z.number().nonnegative().default(0),
  completedSets: z.array(ActiveWorkoutSet).default([]),
  exerciseDone: z.boolean().default(false),
  notes: z.string().optional(),
  // Reps are per side ("10 reps each side"), set by the user mid-workout;
  // absent = the exercise's own default (catalog `unilateral`).
  eachSide: z.boolean().optional(),
}).strict();

export const ActiveWorkoutSession = z.object({
  userId: z.string().min(1),
  sessionId: z.string().min(1),
  planId: z.string().min(1).default("current"),
  dayKey: z.string().min(1),
  workoutName: z.string().min(1),
  status: z.enum(["active", "completed", "abandoned"]).default("active"),
  startedAt: ISODateTime,
  updatedAt: ISODateTime,
  completedAt: ISODateTime.optional(),
  exercises: z.array(ActiveWorkoutExercise).default([]),
}).strict();

export const WorkoutPlan = z.object({
  userId: z.string().min(1),
  planId: z.string().min(1),
  source: z.enum(["legacy_pwa", "coach_generated", "user_edited"]),
  days: z.record(z.string(), PlannedWorkoutDay),
  // Keyed by ISO date (not weekday) — a "today only" plan-adjustment scope
  // lands here instead of `days`, so it never bleeds into the repeating
  // week. Resolving "what does the user see for date D" is:
  // dailyOverrides[D] if present, else days[weekdayOf(D)].
  // .optional() rather than .default({}) — a defaulted empty map merged via
  // set({merge:true}) DELETES existing overrides for any caller that didn't
  // send the field (verified against the emulator), which would let a plain
  // upsertWorkoutPlan wipe an accepted "today only" adjustment.
  dailyOverrides: z.record(z.string(), PlannedWorkoutDay).optional(),
  updatedAt: ISODateTime,
}).strict();

// Multi-week program — the source of truth "the rest of the plan" cascades
// through. `workoutPlans/current` (WorkoutPlan above) stays as a flattened
// snapshot of `weeks[activeWeekIndex]` so the Train tab and existing
// plan-adjustment patch code keep reading one doc; see
// workouts/program.ts for the sync helper.
export const TrainingProgramWeek = z.object({
  weekIndex: z.number().int().nonnegative(),
  days: z.record(z.string(), PlannedWorkoutDay),
}).strict();

export const TrainingProgram = z.object({
  userId: z.string().min(1),
  programId: z.string().min(1),
  // Date the program's weekIndex 0 started — used to compute which week
  // "today" falls in. Server-derived; iOS never sends weekIndex directly.
  startDate: z.string().date(),
  weeks: z.array(TrainingProgramWeek),
  activeWeekIndex: z.number().int().nonnegative(),
  source: z.enum(["coach_generated", "user_edited"]),
  updatedAt: ISODateTime,
}).strict();

export const DailyCheck = z.object({
  userId: z.string().min(1),
  date: z.string().date(),
  checks: z.record(z.string(), z.boolean()),
  updatedAt: ISODateTime,
}).strict();

export const MetricSnapshot = z.object({
  userId: z.string().min(1),
  snapshotId: z.string().min(1),
  capturedAt: ISODateTime,
  source: z.enum(["manual", "healthkit"]),
  metrics: z.object({
    steps: z.number().int().nonnegative().optional(),
    activeEnergyKcal: z.number().nonnegative().optional(),
    restingHeartRateBpm: z.number().positive().optional(),
    sleepDurationMin: z.number().nonnegative().optional(),
    bodyWeightKg: z.number().positive().optional(),
    hrvMs: z.number().positive().optional(),
  }).strict(),
  interpretationPolicy: z.literal("context_only_not_deterministic"),
}).strict();

// Phase 2 Task 2.4 — HealthKit ingestion at event-sample granularity.
//
// Per audit D7: replaces the lossy "one MetricSnapshot doc per day" pattern
// for HealthKit data. Each iOS HealthKit sample lands at
// users/{uid}/healthSamples/{sampleHash} with full provenance. Daily roll-
// ups will land in users/{uid}/derivedSummaries/ as healthContext_{date}
// docs once the rollup function ships (separate follow-up).
//
// MetricSnapshot stays for manual entries (weigh-ins typed in by hand).

export const HealthSampleCategory = z.enum([
  "steps",
  "active_energy_kcal",
  "resting_heart_rate_bpm",
  "sleep_duration_min",
  "body_weight_kg",
  "hrv_ms",
  "workout",
]);

// `sampleHash` is the document ID. iOS must compute it deterministically
// from {category, startDate, endDate, sourceBundleId, deviceUUID, value}
// so re-ingesting the same HealthKit sample is idempotent. Length ≥ 12
// (hex) keeps collisions negligible at expected sample volumes.
export const HealthSample = z.object({
  userId: z.string().min(1),
  category: HealthSampleCategory,
  value: z.number(),
  unit: z.string().min(1),
  startDate: ISODateTime,
  endDate: ISODateTime,
  sourceBundleId: z.string().optional(),
  deviceUUID: z.string().optional(),
  sampleHash: z.string().min(12),
  ingestedAt: ISODateTime,
}).strict();

// Client sends samples without userId/ingestedAt — server injects both.
export const IngestHealthSampleInput = HealthSample.omit({
  userId: true,
  ingestedAt: true,
}).strict();

export const IngestHealthSamplesRequest = z.object({
  samples: z.array(IngestHealthSampleInput).min(1).max(500),
}).strict();

export const IngestHealthSamplesResult = z.object({
  inserted: z.number().int().nonnegative(),
  duplicates: z.number().int().nonnegative(),
  rejectedNoConsent: z.array(z.string()).default([]),
}).strict();

// Daily rollup shape. Builder is a separate follow-up; defining the type
// now so callers (coach context bundle, etc.) can take a dependency.
export const DerivedHealthContext = z.object({
  userId: z.string().min(1),
  date: z.string().date(),
  totals: z.object({
    steps: z.number().nonnegative().optional(),
    activeEnergyKcal: z.number().nonnegative().optional(),
    sleepMinutes: z.number().nonnegative().optional(),
    workoutCount: z.number().int().nonnegative().optional(),
  }).strict(),
  ranges: z.object({
    restingHeartRateBpm: z.object({
      min: z.number(),
      max: z.number(),
      avg: z.number(),
    }).strict().optional(),
    hrvMs: z.object({
      min: z.number(),
      max: z.number(),
      avg: z.number(),
    }).strict().optional(),
    bodyWeightKg: z.object({
      min: z.number(),
      max: z.number(),
      avg: z.number(),
    }).strict().optional(),
  }).strict(),
  sampleCount: z.number().int().nonnegative(),
  updatedAt: ISODateTime,
}).strict();

// MYO progress layer (docs/plans/myo-progress-tracking-plan.md, slices 1-3).
//
// Derived doc at users/{uid}/derivedSummaries/progress_current — the single
// fixed-window (42-day) rollup the coach and (later) the iOS Progress
// surface read. Server-only write (see access/userScopedSchema.ts:
// derivedSummaries is server_only); rebuilt by progress/store.ts from
// workoutLogs + healthSamples + the plan/program + the profile.
//
// Conventions:
//   - Weekly arrays are CHRONOLOGICAL (oldest bucket first), one entry per
//     full 7-day bucket counting back from `computedAt`'s date — 6 buckets
//     for the 42-day window, so there is never a partial week.
//   - Series are capped (8 points, 5 lifts) to respect the prompt token
//     budget; trend fields are computed from the FULL window before capping.
//   - Sparse data degrades to empty arrays / omitted optionals, never NaN —
//     z.number() rejects NaN, so a parse failure is the backstop.

export const TrendDirection = z.enum(["up", "flat", "down"]);

export const ProgressSeriesPoint = z.object({
  date: z.string().date(),
  value: z.number(),
}).strict();

export const BodyWeightPoint = z.object({
  date: z.string().date(),
  kg: z.number().positive(),
}).strict();

// Per-lift estimated-1RM trend. e1RM via the Epley formula
// (loadKg × (1 + reps/30)) from the best set per session; bodyweight sets
// (no loadKg) are excluded — reps-at-bodyweight is a different metric
// (later slice). Lifts are the top 5 by session frequency in the window.
export const ProgressLiftTrend = z.object({
  exerciseName: z.string().min(1),
  e1rmSeries: z.array(ProgressSeriesPoint).max(8),
  // Percent change from the first to the last session e1RM in the window
  // (computed before the series is capped to 8 points). 0 when fewer than
  // two sessions exist.
  trendPct: z.number(),
}).strict();

// One lens-framed highlight — a server-templated string pair rendered
// verbatim by the iOS "through your protocol's eyes" card and carried into
// the coach's <progress_summary> context. Deterministic: the builder
// (progress/build.ts computeLensHighlights) templates every framing/note
// from numbers that exist in the same summary — no LLM call, no invented
// trends. The coach-prompt lens guardrail applies verbatim: a protocol
// shapes emphasis and explanation, never what is safe. In particular the
// blueprint lens never surfaces supplements / biomarkers / age-reversal,
// and the sims lens makes no cycle claims without (future, consent-gated)
// cycle data.
export const ProgressLensHighlight = z.object({
  // Which computed metric the highlight frames, e.g. "consistency",
  // "volume_trend", "top_lift_e1rm", "streak".
  metric: z.string().min(1).max(40),
  framing: z.string().min(1).max(120),
  note: z.string().min(1).max(200),
}).strict();

// ---------------------------------------------------------------------------
// Training intelligence (docs/plans/myo-training-intelligence.md)
// ---------------------------------------------------------------------------

// Why a lift's prescribed weight changed. Written server-side to
// users/{uid}/progressionEvents/{eventId}; every change to what the user is
// told to lift gets one, so History can show the timeline with reasons.
export const ProgressionEventKind = z.enum([
  "session_up",          // every rep hit at this weight last session → next session one step up
  "weekly_up",           // the weekly rollover advanced it (progression rule)
  "hold_missed_reps",    // reps missed → stays
  "hold_not_trained",    // not trained since the last step → stays
  "deload",              // two missed-rep holds → down 10%
  "changed_in_workout",  // the user (or the coach, by voice) lifted a different weight than prescribed
  "plan_change",         // an approved plan adjustment changed it
  "reps_changed",        // the user's rep target for the lift changed (theirs, or kept from a finish card); weight unchanged
]);

export const ProgressionEvent = z.object({
  userId: z.string().min(1),
  eventId: z.string().min(1).max(200),
  exerciseKey: z.string().min(1).max(120),
  exerciseName: z.string().min(1).max(80),
  date: z.string().date(),
  kind: ProgressionEventKind,
  fromLb: z.number().nonnegative().max(2000),
  toLb: z.number().nonnegative().max(2000),
  // Plain words for the timeline: "all 3×10 hit at 35 lb".
  reason: z.string().max(160),
  sessionId: z.string().min(1).optional(),
  createdAt: ISODateTime,
}).strict();

export const PersonalRecord = z.object({
  exerciseName: z.string().min(1).max(80),
  // heaviest = most weight for any reps; most_reps = most reps at a weight
  // the user has lifted before; best_e1rm = best Epley estimate.
  kind: z.enum(["heaviest", "most_reps", "best_e1rm"]),
  weightLb: z.number().nonnegative().max(2000),
  reps: z.number().int().nonnegative().max(500),
  e1rmLb: z.number().nonnegative().max(3000).optional(),
  date: z.string().date(),
  sessionId: z.string().min(1).optional(),
}).strict();

// done = a workout logged that day; missed = a planned training day in the
// past with no log; rest = no training planned and none logged; today =
// today, not yet trained; planned = a future training day this week;
// extra = trained on a day that wasn't planned.
export const TrainingDayStatus = z.enum(["done", "missed", "rest", "today", "planned", "extra"]);

// users/{uid}/derivedSummaries/training_history — built server-side after
// every finished workout (and when stale on read). Everything History and
// the workout brain need in one small doc. Weights are POUNDS (the app's
// unit); logs store kg and are converted.
export const TrainingHistory = z.object({
  userId: z.string().min(1),
  computedAt: ISODateTime,
  // The user's local date it was built for (clientDate when known).
  today: z.string().date(),
  // Weeks are calendar weeks, Monday to Sunday. A week counts when the
  // sessions logged in it reach the plan's training days for that week.
  // The current week only adds to the streak once it's met; while it's in
  // progress it neither adds nor breaks.
  streak: z.object({
    currentWeeks: z.number().int().nonnegative(),
    bestWeeks: z.number().int().nonnegative(),
    thisWeekMet: z.boolean(),
  }).strict(),
  thisWeek: z.object({
    weekStart: z.string().date(),
    planned: z.number().int().nonnegative(),
    done: z.number().int().nonnegative(),
    volumeLb: z.number().nonnegative(),
    // Mean perceivedEffort (1-10) of this week's sessions, when any gave one.
    avgEffort: z.number().min(1).max(10).optional(),
  }).strict(),
  // The last 8 full weeks plus the current week, oldest first, one entry per
  // day up to the end of this week (Sunday).
  calendar: z.array(z.object({
    date: z.string().date(),
    dayKey: z.enum(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]),
    status: TrainingDayStatus,
    // The planned session's name (missed/planned/today) or the logged
    // workout's title (done/extra).
    name: z.string().max(80).optional(),
    sessionId: z.string().min(1).optional(),
  }).strict()).max(63),
  // This week's missed planned days, most recent first, with the muscles
  // each trains (for "do Thursday's session today?" and muscle-overlap checks).
  missedThisWeek: z.array(z.object({
    date: z.string().date(),
    dayKey: z.enum(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]),
    name: z.string().max(80),
    muscles: z.array(z.string().max(40)).max(12),
  }).strict()).max(7),
  // Muscles trained in sessions logged yesterday or today (for the 48 h
  // overlap rule when picking a session).
  recentMuscles: z.array(z.string().max(40)).max(20),
  // Lifts with load history, most recently trained first.
  lifts: z.array(z.object({
    exerciseKey: z.string().min(1).max(120),
    exerciseName: z.string().min(1).max(80),
    // What the plan prescribes now (baseline / plan weight), else the last
    // weight lifted.
    currentLb: z.number().nonnegative().max(2000),
    // The first weight logged for it.
    startLb: z.number().nonnegative().max(2000),
    firstDate: z.string().date(),
    lastDate: z.string().date(),
    sessions: z.number().int().nonnegative(),
    // Newest first.
    events: z.array(z.object({
      date: z.string().date(),
      kind: ProgressionEventKind,
      fromLb: z.number().nonnegative().max(2000),
      toLb: z.number().nonnegative().max(2000),
      reason: z.string().max(160),
    }).strict()).max(20),
    // Best e1RM per session (lb), oldest first, up to 12 points.
    e1rmSeries: z.array(z.object({ date: z.string().date(), value: z.number().nonnegative() }).strict()).max(12),
    prs: z.array(PersonalRecord).max(3),
  }).strict()).max(12),
  // Newest first, across all lifts.
  recentRecords: z.array(PersonalRecord).max(10),
}).strict();

// Returned by finishWorkoutSession as `trainingRecap` (beside the existing
// journey `recap` {lines, firstWorkout}, which stays as it was) for the
// post-workout card and the coach's wrap-up line.
export const TrainingRecap = z.object({
  // Records set in THIS session.
  records: z.array(PersonalRecord).max(5),
  // Weights changed for next time because of this session.
  nextWeights: z.array(z.object({
    exerciseName: z.string().min(1).max(80),
    fromLb: z.number().nonnegative().max(2000),
    toLb: z.number().nonnegative().max(2000),
    reason: z.string().max(160),
  }).strict()).max(10),
  // Rep targets changed for next time: the user changed them in this session.
  nextReps: z.array(z.object({
    exerciseName: z.string().min(1).max(80),
    fromReps: z.number().int().nonnegative().max(500),
    toReps: z.number().int().nonnegative().max(500),
  }).strict()).max(10).optional(),
  // Per lift vs the last time it was done (top set): weight and reps deltas.
  comparedToLast: z.array(z.object({
    exerciseName: z.string().min(1).max(80),
    deltaLb: z.number().optional(),
    deltaReps: z.number().int().optional(),
  }).strict()).max(10),
  volumeLb: z.number().nonnegative(),
  previousVolumeLb: z.number().nonnegative().optional(),
  // Streak after this session (weeks).
  streakWeeks: z.number().int().nonnegative(),
}).strict();

export const ProgressSummary = z.object({
  userId: z.string().min(1),
  computedAt: ISODateTime,
  windowDays: z.literal(42),
  adherence: z.object({
    // plannedSessions = plan's non-empty training days per week × the week
    // buckets since the user started (profile created or first log, capped
    // at 6).
    plannedSessions: z.number().int().nonnegative(),
    completedSessions: z.number().int().nonnegative(),
    // Per-bucket completed/planned, clamped to [0, 1]; zeros when no plan.
    weeklyRate: z.array(z.number().min(0).max(1)).max(6),
    // Consecutive buckets (newest backwards) meeting the plan's weekly
    // training-day count. 0 when the plan has no training days.
    streakWeeks: z.number().int().nonnegative(),
  }).strict(),
  volume: z.object({
    // Σ reps × loadKg per bucket (each entry in a log's sets array is one
    // set). Sets without both reps and loadKg contribute 0.
    weeklyTotals: z.array(z.number().nonnegative()).max(6),
    trend: TrendDirection,
  }).strict(),
  lifts: z.array(ProgressLiftTrend).max(5),
  body: z.object({
    // Daily-averaged weight points (HealthKit body_weight_kg samples +
    // manual metricSnapshots), downsampled evenly to ≤8 points with the
    // endpoints preserved.
    weightSeries: z.array(BodyWeightPoint).max(8),
    // Mean of the trailing 7 calendar days' points (falls back to the most
    // recent point when the data is older than a week). Omitted with no data.
    rollingAvgKg: z.number().positive().optional(),
    // Least-squares slope over the full window's daily points, as percent of
    // mean body weight per week. Omitted with <2 points.
    trendPctPerWeek: z.number().optional(),
    // Which way "good" points for THIS user's goal (profile.goals):
    // fat_loss → down, muscle_gain → up, everything else → flat.
    goalDirection: z.enum(["down", "up", "flat"]),
    // PURE SAFETY flag: false only when weight loss exceeds 1%/wk — the
    // rate that's a caution under every goal. A plateau under a fat-loss
    // goal stays TRUE (off-target ≠ unsafe); derive "on track" from
    // trendPctPerWeek + goalDirection. True when no trend is computable —
    // absence of data is not evidence of an unsafe rate.
    withinSafeBand: z.boolean(),
  }).strict(),
  // healthSamples-derived recovery trends — optional, not populated in
  // slices 1-3 (defined so consumers can take the dependency now).
  recovery: z.object({
    hrvTrend: TrendDirection.optional(),
    sleepConsistency: z.number().min(0).max(1).optional(),
    restingHrTrend: TrendDirection.optional(),
  }).strict().optional(),
  // Highlights framed per profile.preferences.coachingLens. OPTIONAL and
  // NOT defaulted — persisted docs written before slice 5 must still parse,
  // and the builder omits the field (never writes []) for lens "none" or
  // when no data exists to frame, so consumers can gate rendering on
  // presence alone.
  lensHighlights: z.array(ProgressLensHighlight).max(3).optional(),
}).strict();

// Phase 3 Task 3.4 — Audit log for sensitive writes.
//
// Records WHAT happened (eventType + actor) and WHEN, never WHAT VALUE. The
// audit log is for "did the user grant consent on X date" type questions —
// not for replaying values, which would leak PII into a log surface.
//
// payloadHash is a 16-char prefix of sha256(JSON(payload)). Enough to detect
// "two events refer to the same payload" without exposing the payload itself.

export const AuditEventType = z.enum([
  "memory_fact_written",
  "memory_fact_confirmed",
  "memory_fact_deleted",
  "consent_granted",
  "consent_revoked",
  "health_samples_ingested",
  "daily_spend_cap_reached",
  "account_deletion_requested",
  // Both of these mutate the user's plan without a review card, under the
  // "narrow deterministic edit" carve-out in the flexible-adaptation plan.
  // No review card means the audit log is the only record that it happened.
  "exercise_swapped",
  "exercise_baseline_rebaselined",
  "exercise_reps_rebaselined",
  "profile_name_set",
  // Goal, experience, equipment or schedule changed after onboarding (from
  // the You screen or by telling the coach); the plan may be rebuilt.
  "training_setup_changed",
  // Social prototype: a mutual friend connection was made or left.
  "social_connection_added",
  "social_connection_removed",
]);

export const AuditActor = z.enum(["user", "coach", "system"]);

export const AuditEvent = z.object({
  eventId: z.string().min(1),
  eventType: AuditEventType,
  actor: AuditActor,
  timestamp: ISODateTime,
  payloadHash: z.string().optional(),
  // Correlates audit events back to the coach turn that produced them.
  turnId: z.string().optional(),
  // Lets a multi-step user action (e.g. consent grant + healthkit init)
  // get grouped under one ID for later review.
  correlationId: z.string().optional(),
}).strict();

export const ConsentRecord = z.object({
  userId: z.string().min(1),
  recordId: z.string().min(1),
  category: DataCategory,
  purpose: z.string().min(1),
  granted: z.boolean(),
  grantedAt: ISODateTime.optional(),
  revokedAt: ISODateTime.optional(),
  scope: z.object({
    read: z.boolean().default(false),
    write: z.boolean().default(false),
    share: z.boolean().default(false),
    retrieval: z.boolean().default(false),
  }).strict(),
  policyVersion: z.string().min(1),
}).strict();

export const CoachMessage = z.object({
  messageId: z.string().min(1),
  role: z.enum(["user", "coach", "tool", "system"]),
  content: z.string(),
  /** Coach replies in voice mode: the part the voice reads (coach/spoken.ts). */
  spokenContent: z.string().optional(),
  timestamp: ISODateTime,
  riskLevel: RiskLevel.optional(),
  inputMode: CoachInputMode.optional(),
  coachTips: CoachTips.optional(),
  coachTone: CoachTone.optional(),
  liveWorkout: LiveWorkoutState.optional(),
  liveContext: LiveCoachContext.optional(),
  structuredAnswer: z.record(z.string(), z.unknown()).optional(),
  turnId: z.string().optional(),
  toolCallIds: z.array(z.string()).default([]),
}).strict();

export const ResearchCorpusEntry = z.object({
  entryId: z.string().min(1),
  title: z.string().min(1),
  sourceName: z.string().min(1),
  sourceUrl: z.string().url().optional(),
  sourceType: z.enum([
    "government_guideline",
    "medical_society_guideline",
    "internal_domain_seed",
    "expert_reviewed_note",
  ]),
  reviewedAt: ISODateTime,
  tags: z.array(z.string()).default([]),
  appliesTo: z.array(z.string()).default([]),
  summary: z.string().min(1),
  claims: z.array(z.string()).default([]),
  safetyBoundaries: z.array(z.string()).default([]),
  staleAfter: ISODateTime.optional(),
}).strict();

export const NutritionTargets = z.object({
  calories: z
    .object({
      min: z.number().int().positive(),
      max: z.number().int().positive(),
      note: z.string().min(1),
    }).strict()
    .optional(),
  proteinGrams: z.object({
    min: z.number().int().positive(),
    max: z.number().int().positive(),
  }).strict(),
  assumptions: z.array(z.string()).default([]),
  safetyNotes: z.array(z.string()).default([]),
}).strict();

export const ProgramProposal = z.object({
  userId: z.string().min(1),
  proposalId: z.string().min(1),
  source: z.literal("onboarding"),
  decision: z.enum(["pending", "accepted", "rejected", "edited"]).default("pending"),
  profile: UserHealthProfile,
  workoutPlan: WorkoutPlan,
  nutritionTargets: NutritionTargets,
  createdAt: ISODateTime,
  decidedAt: ISODateTime.optional(),
}).strict();

export const PlanAdjustmentProposal = z.object({
  userId: z.string().min(1),
  proposalId: z.string().min(1),
  source: z.enum(["coach_chat", "workout_detail", "system"]),
  decision: PlanAdjustmentDecision.default("pending"),
  category: PlanAdjustmentCategory,
  riskLevel: RiskLevel,
  originalUserText: z.string().min(1),
  summary: z.string().min(1),
  rationale: z.string().min(1),
  appliesTo: z.object({
    planId: z.string().min(1).default("current"),
    dayKey: z.string().min(1).optional(),
    exerciseName: z.string().min(1).optional(),
    // How far the accepted patch reaches. Undefined means "not yet decided"
    // — the deterministic classifier never sets this; the iOS proposal card
    // collects it at accept time (see AcceptPlanAdjustmentProposalRequest),
    // and a future LLM tool call may set it directly when the user already
    // specified scope in their message.
    scope: PlanAdjustmentScope.optional(),
  }).strict(),
  proposedPlanPatch: z.object({
    type: z.enum([
      "review_only",
      "modify_exercise",
      "replace_exercise",
      "shorten_workout",
      "reschedule_day",
      "replace_day_focus",
      "clear_overrides",
      "reentry_ramp",
    ]),
    title: z.string().min(1),
    changes: z.array(z.string().min(1)).default([]),
    replacementDay: PlannedWorkoutDay.optional(),
    // Exercise-level diff against the target day's current exercises —
    // an alternative to `replacementDay` for patches that only add/remove
    // a subset rather than swapping the whole day.
    removeExercises: z.array(z.string().min(1)).default([]),
    addExercises: z.array(PlannedExercise).default([]),
    // Multi-day patch (model-authored substitutions, e.g. a back-safe
    // week). When present it wins over the single-day fields above; each
    // entry swaps that weekday's content wholesale. Bounded at the tool
    // layer (≤7 days, ≤12 exercises/day) and re-validated here.
    dayPatches: z
      .array(
        z.object({
          dayKey: z.string().min(1),
          replacementDay: PlannedWorkoutDay,
        }).strict(),
      )
      .max(7)
      .optional(),
    // clear_overrides patches carry no day content — accept deletes all
    // future-dated dailyOverrides so the template shows through again.
    clearOverrides: z.boolean().optional(),
    // Re-entry ramp: week 0 is the user's CURRENT week (today through
    // Sunday), week 1 the next calendar week, and so on. Accept materializes
    // each week by scaling the baseline template — the model authors the
    // shape of the return, never the exercises, so a ramp can't smuggle in
    // movements the user never programmed. Bounded at 6 weeks; beyond that
    // it stops being a return and becomes a new program.
    rampWeeks: z.array(ReentryRampWeek).min(1).max(6).optional(),
    // The materialized ramp, computed at PROPOSE time from the live template,
    // so the approval card can show every session — real exercises, sets, and
    // loads — instead of only "60% of normal". A percentage is not reviewable
    // content: no user can derive "Back Squat 3×5 @ 135" from it, and the
    // scaling rounds. Accept re-derives from the template rather than reading
    // this back, so it is a PREVIEW, not the source of truth; the dates shift
    // if the user approves on a later day (the card says so).
    // 6 weeks × 7 days is the ceiling implied by rampWeeks' own bound.
    rampDays: z
      .array(z.object({ date: z.string().min(1), day: PlannedWorkoutDay }).strict())
      .max(42)
      .optional(),
  }).strict(),
  sourceCorpusEntryIds: z.array(z.string()).default([]),
  safetyNotes: z.array(z.string()).default([]),
  requiresFollowUp: z.boolean().default(false),
  // Days until the coach checks back in after this change is accepted
  // (injury adjustments schedule a recovery re-check). Clamped 3–14.
  recoveryDays: z.number().int().min(3).max(14).optional(),
  structuredAnswer: z.record(z.string(), z.unknown()).optional(),
  createdAt: ISODateTime,
  decidedAt: ISODateTime.optional(),
}).strict();

// A scheduled coach check-in ("it's been 5 days since we eased off for
// your back — feeling better?"). Written server-side when an injury
// adjustment is accepted; a daily scheduled function delivers due ones as
// coach messages and flips status to sent. Server-only collection.
export const CoachFollowUp = z.object({
  userId: z.string().min(1),
  followUpId: z.string().min(1),
  kind: z.enum(["injury_recheck"]),
  // Plain-language context baked into the check-in message.
  context: z.string().min(1).max(300),
  proposalId: z.string().min(1),
  dueAt: ISODateTime,
  status: z.enum(["scheduled", "sent", "cancelled", "failed"]).default("scheduled"),
  createdAt: ISODateTime,
  sentAt: ISODateTime.optional(),
}).strict();

export const CoachSession = z.object({
  userId: z.string().min(1),
  sessionId: z.string().min(1),
  startedAt: ISODateTime,
  endedAt: ISODateTime.optional(),
  messages: z.array(CoachMessage).default([]),
  outcome: z
    .enum(["active", "completed", "abandoned", "blocked_by_safety"])
    .default("active"),
}).strict();

export const CoachResponse = z.object({
  responseId: z.string().min(1),
  userId: z.string().min(1),
  sessionId: z.string().min(1),
  format: z.literal("coach_response_v1"),
  message: z.string(),
  riskLevel: RiskLevel.default("low"),
  toolCards: z
    .array(
      z.object({
        type: z.enum([
          "planned_workout",
          "workout_logged",
          "progress_summary",
          "follow_up_question",
          "safety_notice",
        ]),
        title: z.string().min(1),
        body: z.string().optional(),
        payload: z.record(z.string(), z.unknown()).default({}),
      }).strict(),
    )
    .default([]),
  memoryWriteCandidates: z.array(CoachMemoryFact).default([]),
  corpusEntryIds: z.array(z.string()).default([]),
  requiredUserAction: z
    .enum([
      "none",
      "answer_follow_up",
      "grant_consent",
      "seek_clinician",
      "contact_emergency_services",
    ])
    .default("none"),
}).strict();

export type CoachAgentContract = z.infer<typeof CoachAgentContract>;
export type UserHealthProfile = z.infer<typeof UserHealthProfile>;
export type CoachMemoryFact = z.infer<typeof CoachMemoryFact>;
export type ActiveWorkoutExercise = z.infer<typeof ActiveWorkoutExercise>;
export type ActiveWorkoutSession = z.infer<typeof ActiveWorkoutSession>;
export type WorkoutLog = z.infer<typeof WorkoutLog>;
export type WorkoutPlan = z.infer<typeof WorkoutPlan>;
export type TrainingProgramWeek = z.infer<typeof TrainingProgramWeek>;
export type TrainingProgram = z.infer<typeof TrainingProgram>;
export type DailyCheck = z.infer<typeof DailyCheck>;
export type MetricSnapshot = z.infer<typeof MetricSnapshot>;
export type ConsentRecord = z.infer<typeof ConsentRecord>;
export type CoachSession = z.infer<typeof CoachSession>;
export type CoachResponse = z.infer<typeof CoachResponse>;
export type ProgramProposal = z.infer<typeof ProgramProposal>;
export type PlanAdjustmentProposal = z.infer<typeof PlanAdjustmentProposal>;
export type CoachFollowUp = z.infer<typeof CoachFollowUp>;
export type PlanAdjustmentScope = z.infer<typeof PlanAdjustmentScope>;
export type ResearchCorpusEntry = z.infer<typeof ResearchCorpusEntry>;
export type HealthSampleCategory = z.infer<typeof HealthSampleCategory>;
export type HealthSample = z.infer<typeof HealthSample>;
export type IngestHealthSampleInput = z.infer<typeof IngestHealthSampleInput>;
export type IngestHealthSamplesRequest = z.infer<typeof IngestHealthSamplesRequest>;
export type IngestHealthSamplesResult = z.infer<typeof IngestHealthSamplesResult>;
export type DerivedHealthContext = z.infer<typeof DerivedHealthContext>;
export type TrendDirection = z.infer<typeof TrendDirection>;
export type ProgressSeriesPoint = z.infer<typeof ProgressSeriesPoint>;
export type BodyWeightPoint = z.infer<typeof BodyWeightPoint>;
export type ProgressLiftTrend = z.infer<typeof ProgressLiftTrend>;
export type ProgressLensHighlight = z.infer<typeof ProgressLensHighlight>;
export type ProgressSummary = z.infer<typeof ProgressSummary>;
export type ProgressionEvent = z.infer<typeof ProgressionEvent>;
export type ProgressionEventKind = z.infer<typeof ProgressionEventKind>;
export type PersonalRecord = z.infer<typeof PersonalRecord>;
export type TrainingHistory = z.infer<typeof TrainingHistory>;
export type TrainingRecap = z.infer<typeof TrainingRecap>;
export type CoachingLens = z.infer<typeof CoachingLens>;
export type AuditEventType = z.infer<typeof AuditEventType>;
export type AuditActor = z.infer<typeof AuditActor>;
export type AuditEvent = z.infer<typeof AuditEvent>;
