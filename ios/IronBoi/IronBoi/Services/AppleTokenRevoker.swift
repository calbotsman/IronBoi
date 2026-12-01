import AuthenticationServices
import FirebaseAuth
import UIKit

/// Apple guideline 5.1.1(v): deleting an account that signed in with Apple
/// must also revoke its Apple tokens. Revoking needs a fresh authorization
/// code (they last five minutes), so this asks Apple once more, then hands
/// the code to Firebase, which calls Apple's revoke endpoint with the
/// project's Sign in with Apple key.
@MainActor
final class AppleTokenRevoker: NSObject {
    enum Outcome: Equatable {
        /// Not an Apple account: nothing to revoke.
        case notApple
        /// The person backed out of Apple's sheet: don't delete.
        case cancelled
        case revoked
        /// Apple or Firebase refused (e.g. no key configured). Deletion still
        /// goes ahead; the account and its data are gone either way.
        case failed(String)
    }

    private var continuation: CheckedContinuation<String?, Error>?

    static func usesApple(_ user: User?) -> Bool {
        user?.providerData.contains { $0.providerID == "apple.com" } ?? false
    }

    func revokeIfApple(_ user: User?) async -> Outcome {
        guard Self.usesApple(user) else { return .notApple }
        let code: String?
        do {
            code = try await authorizationCode()
        } catch let error as ASAuthorizationError where error.code == .canceled {
            return .cancelled
        } catch {
            return .failed(error.localizedDescription)
        }
        guard let code else { return .failed("Apple returned no authorization code.") }
        do {
            try await Auth.auth().revokeToken(withAuthorizationCode: code)
            return .revoked
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func authorizationCode() async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let request = ASAuthorizationAppleIDProvider().createRequest()
            request.requestedScopes = []
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    private func finish(_ result: Result<String?, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

extension AppleTokenRevoker: ASAuthorizationControllerDelegate {
    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        let code = (authorization.credential as? ASAuthorizationAppleIDCredential)?
            .authorizationCode
            .flatMap { String(data: $0, encoding: .utf8) }
        Task { @MainActor in self.finish(.success(code)) }
    }

    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        Task { @MainActor in self.finish(.failure(error)) }
    }
}

extension AppleTokenRevoker: ASAuthorizationControllerPresentationContextProviding {
    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow } ?? UIWindow()
        }
    }
}
