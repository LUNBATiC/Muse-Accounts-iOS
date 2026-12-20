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

// Alternate icons: one app icon set per look the user can pick in the app.
let ciContext = CIContext()
let ciSource = CIImage(cgImage: cgSource)
let backdrop = CIImage(color: CIColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1))
    .cropped(to: ciSource.extent)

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

/// A small copy for the in-app icon picker: app icon sets are not loaded by
/// `UIImage(named:)`, so the picker reads these ordinary images instead.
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

func colourised(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CIImage? {
    guard let filter = CIFilter(name: "CIColorMonochrome", parameters: [
        kCIInputImageKey: ciSource,
        kCIInputColorKey: CIColor(red: red, green: green, blue: blue),
        "inputIntensity": 1.0
    ]) else { return nil }
    return filter.outputImage
}

/// Adds a soft white sheen at the top-left of the letter and a darker shade at
/// the bottom-right, so the glossy icons look lit instead of flat.
func glossed(_ colour: CIImage) -> CIImage? {
    guard
        let brightness = CIFilter(name: "CIColorMatrix", parameters: [
            kCIInputImageKey: ciSource,
            "inputRVector": CIVector(x: 0.3, y: 0.59, z: 0.11, w: 0),
            "inputGVector": CIVector(x: 0.3, y: 0.59, z: 0.11, w: 0),
            "inputBVector": CIVector(x: 0.3, y: 0.59, z: 0.11, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])?.outputImage,
        let mask = CIFilter(name: "CIMaskToAlpha", parameters: [
            kCIInputImageKey: brightness
        ])?.outputImage,
        let sheen = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: CGFloat(side) * 0.18, y: CGFloat(side) * 0.92),
            "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 0.55),
            "inputPoint1": CIVector(x: CGFloat(side) * 0.82, y: CGFloat(side) * 0.18),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        ])?.outputImage,
        let shade = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: CGFloat(side) * 0.82, y: CGFloat(side) * 0.92),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
            "inputPoint1": CIVector(x: CGFloat(side) * 0.18, y: CGFloat(side) * 0.08),
            "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0.32)
        ])?.outputImage,
        let lit = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: sheen,
            kCIInputBackgroundImageKey: colour,
            kCIInputMaskImageKey: mask
        ])?.outputImage,
        let finished = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: shade,
            kCIInputBackgroundImageKey: lit,
            kCIInputMaskImageKey: mask
        ])?.outputImage
    else { return nil }
    return finished.composited(over: backdrop)
}

for tint in tints {
    guard let output = colourised(tint.red, tint.green, tint.blue),
          let cgOutput = ciContext.createCGImage(output, from: ciSource.extent) else {
        print("Could not colour AppIcon-\(tint.name)")
        exit(1)
    }
    writeIconSet(tint.name, cgOutput)
}

// The looks the user sent: glossy and matte versions in each colour.
let icons: [(name: String, red: CGFloat, green: CGFloat, blue: CGFloat, glossy: Bool)] = [
    ("blueGloss", 0.118, 0.353, 0.902, true),
    ("greenGloss", 0.235, 0.769, 0.325, true),
    ("mintGloss", 0.204, 0.812, 0.294, true),
    ("roseGoldGloss", 0.796, 0.627, 0.529, true),
    ("greenMatte", 0.235, 0.686, 0.275, false),
    ("forestMatte", 0.176, 0.365, 0.231, false),
    ("navyMatte", 0.173, 0.247, 0.490, false),
    ("blueMatte", 0.145, 0.420, 0.925, false),
    ("skyMatte", 0.357, 0.553, 0.902, false),
    ("black", 0.110, 0.110, 0.118, false),
    ("pearl", 0.910, 0.898, 0.875, false),
    ("wine", 0.557, 0.106, 0.173, false)
]

for icon in icons {
    guard let base = colourised(icon.red, icon.green, icon.blue) else {
        print("Could not colour AppIcon-\(icon.name)")
        exit(1)
    }
    let finished = icon.glossy ? glossed(base) : base
    guard let output = finished,
          let cgOutput = ciContext.createCGImage(output, from: ciSource.extent) else {
        print("Could not finish AppIcon-\(icon.name)")
        exit(1)
    }
    writeIconSet(icon.name, cgOutput)
}

writePreview("default", cgSource)

print("Generated icon variants and alternate tone icons")
