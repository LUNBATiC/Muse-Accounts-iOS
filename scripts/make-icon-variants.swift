import AppKit
import CoreGraphics
import ImageIO

// Makes the dark and tinted versions of the app icon from the light one, for
// the iOS 18 dark and tinted home-screen appearances.
guard CommandLine.arguments.count == 2 else {
    print("Usage: swift make-icon-variants.swift <AppIcon.appiconset folder>")
    exit(1)
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let source = folder.appendingPathComponent("AppIcon.png")
guard let image = NSImage(contentsOf: source),
      let cgSource = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("AppIcon.png not found")
    exit(1)
}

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
    context.draw(cgSource, in: bounds)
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
    context.draw(cgSource, in: bounds)
    if let output = context.makeImage() {
        write(output, to: folder.appendingPathComponent("AppIcon-tinted.png"))
    }
}

print("Generated AppIcon-dark.png and AppIcon-tinted.png")
