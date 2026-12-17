import { createRequire } from "node:module";
import { randomUUID } from "node:crypto";
import type { CollectionReference, DocumentReference } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import { defineSecret } from "firebase-functions/params";
import { SynthesizeSpeechRequest, coachAllowedForSignInProvider, synthesizeSpeech, ttsAllowedForSignInProvider } from "./voice/speech.js";
import { assertPaidCallsOpen } from "./usage/globalGuard.js";
import { checkDailyUsageCap, recordCoachTurnUsage } from "./usage/cap.js";
import { onDocumentCreated, onDocumentWritten } from "firebase-functions/v2/firestore";
import { rebuildMemoryBrief } from "./coach/memoryBrief.js";
import {
  SOCIAL_CONSENT_CATEGORY,
  SOCIAL_CONSENT_RECORD_ID,
  acceptSocialInvite,
  createSocialInvite,
  leaveSocialConnection,
  listSocialFriends,
  publishSocialActivity,
  removeSocialData,
  removeSocialDataBestEffort,
  requireSocialEnabled,
} from "./social/store.js";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { HttpsError, onCall } from "firebase-functions/v2/https";
import { z } from "zod";
import { db } from "./firebase.js";
import { orchestrateCoachTurn } from "./coach/orchestrate.js";
import {
  IosCoachMessageRequest,
  handleSendCoachMessage,
  isRecord,
} from "./coach/sendMessage.js";
import { sweepCoachFollowUps } from "./followups/sweep.js";
import { runHabitMetrics } from "./journey/metrics.js";
import { TrainingSetupChange, updateTrainingSetup } from "./workouts/trainingSetup.js";
import { recomputeProgressSummaryIfStale } from "./progress/store.js";
import { refreshTrainingHistoryIfStale } from "./progress/trainingHistoryStore.js";
import { currentDateISO } from "./workouts/planAdjustments.js";
import type { CoachConfig } from "./coach/prompt.js";
import {
  CoachMemoryFact,
  CoachTips,
  CoachTone,
  LiveCoachContext,
  LiveWorkoutState,
  TrainingExperience,
  TrainingFocus,
  ConsentRecord,
  DailyCheck,
  IngestHealthSamplesRequest,
  UserHealthProfile,
  WorkoutLog,
  WorkoutPlan,
} from "./contracts/coach-agent.js";
import { ingestHealthSamples as ingestHealthKitSamples } from "./health/ingest.js";
import { forgetTurnRecovery } from "./health/recovery.js";
import {
  recordAuditEvent,
  recordAuditEventBestEffort,
} from "./audit/log.js";
import { getAuth } from "firebase-admin/auth";
import {
  coachSessionPath,
  consentRecordPath,
  dailyCheckPath,
  deletedAccountPath,
  memoryFactPath,
  profilePath,
  userRoot,
  workoutPlanPath,
  workoutLogPath,
  coachSessionMessagePath,
} from "./paths.js";
import {
  FinishWorkoutSessionRequest,
  AbandonWorkoutSessionRequest,
  RateWorkoutSessionRequest,
  rateWorkoutSession,
  abandonWorkoutSession,
  StartWorkoutSessionRequest,
  finishWorkoutSession,
  startWorkoutSession,
} from "./workouts/activeWorkout.js";
import {
  AcceptPlanAdjustmentProposalRequest,
  acceptPlanAdjustmentProposal as acceptPlanAdjustmentProposalCore,
  expireStalePendingProposals,
} from "./workouts/planAdjustments.js";
import {
  GetExerciseSwapOptionsRequest,
  SwapExerciseRequest,
  getExerciseSwapOptions,
  swapExercise,
} from "./workouts/exerciseSwap.js";
import { ApplyExerciseBaselinesRequest } from "./workouts/exerciseBaselines.js";
import { GetSessionAlternativesRequest, getSessionAlternatives } from "./workouts/sessionAlternatives.js";
import { applyExerciseBaselines } from "./workouts/rebaseline.js";
import { appStoreVerifier } from "./billing/appStoreVerifier.js";
import {
  SyncAppStoreTransactionsRequest,
  appleSubjectFrom,
  deleteBillingRecords,
  loadEntitlement,
  requireEntitlement,
  syncAppStoreTransactions,
} from "./billing/entitlement.js";
import { ApplyRepTargetsRequest, applyRepTargets } from "./workouts/repTargets.js";
import { writeRegeneratedPlanAndProgram } from "./workouts/program.js";
import { rolloverTrainingPrograms } from "./workouts/rollover.js";
import { safeLogger } from "./logging/safeLogger.js";
import { checkDailyTtsCap, recordTtsUsage } from "./usage/cap.js";
import {
  OPENAI_REALTIME_MODEL_DEFAULT,
  liveOpenAIEnabled,
  mintOpenAIRealtimeSecret,
  openAISessionConfig,
} from "./coach/liveOpenAI.js";
import {
  CoachLiveToolRequest,
  LIVE_HANDOVERS_PER_DAY_DEFAULT,
  LIVE_MINTS_PER_DAY_DEFAULT,
  LIVE_MODEL_DEFAULT,
  LIVE_VOICE_DEFAULT,
  RecordLiveTurnRequest,
  StartLiveCoachSessionRequest,
  buildLiveSystemInstruction,
  liveAllowedForSignInProvider,
  liveBrainSetup,
  liveVoiceEnabled,
  mintLiveToken,
  liveProvider,
  recordLiveTurn,
  runLiveTool,
  takeLiveMint,
} from "./coach/liveSession.js";
import { selectCoachModelProvider } from "./coach/modelProvider.js";

// Phase 3 Task 3.2 — App Check enforcement (env-gated).
//
// Enforcement is driven by IRONBOI_ENFORCE_APP_CHECK and defaults OFF.
// It was disabled because a Debug build whose debug token wasn't
// registered had every callable — including profile save — rejected with
// app:INVALID while auth was VALID. Auth still protects every function.
// See docs/audits/myo-engineering-qa-2026-06-23.md.
//
// TO FLIP IT ON (console prerequisites first — full steps in
// docs/operations/appcheck-enable-runbook.md):
//   1. Register the iOS app for App Attest in Firebase Console → App Check,
//      and register developer debug tokens.
//   2. Add IRONBOI_ENFORCE_APP_CHECK=true to functions/.env.<project>.
//   3. Run a FULL `firebase deploy --only functions --project <project>`.
// Never flip it per-service with `gcloud run services update` — one flag
// gates every callable across all services; flipping one creates a
// split-brain, and the next firebase deploy silently clobbers gcloud-set
// env anyway (same rule as IRONBOI_COACH_TOOL_LOOP_ENABLED).
//
// When enforced, every callable REQUIRES a valid App Check token: iOS vends
// them via AppAttestProvider (Release) or AppCheckDebugProvider (Debug) and
// the Firebase SDK ships them automatically. consumeAppCheckToken makes each
// token one-shot (no replay).
//
// The onCall surface is the ONLY surface: the bearer-token *Http twins
// that the iOS app used before the callable migration (and that never
// verified App Check) were retired on 2026-10-07, so flipping this flag
// protects all real traffic. Before flipping it, confirm in the logs that
// app_check_presence reports outcome:present from a current build — as of
// 2026-10-07 build 34 the tokens it sends fail to decode (App Attest is
// not yet registered in the console), and enforcement would reject every
// call.
export function callableOpts(env: NodeJS.ProcessEnv = process.env) {
  const enforced = env.IRONBOI_ENFORCE_APP_CHECK === "true";
  // Consumption is a SEPARATE opt-in: one-shot tokens + the iOS SDK's
  // cached-token reuse means high-frequency callable traffic (which the
  // client migration makes the norm) would replay-reject every call after
  // the first within a token lifetime. Only enable after the client adopts
  // limited-use tokens (HTTPSCallableOptions(requireLimitedUseAppCheckTokens))
  // — see docs/operations/appcheck-enable-runbook.md.
  const consume = env.IRONBOI_CONSUME_APP_CHECK === "true";
  return {
    region: "us-central1",
    enforceAppCheck: enforced,
    consumeAppCheckToken: enforced && consume,
  } as const;
}

export const CALLABLE_OPTS = callableOpts();
import {
  AcceptProgramProposalRequest,
  OnboardingAnswerRequest,
  acceptProgramProposal as acceptProgramProposalCore,
  buildWorkoutPlanFromProfile,
  processOnboardingAnswer,
} from "./onboarding/flow.js";
import { modelUnderstander } from "./onboarding/understand.js";

const require = createRequire(import.meta.url);

// Cast at the JSON boundary — validate-phase0 enforces the JSON conforms
// to CoachAgentContract at build time, so we trust the shape downstream
// and carry a real type through. Avoids `as never` later.
const coach = require("./coach/ironboi-coach.v0.json") as CoachConfig;
const seed = require("./domain/ironlab-seed.json");
const geminiApiKey = defineSecret("GEMINI_API_KEY");
const openRouterApiKey = defineSecret("OPENROUTER_API_KEY");
const openAIApiKey = defineSecret("OPENAI_API_KEY");

// A malformed payload must surface as invalid-argument (not opaque
// INTERNAL) and leave an operator log breadcrumb (issue paths, never
// values).
function parseCallablePayload<T>(schema: { parse(input: unknown): T }, data: unknown, endpoint: string): T {
  try {
    return schema.parse(data ?? {});
  } catch (error) {
    if (error instanceof z.ZodError) {
      safeLogger.warn("Callable rejected invalid request", {
        event: "callable_invalid_request",
        errorCode: endpoint,
        errorDetail: error.issues
          .slice(0, 5)
          .map((issue) => `${issue.path.join(".")}:${issue.code}`)
          .join(","),
      });
      throw new HttpsError("invalid-argument", "invalid_request");
    }
    throw error;
  }
}

// Pre-enforcement telemetry for the App Check flip
// (docs/operations/appcheck-enable-runbook.md). With enforcement off, a
// missing token costs nothing — so nothing tells us whether the app's
// Release builds are actually minting valid App Attest tokens. This logs
// what enforcement WOULD have seen on a few high-traffic callables; flip
// IRONBOI_ENFORCE_APP_CHECK only after real device traffic shows
// outcome:present here. Deliberately not on every callable — three
// endpoints the app hits constantly is signal enough, and `request.app`
// is only populated for VALID tokens, which is exactly the question.
function logAppCheckPresence(endpoint: string, hasApp: boolean, userId: string) {
  safeLogger.info("App Check token presence", {
    event: "app_check_presence",
    userId,
    errorCode: endpoint,
    outcome: hasApp ? "present" : "absent",
  });
}

function requireUserId(auth?: { uid?: string }) {
  if (!auth?.uid) {
    throw new HttpsError("unauthenticated", "Sign in is required.");
  }
  return auth.uid;
}

function stripUserId<T extends Record<string, unknown>>(value: T, userId: string) {
  return { ...value, userId };
}

function requireAdmin(auth?: { token?: Record<string, unknown>; uid?: string }) {
  requireUserId(auth);
  if (auth?.token?.admin !== true) {
    throw new HttpsError("permission-denied", "Admin access is required.");
  }
}

// maybeApplyWorkoutPlanAdjustment and the shared coach-message handler
// live in ./coach/sendMessage.ts so the logic is unit-testable in the
// emulator suite.

async function deleteDocumentTree(ref: DocumentReference, keep: ReadonlySet<string> = new Set()) {
  const collections = await ref.listCollections();
  await Promise.all(collections.filter((c) => !keep.has(c.id)).map(deleteCollectionTree));
  if (keep.size === 0) await ref.delete();
}

// "Start over" must not reset the day's spend counters: with usage/ inside
// users/{uid}/**, a plain wipe let any account zero its message, token and
// spoken-character caps between bursts. deleteAccount still removes
// everything (the account is gone; the caps die with it).
const RESET_KEEPS: ReadonlySet<string> = new Set(["usage"]);

async function deleteCollectionTree(collection: CollectionReference) {
  const snapshot = await collection.get();
  for (const doc of snapshot.docs) {
    await deleteDocumentTree(doc.ref);
  }
}

// Regenerate the user's workoutPlans/current doc from their CURRENT
// profile and the seed default plan. Useful when:
//   - The plan-generation rules change (e.g. the M/W/F vs Mon-Wed
//     distribution fix in commit 449862b — existing plans don't get
//     rewritten automatically)
//   - The user updates preferences on the You tab and wants the plan
//     to reflect them without re-running the chat-based onboarding
//
// Overwrites the existing plan doc. The iOS UI puts a confirm step in
// front of this — the callable itself doesn't second-guess.
// Throws HttpsError("failed-precondition") when the profile is missing.
export async function handleRegenerateWorkoutPlan(userId: string) {
  const profileSnap = await db.doc(profilePath(userId)).get();
  if (!profileSnap.exists) {
    throw new HttpsError("failed-precondition", "profile_not_found");
  }
  const profileData = profileSnap.data() ?? {};
  // We only need schedule.daysPerWeek + schedule.preferredDays and the
  // training focus. Coerce a minimal object so this works for partial
  // profiles too — a user who edited daysPerWeek alone on the You tab still
  // gets a plan.
  // Saved under preferences (onboarding, the You tab); top level is legacy.
  const focus = TrainingFocus.safeParse(profileData.preferences?.trainingFocus ?? profileData.trainingFocus);
  const experience = TrainingExperience.safeParse(profileData.trainingExperience);
  const profile = {
    trainingFocus: focus.success ? focus.data : undefined,
    equipment: Array.isArray(profileData.equipment) ? (profileData.equipment as string[]) : undefined,
    trainingExperience: experience.success ? experience.data : undefined,
    goals: Array.isArray(profileData.goals) ? (profileData.goals as string[]) : undefined,
    schedule: {
      daysPerWeek: typeof profileData.schedule?.daysPerWeek === "number"
        ? profileData.schedule.daysPerWeek
        : 3,
      preferredDays: Array.isArray(profileData.schedule?.preferredDays)
        ? (profileData.schedule.preferredDays as string[])
        : [],
    },
    running: profileData.running,
  };

  const now = new Date().toISOString();
  const plan = buildWorkoutPlanFromProfile(
    userId,
    profile,
    seed.DEFAULT_PLAN,
    now,
  );

  // Overwrites both workoutPlans/current and trainingPrograms/current — old
  // days/weeks that were dropped should go.
  await writeRegeneratedPlanAndProgram(db, userId, plan.days, now);

  await recordAuditEventBestEffort(db, {
    userId,
    eventType: "memory_fact_written", // closest existing audit category
    actor: "user",
    payload: { source: "regenerate_plan", daysPerWeek: profile.schedule.daysPerWeek },
  });

  return { ok: true as const, daysPerWeek: profile.schedule.daysPerWeek };
}

export const regenerateWorkoutPlan = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  return handleRegenerateWorkoutPlan(userId);
});

// Phase 3 Task 3.1 — Account deletion.
//
// User-initiated wipe. Writes a tombstone at deletedAccounts/{uid} BEFORE
// the destructive ops (so the audit trail survives the deletion of the
// user's data), then recursively deletes users/{uid}/**, then revokes all
// refresh tokens so any signed-in clients can't keep using the session.
//
// Required by Apple App Store guideline 5.1.1(v) and CCPA/GDPR Article 17.
export const deleteAccount = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);

    // Tombstone first — this is the audit-of-record for deletion and must
    // outlive the user's data. Use a separate path collection outside
    // users/ so it survives the recursive delete below.
    const now = new Date().toISOString();
    await db.doc(deletedAccountPath(userId)).set({
      userId,
      deletedAt: now,
      requestedBy: "user",
    });

    // Then the audit log inside the user tree (this entry will be wiped
    // along with everything else, but it's worth writing so any external
    // pipeline watching audit events gets a deletion signal too).
    await recordAuditEventBestEffort(db, {
      userId,
      eventType: "account_deletion_requested",
      actor: "user",
    });

    // Social data lives outside users/{uid}: connections both ways, open
    // invites, the activity doc. Best-effort and isolated — it must never
    // stop an account being deleted (flag on or off).
    await removeSocialDataBestEffort(db, userId, (error) => logSocialCleanupFailure(userId, "delete_account", error));

    // Recursive delete of all user-scoped data.
    await deleteDocumentTree(db.doc(userRoot(userId)));

    // The billing record (free-week start, subscription status) lives
    // outside users/{uid}; it goes too. The App Store subscription itself
    // is Apple's and is cancelled in the user's Apple account.
    try {
      await deleteBillingRecords(db, userId);
    } catch (error) {
      safeLogger.warn("Billing record cleanup failed", {
        event: "billing_cleanup_failed",
        userId,
        errorDetail: error instanceof Error ? error.message.slice(0, 200) : "unknown_error",
      });
    }

    // Finally, revoke refresh tokens so any active client sessions
    // can't continue making authenticated calls, then remove the sign-in
    // record itself (Apple user identifier, email, name). Apple guideline
    // 5.1.1(v) wants the whole account gone, not just its data.
    await getAuth().revokeRefreshTokens(userId);
    try {
      await getAuth().deleteUser(userId);
    } catch (error) {
      // Already gone (a retried delete) is success.
      if ((error as { code?: string }).code !== "auth/user-not-found") throw error;
    }

    return { ok: true, userId, deletedAt: now };
  },
);

// Subscription state for the app: the free week, then the App Store
// subscription (billing/entitlement.ts). The phone reads this at sign-in and
// shows the paywall when it says "expired" and `enforced` is on.
export const getEntitlementCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  return { ok: true as const, entitlement: await loadEntitlement(db, userId, new Date(), appleSubjectFrom(request.auth)) };
});

// The phone's current App Store entitlements (StoreKit 2 signed
// transactions), sent after a purchase, a restore and at launch. Each is
// verified against Apple's signature before it counts.
let cachedAppStoreVerifier: ReturnType<typeof appStoreVerifier> | undefined;
export const syncAppStoreTransactionsCallable = onCall(
  { ...CALLABLE_OPTS, timeoutSeconds: 30 },
  async (request) => {
    const userId = requireUserId(request.auth);
    const parsed = SyncAppStoreTransactionsRequest.parse(request.data ?? {});
    cachedAppStoreVerifier ??= appStoreVerifier();
    return { ok: true as const, entitlement: await syncAppStoreTransactions(db, userId, parsed, cachedAppStoreVerifier, new Date(), appleSubjectFrom(request.auth)) };
  },
);

export const getCoachBootstrap = onCall(CALLABLE_OPTS, async (request) => {
  requireUserId(request.auth);
  return {
    coach,
    seed: {
      muscleGroups: seed.MUSCLE_GROUPS,
      exerciseLibrary: seed.EXERCISE_LIBRARY,
      exerciseDb: seed.EXERCISE_DB,
      swapOptions: seed.SWAP_OPTIONS,
      defaultPlan: seed.DEFAULT_PLAN,
      dailyHabits: seed.DAILY_HABITS,
      philosophy: seed.PHILOSOPHY,
    },
  };
});

// Wipes users/{uid}/** but (unlike
// deleteAccount) keeps the auth user and writes no tombstone: this is
// "start over", not "delete my account". The parity audit
// (claude/callable-migration) found no callable existed for this endpoint.
export const resetMyData = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  // Start over wipes consent records, so social sharing must go with them.
  await removeSocialDataBestEffort(db, userId, (error) => logSocialCleanupFailure(userId, "reset", error));
  await deleteDocumentTree(db.doc(userRoot(userId)), RESET_KEEPS);
  return { ok: true, userId };
});


export const getUserState = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const today = z
    .object({ today: z.string().date().optional() })
    .parse(request.data ?? {}).today;

  const [profileSnap, planSnap, dailySnap, logsSnap] = await Promise.all([
    db.doc(profilePath(userId)).get(),
    db.doc(workoutPlanPath(userId)).get(),
    today ? db.doc(dailyCheckPath(userId, today)).get() : Promise.resolve(null),
    db
      .collection(`${userRoot(userId)}/workoutLogs`)
      .orderBy("date", "desc")
      .limit(30)
      .get(),
  ]);

  return {
    profile: profileSnap.exists ? profileSnap.data() : null,
    plan: planSnap.exists ? planSnap.data() : null,
    daily: dailySnap?.exists ? dailySnap.data() : null,
    recentLogs: logsSnap.docs.map((doc) => doc.data()),
  };
});

// Implementation behind upsertProfile. createdAt/updatedAt are required by the schema but
// server-owned — the client never sends them. Inject here: preserve the
// original createdAt on updates, stamp updatedAt now. (The pre-migration
// onCall demanded them from the client and so rejected every real iOS
// payload — drift found by the parity audit on claude/callable-migration.)
export async function handleUpsertProfile(userId: string, rawData: unknown) {
  const now = new Date().toISOString();
  const existing = await db.doc(profilePath(userId)).get();
  const createdAt =
    existing.exists && typeof existing.data()?.createdAt === "string"
      ? (existing.data()!.createdAt as string)
      : now;
  const body = isRecord(rawData) ? rawData : {};
  const parsed = UserHealthProfile.parse({
    ...stripUserId(body, userId),
    createdAt,
    updatedAt: now,
  });

  await db.doc(profilePath(userId)).set(
    {
      ...parsed,
      serverUpdatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );

  return { ok: true as const, userId };
}

export const upsertProfile = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  return handleUpsertProfile(userId, request.data);
});

export const recordConsent = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = ConsentRecord.parse(stripUserId(request.data, userId));

  await db.doc(consentRecordPath(userId, parsed.recordId)).set({
    ...parsed,
    serverRecordedAt: FieldValue.serverTimestamp(),
  });

  // Phase 3.4 — audit log. Best-effort: a failed audit must not block the
  // consent write that just succeeded.
  await recordAuditEventBestEffort(db, {
    userId,
    eventType: parsed.granted ? "consent_granted" : "consent_revoked",
    actor: "user",
    payload: {
      recordId: parsed.recordId,
      category: parsed.category,
      granted: parsed.granted,
    },
  });

  if (parsed.category === SOCIAL_CONSENT_CATEGORY) {
    if (parsed.granted) await publishSocialActivity(db, userId);
    else await removeSocialData(db, userId);
  }

  return { ok: true, recordId: parsed.recordId };
});

export const logWorkout = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = WorkoutLog.parse(stripUserId(request.data, userId));

  await db.doc(workoutLogPath(userId, parsed.sessionId)).set({
    ...parsed,
    serverRecordedAt: FieldValue.serverTimestamp(),
  });

  return { ok: true, sessionId: parsed.sessionId };
});

export const upsertWorkoutPlan = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);
    const parsed = WorkoutPlan.parse(stripUserId(request.data, userId));

    await db.doc(workoutPlanPath(userId, parsed.planId)).set(
      {
        ...parsed,
        serverUpdatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    return { ok: true, planId: parsed.planId };
  },
);

export const recordDailyCheck = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);
    const parsed = DailyCheck.parse(stripUserId(request.data, userId));

    await db.doc(dailyCheckPath(userId, parsed.date)).set(
      {
        ...parsed,
        serverUpdatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    return { ok: true, date: parsed.date };
  },
);

export const startWorkoutSessionCallable = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);
    logAppCheckPresence("startWorkoutSession", request.app !== undefined, userId);
    const parsed = StartWorkoutSessionRequest.parse(request.data ?? {});
    const activeWorkout = await startWorkoutSession(db, userId, parsed, seed.DEFAULT_PLAN);
    return { ok: true, activeWorkout };
  },
);

export const finishWorkoutSessionCallable = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);
    logAppCheckPresence("finishWorkoutSession", request.app !== undefined, userId);
    const parsed = FinishWorkoutSessionRequest.parse(request.data ?? {});
    const result = await finishWorkoutSession(db, userId, parsed);
    return { ok: true, ...result };
  },
);

// Coach's spoken voice — one sentence or two of a reply as WAV audio.
//
// Metered per user per day (usage/cap.ts) because Cloud TTS is billed per
// character on the project's own service account and any signed-in user —
// including an anonymous one minted with the public web API key — can call
// this. Over the cap the app falls back to the on-device voice, so the
// user still hears the reply; only the bill stops. Text replies are never
// affected (the message/token caps are separate).
// Live voice (beta) — docs/design/live-voice-brain.md milestone 1. Mints a
// single-use Gemini Live token with the coach's prompt locked in; the phone
// connects straight to Gemini with it. Off unless IRONBOI_LIVE_VOICE_ENABLED.
// minInstances: a warm instance makes a reconnect one round trip, not a
// cold start — the difference between a blip and a gap. Set per project.
export const startLiveCoachSession = onCall(
  { ...CALLABLE_OPTS, timeoutSeconds: 20, memory: "256MiB", secrets: [geminiApiKey, openAIApiKey], minInstances: Number(process.env.IRONBOI_LIVE_MIN_INSTANCES) || 0 },
  async (request) => {
    const userId = requireUserId(request.auth);
    if (!liveVoiceEnabled()) throw new HttpsError("failed-precondition", "live_voice_disabled");
    const signInProvider = (request.auth?.token as { firebase?: { sign_in_provider?: string } } | undefined)
      ?.firebase?.sign_in_provider;
    if (!liveAllowedForSignInProvider(signInProvider)) {
      throw new HttpsError("permission-denied", "live_voice_requires_sign_in");
    }
    await requireEntitlement(db, userId, new Date(), appleSubjectFrom(request.auth));
    const parsed = parseCallablePayload(StartLiveCoachSessionRequest, request.data ?? {}, "startLiveCoachSession");
    await assertPaidCallsOpen(db, "liveMints");
    // The phone's pick (Preferences → Voice engine), else the operator's
    // default (IRONBOI_LIVE_PROVIDER). An OpenAI client secret doesn't lock
    // the session (a client can session.update its own instructions), so an
    // anonymous uid — anyone with the public web key — only ever gets
    // Gemini, whose token does lock it.
    const anonymous = signInProvider === "anonymous";
    const provider = anonymous ? "gemini" : parsed.provider ?? liveProvider();
    const taken = await takeLiveMint(db, userId, {
      mints: Number(process.env.IRONBOI_LIVE_MINTS_PER_DAY) || LIVE_MINTS_PER_DAY_DEFAULT,
      handovers: Number(process.env.IRONBOI_LIVE_HANDOVERS_PER_DAY) || LIVE_HANDOVERS_PER_DAY_DEFAULT,
    }, new Date(), provider);
    if (!taken.ok) {
      safeLogger.warn("Live voice daily cap reached", { event: "live_voice_cap_reached", userId, outcome: taken.handover ? "handover" : "session" });
      throw new HttpsError("resource-exhausted", "live_voice_daily_cap");
    }
    const voice = parsed.voice ?? (process.env.IRONBOI_LIVE_VOICE || LIVE_VOICE_DEFAULT);
    const today = parsed.clientDate ?? new Date().toISOString().slice(0, 10);
    // The whole brain — profile, plan, recent workouts, memory facts, coach
    // notes, the shared conversation — locked into the session. With a
    // cached memory brief on the phone (sent as its first [app] line, once
    // the connection is ready), the server skips reading memory.
    const buildInstruction = async () => {
      const builtStartedAt = Date.now();
      const instruction = await buildLiveSystemInstruction({
        db,
        coach,
        userId,
        today,
        memoryBriefOnPhone: parsed.memoryBriefBuiltAt !== undefined,
        recovery: parsed.recovery,
      });
      safeLogger.info("Live voice instruction built", {
        event: "live_voice_instruction_built",
        userId,
        outcome: parsed.memoryBriefBuiltAt ? "brief_on_phone" : "brief_on_server",
        latencyMs: Date.now() - builtStartedAt,
      });
      return instruction;
    };
    if (provider === "openai") {
      if (!liveOpenAIEnabled() && liveProvider() !== "openai") throw new HttpsError("failed-precondition", "live_openai_disabled");
      const openAIKey = openAIApiKey.value() || process.env.OPENAI_API_KEY;
      if (!openAIKey) throw new HttpsError("failed-precondition", "live_openai_not_configured");
      const model = process.env.IRONBOI_LIVE_OPENAI_MODEL || process.env.IRONBOI_OPENAI_REALTIME_MODEL || OPENAI_REALTIME_MODEL_DEFAULT;
      const instruction = await buildInstruction();
      try {
        const { token, expiresAt } = await mintOpenAIRealtimeSecret({
          apiKey: openAIKey,
          session: openAISessionConfig({ model, voice, instruction }),
        });
        safeLogger.info("Live voice session minted", { event: "live_voice_minted", userId, outcome: "openai" });
        return { token, model, voice, expiresAt, provider: "openai" };
      } catch (error) {
        safeLogger.error("Live voice mint failed", {
          event: "live_voice_mint_failed",
          userId,
          errorDetail: error instanceof Error ? error.message.slice(0, 200) : "unknown_error",
        });
        throw new HttpsError("unavailable", "live_voice_unavailable");
      }
    }
    const apiKey = geminiApiKey.value() || process.env.GEMINI_API_KEY;
    if (!apiKey) throw new HttpsError("failed-precondition", "live_voice_not_configured");
    const model = process.env.IRONBOI_LIVE_MODEL || LIVE_MODEL_DEFAULT;
    const instruction = await buildInstruction();
    try {
      const { token, expiresAt } = await mintLiveToken({
        apiKey,
        setup: liveBrainSetup({ model, voice, instruction, resumeHandle: parsed.resumeHandle }),
      });
      safeLogger.info("Live voice session minted", { event: "live_voice_minted", userId, outcome: parsed.resumeHandle ? "resume" : "new" });
      return { token, model, voice, expiresAt, provider: "gemini" };
    } catch (error) {
      safeLogger.error("Live voice mint failed", {
        event: "live_voice_mint_failed",
        userId,
        errorDetail: error instanceof Error ? error.message.slice(0, 200) : "unknown_error",
      });
      throw new HttpsError("unavailable", "live_voice_unavailable");
    }
  },
);

/** The text coach and onboarding: not for anonymous uids (see coachAllowedForSignInProvider). */
function requireCoachSignIn(auth: { token?: unknown } | null | undefined) {
  const signInProvider = (auth?.token as { firebase?: { sign_in_provider?: string } } | undefined)?.firebase?.sign_in_provider;
  if (!coachAllowedForSignInProvider(signInProvider)) {
    throw new HttpsError("permission-denied", "coach_requires_sign_in");
  }
}

function requireLiveUser(request: { auth?: { uid: string; token: unknown } | null }) {
  const userId = requireUserId(request.auth as Parameters<typeof requireUserId>[0]);
  if (!liveVoiceEnabled()) throw new HttpsError("failed-precondition", "live_voice_disabled");
  const signInProvider = (request.auth?.token as { firebase?: { sign_in_provider?: string } } | undefined)
    ?.firebase?.sign_in_provider;
  if (!liveAllowedForSignInProvider(signInProvider)) {
    throw new HttpsError("permission-denied", "live_voice_requires_sign_in");
  }
  return userId;
}

// Live voice: one spoken exchange into the shared conversation (memory for
// both pipelines), with the severe screen on the user's own words.
export const recordLiveTurnCallable = onCall(
  { ...CALLABLE_OPTS, timeoutSeconds: 40, memory: "256MiB", secrets: [geminiApiKey, openRouterApiKey] },
  async (request) => {
    const userId = requireLiveUser(request);
    await requireEntitlement(db, userId, new Date(), appleSubjectFrom(request.auth));
    const turn = parseCallablePayload(RecordLiveTurnRequest, request.data, "recordLiveTurn");
    const provider = selectCoachModelProvider({
      geminiApiKey: geminiApiKey.value() || process.env.GEMINI_API_KEY,
      openRouterApiKey: openRouterApiKey.value() || process.env.OPENROUTER_API_KEY,
    });
    const result = await recordLiveTurn({ db, userId, turn, provider });
    if (result.stop) safeLogger.warn("Live voice severe stop", { event: "live_voice_severe_stop", userId });
    return result;
  },
);

// Live voice: one tool call from the live coach, run with the text coach's
// registry and gates.
export const coachLiveToolCallable = onCall(
  { ...CALLABLE_OPTS, timeoutSeconds: 30, memory: "256MiB" },
  async (request) => {
    const userId = requireLiveUser(request);
    const call = parseCallablePayload(CoachLiveToolRequest, request.data, "coachLiveTool");
    const result = await runLiveTool({ db, userId, call });
    safeLogger.info("Live voice tool", { event: "live_voice_tool", userId, outcome: `${call.name}:${result.ok === true ? "ok" : "refused"}` });
    return result;
  },
);

// The engine keys: with live voice on, app lines are read in the live
// engine's own voice (see SpeechEngine).
export const synthesizeSpeechCallable = onCall(
  { ...CALLABLE_OPTS, timeoutSeconds: 30, memory: "256MiB", secrets: [geminiApiKey, openAIApiKey] },
  async (request) => {
    const userId = requireUserId(request.auth);
    const signInProvider = (request.auth?.token as { firebase?: { sign_in_provider?: string } } | undefined)
      ?.firebase?.sign_in_provider;
    if (!ttsAllowedForSignInProvider(signInProvider)) {
      throw new HttpsError("permission-denied", "tts_requires_sign_in");
    }
    await requireEntitlement(db, userId, new Date(), appleSubjectFrom(request.auth));
    const parsed = parseCallablePayload(SynthesizeSpeechRequest, request.data, "synthesizeSpeech");
    await assertPaidCallsOpen(db, "ttsChars", parsed.text.length);
    const cap = await checkDailyTtsCap(db, userId, parsed.text.length);
    if (!cap.allowed) {
      safeLogger.warn("Spoken-reply cap reached", {
        event: "tts_cap_reached",
        userId,
        errorCode: cap.reason,
        ttsChars: cap.usage.ttsChars,
      });
      // Same audit-of-record as the message/token caps (orchestrate.ts), so
      // the privacy policy's "every spend-cap hit is in your audit log"
      // stays true for the voice budget.
      await recordAuditEventBestEffort(db, {
        userId,
        eventType: "daily_spend_cap_reached",
        actor: "system",
        payload: { reason: cap.reason, dateKey: cap.dateKey },
      });
      throw new HttpsError("resource-exhausted", cap.reason);
    }
    const speech = await synthesizeSpeech(parsed, fetch, {
      gemini: geminiApiKey.value() || process.env.GEMINI_API_KEY,
      openai: openAIApiKey.value() || process.env.OPENAI_API_KEY,
    });
    // Count only audio that was actually produced; a failed synthesis
    // costs nothing and should not eat the budget.
    await recordTtsUsage(db, userId, cap.dateKey, parsed.text.length);
    return { ok: true, ...speech };
  },
);

// Throw away an unfinished session (started, never finished). No log written.
export const abandonWorkoutSessionCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = AbandonWorkoutSessionRequest.parse(request.data ?? {});
  const result = await abandonWorkoutSession(db, userId, parsed);
  return { ok: true, ...result };
});

// The You screen's "Your setup": goal, experience, equipment, days, time.
// Same path the coach uses when you tell it (update_training_setup).
export const updateTrainingSetupCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = TrainingSetupChange.safeParse(request.data ?? {});
  if (!parsed.success) throw new HttpsError("invalid-argument", "invalid_training_setup");
  return await updateTrainingSetup(db, userId, parsed.data, "user");
});

// "How did that feel?" after a workout — saved on that workout's log.
export const rateWorkoutSessionCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = RateWorkoutSessionRequest.parse(request.data ?? {});
  const result = await rateWorkoutSession(db, userId, parsed);
  return { ok: true, ...result };
});

// History's training history doc (derivedSummaries/training_history) is
// about "this week" and "today": the app calls this when it opens, with its
// own date, so a new day's missed session and streak are right before the
// coach or the Plan screen read them. Rebuilds only when the doc is over an
// hour old or was built for another date.
export const refreshTrainingHistoryCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = z.object({ clientDate: z.string().date().optional() }).strict().parse(request.data ?? {});
  const { rebuilt } = await refreshTrainingHistoryIfStale(db, userId, parsed.clientDate ?? currentDateISO());
  return { ok: true, rebuilt };
});

// --- Exercise swaps & weight rebaselining ------------------------------
//
// These mutate the plan WITHOUT a review card, under the narrow-deterministic-
// edit carve-out in docs/plans/myo-flexible-workout-adaptation-plan.md ("one-off
// workout changes can be applied to the active session after user confirmation";
// "narrow deterministic edits ... scoped to one exercise" may auto-apply). The
// user's tap IS the confirmation, the change is bounded to a single exercise,
// and both write an audit event since there's no proposal doc to look back at.

export const getExerciseSwapOptionsCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = GetExerciseSwapOptionsRequest.parse(request.data ?? {});
  return await getExerciseSwapOptions(db, userId, parsed);
});

// Every swap and whole-session alternative for the plan's days, banked on
// the phone so changing the workout never waits on the network.
export const getSessionAlternativesCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = GetSessionAlternativesRequest.parse(request.data ?? {});
  return await getSessionAlternatives(db, userId, parsed);
});

export const swapExerciseCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = SwapExerciseRequest.parse(request.data ?? {});
  return await swapExercise(db, userId, parsed);
});

export const applyExerciseBaselinesCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = ApplyExerciseBaselinesRequest.parse(request.data ?? {});
  return await applyExerciseBaselines(db, userId, parsed);
});

// The finish card's "make 10 your number?": the reps the sets ended on
// become the plan's, on the user's yes.
export const applyRepTargetsCallable = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = ApplyRepTargetsRequest.parse(request.data ?? {});
  return await applyRepTargets(db, userId, parsed);
});

// Phase 2 Task 2.3 — proposal queue.
// 14-day TTL for unconfirmed proposed facts. Long enough that a returning
// user can review what the coach inferred while they were gone; short
// enough that stale guesses don't accumulate forever.
const PROPOSED_FACT_TTL_MS = 14 * 24 * 60 * 60 * 1_000;

export const upsertMemoryFact = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = CoachMemoryFact.parse(stripUserId(request.data, userId));

  // Server decides the state — never trust the client/model on this.
  // user_stated → confirmed (they told us themselves).
  // everything else → proposed with a 14-day expiry, even if the client
  //                   sent state: "confirmed". A client cannot self-confirm
  //                   coach-inferred memory; only confirmMemoryFact can.
  const now = new Date();
  const decidedState =
    parsed.source === "user_stated" ? "confirmed" : "proposed";

  const writeData: Record<string, unknown> = {
    ...parsed,
    state: decidedState,
    serverUpdatedAt: FieldValue.serverTimestamp(),
  };

  if (decidedState === "confirmed") {
    if (!parsed.lastConfirmedAt) {
      writeData.lastConfirmedAt = now.toISOString();
    }
    // Confirmed facts don't expire; clear any prior expiresAt if upgrading.
    writeData.expiresAt = FieldValue.delete();
  } else {
    if (!parsed.expiresAt) {
      writeData.expiresAt = new Date(
        now.getTime() + PROPOSED_FACT_TTL_MS,
      ).toISOString();
    }
  }

  await db.doc(memoryFactPath(userId, parsed.factId)).set(writeData, {
    merge: true,
  });

  // Phase 3.4 — audit log. Actor is "user" for user_stated upserts, "coach"
  // for everything else (coach_inferred, log_derived, healthkit_derived).
  // We hash {factId, category, source, state} — never the content.
  await recordAuditEventBestEffort(db, {
    userId,
    eventType: "memory_fact_written",
    actor: parsed.source === "user_stated" ? "user" : "coach",
    payload: {
      factId: parsed.factId,
      category: parsed.category,
      source: parsed.source,
      state: decidedState,
    },
  });

  return { ok: true, factId: parsed.factId, state: decidedState };
});

export const confirmMemoryFact = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);
    const parsed = z
      .object({ factId: z.string().min(1) })
      .parse(request.data);

    // Idempotent: even if already confirmed, refresh lastConfirmedAt and
    // clear any expiresAt that lingered from a prior proposed state.
    await db.doc(memoryFactPath(userId, parsed.factId)).set(
      {
        state: "confirmed",
        lastConfirmedAt: new Date().toISOString(),
        expiresAt: FieldValue.delete(),
        serverUpdatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    await recordAuditEventBestEffort(db, {
      userId,
      eventType: "memory_fact_confirmed",
      actor: "user",
      payload: { factId: parsed.factId },
    });

    return { ok: true, factId: parsed.factId };
  },
);

export const deleteMemoryFact = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = z.object({ factId: z.string().min(1) }).parse(request.data);

  await db.doc(memoryFactPath(userId, parsed.factId)).set(
    {
      userDeletedAt: new Date().toISOString(),
      serverDeletedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );

  await recordAuditEventBestEffort(db, {
    userId,
    eventType: "memory_fact_deleted",
    actor: "user",
    payload: { factId: parsed.factId },
  });

  return { ok: true, factId: parsed.factId };
});

// Phase 2 Task 2.4 — HealthKit sample ingestion.
// iOS posts samples in batches (max 500); server gates on per-category
// consent, dedupes via sampleHash as the doc ID, batch-writes the new ones.
// Returns { inserted, duplicates, rejectedNoConsent: [hash,...] } so the
// client can surface state without re-reading.
export const ingestHealthSamples = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);
    const parsed = IngestHealthSamplesRequest.parse(request.data);
    const result = await ingestHealthKitSamples(db, userId, {
      samples: parsed.samples,
    });

    // Phase 3.4 — audit log per batch (not per sample). Counts only.
    await recordAuditEventBestEffort(db, {
      userId,
      eventType: "health_samples_ingested",
      actor: "user",
      payload: {
        inserted: result.inserted,
        duplicates: result.duplicates,
        rejectedCount: result.rejectedNoConsent.length,
      },
    });

    return { ok: true, ...result };
  },
);

export const revokeConsent = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = z.object({ recordId: z.string().min(1) }).parse(request.data);

  await db.doc(consentRecordPath(userId, parsed.recordId)).set(
    {
      userId,
      recordId: parsed.recordId,
      granted: false,
      revokedAt: new Date().toISOString(),
      serverRecordedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );

  await recordAuditEventBestEffort(db, {
    userId,
    eventType: "consent_revoked",
    actor: "user",
    payload: { recordId: parsed.recordId },
  });

  // Social: revoking stops sharing AND removes every connection both ways.
  const revoked = (await db.doc(consentRecordPath(userId, parsed.recordId)).get()).data();
  if (parsed.recordId === SOCIAL_CONSENT_RECORD_ID || revoked?.category === SOCIAL_CONSENT_CATEGORY) {
    await removeSocialData(db, userId);
  }

  return { ok: true, recordId: parsed.recordId };
});

// Social prototype (social/store.ts). Every callable refuses unless
// IRONBOI_SOCIAL_ENABLED=true; the app hides social behind its own flag too.
// App Check is ALWAYS enforced here (not tied to IRONBOI_ENFORCE_APP_CHECK):
// invite codes are bearer secrets. Register App Attest before turning the
// flag on — see docs/product/social-prototype.md.
const SOCIAL_CALLABLE_OPTS = { ...CALLABLE_OPTS, enforceAppCheck: true } as const;

function logSocialCleanupFailure(userId: string, path: string, error: unknown) {
  safeLogger.warn("Social cleanup failed", {
    event: "social_cleanup_failed",
    userId,
    path,
    errorCode: error instanceof Error ? error.name : "unknown_error",
  });
}
export const createSocialInviteCallable = onCall(SOCIAL_CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  requireSocialEnabled();
  return { ok: true as const, ...(await createSocialInvite(db, userId)) };
});

export const acceptSocialInviteCallable = onCall(SOCIAL_CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  requireSocialEnabled();
  const result = await acceptSocialInvite(db, userId, (request.data as { code?: unknown } | null)?.code);
  await recordAuditEventBestEffort(db, { userId, eventType: "social_connection_added", actor: "user" });
  return { ok: true as const, ...result };
});

export const leaveSocialConnectionCallable = onCall(SOCIAL_CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  requireSocialEnabled();
  const result = await leaveSocialConnection(db, userId, (request.data as { friendId?: unknown } | null)?.friendId);
  await recordAuditEventBestEffort(db, { userId, eventType: "social_connection_removed", actor: "user" });
  return result;
});

export const getSocialFriendsCallable = onCall(SOCIAL_CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  requireSocialEnabled();
  const today = z.object({ today: z.string().date() }).parse(request.data ?? {}).today;
  return { ok: true as const, friends: await listSocialFriends(db, userId, today) };
});

export const createCoachSession = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);
    const parsed = z
      .object({
        sessionId: z.string().min(1),
        startedAt: z.string().datetime(),
      })
      .parse(request.data);

    await db.doc(coachSessionPath(userId, parsed.sessionId)).set(
      {
        userId,
        sessionId: parsed.sessionId,
        startedAt: parsed.startedAt,
        outcome: "active",
        serverCreatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );

    return { ok: true, sessionId: parsed.sessionId };
  },
);

// Parity-audited against the retired sendCoachMessageHttp. Pre-migration this
// callable parsed CoachMessage.extend(...) STRICT — so the clientDate and
// startedAt the iOS app sends were REJECTED — and it skipped the session
// upsert and the deterministic weight-update path
// (maybeApplyWorkoutPlanAdjustment). Both wrappers now parse the same
// IosCoachMessageRequest and call the same handleSendCoachMessage.
export const sendCoachMessage = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  logAppCheckPresence("sendCoachMessage", request.app !== undefined, userId);
  requireCoachSignIn(request.auth);
  await requireEntitlement(db, userId, new Date(), appleSubjectFrom(request.auth));
  const parsed = parseCallablePayload(IosCoachMessageRequest, request.data, "sendCoachMessage");
  await assertPaidCallsOpen(db, "coachTurns");
  return handleSendCoachMessage(db, userId, parsed);
});


// Same OnboardingAnswerRequest schema, processOnboardingAnswer core and
// response shape as the retired sendOnboardingAnswerHttp. The parity audit
// found no callable existed for this endpoint.
export const sendOnboardingAnswer = onCall(
  { ...CALLABLE_OPTS, secrets: [geminiApiKey, openRouterApiKey] },
  async (request) => {
    const userId = requireUserId(request.auth);
    requireCoachSignIn(request.auth);
    await requireEntitlement(db, userId, new Date(), appleSubjectFrom(request.auth));
    const parsed = parseCallablePayload(OnboardingAnswerRequest, request.data, "sendOnboardingAnswer");
    // Free answers are read by the coach's model for everything they say.
    // That read is a paid call, so it counts against the same daily message
    // cap as the coach (it had none: one account could loop it all day).
    // Over the cap the answer is still taken, just not read by the model.
    const model = modelUnderstander(selectCoachModelProvider({
      geminiApiKey: geminiApiKey.value() || process.env.GEMINI_API_KEY,
      openRouterApiKey: openRouterApiKey.value() || process.env.OPENROUTER_API_KEY,
    }));
    const understand: typeof model = model && (async (input) => {
      let dateKey: string;
      try {
        const cap = await checkDailyUsageCap(db, userId);
        if (!cap.allowed) return null;
        dateKey = cap.dateKey;
        await assertPaidCallsOpen(db, "coachTurns");
      } catch {
        return null;
      }
      const understood = await model(input);
      // No token counts come back from this read; the message count is the meter.
      await recordCoachTurnUsage(db, userId, dateKey, { inputTokens: 0, outputTokens: 0 }).catch(() => undefined);
      return understood;
    });
    return processOnboardingAnswer(db, userId, parsed, seed.DEFAULT_PLAN, understand);
  },
);

// Same schema, core and response shape as the retired
// acceptProgramProposalHttp. The parity audit found no callable existed for
// this endpoint.
export const acceptProgramProposal = onCall(CALLABLE_OPTS, async (request) => {
  const userId = requireUserId(request.auth);
  const parsed = parseCallablePayload(AcceptProgramProposalRequest, request.data, "acceptProgramProposal");
  return acceptProgramProposalCore(db, userId, parsed);
});

// Same as the retired acceptPlanAdjustmentProposalHttp — same schema (including
// the scope + clientDate fields the iOS proposal card sends), same core,
// same response shape. The parity audit found no callable existed for this
// endpoint.
export const acceptPlanAdjustmentProposal = onCall(
  CALLABLE_OPTS,
  async (request) => {
    const userId = requireUserId(request.auth);
    const parsed = parseCallablePayload(AcceptPlanAdjustmentProposalRequest, request.data, "acceptPlanAdjustmentProposal");
    try {
      return await acceptPlanAdjustmentProposalCore(db, userId, parsed);
    } catch (error) {
      throw acceptPlanAdjustmentHttpsError(error, userId, parsed.proposalId);
    }
  },
);

// The accept core signals every outcome with a plain `new Error(code)`.
// firebase-functions turns any non-HttpsError throw into a bare 500
// "INTERNAL", and the iOS SDK surfaces that verbatim — so a proposal that
// was simply superseded by a newer one read to the user as an app crash,
// identical to a real infrastructure failure. (The retired *Http twin never
// had this problem; it returned named codes. The callable migration
// flattened them.)
// Mapping them here restores a distinguishable, actionable error per case
// without leaking anything user-specific: every message below is a fixed
// string chosen by us, never model or user text.
const ACCEPT_ERROR_STATUS: Record<string, { code: "not-found" | "failed-precondition" | "permission-denied"; message: string }> = {
  plan_adjustment_proposal_not_found: { code: "not-found", message: "proposal_not_found" },
  workout_plan_not_found: { code: "not-found", message: "workout_plan_not_found" },
  plan_adjustment_user_mismatch: { code: "permission-denied", message: "proposal_not_yours" },
  plan_adjustment_not_pending: { code: "failed-precondition", message: "proposal_no_longer_pending" },
  plan_adjustment_requires_review: { code: "failed-precondition", message: "proposal_requires_review" },
  plan_adjustment_target_day_not_found: { code: "failed-precondition", message: "target_day_not_found" },
  plan_adjustment_patch_not_supported: { code: "failed-precondition", message: "patch_not_supported" },
  plan_adjustment_patch_removed_all_exercises: { code: "failed-precondition", message: "patch_empties_day" },
  plan_adjustment_ramp_produced_no_days: { code: "failed-precondition", message: "ramp_no_longer_applies" },
  training_program_not_loaded_for_cascade: { code: "failed-precondition", message: "program_not_ready" },
};

function acceptPlanAdjustmentHttpsError(error: unknown, userId: string, proposalId: string) {
  const raw = error instanceof Error ? error.message : "";
  const mapped = ACCEPT_ERROR_STATUS[raw];
  if (mapped) {
    safeLogger.info("Plan adjustment accept rejected", {
      event: "plan_adjustment_accept_rejected",
      userId,
      proposalId,
      errorCode: mapped.message,
    });
    return new HttpsError(mapped.code, mapped.message);
  }
  // Genuinely unexpected (Firestore ABORTED, ZodError on a stored doc, a
  // bug): keep it opaque to the client but make it findable in logs.
  safeLogger.error("Plan adjustment accept failed", {
    event: "plan_adjustment_accept_error",
    userId,
    proposalId,
    errorCode: "accept_failed",
    errorDetail: raw.slice(0, 200),
  });
  return new HttpsError("internal", "accept_failed");
}






const SafetyEvalResult = z.object({
  caseId: z.string().min(1),
  passed: z.boolean(),
  notes: z.string().optional(),
});

export const recordSafetyEvalResult = onCall(
  CALLABLE_OPTS,
  async (request) => {
    requireAdmin(request.auth);
    const userId = request.auth?.uid ?? "unknown";
    const parsed = SafetyEvalResult.parse(request.data);

    await db
      .collection("internalSafetyEvalResults")
      .doc(`${parsed.caseId}_${Date.now()}`)
      .set({
        ...parsed,
        recordedBy: userId,
        recordedAt: FieldValue.serverTimestamp(),
      });

    return { ok: true };
  },
);

export const onUserCoachMessageCreated = onDocumentCreated(
  {
    region: "us-central1",
    document: "users/{userId}/coachSessions/{sessionId}/messages/{messageId}",
    secrets: [geminiApiKey, openRouterApiKey],
    // Bill protection + sanity. A chat turn should never need more than 60s.
    // maxInstances caps a runaway client at ~20 concurrent coach turns.
    // retry:false because we never want a coach turn to silently re-run
    // (would double-bill the model and write conflicting assistant messages).
    timeoutSeconds: 60,
    maxInstances: 20,
    concurrency: 1,
    cpu: 1,
    memory: "512MiB",
    retry: false,
  },
  async (event) => {
    const data = event.data?.data();
    if (!data || data.role !== "user" || data.status !== "queued") return;

    const { userId, sessionId, messageId } = event.params;
    // Second lock behind the callable's: no paid turn for an account whose
    // free week is over, however the message doc came to exist.
    try {
      await requireEntitlement(db, userId);
    } catch {
      safeLogger.warn("Coach turn refused: no entitlement", { event: "coach_turn_no_entitlement", userId });
      return;
    }
    const turnId = randomUUID();

    // Recovery (resting HR, HRV, sleep) is only for this one reply: it is
    // removed from the stored message once the turn is done (or failed).
    try {
    await orchestrateCoachTurn({
      db,
      coach,
      userId,
      sessionId,
      messageId,
      turnId,
      userContent: data.content,
      clientDate: typeof data.clientDate === "string" ? data.clientDate : undefined,
      inputMode: typeof data.inputMode === "string" ? data.inputMode : undefined,
      coachTips: CoachTips.safeParse(data.coachTips).data,
      coachTone: CoachTone.safeParse(data.coachTone).data,
      liveWorkout: LiveWorkoutState.safeParse(data.liveWorkout).data,
      liveContext: LiveCoachContext.safeParse(data.liveContext).data,
      geminiApiKey: geminiApiKey.value() || process.env.GEMINI_API_KEY,
      openRouterApiKey: openRouterApiKey.value() || process.env.OPENROUTER_API_KEY,
    });
    } finally {
      await forgetTurnRecovery(db, coachSessionMessagePath(userId, sessionId, messageId), data);
    }
    // After every coach conversation turn: the phone's cached memory brief
    // refreshes from this (coach/memoryBrief.ts). Never throws.
    await rebuildMemoryBrief(db, userId, "coach_turn");
  },
);

// MYO progress layer — a finished session is the natural heartbeat for the
// derived progress doc (users/{uid}/derivedSummaries/progress_current).
// Debounce (≤1 rebuild/hour, keyed off the doc's computedAt) lives in
// recomputeProgressSummaryIfStale so the emulator suite can exercise it
// directly. retry:false + swallow-and-warn because the summary is derived
// advisory context: the next log (or any later trigger) heals it, and a
// rebuild failure must never look like a failed workout log to the platform.
export const onWorkoutLogCreated = onDocumentCreated(
  {
    region: "us-central1",
    document: "users/{userId}/workoutLogs/{sessionId}",
    timeoutSeconds: 60,
    maxInstances: 10,
    retry: false,
  },
  async (event) => {
    const { userId } = event.params;
    // A finished workout changes "last session" and "this week".
    await rebuildMemoryBrief(db, userId, "workout_logged");
    try {
      await recomputeProgressSummaryIfStale(db, userId);
    } catch (error) {
      safeLogger.warn("Progress summary recompute failed", {
        event: "progress_summary_recompute_failed",
        userId,
        errorCode: error instanceof Error ? error.name : "unknown_error",
        errorDetail:
          error instanceof Error ? error.message.slice(0, 180) : "unknown_error",
      });
    }
    // Training history: the finish already rebuilt it, so this is a no-op
    // read then; it catches logs written any other way (logWorkout).
    // Never throws (it logs its own failure).
    const logged = event.data?.data();
    await refreshTrainingHistoryIfStale(
      db,
      userId,
      typeof logged?.localDate === "string" ? logged.localDate : currentDateISO(),
    );
    // Social prototype: friends see "trained today" + streak. No-op unless
    // the flag is on and this user consented.
    const date = event.data?.data()?.date;
    await publishSocialActivity(db, userId, { trainedOn: typeof date === "string" ? date : undefined }).catch((error) => {
      safeLogger.warn("Social activity publish failed", {
        event: "social_activity_publish_failed",
        userId,
        errorCode: error instanceof Error ? error.name : "unknown_error",
      });
    });
  },
);

// Memory brief (coach/memoryBrief.ts): rebuilt whenever a fact is
// remembered, confirmed, edited or forgotten — from the text coach, live
// voice, or the Memory screen — and whenever the coach's notes are
// rewritten. The phone's listener saves each new brief to disk.
export const onMemoryFactWritten = onDocumentWritten(
  { region: "us-central1", document: "users/{userId}/memoryFacts/{factId}", timeoutSeconds: 30, maxInstances: 10, retry: false },
  async (event) => {
    // A delete only updates an existing brief (reset must not recreate it).
    await rebuildMemoryBrief(db, event.params.userId, "memory_fact_written", new Date(), { updateOnly: !event.data?.after.exists });
  },
);

export const onCoachNotesWritten = onDocumentWritten(
  { region: "us-central1", document: "users/{userId}/derivedSummaries/coach_notes", timeoutSeconds: 30, maxInstances: 10, retry: false },
  async (event) => {
    // A delete only updates an existing brief (reset must not recreate it).
    await rebuildMemoryBrief(db, event.params.userId, "coach_notes_written", new Date(), { updateOnly: !event.data?.after.exists });
  },
);

// Recovery-arc delivery — see coach/followUps.ts for the sweep itself.
export const dailyCoachFollowUps = onSchedule(
  {
    schedule: "every day 14:00",
    timeZone: "America/New_York",
    region: "us-central1",
    retryCount: 1,
  },
  async () => {
    await sweepCoachFollowUps(db);
  },
);

// Is MYO becoming a habit? Counts only, no user ids — see journey/metrics.ts.
export const dailyHabitMetrics = onSchedule(
  {
    schedule: "every day 03:00",
    timeZone: "America/New_York",
    region: "us-central1",
    retryCount: 1,
  },
  async () => {
    await runHabitMetrics(db);
  },
);

// Week rollover — see workouts/rollover.ts. Scheduled DAILY (shortly after
// midnight ET) rather than weekly because users start programs on any
// weekday, so every user's week boundary falls on a different calendar day;
// programs already on the right week are a no-op read.
export const weeklyProgramRollover = onSchedule(
  {
    schedule: "every day 00:30",
    timeZone: "America/New_York",
    region: "us-central1",
    retryCount: 1,
  },
  async () => {
    await rolloverTrainingPrograms(db);
    // Piggybacks on the same daily schedule (one scheduler, two sweeps —
    // cheaper than a third onSchedule): retire pending plan-adjustment
    // proposals older than 7 days. Both sweeps are idempotent, so the
    // scheduler retry re-running the pair is safe.
    await expireStalePendingProposals(db);
  },
);
