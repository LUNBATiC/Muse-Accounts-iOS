import AppKit
import CoreGraphics
import CoreImage
import ImageIO

// Makes the dark, tinted and alternate-colour versions of the app icon from the
// light one, so the user can pick a home-screen icon tone in the app.
guard CommandLine.arguments.count == 2 else {
    print("Usage: swift make-icon-variants.swift <AppIcon.appiconset folder>")
    exit(1)
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let assets = folder.deletingLastPathComponent()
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

let tints: [(name: String, red: CGFloat, green: CGFloat, blue: CGFloat)] = [
    ("blue", 0.204, 0.451, 0.949),
    ("teal", 0.157, 0.659, 0.800),
    ("green", 0.204, 0.722, 0.451),
    ("orange", 0.949, 0.553, 0.161),
    ("pink", 0.949, 0.380, 0.659),
    ("red", 0.922, 0.298, 0.298),
    ("graphite", 0.451, 0.471, 0.521)
]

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

// Alternate icons: one app icon set per tone the user can pick in the app.
let ciContext = CIContext()
let ciSource = CIImage(cgImage: cgSource)

for tint in tints {
    guard let filter = CIFilter(name: "CIColorMonochrome", parameters: [
        kCIInputImageKey: ciSource,
        kCIInputColorKey: CIColor(red: tint.red, green: tint.green, blue: tint.blue),
        "inputIntensity": 1.0
    ]),
    let output = filter.outputImage,
    let cgOutput = ciContext.createCGImage(output, from: ciSource.extent) else {
        print("Could not colour AppIcon-\(tint.name)")
        exit(1)
    }

    let iconSet = assets.appendingPathComponent("AppIcon-\(tint.name).appiconset", isDirectory: true)
    try? FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
    write(cgOutput, to: iconSet.appendingPathComponent("AppIcon-\(tint.name).png"))

    let contents = """
    {
      "images" : [
        {
          "filename" : "AppIcon-\(tint.name).png",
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
}

print("Generated icon variants and alternate tone icons")
