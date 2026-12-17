import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from "vitest";
import { deleteApp, getApps, initializeApp, type App } from "firebase-admin/app";
import { getFirestore, type Firestore } from "firebase-admin/firestore";
import { claimedEnvironment } from "../../../src/billing/appStoreVerifier.js";
import { GLOBAL_DAILY_DEFAULTS, assertPaidCallsOpen, globalUsagePath, paidCallsConfigPath, resetPaidCallsCache } from "../../../src/usage/globalGuard.js";
import { coachAllowedForSignInProvider } from "../../../src/voice/speech.js";
import { deletedAccountPath } from "../../../src/paths.js";
import {
  appleSubjectFrom,
  billingEnforced,
  billingPath,
  billingTransactionPath,
  trialClaimPath,
  deleteBillingRecords,
  evaluateEntitlement,
  loadEntitlement,
  requireEntitlement,
  syncAppStoreTransactions,
  type TransactionVerifier,
} from "../../../src/billing/entitlement.js";

// The free week, then a subscription (the owner's call, 2026-12-02). The
// AI calls are gated on this, so the rules here are what protect the bill.
const USER = "billing-user-a";
const OTHER = "billing-user-b";
const MONTHLY = "com.thecombinationrule.ironboi.sub.monthly";
const DAY = 24 * 60 * 60 * 1000;
const T0 = new Date("2026-12-02T10:00:00.000Z");
const at = (days: number) => new Date(T0.getTime() + days * DAY);

let app: App;
let db: Firestore;

// A stand-in for Apple's signature check: "tx:<json>" verifies to the json,
// anything else is rejected.
const verify: TransactionVerifier = async (signed) => {
  if (!signed.startsWith("tx:")) throw new Error("bad_signature");
  return JSON.parse(signed.slice(3));
};
const tx = (fields: Record<string, unknown>) => `tx:${JSON.stringify(fields)}` + " ".repeat(20);
const signed = (fields: Record<string, unknown>) => ({ signedTransactions: [tx(fields)] });

describe("entitlement", () => {
  beforeAll(() => {
    app = getApps()[0] ?? initializeApp({ projectId: "demo-ironboi-security" });
    db = getFirestore(app);
    try { db.settings({ ignoreUndefinedProperties: true }); } catch { /* already applied */ }
  });
  afterAll(async () => { if (getApps().length > 0) await deleteApp(app); });
  beforeEach(async () => {
    await Promise.all([USER, OTHER].map((uid) => db.doc(billingPath(uid)).delete()));
    await Promise.all(["orig-1", "orig-2"].map((id) => db.doc(billingTransactionPath(id)).delete()));
  });
  afterEach(() => { delete process.env.MYO_BILLING_ENFORCED; delete process.env.MYO_APP_APPLE_ID; });
  const enforce = () => { process.env.MYO_BILLING_ENFORCED = "true"; process.env.MYO_APP_APPLE_ID = "6700000000"; };

  it("pure: a week free, then expired, unless a live subscription says otherwise", () => {
    const doc = { trialStartedAt: T0.toISOString() };
    expect(evaluateEntitlement(doc, at(0), true)).toMatchObject({ state: "trial", trialDaysLeft: 7 });
    expect(evaluateEntitlement(doc, at(6.5), true)).toMatchObject({ state: "trial", trialDaysLeft: 1 });
    expect(evaluateEntitlement(doc, at(7.01), true)).toMatchObject({ state: "expired", trialDaysLeft: 0 });
    const sub = { productId: MONTHLY, originalTransactionId: "orig-1", environment: "Sandbox", updatedAt: T0.toISOString() };
    expect(evaluateEntitlement({ ...doc, subscription: { ...sub, expiresAt: at(30).toISOString() } }, at(20), true))
      .toMatchObject({ state: "subscribed", productId: MONTHLY });
    // A day's slack for a late renewal, no more.
    expect(evaluateEntitlement({ ...doc, subscription: { ...sub, expiresAt: at(30).toISOString() } }, at(30.5), true).state).toBe("subscribed");
    expect(evaluateEntitlement({ ...doc, subscription: { ...sub, expiresAt: at(30).toISOString() } }, at(31.5), true).state).toBe("expired");
    // Refunded: not a subscription.
    expect(evaluateEntitlement({ ...doc, subscription: { ...sub, expiresAt: at(30).toISOString(), revokedAt: at(9).toISOString() } }, at(10), true).state)
      .toBe("expired");
  });

  it("the free week starts once, on first sight, and a later check doesn't restart it", async () => {
    const [first, again] = await Promise.all([loadEntitlement(db, USER, T0), loadEntitlement(db, USER, T0)]);
    expect(first.state).toBe("trial");
    expect(again.trialEndsAt).toBe(first.trialEndsAt);
    const later = await loadEntitlement(db, USER, at(8));
    expect(later).toMatchObject({ state: "expired", trialEndsAt: first.trialEndsAt });
  });

  it("the gate only bites when switched on, and only after the week", async () => {
    await loadEntitlement(db, USER, T0);
    await expect(requireEntitlement(db, USER, at(8))).resolves.toBeUndefined(); // off by default
    // Switched on without the app's Apple ID: purchases couldn't be
    // verified, so it stays open rather than lock out people who paid.
    process.env.MYO_BILLING_ENFORCED = "true";
    expect(billingEnforced()).toBe(false);
    await expect(requireEntitlement(db, USER, at(8))).resolves.toBeUndefined();
    process.env.MYO_APP_APPLE_ID = "not-a-number";
    expect(billingEnforced()).toBe(false);
    enforce();
    expect(billingEnforced()).toBe(true);
    await expect(requireEntitlement(db, USER, at(3))).resolves.toBeUndefined();
    await expect(requireEntitlement(db, USER, at(8))).rejects.toThrow("subscription_required");
  });

  it("a verified purchase subscribes the account; junk and other products don't", async () => {
    enforce();
    await loadEntitlement(db, USER, T0);
    const now = at(8);
    // Not Apple's signature, a product that isn't ours, and one with no expiry.
    const none = await syncAppStoreTransactions(db, USER, { signedTransactions: [
      "x".repeat(40),
      tx({ productId: "com.other.app.pro", originalTransactionId: "orig-1", expiresDate: at(40).getTime() }),
      tx({ productId: MONTHLY, originalTransactionId: "orig-1" }),
    ] }, verify, now);
    expect(none.state).toBe("expired");

    const paid = await syncAppStoreTransactions(db, USER,
      signed({ productId: MONTHLY, originalTransactionId: "orig-1", expiresDate: at(38).getTime(), environment: "Sandbox" }), verify, now);
    expect(paid).toMatchObject({ state: "subscribed", productId: MONTHLY, expiresAt: at(38).toISOString() });
    await expect(requireEntitlement(db, USER, now)).resolves.toBeUndefined();
    // It lapses on its own.
    await expect(requireEntitlement(db, USER, at(40))).rejects.toThrow("subscription_required");
    // A renewal extends it; an empty sync clears nothing.
    await syncAppStoreTransactions(db, USER,
      signed({ productId: MONTHLY, originalTransactionId: "orig-1", expiresDate: at(68).getTime() }), verify, at(40));
    expect((await syncAppStoreTransactions(db, USER, { signedTransactions: [] }, verify, at(41))).state).toBe("subscribed");
    // A refund ends it.
    const refunded = await syncAppStoreTransactions(db, USER,
      signed({ productId: MONTHLY, originalTransactionId: "orig-1", expiresDate: at(68).getTime(), revocationDate: at(42).getTime() }), verify, at(42));
    expect(refunded.state).toBe("expired");
  });

  it("one purchase unlocks one account, and follows its owner after a delete", async () => {
    await loadEntitlement(db, USER, T0);
    await loadEntitlement(db, OTHER, T0);
    const purchase = signed({ productId: MONTHLY, originalTransactionId: "orig-2", expiresDate: at(38).getTime() });
    expect((await syncAppStoreTransactions(db, USER, purchase, verify, at(8))).state).toBe("subscribed");
    expect((await syncAppStoreTransactions(db, OTHER, purchase, verify, at(8))).state).toBe("expired");

    await deleteBillingRecords(db, USER);
    expect((await db.doc(billingPath(USER)).get()).exists).toBe(false);
    expect((await db.doc(billingTransactionPath("orig-2")).get()).exists).toBe(false);
    expect((await syncAppStoreTransactions(db, OTHER, purchase, verify, at(8))).state).toBe("subscribed");
  });

  it("a purchase follows its owner even when a late sync put the dead account's record back", async () => {
    await loadEntitlement(db, USER, T0);
    const purchase = signed({ productId: MONTHLY, originalTransactionId: "orig-1", expiresDate: at(38).getTime() });
    await syncAppStoreTransactions(db, USER, purchase, verify, at(8));
    // The account is deleted (tombstone), but its billing record is still
    // there: the phone synced once more while the deletion was running.
    await db.doc(deletedAccountPath(USER)).set({ userId: USER, deletedAt: at(9).toISOString(), requestedBy: "user" });
    expect((await syncAppStoreTransactions(db, OTHER, purchase, verify, at(9))).state).toBe("subscribed");
    await db.doc(deletedAccountPath(USER)).delete();
  });

  it("the free week belongs to the Apple ID: delete and sign up again does not restart it", async () => {
    const apple = "001234.abcdef.5678";
    await db.doc(trialClaimPath(apple)).delete();
    const first = await loadEntitlement(db, USER, T0, apple);
    await deleteBillingRecords(db, USER);
    // A new account (new uid), the same Apple ID, nine days on.
    const again = await loadEntitlement(db, OTHER, at(9), apple);
    expect(again).toMatchObject({ state: "expired", trialEndsAt: first.trialEndsAt });
    // Someone else's Apple ID still gets its own week.
    await db.doc(billingPath(OTHER)).delete();
    expect((await loadEntitlement(db, OTHER, at(9), "009999.zzzz.0001")).state).toBe("trial");
    await db.doc(trialClaimPath("009999.zzzz.0001")).delete();
    await db.doc(trialClaimPath(apple)).delete();
    // The claim holds no identifier, only a hash and the date.
    expect(trialClaimPath(apple)).toMatch(/^trialClaims\/[0-9a-f]{64}$/);
    expect(appleSubjectFrom({ token: { firebase: { identities: { "apple.com": [apple] } } } })).toBe(apple);
    expect(appleSubjectFrom({ token: { firebase: { sign_in_provider: "anonymous" } } })).toBeUndefined();
  });

  it("small rules: which App Store signed it, and who may use the text coach", () => {
    const jws = (payload: object) => `h.${Buffer.from(JSON.stringify(payload)).toString("base64url")}.s`;
    expect(claimedEnvironment(jws({ environment: "Production" }))).toBe("Production");
    expect(claimedEnvironment(jws({ environment: "Sandbox" }))).toBe("Sandbox");
    expect(claimedEnvironment("garbage")).toBeUndefined();
    expect(coachAllowedForSignInProvider("apple.com", {})).toBe(true);
    expect(coachAllowedForSignInProvider("anonymous", {})).toBe(false);
    expect(coachAllowedForSignInProvider("anonymous", { IRONBOI_COACH_ALLOW_ANONYMOUS: "true" })).toBe(true);
  });

  it("one switch pauses every paid call, and a daily ceiling holds across all accounts", async () => {
    const day = new Date("2031-03-04T10:00:00.000Z");
    const usage = db.doc(globalUsagePath("2031-03-04"));
    const config = db.doc(paidCallsConfigPath);
    await Promise.all([usage.delete(), config.delete()]);
    resetPaidCallsCache();
    // No config doc: open, with the built-in ceilings.
    await assertPaidCallsOpen(db, "liveMints", 1, day);
    expect((await usage.get()).get("liveMints")).toBe(1);
    expect(GLOBAL_DAILY_DEFAULTS.liveMints).toBeGreaterThan(1);

    await config.set({ maxLiveMintsPerDay: 3 });
    resetPaidCallsCache();
    await assertPaidCallsOpen(db, "liveMints", 2, day);
    await expect(assertPaidCallsOpen(db, "liveMints", 1, day)).rejects.toThrow("global_daily_limit");
    // Other kinds have their own count; the next day starts fresh.
    await assertPaidCallsOpen(db, "coachTurns", 1, day);
    await assertPaidCallsOpen(db, "liveMints", 1, new Date("2031-03-05T00:10:00.000Z"));

    await config.set({ enabled: false });
    resetPaidCallsCache();
    await expect(assertPaidCallsOpen(db, "coachTurns", 1, day)).rejects.toThrow("paid_calls_paused");
    await Promise.all([usage.delete(), config.delete(), db.doc(globalUsagePath("2031-03-05")).delete()]);
    resetPaidCallsCache();
  });
});
