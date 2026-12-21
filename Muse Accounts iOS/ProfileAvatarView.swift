import SwiftUI
import UIKit
import ImageIO

/// Downsamples large avatar photos once and keeps the result in memory so
/// scrolling a long list does not decode multi-megabyte images on every frame.
@MainActor
private final class AvatarCache {
    static let shared = AvatarCache()
    private let cache = NSCache<NSString, UIImage>()
    private let maxPixel: CGFloat = 320

    private init() { cache.countLimit = 120 }

    func image(from data: Data) -> UIImage? {
        // Hashing only a small head and tail of the image data is enough to tell
        // avatars apart without hashing a multi-megabyte photo on every frame.
        let key = NSString(
            string: "\(data.count)-\(data.prefix(64).hashValue)-\(data.suffix(64).hashValue)"
        )
        if let hit = cache.object(forKey: key) { return hit }

        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel * UIScreen.main.scale
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let ui = UIImage(cgImage: thumb)
        cache.setObject(ui, forKey: key)
        return ui
    }
}

struct ProfileAvatarView: View {
    let name: String
    let imageData: Data?
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let data = imageData, let img = AvatarCache.shared.image(from: data) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color.accentColor.opacity(0.42),
                            Color.accentColor.opacity(0.14)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(0.42),
                            .white.opacity(0.06),
                            .black.opacity(0.22)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity(0.30), radius: size * 0.10, x: 0, y: size * 0.05)
        .accessibilityHidden(true)
    }
}
