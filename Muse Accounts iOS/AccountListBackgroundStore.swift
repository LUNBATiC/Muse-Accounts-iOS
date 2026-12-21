import ImageIO
import SwiftUI
import UIKit

@MainActor
final class AccountListBackgroundStore: ObservableObject {
    static let shared = AccountListBackgroundStore()

    @Published private(set) var imageData: Data?
    /// The decoded background image, kept so the list does not decode image
    /// data again on every render.
    @Published private(set) var image: UIImage?

    private let storageURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("muse-accounts-list-background-v1.jpg")

    init() {
        imageData = try? Data(contentsOf: storageURL)
        if let imageData {
            image = UIImage(data: imageData)
        }
    }

    @discardableResult
    func setImage(from data: Data) -> Bool {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2200,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            return false
        }
        let decodedImage = UIImage(cgImage: thumbnail)
        guard let compressedData = decodedImage.jpegData(compressionQuality: 0.82) else {
            return false
        }

        do {
            try FileManager.default.createDirectory(
                at: storageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            try compressedData.write(to: storageURL, options: [.atomic, .completeFileProtection])
            imageData = compressedData
            image = decodedImage
            return true
        } catch {
            return false
        }
    }

    func removeImage() {
        imageData = nil
        image = nil
        try? FileManager.default.removeItem(at: storageURL)
    }
}
