import AppKit
import CoreGraphics
import ImageIO

// Turns the original icon photos into the app's icon sets, so the home-screen
// icon and the picker in the app look exactly like the originals.
guard CommandLine.arguments.count == 2 else {
    print("Usage: swift make-icon-variants.swift <AppIcon.appiconset folder>")
    exit(1)
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let assets = folder.deletingLastPathComponent()
let repoRoot = assets.deletingLastPathComponent().deletingLastPathComponent()

let side = 1024
let bounds = CGRect(x: 0, y: 0, width: side, height: side)

/// 主屏幕、设置和 App Store 列表上真正会画出来的尺寸。图标集里不再放 1024 的原图：
/// 资源目录里的每张 1024 照片都会被重新编码进 Assets.car，一张就占约 0.9 MB，
/// 17 款图标就是二十多兆，安装包因此大了一半多。按设备实际尺寸出图后，一张只剩几十 KB。
let iconSizes: [(idiom: String, size: String, scale: String, pixels: Int)] = [
    ("iphone", "20x20", "2x", 40),
    ("iphone", "20x20", "3x", 60),
    ("iphone", "29x29", "2x", 58),
    ("iphone", "29x29", "3x", 87),
    ("iphone", "40x40", "2x", 80),
    ("iphone", "40x40", "3x", 120),
    ("iphone", "60x60", "2x", 120),
    ("iphone", "60x60", "3x", 180),
    ("ipad", "20x20", "1x", 20),
    ("ipad", "20x20", "2x", 40),
    ("ipad", "29x29", "1x", 29),
    ("ipad", "29x29", "2x", 58),
    ("ipad", "40x40", "1x", 40),
    ("ipad", "40x40", "2x", 80),
    ("ipad", "76x76", "1x", 76),
    ("ipad", "76x76", "2x", 152),
    ("ipad", "83.5x83.5", "2x", 167)
]

func write(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        print("Could not write \(url.lastPathComponent)")
        exit(1)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        print("Could not finish \(url.lastPathComponent)")
        exit(1)
    }
}

/// Scales the finished 1024 artwork down to one icon size, on an opaque bitmap
/// with an explicit row stride so the pixels stay aligned.
func scaled(_ image: CGImage, pixels: Int) -> CGImage? {
    guard let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: pixels * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }
    context.interpolationQuality = .high
    context.setFillColor(CGColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return context.makeImage()
}

/// A small copy for the in-app icon picker, which reads ordinary images.
func writePreview(_ name: String, _ image: CGImage) {
    guard let preview = scaled(image, pixels: 180) else { return }
    let lookSet = assets.appendingPathComponent("IconLook-\(name).imageset", isDirectory: true)
    try? FileManager.default.createDirectory(at: lookSet, withIntermediateDirectories: true)
    write(preview, to: lookSet.appendingPathComponent("IconLook-\(name).png"))

    let contents = """
    {
      "images" : [
        {
          "filename" : "IconLook-\(name).png",
          "idiom" : "universal"
        }
      ],
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }

    """
    try? contents.write(
        to: lookSet.appendingPathComponent("Contents.json"),
        atomically: true,
        encoding: .utf8
    )
}

/// Writes one icon set at the sizes iOS actually draws, plus its picker preview.
/// The set is emptied first so the old 1024 artwork never lingers next to it.
func writeIconSet(
    setName: String,
    filePrefix: String,
    previewName: String,
    _ image: CGImage
) {
    let iconSet = assets.appendingPathComponent(setName, isDirectory: true)
    try? FileManager.default.removeItem(at: iconSet)
    try? FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)

    // 同一个像素尺寸只写一份，多个槽位引用同一个文件。
    var written: Set<Int> = []
    for size in iconSizes where !written.contains(size.pixels) {
        guard let scaledImage = scaled(image, pixels: size.pixels) else {
            print("Could not scale \(setName) to \(size.pixels)")
            exit(1)
        }
        write(
            scaledImage,
            to: iconSet.appendingPathComponent("\(filePrefix)-\(size.pixels).png")
        )
        written.insert(size.pixels)
    }

    let entries = iconSizes.map { size in
        """
            {
              "filename" : "\(filePrefix)-\(size.pixels).png",
              "idiom" : "\(size.idiom)",
              "size" : "\(size.size)",
              "scale" : "\(size.scale)"
            }
        """
    }

    let contents = """
    {
      "images" : [
    \(entries.joined(separator: ",\n"))
      ],
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }

    """
    try? contents.write(
        to: iconSet.appendingPathComponent("Contents.json"),
        atomically: true,
        encoding: .utf8
    )
    writePreview(previewName, image)
}

/// Crops the photo around the letter with a little breathing room, then draws it
/// on the same near-black backdrop at 1024x1024 so it fills the icon cleanly.
func appIcon(from file: String) -> CGImage? {
    let url = repoRoot.appendingPathComponent("IconSources").appendingPathComponent(file)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let photo = CGImageSourceCreateImageAtIndex(
            source,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
          ) else {
        print("\(file) not found")
        return nil
    }
    let width = photo.width
    let height = photo.height

    // Read the photo once at thumbnail size to find the letter.
    let small = 256
    guard let reading = CGContext(
        data: nil,
        width: small,
        height: small,
        bitsPerComponent: 8,
        bytesPerRow: small * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    reading.interpolationQuality = .high
    reading.draw(photo, in: CGRect(x: 0, y: 0, width: small, height: small))
    guard let pixels = reading.data?.bindMemory(to: UInt8.self, capacity: small * small * 4) else {
        return nil
    }

    var minX = small
    var minY = small
    var maxX = 0
    var maxY = 0
    for y in 0..<small {
        for x in 0..<small {
            let index = (y * small + x) * 4
            let brightness = Int(pixels[index]) + Int(pixels[index + 1]) + Int(pixels[index + 2])
            if brightness > 90 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
    }
    guard maxX >= minX, maxY >= minY else {
        print("\(file) has no letter")
        return nil
    }

    let scaleX = Double(width) / Double(small)
    let scaleY = Double(height) / Double(small)
    let boxX = Double(minX) * scaleX
    let boxY = Double(minY) * scaleY
    let boxWidth = Double(maxX - minX + 1) * scaleX
    let boxHeight = Double(maxY - minY + 1) * scaleY
    let centreX = boxX + boxWidth / 2
    let centreY = boxY + boxHeight / 2
    let cropSide = min(max(boxWidth, boxHeight) * 1.16, Double(min(width, height)))
    let cropX = min(max(centreX - cropSide / 2, 0), Double(width) - cropSide)
    let cropY = min(max(centreY - cropSide / 2, 0), Double(height) - cropSide)
    let cropRect = CGRect(
        x: cropX.rounded(),
        y: cropY.rounded(),
        width: cropSide.rounded(),
        height: cropSide.rounded()
    )

    // The crop is made by placing the whole photo off-centre in a square canvas
    // rather than with CGImage.cropping(to:): cropping the decoded photo that way
    // shifted every row by a byte and turned the artwork into stripes.
    guard let context = CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: side * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }
    context.interpolationQuality = .high
    context.setFillColor(CGColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1))
    context.fill(bounds)
    let drawnWidth = Double(width) * Double(side) / cropRect.width
    let drawnHeight = Double(height) * Double(side) / cropRect.height
    let originX = -cropRect.minX * Double(side) / cropRect.width
    let originY = -cropRect.minY * Double(side) / cropRect.height
    context.draw(photo, in: CGRect(x: originX, y: originY, width: drawnWidth, height: drawnHeight))
    return context.makeImage()
}

// The primary icon is the bright blue original; every other photo is an
// alternate the user can pick inside the app.
guard let primary = appIcon(from: "IMG_1013.jpeg") else {
    print("Could not make the primary icon")
    exit(1)
}
writeIconSet(
    setName: "AppIcon.appiconset",
    filePrefix: "AppIcon",
    previewName: "default",
    primary
)

let alternates: [(file: String, name: String)] = [
    ("IMG_0989.jpeg", "skyBlue"),
    ("IMG_1011.jpeg", "azure"),
    ("IMG_1012.jpeg", "cobalt"),
    ("IMG_0999.jpeg", "sapphire"),
    ("IMG_1009.jpeg", "nightBlue"),
    ("IMG_0990.jpeg", "green"),
    ("IMG_1007.jpeg", "leafGreen"),
    ("IMG_1008.jpeg", "brightGreen"),
    ("IMG_1005.jpeg", "emerald"),
    ("IMG_1001.jpeg", "forest"),
    ("IMG_1004.jpeg", "navy"),
    ("IMG_0997.jpeg", "roseGold"),
    ("IMG_0998.jpeg", "wine"),
    ("IMG_1002.jpeg", "pearl"),
    ("IMG_1003.jpeg", "black"),
    ("IMG_1062.jpeg", "titanium")
]

for icon in alternates {
    guard let image = appIcon(from: icon.file) else {
        print("Could not make AppIcon-\(icon.name)")
        exit(1)
    }
    writeIconSet(
        setName: "AppIcon-\(icon.name).appiconset",
        filePrefix: "AppIcon-\(icon.name)",
        previewName: icon.name,
        image
    )
}

print("Generated the primary icon and \(alternates.count) alternate icons")
