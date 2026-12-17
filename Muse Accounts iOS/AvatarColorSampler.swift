import CoreImage
import UIKit
import SwiftUI

private enum AvatarColorSamplerCache {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let colors = NSCache<NSString, UIColor>()
}

enum AvatarColorSampler {
    static func color(from data: Data?) -> Color {
        guard let data else { return .accentColor }
        let cacheKey = "\(data.hashValue)-\(data.count)" as NSString
        if let cachedColor = AvatarColorSamplerCache.colors.object(forKey: cacheKey) {
            return Color(uiColor: cachedColor)
        }

        guard let image = CIImage(data: data),
              let filter = CIFilter(name: "CIAreaAverage") else {
            return .accentColor
        }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: image.extent), forKey: kCIInputExtentKey)
        guard let outputImage = filter.outputImage else { return .accentColor }

        var pixel = [UInt8](repeating: 0, count: 4)
        AvatarColorSamplerCache.context.render(
            outputImage,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        let alpha = CGFloat(pixel[3]) / 255
        guard alpha > 0.05 else { return .accentColor }
        let color = UIColor(
            red: min(1, CGFloat(pixel[0]) / 255 / alpha),
            green: min(1, CGFloat(pixel[1]) / 255 / alpha),
            blue: min(1, CGFloat(pixel[2]) / 255 / alpha),
            alpha: 1
        )
        AvatarColorSamplerCache.colors.setObject(color, forKey: cacheKey)
        return Color(uiColor: color)
    }
}
