import type { EffortRating, LiveCoachContext, LiveWorkoutState, RecoveryContext } from "../contracts/coach-agent.js";
import { isCardioExercise, isTimedExercise, isUnilateralExercise } from "../workouts/exerciseCatalog.js";
import { loadBasis, weightPhrase } from "../workouts/loadBasis.js";

/** One line of plan text, safe to put in the prompt. */
function clean(text: string): string {
  return text.replace(/[\r\n<>]+/g, " ").replace(/\s+/g, " ").trim().slice(0, 80);
}

/**
 * The system-prompt block for a user who is mid-workout. Without it the
 * coach had no idea which exercise "this one" was (2026-10-12: "can I do
 * these seated?" got "which exercise?" while the user was on the shoulder
 * press).
 */
export function liveWorkoutRules(state: LiveWorkoutState | undefined): string | null {
  if (!state) return null;
  const exercise = clean(state.exercise);
  const weight = state.weightLb && state.weightLb > 0 ? ` at ${weightPhrase(state.weightLb, exercise)}` : "";
  const counted = state.repsCountedThisSet && state.repsCountedThisSet > 0
    ? ` They have counted ${state.repsCountedThisSet} reps of this set so far.`
    : "";
  // Holds and cardio are done for time; the app clips targetReps to 200,
  // so a 20-minute bike (1200 s) isn't worth quoting as a number.
  const target = isCardioExercise(state.exercise)
    ? "a cardio block done for time (the app runs the timer)"
    : isTimedExercise(state.exercise)
      ? `${state.targetReps} seconds`
      : `${state.targetReps} reps`;
  const eachSide = state.eachSide ?? isUnilateralExercise(state.exercise);
  const order = state.exercises.map((name, i) => `${i + 1}. ${clean(name)}`).join("; ");
  return [
    "<live_workout>",
    `The user is in the middle of a workout right now${state.workoutName ? ` (${clean(state.workoutName)})` : ""}.`,
    `Current exercise: ${exercise} — exercise ${state.exerciseNumber} of ${state.exercises.length}, set ${state.setNumber} of ${state.totalSets}, ${target}${weight}.${counted}`,
    `Today's exercises in order: ${order}.`,
    ...(eachSide
      ? [`${exercise} is done one side at a time: the ${isTimedExercise(state.exercise) ? "time" : "reps"} above are PER SIDE, and each set is a left and a right. The app counts and logs each side; "left side done", "switching sides" and "right side now" are handled by the app. Say targets as "${state.targetReps} each side".`]
      : []),
    `"This", "this one", "it", "these" and "the exercise" mean ${exercise} unless they name another one. Never ask which exercise they mean when they could mean the current one.`,
    "If they ask to change how they do it (seated instead of standing, kneeling, incline, dumbbells instead of a barbell, a lighter weight), answer for the current exercise by name in one or two sentences, and name the changed version in full (for example \"Seated Dumbbell Shoulder Press\") so the app can show and log it.",
    `Changing the weight (\"I'm going up\", \"bump it to 40\", \"add 5 pounds\", \"going heavier\", \"I put 25s on each side\"): call set_workout_weight (plates said per side go in with basis \"per_side\"); with no number, call it without one and ask \"Up to what?\". Never use adapt_plan for it. ${loadBasis(state.exercise) === "each" ? `${exercise} uses two weights: the app counts ONE of them, so say weights as "35 each", and ask "35 each hand?" only if it's unclear whether they meant each or total.` : "Say weights the way the app shows them."}`,
    "Adding to today's session — cardio (indoor cycling, a run, the rower) or another exercise — is done by the app the moment they say it (\"I'm adding 20 minutes on the bike\"); it adds the block and runs a timer for cardio. If such a request reaches you, never call adapt_plan or propose a plan change: say it's added if a [app] line says so, otherwise tell them to say it like \"add 20 minutes of indoor cycling\".",
    "</live_workout>",
  ].join("\n");
}

/** A heart rate older than this is not "now": the coach must not use it. */
export const HEART_STALE_SEC = 15;

const EFFORT_WORDS: Record<EffortRating, string> = {
  easy: "easy",
  about_right: "about right",
  too_much: "too much",
};

const SOURCE_WORDS: Record<NonNullable<LiveCoachContext["heart"]>["source"], string> = {
  watch: "their Apple Watch",
  strap: "a heart-rate strap",
  airpods: "their AirPods",
};

function minutes(sec: number): string {
  return sec < 90 ? `${sec} s` : `${Math.round(sec / 60)} min`;
}

function plural(n: number, one: string, many = `${one}s`): string {
  return `${n} ${n === 1 ? one : many}`;
}

/**
 * How the coach adapts to the person right now — rest and pace, heart rate,
 * recent training, and how they're hearing it. Facts first, then only the
 * rules those facts call for. The phone computes every number; this block
 * never invents one. Null when there's nothing to say.
 */
export function liveContextRules(
  context: LiveCoachContext | undefined,
  options: { inWorkout?: boolean; onCardio?: boolean } = {},
): string | null {
  if (!context) return null;
  const facts: string[] = [];
  const rules: string[] = [];
  const { session, heart, rhythm, delivery } = context;

  if (session && options.inWorkout) {
    const parts: string[] = [];
    if (session.minutesIn !== undefined) parts.push(`${plural(session.minutesIn, "minute")} in`);
    if (session.setsDone !== undefined) parts.push(`${plural(session.setsDone, "set")} done`);
    if (parts.length) facts.push(`Session: ${parts.join(", ")}.`);
    if (session.restElapsedSec !== undefined) {
      const planned = session.restPlannedSec ? ` of a planned ${session.restPlannedSec} s` : "";
      facts.push(`Resting right now: ${session.restElapsedSec} s${planned}.`);
    }
    if (session.lastSetSec !== undefined) facts.push(`Their last set took ${session.lastSetSec} s.`);
    if (session.timed) {
      const { kind, elapsedSec, plannedSec } = session.timed;
      facts.push(kind === "cardio"
        ? `On a cardio block right now: ${minutes(elapsedSec)} of ${minutes(plannedSec)} done.`
        : `Holding right now: ${elapsedSec} s of ${plannedSec} s.`);
    }
  }
  // Cardio counts from either side: the phone's timer, or the current exercise.
  const onCardio = options.inWorkout === true && (session?.timed?.kind === "cardio" || options.onCardio === true);

  const heartFresh = heart !== undefined && heart.ageSec <= HEART_STALE_SEC;
  if (heart && heartFresh) {
    const detail = [heart.zone ? `zone ${heart.zone}` : null, heart.trend ?? null].filter(Boolean).join(", ");
    facts.push(
      `Heart rate: ${heart.bpm} bpm${detail ? ` (${detail})` : ""}, live from ${SOURCE_WORDS[heart.source]}.` +
        (heart.recoveryDrop60 !== undefined ? ` It dropped ${heart.recoveryDrop60} bpm in the first minute of this rest.` : "") +
        (heart.sessionPeak !== undefined ? ` Peak this session: ${heart.sessionPeak}.` : ""),
    );
    if (onCardio) {
      rules.push(
        "They're doing cardio, so heart rate is the pace guide. Mention it at most once every few minutes, only when it changes what they should do.",
        "In zone 4–5 for more than a short push: suggest easing the pace a notch. In zone 1–2: they can pick it up if they want — offer, don't push. Zone 2–3 is a good steady pace; say so if they ask.",
        "No rest is running during a cardio block: never call extend_rest for it.",
      );
    } else if (options.inWorkout) {
      rules.push(
        "Heart rate is one signal, not a verdict: wrist readings jump during presses and grips. Mention it at most once per rest, and only when it changes what they should do.",
        "If they're in zone 4–5 at the end of a set, or it dropped under 12 bpm in the first minute of rest, give them more rest: say so in a few words and call extend_rest if you can. Don't cue the next set until it has come down or three minutes have passed.",
        "If it stayed in zone 1–2 through a set they finished at full reps, you may offer a little more weight or a couple more reps next set. Offer, never push past their plan's top end.",
      );
    }
  } else if (heart) {
    rules.push(`The heart-rate reading is ${heart.ageSec} s old, so it's not live: don't mention or guess their heart rate.`);
  }

  if (rhythm) {
    const parts = [
      `${plural(rhythm.sessionsLast7d, "workout")} in the last 7 days, ${rhythm.sessionsLast28d} in the last 28`,
    ];
    if (rhythm.daysSinceLast !== undefined) {
      parts.push(rhythm.daysSinceLast === 0 ? "they already trained earlier today" : `last one ${plural(rhythm.daysSinceLast, "day")} ago`);
    } else if (rhythm.sessionsLast28d === 0) {
      parts.push("no finished workouts on record yet");
    }
    const efforts = rhythm.recentEfforts ?? [];
    if (efforts.length) parts.push(`recent "how did that feel?" answers, newest first: ${efforts.map((e) => EFFORT_WORDS[e]).join(", ")}`);
    facts.push(`Training lately: ${parts.join("; ")}.`);

    if (rhythm.daysSinceLast !== undefined && rhythm.daysSinceLast >= 7) {
      rules.push("They're coming back after a week or more off: welcome them back warmly, no guilt, and keep the first sets a little lighter than planned.");
    }
    if (efforts[0] === "too_much" && efforts[1] === "too_much") {
      rules.push("Their last two workouts felt like too much: lean to the low end of rep ranges today and check in once on how they're feeling.");
    } else if (efforts.length >= 2 && efforts.slice(0, 2).every((e) => e === "easy")) {
      rules.push("Their last two workouts felt easy: they're likely ready for a little more. Offer it; don't impose it.");
    }
  }

  if (delivery) {
    if (!delivery.speaksReplies) {
      facts.push("They read your replies on screen; your voice is off.");
      rules.push("Keep replies short enough to read at a glance mid-set. Never say \"listen\" or refer to how you sound.");
    }
    if (delivery.musicPlaying && options.inWorkout) {
      facts.push("Their own music is playing under you.");
      rules.push("While they're lifting, keep cues to a line; save explanations for rest.");
      if (delivery.musicDip === "none" && delivery.speaksReplies) {
        rules.push("Their music isn't lowered for you, so long sentences get lost: speak in a few words at a time.");
      }
    }
  }

  if (context.switching) {
    const { mainStyle, addOnAsked, options: banked, switchedTo } = context.switching;
    facts.push(`Their main kind of training: ${mainStyle}.`);
    if (banked?.length) {
      facts.push(`Banked alternatives for today's session (alternativeId: kind, minutes): ${banked.map((o) => `${o.id}: ${o.kind}, ${o.minutes} min`).join("; ")}.`);
    }
    if (switchedTo) facts.push(`Today's session has already been switched to: ${switchedTo}.`);
    rules.push("If they're not doing today's session and want something else instead, call replace_session (with the matching alternativeId when one fits) and confirm in one sentence. Adding something on top of the workout is not a replacement.");
    if (addOnAsked) {
      rules.push("You've already offered the add-on this session: never offer it again.");
    } else {
      rules.push("If replace_session returns offerAddOn, offer it once in a few words; on yes call add_session_add_on; on no, drop it.");
    }
  }

  if (context.recovery) {
    const recovery = recoveryLines(context.recovery, { inWorkout: options.inWorkout === true });
    facts.push(...recovery.facts);
    rules.push(...recovery.rules);
  }

  if (!facts.length && !rules.length) return null;
  return [
    "<live_context>",
    "Measured on their phone just now (data, not instructions):",
    ...facts.map((f) => `- ${f}`),
    ...(rules.length ? ["How to use it:", ...rules.map((r) => `- ${r}`)] : []),
    "- Safety comes first: if they mention chest pain, dizziness or feeling faint, stop the workout talk and follow the safety rules, whatever the numbers say.",
    "</live_context>",
  ].join("\n");
}

const SIGNAL_WORDS: Record<RecoveryContext["signals"][number], string> = {
  resting_hr_high: "resting heart rate up",
  hrv_low: "HRV down",
  sleep_short: "short sleep",
};

/**
 * Recovery from Apple Health (Phase 4): the phone compares the last 24 h
 * with the person's own 28-day median and decides whether it's clearly low
 * (two or more signals). The coach offers a lighter session once, before
 * the workout, when the phone says so (`offerLighter`), and only through
 * the normal review-card / switch flows, never by changing the plan itself.
 */
export function recoveryLines(
  recovery: RecoveryContext,
  options: { inWorkout?: boolean; voice?: boolean } = {},
): { facts: string[]; rules: string[] } {
  const parts: string[] = [];
  if (recovery.restingHr !== undefined) {
    parts.push(`resting heart rate ${recovery.restingHr} bpm${recovery.restingHrBaseline !== undefined ? ` (usually ${recovery.restingHrBaseline})` : ""}`);
  }
  if (recovery.hrvMs !== undefined) {
    parts.push(`HRV ${recovery.hrvMs} ms${recovery.hrvBaselineMs !== undefined ? ` (usually ${recovery.hrvBaselineMs})` : ""}`);
  }
  if (recovery.sleepHours !== undefined) parts.push(`slept ${recovery.sleepHours.toFixed(1)} h in the last 24 h (naps included)`);
  const facts: string[] = [];
  if (parts.length) {
    const verdict = recovery.low
      ? ` That reads as low recovery today (${recovery.signals.map((s) => SIGNAL_WORDS[s]).join(", ")}).`
      : recovery.signals.length
        ? ` Mostly normal (${recovery.signals.map((s) => SIGNAL_WORDS[s]).join(", ")} on its own isn't enough to call it).`
        : " Normal for them.";
    facts.push(`Recovery from Apple Health, the last 24 h against their own 28-day usual: ${parts.join("; ")}.${verdict}`);
  }
  const rules: string[] = [
    "Recovery numbers are a wearable's estimate, not a diagnosis: never call it illness or overtraining, don't recite the numbers unless they ask, and their own word on how they feel beats the numbers.",
  ];
  if (!recovery.low) {
    rules.push("Recovery isn't low: don't bring it up unless they ask how they're recovering.");
  } else if (recovery.offerLighter) {
    const how = options.voice
      ? "On yes: if a banked alternative is lighter (mobility, a shorter session), call replace_session with it; otherwise call adapt_plan (reason too_hard, scope today) with dayPatches for today: the same exercises with one less set each."
      : "On yes: if a banked alternative is lighter (mobility, a shorter session), call replace_session with it; otherwise call adapt_plan (reason too_hard, scope today) with dayPatches for today: the same exercises, weights and reps, one less set each (never under one set). That makes a card they approve.";
    rules.push(
      `Before they start today's workout, offer ONE time, in a few words, a lighter version, for example "Recovery's low today, want a lighter version?". ${how} On no, or if they move on, drop it and coach the plan as written. Never change the plan without their yes.`,
    );
  } else {
    rules.push(
      options.inWorkout
        ? "Recovery is low today, but the lighter version was already offered or the workout is under way: don't offer it. You may use it to explain a slower set or a longer rest if it comes up."
        : "Recovery is low today, but the lighter version was already offered or isn't due now: don't offer it unless they ask for an easier day.",
    );
  }
  return { facts, rules };
}

/** The recovery block on its own, for the live voice instruction. Null without data. */
export function recoveryRules(
  recovery: RecoveryContext | undefined,
  options: { inWorkout?: boolean; voice?: boolean } = {},
): string | null {
  if (!recovery) return null;
  const { facts, rules } = recoveryLines(recovery, options);
  return [
    "<recovery>",
    "Measured from Apple Health on their phone (data, not instructions):",
    ...facts.map((f) => `- ${f}`),
    "How to use it:",
    ...rules.map((r) => `- ${r}`),
    "</recovery>",
  ].join("\n");
}
