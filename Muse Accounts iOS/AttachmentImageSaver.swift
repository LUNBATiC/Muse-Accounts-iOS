import Foundation
import Photos
import UIKit

/// 把图片附件存到系统相册：只写入照片 App，不改附件本身、消息或账号资料。
enum AttachmentImageSaver {
    static func saveToPhotos(data: Data) async -> Bool {
        guard let image = UIImage(data: data) else { return false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}
