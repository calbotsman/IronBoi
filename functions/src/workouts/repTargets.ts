// Committing the reps a user actually settled on as the plan's number.
//
// Called only from the finish card ("You stopped at 10 each set: make 10
// your number?"). The suggestions come from deriveRepSuggestions at finish
// and write nothing; this is the write half, the rep-side twin of
// applyExerciseBaselines.
//
// The session is the evidence: a count only becomes the plan's when at
// least two completed sets of that lift ended on it. Reps live on the plan
// itself (there is no rep anchor), so the change is written to the docs the
// app reads: workoutPlans/current and the program's current-and-future
// weeks, wherever the lift still reads the old number.

import type { Firestore } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import { z } from "zod";
import { recordAuditEventBestEffort } from "../audit/log.js";
import { safeLogger } from "../logging/safeLogger.js";
import { trainingProgramPath, workoutPlanPath, workoutSessionPath } from "../paths.js";
import { normalizeExerciseKey } from "./exerciseCatalog.js";
import { ensureTrainingProgram, parseTrainingProgramDocument } from "./program.js";
import {
  applyRepChangesToDays,
  isRepDay,
  plannedRepsFor,
  settledReps,
  type RepChange,
  type RepDay,
} from "./sessionProgression.js";

export const ApplyRepTargetsRequest = z.object({
  // The session these reps came from: what proves they were done.
  sessionId: z.string().min(1),
  reps: z
    .array(
      z.object({
        exerciseName: z.string().min(1),
        reps: z.number().int().positive().max(100),
      }).strict(),
    )
    .min(1)
    .max(30),
}).strict();

export type ApplyRepTargetsRequestType = z.infer<typeof ApplyRepTargetsRequest>;

export async function applyRepTargets(
  db: Firestore,
  userId: string,
  request: ApplyRepTargetsRequestType,
) {
  const now = new Date().toISOString();
  const sessionRef = db.doc(workoutSessionPath(userId, request.sessionId));
  const planRef = db.doc(workoutPlanPath(userId, "current"));
  const programRef = db.doc(trainingProgramPath(userId));

  // The legacy backfill writes, and a transaction cannot write before its reads.
  await ensureTrainingProgram(db, userId);

  const applied = await db.runTransaction(async (transaction) => {
    const [sessionSnap, planSnap, programSnap] = await Promise.all([
      transaction.get(sessionRef),
      transaction.get(planRef),
      transaction.get(programRef),
    ]);
    if (!sessionSnap.exists) throw new Error("workout_session_not_found");
    const sessionData = sessionSnap.data() ?? {};
    if (sessionData.userId !== userId) throw new Error("workout_session_user_mismatch");

    const settled = new Map<string, number | null>();
    if (Array.isArray(sessionData.exercises)) {
      for (const exercise of sessionData.exercises) {
        if (!isRecord(exercise) || typeof exercise.name !== "string") continue;
        const sets = Array.isArray(exercise.completedSets)
          ? exercise.completedSets.filter(isRecord).map((set) => ({
            completed: set.completed === true,
            ...(typeof set.reps === "number" ? { reps: set.reps } : {}),
          }))
          : [];
        const targetReps = typeof exercise.targetReps === "number" ? exercise.targetReps : 0;
        settled.set(normalizeExerciseKey(exercise.name), settledReps({ targetReps, completedSets: sets }));
      }
    }

    const planData = planSnap.exists ? planSnap.data() : undefined;
    const dayKey = typeof sessionData.dayKey === "string" ? sessionData.dayKey : "";
    const planned = plannedRepsFor(planData?.days, dayKey);

    const changes: RepChange[] = [];
    for (const entry of request.reps) {
      const key = normalizeExerciseKey(entry.exerciseName);
      if (!settled.has(key)) throw new Error("rep_target_not_in_session");
      // Not what the sets ended on: nothing was proved, nothing moves.
      if (settled.get(key) !== entry.reps) continue;
      const fromReps = planned.get(key);
      if (fromReps === undefined || fromReps === entry.reps) continue;
      changes.push({ exerciseName: entry.exerciseName, exerciseKey: key, fromReps, toReps: entry.reps });
    }
    if (changes.length === 0) return changes;

    const rawDays = isRecord(planData?.days) ? planData.days : {};
    const days: Record<string, RepDay> = {};
    for (const [key, day] of Object.entries(rawDays)) {
      if (isRepDay(day)) days[key] = day;
    }
    const patched = applyRepChangesToDays(days, changes);
    if (patched.changed) {
      const changedDays: Record<string, RepDay> = {};
      for (const [key, day] of Object.entries(patched.days)) {
        if (day !== days[key]) changedDays[key] = day;
      }
      transaction.set(
        planRef,
        { days: changedDays, source: "user_edited", updatedAt: now, serverUpdatedAt: FieldValue.serverTimestamp() },
        { merge: true },
      );
    }

    let program;
    try {
      program = programSnap.exists ? parseTrainingProgramDocument(programSnap.data()) : undefined;
    } catch {
      program = undefined; // A malformed program is the rollover's to report.
    }
    if (program) {
      const activeWeekIndex = program.activeWeekIndex;
      let weeksChanged = false;
      const weeks = program.weeks.map((week) => {
        if (week.weekIndex < activeWeekIndex) return week;
        const result = applyRepChangesToDays(week.days, changes);
        if (!result.changed) return week;
        weeksChanged = true;
        return { ...week, days: result.days };
      });
      if (weeksChanged) {
        transaction.set(
          programRef,
          { weeks, source: "user_edited", updatedAt: now, serverUpdatedAt: FieldValue.serverTimestamp() },
          { merge: true },
        );
      }
    }
    return changes;
  });

  if (applied.length > 0) {
    await recordAuditEventBestEffort(db, {
      userId,
      eventType: "exercise_reps_rebaselined",
      actor: "user",
      payload: {
        sessionId: request.sessionId,
        exercises: applied.map((change) => ({ exerciseName: change.exerciseName, fromReps: change.fromReps, toReps: change.toReps })),
      },
    });
  }

  safeLogger.info("Rep targets applied", {
    event: "rep_targets_applied",
    userId,
    outcome: `applied_${applied.length}_of_${request.reps.length}`,
  });

  return {
    ok: true as const,
    applied: applied.map((change) => change.exerciseName),
    skipped: request.reps.length - applied.length,
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
