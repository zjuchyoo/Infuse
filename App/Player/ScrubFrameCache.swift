import AVFoundation
import CoreVideo
import UIKit

/// 拖动用的「提前备好的画面」（1.2.1 起只备往回的二十多秒；1.4 起当前位置前后各 60 秒）。
/// 规则在 Core 的 FrameCache.swift（有自动测试），解码在 ScrubFiller，压缩在 ScrubPicture，解开、调亮在 ScrubViewer。
///
/// 画面从两处来：
/// - 后台从文件里解出当前位置前后各 60 秒，离当前位置最近的先解。播放中只用一部分力气，播放器要跳转时马上让开；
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
    private let packer = ScrubFrameCache.makePacker()
    private let viewer = ScrubViewer()
    private var filler: ScrubFiller?
    private var duration: Double = 0

    private var index = ScrubFrameIndex()
    private var pictures: [Int: ScrubPicture] = [:]
    private var nextID = 0
    /// 每次清空加一：清空之前发出的任务送回来的画面不要。
    private var generation = 0

    /// 视频能不能备（本机文件、有画面轨道、没带自己的画面处理）。
    private var supported = false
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

    private var budgetBytes: Int
    /// 实际发现内存放不下前后各 60 秒时，缩到这么多秒。
    private var reachCap = ScrubPrefetch.fullReach

    /// 手指 / 播放位置：内存满了先扔离它远的，后台从它往两边备。
    private var anchor: Double = 0
    private var heading = ScrubHeading.none
    private var isPlaying = false
    private var isBuffering = false
    private var isScrubbing = false
    /// 拖动中手指还在动（停下 0.25 秒才算停）。
    private var fingerMoving = false
    private var fingerRestTask: Task<Void, Never>?
    /// 1.3.3：播放器正在跳转：解码器先让给它。
    private var playerSeeking = false
    /// 刚打开视频、刚从后台回来：先让播放器把画面放出来，过一会儿再开始备。
    private var isWarmedUp = false
    private var warmUpTask: Task<Void, Never>?
    private var openSoonTask: Task<Void, Never>?
    private var savePower = false
    private var lastPlanned: Double = 0

    var keyFrameInterval = ScrubSeekPolicy.defaultKeyFrameInterval
    /// 视频一帧的时长（秒）。
    private(set) var frameDuration: Double {
        get { index.frameDuration }
        set { index.frameDuration = newValue }
    }

    private var captureLink: CADisplayLink?
    private var captureBusy = false
    /// 优先级不能低：播放中处理器忙的时候，低优先级的排不上队，一张都抄不到（1.4 模拟器上量到的）
    private let captureQueue = DispatchQueue(label: "dev.local.infuse.scrub-capture", qos: .userInitiated)

    private struct Job {
        let id: Int
        /// 正在解的一整截：从关键帧到下一个关键帧。刚开始、还没找到关键帧时，是要的那一小截
        var span: ClosedRange<Double>
        var stopping = false
        /// 备的时候内存满了、扔过画面：这一段的空档不能当成「备不出来」
        var evicted = false
    }

    private var job: Job?
    /// 备过但没出画面的地方（片头之前、坏的片段），不再反复备。
    private var attempted: [ClosedRange<Double>] = []
    /// 连着几段都解不了：这个视频就不备了。
    private var failures = 0
    /// 边播边备，备得比播得还慢的次数；下次什么时候再试（CACurrentMediaTime）。
    private var fellBehind = 0
    private var retryAt: Double = 0
    /// 播放时先不备，只靠顺手抄（「显示滑动数据」和界面测试的探针里显示）。暂停了照样全速备。
    var fallsBehind: Bool { CACurrentMediaTime() < retryAt }
    private var brokenPictures = 0
    private var observers: [NSObjectProtocol] = []

    /// 备好了几张（界面测试的探针里显示）。
    var frameCount: Int { index.count }
    /// 1.3.3：开过几段后台解码（界面测试的探针里显示）。
    private(set) var jobsStarted = 0
    /// 同时在跑的后台解码最多有几个（界面测试的探针里显示）。
    var peakRunningJobs: Int { ScrubFiller.peakRunning }
    /// 1.4：慢慢备的时候一批（4 张）平均忙多少、歇多少毫秒、催过解码器几次（界面测试的探针里显示）。
    var fillingPace: String {
        let times = ScrubFiller.batchTimes
        guard times.count > 0 else { return "-" }
        let each = 1000 / Double(times.count)
        return "\(times.count):\(Int(times.busy * each)):\(Int(times.rest * each)):\(filler?.nudges ?? 0)"
    }
    /// 1.3.4：现在有几个后台解码在跑（滑动成绩单用）。
    nonisolated static var runningJobs: Int { ScrubFiller.runningNow }
    /// 一共占多少内存（字节，界面测试的探针里显示）。
    var byteCount: Int { index.byteCount }
    /// 压缩用不了、太慢，存的是没压缩的小图（「显示滑动数据」和界面测试的探针里显示）。
    var usesPlainPictures: Bool { packer.usesPlainPictures }
    /// 压缩一张、解开一张实测要多久（秒，「显示滑动数据」里显示）。
    var packingCost: Double? { packer.measuredCost }
    var openingCost: (average: Double, longest: Double)? { viewer.openingCost }

    /// 画面要怎么转（视频文件里写的方向，比如手机竖着拍的）。
    private(set) var rotation: CGFloat = 0
    var onRotationKnown: ((CGFloat) -> Void)?
    /// 1.4：又有画面解开了，可以换图了。
    var onPictureOpened: (() -> Void)?

    init(playerItem: AVPlayerItem) {
        self.playerItem = playerItem
        asset = playerItem.asset
        budgetBytes = packer.recipe.budget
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

    deinit {
        filler?.stop()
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
            return PicturePacker(recipe: .init(longEdge: 320, bytesPerPicture: 8_000, budget: 60 << 20), mode: .packed)
        }
        return PicturePacker(recipe: .forThisDevice(), mode: testing("-uiTestingPlainPictures") ? .plain : .automatic)
    }

    /// 视频能播放之后调用一次：确认能不能备，过一会儿开始备。
    func prepare(duration: Double) {
        guard !isShutDown, filler == nil else { return }
        self.duration = duration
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
            guard !self.isShutDown else { return }
            let codecs = formats.map { CMFormatDescriptionGetMediaSubType($0) }
            guard !codecs.contains(where: { Self.dolbyOnlyCodecs.contains($0) }) else { return }
            if fps > 1 { self.frameDuration = 1 / Double(fps) }
            self.isHDR = traits.contains(.containsHDRVideo)
            self.rotation = Self.rightAngle(of: transform)
            self.onRotationKnown?(self.rotation)
            // 从播放器抄来的 HDR 画面会被换算成普通亮度，和后台备的不一样：HDR 片子只用后台备的
            if !self.isHDR { self.playerItem.add(self.output) }
            if !Self.testing("-uiTestingNoFill") {
                self.filler = ScrubFiller(asset: self.asset, track: track, packer: self.packer)
            }
            self.supported = true
            self.updateCapture()
            self.warmUp()
        }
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
            self.plan()
        }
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

    /// 视频方向转了多少（只取 90 度的整数倍）。
    private static func rightAngle(of transform: CGAffineTransform) -> CGFloat {
        let angle = atan2(Double(transform.b), Double(transform.a))
        let quarter = (angle / (Double.pi / 2)).rounded()
        return CGFloat(quarter * Double.pi / 2)
    }

    // MARK: - 外面告诉它的事

    func playerStatusChanged(_ status: AVPlayer.TimeControlStatus) {
        let playing = status == .playing
        let buffering = status == .waitingToPlayAtSpecifiedRate
        guard playing != isPlaying || buffering != isBuffering else { return }
        isPlaying = playing
        isBuffering = buffering
        updateCapture()
        plan()
    }

    /// 播放中位置往前走了（每秒 30 次）。
    func playbackMoved(to position: Double) {
        guard isPlaying, !isScrubbing, !playerSeeking, position.isFinite else { return }
        anchor = position
        // 离上次安排走了半秒才重新看一眼，平时不费力气。正在备的时候也要看：那一段可能已经播过去了；
        // 也可能因为跟不上正停着，到时间该再试了
        if abs(position - lastPlanned) >= 0.5 {
            plan(slack: ScrubPrefetch.slackWhilePlaying(keyFrameInterval: keyFrameInterval))
        }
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
            clear()
            filler?.release()
            viewer.release()
        } else {
            if position.isFinite { anchor = position }
            // 刚回来那一刻系统可能还没把解码器还给我们
            warmUp()
        }
        updateCapture()
        plan()
    }

    /// 1.4：画面开始调亮 / 不调亮了 / 换了强度。备好的都是原样的画面，留着接着用，解开时再按同样的强度调亮。
    func boostChanged(_ renderer: BoostRenderer?) {
        boost = renderer
        if renderer != nil { hasBoosted = true }
        viewer.setTint(renderer)
        updateCapture()
        plan()
        // 强度定下来以后，先把当前位置旁边的几张解开、调亮：第一次最慢，别等手指滑起来才做
        openSoonTask?.cancel()
        guard renderer != nil else { return }
        openSoonTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self, !self.isScrubbing else { return }
            self.open(at: self.anchor, velocity: 0)
        }
    }

    /// 手指刚按下、还没开始拖：后台先让开，等会儿第一跳、第一张换图不用排在它手上那几张后面。
    func fingerDown() {
        fingerMoved()
        updatePace()
    }

    func scrubbingBegan(at position: Double) {
        isScrubbing = true
        heading = .none
        anchor = position
        fingerMoved()
        updateCapture()
        plan()
    }

    func anchorMoved(to position: Double) {
        guard position.isFinite else { return }
        if isScrubbing {
            if position != anchor { heading = position > anchor ? .forward : .backward }
            fingerMoved()
        }
        anchor = position
        plan()
    }

    /// 手指在动；0.25 秒没有新动静才算停下。
    private func fingerMoved() {
        fingerMoving = true
        fingerRestTask?.cancel()
        fingerRestTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.fingerMoving = false
            self.plan()
        }
    }

    func scrubbingEnded(at position: Double?) {
        isScrubbing = false
        fingerMoving = false
        heading = .none
        fingerRestTask?.cancel()
        fingerRestTask = nil
        if let position { anchor = position }
        updateCapture()
        plan()
    }

    /// 播放器开始跳转：后台马上让开（停在两张画面之间，跳完接着解）。
    func playerSeekStarted() {
        playerSeeking = true
        updatePace()
    }

    func playerSeekEnded() {
        guard playerSeeking else { return }
        playerSeeking = false
        plan()
    }

    /// 全部扔掉（切到后台、内存紧张时）。
    func clear() {
        generation += 1
        stopJob()
        captureBusy = false
        attempted.removeAll()
        failures = 0
        brokenPictures = 0
        reachCap = ScrubPrefetch.fullReach
        _ = index.removeAll()
        pictures.removeAll()
        viewer.flush()
    }

    /// 关掉播放界面时调用。
    func shutDown() {
        clear()
        isShutDown = true
        filler?.release()
        viewer.release()
        fingerRestTask?.cancel()
        fingerRestTask = nil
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

    // MARK: - 拖动时拿画面

    /// 手指下的位置备好的是哪一张，返回它的时间；没备好返回 nil。
    func nearestTime(to time: Double) -> Double? {
        guard canShow else { return nil }
        return index.picture(at: time)?.time
    }

    /// 手指在 `time`、每秒走 `velocity` 秒视频：让后台先解开手指下这一张，再解手指前面的几张。
    func open(at time: Double, velocity: Double) {
        guard canShow, !index.isEmpty else { return }
        var seen = Set<Int>()
        var wishes: [ScrubViewer.Wish] = []
        for time in ScrubLookAhead.times(target: time, velocity: velocity, spacing: max(index.spacing, index.frameDuration)) {
            guard let entry = index.picture(at: time), seen.insert(entry.id).inserted, let picture = pictures[entry.id] else { continue }
            wishes.append(ScrubViewer.Wish(id: entry.id, time: entry.time, picture: picture))
        }
        viewer.want(wishes)
    }

    /// 解开了的里面，比屏幕上现在的（`shown`）更靠近 `time` 的一张。
    func openedPicture(near time: Double, shown: Double) -> ScrubViewer.Opened? {
        guard canShow else { return nil }
        return viewer.best(near: time, shown: shown)
    }

    /// 从 `time` 往前、往后各连着备好了多少秒。
    func readySeconds(around time: Double) -> (behind: Double, ahead: Double) {
        let limit = ScrubPrefetch.fullReach
        guard canShow, time.isFinite else { return (0, 0) }
        return (index.ready(from: time, forward: false, limit: limit), index.ready(from: time, forward: true, limit: limit))
    }

    /// 1.3.4 实测：`time` 之前 `seconds` 秒里备好了几张画面。
    func framesBefore(_ time: Double, seconds: Double) -> Int {
        guard time.isFinite else { return 0 }
        return index.times(in: max(time - seconds, 0)...max(time, 0)).count
    }

    /// 这一张解不开：扔掉，以后这里当作没备好（让播放器跳）。
    private func pictureBroken(_ id: Int) {
        index.remove(id: id)
        pictures[id] = nil
        brokenPictures += 1
        if brokenPictures == 20 {
            NSLog("Nyx：备好的画面解不开，这个视频不用了")
            supported = false
            clear()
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
        guard !index.holds(itemTime.seconds), output.hasNewPixelBuffer(forItemTime: itemTime) else { return }
        var displayTime = CMTime.invalid
        guard let source = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime) else { return }
        let time = displayTime.seconds
        guard time.isFinite, index.wants(time) else { return }
        captureBusy = true
        let packer = self.packer
        let token = generation
        let frame = SendableBuffer(buffer: source)
        captureQueue.async { [weak self] in
            packer.pack(frame.buffer) { picture in
                guard let picture else { return }
                let result = TimedPicture(time: time, picture: picture)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, token == self.generation else { return }
                        self.store([result])
                    }
                }
            }
            // 编码器喜欢攒一批才交：一张一张地抄，每张都要催它马上交出来
            packer.finish()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, token == self.generation else { return }
                    self.captureBusy = false
                }
            }
        }
    }

    // MARK: - 存

    private func store(_ batch: [TimedPicture]) {
        guard isEnabled else { return }
        for item in batch where index.insert(time: item.time, id: nextID, bytes: item.picture.byteCount) {
            pictures[nextID] = item.picture
            nextID += 1
        }
        if packer.usesPlainPictures, index.spacing < 1.0 / 15 {
            // 没压缩的小图一张大十倍：隔远一点存，和 1.3.7 一样每秒 15 张。压缩失败时漏掉的那几段重新备
            index.spacing = 1.0 / 15
            attempted.removeAll()
            // 不用压缩了，播放时可能就跟得上了：马上再试
            fellBehind = 0
            retryAt = 0
        }
        guard index.byteCount > budgetBytes else { return }
        for id in index.evict(toBytes: budgetBytes, around: anchor) {
            pictures[id] = nil
        }
        job?.evicted = true
        // 内存放不下前后各 `reach` 秒：以后少备一点，不然备了扔、扔了备，没完没了
        if let first = index.entries.first, let last = index.entries.last {
            let held = max(abs(first.time - anchor), abs(last.time - anchor))
            if held < reach { reachCap = max(held * 0.9, 5) }
        }
    }

    private func memoryWarning() {
        budgetBytes = max(budgetBytes / 2, 40 << 20)
        clear()
        NSLog("Nyx：内存紧张，备好的画面清空，上限降到 %ld MB", budgetBytes >> 20)
        plan()
    }

    private func powerChanged() {
        let info = ProcessInfo.processInfo
        savePower = info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
        plan()
    }

    // MARK: - 安排后台备哪里、用多大力气

    /// 前后各备多少秒。
    private var reach: Double {
        let bytes = index.count >= 50 ? index.byteCount / index.count : packer.recipe.bytesPerPicture
        let perSecond = min(1 / index.spacing, 1 / max(index.frameDuration, 0.001))
        return min(reachCap, ScrubPrefetch.reach(budget: budgetBytes, bytesPerPicture: bytes, picturesPerSecond: perSecond))
    }

    @discardableResult
    private func updatePace() -> ScrubFillPace {
        let ready = fingerMoving
            ? index.ready(from: anchor, forward: heading != .backward, limit: ScrubPrefetch.comfortable)
            : 0
        let pace = ScrubPrefetch.pace(
            isPlaying: isPlaying,
            playerSeeking: playerSeeking || isBuffering,
            fingerMoving: fingerMoving,
            ready: ready,
            savePower: savePower,
            cannotKeepUp: fallsBehind
        )
        filler?.setPace(pace)
        return pace
    }

    /// `slack`：手指旁边没备好的，要比正在备的近这么多秒，才放下正在备的（见 ScrubPrefetch.shouldSwitch）。
    private func plan(slack: Double = 3) {
        guard let filler, isWarmedUp else { return }
        guard canShow, failures < 4 else {
            stopJob()
            return
        }
        lastPlanned = anchor
        let pace = updatePace()
        if let job {
            if !job.stopping, isUseless(job, slack: slack) { stopJob() }
            return
        }
        guard pace != .paused, let range = nextRange() else { return }

        jobsStarted += 1
        let id = jobsStarted
        let token = generation
        job = Job(id: id, span: range)
        // 从关键帧解起、解到下一个关键帧，路上解出来的都留下（比 `reach` 稍远一点也留，不然过一会儿又要重解）
        let reach = self.reach
        let spare = keyFrameInterval + chunk
        filler.start(
            ScrubFiller.Job(range: range, keep: max(anchor - reach - spare, 0)...(anchor + reach + spare), existing: index),
            urgent: !isPlaying,
            began: { [weak self] span in
                MainActor.assumeIsolated {
                    if self?.job?.id == id { self?.job?.span = span }
                }
            },
            deliver: { [weak self] batch in
                MainActor.assumeIsolated {
                    guard let self, token == self.generation else { return }
                    self.store(batch)
                }
            },
            finish: { [weak self] ending in
                MainActor.assumeIsolated {
                    self?.jobFinished(id, ending, token: token)
                }
            }
        )
    }

    private var chunk: Double { ScrubPrefetch.chunkLength(keyFrameInterval: keyFrameInterval) }

    /// 离手指最近、还没备好的一段；都备好了返回 nil。
    private func nextRange() -> ClosedRange<Double>? {
        let reach = self.reach
        return ScrubPrefetch.nextRange(
            index: index,
            anchor: anchor,
            reach: reach,
            chunk: ScrubPrefetch.pieceLength(
                keyFrameInterval: keyFrameInterval, isPlaying: isPlaying, reachesKeyFrames: filler?.reachesKeyFrames ?? true
            ),
            duration: duration,
            heading: heading,
            // 播放中位置一直往前走：前面空出一整段再备
            patience: isPlaying ? min(chunk, reach / 2) : 0,
            skipping: attempted
        )
    }

    /// 正在备的这一段先放下：离手指太远了；或者手指已经停在别处，手指旁边还没备好。
    private func isUseless(_ job: Job, slack: Double) -> Bool {
        if ScrubPrefetch.distance(from: anchor, to: job.span) > reach + 10 { return true }
        guard !fingerMoving, let nearest = nextRange() else { return false }
        return ScrubPrefetch.shouldSwitch(from: job.span, to: nearest, anchor: anchor, slack: slack)
    }

    /// 叫停正在备的一段。它真正退出后（`jobFinished`）再开下一段，同一时间最多一段在解。
    private func stopJob() {
        guard job != nil else { return }
        job?.stopping = true
        filler?.stop()
    }

    private func jobFinished(_ id: Int, _ ending: ScrubFiller.Ending, token: Int) {
        guard let finished = job, finished.id == id else { return }
        job = nil
        // 清空过（切到后台、内存紧张）：这一段的结果不作数
        guard token == generation else {
            plan()
            return
        }
        switch ending {
        case let .done(tried):
            failures = 0
            if isPlaying { fellBehind = 0 }
            if !finished.evicted {
                // 解过了还有空档：这里解不出画面，记下来不再备
                attempted += index.uncovered(in: tried)
            }
        case .stopped:
            break
        case .tooSlow:
            fellBehind += 1
            retryAt = CACurrentMediaTime() + ScrubKeepUp.retryAfter(times: fellBehind)
        case .failed:
            failures += 1
            if failures == 4 {
                NSLog("Nyx：这个视频备不了画面，拖动时全靠播放器跳")
                break
            }
            // 可能只是解码器一时用不了：隔半秒再试
            warmUp()
            return
        }
        plan()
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
