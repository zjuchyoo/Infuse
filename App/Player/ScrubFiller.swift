import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// 在后台把片子的一段解出来、缩小、压缩，交给 ScrubFrameCache 存着（1.4）。
///
/// 1.3.7 以前用 AVAssetReader 解码：它自己在里面提前解一批，叫停要等它解完，播放中叫停过 8 秒还没退出；
/// 每一段都从关键帧重新解起，前面那截白解。现在 AVAssetReader 只负责把文件里压缩着的画面按顺序读出来（不解码，很快），
/// 解码自己用 VideoToolbox 做：
/// - 随时能停在两张画面之间：播放器要跳转时马上让开，跳完接着解，不用重来；
/// - 从关键帧解起、解到下一个关键帧之前，路上解出来的都留下，一段只解一遍；
/// - 播放中解一会儿、歇一会儿，歇多久按这台机器解一张要多久来定（ScrubPrefetch.rest）。
///
/// 一个串行队列，同一时间最多一段在解（1.3.3：几个后台解码叠在一起会把播放器的跳转拖慢好几倍）。
/// 这个文件不碰界面，云端 Mac 上的底层试验（tools/scrub-lab）直接编译它来测。
final class ScrubFiller: @unchecked Sendable {
    struct Job {
        /// 要备好的这一段（秒）
        let range: ClosedRange<Double>
        /// 这个范围里的画面都留下：从关键帧解起时顺路解出来的，也在里面就留
        let keep: ClosedRange<Double>
        /// 已经备好的画面，不重复备
        let existing: ScrubFrameIndex
    }

    enum Ending: Equatable {
        /// 解完了。`tried`：实际解过的一整截（从关键帧到下一个关键帧，比要的那一小截长），里面还空着的就是解不出画面
        case done(tried: ClosedRange<Double>)
        /// 半路被叫停
        case stopped
        /// 边播边备，备得比播得还慢，自己停下了（ScrubKeepUp）
        case tooSlow
        /// 解不了（文件读不出来、解码器用不了）
        case failed
    }

    let packer: PicturePacker
    private let asset: AVAsset
    private let track: AVAssetTrack
    private let queue = DispatchQueue(label: "dev.local.infuse.scrub-fill", qos: .default)
    private let decoder = SourceDecoder()
    private lazy var keyFrames = KeyFrameFinder(track: track)

    private let lock = NSLock()
    private var pace = ScrubFillPace.full
    private var current: FillGate?
    /// 自己解码连着失败两次：改用 AVAssetReader 解（慢一点，什么片子都能解）
    private var failures = 0
    private var usesSystemDecoder: Bool

    /// 要一小截，会一直解到下一个关键帧。AVAssetReader 解码不会，只给要的那一截：一次得要一整段才划算
    /// （见 ScrubPrefetch.pieceLength）。
    var reachesKeyFrames: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !usesSystemDecoder
    }

    /// 界面测试的探针用：开过几段、现在几段在解、同时最多几段在解。
    private static let countLock = NSLock()
    nonisolated(unsafe) private static var running = 0
    nonisolated(unsafe) private static var peak = 0
    static var runningNow: Int { counted { running } }
    static var peakRunning: Int { counted { peak } }
    /// 等解码器交画面等太久、只好催一下的次数（正常是 0，底层试验和界面测试的探针里看）。
    var nudges: Int { decoder.nudges }
    /// 备几张歇一会儿的时候：一共几批（4 张一批）、一共忙了多久、歇了多久（秒，探针里看）。
    nonisolated(unsafe) private static var batches = (count: 0, busy: 0.0, rest: 0.0)
    static var batchTimes: (count: Int, busy: Double, rest: Double) { counted { batches } }
    fileprivate static func recordBatch(busy: Double, rest: Double) {
        counted { batches = (batches.count + 1, batches.busy + busy, batches.rest + rest) }
    }

    init(asset: AVAsset, track: AVAssetTrack, packer: PicturePacker) {
        self.asset = asset
        self.track = track
        self.packer = packer
        // 由几段拼起来的（比如相册里的慢动作视频）：时间换算复杂，交给系统解
        usesSystemDecoder = !(asset is AVURLAsset)
    }

    /// 解一段。`began`、`deliver`、`finish` 都在主线程调用，`finish` 一定在最后，只调用一次。
    /// `urgent`：暂停着，用户随时会滑，快点备；播放中优先级放低一档，但不能最低，不然处理器忙的时候一直排不上队。
    /// `began`：找到关键帧了，告诉外面实际要从哪解到哪（比要的那一小截长）。
    func start(
        _ job: Job,
        urgent: Bool,
        began: @escaping (ClosedRange<Double>) -> Void,
        deliver: @escaping ([TimedPicture]) -> Void,
        finish: @escaping (Ending) -> Void
    ) {
        let gate = FillGate()
        lock.lock()
        current?.stop()
        current = gate
        gate.set(pace)
        lock.unlock()
        let mailbox = PictureMailbox(deliver: deliver)
        queue.async(qos: urgent ? .userInitiated : .default, flags: .enforceQoS) { [self] in
            Self.counted {
                Self.running += 1
                Self.peak = max(Self.peak, Self.running)
            }
            let ending = run(job, gate: gate, mailbox: mailbox) { span in
                DispatchQueue.main.async { began(span) }
            }
            Self.counted { Self.running -= 1 }
            DispatchQueue.main.async {
                mailbox.flush()
                finish(ending)
            }
        }
    }

    /// 换快慢：让开、慢慢来、全速。
    func setPace(_ newPace: ScrubFillPace) {
        lock.lock()
        pace = newPace
        let gate = current
        lock.unlock()
        gate?.set(newPace)
    }

    /// 叫停现在这一段（手上解着的几张出来就退出）。
    func stop() {
        lock.lock()
        let gate = current
        current = nil
        lock.unlock()
        gate?.stop()
    }

    /// 放掉解码器、编码器（切到后台时），下次用时重新建。
    func release() {
        stop()
        queue.async { [self] in
            decoder.reset()
            packer.reset()
            failures = 0
        }
    }

    private static func counted<T>(_ body: () -> T) -> T {
        countLock.lock()
        defer { countLock.unlock() }
        return body()
    }

    // MARK: - 解一段

    private func run(_ job: Job, gate: FillGate, mailbox: PictureMailbox, began: (ClosedRange<Double>) -> Void) -> Ending {
        guard gate.pass() else { return .stopped }
        guard !usesSystemDecoder else { return runWithSystemDecoder(job, gate: gate, mailbox: mailbox) }
        let ending = runWithToolbox(job, gate: gate, mailbox: mailbox, began: began)
        // 切到后台那一刻，系统会收走解码器，手上的几张会失败：这是被叫停，不算解不了
        if ending == .failed, gate.isStopped {
            decoder.reset()
            return .stopped
        }
        if ending == .failed {
            decoder.reset()
            failures += 1
            if failures >= 2 {
                lock.lock()
                usesSystemDecoder = true
                lock.unlock()
                NSLog("Nyx：自己解码不行，改用系统解码备画面")
            }
        } else if case .done = ending {
            failures = 0
        }
        return ending
    }

    private enum Step {
        case next
        case end
        case failed
    }

    /// 把一段压缩着的画面原样读出来（不解码），按解码顺序。
    private struct SourceReader {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput

        init?(asset: AVAsset, track: AVAssetTrack, range: CMTimeRange) {
            guard let reader = try? AVAssetReader(asset: asset) else { return nil }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            reader.timeRange = range
            guard reader.startReading() else { return nil }
            self.reader = reader
            self.output = output
        }

        func close() {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }
    }

    /// 这张画面在播放器那条时间线上的时间。
    ///
    /// 直接读出来的画面，PresentationTimeStamp 是文件内部的时间；OutputPresentationTimeStamp 才是播放器用的那条时间线。
    /// 很多下载的片子两者差两三帧（底层试验里量出来的），用错了松手时画面会跳一下。
    private static func time(of sample: CMSampleBuffer) -> CMTime {
        CMSampleBufferGetOutputPresentationTimeStamp(sample)
    }

    /// 从 `range` 开头之前的那个关键帧，读到 `range` 结尾之后的关键帧（再多一点）。
    ///
    /// 系统从半路读起时，会自动从前一个关键帧给起，但路上「反正不显示、也没有别的画面靠它」的画面，它直接就不给了
    /// （HEVC 片子里一段少一成多，底层试验里查出来的）。正好从关键帧读起，就一张都不少。
    /// 终点也要给：不给的话它会一直往片尾读，叫停要等好一会儿。
    ///
    /// 返回的 `start`、`end` 就是前后这两个关键帧（秒）；`end` 是无限大：后面没有关键帧了，一直到片尾；是 nil：看不出来。
    private func openReader(for range: ClosedRange<Double>) -> (source: SourceReader, start: Double, end: Double?)? {
        // 差不到 1 毫秒就当作正好在关键帧上，免得为了它从再前面一个关键帧解起
        let lower = CMTime(seconds: max(range.lowerBound, 0) + 0.001, preferredTimescale: 90_000)
        let upper = CMTime(seconds: range.upperBound, preferredTimescale: 90_000)
        let start = keyFrames.last(before: lower) ?? probeKeyFrame(before: lower)
        let end = keyFrames.first(after: upper)
        // 多读 1 秒：有的片子（开放式片段）有几张画面排在下一个关键帧后面，还要靠它才能解
        let stop = end.map { CMTimeAdd($0, CMTime(value: 1, timescale: 1)) } ?? .positiveInfinity
        guard let source = SourceReader(asset: asset, track: track, range: CMTimeRange(start: start, end: stop)) else { return nil }
        return (source, start.seconds, end?.seconds)
    }

    /// 看不了目录的片子：打开读一下，系统给的第一张就是关键帧。
    private func probeKeyFrame(before time: CMTime) -> CMTime {
        let range = CMTimeRange(start: time, duration: CMTime(value: 1, timescale: 1000))
        guard let probe = SourceReader(asset: asset, track: track, range: range) else { return time }
        defer { probe.close() }
        while let sample = probe.output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let key = Self.time(of: sample)
            guard key.isNumeric, key < time else { break }
            // 剪切过的片子，第一个关键帧可能藏在片头之前（时间是负的）：从头读就行，之前的本来就不显示
            return CMTimeMaximum(key, .zero)
        }
        return time
    }

    private func runWithToolbox(
        _ job: Job, gate: FillGate, mailbox: PictureMailbox, began: (ClosedRange<Double>) -> Void
    ) -> Ending {
        guard let (source, start, end) = openReader(for: job.range) else { return .failed }
        defer { source.close() }

        // 关键帧间隔特别长的片子：从要的地方往后最多解这么久就停
        let hardEnd = job.range.lowerBound + 22
        let farthest = min(hardEnd, job.keep.upperBound)
        // 实际要解的一整截。看不出后面的关键帧在哪时，只算要的那一小截
        let spanStart = min(max(start, job.keep.lowerBound), job.range.lowerBound)
        let spanEnd = max(end.map { min($0, farthest) } ?? job.range.upperBound, job.range.upperBound)
        began(spanStart...spanEnd)
        // 这一截里最后一处没备好的，过了它就不用再解了。只看要的那一小截不行：中间有一段早就备好的（播放时抄下来的），
        // 会停在那里，后面剩下的又要从关键帧重新解起
        let missing = job.existing.uncovered(in: job.range.lowerBound...max(end == nil ? farthest : spanEnd, job.range.upperBound))
        let lastMissing = max(missing.last?.upperBound ?? 0, job.range.upperBound)

        var planned = job.existing
        var firstKey: Double?
        /// 这一段后面的那个关键帧
        var closingKey: Double?
        var alreadyThere = 0
        var rhythm = GentleRhythm(frameDuration: job.existing.frameDuration)
        decoder.begin()
        // 解码器在它自己的线程里交画面。不在那里缩小、压缩（会把它堵住），都拿回这个队列里做。
        // 每压一张之前都看一眼要不要让开：手上可能有五六张解好的，不能等它们都压完才让；被叫停就不压了
        func pack(_ frames: [SourceDecoder.Frame]) {
            for frame in frames {
                guard gate.pass() else { return }
                packer.pack(frame.buffer) { picture in
                    if let picture {
                        mailbox.add(TimedPicture(time: frame.time, picture: picture))
                    }
                }
            }
        }
        func collect() {
            pack(decoder.finish())
            packer.finish()
        }

        /// 没走到底就停了的原因；顺利解完是 nil
        var ending: Ending?
        loop: while true {
            guard gate.pass() else {
                ending = .stopped
                break
            }
            let step = autoreleasepool { () -> Step in
                pack(decoder.makeRoom(gentle: gate.currentPace.takesRests))
                guard let sample = source.output.copyNextSampleBuffer() else {
                    return source.reader.status == .failed ? .failed : .end
                }
                guard CMSampleBufferGetNumSamples(sample) > 0 else { return .next }
                let time = Self.time(of: sample).seconds
                guard time.isFinite else { return .next }
                let traits = SampleTraits(sample)
                if traits.isKey {
                    if firstKey == nil {
                        firstKey = time
                    } else if closingKey != nil {
                        return .end
                    } else if time >= job.range.upperBound {
                        // 到这一段后面的关键帧了。有的片子（开放式片段）还有几张画面排在它后面、时间却在它前面，解完那几张再停
                        closingKey = time
                    }
                }
                if let closingKey, time > closingKey { return .end }
                // 关键帧之前的、开放式片段开头要靠上一段才能解的：跳过
                guard let firstKey, time >= firstKey else { return .next }
                if time > hardEnd { return .end }
                let wanted = job.keep.contains(time) && planned.insert(time: time, id: 0)
                if time > lastMissing + 0.5 {
                    // 往后都是早就备好的了，不用再往下解
                    alreadyThere = wanted ? 0 : alreadyThere + 1
                    if alreadyThere >= 24 { return .end }
                }
                // 不要它、也没有别的画面靠它：不用解
                if !wanted, !traits.neededByOthers { return .next }
                return decoder.decode(sample, time: time, wanted: wanted) ? .next : .failed
            }
            switch step {
            case .next:
                if !rhythm.tick(gate: gate, collect: collect) {
                    ending = .tooSlow
                    break loop
                }
            case .end:
                break loop
            case .failed:
                ending = .failed
                break loop
            }
        }
        autoreleasepool { collect() }
        if let ending { return ending }
        // 一张都没解出来、全是错误：这个解码器不认识这个片子
        if decoder.outputs == 0, decoder.errors > 0 { return .failed }
        return .done(tried: spanStart...max(min(spanEnd, closingKey ?? spanEnd), spanStart))
    }

    /// 退路：让 AVAssetReader 解码（1.3.7 以前的办法）。
    private func runWithSystemDecoder(_ job: Job, gate: FillGate, mailbox: PictureMailbox) -> Ending {
        guard let reader = try? AVAssetReader(asset: asset) else { return .failed }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return .failed }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(job.range.lowerBound, 0), preferredTimescale: 600),
            end: CMTime(seconds: job.range.upperBound + 0.02, preferredTimescale: 600)
        )
        guard reader.startReading() else { return .failed }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }
        var planned = job.existing
        var rhythm = GentleRhythm(frameDuration: job.existing.frameDuration)
        var ending = Ending.done(tried: job.range)
        loop: while true {
            guard gate.pass() else {
                ending = .stopped
                break
            }
            let step = autoreleasepool { () -> Step in
                guard let sample = output.copyNextSampleBuffer() else {
                    return reader.status == .failed ? .failed : .end
                }
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return .next }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard time.isFinite, planned.insert(time: time, id: 0) else { return .next }
                packer.pack(buffer) { picture in
                    if let picture {
                        mailbox.add(TimedPicture(time: time, picture: picture))
                    }
                }
                return .next
            }
            switch step {
            case .next:
                if !rhythm.tick(gate: gate, collect: packer.finish) {
                    ending = .tooSlow
                    break loop
                }
            case .end:
                break loop
            case .failed:
                ending = .failed
                break loop
            }
        }
        packer.finish()
        return ending
    }
}

// MARK: - 自己解码

/// 用 VideoToolbox 解片子里压缩着的画面。只在 ScrubFiller 的队列里用；
/// 解好的画面系统在它自己的线程里交回来，先放在这里，等 ScrubFiller 来拿。
private final class SourceDecoder: @unchecked Sendable {
    struct Frame: @unchecked Sendable {
        let time: Double
        let buffer: CVPixelBuffer
    }

    private var session: VTDecompressionSession?
    private var format: CMFormatDescription?

    private let condition = NSCondition()
    /// 正在解、还没交回来的有几张
    private var inFlight = 0
    /// 解好了、还没被拿走的
    private var ready: [Frame] = []
    /// 手上最多放几张（正在解的加上没拿走的）。原尺寸的画面很大（4K 一张十几 MB），不能放太多。
    private var capacity = 6
    private(set) var outputs = 0
    private(set) var errors = 0
    private var nudgeCount = 0
    var nudges: Int {
        condition.lock()
        defer { condition.unlock() }
        return nudgeCount
    }

    deinit {
        reset()
    }

    /// 开始解新的一段：计数清零。
    func begin() {
        condition.lock()
        outputs = 0
        errors = 0
        ready.removeAll()
        condition.unlock()
    }

    func reset() {
        dropSession()
        condition.lock()
        ready.removeAll()
        condition.unlock()
    }

    /// 放掉解码器；已经解好、还没被拿走的画面留着。
    private func dropSession() {
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        format = nil
        condition.lock()
        inFlight = 0
        condition.unlock()
    }

    /// 腾出位置再解一张：交出已经解好的；手上还是满的，就等到有一张解好。
    /// `gentle`：手上最多放两张，播放器、换图要用解码器时不用排长队。
    func makeRoom(gentle: Bool) -> [Frame] {
        condition.lock()
        defer { condition.unlock() }
        let limit = gentle ? 2 : capacity
        while ready.isEmpty, inFlight >= limit {
            if condition.wait(until: Date(timeIntervalSinceNow: 0.5)) { continue }
            // 半秒一张都没交出来：催它把手上的都交了，不会一直卡住
            nudgeCount += 1
            guard let session else { break }
            condition.unlock()
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            condition.lock()
            inFlight = 0
        }
        return takeReady()
    }

    /// 等手上的都解完，全部交出来。
    func finish() -> [Frame] {
        if let session {
            VTDecompressionSessionWaitForAsynchronousFrames(session)
        }
        condition.lock()
        defer { condition.unlock() }
        inFlight = 0
        return takeReady()
    }

    private func takeReady() -> [Frame] {
        let frames = ready
        ready.removeAll(keepingCapacity: true)
        return frames
    }

    /// 解一张。`wanted` 为 false：只是后面的画面要参考它，不用交出来。返回 false：解码器用不了。
    func decode(_ sample: CMSampleBuffer, time: Double, wanted: Bool) -> Bool {
        guard let session = session(for: sample) else { return false }
        condition.lock()
        inFlight += 1
        condition.unlock()
        var flags: VTDecodeFrameFlags = [._EnableAsynchronousDecompression]
        if !wanted {
            flags.insert(._DoNotOutputFrame)
        }
        let ticket = Ticket()
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: flags, infoFlagsOut: nil) { [self] status, _, image, _, _ in
            if ticket.use() {
                landed(status: status, frame: wanted && status == noErr ? image.map { Frame(time: time, buffer: $0) } : nil)
            }
        }
        if status != noErr {
            if ticket.use() {
                landed(status: status, frame: nil)
            }
            // 解码器整个失效了（切过后台、系统的媒体服务重启）；其他错误多半是这一张坏了，跳过就行
            return status != kVTInvalidSessionErr && status != kVTVideoDecoderMalfunctionErr
        }
        return true
    }

    private func landed(status: OSStatus, frame: Frame?) {
        condition.lock()
        inFlight = max(inFlight - 1, 0)
        if status != noErr {
            errors += 1
        }
        if let frame {
            outputs += 1
            ready.append(frame)
        }
        condition.signal()
        condition.unlock()
    }

    private func session(for sample: CMSampleBuffer) -> VTDecompressionSession? {
        guard let wanted = CMSampleBufferGetFormatDescription(sample) else { return session }
        if let session, let format {
            if CFEqual(format, wanted) { return session }
            if VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: wanted) {
                self.format = wanted
                return session
            }
        }
        dropSession()
        let attributes: [CFString: Any] = [
            // 10 位的 HDR 片子就按 10 位交出来，缩小时一次转好，省一道工
            kCVPixelBufferPixelFormatTypeKey: [
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            ],
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
        ]
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: nil,
            formatDescription: wanted,
            decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &created
        )
        guard status == noErr, let created else {
            NSLog("Nyx：备画面用的解码器没建起来（%d）", Int32(status))
            return nil
        }
        // 不是实时任务：让系统把它排在播放后面
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanFalse)
        let size = CMVideoFormatDescriptionGetDimensions(wanted)
        let frameBytes = max(Int(size.width) * Int(size.height) * 3, 1) // 按 10 位算，宁多勿少
        capacity = min(max((64 << 20) / frameBytes, 2), 6)
        session = created
        format = wanted
        return created
    }
}

/// 看片子的目录，找关键帧在哪。不读画面，很快。
struct KeyFrameFinder {
    private let track: AVAssetTrack
    /// 播放器的时间线（target）和文件内部的时间（source）怎么对应；空档不算。
    private let segments: [CMTimeMapping]

    init(track: AVAssetTrack) {
        self.track = track
        segments = track.segments.filter { !$0.isEmpty }.map(\.timeMapping)
    }

    /// 不晚于 `time` 的最后一个关键帧（播放器时间线上的时间）。找不到、看不了目录返回 nil。
    func last(before time: CMTime) -> CMTime? {
        find(from: time, step: -1, limit: 6000) { $0 <= $1 }
    }

    /// 不早于 `time` 的第一个关键帧。一直到片尾都没有返回无限大；附近没有、看不了目录返回 nil。
    func first(after time: CMTime) -> CMTime? {
        find(from: time, step: 1, limit: 1500) { $0 >= $1 }
    }

    private func find(from time: CMTime, step: Int64, limit: Int, accept: (_ found: CMTime, _ wanted: CMTime) -> Bool) -> CMTime? {
        // 放慢、放快过的片段（时长对不上）换算复杂，不管
        guard let map = segments.first(where: { $0.target.containsTime(time) }), map.source.duration == map.target.duration else { return nil }
        let wanted = CMTimeAdd(map.source.start, CMTimeSubtract(time, map.target.start))
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: wanted) else { return nil }
        for _ in 0..<limit {
            let found = cursor.presentationTimeStamp
            if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue, accept(found, wanted) {
                // 剪切过的片子，第一个关键帧可能藏在片头之前：从片头读就行，之前的本来就不显示
                return CMTimeMaximum(CMTimeAdd(map.target.start, CMTimeSubtract(found, map.source.start)), map.target.start)
            }
            guard cursor.stepInDecodeOrder(byCount: step) != 0 else { return step > 0 ? .positiveInfinity : nil }
        }
        return nil
    }
}

/// 压缩着的一张画面：是不是关键帧、有没有别的画面要参考它。
struct SampleTraits {
    let isKey: Bool
    let neededByOthers: Bool

    init(_ sample: CMSampleBuffer) {
        guard let raw = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
              let first = (raw as NSArray).firstObject as? NSDictionary
        else {
            isKey = true
            neededByOthers = true
            return
        }
        isKey = !((first.object(forKey: kCMSampleAttachmentKey_NotSync) as? Bool) ?? false)
        neededByOthers = (first.object(forKey: kCMSampleAttachmentKey_IsDependedOnByOthers) as? Bool) ?? true
    }
}

// MARK: - 快慢、收发

/// 后台解码的闸门：主线程随时能让它停下、让开、放慢。
private final class FillGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var pace = ScrubFillPace.full
    private var stopped = false
    /// 让开时等了多久（纳秒）
    private var waited: UInt64 = 0

    func set(_ newPace: ScrubFillPace) {
        condition.lock()
        pace = newPace
        condition.broadcast()
        condition.unlock()
    }

    func stop() {
        condition.lock()
        stopped = true
        condition.broadcast()
        condition.unlock()
    }

    /// 可以往下解返回 true；要让开时在这里等着；被叫停返回 false。
    func pass() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        if pace == .paused, !stopped {
            let began = DispatchTime.now().uptimeNanoseconds
            while pace == .paused, !stopped {
                condition.wait()
            }
            waited += DispatchTime.now().uptimeNanoseconds - began
        }
        return !stopped
    }

    /// 从开始到现在，一共让开了多久（纳秒）：量快慢时要扣掉。
    var waitedSoFar: UInt64 {
        condition.lock()
        defer { condition.unlock() }
        return waited
    }

    var isStopped: Bool {
        condition.lock()
        defer { condition.unlock() }
        return stopped
    }

    var currentPace: ScrubFillPace {
        condition.lock()
        defer { condition.unlock() }
        return pace
    }

    /// 歇一会儿；被叫停或者换了快慢，马上醒。
    func rest(_ seconds: Double) {
        let end = Date(timeIntervalSinceNow: seconds)
        condition.lock()
        defer { condition.unlock() }
        while pace.takesRests, !stopped, condition.wait(until: end) {}
    }
}

/// 播放中的节奏：解 4 张，量量花了多久，再歇一会儿（歇多久见 ScrubPrefetch.rest）。
private struct GentleRhythm {
    private static let batch = 4
    private let frameDuration: Double
    private var keepUp: ScrubKeepUp
    private var count = 0
    /// 这一批从什么时候开始的（纳秒，让开的时间不算）；全速备时是 nil
    private var began: UInt64?

    init(frameDuration: Double) {
        self.frameDuration = frameDuration
        keepUp = ScrubKeepUp(frameDuration: frameDuration)
    }

    /// `collect`：把手上的都做完、交出去（这样量到的时间才是真的，做好的画面也不会压在手里）。
    /// 返回 false：备得比播得还慢，追不上，别备了。
    mutating func tick(gate: FillGate, collect: () -> Void) -> Bool {
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds - gate.waitedSoFar }
        let pace = gate.currentPace
        guard pace.takesRests, let start = began else {
            // 全速：不用歇，也不算账。刚慢下来：从现在开始量
            count = 0
            began = pace.takesRests ? now() : nil
            keepUp = ScrubKeepUp(frameDuration: frameDuration)
            return true
        }
        count += 1
        guard count >= Self.batch else { return true }
        collect()
        let busy = Double(now() - start) / 1e9
        gate.rest(ScrubPrefetch.rest(afterBusy: busy, pictures: Self.batch, frameDuration: frameDuration))
        let end = now()
        count = 0
        began = end
        ScrubFiller.recordBatch(busy: busy, rest: Double(end - start) / 1e9 - busy)
        // 没在播放时（手指在动、低电量模式），位置不会自己往前跑，慢一点也追得上
        guard pace == .alongside else { return true }
        return keepUp.keepsUp(pictures: Self.batch, seconds: Double(end - start) / 1e9)
    }
}

/// 把后台做好的画面攒一攒再送到主线程：主线程忙时自动攒多几张，不会一张一张地打断它。
private final class PictureMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [TimedPicture] = []
    private var scheduled = false
    private let deliver: ([TimedPicture]) -> Void

    init(deliver: @escaping ([TimedPicture]) -> Void) {
        self.deliver = deliver
    }

    func add(_ picture: TimedPicture) {
        lock.lock()
        waiting.append(picture)
        let first = !scheduled
        scheduled = true
        lock.unlock()
        if first {
            DispatchQueue.main.async { [self] in flush() }
        }
    }

    /// 在主线程调用。
    func flush() {
        lock.lock()
        let batch = waiting
        waiting.removeAll()
        scheduled = false
        lock.unlock()
        if !batch.isEmpty {
            deliver(batch)
        }
    }
}
