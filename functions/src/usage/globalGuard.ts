// One switch and one daily ceiling for everything that spends money, across
// all accounts. Per-user caps don't help when the problem is many accounts
// (or one bug), and before this the only way to stop spend was a deploy.
//
// ops/paidCalls (edit it in the Firebase console; no deploy needed, picked
// up within a minute):
//   enabled               false pauses every paid call for everyone
//   maxCoachTurnsPerDay   coach replies across all users, per UTC day
//   maxLiveMintsPerDay    live voice sessions started across all users
//   maxTtsCharsPerDay     characters of coach speech synthesized
// Missing fields use the defaults below. Counts live at ops/usage-{date}.
//
// Fails open: if the switch can't be read the call goes ahead. A Firestore
// blip must not take the coach away from everyone.

import type { Firestore } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import { HttpsError } from "firebase-functions/v2/https";
import { safeLogger } from "../logging/safeLogger.js";
import { todayUtcDateKey } from "./cap.js";

export type PaidKind = "coachTurns" | "liveMints" | "ttsChars";

export const GLOBAL_DAILY_DEFAULTS: Record<PaidKind, number> = {
  coachTurns: 5_000,
  liveMints: 300,
  ttsChars: 1_500_000,
};

const LIMIT_FIELD: Record<PaidKind, string> = {
  coachTurns: "maxCoachTurnsPerDay",
  liveMints: "maxLiveMintsPerDay",
  ttsChars: "maxTtsCharsPerDay",
};

export const paidCallsConfigPath = "ops/paidCalls";
export const globalUsagePath = (dateKey: string) => `ops/usage-${dateKey}`;

type Config = { enabled: boolean; limits: Record<PaidKind, number> };
const CONFIG_TTL_MS = 60_000;
let cached: { at: number; config: Config } | undefined;

/** For tests: forget the cached switch. */
export function resetPaidCallsCache() {
  cached = undefined;
}

export function parsePaidCallsConfig(data: FirebaseFirestore.DocumentData | undefined): Config {
  const limit = (kind: PaidKind) => {
    const raw = data?.[LIMIT_FIELD[kind]];
    return typeof raw === "number" && Number.isFinite(raw) && raw >= 0 ? raw : GLOBAL_DAILY_DEFAULTS[kind];
  };
  return {
    enabled: data?.enabled !== false,
    limits: { coachTurns: limit("coachTurns"), liveMints: limit("liveMints"), ttsChars: limit("ttsChars") },
  };
}

/**
 * Call before spending. Throws "paid_calls_paused" when the switch is off
 * and "global_daily_limit" when today's total for `kind` is used up;
 * otherwise counts `amount` and returns.
 */
export async function assertPaidCallsOpen(db: Firestore, kind: PaidKind, amount = 1, now = new Date()): Promise<void> {
  let config: Config;
  let used: number;
  try {
    if (!cached || now.getTime() - cached.at > CONFIG_TTL_MS || now.getTime() < cached.at) {
      const snap = await db.doc(paidCallsConfigPath).get();
      cached = { at: now.getTime(), config: parsePaidCallsConfig(snap.exists ? snap.data() : undefined) };
    }
    config = cached.config;
    if (config.enabled) {
      const ref = db.doc(globalUsagePath(todayUtcDateKey(now)));
      used = await db.runTransaction(async (transaction) => {
        const snap = await transaction.get(ref);
        const before = (snap.get(kind) as number | undefined) ?? 0;
        if (before + amount <= config.limits[kind]) {
          transaction.set(ref, { [kind]: FieldValue.increment(amount), serverUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
        }
        return before;
      });
    } else {
      used = 0;
    }
  } catch (error) {
    safeLogger.warn("Global paid-call guard failed open", {
      event: "global_guard_failed",
      errorDetail: error instanceof Error ? error.message.slice(0, 200) : "unknown_error",
    });
    return;
  }
  if (!config.enabled) throw new HttpsError("unavailable", "paid_calls_paused");
  if (used + amount > config.limits[kind]) {
    safeLogger.error("Global daily limit reached", { event: "global_daily_limit", outcome: kind });
    throw new HttpsError("resource-exhausted", "global_daily_limit");
  }
}
