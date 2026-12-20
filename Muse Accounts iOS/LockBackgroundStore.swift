import ImageIO
import SwiftUI
import UIKit

/// Which screen a lock background picture is shown behind.
enum LockBackgroundSlot: String, CaseIterable, Identifiable {
    case lock
    case switcher

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lock:
            return "隐私锁界面"
        case .switcher:
            return "切换器遮挡画面"
        }
    }
}

/// The local pictures shown behind the privacy lock and the app switcher cover.
/// Each screen keeps its own picture, or the default dark backdrop. They only
/// change how those screens look; no account, session or unlock method is affected.
@MainActor
final class LockBackgroundStore: ObservableObject {
    static let shared = LockBackgroundStore()

    @Published private(set) var imageDataBySlot: [LockBackgroundSlot: Data] = [:]

    private let directoryURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

    private var legacyStorageURL: URL {
        directoryURL.appendingPathComponent("muse-accounts-lock-background-v1.jpg")
    }

    private func storageURL(for slot: LockBackgroundSlot) -> URL {
        directoryURL.appendingPathComponent("muse-accounts-lock-background-\(slot.rawValue)-v1.jpg")
    }

    private init() {
        var legacyData: Data?
        if let data = try? Data(contentsOf: legacyStorageURL) {
            legacyData = data
        }
        for slot in LockBackgroundSlot.allCases {
            if let data = try? Data(contentsOf: storageURL(for: slot)) {
                imageDataBySlot[slot] = data
            } else if let legacyData {
                imageDataBySlot[slot] = legacyData
                try? legacyData.write(to: storageURL(for: slot), options: [.atomic, .completeFileProtection])
            }
        }
        if legacyData != nil {
            try? FileManager.default.removeItem(at: legacyStorageURL)
        }
    }

    func imageData(for slot: LockBackgroundSlot) -> Data? {
        imageDataBySlot[slot]
    }

    @discardableResult
    func setImage(from data: Data, for slot: LockBackgroundSlot) -> Bool {
        guard let compressedData = Self.compressed(data) else { return false }
        do {
            try write(compressedData, for: slot)
            imageDataBySlot[slot] = compressedData
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    func setBothImages(from data: Data) -> Bool {
        guard let compressedData = Self.compressed(data) else { return false }
        do {
            for slot in LockBackgroundSlot.allCases {
                try write(compressedData, for: slot)
            }
            for slot in LockBackgroundSlot.allCases {
                imageDataBySlot[slot] = compressedData
            }
            return true
        } catch {
            return false
        }
    }

    func removeImage(for slot: LockBackgroundSlot) {
        imageDataBySlot[slot] = nil
        try? FileManager.default.removeItem(at: storageURL(for: slot))
    }

    private func write(_ data: Data, for slot: LockBackgroundSlot) throws {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        try data.write(to: storageURL(for: slot), options: [.atomic, .completeFileProtection])
    }

    private static func compressed(_ data: Data) -> Data? {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2200,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.82)
    }
}

/// The chosen lock background stretched behind the lock screen or the switcher
/// cover, darkened a little so their text stays readable.
struct LockBackgroundImage: View {
    let slot: LockBackgroundSlot
    @ObservedObject private var store = LockBackgroundStore.shared

    var body: some View {
        if let data = store.imageData(for: slot), let image = UIImage(data: data) {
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
