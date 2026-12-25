import AVFoundation
import CoreVideo
import UIKit

/// 拖动用的「提前备好的画面」（1.2.1 起只备往回的二十多秒；1.4 起当前位置前后各 60 秒；1.5 起整部片子还有疏一点的一套）。
///
/// 这里管和界面、系统打交道的事：什么时候能备、内存紧张、手机发烫、画中画、切到后台、亮度增强，还有从播放器抄画面。
/// 画面存在 ScrubShelf；先备哪里、用多大力气的规则在 Core（ScrubPlanner 等，有自动测试）；
/// 解码在 ScrubFiller，压缩在 ScrubPicture，解开、调亮在 ScrubViewer。
///
/// 画面从两处来：
/// - 后台从文件里解：先是手指 / 播放位置旁边几秒，再是前后各 60 秒和整部片子的关键帧，最后把整部片子补密；
/// - 播放 / 拖动时顺手存下播放器画出来的画面（`AVPlayerItemVideoOutput`，不多解码一次），后台还没备到时用得上。
/// 都缩小、压缩后存着，一张几十 KB，总量按手机内存定。
///
/// 不备的情况：不是本机文件（iCloud 上还没下载的相册视频）、「照片」里编辑过的视频（自己带着画面处理）、
/// 只有杜比视界一种画面的片子（颜色要系统专门换算，自己解出来是偏色的）。
/// 这时和 1.1.2 一样，全靠播放器跳。
@MainActor
final class ScrubFrameCache {
    private let playerItem: AVPlayerItem
    private let asset: AVAsset
    private let output: AVPlayerItemVideoOutput
    private let shelf = ScrubShelf(packer: ScrubFrameCache.makePacker())
    private let viewer = ScrubViewer()

    /// 视频能不能备（本机文件、有画面轨道、没带自己的画面处理）。
    private var supported = false
    private var isPrepared = false
    private var isShutDown = false
    /// 1.3：画中画小窗播放时不备（播放界面看不见，用不上，还占内存）。
    private var isSuspended = false
    /// 1.4：App 在后台：不备（系统不让用解码器，占着内存还容易被关掉）。
    private var isInBackground = false
    private var isEnabled: Bool { supported && !isShutDown && !isSuspended && !isInBackground }

    /// 1.4：画面正在调亮（亮度超过 100%）。
    private var boost: BoostRenderer?
    /// 调亮过一次以后，不再从播放器抄画面：抄来的可能是调亮过的，再调一次就太亮了。后台备的都是原样的。
    private var hasBoosted = false
    /// HDR 片子调亮时，播放器会先把画面换算成普通亮度，小图没法做得一模一样，这时还是让播放器跳。
    private var isHDR = false
    private var canShow: Bool { isEnabled && !(isHDR && boost != nil) }

    private var isPlaying = false
    private var isScrubbing = false
    /// 刚打开视频、刚从后台回来：先让播放器把画面放出来，过一会儿再开始备。
    private var isWarmedUp = false
    private var warmUpTask: Task<Void, Never>?
    private var openSoonTask: Task<Void, Never>?

    /// 1.5：播放器实际每秒放出来几张、片子本来每秒几张。后台要是把播放拖慢了，就放慢一些（见 ScrubPlanner.playbackSeen）。
    private var videoTrack: AVPlayerItemTrack?
    private var nominalFrameRate = 0.0
    private var seenFrameRate = 0.0
    private var frameRateSeenAt = 0.0

    private var captureLink: CADisplayLink?
    private var captureBusy = false
    /// 优先级不能低：播放中处理器忙的时候，低优先级的排不上队，一张都抄不到（1.4 模拟器上量到的）
    private let captureQueue = DispatchQueue(label: "dev.local.infuse.scrub-capture", qos: .userInitiated)
    private var brokenPictures = 0
    private var observers: [NSObjectProtocol] = []

    /// 画面要怎么转（视频文件里写的方向，比如手机竖着拍的）。
    private(set) var rotation: CGFloat = 0
    var onRotationKnown: ((CGFloat) -> Void)?
    /// 1.4：又有画面解开了，可以换图了。
    var onPictureOpened: (() -> Void)?

    init(playerItem: AVPlayerItem) {
        self.playerItem = playerItem
        asset = playerItem.asset
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.suppressesPlayerRendering = false
        viewer.onOpened = { [weak self] in
            MainActor.assumeIsolated { self?.onPictureOpened?() }
        }
        viewer.onBroken = { [weak self] id in
            MainActor.assumeIsolated { self?.pictureBroken(id) }
        }
    }

    /// 界面测试带了这个启动参数（正式安装包里永远是 false）：
    /// - -uiTestingSmallPictures：存很小的压缩画面。模拟器没有编码芯片，按正常大小压缩太慢，会自动改存没压缩的；
    /// - -uiTestingPlainPictures：存没压缩的；
    /// - -uiTestingNoFill / -uiTestingNoCapture：后台不备 / 不从播放器抄（实测时对照用）。
    private static func testing(_ argument: String) -> Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(argument)
        #else
        return false
        #endif
    }

    private static func makePacker() -> PicturePacker {
        if testing("-uiTestingSmallPictures") {
            return PicturePacker(recipe: .init(longEdge: 320, bytesPerPicture: 8_000, nearby: 44 << 20, overview: 16 << 20), mode: .packed)
        }
        return PicturePacker(recipe: .forThisDevice(), mode: testing("-uiTestingPlainPictures") ? .plain : .automatic)
    }

    // MARK: - 打开

    /// 这个视频的关键帧间隔（秒）：打开后在后台量出来再告诉这里。
    func setKeyFrameInterval(_ seconds: Double) {
        shelf.setKeyFrameInterval(seconds)
    }

    /// 视频能播放之后调用一次：确认能不能备，过一会儿开始备。
    func prepare(duration: Double) {
        guard !isShutDown, !isPrepared else { return }
        isPrepared = true
        shelf.setDuration(duration)
        // 只备本机文件：iCloud 上还没下载的相册视频不为它联网
        if let urlAsset = asset as? AVURLAsset, !urlAsset.url.isFileURL { return }
        // 「照片」里编辑过的视频：从文件里解出来的是没编辑过的样子
        guard playerItem.videoComposition == nil else { return }
        observeSystem()
        Task { [weak self] in
            guard let self else { return }
            guard let track = try? await self.asset.loadTracks(withMediaType: .video).first else { return }
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let fps = (try? await track.load(.nominalFrameRate)) ?? 0
            let traits = (try? await track.load(.mediaCharacteristics)) ?? []
            let formats = (try? await track.load(.formatDescriptions)) ?? []
            let isLocal = await Self.isOnThisDevice((self.asset as? AVURLAsset)?.url)
            guard !self.isShutDown else { return }
            let codecs = formats.map { CMFormatDescriptionGetMediaSubType($0) }
            guard !codecs.contains(where: { Self.dolbyOnlyCodecs.contains($0) }) else { return }
            if fps > 1 {
                self.shelf.setFrameDuration(1 / Double(fps))
                self.nominalFrameRate = Double(fps)
            }
            self.isHDR = traits.contains(.containsHDRVideo)
            self.rotation = Self.rightAngle(of: transform)
            self.onRotationKnown?(self.rotation)
            // 从播放器抄来的 HDR 画面会被换算成普通亮度，和后台备的不一样：HDR 片子只用后台备的
            if !self.isHDR { self.playerItem.add(self.output) }
            self.shelf.setOnlyNearby(!isLocal)
            if !Self.testing("-uiTestingNoFill") {
                self.shelf.attach(ScrubFiller(asset: self.asset, track: track, packer: self.shelf.packer))
            }
            self.supported = true
            self.updateCapture()
            self.warmUp()
        }
    }

    /// 片子在这台机器自己的盘上，还是网络硬盘上（「添加文件夹」可以加网络硬盘）。看不出来就当在自己的盘上。
    nonisolated private static func isOnThisDevice(_ url: URL?) async -> Bool {
        (try? url?.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal ?? true
    }

    /// 只有杜比视界一种画面的编码（dvh1、dvhe、dav1）。
    private static let dolbyOnlyCodecs: Set<FourCharCode> = [0x6476_6831, 0x6476_6865, 0x6461_7631]

    private func warmUp() {
        isWarmedUp = false
        warmUpTask?.cancel()
        warmUpTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.isWarmedUp = true
            self.refresh()
        }
    }

    /// 能不能备变了：告诉 ScrubShelf，接着安排。
    private func refresh() {
        shelf.isOpen = isWarmedUp && canShow
        shelf.plan()
    }

    private func observeSystem() {
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (ScrubFrameCache) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self { action(self) }
                }
            })
        }
        observe(UIApplication.didReceiveMemoryWarningNotification) { $0.memoryWarning() }
        observe(.NSProcessInfoPowerStateDidChange) { $0.powerChanged() }
        observe(ProcessInfo.thermalStateDidChangeNotification) { $0.powerChanged() }
        powerChanged()
    }

    private func memoryWarning() {
        forgetEverything { shelf.halveBudget() }
        NSLog("Nyx：内存紧张，备好的画面清空，以后只用一半（%ld MB）", (shelf.planner.budget.nearby + shelf.planner.budget.overview) >> 20)
        shelf.plan()
    }

    private func powerChanged() {
        let info = ProcessInfo.processInfo
        shelf.setSavePower(info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical)
    }

    /// 视频方向转了多少（只取 90 度的整数倍）。
    private static func rightAngle(of transform: CGAffineTransform) -> CGFloat {
        let angle = atan2(Double(transform.b), Double(transform.a))
        let quarter = (angle / (Double.pi / 2)).rounded()
        return CGFloat(quarter * Double.pi / 2)
    }

    // MARK: - 外面告诉它的事

    func playerStatusChanged(_ status: AVPlayer.TimeControlStatus) {
        let playing = status == .playing
        if playing != isPlaying {
            isPlaying = playing
            seenFrameRate = 0
            updateCapture()
        }
        shelf.playerChanged(isPlaying: playing, isBuffering: status == .waitingToPlayAtSpecifiedRate)
    }

    /// 1.5：长按 2 倍速 / 松开：加速时播放器要多解一倍的画面，后台不赶。
    func setSpedUp(_ on: Bool) {
        shelf.setSpedUp(on)
    }

    /// 播放中位置往前走了（每秒 30 次）。
    func playbackMoved(to position: Double) {
        guard isPlaying, !isScrubbing else { return }
        shelf.played(to: position)
        let now = CACurrentMediaTime()
        guard isEnabled, nominalFrameRate > 0, now - frameRateSeenAt >= 0.5 else { return }
        frameRateSeenAt = now
        if videoTrack == nil {
            videoTrack = playerItem.tracks.first { $0.assetTrack?.mediaType == .video }
        }
        seenFrameRate = Double(videoTrack?.currentVideoFrameRate ?? 0)
        shelf.playbackSeen(rate: seenFrameRate, nominal: nominalFrameRate)
    }

    /// 跳到别处、重新打开播放界面。
    func moved(to position: Double) {
        shelf.moved(to: position)
    }

    /// 1.3：画中画开始时停下并清空，结束后从 `position` 重新备。
    func setSuspended(_ suspended: Bool, at position: Double) {
        guard suspended != isSuspended else { return }
        isSuspended = suspended
        restart(clearing: suspended, at: position)
    }

    /// 1.4：切到后台时清空、放掉解码器；回来后从 `position` 重新备。
    func setInBackground(_ background: Bool, at position: Double) {
        guard background != isInBackground else { return }
        isInBackground = background
        restart(clearing: background, at: position)
    }

    private func restart(clearing: Bool, at position: Double) {
        if clearing {
            forgetEverything { shelf.clear() }
            shelf.release()
            viewer.release()
        } else {
            shelf.moved(to: position)
            // 刚回来那一刻系统可能还没把解码器还给我们
            warmUp()
        }
        updateCapture()
        refresh()
    }

    /// 1.4：画面开始调亮 / 不调亮了 / 换了强度。备好的都是原样的画面，留着接着用，解开时再按同样的强度调亮。
    func boostChanged(_ renderer: BoostRenderer?) {
        boost = renderer
        if renderer != nil { hasBoosted = true }
        viewer.setTint(renderer)
        updateCapture()
        refresh()
        // 强度定下来以后，先把当前位置旁边的几张解开、调亮：第一次最慢，别等手指滑起来才做
        openSoonTask?.cancel()
        guard renderer != nil else { return }
        openSoonTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self, !self.isScrubbing else { return }
            self.open(at: self.shelf.planner.anchor, velocity: 0)
        }
    }

    /// 手指刚按下、还没开始拖。
    func fingerDown() {
        shelf.fingerDown()
    }

    func scrubbingBegan(at position: Double, source: ScrubSource) {
        isScrubbing = true
        shelf.scrubbingBegan(at: position, source: source)
        updateCapture()
    }

    /// `speed`：手指每秒走多少秒片子，往回是负的。
    func fingerMoved(to position: Double, speed: Double) {
        shelf.fingerMoved(to: position, speed: speed)
    }

    /// 1.5：每次屏幕刷新都说一下手指现在多快：一停下，马上回头备它停的地方。
    func fingerSpeed(_ speed: Double) {
        shelf.fingerSpeed(speed)
    }

    func scrubbingEnded(at position: Double?) {
        isScrubbing = false
        shelf.scrubbingEnded(at: position)
        updateCapture()
    }

    /// 播放器开始跳转：精确跳转时后台马上让开（停在两张画面之间，跳完接着解）。
    func playerSeekStarted(exact: Bool) {
        shelf.seekStarted(exact: exact)
    }

    func playerSeekEnded() {
        shelf.seekEnded()
    }

    /// 关掉播放界面时调用。
    func shutDown() {
        forgetEverything { shelf.clear() }
        isShutDown = true
        refresh()
        shelf.release()
        viewer.release()
        warmUpTask?.cancel()
        warmUpTask = nil
        openSoonTask?.cancel()
        openSoonTask = nil
        captureLink?.invalidate()
        captureLink = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        if playerItem.outputs.contains(where: { $0 === output }) {
            playerItem.remove(output)
        }
    }

    /// 备好的全部扔掉。`body`：叫 ScrubShelf 怎么扔。
    private func forgetEverything(_ body: () -> Void) {
        body()
        captureBusy = false
        brokenPictures = 0
        viewer.flush()
    }

    // MARK: - 拖动时拿画面

    /// 手指在 `time`，备好的里面该显示哪一张；没有可用的返回 nil（让播放器跳）。
    func prepared(at time: Double) -> ScrubPrepared? {
        canShow ? shelf.prepared(at: time) : nil
    }

    /// 手指在 `time`、每秒走 `velocity` 秒视频：让后台先解开手指下这一张，再解手指前面的几张。
    func open(at time: Double, velocity: Double) {
        guard canShow else { return }
        viewer.want(shelf.wishes(at: time, velocity: velocity))
    }

    /// 解开了的里面，比屏幕上现在的（`shown`）更靠近 `time` 的一张。
    func openedPicture(near time: Double, shown: Double) -> ScrubViewer.Opened? {
        guard canShow else { return nil }
        return viewer.best(near: time, shown: shown)
    }

    /// 这一张解不开：扔掉，以后这里当作没备好（让播放器跳）。
    private func pictureBroken(_ id: Int) {
        shelf.remove(id: id)
        brokenPictures += 1
        if brokenPictures == 20 {
            NSLog("Nyx：备好的画面解不开，这个视频不用了")
            supported = false
            forgetEverything { shelf.clear() }
            refresh()
        }
    }

    // MARK: - 播放 / 拖动时顺手存下播放器画出来的画面

    private func updateCapture() {
        let wanted = isEnabled && !hasBoosted && !isHDR && (isPlaying || isScrubbing) && !Self.testing("-uiTestingNoCapture")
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
        guard isEnabled, !hasBoosted, !captureBusy else { return }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        // 后台已经备到这里了：不用再抄
        guard !shelf.planner.nearby.holds(itemTime.seconds), output.hasNewPixelBuffer(forItemTime: itemTime) else { return }
        var displayTime = CMTime.invalid
        guard let source = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime) else { return }
        let time = displayTime.seconds
        guard time.isFinite, shelf.planner.nearby.wants(time) else { return }
        captureBusy = true
        let packer = shelf.packer
        let token = shelf.generation
        let frame = SendableBuffer(buffer: source)
        captureQueue.async { [weak self] in
            // 编码器喜欢攒一批才交：一张一张地抄，每张都要它马上交出来
            packer.pack(frame.buffer, batch: 1) { picture in
                guard let picture else { return }
                let result = TimedPicture(time: time, picture: picture)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, token == self.shelf.generation, self.isEnabled else { return }
                        self.shelf.capture(result)
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, token == self.shelf.generation else { return }
                    self.captureBusy = false
                }
            }
        }
    }

    // MARK: - 「显示滑动数据」和界面测试的探针里显示的

    /// `time` 前后各连着备好了多少秒。
    func readySeconds(around time: Double) -> (behind: Double, ahead: Double) {
        guard canShow, time.isFinite else { return (0, 0) }
        return shelf.planner.ready(around: time)
    }

    /// 整部片子那套（1.5）：备了几张、平均隔多久一张（秒）、还有几个关键帧没备。没有这一套（看不了目录）是 nil。
    var overview: (count: Int, spacing: Double, pending: Int)? {
        let set = shelf.planner.overview
        guard canShow, set.knowsKeyFrames else { return nil }
        let entries = set.index.entries
        let span = (entries.last?.time ?? 0) - (entries.first?.time ?? 0)
        return (entries.count, entries.count > 1 ? span / Double(entries.count - 1) : 0, set.pending.count)
    }

    /// 播放中：播放器实际每秒放出来几张、片子本来每秒几张。没在播、系统还没给出数时是 nil。
    var playingFrameRate: (rate: Double, nominal: Double)? {
        isPlaying && seenFrameRate > 0 ? (seenFrameRate, nominalFrameRate) : nil
    }

    /// 播放时备得比播得慢，先不备，只靠顺手抄。暂停了照样全速备。
    var fallsBehind: Bool { shelf.planner.fallsBehind(at: CACurrentMediaTime()) }
    /// 1.5：播放掉过帧，这一阵不赶着备。
    var isCautious: Bool { shelf.planner.isCautious(at: CACurrentMediaTime()) }

    /// 前后 60 秒那套备好了几张。
    var frameCount: Int { shelf.frameCount }
    /// 两套一共占多少内存（字节）。
    var byteCount: Int { shelf.byteCount }
    /// 压缩用不了、太慢，存的是没压缩的小图。
    var usesPlainPictures: Bool { shelf.packer.usesPlainPictures }
    /// 备一张（解原片、缩小、压缩）、压缩一张、解开一张实测要多久（秒）。
    var decodingCost: Double? { shelf.decodingCost }
    var packingCost: Double? { shelf.packer.measuredCost }
    var openingCost: (average: Double, longest: Double)? { viewer.openingCost }

    /// 1.3.4 实测：`time` 之前 `seconds` 秒里备好了几张画面。
    func framesBefore(_ time: Double, seconds: Double) -> Int {
        guard time.isFinite else { return 0 }
        return shelf.planner.nearby.times(in: max(time - seconds, 0)...max(time, 0)).count
    }

    /// 1.3.3：开过几趟后台解码；同时在跑的最多有几个；现在有几个在跑（1.3.4，滑动成绩单用）。
    var jobsStarted: Int { shelf.planner.jobsStarted }
    var peakRunningJobs: Int { ScrubFiller.peakRunning }
    nonisolated static var runningJobs: Int { ScrubFiller.runningNow }
    /// 1.4：解一会儿、歇一会儿的时候：歇过几次、每次平均忙多少、歇多少毫秒、催过解码器几次。
    var fillingPace: String {
        let times = ScrubFiller.batchTimes
        guard times.count > 0 else { return "-" }
        let each = 1000 / Double(times.count)
        return "\(times.count):\(Int(times.busy * each)):\(Int(times.rest * each)):\(shelf.filler?.nudges ?? 0)"
    }
}

// MARK: - 小工具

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
