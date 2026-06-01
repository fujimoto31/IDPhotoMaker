import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SelectedPhoto {
    let image: UIImage
    let originalImageData: Data?
    let assetCreationDate: Date?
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
            picker.dismiss(animated: true)
            debugLog("didFinishPicking results=\(results.count)")

            guard !results.isEmpty else {
                debugLog("selection cancelled")
                DispatchQueue.main.async { self.onCancel() }
                return
            }

            loadPhotos(from: results)
        }

        private func loadPhotos(from results: [PHPickerResult]) {
            let group = DispatchGroup()
            let lock = NSLock()
            var loadedPhotos: [(Int, SelectedPhoto)] = []
            var failureMessages: [String] = []

            for (index, result) in results.enumerated() {
                let provider = result.itemProvider
                let assetCreationDate = creationDate(for: result.assetIdentifier)
                debugLog("item \(index) registered types=\(provider.registeredTypeIdentifiers), assetCreationDate=\(String(describing: assetCreationDate))")

                guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
                    lock.lock()
                    failureMessages.append("Item \(index + 1) is not a supported image.")
                    lock.unlock()
                    continue
                }

                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                    defer { group.leave() }

                    if let error {
                        debugLog("item \(index) loadDataRepresentation failed: \(error.localizedDescription)")
                        lock.lock()
                        failureMessages.append(error.localizedDescription)
                        lock.unlock()
                        return
                    }

                    guard let data else {
                        debugLog("item \(index) returned nil data")
                        lock.lock()
                        failureMessages.append("Item \(index + 1) could not be loaded.")
                        lock.unlock()
                        return
                    }

                    debugLog("item \(index) loaded data bytes=\(data.count)")

                    guard let image = UIImage(data: data) else {
                        debugLog("item \(index) UIImage decode failed")
                        lock.lock()
                        failureMessages.append("Item \(index + 1) could not be decoded.")
                        lock.unlock()
                        return
                    }

                    debugLog("item \(index) decoded image size=\(image.size), scale=\(image.scale), orientation=\(image.imageOrientation.rawValue)")
                    let selectedPhoto = SelectedPhoto(
                        image: image,
                        originalImageData: data,
                        assetCreationDate: assetCreationDate
                    )

                    lock.lock()
                    loadedPhotos.append((index, selectedPhoto))
                    lock.unlock()
                }
            }

            group.notify(queue: .main) {
                let photos = loadedPhotos
                    .sorted { $0.0 < $1.0 }
                    .map(\.1)

                if photos.isEmpty {
                    self.onFailure(failureMessages.first ?? "No supported images were selected.")
                    return
                }

                self.onPhotosSelected(photos)
            }
        }

        private func creationDate(for assetIdentifier: String?) -> Date? {
            guard let assetIdentifier else { return nil }
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
            return assets.firstObject?.creationDate
        }
    }
}

private func debugLog(_ message: String) {
    #if DEBUG
    print("[PhotoLibraryView] \(message)")
    #endif
}
