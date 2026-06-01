import Photos
import SwiftUI
import UIKit

@MainActor
final class PhotoCaptureViewModel: ObservableObject {
    enum CaptureState: Equatable {
        case idle
        case processing
        case readyToUpload(fileName: String)
        case converted(count: Int)
        case uploading
        case uploaded(fileName: String)
        case failed(String)

        var message: String {
            switch self {
            case .idle:
                return "Capture or choose customer photos."
            case .processing:
                return "Detecting faces and preparing ID photos..."
            case .readyToUpload(let fileName):
                return "Ready: \(fileName)"
            case .converted(let count):
                return "Converted \(count) images."
            case .uploading:
                return "Uploading to Google Drive..."
            case .uploaded(let fileName):
                return "Uploaded: \(fileName)"
            case .failed(let message):
                return message
            }
        }
    }

    enum PhotoSaveError: LocalizedError {
        case photoLibraryAccessDenied
        case saveFailed

        var errorDescription: String? {
            switch self {
            case .photoLibraryAccessDenied:
                return "Photo Library access is required to save converted images."
            case .saveFailed:
                return "The converted image could not be saved to Photo Library."
            }
        }
    }

    @Published var capturedImage: UIImage?
    @Published var croppedImage: UIImage?
    @Published var state: CaptureState = .idle
    @Published var isShowingCamera = false
    @Published var isShowingPhotoLibrary = false

    private let faceDetectionService = FaceDetectionService()
    private let googleDriveUploadService = GoogleDriveUploadService()
    private var preparedJPEGData: Data?
    private var preparedFileName: String?
    private var fileNameCountsByMinute: [String: Int] = [:]
    private let savedAssetIdentifiersKey = "SavedIDPhotoAssetIdentifiersByFileName"

    var canUpload: Bool {
        preparedJPEGData != nil && preparedFileName != nil && state != .processing && state != .uploading
    }

    func restoreGoogleSession() async {
        await googleDriveUploadService.restorePreviousSignIn()
    }

    func openCamera() {
        isShowingCamera = true
    }

    func openPhotoLibrary() {
        isShowingPhotoLibrary = true
    }

    func handleSelectedImage(_ image: UIImage) {
        handleSelectedImages([image])
    }

    func handleSelectedImages(_ images: [UIImage]) {
        debugLog("selected image count=\(images.count)")
        isShowingCamera = false
        isShowingPhotoLibrary = false
        capturedImage = images.last
        croppedImage = nil
        preparedJPEGData = nil
        preparedFileName = nil
        state = .processing

        Task {
            var convertedCount = 0
            var lastError: Error?

            for image in images {
                do {
                    debugLog("processing image size=\(image.size), scale=\(image.scale), orientation=\(image.imageOrientation.rawValue)")
                    let photo = try await faceDetectionService.makeIDPhoto(from: image)
                    let fileName = nextAvailableFileName(for: photo.fileName)
                    try await saveJPEGToPhotoLibrary(data: photo.jpegData, fileName: fileName)

                    convertedCount += 1
                    croppedImage = photo.image
                    preparedJPEGData = photo.jpegData
                    preparedFileName = fileName
                    debugLog("processing succeeded fileName=\(fileName), jpegBytes=\(photo.jpegData.count)")
                } catch {
                    lastError = error
                    debugLog("processing failed: \(error.localizedDescription)")
                }
            }

            if convertedCount > 0 {
                state = images.count == 1 && preparedFileName != nil
                    ? .readyToUpload(fileName: preparedFileName ?? "")
                    : .converted(count: convertedCount)
            } else {
                state = .failed(lastError?.localizedDescription ?? "No images could be converted.")
            }
        }
    }

    func cancelCamera() {
        isShowingCamera = false
    }

    func cancelPhotoLibrary() {
        isShowingPhotoLibrary = false
    }

    func failImageSelection(_ message: String) {
        debugLog("image selection failed: \(message)")
        isShowingPhotoLibrary = false
        state = .failed(message)
    }

    private func nextAvailableFileName(for fileName: String) -> String {
        let fileExtension = ".jpeg"
        guard fileName.hasSuffix(fileExtension) else {
            return fileName
        }

        let stem = String(fileName.dropLast(fileExtension.count))
        let nextCount = fileNameCountsByMinute[stem, default: -1] + 1
        fileNameCountsByMinute[stem] = nextCount

        if nextCount == 0 {
            return fileName
        }

        return "\(stem)(\(nextCount))\(fileExtension)"
    }

    private func saveJPEGToPhotoLibrary(data: Data, fileName: String) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw PhotoSaveError.photoLibraryAccessDenied
        }

        var savedIdentifiers = savedAssetIdentifiersByFileName()
        let previousIdentifier = savedIdentifiers[fileName]
        var newIdentifier: String?

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                if let previousIdentifier {
                    let previousAsset = PHAsset.fetchAssets(withLocalIdentifiers: [previousIdentifier], options: nil)
                    if previousAsset.count > 0 {
                        PHAssetChangeRequest.deleteAssets(previousAsset)
                    }
                }

                let options = PHAssetResourceCreationOptions()
                options.originalFilename = fileName

                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: options)
                newIdentifier = request.placeholderForCreatedAsset?.localIdentifier
            } completionHandler: { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume(returning: ())
                } else {
                    continuation.resume(throwing: PhotoSaveError.saveFailed)
                }
            }
        }

        if let newIdentifier {
            savedIdentifiers[fileName] = newIdentifier
            setSavedAssetIdentifiersByFileName(savedIdentifiers)
        }

        debugLog("saved JPEG to Photo Library fileName=\(fileName), assetIdentifier=\(newIdentifier ?? "unknown")")
    }

    private func savedAssetIdentifiersByFileName() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: savedAssetIdentifiersKey) as? [String: String] ?? [:]
    }

    private func setSavedAssetIdentifiersByFileName(_ identifiers: [String: String]) {
        UserDefaults.standard.set(identifiers, forKey: savedAssetIdentifiersKey)
    }

    func uploadPreparedPhoto() {
        guard let preparedJPEGData, let preparedFileName else {
            state = .failed("Capture and process a photo before uploading.")
            return
        }

        state = .uploading

        Task {
            do {
                _ = try await googleDriveUploadService.uploadJPEG(data: preparedJPEGData, fileName: preparedFileName)
                state = .uploaded(fileName: preparedFileName)
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }
}

private func debugLog(_ message: String) {
    #if DEBUG
    print("[PhotoCaptureViewModel] \(message)")
    #endif
}
