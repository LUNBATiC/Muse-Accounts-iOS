import ImageIO
import SwiftUI
import UIKit

/// The local picture shown behind the privacy lock and the app switcher cover.
/// It only changes how those screens look; no account, session or unlock method
/// is affected.
@MainActor
final class LockBackgroundStore: ObservableObject {
    static let shared = LockBackgroundStore()

    @Published private(set) var imageData: Data?

    private let storageURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("muse-accounts-lock-background-v1.jpg")

    private init() {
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

/// The chosen lock background stretched behind the lock screen and the switcher
/// cover, darkened a little so their text stays readable.
struct LockBackgroundImage: View {
    @ObservedObject private var store = LockBackgroundStore.shared

    var body: some View {
        if let data = store.imageData, let image = UIImage(data: data) {
            GeometryReader { geometry in
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()

                    Color.black.opacity(0.4)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
