import AVFoundation
import Photos
import UIKit

/// 缩略图。1.2 起是「智能缩略图」：从视频中间取 8 帧，打分（`ThumbnailPicker`，躲开黑屏、白屏、糊掉的转场），
/// 用分最高的那帧当封面。挑好的图存在 Caches/Thumbnails 里，下次打开 App 直接用，不用再挑。
///
/// 相册视频先显示系统自带的小图（马上就有），本机有原片的再换成挑出来的那帧；只在 iCloud 上的不下载，一直用系统小图。
final class ThumbnailLoader: @unchecked Sendable {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let imageManager = PHCachingImageManager()
    private let targetSize = CGSize(width: 480, height: 270)
    /// 同时最多挑两个视频的封面，别和滚动、播放抢资源
    private let gate = Gate(limit: 2)
    private let folder: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = caches.appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    // MARK: - 给首页用的

    /// 已经挑好的封面（内存或磁盘里有），没有就是 nil。很快，可以在显示卡片时先调。
    func cached(for item: VideoItem) -> UIImage? {
        let key = cacheKey(item)
        if let image = cache.object(forKey: key as NSString) { return image }
        let url = folder.appendingPathComponent(key)
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    /// 挑好之前先顶上的图：相册视频用系统小图；文件视频没有（显示占位图标）。
    func placeholder(for item: VideoItem) async -> UIImage? {
        guard case .photo(let localIdentifier) = item.source else { return nil }
        return await photoThumbnail(localIdentifier: localIdentifier)
    }

    /// 智能挑一帧当封面（挑好就存起来）。挑不出来（文件读不了、只在 iCloud 上）时返回 nil。
    func smart(for item: VideoItem) async -> UIImage? {
        if let image = cached(for: item) { return image }
        await gate.enter()
        defer { Task { await gate.leave() } }
        if Task.isCancelled { return nil }
        // 排队的时候可能已经被别的卡片挑好了
        if let image = cached(for: item) { return image }

        guard let asset = await asset(for: item) else { return nil }
        guard let image = await pickFrame(from: asset, duration: item.duration) else { return nil }
        let key = cacheKey(item)
        cache.setObject(image, forKey: key as NSString)
        if let data = image.jpegData(compressionQuality: 0.8) {
            try? data.write(to: folder.appendingPathComponent(key), options: .atomic)
        }
        return image
    }

    /// 视频删掉了：封面也删掉
    func forget(_ item: VideoItem) {
        let key = cacheKey(item)
        cache.removeObject(forKey: key as NSString)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(key))
    }

    // MARK: - 挑帧

    private func cacheKey(_ item: VideoItem) -> String {
        ThumbnailKey.fileName(id: item.id, size: item.fileSize, duration: item.duration)
    }

    private func pickFrame(from asset: AVAsset, duration knownDuration: Double) async -> UIImage? {
        var duration = knownDuration
        if duration <= 0, let loaded = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(loaded)
            if seconds.isFinite { duration = seconds }
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = targetSize
        // 允许取附近的关键帧：快得多，封面差个一两秒无所谓
        let tolerance = CMTime(seconds: duration > 60 ? 2 : 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var bestScore = -Double.infinity
        var bestImage: CGImage?
        for seconds in ThumbnailPicker.candidateTimes(duration: duration) {
            if Task.isCancelled { break }
            guard let frame = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image else {
                continue
            }
            let score = Self.score(frame)
            if bestImage == nil || score > bestScore {
                bestScore = score
                bestImage = frame
            }
        }
        guard let bestImage else { return nil }
        return UIImage(cgImage: bestImage)
    }

    /// 把画面缩成 64×36 读出像素，交给 Core 打分。
    private static func score(_ image: CGImage) -> Double {
        let width = 64, height = 36
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return -1_000 }
        return ThumbnailPicker.score(ThumbnailPicker.metrics(rgba: pixels, width: width, height: height))
    }

    // MARK: - 取视频

    private func asset(for item: VideoItem) async -> AVAsset? {
        switch item.source {
        case .file(let url):
            return AVURLAsset(url: url)
        case .photo(let localIdentifier):
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
                return nil
            }
            let options = PHVideoRequestOptions()
            // 不为了封面去 iCloud 下载视频
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .fastFormat
            return await withCheckedContinuation { continuation in
                let once = ResumeOnce()
                PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                    guard once.claim() else { return }
                    continuation.resume(returning: avAsset)
                }
            }
        }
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
}

/// 简单的排队：同时最多 `limit` 个任务在做。
private actor Gate {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
    }

    func enter() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}
