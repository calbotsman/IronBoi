// Checks that a transaction the phone shows us was really signed by the App
// Store for this app, with Apple's own library. Sandbox covers TestFlight
// and App Review; production needs the app's numeric Apple ID
// (MYO_APP_APPLE_ID, from App Store Connect → App Information).

import { X509Certificate } from "node:crypto";
import { Environment, SignedDataVerifier } from "@apple/app-store-server-library";
import { APPLE_ROOT_CA_G3_PEM } from "./appleRootCa.js";
import type { TransactionVerifier, VerifiedTransaction } from "./entitlement.js";

const BUNDLE_ID = "com.thecombinationrule.ironboi";

export function appStoreVerifier(env: NodeJS.ProcessEnv = process.env): TransactionVerifier {
  const roots = [new X509Certificate(APPLE_ROOT_CA_G3_PEM).raw];
  const appAppleId = Number((env.MYO_APP_APPLE_ID ?? "").trim());
  const verifiers: SignedDataVerifier[] = [];
  if (Number.isInteger(appAppleId) && appAppleId > 0) {
    verifiers.push(new SignedDataVerifier(roots, true, Environment.PRODUCTION, BUNDLE_ID, appAppleId));
  }
  verifiers.push(new SignedDataVerifier(roots, true, Environment.SANDBOX, BUNDLE_ID));

  return async (signedTransaction: string): Promise<VerifiedTransaction> => {
    let lastError: unknown = new Error("no_verifier");
    for (const verifier of verifiers) {
      try {
        const decoded = await verifier.verifyAndDecodeTransaction(signedTransaction);
        return {
          productId: decoded.productId,
          originalTransactionId: decoded.originalTransactionId,
          expiresDate: decoded.expiresDate,
          revocationDate: decoded.revocationDate,
          environment: decoded.environment,
        };
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError instanceof Error ? lastError : new Error("app_store_verification_failed");
  };
}
