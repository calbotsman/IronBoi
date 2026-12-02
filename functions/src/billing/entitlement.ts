// Who may use the paid parts of MYO (docs/launch/app-store-submission.md §6).
//
// The owner's call (2026-12-02): everyone gets the full coach free for 7
// days, then a subscription ($4.99 a month or $39.99 a year, set in App
// Store Connect). The AI calls are what cost money, so they are what is
// gated: the coach's replies, its voice, live voice and onboarding's free
// answers. Logging a workout, history and deleting the account stay open.
//
// One doc per account at billing/{uid}, written only here:
//   trialStartedAt  set the first time the account is checked (so accounts
//                   that existed before this shipped get their week too)
//   subscription    the latest App Store transaction the phone showed us,
//                   verified against Apple's signature before it is trusted
//
// It lives outside users/{uid} on purpose: "reset my data" wipes that tree,
// and a reset must not hand out a second free week. deleteAccount removes it.

import type { Firestore } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import { HttpsError } from "firebase-functions/v2/https";
import { z } from "zod";
import { safeLogger } from "../logging/safeLogger.js";

export const TRIAL_DAYS = 7;
// A renewal can land a little after the old period ends, and clocks differ.
export const EXPIRY_GRACE_MS = 24 * 60 * 60 * 1000;

export const SUBSCRIPTION_PRODUCT_IDS = [
  "com.thecombinationrule.ironboi.sub.monthly",
  "com.thecombinationrule.ironboi.sub.yearly",
] as const;

export const billingPath = (userId: string) => `billing/${userId}`;
// Which account a purchase belongs to, so one purchase can't unlock many.
export const billingTransactionPath = (originalTransactionId: string) =>
  `billingTransactions/${originalTransactionId.replace(/\//g, "_")}`;

export type StoredSubscription = {
  productId: string;
  originalTransactionId: string;
  expiresAt: string;
  environment: string;
  revokedAt?: string;
  updatedAt: string;
};

export type EntitlementState = "trial" | "subscribed" | "expired";

export type Entitlement = {
  state: EntitlementState;
  // False while the paywall is switched off: everything is allowed.
  enforced: boolean;
  trialEndsAt: string;
  trialDaysLeft: number;
  expiresAt?: string;
  productId?: string;
};

/**
 * Off until MYO_BILLING_ENFORCED=true. The backend ships before the build
 * with the paywall does; enforcing early would lock out everyone on an
 * older build with no way to pay.
 */
export function billingEnforced(env: NodeJS.ProcessEnv = process.env): boolean {
  return (env.MYO_BILLING_ENFORCED ?? "").trim().toLowerCase() === "true";
}

/** Pure: what the stored doc comes to at `now`. */
export function evaluateEntitlement(
  doc: { trialStartedAt?: string; subscription?: StoredSubscription } | undefined,
  now: Date,
  enforced: boolean,
): Entitlement {
  const started = Date.parse(doc?.trialStartedAt ?? "");
  const trialStart = Number.isFinite(started) ? started : now.getTime();
  const trialEnd = trialStart + TRIAL_DAYS * 24 * 60 * 60 * 1000;
  const trialEndsAt = new Date(trialEnd).toISOString();
  const trialDaysLeft = Math.max(0, Math.ceil((trialEnd - now.getTime()) / (24 * 60 * 60 * 1000)));

  const subscription = doc?.subscription;
  const expires = Date.parse(subscription?.expiresAt ?? "");
  const subscribed = subscription !== undefined && !subscription.revokedAt
    && Number.isFinite(expires) && expires + EXPIRY_GRACE_MS > now.getTime();
  if (subscribed) {
    return { state: "subscribed", enforced, trialEndsAt, trialDaysLeft, expiresAt: subscription.expiresAt, productId: subscription.productId };
  }
  return { state: now.getTime() < trialEnd ? "trial" : "expired", enforced, trialEndsAt, trialDaysLeft };
}

/** Reads the account's entitlement, starting its free week on first sight. */
export async function loadEntitlement(db: Firestore, userId: string, now = new Date()): Promise<Entitlement> {
  const ref = db.doc(billingPath(userId));
  const snap = await ref.get();
  let data = snap.exists ? snap.data() : undefined;
  if (typeof data?.trialStartedAt !== "string") {
    const trialStartedAt = now.toISOString();
    // create-if-absent in a transaction: two first calls at once must not
    // each start (and so restart) the week.
    data = await db.runTransaction(async (transaction) => {
      const fresh = await transaction.get(ref);
      const current = fresh.exists ? fresh.data() : undefined;
      if (typeof current?.trialStartedAt === "string") return current;
      transaction.set(ref, { userId, trialStartedAt, serverUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
      return { ...(current ?? {}), userId, trialStartedAt };
    });
  }
  return evaluateEntitlement(data as { trialStartedAt?: string; subscription?: StoredSubscription }, now, billingEnforced());
}

/**
 * Guards a call that spends money. Throws "subscription_required" once the
 * free week is over and there is no live subscription; the app shows the
 * paywall on it. A failure to READ the entitlement lets the call through:
 * a Firestore blip must not stop a paying user mid-workout.
 */
export async function requireEntitlement(db: Firestore, userId: string, now = new Date()): Promise<void> {
  if (!billingEnforced()) return;
  let entitlement: Entitlement;
  try {
    entitlement = await loadEntitlement(db, userId, now);
  } catch (error) {
    safeLogger.warn("Entitlement check failed open", {
      event: "entitlement_check_failed",
      userId,
      errorDetail: error instanceof Error ? error.message.slice(0, 200) : "unknown_error",
    });
    return;
  }
  if (entitlement.state === "expired") {
    throw new HttpsError("failed-precondition", "subscription_required");
  }
}

// ---------------------------------------------------------------------------
// Purchases
// ---------------------------------------------------------------------------

export const SyncAppStoreTransactionsRequest = z.object({
  // StoreKit 2 `jwsRepresentation` of the account's current entitlements.
  signedTransactions: z.array(z.string().min(20).max(20_000)).max(10),
}).strict();
export type SyncAppStoreTransactionsRequest = z.infer<typeof SyncAppStoreTransactionsRequest>;

/** The fields of a verified App Store transaction this file reads. */
export type VerifiedTransaction = {
  productId?: string;
  originalTransactionId?: string;
  expiresDate?: number;
  revocationDate?: number;
  environment?: string;
};

/** Verifies one signed transaction; throws when it isn't Apple's or isn't this app's. */
export type TransactionVerifier = (signedTransaction: string) => Promise<VerifiedTransaction>;

/**
 * Records what the phone's App Store entitlements prove. Each transaction
 * is verified first; ones that fail, aren't our products, or belong to
 * another live MYO account are skipped. An empty list clears nothing: a
 * subscription simply runs out at its own expiry.
 */
export async function syncAppStoreTransactions(
  db: Firestore,
  userId: string,
  request: SyncAppStoreTransactionsRequest,
  verify: TransactionVerifier,
  now = new Date(),
): Promise<Entitlement> {
  let best: StoredSubscription | undefined;
  for (const signed of request.signedTransactions) {
    let transaction: VerifiedTransaction;
    try {
      transaction = await verify(signed);
    } catch (error) {
      safeLogger.warn("App Store transaction rejected", {
        event: "app_store_transaction_rejected",
        userId,
        errorDetail: error instanceof Error ? error.message.slice(0, 200) : "unknown_error",
      });
      continue;
    }
    const { productId, originalTransactionId, expiresDate } = transaction;
    if (!productId || !(SUBSCRIPTION_PRODUCT_IDS as readonly string[]).includes(productId)) continue;
    if (!originalTransactionId || typeof expiresDate !== "number" || !Number.isFinite(expiresDate)) continue;
    const candidate: StoredSubscription = {
      productId,
      originalTransactionId,
      expiresAt: new Date(expiresDate).toISOString(),
      environment: transaction.environment ?? "unknown",
      ...(typeof transaction.revocationDate === "number" ? { revokedAt: new Date(transaction.revocationDate).toISOString() } : {}),
      updatedAt: now.toISOString(),
    };
    if (!best || rank(candidate) > rank(best)) best = candidate;
  }

  if (best) {
    const subscription = best;
    const billingRef = db.doc(billingPath(userId));
    const ownerRef = db.doc(billingTransactionPath(subscription.originalTransactionId));
    const bound = await db.runTransaction(async (transaction) => {
      const ownerSnap = await transaction.get(ownerRef);
      const owner = ownerSnap.exists ? ownerSnap.get("userId") : undefined;
      if (typeof owner === "string" && owner !== userId) {
        // Already another account's. It moves only if that account is gone
        // (deleted, then signed up again with the same Apple ID).
        const other = await transaction.get(db.doc(billingPath(owner)));
        if (other.exists) return false;
      }
      transaction.set(ownerRef, { userId, updatedAt: subscription.updatedAt, serverUpdatedAt: FieldValue.serverTimestamp() });
      transaction.set(billingRef, { userId, subscription, serverUpdatedAt: FieldValue.serverTimestamp() }, { merge: true });
      return true;
    });
    if (!bound) {
      safeLogger.warn("App Store purchase belongs to another account", { event: "app_store_purchase_other_account", userId });
    }
  }
  return loadEntitlement(db, userId, now);
}

// A live one beats a revoked one; then the later expiry.
function rank(subscription: StoredSubscription): number {
  return (subscription.revokedAt ? 0 : 1e15) + Date.parse(subscription.expiresAt);
}

/** Removes the account's billing records (account deletion). */
export async function deleteBillingRecords(db: Firestore, userId: string): Promise<void> {
  const ref = db.doc(billingPath(userId));
  const snap = await ref.get();
  const originalTransactionId = snap.get("subscription.originalTransactionId");
  const batch = db.batch();
  batch.delete(ref);
  if (typeof originalTransactionId === "string" && originalTransactionId.length > 0) {
    batch.delete(db.doc(billingTransactionPath(originalTransactionId)));
  }
  await batch.commit();
}
