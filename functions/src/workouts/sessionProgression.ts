// Session progression, "double progression" (docs/plans/myo-training-intelligence.md S2).
//
// The weekly rollover only moves a lift once a week, and only lifts with a
// progression rule, so a user who hit every rep at 35 lb on Monday was told
// 35 again on Thursday. The owner's call: when every prescribed set of a
// lift is done at (or above) the prescribed weight with every rep, the next
// session starts one step heavier, and the coach says so.
//
// The step re-anchors the lift (anchor = new weight, anchorDate = the session
// date). The rollover's rep gate then sees a session_up event for the
// session it is judging and restarts the clock instead of adding its own
// step on top (rollover.ts gateProgression): one earned step per session,
// never two for the same week.

import type { Firestore } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import type { z } from "zod";
import type { ActiveWorkoutExercise, ExerciseProgression } from "../contracts/coach-agent.js";
import { trainingProgramPath, workoutPlanPath } from "../paths.js";
import { isTimedExercise, lookupExercise, normalizeExerciseKey } from "./exerciseCatalog.js";
import {
  baselineDocFor,
  baselinePropagation,
  baselineRefFor,
  loadBaselines,
  resolvePrescribedWeight,
  roundToPlate,
  type BaselineMap,
  type BaselineSuggestion,
} from "./exerciseBaselines.js";
import { defaultProgressionFor } from "./progressionDefaults.js";
import { lbText, progressionEventDoc, writeProgressionEvent } from "./progressionEvents.js";
import { parseTrainingProgramDocument } from "./program.js";

type FinishedExercise = z.infer<typeof ActiveWorkoutExercise>;
type ExerciseProgressionType = z.infer<typeof ExerciseProgression>;
type PlanExercise = { name: string; weight: number; progression?: ExerciseProgressionType };

// For lifts with no rule at all (kettlebells, unknown names): the step a gym
// can actually load. Light isolation work moves in the smaller step.
const DEFAULT_STEP_LB = 5;
const SESSION_STEP_MIN_DAYS = 7;

function daysBetween(fromISO: string, toISO: string): number {
  const from = Date.parse(`${fromISO.slice(0, 10)}T00:00:00Z`);
  const to = Date.parse(`${toISO.slice(0, 10)}T00:00:00Z`);
  if (!Number.isFinite(from) || !Number.isFinite(to)) return Number.POSITIVE_INFINITY;
  return Math.round((to - from) / 86_400_000);
}
const LIGHT_STEP_LB = 2.5;
const DEFAULT_CAP_MULTIPLE = 1.3;
// Logged weights carry rounding from the app's steppers; a hair under the
// prescription is still the prescription.
const WEIGHT_SLACK_LB = 0.25;

export type SessionUp = {
  exerciseName: string;
  exerciseKey: string;
  // The weight every set was proved at (≥ prescribed).
  fromLb: number;
  toLb: number;
  reason: string;
};

/**
 * Which lifts earned a step this session. Pure: the caller loads the plan
 * and the anchors. A lift qualifies when it has load, isn't timed, cardio or
 * bodyweight, every prescribed set was completed with reps ≥ target at a
 * weight ≥ prescribed, and the prescription was the full one (a reduced
 * dailyOverride day, such as a ramp week at 60%, is served below the
 * anchor and never earns a step).
 */
export function planSessionProgression(input: {
  exercises: FinishedExercise[];
  planDays: unknown;
  baselines: BaselineMap;
  date: string;
  // What the plan asked for today (plannedRepsFor); absent on a reduced day.
  plannedReps?: Map<string, number>;
}): SessionUp[] {
  const planExercises = planExercisesByKey(input.planDays);
  const ambiguous = ambiguousLifts(input.planDays);
  const ups: SessionUp[] = [];
  const seen = new Set<string>();

  for (const exercise of input.exercises) {
    const key = normalizeExerciseKey(exercise.name);
    if (seen.has(key) || ambiguous.has(key)) continue;
    seen.add(key);
    if (!(exercise.targetWeight > 0) || exercise.targetSets <= 0 || exercise.targetReps <= 0) continue;
    if (isTimedExercise(exercise.name)) continue;
    if (lookupExercise(exercise.name)?.loadClass === "bodyweight") continue;

    const planExercise = planExercises.get(key);
    // An explicit "none" is a coach decision to hold this lift; respect it.
    if (planExercise?.progression?.mode === "none") continue;

    // One automatic step per lift per 7 days. Trained three times a week
    // (and tapped sets count as target reps), a step every session would
    // climb 15 lb a week; once a week is the pace the owner asked for:
    // "hit every rep, go up, and the coach says so".
    const baseline = input.baselines.get(key);
    if (baseline?.source === "user_session" && daysBetween(baseline.anchorDate, input.date) < SESSION_STEP_MIN_DAYS) continue;

    const prescribed = currentPrescription(exercise, planExercise, input.baselines, input.date);
    if (exercise.targetWeight + WEIGHT_SLACK_LB < prescribed) continue;

    // Cut the reps yourself (15 → 10) and hit them: that's the easier
    // target, not proof the weight should go up.
    const plannedReps = input.plannedReps?.get(key);
    if (plannedReps !== undefined && exercise.targetReps < plannedReps) continue;

    const done = exercise.completedSets.filter((set) => set.completed);
    if (done.length < exercise.targetSets) continue;
    const allHit = done.every((set) => (set.reps ?? exercise.targetReps) >= exercise.targetReps);
    const weights = done.map((set) => set.weight ?? exercise.targetWeight);
    if (!allHit || weights.some((weight) => weight + WEIGHT_SLACK_LB < exercise.targetWeight)) continue;

    // The weight proved on every set, so a heavier lifter steps from what
    // they actually did, not from the old number.
    const base = roundToPlate(Math.max(exercise.targetWeight, Math.min(...weights)));
    const rule = planExercise?.progression ?? defaultProgressionFor(exercise.name, base);
    const step = stepFor(exercise.name, rule, base);
    if (!(step > 0)) continue;
    // The existing ceiling: one step never carries the anchor past its own
    // capMultiple (the same bound the weekly rule respects).
    const cap = base * (rule?.capMultiple ?? DEFAULT_CAP_MULTIPLE);
    const toLb = roundToPlate(Math.min(base + step, cap));
    if (!(toLb > base)) continue;

    ups.push({
      exerciseName: exercise.name,
      exerciseKey: key,
      fromLb: base,
      toLb,
      reason: `All ${exercise.targetSets}×${exercise.targetReps} hit at ${lbText(base)} lb`,
    });
  }
  return ups;
}

// Reps that change what comes next (the owner's call, 2026-12):
//
//  - You changed the target yourself (told the coach, or set 10 where the
//    plan said 15): the plan keeps your number at the same weight.
//  - You kept the target and came up well short on every set: the weight
//    was too heavy, so the next session starts one step lighter.
//
// A little short (6 of 8) stays what it was: no step up, and the weekly
// gate's hold. Both are skipped on a reduced day (a dailyOverride), which
// says nothing about the plan's own numbers.

export type RepChange = {
  exerciseName: string;
  exerciseKey: string;
  fromReps: number;
  toReps: number;
};

export type SessionDown = SessionUp;

// Under three quarters of the reps asked for, across the sets done.
const WELL_SHORT = 0.75;
const MAX_PLAN_REPS = 100;

/** Reps by exercise key for a day's exercises (first entry wins). */
export function plannedRepsOf(exercises: Array<{ name: string; reps: number }>): Map<string, number> {
  const reps = new Map<string, number>();
  for (const exercise of exercises) {
    const key = normalizeExerciseKey(exercise.name);
    if (!reps.has(key)) reps.set(key, exercise.reps);
  }
  return reps;
}

/**
 * The session doc's `planSnapshot` (written at start) as planned reps.
 * Undefined when there is none, or a dated override was served: then reps
 * change nothing.
 */
export function plannedRepsFromSnapshot(snapshot: unknown): Map<string, number> | undefined {
  if (!isRecord(snapshot) || snapshot.fromOverride !== false || !isRecord(snapshot.reps)) return undefined;
  const reps = new Map<string, number>();
  for (const [key, value] of Object.entries(snapshot.reps)) {
    if (typeof value === "number" && Number.isFinite(value)) reps.set(key, value);
  }
  return reps;
}

/** Reps the plan asks for on `dayKey`, by exercise key. */
export function plannedRepsFor(planDays: unknown, dayKey: string): Map<string, number> {
  const reps = new Map<string, number>();
  const day = isRecord(planDays) ? planDays[dayKey] : undefined;
  const exercises = isRecord(day) && Array.isArray(day.exercises) ? day.exercises : [];
  for (const exercise of exercises) {
    if (!isRecord(exercise) || typeof exercise.name !== "string" || typeof exercise.reps !== "number") continue;
    const key = normalizeExerciseKey(exercise.name);
    if (!reps.has(key)) reps.set(key, exercise.reps);
  }
  return reps;
}

/**
 * Lifts whose rep target the user changed in the workout and then worked
 * at. Pure. Timed work (reps are seconds) is left alone, and so is a lift
 * with no completed set: a number nobody lifted isn't a new plan.
 */
export function planRepChanges(input: {
  exercises: FinishedExercise[];
  plannedReps: Map<string, number>;
}): RepChange[] {
  const changes: RepChange[] = [];
  const seen = new Set<string>();
  for (const exercise of input.exercises) {
    const key = normalizeExerciseKey(exercise.name);
    if (seen.has(key)) continue;
    seen.add(key);
    const planned = input.plannedReps.get(key);
    if (planned === undefined || !(planned > 0)) continue;
    if (isTimedExercise(exercise.name)) continue;
    const target = exercise.targetReps;
    if (!Number.isInteger(target) || target <= 0 || target > MAX_PLAN_REPS || target === planned) continue;
    if (!exercise.completedSets.some((set) => set.completed)) continue;
    changes.push({ exerciseName: exercise.name, exerciseKey: key, fromReps: planned, toReps: target });
  }
  return changes;
}

/**
 * Lifts that were too heavy this session: the target stood, at least two
 * sets were done, none reached the target and
 * together they came in under three quarters of it. Pure.
 * (A one-set lift never qualifies.)
 */
export function planSessionDrops(input: {
  exercises: FinishedExercise[];
  planDays: unknown;
  baselines: BaselineMap;
  date: string;
  plannedReps: Map<string, number>;
}): SessionDown[] {
  const planExercises = planExercisesByKey(input.planDays);
  const ambiguous = ambiguousLifts(input.planDays);
  const downs: SessionDown[] = [];
  const seen = new Set<string>();

  for (const exercise of input.exercises) {
    const key = normalizeExerciseKey(exercise.name);
    if (seen.has(key) || ambiguous.has(key)) continue;
    seen.add(key);
    if (!(exercise.targetWeight > 0) || exercise.targetSets <= 0 || exercise.targetReps <= 0) continue;
    if (isTimedExercise(exercise.name)) continue;
    if (lookupExercise(exercise.name)?.loadClass === "bodyweight") continue;
    // Only against the plan's own target: a changed target is a rep change.
    if (input.plannedReps.get(key) !== exercise.targetReps) continue;

    // Two sets, always: one bad set (then a swap, or stopping) proves little.
    const done = exercise.completedSets.filter((set) => set.completed);
    if (done.length < 2) continue;
    const reps = done.map((set) => set.reps ?? exercise.targetReps);
    if (reps.some((count) => count >= exercise.targetReps)) continue;
    const total = reps.reduce((sum, count) => sum + count, 0);
    if (!(total < WELL_SHORT * exercise.targetReps * done.length)) continue;

    // From the lightest weight it was tried at: lighter than that is the
    // point. Worked heavier than prescribed on every set: that's a weight
    // the user chose, and the "keep the new weight?" card's to ask about.
    const weights = done.map((set) => set.weight ?? exercise.targetWeight);
    if (Math.min(...weights) > exercise.targetWeight + WEIGHT_SLACK_LB) continue;
    const base = roundToPlate(Math.min(exercise.targetWeight, ...weights));
    const planExercise = planExercises.get(key);
    const rule = planExercise?.progression ?? defaultProgressionFor(exercise.name, base);
    const step = stepFor(exercise.name, rule, base);
    if (!(step > 0)) continue;
    const toLb = roundToPlate(base - step);
    if (!(toLb > 0) || !(toLb < base)) continue;

    const most = Math.max(...reps);
    downs.push({
      exerciseName: exercise.name,
      exerciseKey: key,
      fromLb: base,
      toLb,
      reason: `Got ${most} of ${exercise.targetReps} at ${lbText(base)} lb: one step lighter next time`,
    });
  }
  return downs;
}

/**
 * "You stopped at 10 on every set: is 10 your number?" Proposed, never
 * applied: the finish card asks, and applyRepTargets commits the yes. A lift
 * qualifies when its target stood and at least two sets ended on the same
 * count, a different one from the target (short or over). Pure.
 */
export function deriveRepSuggestions(input: {
  exercises: FinishedExercise[];
  plannedReps: Map<string, number>;
}): RepChange[] {
  const suggestions: RepChange[] = [];
  const seen = new Set<string>();
  for (const exercise of input.exercises) {
    const key = normalizeExerciseKey(exercise.name);
    if (seen.has(key)) continue;
    seen.add(key);
    const planned = input.plannedReps.get(key);
    if (planned === undefined || !(planned > 0) || planned !== exercise.targetReps) continue;
    if (isTimedExercise(exercise.name)) continue;
    const settled = settledReps(exercise);
    if (settled === null || settled === planned) continue;
    suggestions.push({ exerciseName: exercise.name, exerciseKey: key, fromReps: planned, toReps: settled });
  }
  return suggestions;
}

/**
 * The rep count at least two completed sets ended on, when it's the most
 * common one (ties go to the lower: the one that was certainly reached).
 */
export function settledReps(exercise: { targetReps: number; completedSets: Array<{ completed: boolean; reps?: number }> }): number | null {
  const counts = new Map<number, number>();
  for (const set of exercise.completedSets) {
    if (!set.completed) continue;
    const reps = set.reps ?? exercise.targetReps;
    if (!Number.isInteger(reps) || reps <= 0 || reps > MAX_PLAN_REPS) continue;
    counts.set(reps, (counts.get(reps) ?? 0) + 1);
  }
  let best: number | null = null;
  let bestCount = 1;
  for (const [reps, count] of counts) {
    if (count > bestCount || (count === bestCount && best !== null && reps < best)) {
      best = reps;
      bestCount = count;
    }
  }
  return best;
}

/** `days` with each changed lift's reps moved, where they still read the old number. */
export function applyRepChangesToDays<Day extends { exercises: Array<{ name: string; reps: number }> }>(
  days: Record<string, Day>,
  changes: RepChange[],
): { days: Record<string, Day>; changed: boolean } {
  const byKey = new Map(changes.map((change) => [change.exerciseKey, change]));
  let changed = false;
  const next: Record<string, Day> = {};
  for (const [dayKey, day] of Object.entries(days)) {
    let dayChanged = false;
    const exercises = day.exercises.map((exercise) => {
      const change = byKey.get(normalizeExerciseKey(exercise.name));
      // A week that deliberately asks for something else keeps its number.
      if (!change || exercise.reps !== change.fromReps) return exercise;
      dayChanged = true;
      return { ...exercise, reps: change.toReps };
    });
    next[dayKey] = dayChanged ? { ...day, exercises } : day;
    if (dayChanged) changed = true;
  }
  return { days: next, changed };
}

// Fixed implements come in big jumps (a 35 lb bell's next size is 44): "+5"
// would prescribe a bell that doesn't exist. Same rule as the weekly
// defaults (progressionDefaults.ts): no automatic step; the coach proposes
// the next bell when the user says it's easy.
const FIXED_IMPLEMENT = /\b(kb|kbs|kettlebells?|clubs?|sandbags?|med ?balls?)\b/i;

function stepFor(name: string, rule: ExerciseProgressionType | undefined, base: number): number {
  if (rule && rule.mode === "linear_lb") return rule.amount;
  if (rule && rule.mode === "percent") return Math.max(LIGHT_STEP_LB, roundToPlate((base * rule.amount) / 100));
  const entry = lookupExercise(name);
  const equipment = (entry?.equipment ?? []) as string[];
  if (FIXED_IMPLEMENT.test(name) || ["kettlebell", "club", "sandbag", "medball"].some((e) => equipment.includes(e))) return 0;
  return entry?.loadClass === "light" ? LIGHT_STEP_LB : DEFAULT_STEP_LB;
}

function currentPrescription(
  exercise: FinishedExercise,
  planExercise: PlanExercise | undefined,
  baselines: BaselineMap,
  date: string,
): number {
  if (planExercise) return resolvePrescribedWeight(planExercise, baselines, date);
  // Swapped in mid-workout (not in the plan): its anchor if it has one,
  // else what the session prescribed.
  const anchor = baselines.get(normalizeExerciseKey(exercise.name));
  return anchor ? roundToPlate(anchor.anchorWeightLb) : exercise.targetWeight;
}

function planExercisesByKey(planDays: unknown): Map<string, PlanExercise> {
  const byKey = new Map<string, PlanExercise>();
  if (!isRecord(planDays)) return byKey;
  for (const day of Object.values(planDays)) {
    const exercises = isRecord(day) && Array.isArray(day.exercises) ? day.exercises : [];
    for (const exercise of exercises) {
      if (!isRecord(exercise) || typeof exercise.name !== "string" || typeof exercise.weight !== "number") continue;
      const key = normalizeExerciseKey(exercise.name);
      if (byKey.has(key)) continue;
      byKey.set(key, {
        name: exercise.name,
        weight: exercise.weight,
        ...(isRecord(exercise.progression) ? { progression: exercise.progression as ExerciseProgressionType } : {}),
      });
    }
  }
  return byKey;
}

// Lifts the plan prescribes at more than one weight across the week
// (Deadlift 4x6 @135 Tue, 5x5 @155 Fri). Anchors are keyed by exercise, so
// moving one of them would drag the other day to its number; those lifts
// keep the plan's own weights until the user or the coach anchors them
// deliberately.
export function ambiguousLifts(planDays: unknown): Set<string> {
  const weights = new Map<string, Set<number>>();
  if (isRecord(planDays)) {
    for (const day of Object.values(planDays)) {
      const exercises = isRecord(day) && Array.isArray(day.exercises) ? day.exercises : [];
      for (const exercise of exercises) {
        if (!isRecord(exercise)) continue;
        const { name, weight } = exercise;
        if (typeof name !== "string" || typeof weight !== "number") continue;
        const key = normalizeExerciseKey(name);
        if (!weights.has(key)) weights.set(key, new Set());
        weights.get(key)!.add(weight);
      }
    }
  }
  return new Set([...weights.entries()].filter(([, set]) => set.size > 1).map(([key]) => key));
}

/**
 * Applies a finished session's steps (anchors, the plan and program the app
 * reads) and writes its events: session_up for each step, changed_in_workout
 * for each lift worked at a different weight than prescribed. One batch, so
 * an anchor never moves without its reason.
 */
export async function applySessionProgression(
  db: Firestore,
  userId: string,
  input: {
    sessionId: string;
    date: string;
    // What the plan asked for when the session began (its planSnapshot);
    // without it reps change nothing.
    plannedReps?: Map<string, number>;
    exercises: FinishedExercise[];
    changedInWorkout: BaselineSuggestion[];
    now: string;
  },
): Promise<SessionChanges> {
  const [planSnap, programSnap, baselines] = await Promise.all([
    db.doc(workoutPlanPath(userId, "current")).get(),
    db.doc(trainingProgramPath(userId)).get(),
    loadBaselines(db, userId),
  ]);
  const planData = planSnap.exists ? planSnap.data() : undefined;
  const plannedReps = input.plannedReps;
  const allUps = planSessionProgression({
    exercises: input.exercises,
    planDays: planData?.days,
    baselines,
    date: input.date,
    ...(plannedReps ? { plannedReps } : {}),
  });
  // Stopping on the same count set after set is asked about, not acted on:
  // it may be the number the user wants, so the weight isn't moved for it.
  const repSuggestions = plannedReps ? deriveRepSuggestions({ exercises: input.exercises, plannedReps }) : [];
  const asked = new Set(repSuggestions.map((suggestion) => suggestion.exerciseKey));
  const downs = plannedReps
    ? planSessionDrops({ exercises: input.exercises, planDays: planData?.days, baselines, date: input.date, plannedReps })
      .filter((down) => !asked.has(down.exerciseKey))
    : [];
  const repChanges = plannedReps ? planRepChanges({ exercises: input.exercises, plannedReps }) : [];
  // One thing moves per lift per session: a lift whose reps are changing
  // (or being asked about) keeps its weight, so "15 reps at the same
  // weight" never arrives as "15 reps, and 5 lb more".
  const repsMoving = new Set([...repChanges, ...repSuggestions].map((change) => change.exerciseKey));
  const ups = allUps.filter((up) => !repsMoving.has(up.exerciseKey));
  const changes: SessionChanges = { ups, downs, repChanges, repSuggestions };
  if (ups.length === 0 && downs.length === 0 && repChanges.length === 0 && input.changedInWorkout.length === 0) return changes;

  const batch = db.batch();
  for (const change of input.changedInWorkout) {
    writeProgressionEvent(db, batch, progressionEventDoc({
      userId,
      scope: input.sessionId,
      kind: "changed_in_workout",
      exerciseName: change.exerciseName,
      date: input.date,
      fromLb: change.fromLb,
      toLb: change.toLb,
      reason: `Lifted ${lbText(change.toLb)} lb instead of the planned ${lbText(change.fromLb)} lb`,
      sessionId: input.sessionId,
      now: input.now,
    }));
  }
  for (const up of ups) {
    const doc = baselineDocFor(userId, up.exerciseName, up.toLb, input.date, "user_session", input.now, input.sessionId);
    baselines.set(doc.exerciseKey, doc);
    batch.set(baselineRefFor(db, userId, up.exerciseName), { ...doc, serverUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
    writeProgressionEvent(db, batch, progressionEventDoc({
      userId,
      scope: input.sessionId,
      kind: "session_up",
      exerciseName: up.exerciseName,
      date: input.date,
      fromLb: up.fromLb,
      toLb: up.toLb,
      reason: up.reason,
      sessionId: input.sessionId,
      now: input.now,
    }));
  }

  for (const change of repChanges) {
    // Tells History why, and tells the weekly gate this session's reps
    // were a choice, not a hit target to reward (rollover.ts).
    const exercise = input.exercises.find((entry) => normalizeExerciseKey(entry.name) === change.exerciseKey);
    const weight = exercise?.targetWeight ?? 0;
    writeProgressionEvent(db, batch, repsChangedEvent(userId, input.sessionId, change, weight, input.date, input.now));
  }
  for (const down of downs) {
    // "user_session" also starts the 7-day wait before it can step back up.
    const doc = baselineDocFor(userId, down.exerciseName, down.toLb, input.date, "user_session", input.now, input.sessionId);
    baselines.set(doc.exerciseKey, doc);
    batch.set(baselineRefFor(db, userId, down.exerciseName), { ...doc, serverUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
    writeProgressionEvent(db, batch, progressionEventDoc({
      userId,
      scope: input.sessionId,
      kind: "deload",
      exerciseName: down.exerciseName,
      date: input.date,
      fromLb: down.fromLb,
      toLb: down.toLb,
      reason: down.reason,
      sessionId: input.sessionId,
      now: input.now,
    }));
  }

  if (ups.length > 0 || downs.length > 0 || repChanges.length > 0) {
    // The Train tab reads these docs straight from a listener: the new
    // number has to land there too, not only on the anchor.
    let program;
    try {
      program = programSnap.exists ? parseTrainingProgramDocument(programSnap.data()) : undefined;
    } catch {
      program = undefined; // A malformed program is the rollover's to report.
    }
    const moved = ups.length > 0 || downs.length > 0
      ? baselinePropagation(planData, program, baselines, input.date)
      : {};
    let planDays = moved.planDays;
    let programWeeks = moved.programWeeks;
    if (repChanges.length > 0) {
      // On top of the weights just moved: the plan's days (merge-set per
      // day, so only changed days are written) and this week onward.
      const rawDays = isRecord(planData?.days) ? planData.days : {};
      const current: Record<string, RepDay> = {};
      for (const [dayKey, rawDay] of Object.entries(rawDays)) {
        const day = planDays?.[dayKey] ?? rawDay;
        if (isRepDay(day)) current[dayKey] = day;
      }
      const patched = applyRepChangesToDays(current, repChanges);
      if (patched.changed) {
        const next: Record<string, RepDay> = { ...(planDays ?? {}) };
        for (const [dayKey, day] of Object.entries(patched.days)) {
          if (day !== current[dayKey]) next[dayKey] = day;
        }
        planDays = next as typeof planDays;
      }
      const weeks = programWeeks ?? program?.weeks;
      if (program && weeks) {
        let weeksChanged = false;
        const nextWeeks = weeks.map((week) => {
          if (week.weekIndex < program.activeWeekIndex) return week;
          const result = applyRepChangesToDays(week.days, repChanges);
          if (!result.changed) return week;
          weeksChanged = true;
          return { ...week, days: result.days };
        });
        if (weeksChanged) programWeeks = nextWeeks;
      }
    }
    if (planDays) {
      batch.set(planSnap.ref, { days: planDays, updatedAt: input.now, serverUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
    }
    if (programWeeks) {
      batch.set(programSnap.ref, { weeks: programWeeks, updatedAt: input.now, serverUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
    }
  }
  await batch.commit();
  return changes;
}

/** The event a changed rep target leaves: same weight both sides, the reps in words. */
export function repsChangedEvent(userId: string, sessionId: string, change: RepChange, weightLb: number, date: string, now: string) {
  return progressionEventDoc({
    userId,
    scope: sessionId,
    kind: "reps_changed",
    exerciseName: change.exerciseName,
    date,
    fromLb: weightLb,
    toLb: weightLb,
    reason: `Reps changed from ${change.fromReps} to ${change.toReps}; weight stays`,
    sessionId,
    now,
  });
}

export type SessionChanges = {
  ups: SessionUp[];
  downs: SessionDown[];
  repChanges: RepChange[];
  // Asked on the finish card; nothing is written for these here.
  repSuggestions: RepChange[];
};

export type RepDay = { exercises: Array<{ name: string; reps: number }> };

export function isRepDay(value: unknown): value is RepDay {
  return isRecord(value) && Array.isArray(value.exercises)
    && value.exercises.every((exercise) => isRecord(exercise) && typeof exercise.name === "string" && typeof exercise.reps === "number");
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
