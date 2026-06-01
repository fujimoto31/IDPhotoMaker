import Foundation
import GoogleAPIClientForREST_Drive
import GoogleSignIn
import GTMSessionFetcherCore
import UIKit

@MainActor
final class GoogleDriveUploadService {
    enum UploadError: LocalizedError {
        case missingRootViewController
        case notSignedIn
        case uploadResponseMissing

        var errorDescription: String? {
            switch self {
            case .missingRootViewController:
                return "Unable to find a window for Google Sign-In."
            case .notSignedIn:
                return "Google Sign-In is required before uploading."
            case .uploadResponseMissing:
                return "Google Drive did not return an uploaded file record."
            }
        }
    }

    private let driveService = GTLRDriveService()
    private let scopes = ["https://www.googleapis.com/auth/drive.file"]

    var isSignedIn: Bool {
        GIDSignIn.sharedInstance.currentUser != nil
    }

    init() {
        configureDriveAuthorizer()
    }

    func restorePreviousSignIn() async {
        guard GIDSignIn.sharedInstance.hasPreviousSignIn() else { return }

        do {
            let user = try await GIDSignIn.sharedInstance.restorePreviousSignIn()
            driveService.authorizer = user.fetcherAuthorizer
        } catch {
            print("Google Sign-In restore failed: \(error.localizedDescription)")
        }
    }

    func signInIfNeeded() async throws {
        guard let presentingViewController = UIApplication.shared.firstKeyWindowRootViewController else {
            throw UploadError.missingRootViewController
        }

        if let user = GIDSignIn.sharedInstance.currentUser {
            if hasRequiredScopes(user) {
                driveService.authorizer = user.fetcherAuthorizer
                return
            }

            let result = try await user.addScopes(scopes, presenting: presentingViewController)
            driveService.authorizer = result.user.fetcherAuthorizer
            return
        }

        let result = try await GIDSignIn.sharedInstance.signIn(
            withPresenting: presentingViewController,
            hint: nil,
            additionalScopes: scopes
        )

        driveService.authorizer = result.user.fetcherAuthorizer
    }

    @discardableResult
    func uploadJPEG(data: Data, fileName: String) async throws -> GTLRDrive_File {
        try await signInIfNeeded()

        guard driveService.authorizer != nil else {
            throw UploadError.notSignedIn
        }

        let file = GTLRDrive_File()
        file.name = fileName
        file.mimeType = "image/jpeg"

        let uploadParameters = GTLRUploadParameters(data: data, mimeType: "image/jpeg")
        let query = GTLRDriveQuery_FilesCreate.query(withObject: file, uploadParameters: uploadParameters)
        query.fields = "id,name,webViewLink"

        return try await withCheckedThrowingContinuation { continuation in
            driveService.executeQuery(query) { _, result, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                guard let uploadedFile = result as? GTLRDrive_File else {
                    continuation.resume(throwing: UploadError.uploadResponseMissing)
                    return
                }

                continuation.resume(returning: uploadedFile)
            }
        }
    }

    private func configureDriveAuthorizer() {
        if let user = GIDSignIn.sharedInstance.currentUser {
            driveService.authorizer = user.fetcherAuthorizer
        }
    }

    private func hasRequiredScopes(_ user: GIDGoogleUser) -> Bool {
        let grantedScopes = Set(user.grantedScopes ?? [])
        return scopes.allSatisfy { grantedScopes.contains($0) }
    }
}

private extension UIApplication {
    var firstKeyWindowRootViewController: UIViewController? {
        connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .rootViewController?
            .topMostPresentedViewController
    }
}

private extension UIViewController {
    var topMostPresentedViewController: UIViewController {
        if let presentedViewController {
            return presentedViewController.topMostPresentedViewController
        }

        if let navigationController = self as? UINavigationController,
           let visibleViewController = navigationController.visibleViewController {
            return visibleViewController.topMostPresentedViewController
        }

        if let tabBarController = self as? UITabBarController,
           let selectedViewController = tabBarController.selectedViewController {
            return selectedViewController.topMostPresentedViewController
        }

        return self
    }
}
