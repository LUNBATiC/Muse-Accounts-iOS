import AppKit
import CoreGraphics
import ImageIO

// Turns the original icon photos into the app's 1024x1024 icon sets, so the
// home-screen icon and the picker in the app look exactly like the originals.
guard CommandLine.arguments.count == 2 else {
    print("Usage: swift make-icon-variants.swift <AppIcon.appiconset folder>")
    exit(1)
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let assets = folder.deletingLastPathComponent()
let repoRoot = assets.deletingLastPathComponent().deletingLastPathComponent()

let side = 1024
let bounds = CGRect(x: 0, y: 0, width: side, height: side)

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

/// A small copy for the in-app icon picker, which reads ordinary images.
func writePreview(_ name: String, _ image: CGImage) {
    let previewSide = 180
    guard let context = CGContext(
        data: nil,
        width: previewSide,
        height: previewSide,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: previewSide, height: previewSide))
    guard let scaled = context.makeImage() else { return }

    let lookSet = assets.appendingPathComponent("IconLook-\(name).imageset", isDirectory: true)
    try? FileManager.default.createDirectory(at: lookSet, withIntermediateDirectories: true)
    write(scaled, to: lookSet.appendingPathComponent("IconLook-\(name).png"))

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

func writeIconSet(_ name: String, _ image: CGImage) {
    let iconSet = assets.appendingPathComponent("AppIcon-\(name).appiconset", isDirectory: true)
    try? FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
    write(image, to: iconSet.appendingPathComponent("AppIcon-\(name).png"))

    let contents = """
    {
      "images" : [
        {
          "filename" : "AppIcon-\(name).png",
          "idiom" : "universal",
          "platform" : "ios",
          "size" : "1024x1024"
        }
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
    writePreview(name, image)
}

/// Crops the photo around the letter with a little breathing room, then draws it
/// on the same near-black backdrop at 1024x1024 so it fills the icon cleanly.
func appIcon(from file: String) -> CGImage? {
    let url = repoRoot.appendingPathComponent("IconSources").appendingPathComponent(file)
    guard let photo = NSImage(contentsOf: url),
          let source = photo.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("\(file) not found")
        return nil
    }
    let width = source.width
    let height = source.height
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
    reading.draw(source, in: CGRect(x: 0, y: 0, width: small, height: small))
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
    guard let cropped = source.cropping(to: cropRect) else {
        print("Could not crop \(file)")
        return nil
    }
    guard let context = CGContext(
        data: nil,
        width: side,
        height: side,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    context.interpolationQuality = .high
    context.setFillColor(CGColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1))
    context.fill(bounds)
    context.draw(cropped, in: bounds)
    return context.makeImage()
}

// The primary icon is the bright blue original; every other photo is an
// alternate the user can pick inside the app.
guard let primary = appIcon(from: "IMG_1013.jpeg") else {
    print("Could not make the primary icon")
    exit(1)
}
write(primary, to: folder.appendingPathComponent("AppIcon.png"))

// Dark: the same artwork over a much darker backdrop.
if let context = CGContext(
    data: nil,
    width: side,
    height: side,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) {
    context.interpolationQuality = .high
    context.draw(primary, in: bounds)
    context.setBlendMode(.multiply)
    context.setFillColor(CGColor(red: 0.34, green: 0.34, blue: 0.40, alpha: 1))
    context.fill(bounds)
    if let output = context.makeImage() {
        write(output, to: folder.appendingPathComponent("AppIcon-dark.png"))
    }
}

// Tinted: grayscale artwork that iOS colours with the user's chosen tint.
if let context = CGContext(
    data: nil,
    width: side,
    height: side,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceGray(),
    bitmapInfo: CGImageAlphaInfo.none.rawValue
) {
    context.interpolationQuality = .high
    context.draw(primary, in: bounds)
    if let output = context.makeImage() {
        write(output, to: folder.appendingPathComponent("AppIcon-tinted.png"))
    }
}
writePreview("default", primary)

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
    ("IMG_1003.jpeg", "black")
]

for icon in alternates {
    guard let image = appIcon(from: icon.file) else {
        print("Could not make AppIcon-\(icon.name)")
        exit(1)
    }
    writeIconSet(icon.name, image)
}

print("Generated the primary icon, dark/tinted variants and alternate icons")
