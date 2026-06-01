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
    private lazy var googleDriveUploadService = GoogleDriveUploadService()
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
        guard let data = image.jpegData(compressionQuality: 1.0) else { return }
        handleSelectedPhotos([
            SelectedPhoto(originalImageData: data, assetCreationDate: Date(), rawExifString: nil)
        ])
    }

    func handleSelectedPhotos(_ photos: [SelectedPhoto]) {
        isShowingCamera = false
        isShowingPhotoLibrary = false
        capturedImage = nil
        croppedImage = nil
        preparedJPEGData = nil
        preparedFileName = nil
        state = .processing

        Task {
            var convertedCount = 0
            var lastError: Error?

            for (index, selectedPhoto) in photos.enumerated() {
                do {
                    guard let image = UIImage(data: selectedPhoto.originalImageData) else { continue }
                    
                    let photo = try await faceDetectionService.makeIDPhoto(
                        from: image,
                        originalImageData: selectedPhoto.originalImageData,
                        assetCreationDate: selectedPhoto.assetCreationDate,
                        rawExifString: selectedPhoto.rawExifString
                    )
                    
                    let intendedFileName = nextAvailableFileName(for: photo.fileName)
                    
                    // 🌟 iOSに保存し、完璧に再検証したファイル名を受け取る
                    let actualFileName = try await saveJPEGToPhotoLibrary(data: photo.jpegData, intendedFileName: intendedFileName, index: index + 1)
                    
                    convertedCount += 1
                    croppedImage = photo.image
                    capturedImage = image
                    preparedJPEGData = photo.jpegData
                    preparedFileName = actualFileName
                } catch {
                    lastError = error
                    debugLog("❌ ITEM [\(index + 1)] FAILED: \(error.localizedDescription)")
                }
            }

            if convertedCount > 0 {
                state = photos.count == 1 && preparedFileName != nil
                    ? .readyToUpload(fileName: preparedFileName ?? "")
                    : .converted(count: convertedCount)
            } else {
                state = .failed(lastError?.localizedDescription ?? "No images could be converted.")
            }
        }
    }

    func reset() {
        capturedImage = nil
        croppedImage = nil
        preparedJPEGData = nil
        preparedFileName = nil
        state = .idle
    }

    func cancelCamera() {
        isShowingCamera = false
    }

    func cancelPhotoLibrary() {
        isShowingPhotoLibrary = false
    }

    func failImageSelection(_ message: String) {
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

    private func saveJPEGToPhotoLibrary(data: Data, intendedFileName: String, index: Int) async throws -> String {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            throw PhotoSaveError.photoLibraryAccessDenied
        }

        var savedIdentifiers = savedAssetIdentifiersByFileName()
        let previousIdentifier = savedIdentifiers[intendedFileName]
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
                options.originalFilename = intendedFileName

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

        guard let validIdentifier = newIdentifier else {
            throw PhotoSaveError.saveFailed
        }

        savedIdentifiers[intendedFileName] = validIdentifier
        setSavedAssetIdentifiersByFileName(savedIdentifiers)

        // ==========================================
        // 🌟 究極の再検証デバッグ（保存した実体を直接覗き込む）🌟
        // ==========================================
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [validIdentifier], options: nil)
        var actualFileName = intendedFileName
        var assetTitle = "N/A"
        
        if let createdAsset = fetchResult.firstObject {
            // iOSのファイルシステム上の【真のファイル名】を取得
            let resources = PHAssetResource.assetResources(for: createdAsset)
            if let resourceFileName = resources.first?.originalFilename {
                actualFileName = resourceFileName
            }
            // iOSが写真アプリの画面で表示しているかもしれない【タイトル属性】を取得
            assetTitle = createdAsset.value(forKey: "title") as? String ?? "N/A"
        }

        debugLog("==============================")
        debugLog("📸 ITEM [\(index)] 究極の保存後検証")
        debugLog("   🎯 アプリが要求した名前 : \(intendedFileName)")
        debugLog("   💾 iOSファイルシステム上の真の名前 : \(actualFileName)")
        debugLog("   🏷️ 画面に表示されているかもしれないタイトル : \(assetTitle)")
        debugLog("==============================")

        return actualFileName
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
