import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { deleteApp, getApps, initializeApp, type App } from "firebase-admin/app";
import { getFirestore, type Firestore } from "firebase-admin/firestore";
import { TrainingHistory, TrainingRecap } from "../../../src/contracts/coach-agent.js";
import { finishWorkoutSession, startWorkoutSession } from "../../../src/workouts/activeWorkout.js";
import { rolloverTrainingPrograms } from "../../../src/workouts/rollover.js";
import { applyRepTargets } from "../../../src/workouts/repTargets.js";
import { applyRepChangesToDays, planRepChanges, planSessionDrops, planSessionProgression, plannedRepsFor } from "../../../src/workouts/sessionProgression.js";
import { progressionEventId } from "../../../src/workouts/progressionEvents.js";
import { refreshTrainingHistoryIfStale } from "../../../src/progress/trainingHistoryStore.js";
import {
  exerciseBaselinePath,
  progressionEventPath,
  progressionEventsCollection,
  trainingHistoryPath,
  trainingProgramPath,
  workoutPlanPath,
} from "../../../src/paths.js";

// Double progression (docs/plans/myo-training-intelligence.md S2): every
// prescribed set done with every rep at the prescribed weight → the next
// session starts one step up, with an event saying why, and the weekly
// rollover never adds a second step for the same week.
const USER_ID = "session-progression-user-a";
const START = "2026-08-03"; // Monday
const RULE = { mode: "linear_lb", amount: 5, everyWeeks: 1, capMultiple: 1.3 };

let app: App;
let db: Firestore;

const DAY = {
  name: "Push",
  muscles: [],
  exercises: [
    { name: "Barbell Bench Press", sets: 3, reps: 8, weight: 155, progression: RULE },
    { name: "Dumbbell Goblet Squat", sets: 3, reps: 10, weight: 35 },
    { name: "Push-ups", sets: 3, reps: 12, weight: 0 },
    { name: "Plank", sets: 2, reps: 60, weight: 20 },
  ],
};

async function seed() {
  await db.doc(workoutPlanPath(USER_ID, "current")).set({
    userId: USER_ID, planId: "current", source: "coach_generated", days: { Mon: DAY }, updatedAt: `${START}T00:00:00.000Z`,
  });
  await db.doc(trainingProgramPath(USER_ID)).set({
    userId: USER_ID, programId: "current", startDate: START,
    weeks: [0, 1, 2, 3].map((weekIndex) => ({ weekIndex, days: { Mon: DAY } })),
    activeWeekIndex: 0, source: "coach_generated", updatedAt: `${START}T00:00:00.000Z`,
  });
}

// Starts and finishes Monday's session on `date`; `reps(name)` says how many
// reps each set of that exercise got (default: the target).
async function train(date: string, reps: (name: string, target: number, setIndex: number) => number = (_name, target) => target) {
  const session = await startWorkoutSession(
    db, USER_ID,
    { dayKey: "Mon", planId: "current", startedAt: `${date}T12:00:00.000Z`, clientDate: date, sessionId: `${date}_mon` },
    {},
  );
  const result = await finishWorkoutSession(db, USER_ID, {
    sessionId: session.sessionId,
    completedAt: `${date}T13:00:00.000Z`,
    clientDate: date,
    exercises: session.exercises.map((exercise) => ({
      ...exercise,
      completedSets: exercise.completedSets.map((set) => ({ ...set, completed: true, reps: reps(exercise.name, exercise.targetReps, set.setIndex) })),
    })),
  });
  return { session, result };
}

const anchor = async (key: string) => (await db.doc(exerciseBaselinePath(USER_ID, key)).get()).data();
const planWeight = async (index: number) =>
  (await db.doc(workoutPlanPath(USER_ID, "current")).get()).data()?.days.Mon.exercises[index].weight as number;

describe("session progression", () => {
  beforeAll(() => {
    app = getApps()[0] ?? initializeApp({ projectId: "demo-ironboi-security" });
    db = getFirestore(app);
    try { db.settings({ ignoreUndefinedProperties: true }); } catch { /* already applied */ }
  });
  beforeEach(async () => { await db.recursiveDelete(db.doc(`users/${USER_ID}`)); });
  afterAll(async () => { await Promise.all(getApps().map((a) => deleteApp(a))); });

  it("every rep hit → next session one step up, with a session_up event and the plan updated", async () => {
    await seed();
    const { result } = await train(START);
    expect(await anchor("barbell_bench_press")).toMatchObject({ anchorWeightLb: 160, anchorDate: START, source: "user_session" });
    // No rule on the dumbbell lift: the default 5 lb step.
    expect(await anchor("dumbbell_goblet_squat")).toMatchObject({ anchorWeightLb: 40 });
    expect(await planWeight(0)).toBe(160);
    expect(await planWeight(1)).toBe(40);

    const event = (await db.doc(progressionEventPath(USER_ID, progressionEventId(`${START}_mon`, "session_up", "barbell_bench_press"))).get()).data();
    expect(event).toMatchObject({ kind: "session_up", fromLb: 155, toLb: 160, date: START, reason: "All 3×8 hit at 155 lb" });

    // The finish result: the journey recap stays as it was, the new one beside it.
    expect(result.recap).toBeDefined();
    expect(TrainingRecap.safeParse(result.trainingRecap).success).toBe(true);
    expect(result.trainingRecap?.nextWeights).toEqual([
      { exerciseName: "Barbell Bench Press", fromLb: 155, toLb: 160, reason: "All 3×8 hit at 155 lb" },
      { exerciseName: "Dumbbell Goblet Squat", fromLb: 35, toLb: 40, reason: "All 3×10 hit at 35 lb" },
    ]);

    // The next session is prescribed the new weight.
    const next = await startWorkoutSession(
      db, USER_ID, { dayKey: "Mon", planId: "current", startedAt: "2026-08-05T12:00:00.000Z", clientDate: "2026-08-05" }, {},
    );
    expect(next.exercises[0].targetWeight).toBe(160);
  });

  it("missed reps → no change; bodyweight and timed work never step", async () => {
    await seed();
    await train(START, (name, target) => (name === "Barbell Bench Press" ? target - 2 : target));
    expect(await anchor("barbell_bench_press")).toMatchObject({ anchorWeightLb: 155, source: "plan_seed" });
    expect(await anchor("dumbbell_goblet_squat")).toMatchObject({ anchorWeightLb: 40 });
    expect(await anchor("push_ups")).toBeUndefined();
    expect(await anchor("plank")).toBeUndefined();
    const kinds = (await db.collection(progressionEventsCollection(USER_ID)).get()).docs.map((doc) => `${doc.data().kind}:${doc.data().exerciseKey}`);
    expect(kinds.sort()).toEqual(["session_up:dumbbell_goblet_squat"]);
  });

  it("no double step: the weekly rollover a week later keeps the session's step", async () => {
    await seed();
    await train(START);
    await rolloverTrainingPrograms(db, "2026-08-10");
    expect(await planWeight(0)).toBe(160);
    expect(await anchor("barbell_bench_press")).toMatchObject({ anchorWeightLb: 160, anchorDate: "2026-08-10", holdWeeks: 0 });

    // Untrained week: a hold, written as an event.
    await rolloverTrainingPrograms(db, "2026-08-17");
    expect(await planWeight(0)).toBe(160);
    const hold = (await db.doc(progressionEventPath(USER_ID, progressionEventId("2026-08-17", "hold_not_trained", "barbell_bench_press"))).get()).data();
    expect(hold).toMatchObject({ fromLb: 160, toLb: 160, kind: "hold_not_trained" });

    // Trained again with every rep: one more step, still never two.
    await train("2026-08-17");
    await rolloverTrainingPrograms(db, "2026-08-24");
    expect(await planWeight(0)).toBe(165);
  });

  it("a retried finish neither steps twice nor duplicates events", async () => {
    await seed();
    const { session } = await train(START);
    await finishWorkoutSession(db, USER_ID, {
      sessionId: session.sessionId,
      completedAt: `${START}T13:00:00.000Z`,
      clientDate: START,
      exercises: session.exercises.map((exercise) => ({
        ...exercise,
        completedSets: exercise.completedSets.map((set) => ({ ...set, completed: true })),
      })),
    });
    expect(await anchor("barbell_bench_press")).toMatchObject({ anchorWeightLb: 160 });
    const events = await db.collection(progressionEventsCollection(USER_ID)).get();
    expect(events.size).toBe(2);
    expect(events.docs.map((doc) => doc.id).sort()).toEqual([
      `${START}_mon_session_up_barbell_bench_press`,
      `${START}_mon_session_up_dumbbell_goblet_squat`,
    ]);
  });

  it("a lift worked at a different weight gets a changed_in_workout event and steps from what was lifted", async () => {
    await seed();
    const session = await startWorkoutSession(
      db, USER_ID, { dayKey: "Mon", planId: "current", startedAt: `${START}T12:00:00.000Z`, clientDate: START, sessionId: `${START}_mon` }, {},
    );
    const result = await finishWorkoutSession(db, USER_ID, {
      sessionId: session.sessionId,
      completedAt: `${START}T13:00:00.000Z`,
      clientDate: START,
      exercises: session.exercises.map((exercise) => ({
        ...exercise,
        completedSets: exercise.completedSets.map((set) => ({
          ...set, completed: true, ...(exercise.name === "Dumbbell Goblet Squat" ? { weight: 40 } : {}),
        })),
      })),
    });
    const changed = (await db.doc(progressionEventPath(USER_ID, progressionEventId(`${START}_mon`, "changed_in_workout", "dumbbell_goblet_squat"))).get()).data();
    expect(changed).toMatchObject({ fromLb: 35, toLb: 40 });
    expect(await anchor("dumbbell_goblet_squat")).toMatchObject({ anchorWeightLb: 45 });
    // The "keep 40?" card would pull the new anchor back down: not offered.
    expect(result.baselineSuggestions).toEqual([]);
  });

  // Reps that change what comes next: a target you changed is kept; a
  // target you kept and came up well short on means one step lighter.
  it("a rep target changed in the workout becomes the plan's, at the same weight", async () => {
    await seed();
    const session = await startWorkoutSession(
      db, USER_ID, { dayKey: "Mon", planId: "current", startedAt: `${START}T12:00:00.000Z`, clientDate: START, sessionId: `${START}_mon` }, {},
    );
    const result = await finishWorkoutSession(db, USER_ID, {
      sessionId: session.sessionId,
      completedAt: `${START}T13:00:00.000Z`,
      clientDate: START,
      exercises: session.exercises.map((exercise) => {
        const reps = exercise.name === "Dumbbell Goblet Squat" ? 6 : exercise.targetReps;
        return { ...exercise, targetReps: reps, completedSets: exercise.completedSets.map((set) => ({ ...set, completed: true, reps })) };
      }),
    });

    const plan = (await db.doc(workoutPlanPath(USER_ID, "current")).get()).data();
    expect(plan?.days.Mon.exercises[1]).toMatchObject({ name: "Dumbbell Goblet Squat", reps: 6, weight: 35 });
    // Nothing else on the day moved.
    expect(plan?.days.Mon.exercises[2]).toMatchObject({ name: "Push-ups", reps: 12 });
    const program = (await db.doc(trainingProgramPath(USER_ID)).get()).data();
    expect(program?.weeks.map((week: { days: { Mon: typeof DAY } }) => week.days.Mon.exercises[1].reps)).toEqual([6, 6, 6, 6]);
    // Fewer reps hit is not a reason to add weight.
    expect(await anchor("dumbbell_goblet_squat")).toBeUndefined();
    expect(TrainingRecap.safeParse(result.trainingRecap).success).toBe(true);
    expect(result.trainingRecap?.nextReps).toEqual([{ exerciseName: "Dumbbell Goblet Squat", fromReps: 10, toReps: 6 }]);

    const next = await startWorkoutSession(
      db, USER_ID, { dayKey: "Mon", planId: "current", startedAt: "2026-08-05T12:00:00.000Z", clientDate: "2026-08-05" }, {},
    );
    expect(next.exercises[1]).toMatchObject({ targetReps: 6, targetWeight: 35 });
  });

  it("a rep change survives a retried finish and is not rewarded by the weekly step", async () => {
    await seed();
    const session = await startWorkoutSession(
      db, USER_ID, { dayKey: "Mon", planId: "current", startedAt: `${START}T12:00:00.000Z`, clientDate: START, sessionId: `${START}_mon` }, {},
    );
    // The bench has a +5 lb a week rule. Its target is cut from 8 to 5, and hit.
    const finish = () => finishWorkoutSession(db, USER_ID, {
      sessionId: session.sessionId,
      completedAt: `${START}T13:00:00.000Z`,
      clientDate: START,
      exercises: session.exercises.map((exercise) => {
        const reps = exercise.name === "Barbell Bench Press" ? 5 : exercise.targetReps;
        return { ...exercise, targetReps: reps, completedSets: exercise.completedSets.map((set) => ({ ...set, completed: true, reps })) };
      }),
    });
    const first = await finish();
    // The plan now reads 5; the second finish must still see "8 was asked".
    const second = await finish();
    for (const result of [first, second]) {
      expect(result.trainingRecap?.nextReps).toEqual([{ exerciseName: "Barbell Bench Press", fromReps: 8, toReps: 5 }]);
      // The squat steps on the first finish only; the bench on neither.
      expect(result.trainingRecap?.nextWeights.map((next) => next.exerciseName)).not.toContain("Barbell Bench Press");
    }
    expect(await anchor("barbell_bench_press")).toMatchObject({ anchorWeightLb: 155, source: "plan_seed" });
    const benchKinds = async () => (await db.collection(progressionEventsCollection(USER_ID)).get()).docs
      .filter((doc) => doc.data().exerciseKey === "barbell_bench_press").map((doc) => doc.data().kind);
    expect(await benchKinds()).toEqual(["reps_changed"]);

    // A week on: five easy reps are not eight hit. No weekly step.
    await rolloverTrainingPrograms(db, new Date("2026-08-10T00:30:00.000Z"));
    expect(await benchKinds()).toEqual(["reps_changed"]);
    expect((await anchor("barbell_bench_press"))?.anchorWeightLb).toBe(155);
    expect(await planWeight(0)).toBe(155);
  });

  it("a reduced day's numbers never reach the plan, whatever day it is finished on", async () => {
    await seed();
    // Wednesday carries a dated light day; it is done a day early, on Tuesday.
    const light = { ...DAY, exercises: DAY.exercises.map((exercise) => ({ ...exercise, reps: Math.max(1, exercise.reps - 4), weight: Math.round(exercise.weight * 0.6) })) };
    await db.doc(workoutPlanPath(USER_ID, "current")).set({ days: { Wed: DAY }, dailyOverrides: { "2026-08-05": light } }, { merge: true });
    const session = await startWorkoutSession(
      db, USER_ID, { dayKey: "Wed", planId: "current", startedAt: "2026-08-04T12:00:00.000Z", clientDate: "2026-08-04" }, {},
    );
    expect(session.exercises[0].targetReps).toBe(4);
    const result = await finishWorkoutSession(db, USER_ID, {
      sessionId: session.sessionId,
      completedAt: "2026-08-04T13:00:00.000Z",
      clientDate: "2026-08-04",
      exercises: session.exercises.map((exercise) => ({
        ...exercise,
        completedSets: exercise.completedSets.map((set) => ({ ...set, completed: true, reps: 2 })),
      })),
    });
    expect(result.repSuggestions).toEqual([]);
    expect(result.trainingRecap?.nextReps).toBeUndefined();
    const plan = (await db.doc(workoutPlanPath(USER_ID, "current")).get()).data();
    expect(plan?.days.Wed.exercises[0]).toMatchObject({ reps: 8, weight: 155 });
    expect((await db.collection(progressionEventsCollection(USER_ID)).get()).docs.map((doc) => doc.data().kind)
      .filter((kind) => kind === "deload" || kind === "reps_changed")).toEqual([]);
  });

  it("well short of a target you kept → one step lighter next time, and the weekly gate leaves it there", async () => {
    await seed();
    // Fading set to set (6, 5, 4), not settling on one count: too heavy.
    const { result } = await train(START, (name, target, setIndex) => (name === "Barbell Bench Press" ? 6 - setIndex : target));
    expect(result.repSuggestions).toEqual([]);
    expect(await anchor("barbell_bench_press")).toMatchObject({ anchorWeightLb: 150, anchorDate: START, source: "user_session" });
    expect(await planWeight(0)).toBe(150);
    const event = (await db.doc(progressionEventPath(USER_ID, progressionEventId(`${START}_mon`, "deload", "barbell_bench_press"))).get()).data();
    expect(event).toMatchObject({ kind: "deload", fromLb: 155, toLb: 150, reason: "Got 6 of 8 at 155 lb: one step lighter next time" });
    expect(result.trainingRecap?.nextWeights).toContainEqual(
      { exerciseName: "Barbell Bench Press", fromLb: 155, toLb: 150, reason: "Got 6 of 8 at 155 lb: one step lighter next time" },
    );
    // The reps stay the plan's.
    expect((await db.doc(workoutPlanPath(USER_ID, "current")).get()).data()?.days.Mon.exercises[0].reps).toBe(8);

    // A week on, the rollover neither holds nor deloads on the same miss.
    await rolloverTrainingPrograms(db, new Date("2026-08-10T00:30:00.000Z"));
    const kinds = (await db.collection(progressionEventsCollection(USER_ID)).get()).docs
      .filter((doc) => doc.data().exerciseKey === "barbell_bench_press").map((doc) => doc.data().kind);
    expect(kinds).toEqual(["deload"]);
    expect((await anchor("barbell_bench_press"))?.consecutiveHolds ?? 0).toBe(0);
  });

  it("stopping on the same count set after set is asked about, and kept only on a yes", async () => {
    await seed();
    // 7, 7, 7 where the plan said 10; the bench stopped at 5 each set (well short).
    const { session, result } = await train(START, (name, target) =>
      name === "Dumbbell Goblet Squat" ? 7 : name === "Barbell Bench Press" ? 5 : target);
    expect(result.repSuggestions).toEqual([
      { exerciseName: "Barbell Bench Press", fromReps: 8, toReps: 5 },
      { exerciseName: "Dumbbell Goblet Squat", fromReps: 10, toReps: 7 },
    ]);
    // Asked, so nothing moved: not the reps, and not the weight either.
    const before = (await db.doc(workoutPlanPath(USER_ID, "current")).get()).data();
    expect(before?.days.Mon.exercises[0]).toMatchObject({ reps: 8, weight: 155 });
    expect(before?.days.Mon.exercises[1]).toMatchObject({ reps: 10, weight: 35 });
    expect((await db.collection(progressionEventsCollection(USER_ID)).get()).docs.map((doc) => doc.data().kind)).toEqual([]);

    // The user keeps one. A count the sets didn't end on is skipped; a lift
    // that wasn't in the session is refused.
    const kept = await applyRepTargets(db, USER_ID, {
      sessionId: session.sessionId,
      reps: [{ exerciseName: "Dumbbell Goblet Squat", reps: 7 }, { exerciseName: "Push-ups", reps: 3 }],
    });
    expect(kept).toMatchObject({ applied: ["Dumbbell Goblet Squat"], skipped: 1 });
    const plan = (await db.doc(workoutPlanPath(USER_ID, "current")).get()).data();
    expect(plan?.days.Mon.exercises[1]).toMatchObject({ reps: 7, weight: 35 });
    expect(plan?.days.Mon.exercises[0]).toMatchObject({ reps: 8, weight: 155 });
    expect(plan?.days.Mon.exercises[2]).toMatchObject({ reps: 12 });
    const program = (await db.doc(trainingProgramPath(USER_ID)).get()).data();
    expect(program?.weeks.map((week: { days: { Mon: typeof DAY } }) => week.days.Mon.exercises[1].reps)).toEqual([7, 7, 7, 7]);
    await expect(applyRepTargets(db, USER_ID, { sessionId: session.sessionId, reps: [{ exerciseName: "Cable Fly", reps: 7 }] }))
      .rejects.toThrow("rep_target_not_in_session");
    // History gets the reason, at the weight it was done at.
    const keptEvent = (await db.doc(progressionEventPath(USER_ID, progressionEventId(session.sessionId, "reps_changed", "dumbbell_goblet_squat"))).get()).data();
    expect(keptEvent).toMatchObject({ kind: "reps_changed", fromLb: 35, toLb: 35, reason: "Reps changed from 10 to 7; weight stays" });

    const next = await startWorkoutSession(
      db, USER_ID, { dayKey: "Mon", planId: "current", startedAt: "2026-08-05T12:00:00.000Z", clientDate: "2026-08-05" }, {},
    );
    expect(next.exercises[1]).toMatchObject({ targetReps: 7, targetWeight: 35 });
  });

  it("going over the target every set is asked about too, and the weight waits for the answer", async () => {
    await seed();
    const { result } = await train(START, (name, target) => (name === "Dumbbell Goblet Squat" ? 14 : target));
    expect(result.repSuggestions).toEqual([{ exerciseName: "Dumbbell Goblet Squat", fromReps: 10, toReps: 14 }]);
    expect(await anchor("dumbbell_goblet_squat")).toBeUndefined();
    expect(await planWeight(1)).toBe(35);
    // The bench hit its eights and steps as before.
    expect(await anchor("barbell_bench_press")).toMatchObject({ anchorWeightLb: 160 });
  });

  it("rep rules, pure: a little short holds, a changed target isn't a miss, a reduced day changes nothing", () => {
    const lift = (targetReps: number, reps: number[], name = "Barbell Bench Press", weight = 155) => ({
      exerciseIndex: 0, name, targetSets: reps.length, targetReps, targetWeight: weight, exerciseDone: true,
      completedSets: reps.map((count, setIndex) => ({ setIndex, completed: true, reps: count, weight })),
    });
    const plannedReps = plannedRepsFor({ Mon: DAY }, "Mon");
    expect(plannedReps.get("barbell_bench_press")).toBe(8);
    const drops = (exercise: ReturnType<typeof lift>) =>
      planSessionDrops({ exercises: [exercise], planDays: { Mon: DAY }, baselines: new Map(), date: START, plannedReps });

    // 6 of 8 is three quarters: a hold, not a drop. One set that got there isn't a drop either.
    expect(drops(lift(8, [6, 6, 6]))).toEqual([]);
    expect(drops(lift(8, [8, 4, 4]))).toEqual([]);
    expect(drops(lift(8, [5, 5, 5]))).toEqual([expect.objectContaining({ fromLb: 155, toLb: 150 })]);
    // One set proves little, even when it was the lift's only set left
    // (swapped out after a bad first set).
    expect(drops({ ...lift(8, [3]), targetSets: 3 })).toEqual([]);
    expect(drops(lift(8, [3]))).toEqual([]);
    // Loaded heavier than prescribed on every set: that's the weight card's question.
    const heavier = lift(8, [4, 3, 3]);
    expect(drops({ ...heavier, completedSets: heavier.completedSets.map((set) => ({ ...set, weight: 175 })) })).toEqual([]);
    // Target changed to 5 and done: a rep change, never a drop or a step up.
    const changed = lift(5, [5, 5, 5]);
    expect(drops(changed)).toEqual([]);
    expect(planRepChanges({ exercises: [changed], plannedReps })).toEqual([
      { exerciseName: "Barbell Bench Press", exerciseKey: "barbell_bench_press", fromReps: 8, toReps: 5 },
    ]);
    expect(planSessionProgression({ exercises: [changed], planDays: { Mon: DAY }, baselines: new Map(), date: START, plannedReps })).toEqual([]);
    // More reps than planned, all hit: the reps stay and the weight still steps.
    const more = lift(10, [10, 10, 10]);
    expect(planRepChanges({ exercises: [more], plannedReps })).toEqual([expect.objectContaining({ fromReps: 8, toReps: 10 })]);
    expect(planSessionProgression({ exercises: [more], planDays: { Mon: DAY }, baselines: new Map(), date: START, plannedReps }))
      .toEqual([expect.objectContaining({ toLb: 160 })]);
    // Timed work counts seconds, and a lift not on the day has no plan to change.
    expect(planRepChanges({ exercises: [lift(45, [45, 45], "Plank", 20), lift(12, [12], "Cable Fly", 30)], plannedReps })).toEqual([]);

    // Only entries that still read the old number move.
    const days = { Mon: DAY, Thu: { ...DAY, exercises: [{ name: "Barbell Bench Press", sets: 5, reps: 5, weight: 165 }] } };
    const patched = applyRepChangesToDays(days, [{ exerciseName: "Barbell Bench Press", exerciseKey: "barbell_bench_press", fromReps: 8, toReps: 6 }]);
    expect(patched.changed).toBe(true);
    expect(patched.days.Mon.exercises[0].reps).toBe(6);
    expect(patched.days.Thu).toBe(days.Thu);
  });

  it("a reduced day (a ramp override) never earns a step", () => {
    const ups = planSessionProgression({
      exercises: [{
        exerciseIndex: 0, name: "Barbell Bench Press", targetSets: 3, targetReps: 8, targetWeight: 80, exerciseDone: true,
        completedSets: [0, 1, 2].map((setIndex) => ({ setIndex, completed: true, reps: 8, weight: 80 })),
      }],
      planDays: { Mon: DAY },
      baselines: new Map(),
      date: START,
    });
    expect(ups).toEqual([]);
  });

  it("one automatic step per lift per 7 days", () => {
    const finished = [{
      exerciseIndex: 0, name: "Barbell Bench Press", targetSets: 3, targetReps: 8, targetWeight: 160, exerciseDone: true,
      completedSets: [0, 1, 2].map((setIndex) => ({ setIndex, completed: true, reps: 8, weight: 160 })),
    }];
    const stepped = new Map([["barbell_bench_press", {
      userId: USER_ID, exerciseKey: "barbell_bench_press", exerciseName: "Barbell Bench Press",
      anchorWeightLb: 160, anchorDate: START, source: "user_session" as const, updatedAt: `${START}T13:00:00.000Z`,
    }]]);
    const plan = { Mon: { ...DAY, exercises: [{ ...DAY.exercises[0], weight: 160 }] } };
    // Three days after the last step: held.
    expect(planSessionProgression({ exercises: finished, planDays: plan, baselines: stepped, date: "2026-08-07" })).toEqual([]);
    // A week later (the weekly rule now prescribes 165), all reps at 165: steps again.
    const weekLater = [{ ...finished[0], targetWeight: 165,
      completedSets: [0, 1, 2].map((setIndex) => ({ setIndex, completed: true, reps: 8, weight: 165 })) }];
    expect(planSessionProgression({ exercises: weekLater, planDays: plan, baselines: stepped, date: "2026-08-11" })
      .map((up) => up.toLb)).toEqual([170]);
  });

  it("a kettlebell lift never steps by itself: the next bell is a big jump", () => {
    const kbDay = { name: "Legs", muscles: [], exercises: [{ name: "KB Goblet Squat", sets: 3, reps: 10, weight: 35 }] };
    const ups = planSessionProgression({
      exercises: [{
        exerciseIndex: 0, name: "KB Goblet Squat", targetSets: 3, targetReps: 10, targetWeight: 35, exerciseDone: true,
        completedSets: [0, 1, 2].map((setIndex) => ({ setIndex, completed: true, reps: 10, weight: 35 })),
      }],
      planDays: { Mon: kbDay },
      baselines: new Map(),
      date: START,
    });
    expect(ups).toEqual([]);
  });

  it("rebuilds the training history doc at finish, and lazily when the day changes", async () => {
    await seed();
    await train(START);
    const stored = (await db.doc(trainingHistoryPath(USER_ID)).get()).data();
    expect(TrainingHistory.safeParse({ ...stored, serverUpdatedAt: undefined }).success).toBe(false); // extra key on the doc
    const { serverUpdatedAt: _stamp, ...doc } = stored ?? {};
    const history = TrainingHistory.parse(doc);
    expect(history.today).toBe(START);
    expect(history.lifts.find((lift) => lift.exerciseKey === "barbell_bench_press")).toMatchObject({ currentLb: 160, startLb: 155 });

    const same = await refreshTrainingHistoryIfStale(db, USER_ID, START, new Date(`${START}T13:10:00.000Z`));
    expect(same.rebuilt).toBe(false);
    const nextDay = await refreshTrainingHistoryIfStale(db, USER_ID, "2026-08-04", new Date("2026-08-04T09:00:00.000Z"));
    expect(nextDay.rebuilt).toBe(true);
    expect((await db.doc(trainingHistoryPath(USER_ID)).get()).data()?.today).toBe("2026-08-04");
  });
});
