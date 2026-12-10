import AVFoundation
import Photos
import UIKit

/// 缩略图（0.1 版：相册用系统缩略图，文件取 10% 处的画面；智能挑选在 1.1 版做）。
final class ThumbnailLoader: @unchecked Sendable {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let imageManager = PHCachingImageManager()
    private let targetSize = CGSize(width: 480, height: 270)

    func thumbnail(for item: VideoItem) async -> UIImage? {
        let key = item.id as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let image: UIImage?
        switch item.source {
        case .photo(let localIdentifier):
            image = await photoThumbnail(localIdentifier: localIdentifier)
        case .file(let url):
            image = await fileThumbnail(url: url, duration: item.duration)
        }
        if let image { cache.setObject(image, forKey: key) }
        return image
    }

    private func photoThumbnail(localIdentifier: String) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            return nil
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        // 只在 iCloud 上的视频，本机也存着小缩略图；不为缩略图去下载。
        options.isNetworkAccessAllowed = false
        let manager = imageManager
        let size = targetSize
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce()
            manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, _ in
                guard once.claim() else { return }
                continuation.resume(returning: image)
            }
        }
    }

    private func fileThumbnail(url: URL, duration: Double) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = targetSize
        let seconds = duration > 0 ? min(duration * 0.1, 30) : 1
        do {
            let result = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
            return UIImage(cgImage: result.image)
        } catch {
            return nil
        }
    }
}
