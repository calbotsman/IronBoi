// Checks that a transaction the phone shows us was really signed by the App
// Store for this app, with Apple's own library. Sandbox covers TestFlight
// and App Review; production needs the app's numeric Apple ID
// (MYO_APP_APPLE_ID, from App Store Connect → App Information).

import { X509Certificate } from "node:crypto";
import { Environment, SignedDataVerifier } from "@apple/app-store-server-library";
import { APPLE_ROOT_CA_G3_PEM } from "./appleRootCa.js";
import { appAppleIdFrom, type TransactionVerifier, type VerifiedTransaction } from "./entitlement.js";

const BUNDLE_ID = "com.thecombinationrule.ironboi";

export function appStoreVerifier(env: NodeJS.ProcessEnv = process.env): TransactionVerifier {
  const roots = [new X509Certificate(APPLE_ROOT_CA_G3_PEM).raw];
  const appAppleId = appAppleIdFrom(env);
  const production = appAppleId !== undefined
    ? new SignedDataVerifier(roots, true, Environment.PRODUCTION, BUNDLE_ID, appAppleId)
    : undefined;
  const sandbox = new SignedDataVerifier(roots, true, Environment.SANDBOX, BUNDLE_ID);

  return async (signedTransaction: string): Promise<VerifiedTransaction> => {
    // The transaction says which App Store signed it. Read that (unverified)
    // only to pick the checker, so a slow revocation check on one isn't
    // hidden behind the other's "wrong environment".
    const claimed = claimedEnvironment(signedTransaction);
    if (claimed === "Production" && !production) throw new Error("production_purchase_but_no_app_apple_id");
    const verifier = claimed === "Production" ? production! : sandbox;
    const decoded = await verifier.verifyAndDecodeTransaction(signedTransaction);
    return {
      productId: decoded.productId,
      originalTransactionId: decoded.originalTransactionId,
      expiresDate: decoded.expiresDate,
      revocationDate: decoded.revocationDate,
      environment: decoded.environment,
    };
  };
}

/** The `environment` field of a signed transaction's payload, before any check. */
export function claimedEnvironment(signedTransaction: string): string | undefined {
  const payload = signedTransaction.split(".")[1];
  if (!payload) return undefined;
  try {
    const parsed: unknown = JSON.parse(Buffer.from(payload, "base64url").toString("utf8"));
    const environment = (parsed as { environment?: unknown } | null)?.environment;
    return typeof environment === "string" ? environment : undefined;
  } catch {
    return undefined;
  }
}
