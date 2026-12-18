import CoreImage
import SwiftUI
import UIKit

private enum ProfileTintCache {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let colors = NSCache<NSString, UIColor>()
}

/// A muted colour drawn from an account's avatar, used to give that account
/// a recognisable tint in the loading screen.
enum ProfileTint {
    static func color(from data: Data?, fallbackName: String) -> Color {
        guard let data else { return fallbackColor(for: fallbackName) }

        let cacheKey = "\(data.hashValue)-\(data.count)" as NSString
        if let cached = ProfileTintCache.colors.object(forKey: cacheKey) {
            return Color(uiColor: cached)
        }

        guard let image = CIImage(data: data),
              let filter = CIFilter(name: "CIAreaAverage") else {
            return fallbackColor(for: fallbackName)
        }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: image.extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else {
            return fallbackColor(for: fallbackName)
        }

        var pixel = [UInt8](repeating: 0, count: 4)
        ProfileTintCache.context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        let alpha = CGFloat(pixel[3]) / 255
        guard alpha > 0.05 else { return fallbackColor(for: fallbackName) }

        let color = UIColor(
            red: min(1, CGFloat(pixel[0]) / 255 / alpha),
            green: min(1, CGFloat(pixel[1]) / 255 / alpha),
            blue: min(1, CGFloat(pixel[2]) / 255 / alpha),
            alpha: 1
        )
        ProfileTintCache.colors.setObject(color, forKey: cacheKey)
        return Color(uiColor: color)
    }

    /// Keeps the splash from looking grey for accounts that have no avatar yet.
    private static func fallbackColor(for name: String) -> Color {
        let hues: [Double] = [0.58, 0.74, 0.36, 0.08, 0.86, 0.50]
        let index = abs(name.hashValue) % hues.count
        return Color(hue: hues[index], saturation: 0.45, brightness: 0.55)
    }
}
