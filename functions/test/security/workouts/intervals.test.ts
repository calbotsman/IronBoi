import { describe, expect, it } from "vitest";
import { intervalFor, isTimedExercise } from "../../../src/workouts/exerciseCatalog.js";

// "HIIT Sprints (20s on/10s off)" was stored as 8 sets of 1 rep and run like
// a lift: a one-minute rest between "sets" (2026-12-02). An exercise named
// by its clock is timed rounds.
describe("interval exercises", () => {
  it("reads the clock out of the name", () => {
    expect(intervalFor("HIIT Sprints (20s on/10s off)")).toEqual({ workSec: 20, restSec: 10 });
    expect(intervalFor("Bike 30 on 30 off")).toEqual({ workSec: 30, restSec: 30 });
    expect(intervalFor("Tabata: 20 sec on, 10 sec off")).toEqual({ workSec: 20, restSec: 10 });
    expect(intervalFor("Rower 40 seconds on / 20 seconds off")).toEqual({ workSec: 40, restSec: 20 });
  });

  it("leaves everything else alone", () => {
    for (const name of ["Barbell Bench Press", "Plank", "Step-ups on a box", "Hands-off Push-ups", "Turn on 2 off"]) {
      expect(intervalFor(name), name).toBeUndefined();
    }
  });

  it("counts as timed, so its rounds are logged in seconds", () => {
    expect(isTimedExercise("HIIT Sprints (20s on/10s off)")).toBe(true);
    expect(isTimedExercise("Barbell Bench Press")).toBe(false);
  });
});
