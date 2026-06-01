import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SelectedPhoto {
    let originalImageData: Data
    let assetCreationDate: Date?
    let rawExifString: String?
}

struct PhotoLibraryView: UIViewControllerRepresentable {
    let onPhotosSelected: ([SelectedPhoto]) -> Void
    let onFailure: (String) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 0
        configuration.preferredAssetRepresentationMode = .current

        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPhotosSelected: onPhotosSelected, onFailure: onFailure, onCancel: onCancel)
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onPhotosSelected: ([SelectedPhoto]) -> Void
        private let onFailure: (String) -> Void
        private let onCancel: () -> Void

        init(
            onPhotosSelected: @escaping ([SelectedPhoto]) -> Void,
            onFailure: @escaping (String) -> Void,
            onCancel: @escaping () -> Void
        ) {
            self.onPhotosSelected = onPhotosSelected
            self.onFailure = onFailure
            self.onCancel = onCancel
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else {
                picker.dismiss(animated: true)
                DispatchQueue.main.async { self.onCancel() }
                return
            }

            Task {
                await loadPhotos(from: results)
                await MainActor.run {
                    picker.dismiss(animated: true)
                }
            }
        }

        private func loadPhotos(from results: [PHPickerResult]) async {
            var loadedPhotos: [SelectedPhoto] = []
            var failureMessages: [String] = []

            for (index, result) in results.enumerated() {
                let currentNum = index + 1
                let provider = result.itemProvider
                let (assetCreationDate, rawExifString) = await getAssetDates(for: result.assetIdentifier)

                guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
                    failureMessages.append("Item \(currentNum) is not a supported image.")
                    continue
                }

                do {
                    let data = try await loadData(from: provider)

                    let selectedPhoto = SelectedPhoto(
                        originalImageData: data,
                        assetCreationDate: assetCreationDate,
                        rawExifString: rawExifString
                    )
                    loadedPhotos.append(selectedPhoto)
                    
                } catch {
                    failureMessages.append(error.localizedDescription)
                }
            }

            await MainActor.run {
                if loadedPhotos.isEmpty {
                    self.onFailure(failureMessages.first ?? "No supported images were selected.")
                    return
                }
                self.onPhotosSelected(loadedPhotos)
            }
        }

        private func loadData(from provider: NSItemProvider) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                    if let error = error {
                        continuation.resume(throwing: error)
                    } else if let data = data {
                        continuation.resume(returning: data)
                    } else {
                        let unknownError = NSError(domain: "PhotoLibraryError", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unknown error."])
                        continuation.resume(throwing: unknownError)
                    }
                }
            }
        }

        private func getAssetDates(for assetIdentifier: String?) async -> (creationDate: Date?, rawExifString: String?) {
            guard let assetIdentifier else { return (nil, nil) }
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
            guard let asset = assets.firstObject else { return (nil, nil) }

            let creationDate = asset.creationDate

            let rawExifString: String? = await withCheckedContinuation { continuation in
                let options = PHContentEditingInputRequestOptions()
                options.isNetworkAccessAllowed = true
                asset.requestContentEditingInput(with: options) { input, _ in
                    guard let url = input?.fullSizeImageURL,
                          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                          let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
                          let dateString = exif[kCGImagePropertyExifDateTimeOriginal] as? String else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: dateString)
                }
            }
            return (creationDate, rawExifString)
        }
    }
}

private func debugLog(_ message: String) {
    #if DEBUG
    print("[PhotoLibraryView] \(message)")
    #endif
}
