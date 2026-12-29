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
    /// 封面图的大小（1.3.5 播放页「设为封面」也用这个）
    static let coverSize = CGSize(width: 480, height: 270)
    private let targetSize = ThumbnailLoader.coverSize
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

    /// 内存里现成的封面，不读磁盘；没有就是 nil。`isChosen`：这个视频的封面是不是用户自己选的。
    func remembered(for item: VideoItem, isChosen: Bool) -> UIImage? {
        cache.object(forKey: (isChosen ? item.choiceKey : cacheKey(item)) as NSString)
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

    /// 视频改了名、挪了地方：把旧编号存的那张抄一份（1.6）
    func copyChoice(from oldKey: String, to item: VideoItem) -> Bool {
        let source = choiceFolder.appendingPathComponent(oldKey)
        let target = choiceFolder.appendingPathComponent(item.choiceKey)
        return (try? FileManager.default.copyItem(at: source, to: target)) != nil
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

    /// 1.3.5：一帧有多清楚、能不能当封面（黑屏、白屏、纯色不能）。缩成 240×135 读像素，交给 Core 算。
    /// 只用来比较同一位置附近的几帧。
    static func quality(_ image: CGImage) -> (sharpness: Double, usable: Bool) {
        let width = 240, height = 135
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
        guard drawn else { return (0, false) }
        var gray = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let r = Int(pixels[i * 4]), g = Int(pixels[i * 4 + 1]), b = Int(pixels[i * 4 + 2])
            gray[i] = UInt8((r * 299 + g * 587 + b * 114) / 1000)
        }
        let metrics = ThumbnailPicker.metrics(rgba: pixels, width: width, height: height)
        return (ThumbnailPicker.sharpness(gray: gray, width: width, height: height), ThumbnailPicker.isUsable(metrics))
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

/// 「重选缩略图」截画面用：一个视频开一次。
///
/// 1.3.5 起每张都是「附近最清楚的一帧」：在要的时间点前后多截几帧（精确到帧），按清晰度挑一张
/// （`ThumbnailPicker.sharpestIndex`，黑屏白屏不要）。画面动得快时单独一帧常常是糊的，这样糊图少很多。
/// 推荐候选、拖动选帧松手、拖动中的预览各用各的截图器，互相不排队。
final class ThumbnailChoiceSession: @unchecked Sendable {
    struct Frame {
        let image: UIImage
        let seconds: Double
    }

    let duration: Double
    /// 推荐候选（一张接一张）
    private let suggestGenerator: AVAssetImageGenerator
    /// 拖动选帧：松手后找附近最清楚的一帧
    private let pickGenerator: AVAssetImageGenerator
    /// 拖动选帧：手指在动时的预览（允许取附近的关键帧，快，只求大概）
    private let previewGenerator: AVAssetImageGenerator

    init(asset: AVAsset, duration: Double, maximumSize: CGSize) {
        self.duration = duration
        func make(tolerance: Double) -> AVAssetImageGenerator {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = maximumSize
            let time = CMTime(seconds: tolerance, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance > 0 ? time : .zero
            generator.requestedTimeToleranceAfter = tolerance > 0 ? time : .zero
            return generator
        }
        suggestGenerator = make(tolerance: 0)
        pickGenerator = make(tolerance: 0)
        previewGenerator = make(tolerance: 2)
    }

    /// 推荐候选的一张：在 `seconds` 前后（最多半秒）截 5 帧，挑最清楚的。
    func suggestion(near seconds: Double) async -> Frame? {
        let radius = ThumbnailPicker.choiceRadius(duration: duration)
        return await sharpest(near: seconds, radius: radius, count: 5, generator: suggestGenerator)
    }

    /// 拖动选帧松手后：在 `seconds` 前后半秒截 9 帧，挑最清楚的。
    func pick(near seconds: Double) async -> Frame? {
        await sharpest(near: seconds, radius: 0.5, count: 9, generator: pickGenerator)
    }

    /// 拖动中的预览：取 `seconds` 附近的一帧（可能差一两秒），只求快。
    func preview(at seconds: Double) async -> Frame? {
        guard let result = try? await previewGenerator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else {
            return nil
        }
        let actual = CMTimeGetSeconds(result.actualTime)
        return Frame(image: UIImage(cgImage: result.image), seconds: actual.isFinite ? actual : seconds)
    }

    private func sharpest(near center: Double, radius: Double, count: Int, generator: AVAssetImageGenerator) async -> Frame? {
        let times = ThumbnailPicker.nearbyTimes(center: center, radius: radius, count: count, duration: duration)
        var frames: [(image: CGImage, seconds: Double)] = []
        var sharpness: [Double] = []
        var usable: [Bool] = []
        #if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
        #endif
        // 一次交给截图器，按时间顺序截（同一段里接着解，比一张张单独要快）
        for await result in generator.images(for: times.map { CMTime(seconds: $0, preferredTimescale: 600) }) {
            if Task.isCancelled { break }
            guard let image = try? result.image else { continue }
            let actual = (try? result.actualTime).map { CMTimeGetSeconds($0) } ?? .nan
            let seconds = actual.isFinite ? actual : CMTimeGetSeconds(result.requestedTime)
            // 帧率低的视频，挨得近的两个时间点会截到同一帧
            if frames.contains(where: { ThumbnailPicker.isSameFrame($0.seconds, seconds) }) { continue }
            let quality = ThumbnailLoader.quality(image)
            frames.append((image, seconds))
            sharpness.append(quality.sharpness)
            usable.append(quality.usable)
        }
        if Task.isCancelled || frames.isEmpty { return nil }
        #if DEBUG
        ThumbnailChoiceStats.shared.record(ms: (CFAbsoluteTimeGetCurrent() - started) * 1000, frames: frames.count)
        #endif
        // 清晰度差不多时，取离要的时间点最近的那帧
        let preferred = frames.indices.min { abs(frames[$0].seconds - center) < abs(frames[$1].seconds - center) }
        guard let best = ThumbnailPicker.sharpestIndex(sharpness: sharpness, usable: usable, preferred: preferred) else {
            return nil
        }
        return Frame(image: UIImage(cgImage: frames[best].image), seconds: frames[best].seconds)
    }
}

#if DEBUG
/// 界面自动测试读的数字：「附近找最清楚的一帧」一次要多少毫秒、截到几帧（正式安装包里没有）。
final class ThumbnailChoiceStats: @unchecked Sendable {
    static let shared = ThumbnailChoiceStats()
    private let lock = NSLock()
    private var times: [Double] = []
    private var frameCounts: [Int] = []

    func record(ms: Double, frames: Int) {
        lock.lock()
        times.append(ms)
        frameCounts.append(frames)
        lock.unlock()
    }

    /// 「次数:平均毫秒:最长毫秒:平均帧数」
    var summary: String {
        lock.lock()
        defer { lock.unlock() }
        guard !times.isEmpty else { return "0" }
        let average = times.reduce(0, +) / Double(times.count)
        let frames = Double(frameCounts.reduce(0, +)) / Double(frameCounts.count)
        return String(format: "%d:%.0f:%.0f:%.1f", times.count, average, times.max() ?? 0, frames)
    }
}
#endif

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
