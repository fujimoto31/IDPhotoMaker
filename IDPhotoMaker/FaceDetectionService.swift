import UIKit
import Vision

struct FaceDetectionService {
    enum FaceDetectionError: LocalizedError {
        case invalidImage
        case noFaceDetected
        case cropFailed
        case jpegConversionFailed

        var errorDescription: String? {
            switch self {
            case .invalidImage:
                return "The captured image could not be processed."
            case .noFaceDetected:
                return "No face was detected in the captured image."
            case .cropFailed:
                return "The face crop could not be created."
            case .jpegConversionFailed:
                return "The cropped image could not be converted to JPEG."
            }
        }
    }

    struct CroppedPhoto {
        let image: UIImage
        let jpegData: Data
        let fileName: String
    }

    private let outputSize = CGSize(width: 160, height: 160)
    private let facePaddingMultiplier: CGFloat = 2.25
    private let maxProcessingPixelDimension: CGFloat = 1800

    func makeIDPhoto(from image: UIImage, date: Date = Date()) async throws -> CroppedPhoto {
        debugLog("input size=\(image.size), scale=\(image.scale), orientation=\(image.imageOrientation.rawValue)")

        let processingImage = image.preparedForFaceDetection(maxPixelDimension: maxProcessingPixelDimension)

        guard let cgImage = processingImage.cgImage else {
            throw FaceDetectionError.invalidImage
        }

        debugLog("processing pixels=\(cgImage.width)x\(cgImage.height)")

        let faceObservation = try await largestFace(in: cgImage)
        let cropRect = squareCropRect(
            for: faceObservation.boundingBox,
            imageSize: CGSize(width: cgImage.width, height: cgImage.height)
        )

        debugLog("face=\(faceObservation.boundingBox), crop=\(cropRect)")

        guard let croppedCGImage = cgImage.cropping(to: cropRect) else {
            throw FaceDetectionError.cropFailed
        }

        let resizedImage = UIImage(cgImage: croppedCGImage).resized(to: outputSize)

        guard let jpegData = resizedImage.jpegData(compressionQuality: 0.9) else {
            throw FaceDetectionError.jpegConversionFailed
        }

        debugLog("output bytes=\(jpegData.count), fileName=\(Self.fileName(for: date))")

        return CroppedPhoto(
            image: resizedImage,
            jpegData: jpegData,
            fileName: Self.fileName(for: date)
        )
    }

    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yy.MM.dd-HHmm"
        return "\(formatter.string(from: date)).jpeg"
    }

    private func largestFace(in cgImage: CGImage) async throws -> VNFaceObservation {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNDetectFaceRectanglesRequest { request, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                let faces = (request.results as? [VNFaceObservation]) ?? []
                debugLog("detected faces=\(faces.count)")

                guard let largestFace = faces.max(by: { lhs, rhs in
                    lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
                }) else {
                    continuation.resume(throwing: FaceDetectionError.noFaceDetected)
                    return
                }

                continuation.resume(returning: largestFace)
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])

            do {
                try handler.perform([request])
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private func squareCropRect(for normalizedBoundingBox: CGRect, imageSize: CGSize) -> CGRect {
        let imageBounds = CGRect(origin: .zero, size: imageSize)
        let faceRect = CGRect(
            x: normalizedBoundingBox.minX * imageSize.width,
            y: (1 - normalizedBoundingBox.maxY) * imageSize.height,
            width: normalizedBoundingBox.width * imageSize.width,
            height: normalizedBoundingBox.height * imageSize.height
        )

        let squareSide = min(
            max(faceRect.width, faceRect.height) * facePaddingMultiplier,
            min(imageSize.width, imageSize.height)
        )

        let proposedOrigin = CGPoint(
            x: faceRect.midX - squareSide / 2,
            y: faceRect.midY - squareSide / 2
        )

        let clampedX = min(max(proposedOrigin.x, 0), imageSize.width - squareSide)
        let clampedY = min(max(proposedOrigin.y, 0), imageSize.height - squareSide)
        let cropRect = CGRect(x: clampedX, y: clampedY, width: squareSide, height: squareSide)

        return cropRect.integral.intersection(imageBounds)
    }
}

private extension UIImage {
    func preparedForFaceDetection(maxPixelDimension: CGFloat) -> UIImage {
        let pixelWidth = size.width * scale
        let pixelHeight = size.height * scale
        let longestSide = max(pixelWidth, pixelHeight)
        let resizeRatio = longestSide > maxPixelDimension ? maxPixelDimension / longestSide : 1
        let targetPixelSize = CGSize(
            width: max(1, floor(pixelWidth * resizeRatio)),
            height: max(1, floor(pixelHeight * resizeRatio))
        )

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetPixelSize, format: format)

        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetPixelSize))
        }
    }

    func resized(to targetSize: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)

        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

private func debugLog(_ message: String) {
    #if DEBUG
    print("[FaceDetectionService] \(message)")
    #endif
}
