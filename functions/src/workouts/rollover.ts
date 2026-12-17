import type { Firestore, QueryDocumentSnapshot } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import { safeLogger } from "../logging/safeLogger.js";
import { workoutPlanPath } from "../paths.js";
import { currentDateISO } from "./planAdjustments.js";
import { applyBaselinesToDays, loadBaselines } from "./exerciseBaselines.js";
import { attachDefaultProgression } from "./progressionDefaults.js";
import { normalizeExerciseKey } from "./exerciseCatalog.js";
import type { z } from "zod";
import type { PlannedExercise } from "../contracts/coach-agent.js";
import { roundToPlate, resolvePrescribedWeight, type BaselineMap } from "./exerciseBaselines.js";
import { exerciseBaselinePath, progressionEventPath, progressionEventsCollection, userRoot } from "../paths.js";
import { lbText, progressionEventDoc, progressionEventId, writeProgressionEvent } from "./progressionEvents.js";
import { addDays } from "../progress/trainingHistory.js";
import {
  parseTrainingProgramDocument,
  syncCurrentWeekSnapshot,
  weekIndexForDate,
  type TrainingProgramType,
} from "./program.js";

// Week rollover — the job that brings weekIndexForDate/syncCurrentWeekSnapshot
// alive. Until this existed, a trainingPrograms/current doc's activeWeekIndex
// never advanced: a going_forward adjustment would patch weeks 1..N and the
// user would never see them, because workoutPlans/current stayed a snapshot
// of week 0 forever.
//
// Runs DAILY (not weekly) because users start programs on any weekday, so
// every user's week boundary lands on a different calendar day. For any
// program already on the right week the sweep is a pure no-op read.
//
// Idempotency: derived entirely from (startDate, today). A crashed or
// retried run re-computes the same expected index and converges. Per-doc
// write order is deliberate — snapshot sync first, activeWeekIndex flip
// LAST — so a failure between the two leaves expected !== activeWeekIndex
// and tomorrow's run (or the retry) redoes both. No parked/attempts
// bookkeeping is needed (unlike followups/sweep.ts): TrainingProgram is a
// strict schema with no room for status fields, a poison doc can't starve
// the rest (per-doc try/catch), and a chronic failure keeps logging daily
// instead of going silent.

// Keep at least this many materialized weeks AHEAD of the active week, so a
// going_forward adjustment always has a "next week" to cascade into.
const MIN_FUTURE_WEEKS = 2;
// Hard cap on the materialized array — a years-abandoned program must not
// grow an unbounded weeks array (Firestore 1MiB doc limit). Once at the cap,
// activeWeekIndex clamps to the last week and the snapshot keeps serving it.
const MAX_MATERIALIZED_WEEKS = 52;
// Page size for the collection-group scan. A bare scan (no filter/orderBy)
// needs no composite index; pagination keeps memory flat at any user count.
const SCAN_PAGE_SIZE = 300;

type RolloverOutcome = "rolled" | "current" | "corrupt";

export async function rolloverTrainingPrograms(db: Firestore, todayISO?: string) {
  const today = todayISO ?? currentDateISO();
  const now = new Date().toISOString();

  let scanned = 0;
  let rolled = 0;
  let current = 0;
  let corrupt = 0;
  let failed = 0;

  let cursor: QueryDocumentSnapshot | undefined;
  for (;;) {
    let query = db.collectionGroup("trainingPrograms").limit(SCAN_PAGE_SIZE);
    if (cursor) query = query.startAfter(cursor);
    const page = await query.get();
    if (page.empty) break;

    for (const doc of page.docs) {
      scanned += 1;
      try {
        const outcome = await rolloverOneProgram(db, doc, today, now);
        if (outcome === "rolled") rolled += 1;
        else if (outcome === "current") current += 1;
        else corrupt += 1;
      } catch (error) {
        // One broken program must not starve every other user's rollover.
        failed += 1;
        safeLogger.warn("Training program rollover failed for one document", {
          event: "training_program_rollover_failed",
          userId: doc.ref.parent.parent?.id,
          programId: doc.id,
          errorDetail: error instanceof Error ? error.message.slice(0, 200) : "unknown_error",
        });
      }
    }

    if (page.size < SCAN_PAGE_SIZE) break;
    cursor = page.docs[page.docs.length - 1];
  }

  safeLogger.info("Training programs rolled over", {
    event: "training_programs_rolled_over",
    outcome: `rolled_${rolled}_current_${current}_corrupt_${corrupt}_failed_${failed}_of_${scanned}`,
  });
  return { scanned, rolled, current, corrupt, failed };
}

async function rolloverOneProgram(
  db: Firestore,
  doc: QueryDocumentSnapshot,
  today: string,
  now: string,
): Promise<RolloverOutcome> {
  // The PATH is authoritative for identity (same convention as
  // planAdjustments.ts): users/{uid}/trainingPrograms/{programId}. The
  // snapshot sync must land next to the program doc we just rolled, never
  // wherever a (possibly corrupt) userId field points.
  const userId = doc.ref.parent.parent?.id;

  let program: TrainingProgramType;
  try {
    program = parseTrainingProgramDocument(doc.data());
  } catch {
    // Corrupt doc: log the doc path (identifiers only, never values) and
    // skip. Deliberately no delete and no "repair" — a malformed program is
    // an investigation, not a cleanup target for a cron job.
    safeLogger.warn("Skipping malformed training program during rollover", {
      event: "training_program_rollover_corrupt",
      userId,
      programId: doc.id,
    });
    return "corrupt";
  }

  if (!userId) {
    safeLogger.warn("Skipping training program with no parent user during rollover", {
      event: "training_program_rollover_orphan_path",
      programId: doc.id,
    });
    return "corrupt";
  }

  if (program.weeks.length === 0) {
    // Schema-valid but unusable: nothing to activate and nothing to clone.
    safeLogger.warn("Skipping training program with no materialized weeks", {
      event: "training_program_rollover_empty_weeks",
      userId,
      programId: doc.id,
    });
    return "corrupt";
  }

  const expected = weekIndexForDate(program.startDate, today);
  if (expected === program.activeWeekIndex) {
    return "current";
  }

  // Extend the materialized range when the calendar has caught up with it:
  // clone the LAST week's days forward (the last week is the most recent
  // going_forward content, so it — not week 0 — is what "keep doing the
  // program" means), keeping MIN_FUTURE_WEEKS ahead of the new active week,
  // capped at MAX_MATERIALIZED_WEEKS total.
  let weeks = program.weeks;
  const lastWeek = weeks[weeks.length - 1];
  if (expected >= lastWeek.weekIndex && weeks.length < MAX_MATERIALIZED_WEEKS) {
    const targetLength = Math.min(
      MAX_MATERIALIZED_WEEKS,
      Math.max(weeks.length, expected + 1 + MIN_FUTURE_WEEKS),
    );
    weeks = [
      ...weeks,
      ...Array.from({ length: targetLength - weeks.length }, (_, offset) => ({
        weekIndex: lastWeek.weekIndex + 1 + offset,
        days: lastWeek.days,
      })),
    ];
  }

  // Clamp to the last materialized week (== weeks.length - 1 for the
  // contiguous arrays buildTrainingProgramFromDays produces). At the 52-week
  // cap this pins a long-abandoned program to its final week instead of
  // pointing activeWeekIndex at a week that doesn't exist.
  const nextActiveWeekIndex = Math.min(expected, weeks[weeks.length - 1].weekIndex);
  if (nextActiveWeekIndex === program.activeWeekIndex && weeks === program.weeks) {
    // Already clamped to the cap on a prior run — nothing left to change.
    return "current";
  }

  // Crossing a week boundary is where a progression protocol actually moves
  // the bar. Recomputing here (rather than on a separate schedule) keeps the
  // property the rest of this function relies on: the result is derived
  // purely from (anchor, progression, today), so a retried or crashed run
  // converges on the same numbers instead of stacking increases.
  //
  // Only exercises with BOTH an anchor and a non-"none" progression rule
  // move; for everyone else applyBaselinesToDays returns the days unchanged.
  // Plans generated before default rules existed (pre 2026-09-03) carry no
  // progression at all. Backfill the current and future weeks once here —
  // idempotent, derived only from the catalog — so the next session start
  // seeds anchors and the following rollover moves the bar. Past weeks stay
  // as they were: history isn't rewritten.
  const baselines = await loadBaselines(db, userId);
  // Rep gate: a step is earned, not scheduled. Before recomputing the
  // weeks, decide per anchored exercise whether the week(s) just finished
  // count — skipped or reps missed → hold; two missed-rep holds → deload.
  const activeDays = attachDefaultProgression(
    (weeks.find((week) => week.weekIndex === nextActiveWeekIndex) ?? weeks[weeks.length - 1]).days,
  ).days;
  await gateProgression(db, userId, baselines, activeDays, {
    today,
    now,
    weeksRolled: Math.max(1, nextActiveWeekIndex - program.activeWeekIndex),
    gateWeekIndex: nextActiveWeekIndex,
  });
  const progressedWeeks = weeks.map((week) => {
    if (week.weekIndex < nextActiveWeekIndex) return week;
    const withRules = attachDefaultProgression(week.days);
    const { days, changed } =
      baselines.size === 0
        ? { days: withRules.days, changed: false }
        : applyBaselinesToDays(withRules.days, baselines, today);
    return changed || withRules.changed ? { ...week, days } : week;
  });

  const nextProgram: TrainingProgramType = {
    ...program,
    weeks: progressedWeeks,
    activeWeekIndex: nextActiveWeekIndex,
    updatedAt: now,
  };

  // Write order matters for crash-retry safety: the snapshot sync and the
  // override prune run FIRST, and the activeWeekIndex flip lands LAST. If
  // anything fails partway, expected !== activeWeekIndex still holds and the
  // next run redoes the whole (idempotent) sequence — flipping the index
  // first would instead turn a half-applied rollover into a permanent
  // "no-op" wedge where the snapshot never resyncs.
  //
  // syncCurrentWeekSnapshot deliberately merge-writes only `days` (see its
  // comment in program.ts) — dailyOverrides on workoutPlans/current survive.
  await syncCurrentWeekSnapshot(db, userId, nextProgram, now);
  await prunePastDailyOverrides(db, userId, today);
  await doc.ref.set(
    {
      weeks: nextProgram.weeks,
      activeWeekIndex: nextProgram.activeWeekIndex,
      updatedAt: now,
      serverUpdatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );

  safeLogger.info("Training program rolled to the current week", {
    event: "training_program_rolled",
    userId,
    programId: doc.id,
    outcome: `week_${program.activeWeekIndex}_to_${nextActiveWeekIndex}`,
  });
  return "rolled";
}

const GATE_LOG_LIMIT = 30;
const DELOAD_FACTOR = 0.9;
const HOLDS_BEFORE_DELOAD = 2;

type GateOptions = { today: string; now: string; weeksRolled: number; gateWeekIndex: number };
type GateExercise = z.infer<typeof PlannedExercise>;

// Reads the user's recent workout logs and updates each anchored,
// progressing exercise's hold bookkeeping IN PLACE on `baselines` (so the
// recompute that follows sees it) and on disk. Idempotent per gateWeekIndex.
//
// A set's reps come from the finished session (activeWorkout.ts): the user's
// edited number when they changed it, else the target. So "missed reps" is
// only ever what the user told the app — a tap-through session counts as
// hit. That is the honest limit of the data; it still stops the bar from
// climbing through weeks the user never trained.
export async function gateProgression(
  db: Firestore,
  userId: string,
  baselines: BaselineMap,
  activeDays: Record<string, { exercises: GateExercise[] }>,
  options: GateOptions,
): Promise<void> {
  const progressing = new Map<string, GateExercise>();
  for (const day of Object.values(activeDays)) {
    for (const exercise of day.exercises) {
      const key = normalizeExerciseKey(exercise.name);
      if (exercise.progression && exercise.progression.mode !== "none" && baselines.has(key) && !progressing.has(key)) {
        progressing.set(key, exercise);
      }
    }
  }
  if (progressing.size === 0) return;

  const logsSnap = await db
    .collection(`${userRoot(userId)}/workoutLogs`)
    .orderBy("date", "desc")
    .limit(GATE_LOG_LIMIT)
    .get();
  // Most recent logged sets per exercise, with the log's date.
  const latest = new Map<string, { date: string; reps: number[]; sessionId: string }>();
  for (const doc of logsSnap.docs) {
    const data = doc.data();
    const date = typeof data.date === "string" ? data.date : "";
    if (!Array.isArray(data.exercises)) continue;
    for (const exercise of data.exercises) {
      if (!isRecord(exercise) || typeof exercise.name !== "string") continue;
      const key = normalizeExerciseKey(exercise.name);
      if (latest.has(key)) continue; // docs are newest-first
      const reps = Array.isArray(exercise.sets)
        ? exercise.sets
            .map((set) => (isRecord(set) && typeof set.reps === "number" ? set.reps : undefined))
            .filter((value): value is number => value !== undefined)
        : [];
      latest.set(key, { date, reps, sessionId: doc.id });
    }
  }

  // Lifts whose latest session already earned its step at finish
  // (sessionProgression.ts writes a session_up event for it). The week's
  // advance was given there; adding the weekly step on top would count the
  // same week twice.
  const sessionUpRefs = [...progressing.keys()]
    .map((key) => ({ key, recent: latest.get(key) }))
    .filter((entry): entry is { key: string; recent: { date: string; reps: number[]; sessionId: string } } => entry.recent !== undefined)
    .map(({ key, recent }) => ({ key, ref: db.doc(progressionEventPath(userId, progressionEventId(recent.sessionId, "session_up", key))) }));
  const steppedAtFinish = new Set<string>();
  if (sessionUpRefs.length > 0) {
    const snaps = await db.getAll(...sessionUpRefs.map((entry) => entry.ref));
    snaps.forEach((snap, index) => {
      if (snap.exists) steppedAtFinish.add(sessionUpRefs[index].key);
    });
  }
  // The same for a lift that came up well short and already went one step
  // lighter at finish (a session-scoped deload event): those missed reps
  // were answered there, so the gate neither holds nor deloads on them.
  const droppedAtFinish = new Set<string>();
  const sessionDownRefs = [...progressing.keys()]
    .map((key) => ({ key, recent: latest.get(key) }))
    .filter((entry) => entry.recent !== undefined)
    .flatMap(({ key, recent }) => (["deload", "reps_changed"] as const).map((kind) => ({
      key,
      // "reps_changed": the reps were the user's choice that session (cut
      // from 15 to 10), so hitting them is not a reason to add weight.
      ref: db.doc(progressionEventPath(userId, progressionEventId(recent!.sessionId, kind, key))),
    })));
  if (sessionDownRefs.length > 0) {
    const snaps = await db.getAll(...sessionDownRefs.map((entry) => entry.ref));
    snaps.forEach((snap, index) => {
      if (snap.exists) droppedAtFinish.add(sessionDownRefs[index].key);
    });
  }
  // Any session step since each lift's last gate, not just one on its
  // latest session: Monday's step then Thursday held lighter must not turn
  // into a second step at the gate. One single-field query (no index).
  const sessionUpDates = new Map<string, string>();
  const gateStarts = [...progressing.keys()].map((key) => {
    const baseline = baselines.get(key);
    return baseline ? (baseline.lastGateDate ?? baseline.anchorDate) : undefined;
  }).filter((date): date is string => typeof date === "string");
  if (gateStarts.length > 0) {
    const earliest = gateStarts.sort()[0];
    const eventsSnap = await db.collection(progressionEventsCollection(userId)).where("date", ">=", earliest).get()
      .catch(() => null);
    for (const doc of eventsSnap?.docs ?? []) {
      const event = doc.data();
      if (event.kind !== "session_up" || typeof event.exerciseKey !== "string" || typeof event.date !== "string") continue;
      const seen = sessionUpDates.get(event.exerciseKey);
      if (!seen || event.date > seen) sessionUpDates.set(event.exerciseKey, event.date);
    }
  }

  const batch = db.batch();
  let writes = 0;
  for (const [key, exercise] of progressing) {
    const baseline = baselines.get(key)!;
    if (baseline.lastGateWeekIndex === options.gateWeekIndex) continue; // retried run
    // Inclusive on both bounds: the rollover runs at 00:30, so a session
    // dated the gate day happened after it and belongs to the next window;
    // and the anchor day's own session (the one that seeded the anchor) is
    // a trained session.
    const recent = latest.get(key);
    const performedSince =
      recent !== undefined && recent.date >= (baseline.lastGateDate ?? baseline.anchorDate);
    const dropped = performedSince && droppedAtFinish.has(key);
    const missed = !dropped && performedSince && recent.reps.length > 0 && recent.reps.some((reps) => reps < exercise.reps);

    let next = { ...baseline, lastGateWeekIndex: options.gateWeekIndex, lastGateDate: options.today, updatedAt: options.now };
    let outcome: string;
    if (!performedSince) {
      next.holdWeeks = (baseline.holdWeeks ?? 0) + options.weeksRolled;
      outcome = "hold_not_trained";
    } else if (missed) {
      const holds = (baseline.consecutiveHolds ?? 0) + 1;
      if (holds >= HOLDS_BEFORE_DELOAD) {
        // Deload: re-anchor 10% below what was being prescribed, restart the clock.
        const prescribed = resolvePrescribedWeight(exercise, baselines, options.today);
        next = {
          ...next,
          anchorWeightLb: roundToPlate(prescribed * DELOAD_FACTOR),
          anchorDate: options.today,
          source: "coach",
          holdWeeks: 0,
          consecutiveHolds: 0,
        };
        outcome = "deload";
      } else {
        next.holdWeeks = (baseline.holdWeeks ?? 0) + options.weeksRolled;
        next.consecutiveHolds = holds;
        outcome = "hold_missed_reps";
      }
    } else if (
      dropped
      || (steppedAtFinish.has(key) && recent!.date >= (baseline.lastGateDate ?? baseline.anchorDate))
      || (sessionUpDates.get(key) ?? "") >= (baseline.lastGateDate ?? baseline.anchorDate)
    ) {
      // Restart the clock at the gate instead: the step stands, nothing stacks.
      next = { ...next, anchorDate: options.today, holdWeeks: 0, consecutiveHolds: 0 };
      outcome = "stepped_at_finish";
    } else {
      next.consecutiveHolds = 0;
      outcome = "advance";
    }
    // What the user was prescribed going in, and what they get now: the
    // timeline's from → to. Holds are written too (that's the "why didn't
    // it move?" answer); an advance that doesn't move the bar this week
    // (a +5 every 2 weeks rule, off week) isn't a change, so no event.
    const before = resolvePrescribedWeight(exercise, new Map([[key, baseline]]), addDays(options.today, -1));
    const after = resolvePrescribedWeight(exercise, new Map([[key, next]]), options.today);
    const eventKind =
      outcome === "advance" ? (after > before ? "weekly_up" : null)
        : outcome === "stepped_at_finish" ? null
          : (outcome as "hold_missed_reps" | "hold_not_trained" | "deload");
    if (eventKind) {
      const reason = {
        weekly_up: `Trained it and hit your reps: up ${lbText(after - before)} lb`,
        hold_missed_reps: `Reps came up short last time: holding at ${lbText(after)} lb`,
        hold_not_trained: `Not trained since the last step: holding at ${lbText(after)} lb`,
        deload: `Reps short two weeks running: down 10% to ${lbText(after)} lb, building back up`,
      }[eventKind];
      writeProgressionEvent(db, batch, progressionEventDoc({
        userId,
        scope: options.today,
        kind: eventKind,
        exerciseName: baseline.exerciseName,
        date: options.today,
        fromLb: eventKind === "deload" ? resolvePrescribedWeight(exercise, new Map([[key, baseline]]), options.today) : before,
        toLb: after,
        reason,
        now: options.now,
      }));
    }
    baselines.set(key, next);
    // Optional fields a loaded baseline never had arrive as explicit
    // undefined; Firestore rejects those unless the client opted out, and
    // the emulator suite doesn't everywhere. Never write an undefined key.
    const doc = Object.fromEntries(Object.entries(next).filter(([, value]) => value !== undefined));
    batch.set(db.doc(exerciseBaselinePath(userId, key)), { ...doc, serverUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
    writes += 1;
    safeLogger.info("Progression gate evaluated", {
      event: "progression_gate",
      userId,
      outcome: `${outcome}:${key}`,
    });
  }
  if (writes > 0) await batch.commit();
}

// Housekeeping on the same rollover pass: dailyOverrides are date-keyed
// temporary changes that expire naturally (resolution is overrides[D] else
// days[weekdayOf(D)]), so past-dated keys are dead weight. Prune strictly
// past dates only — today's override is still live until midnight.
async function prunePastDailyOverrides(db: Firestore, userId: string, today: string) {
  const planRef = db.doc(workoutPlanPath(userId, "current"));
  const planSnap = await planRef.get();
  const overrides = planSnap.exists ? planSnap.data()?.dailyOverrides : undefined;
  if (!isRecord(overrides)) return;

  const deleteMarkers = Object.fromEntries(
    Object.keys(overrides)
      .filter((date) => date < today)
      .map((date) => [date, FieldValue.delete()]),
  );
  // An EXPLICITLY EMPTY map in set(merge:true) replaces the whole map —
  // when nothing is due for deletion, don't touch the field at all (same
  // rule as planAdjustments.ts's clear_overrides handling).
  if (Object.keys(deleteMarkers).length === 0) return;

  await planRef.set(
    {
      dailyOverrides: deleteMarkers,
      serverUpdatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}
