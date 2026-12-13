import AVFoundation
import CoreVideo
import UIKit
import VideoToolbox

/// 往回拖用的已解码画面缓存（1.2.1），规则在 Core 的 `ScrubFrameIndex` / `ScrubPrefetch`（有自动测试）。
///
/// 画面从两处来：
/// - 播放 / 拖动时顺手存下播放器画出来的画面（`AVPlayerItemVideoOutput`，不多解码一次）；
/// - 暂停、拖动时在后台用 AVAssetReader 把当前位置之前那一段解码出来（离当前位置最近的先解）。
/// 都缩成长边 720 的小图（YUV，一张约 0.45MB），每秒视频存 15 张，总量按手机内存定（8GB 以上 200MB 左右，约 20 多秒）。
///
/// 不做缓存的情况：不是本机文件（iCloud 上还没下载的相册视频）、画面带处理（亮度超过 100% 的增亮、「照片」里编辑过的视频）。
/// 这时往回拖和 1.1.2 一样。
@MainActor
final class ScrubFrameCache {
    struct Frame {
        let time: Double
        let buffer: CVPixelBuffer
    }

    private let playerItem: AVPlayerItem
    private let asset: AVAsset
    private let output: AVPlayerItemVideoOutput
    private var track: AVAssetTrack?
    private var duration: Double = 0

    private var index = ScrubFrameIndex()
    private var buffers: [Int: CVPixelBuffer] = [:]
    private var nextID = 0
    /// 每次清空加一：清空之前发出的解码 / 缩小任务送回来的画面不要。
    private var generation = 0

    /// 视频本身允不允许缓存（本机文件、有画面轨道）。
    private var supported = false
    /// 画面带处理（增亮、编辑过）时暂停缓存。
    private var compositionAttached = false
    private var isEnabled: Bool { supported && !compositionAttached && !isShutDown && !isSuspended }
    private var isShutDown = false
    /// 1.3：画中画小窗播放时不缓存（播放界面看不见，用不上，还占内存）。
    private var isSuspended = false

    private var budgetBytes: Int
    private var frameBytes = 720 * 405 * 3 / 2
    private var maxFrames: Int { max(60, budgetBytes / max(frameBytes, 1)) }
    /// 当前位置之前缓存多长（秒）。
    private var window: Double { min(30, Double(maxFrames) * ScrubFrameIndex.spacing * 0.85) }

    /// 手指 / 播放位置：内存满了先扔离它远的，后台从它往前补。
    private var anchor: Double = 0
    private var isPlaying = false
    private var isScrubbing = false

    var keyFrameInterval = ScrubSeekPolicy.defaultKeyFrameInterval
    var frameDuration: Double {
        get { index.frameDuration }
        set { index.frameDuration = newValue }
    }

    private var captureLink: CADisplayLink?
    private var captureBusy = false
    private let captureScaler = FrameScaler()
    private let captureQueue = DispatchQueue(label: "dev.local.infuse.scrub-capture", qos: .userInitiated)

    private var job: DecodeJob?
    /// 1.3.3：已经叫停、但还没真正退出的那个解码。它退出前不开新的，同一时间最多一个解码在跑。
    private var stoppingJob: DecodeJob?
    private var stoppingSince = 0.0
    /// 1.3.3：拖动中手指还在动（停下 0.25 秒才算停）：这时不开新的解码，免得手指每动一下就重开一个。
    private var fingerMoving = false
    private var fingerRestTask: Task<Void, Never>?
    /// 1.3.3：播放器正在跳转：这时不开新的解码，解码器先让给播放器。
    private var playerSeeking = false
    /// 解过但没出画面的地方（片头之前、坏的片段），不再反复解。
    private var attempted: [ClosedRange<Double>] = []
    private var observers: [NSObjectProtocol] = []
    private var compositionObservation: NSKeyValueObservation?

    /// 缓存里现在有几张（界面测试的探针里显示）。
    var frameCount: Int { index.count }
    /// 1.3.3：开过几次后台解码（界面测试的探针里显示）。
    private(set) var jobsStarted = 0
    /// 同时在跑的后台解码最多有几个（界面测试的探针里显示）。
    var peakRunningJobs: Int { DecodeJob.peakRunning }
    /// 1.3.4：现在有几个后台解码在跑（实测用）。
    nonisolated static var runningJobs: Int { DecodeJob.runningNow }
    /// 画面要怎么转（视频文件里写的方向，比如手机竖着拍的）。
    private(set) var rotation: CGFloat = 0
    var onRotationKnown: ((CGFloat) -> Void)?

    init(playerItem: AVPlayerItem) {
        self.playerItem = playerItem
        asset = playerItem.asset
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.suppressesPlayerRendering = false
        let memory = ProcessInfo.processInfo.physicalMemory
        let gigabyte: UInt64 = 1 << 30
        if memory >= 6 * gigabyte {
            budgetBytes = 200 << 20
        } else if memory >= 3 * gigabyte {
            budgetBytes = 120 << 20
        } else {
            budgetBytes = 60 << 20
        }
    }

    /// 视频能播放之后调用一次：确认能不能缓存，挂上取画面的输出。
    func prepare(duration: Double) {
        guard !isShutDown, track == nil else { return }
        self.duration = duration
        // 只缓存本机文件：iCloud 上还没下载的相册视频不为它联网
        if let urlAsset = asset as? AVURLAsset, !urlAsset.url.isFileURL { return }
        compositionAttached = playerItem.videoComposition != nil
        compositionObservation = playerItem.observe(\.videoComposition, options: [.new]) { [weak self] item, _ in
            let attached = item.videoComposition != nil
            Task { @MainActor in
                self?.compositionChanged(attached: attached)
            }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.memoryWarning()
            }
        })
        Task { [weak self] in
            guard let self else { return }
            guard let track = try? await self.asset.loadTracks(withMediaType: .video).first else { return }
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            guard !self.isShutDown else { return }
            self.track = track
            self.rotation = Self.rightAngle(of: transform)
            self.onRotationKnown?(self.rotation)
            self.playerItem.add(self.output)
            self.supported = true
            self.updateCapture()
            self.schedulePrefetch()
        }
    }

    /// 视频方向转了多少（只取 90 度的整数倍）。
    private static func rightAngle(of transform: CGAffineTransform) -> CGFloat {
        let angle = atan2(Double(transform.b), Double(transform.a))
        let quarter = (angle / (Double.pi / 2)).rounded()
        return CGFloat(quarter * Double.pi / 2)
    }

    // MARK: - 外面告诉缓存的事

    func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        updateCapture()
        schedulePrefetch()
    }

    /// 1.3：画中画开始时暂停缓存并清空，结束后从 `position` 重新补。
    func setSuspended(_ suspended: Bool, at position: Double) {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        if suspended {
            clear()
        } else if position.isFinite {
            anchor = position
        }
        updateCapture()
        schedulePrefetch()
    }

    func scrubbingBegan(at position: Double) {
        isScrubbing = true
        fingerMoving = false
        fingerRestTask?.cancel()
        anchor = position
        updateCapture()
        schedulePrefetch()
    }

    func anchorMoved(to position: Double) {
        guard position.isFinite else { return }
        anchor = position
        if isScrubbing {
            fingerMoving = true
            fingerRestTask?.cancel()
            fingerRestTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self else { return }
                self.fingerMoving = false
                self.schedulePrefetch()
            }
        }
        schedulePrefetch()
    }

    func scrubbingEnded(at position: Double?) {
        isScrubbing = false
        fingerMoving = false
        fingerRestTask?.cancel()
        fingerRestTask = nil
        if let position { anchor = position }
        updateCapture()
        schedulePrefetch()
    }

    /// 1.3.3：播放器开始跳转。精确跳转（手停下、松手时那一下，用户在等它出画面）先把后台解码停掉，解码器让给它。
    func playerSeekStarted(exact: Bool) {
        playerSeeking = true
        if exact {
            stopJob()
        }
    }

    /// 1.3.3：播放器跳完了，后台可以接着补画面。
    func playerSeekEnded() {
        guard playerSeeking else { return }
        playerSeeking = false
        schedulePrefetch()
    }

    /// 手指下的位置附近有没有缓存画面，有就返回它的时间。
    func nearestTime(to time: Double) -> Double? {
        guard isEnabled else { return nil }
        return index.nearest(to: time)?.time
    }

    /// 1.3.4 实测：`time` 之前 `seconds` 秒里缓存了几张画面。
    func framesBefore(_ time: Double, seconds: Double) -> Int {
        guard time.isFinite else { return 0 }
        return index.times(in: max(time - seconds, 0)...time).count
    }

    func frame(near time: Double) -> Frame? {
        guard isEnabled, let entry = index.nearest(to: time), let buffer = buffers[entry.id] else { return nil }
        return Frame(time: entry.time, buffer: buffer)
    }

    /// 全部扔掉（切到后台、内存紧张、画面换了处理方式时）。
    func clear() {
        generation += 1
        stopJob()
        captureBusy = false
        attempted.removeAll()
        _ = index.removeAll()
        buffers.removeAll()
    }

    /// 关掉播放界面时调用。
    func shutDown() {
        clear()
        isShutDown = true
        fingerRestTask?.cancel()
        fingerRestTask = nil
        captureLink?.invalidate()
        captureLink = nil
        compositionObservation?.invalidate()
        compositionObservation = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        if playerItem.outputs.contains(where: { $0 === output }) {
            playerItem.remove(output)
        }
    }

    private func compositionChanged(attached: Bool) {
        guard attached != compositionAttached else { return }
        compositionAttached = attached
        // 存下的画面是没处理过的，和现在画面上的不一样了：扔掉
        clear()
        updateCapture()
        schedulePrefetch()
    }

    private func memoryWarning() {
        clear()
        budgetBytes = max(budgetBytes / 2, 40 << 20)
        NSLog("Nyx：内存紧张，往回拖的缓存清空，上限降到 %ld MB", budgetBytes >> 20)
    }

    // MARK: - 播放 / 拖动时顺手存下画出来的画面

    private func updateCapture() {
        let wanted = isEnabled && (isPlaying || isScrubbing)
        if wanted, captureLink == nil {
            let link = CADisplayLink(target: CaptureTarget(self), selector: #selector(CaptureTarget.tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            captureLink = link
        } else if !wanted, let link = captureLink {
            link.invalidate()
            captureLink = nil
        }
    }

    fileprivate func captureTick() {
        guard isEnabled else { return }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime) else { return }
        var displayTime = CMTime.invalid
        guard let source = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime) else { return }
        let time = displayTime.seconds
        guard time.isFinite else { return }
        if isPlaying, !isScrubbing {
            anchor = time
        }
        guard !captureBusy, index.wants(time) else { return }
        captureBusy = true
        let scaler = captureScaler
        let token = generation
        let frame = SendableBuffer(buffer: source)
        captureQueue.async { [weak self] in
            let small = scaler.scale(frame.buffer).map { SendableBuffer(buffer: $0) }
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                self.captureBusy = false
                if let small {
                    self.store([DecodedFrame(time: time, buffer: small.buffer)])
                }
            }
        }
    }

    // MARK: - 存进缓存

    private func store(_ frames: [DecodedFrame]) {
        guard isEnabled else { return }
        for frame in frames where index.insert(time: frame.time, id: nextID) {
            buffers[nextID] = frame.buffer
            nextID += 1
            frameBytes = FrameScaler.byteCount(of: frame.buffer)
        }
        for id in index.evict(toCount: maxFrames, around: anchor) {
            buffers[id] = nil
        }
    }

    // MARK: - 后台补齐当前位置之前的一段

    /// 1.3.4 实测：上一次要不要开后台解码、为什么没开（界面测试的探针里显示）。
    private(set) var prefetchNote = "-"

    private func schedulePrefetch() {
        // 1.3.4：播放中也补（以前只在暂停、拖动时补）。实测边播边快进后再往回滑，跳过去的地方一张缓存都没有，
        // 只能让播放器往回精确跳，10 秒一个关键帧的片子一跳要 0.6～0.8 秒，画面像冻住。播放中限速、低优先级，不和播放抢。
        guard isEnabled, let track else {
            prefetchNote = "off"
            if !isEnabled {
                stopJob()
            }
            return
        }
        let low = anchor - window
        if let job {
            // 正在解的那段离手指太远了（比如一下拖出去很远）：不要了，等手指停下再从那里重新开始
            if job.range.upperBound < low - 1 || job.range.lowerBound > anchor + 1 {
                stopJob()
            } else {
                prefetchNote = String(format: "busy%.0f-%.0f@%.0f", job.range.lowerBound, job.range.upperBound, anchor)
                return
            }
        }
        // 1.3.3：拖进度条时手指每动一下都离正在解的那段很远，以前每动一下就停一个、开一个新的，
        // 停掉的还没退出新的就开了，一秒能叠出几十个解码，和播放器抢解码器，进度条拖着画面跟不上、松手后半天才停好。
        // 现在：停掉的那个真正退出、手指停下、播放器跳完，三样都满足才开新的。
        guard stoppingJob == nil, !fingerMoving, !playerSeeking else {
            prefetchNote = stoppingJob != nil
                ? String(format: "stopping%.0fms,first%.0fms", (CACurrentMediaTime() - stoppingSince) * 1000, DecodeJob.lastFirstSampleMs)
                : (fingerMoving ? "finger" : "seeking")
            return
        }
        guard let range = ScrubPrefetch.nextRange(
            index: index,
            anchor: anchor,
            window: window,
            chunk: ScrubPrefetch.chunkLength(keyFrameInterval: keyFrameInterval),
            duration: duration,
            skipping: attempted
        ) else {
            prefetchNote = String(format: "full@%.0f/w%.0f/a%d", anchor, window, attempted.count)
            return
        }
        prefetchNote = String(format: "start%.0f-%.0f%@", range.lowerBound, range.upperBound, isPlaying ? "p" : "")
        let token = generation
        let decode = DecodeJob(
            asset: asset,
            track: track,
            range: range,
            existing: index.times(in: (range.lowerBound - 1)...(range.upperBound + 1)),
            urgent: isScrubbing,
            paced: isPlaying && !isScrubbing,
            deliver: { [weak self] frames in
                guard let self, token == self.generation else { return }
                self.store(frames)
            },
            finish: { [weak self] job in
                guard let self else { return }
                if self.stoppingJob === job {
                    // 叫停的那个真正退出了：可以开下一个
                    self.stoppingJob = nil
                    self.schedulePrefetch()
                    return
                }
                guard token == self.generation, self.job === job else { return }
                self.job = nil
                if !job.isCancelled {
                    // 解完了还有空档：这里解不出画面，记下来不再解
                    let leftover = self.index.uncovered(in: job.range)
                    self.attempted.append(contentsOf: leftover)
                }
                self.schedulePrefetch()
            }
        )
        job = decode
        jobsStarted += 1
        decode.start()
    }

    /// 叫停正在跑的解码（解完手上这一张就退出），退出前记在 `stoppingJob`。
    private func stopJob() {
        guard let job else { return }
        job.cancel()
        if stoppingJob == nil {
            stoppingJob = job
            stoppingSince = CACurrentMediaTime()
        }
        self.job = nil
    }
}

// MARK: - 后台解码一段

/// 在后台把 `range` 这一段视频解码、缩小，每攒几张送回主线程。
private final class DecodeJob: @unchecked Sendable {
    let range: ClosedRange<Double>
    private let asset: AVAsset
    private let track: AVAssetTrack
    private let existing: [Double]
    private let urgent: Bool
    /// 1.3.4：播放中开的：限速，每秒最多解 `pacedFramesPerSecond` 张，给播放让路。
    private let paced: Bool
    static let pacedFramesPerSecond = 180.0
    private let deliver: @MainActor ([DecodedFrame]) -> Void
    private let finish: @MainActor (DecodeJob) -> Void
    private let lock = NSLock()
    private var cancelled = false

    private static let countLock = NSLock()
    nonisolated(unsafe) private static var running = 0
    nonisolated(unsafe) private static var peak = 0
    static var runningNow: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return running
    }

    static var peakRunning: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return peak
    }

    init(
        asset: AVAsset,
        track: AVAssetTrack,
        range: ClosedRange<Double>,
        existing: [Double],
        urgent: Bool,
        paced: Bool,
        deliver: @escaping @MainActor ([DecodedFrame]) -> Void,
        finish: @escaping @MainActor (DecodeJob) -> Void
    ) {
        self.asset = asset
        self.track = track
        self.range = range
        self.existing = existing
        self.urgent = urgent
        self.paced = paced
        self.deliver = deliver
        self.finish = finish
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// 1.3.4 实测：上一个解码从开始读到拿到第一张画面用了多久（毫秒）。
    nonisolated(unsafe) static var lastFirstSampleMs = 0.0
    private var reader: AVAssetReader?

    func cancel() {
        lock.lock()
        cancelled = true
        let reader = self.reader
        lock.unlock()
        // 1.3.4：关键画面隔得远时，读第一张前要先在里面默默解很多张，光设标记要等它解完才退出；
        // 直接叫停读取，让它马上退出
        reader?.cancelReading()
    }

    func start() {
        let qos: DispatchQoS.QoSClass = urgent ? .userInitiated : .utility
        DispatchQueue.global(qos: qos).async { [self] in
            Self.countLock.lock()
            Self.running += 1
            Self.peak = max(Self.peak, Self.running)
            Self.countLock.unlock()
            self.run()
            Self.countLock.lock()
            Self.running -= 1
            Self.countLock.unlock()
            let finish = self.finish
            Task { @MainActor in
                finish(self)
            }
        }
    }

    private func run() {
        guard let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return }
        reader.add(output)
        let start = CMTime(seconds: max(range.lowerBound, 0), preferredTimescale: 600)
        let end = CMTime(seconds: range.upperBound + 0.02, preferredTimescale: 600)
        reader.timeRange = CMTimeRange(start: start, end: end)
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        self.reader = reader
        lock.unlock()
        defer {
            lock.lock()
            self.reader = nil
            lock.unlock()
        }
        guard reader.startReading() else { return }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        let scaler = FrameScaler()
        let limit = ScrubFrameIndex.spacing * 0.75
        var lastKept = -Double.infinity
        var batch: [DecodedFrame] = []
        var batchStarted = CACurrentMediaTime()
        let deliver = self.deliver
        let began = CACurrentMediaTime()
        var decoded = 0
        func flush() {
            guard !batch.isEmpty else { return }
            let frames = batch
            batch.removeAll()
            Task { @MainActor in
                deliver(frames)
            }
        }
        while !isCancelled, let sample = output.copyNextSampleBuffer() {
            decoded += 1
            if decoded == 1 { Self.lastFirstSampleMs = (CACurrentMediaTime() - began) * 1000 }
            if paced {
                let ahead = Double(decoded) / Self.pacedFramesPerSecond - (CACurrentMediaTime() - began)
                if ahead > 0.005 { Thread.sleep(forTimeInterval: ahead) }
            }
            guard let source = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time.isFinite, time >= range.lowerBound - 0.5, time <= range.upperBound + 0.5 else { continue }
            guard time - lastKept >= limit, !Self.isNear(time, existing, limit) else { continue }
            lastKept = time
            guard let small = scaler.scale(source) else { continue }
            batch.append(DecodedFrame(time: time, buffer: small))
            // 攒 4 张或 40 毫秒送一次：太勤占主线程，太少手指先到了画面还没送到
            if batch.count >= 4 || CACurrentMediaTime() - batchStarted > 0.04 {
                flush()
                batchStarted = CACurrentMediaTime()
            }
        }
        flush()
    }

    private static func isNear(_ time: Double, _ sorted: [Double], _ limit: Double) -> Bool {
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < time { low = mid + 1 } else { high = mid }
        }
        if low < sorted.count, sorted[low] - time < limit { return true }
        if low > 0, time - sorted[low - 1] < limit { return true }
        return false
    }
}

// MARK: - 小工具

struct DecodedFrame: @unchecked Sendable {
    let time: Double
    let buffer: CVPixelBuffer
}

private struct SendableBuffer: @unchecked Sendable {
    let buffer: CVPixelBuffer
}

/// CADisplayLink 会强引用 target：中间隔一层弱引用，缓存才能被释放。
private final class CaptureTarget: NSObject {
    weak var cache: ScrubFrameCache?

    init(_ cache: ScrubFrameCache) {
        self.cache = cache
    }

    @objc func tick() {
        MainActor.assumeIsolated {
            cache?.captureTick()
        }
    }
}

/// 把解出来的原尺寸画面缩成长边 720 的小图（GPU 做，很快）。一个实例只能在一个线程里用。
final class FrameScaler: @unchecked Sendable {
    static let maxLongEdge = 720

    private var session: VTPixelTransferSession?

    init() {
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
    }

    deinit {
        if let session {
            VTPixelTransferSessionInvalidate(session)
        }
    }

    static func targetSize(width: Int, height: Int) -> (Int, Int) {
        let longEdge = max(width, height)
        let scale = longEdge > maxLongEdge ? Double(maxLongEdge) / Double(longEdge) : 1
        let w = max(2, Int((Double(width) * scale).rounded()) & ~1)
        let h = max(2, Int((Double(height) * scale).rounded()) & ~1)
        return (w, h)
    }

    func scale(_ source: CVPixelBuffer) -> CVPixelBuffer? {
        guard let session else { return nil }
        let (width, height) = Self.targetSize(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source))
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var created: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            attributes as CFDictionary, &created
        )
        guard status == kCVReturnSuccess, let destination = created else { return nil }
        // 颜色信息（色域、YUV 矩阵）跟原画面一样
        CVBufferPropagateAttachments(source, destination)
        guard VTPixelTransferSessionTransferImage(session, from: source, to: destination) == noErr else { return nil }
        return destination
    }

    static func byteCount(of buffer: CVPixelBuffer) -> Int {
        let planes = CVPixelBufferGetPlaneCount(buffer)
        if planes == 0 {
            return CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
        }
        var total = 0
        for plane in 0..<planes {
            total += CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
        }
        return total
    }
}
