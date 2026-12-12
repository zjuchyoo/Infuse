import AVFoundation
import Photos
import UIKit

/// 缩略图。1.2 起是「智能缩略图」：从视频中间取 8 帧，打分（`ThumbnailPicker`，躲开黑屏、白屏、糊掉的转场），
/// 用分最高的那帧当封面。挑好的图存在 Caches/Thumbnails 里，下次打开 App 直接用，不用再挑。
///
/// 相册视频先显示系统自带的小图（马上就有），本机有原片的再换成挑出来的那帧；只在 iCloud 上的不下载，一直用系统小图。
///
/// 1.3.2：用户可以在长按菜单「重选缩略图」里自己选一张（`ThumbnailChoiceView`）。自己选的存在 Application Support/ChosenThumbnails
/// （系统清缓存不会删），有就一直用它，不再自动挑。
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
    /// 1.3.2：用户自己选的封面。放 Application Support 而不是 Caches：系统空间紧张时会清 Caches，选好的不能丢。
    let choiceFolder: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = support.appendingPathComponent("ChosenThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    // MARK: - 给首页用的

    /// 已经挑好的封面（内存或磁盘里有），没有就是 nil。很快，可以在显示卡片时先调。
    /// 用户自己选过的优先。
    func cached(for item: VideoItem) -> UIImage? {
        if let chosen = chosen(for: item) { return chosen }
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

    /// 视频删掉了：封面也删掉（自己选的也删）
    func forget(_ item: VideoItem) {
        let key = cacheKey(item)
        cache.removeObject(forKey: key as NSString)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(key))
        removeChoice(for: item)
    }

    // MARK: - 用户自己选的封面（1.3.2）

    /// 用户自己选的封面，没选过是 nil。
    func chosen(for item: VideoItem) -> UIImage? {
        let key = item.choiceKey
        if let image = cache.object(forKey: key as NSString) { return image }
        guard let data = try? Data(contentsOf: choiceFolder.appendingPathComponent(key)),
              let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    /// 存下用户选的那张。存不进去（几乎不会）时返回 false。
    @discardableResult
    func saveChoice(_ image: UIImage, for item: VideoItem) -> Bool {
        let key = item.choiceKey
        guard let data = image.jpegData(compressionQuality: 0.85) else { return false }
        do {
            try data.write(to: choiceFolder.appendingPathComponent(key), options: .atomic)
        } catch {
            return false
        }
        cache.setObject(image, forKey: key as NSString)
        return true
    }

    /// 不要自己选的了，回到自动挑的
    func removeChoice(for item: VideoItem) {
        let key = item.choiceKey
        cache.removeObject(forKey: key as NSString)
        try? FileManager.default.removeItem(at: choiceFolder.appendingPathComponent(key))
    }

    /// 打开视频准备截候选画面。只在 iCloud 上（本机没有原片）或读不了时返回 nil。
    func choiceSession(for item: VideoItem) async -> ThumbnailChoiceSession? {
        guard let asset = await asset(for: item) else { return nil }
        var duration = item.duration
        if duration <= 0, let loaded = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(loaded)
            if seconds.isFinite { duration = seconds }
        }
        guard duration > 0 else { return nil }
        return ThumbnailChoiceSession(asset: asset, duration: duration, maximumSize: targetSize)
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

/// 「重选缩略图」截候选画面用：一个视频开一次，按时间点一张一张截。
final class ThumbnailChoiceSession: @unchecked Sendable {
    let duration: Double
    private let generator: AVAssetImageGenerator

    init(asset: AVAsset, duration: Double, maximumSize: CGSize) {
        self.duration = duration
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumSize
        // 允许取附近的关键帧（快很多），但最多差 1 秒，也不超过两张候选间隔的 1/4，免得几张都取成同一帧
        let spacing = duration * 0.92 / 12
        let tolerance = CMTime(seconds: max(min(1, spacing / 4), 0.04), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
    }

    /// 截一张。返回画面和它实际在第几秒（可能和要的差一点）。
    func frame(at seconds: Double) async -> (image: UIImage, seconds: Double)? {
        guard let result = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else {
            return nil
        }
        let actual = CMTimeGetSeconds(result.actualTime)
        return (UIImage(cgImage: result.image), actual.isFinite ? actual : seconds)
    }
}

extension VideoItem {
    /// 用户自己选的封面的文件名（也是记住「选的是第几秒」用的编号）
    var choiceKey: String {
        ThumbnailKey.choiceFileName(id: id, size: fileSize, duration: duration)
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
