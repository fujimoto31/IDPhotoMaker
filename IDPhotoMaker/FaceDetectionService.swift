import UIKit
import Vision
import ImageIO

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

    private static var fallbackCounter = 1
    private static let counterLock = NSLock()

    func makeIDPhoto(from image: UIImage, originalImageData: Data? = nil, assetCreationDate: Date? = nil, rawExifString: String? = nil) async throws -> CroppedPhoto {
        let processingImage = image.preparedForFaceDetection(maxPixelDimension: maxProcessingPixelDimension)

        guard let cgImage = processingImage.cgImage else {
            throw FaceDetectionError.invalidImage
        }

        let faceObservation = try await largestFace(in: cgImage)
        let cropRect = squareCropRect(
            for: faceObservation.boundingBox,
            imageSize: CGSize(width: cgImage.width, height: cgImage.height)
        )

        guard let croppedCGImage = cgImage.cropping(to: cropRect) else {
            throw FaceDetectionError.cropFailed
        }

        let resizedImage = UIImage(cgImage: croppedCGImage).resized(to: outputSize)

        guard let jpegData = resizedImage.jpegData(compressionQuality: 0.9) else {
            throw FaceDetectionError.jpegConversionFailed
        }

        // --- 命名ルールの適用 ---
        let finalFileName: String
        let shootingDate: Date
        debugLog("🔍 RENAME DEBUG: Starting evaluation...")

        let fallbackRawFromData = extractRawExifString(from: image, imageData: originalImageData)

        if let rawString = rawExifString, let formatted = formatExifString(rawString) {
            finalFileName = formatted
            shootingDate = parseExifDateString(rawString) ?? assetCreationDate ?? Date()
            debugLog("🔍 [BRANCH 1 WON] Direct Asset Exif String used -> \(formatted)")
        } else if let rawString = fallbackRawFromData, let formatted = formatExifString(rawString) {
            finalFileName = formatted
            shootingDate = parseExifDateString(rawString) ?? assetCreationDate ?? Date()
            debugLog("🔍 [BRANCH 2 WON] Data/UIImage Exif String used -> \(formatted)")
        } else if let providedDate = assetCreationDate {
            finalFileName = Self.fileName(for: providedDate)
            shootingDate = providedDate
            debugLog("🔍 [BRANCH 3 WON] Asset Creation Date (UTC converted) used -> \(finalFileName) from \(providedDate)")
        } else {
            finalFileName = Self.generateFallbackFileName()
            shootingDate = Date()
            debugLog("🔍 [BRANCH 4 WON] Fallback used -> \(finalFileName)")
        }

        let finalJPEGData = embedExifDate(shootingDate, inJPEGData: jpegData) ?? jpegData

        return CroppedPhoto(
            image: resizedImage,
            jpegData: finalJPEGData,
            fileName: finalFileName
        )
    }

    private func formatExifString(_ dateString: String) -> String? {
        let parts = dateString.split(separator: " ")
        guard parts.count == 2 else { return nil }
        
        let dateParts = parts[0].split(separator: ":")
        let timeParts = parts[1].split(separator: ":")
        guard dateParts.count == 3, timeParts.count >= 2 else { return nil }
        
        let year = dateParts[0].suffix(2)
        let month = dateParts[1]
        let day = dateParts[2]
        let hour = timeParts[0]
        let minute = timeParts[1]
        
        return "\(year).\(month).\(day)-\(hour)\(minute).jpeg"
    }

    private func extractRawExifString(from image: UIImage, imageData: Data?) -> String? {
        if let data = imageData as CFData?,
           let source = CGImageSourceCreateWithData(data, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let dateString = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            return dateString
        }

        if let ciImage = image.ciImage,
           let exif = ciImage.properties[kCGImagePropertyExifDictionary as String] as? [String: Any],
           let dateString = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String {
            return dateString
        }

        return nil
    }

    private static func generateFallbackFileName() -> String {
        counterLock.lock()
        defer { counterLock.unlock() }
        let name = "NoTakenTime(\(fallbackCounter)).jpeg"
        fallbackCounter += 1
        return name
    }

    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yy.MM.dd-HHmm"
        return "\(formatter.string(from: date)).jpeg"
    }

    private func parseExifDateString(_ dateString: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: dateString)
    }

    private func embedExifDate(_ date: Date, inJPEGData data: Data) -> Data? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let dateString = formatter.string(from: date)

        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source) else { return nil }

        let properties: [String: Any] = [
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: dateString,
                kCGImagePropertyExifDateTimeDigitized as String: dateString
            ]
        ]

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, uti, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }

        return output as Data
    }

    private func largestFace(in cgImage: CGImage) async throws -> VNFaceObservation {
        try await Task.detached(priority: .userInitiated) {
            let request = VNDetectFaceRectanglesRequest()
            request.usesCPUOnly = true
            request.preferBackgroundProcessing = true
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])

            try handler.perform([request])

            let faces = request.results ?? []
            guard let largestFace = faces.max(by: { lhs, rhs in
                lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
            }) else {
                throw FaceDetectionError.noFaceDetected
            }
            return largestFace
        }.value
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
