import ImageIO
import SwiftUI
import UIKit

@MainActor
final class AccountListBackgroundStore: ObservableObject {
    static let shared = AccountListBackgroundStore()

    @Published private(set) var imageData: Data?

    private let storageURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("muse-accounts-list-background-v1.jpg")

    init() {
        imageData = try? Data(contentsOf: storageURL)
    }

    @discardableResult
    func setImage(from data: Data) -> Bool {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2200,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary),
              let compressedData = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.82) else {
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
            return true
        } catch {
            return false
        }
    }

    func removeImage() {
        imageData = nil
        try? FileManager.default.removeItem(at: storageURL)
    }
}
