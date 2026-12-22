import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// 备好的画面怎么存、怎么拿出来看（1.4）。
//
// 1.3.7 以前存的是没压缩的小图（长边 720，一张 0.45MB），200MB 只够二十多秒。
// 现在每张缩小后再压缩一次（H.264，每张都是关键帧，能单独解开，一张几十 KB），前后各 60 秒也放得下，而且尺寸更大、更清楚。
// 这个文件只用系统的解码、编码框架，不碰界面，云端 Mac 上的底层试验（tools/scrub-lab）直接编译它来测。

/// 一张备好的画面。
enum ScrubPicture: @unchecked Sendable {
    case packed(PackedPicture)
    /// 压缩用不了时的退路：没压缩的小图（长边 720），能备的范围短得多，和 1.3.7 差不多。
    case plain(CVPixelBuffer)

    var byteCount: Int {
        switch self {
        case .packed(let picture): return picture.data.count + 200
        case .plain(let buffer): return CVPixelBufferGetDataSize(buffer)
        }
    }
}

struct PackedPicture: @unchecked Sendable {
    let data: Data
    let format: CMFormatDescription
    let look: PictureLook
}

struct TimedPicture: @unchecked Sendable {
    let time: Double
    let picture: ScrubPicture
}

/// 画面的颜色信息（色域、亮度曲线、YUV 矩阵、HDR 参数）和像素宽高比：压缩前记下，解开后原样贴回去，和原片一个颜色。
struct PictureLook: @unchecked Sendable, Equatable {
    private static let keys: [CFString] = [
        kCVImageBufferColorPrimariesKey,
        kCVImageBufferTransferFunctionKey,
        kCVImageBufferYCbCrMatrixKey,
        kCVImageBufferPixelAspectRatioKey,
        kCVImageBufferMasteringDisplayColorVolumeKey,
        kCVImageBufferContentLightLevelInfoKey,
    ]

    let attachments: NSDictionary

    init(of buffer: CVPixelBuffer) {
        let found = NSMutableDictionary()
        for key in Self.keys {
            if let value = CVBufferCopyAttachment(buffer, key, nil) {
                found[key] = value
            }
        }
        // 片子没写用的是哪种 YUV 矩阵：播放器按画面大小猜（高清一种、标清一种）。
        // 小图尺寸变了会猜成另一种，颜色就偏了，所以按原尺寸猜好、写死。
        if found[kCVImageBufferYCbCrMatrixKey] == nil {
            let isHD = CVPixelBufferGetHeight(buffer) >= 720 || CVPixelBufferGetWidth(buffer) >= 1280
            found[kCVImageBufferYCbCrMatrixKey] = isHD
                ? kCVImageBufferYCbCrMatrix_ITU_R_709_2
                : kCVImageBufferYCbCrMatrix_ITU_R_601_4
        }
        attachments = found
    }

    func value(_ key: CFString) -> CFTypeRef? {
        attachments[key] as CFTypeRef?
    }

    func apply(to buffer: CVPixelBuffer) {
        CVBufferSetAttachments(buffer, attachments, .shouldPropagate)
    }

    static func == (a: PictureLook, b: PictureLook) -> Bool {
        a.attachments.isEqual(b.attachments)
    }
}

// MARK: - 缩小、压缩

/// 把解出来的原尺寸画面缩小、压缩。可以在任意线程调用（里面自己排队）。
final class PicturePacker: @unchecked Sendable {
    /// 按手机内存定：画面多大、一张大约多少字节、一共能用多少内存。
    struct Recipe {
        let longEdge: Int
        let bytesPerPicture: Int
        let budget: Int

        static func forThisDevice(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Recipe {
            let gigabyte: UInt64 = 1 << 30
            // physicalMemory 比标称的小一点（8GB 的机器报 7.x），所以门槛都往下放一点
            if memory >= 7 * gigabyte {
                // 前后各 60 秒：24 帧的片子约 150MB，30 帧的约 190MB；画面特别复杂的一张更大，留点余地
                return Recipe(longEdge: 1280, bytesPerPicture: 48_000, budget: 260 << 20)
            }
            if memory >= 3 * gigabyte {
                return Recipe(longEdge: 960, bytesPerPicture: 28_000, budget: 120 << 20)
            }
            return Recipe(longEdge: 720, bytesPerPicture: 16_000, budget: 60 << 20)
        }
    }

    /// 没压缩时用的小图尺寸（和 1.3.7 一样）。
    private static let plainLongEdge = 720

    let recipe: Recipe
    private let lock = NSLock()
    private var transfer: VTPixelTransferSession?
    private var encoder: VTCompressionSession?
    private var encoderSize = (width: 0, height: 0)
    private var encoderLook: PictureLook?
    private var pool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)
    private var ticks: Int64 = 0

    /// 编码器喜欢攒够十几张才一起交（底层试验里量到的），不催就一直等下去，所以每 8 张收一次。
    /// 这也管住了内存：解码比压缩快时，小图不会越积越多。
    private static let batch = 8
    private var handedIn = 0

    /// 压缩划不划算：手机有专门的编码芯片，一张几毫秒。
    /// 全靠 CPU 硬算的机器（云端的模拟器）一张要几十毫秒，会把播放和拖动一起拖慢，还不如像 1.3.7 那样存没压缩的小图。
    private static let slowestWorthwhile = 0.02
    enum Mode {
        /// 先试压几张：够快就压缩，太慢就存没压缩的小图
        case automatic
        /// 只存压缩的 / 只存没压缩的（底层试验、界面测试专门测其中一种时用）
        case packed
        case plain
    }
    private let mode: Mode
    private var speedKnown = false
    private var slowTrials = 0
    private var picturesUntilTrial = 0

    /// 失败次数单独一把锁：压缩好的画面在系统的线程里交回来，那时 `lock` 可能正被占着
    private let failureLock = NSLock()
    private var failures = 0
    private var givenUp = false
    private var trialResult: Double?
    /// 试压一张实测要多久（秒），还没试过是 nil。
    var measuredCost: Double? {
        failureLock.lock()
        defer { failureLock.unlock() }
        return trialResult
    }
    /// 压缩连着失败几次、或者太慢：改存没压缩的小图。
    var usesPlainPictures: Bool {
        failureLock.lock()
        defer { failureLock.unlock() }
        return givenUp
    }

    init(recipe: Recipe, mode: Mode = .automatic) {
        self.recipe = recipe
        self.mode = mode
        givenUp = mode == .plain
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
    }

    deinit {
        invalidate()
        if let transfer {
            VTPixelTransferSessionInvalidate(transfer)
        }
    }

    /// 缩小并压缩一张。返回时已经不再用 `source`；压缩在后台做，做好后在任意线程调用一次 `done`（失败是 nil）。
    /// 编码器可能攒着不交：最后几张、或者马上要用时，接着调 `finish()`。
    func pack(_ source: CVPixelBuffer, done: @escaping (ScrubPicture?) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let look = PictureLook(of: source)
        if !usesPlainPictures {
            guard let small = shrink(source, longEdge: recipe.longEdge, look: look) else {
                done(nil)
                return
            }
            guard let encoder = makeEncoder(width: CVPixelBufferGetWidth(small), height: CVPixelBufferGetHeight(small), look: look) else {
                encoderFailed()
                done(nil)
                return
            }
            if isWorthwhile(encoder, small) {
                compress(small, with: encoder, look: look, done: done)
                return
            }
        }
        done(shrink(source, longEdge: Self.plainLongEdge, look: look).map { .plain($0) })
    }

    private func compress(_ small: CVPixelBuffer, with encoder: VTCompressionSession, look: PictureLook, done: @escaping (ScrubPicture?) -> Void) {
        let ticket = Ticket()
        let status = encode(small, with: encoder) { [weak self] status, sample in
            guard ticket.use() else { return }
            let picture = status == noErr ? sample.flatMap { Self.picture(from: $0, look: look) } : nil
            self?.count(success: picture != nil)
            done(picture)
        }
        if status != noErr {
            // 切到后台、系统的媒体服务重启后，编码器会失效：扔掉，下一张重新建
            if ticket.use() {
                encoderFailed()
                done(nil)
            }
            return
        }
        handedIn += 1
        if handedIn >= Self.batch {
            collect(from: encoder)
        }
    }

    private func encode(_ picture: CVPixelBuffer, with encoder: VTCompressionSession, output: @escaping (OSStatus, CMSampleBuffer?) -> Void) -> OSStatus {
        ticks += 1
        return VTCompressionSessionEncodeFrame(
            encoder,
            imageBuffer: picture,
            presentationTimeStamp: CMTime(value: ticks, timescale: 30),
            duration: CMTime(value: 1, timescale: 30),
            frameProperties: [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary,
            infoFlagsOut: nil
        ) { status, _, sample in output(status, sample) }
    }

    /// 让编码器把手上的都交出来（返回时都已经交了）。
    private func collect(from encoder: VTCompressionSession) {
        handedIn = 0
        VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
    }

    /// 试压 4 张，看一张要多久。够快就再也不试；隔一阵试一次，三次都慢才改存没压缩的，免得碰巧那一刻手机忙。
    private func isWorthwhile(_ encoder: VTCompressionSession, _ picture: CVPixelBuffer) -> Bool {
        guard mode == .automatic, !speedKnown else { return true }
        guard picturesUntilTrial == 0 else {
            picturesUntilTrial -= 1
            return true
        }
        // 压不了的话不算慢：接下来真压的时候会失败，走那边的处理
        guard let cost = trialCost(encoder, picture) else { return true }
        failureLock.lock()
        trialResult = cost
        failureLock.unlock()
        if cost <= Self.slowestWorthwhile {
            speedKnown = true
            return true
        }
        slowTrials += 1
        picturesUntilTrial = 8
        guard slowTrials >= 3 else { return true }
        NSLog("Nyx：这台机器压缩一张要 %.0f 毫秒，太慢，改存没压缩的小图", cost * 1000)
        giveUp()
        return false
    }

    /// 一张要压多久（秒）；压不了返回 nil。
    private func trialCost(_ encoder: VTCompressionSession, _ picture: CVPixelBuffer) -> Double? {
        collect(from: encoder)
        // 第一张要热身，不算
        guard encode(picture, with: encoder, output: { _, _ in }) == noErr else { return nil }
        collect(from: encoder)
        let began = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<4 {
            guard encode(picture, with: encoder, output: { _, _ in }) == noErr else { return nil }
        }
        collect(from: encoder)
        return Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9 / 4
    }

    /// 等手上的都压缩完、交出来。
    func finish() {
        lock.lock()
        defer { lock.unlock() }
        if let encoder, handedIn > 0 {
            collect(from: encoder)
        }
    }

    /// 放掉编码器（切到后台时），下次用时重新建。
    func reset() {
        lock.lock()
        invalidate()
        lock.unlock()
        // 切后台时手上没做完的几张会失败，不算它压缩不了
        failureLock.lock()
        failures = 0
        failureLock.unlock()
    }

    private func encoderFailed() {
        invalidate()
        count(success: false)
    }

    private func count(success: Bool) {
        failureLock.lock()
        failures = success ? 0 : failures + 1
        if failures == 8, !givenUp {
            givenUp = true
            NSLog("Nyx：画面压缩不了，改存没压缩的小图")
        }
        failureLock.unlock()
    }

    private func giveUp() {
        failureLock.lock()
        givenUp = true
        failureLock.unlock()
    }

    private func invalidate() {
        handedIn = 0
        if let encoder {
            VTCompressionSessionInvalidate(encoder)
        }
        encoder = nil
        encoderLook = nil
    }

    static func targetSize(width: Int, height: Int, longEdge: Int) -> (width: Int, height: Int) {
        let current = max(width, height)
        let scale = current > longEdge ? Double(longEdge) / Double(current) : 1
        return (
            max(16, Int((Double(width) * scale / 2).rounded()) * 2),
            max(16, Int((Double(height) * scale / 2).rounded()) * 2)
        )
    }

    private func shrink(_ source: CVPixelBuffer, longEdge: Int, look: PictureLook) -> CVPixelBuffer? {
        guard let transfer else { return nil }
        let size = Self.targetSize(
            width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source), longEdge: longEdge
        )
        if pool == nil || poolSize != size {
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey: size.width,
                kCVPixelBufferHeightKey: size.height,
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
            ] as CFDictionary, &created)
            pool = created
            poolSize = size
        }
        guard let pool else { return nil }
        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created) == kCVReturnSuccess, let small = created else { return nil }
        // 颜色信息先跟原画面一样，缩小时就不会顺手换算颜色
        CVBufferPropagateAttachments(source, small)
        guard VTPixelTransferSessionTransferImage(transfer, from: source, to: small) == noErr else { return nil }
        look.apply(to: small)
        return small
    }

    private func makeEncoder(width: Int, height: Int, look: PictureLook) -> VTCompressionSession? {
        if let encoder, encoderSize == (width, height), encoderLook == look {
            return encoder
        }
        invalidate()
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let session = created else {
            NSLog("Nyx：备画面用的编码器没建起来（%d）", Int32(status))
            return nil
        }
        // 每张都单独能解开；不是实时任务，让系统把它排在播放后面
        set(session, kVTCompressionPropertyKey_RealTime, kCFBooleanFalse)
        set(session, kVTCompressionPropertyKey_AllowTemporalCompression, kCFBooleanFalse)
        set(session, kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        set(session, kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel)
        // 手上最多攒 3 张就要交出来，别等凑够一大批
        set(session, kVTCompressionPropertyKey_MaxFrameDelayCount, 3 as CFNumber)
        set(session, kVTCompressionPropertyKey_ExpectedFrameRate, 30 as CFNumber)
        set(session, kVTCompressionPropertyKey_AverageBitRate, (bytes(width: width, height: height) * 8 * 30) as CFNumber)
        for (property, key) in [
            (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimariesKey),
            (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunctionKey),
            (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrixKey),
            (kVTCompressionPropertyKey_PixelAspectRatio, kCVImageBufferPixelAspectRatioKey),
        ] {
            if let value = look.value(key) {
                set(session, property, value)
            }
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
        encoder = session
        encoderSize = (width, height)
        encoderLook = look
        return session
    }

    /// 画面比配方小（原片就小、或者很扁）时，按面积少给一点。
    private func bytes(width: Int, height: Int) -> Int {
        let full = Double(recipe.longEdge * recipe.longEdge * 9 / 16)
        let share = min(Double(width * height) / full, 1.6)
        return max(6_000, Int(Double(recipe.bytesPerPicture) * share))
    }

    private func set(_ session: VTCompressionSession, _ key: CFString, _ value: CFTypeRef?) {
        VTSessionSetProperty(session, key: key, value: value)
    }

    private static func picture(from sample: CMSampleBuffer, look: PictureLook) -> ScrubPicture? {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample)
        else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        // 抄一份出来：编码器给的内存是它自己循环用的，长期占着几千张会把它拖垮
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
        }
        guard status == noErr else { return nil }
        return .packed(PackedPicture(data: data, format: format, look: look))
    }
}

/// 一张画面只算一次「做完了」（出错时系统可能既返回错误又交一次）。
final class Ticket: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func use() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}

// MARK: - 解开

/// 把压缩的小图解开。只在一个队列里用。
final class PictureUnpacker {
    private var session: VTDecompressionSession?
    private var format: CMFormatDescription?

    deinit {
        reset()
    }

    /// 放掉解码器（切到后台时），下次用时重新建。
    func reset() {
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
        session = nil
        format = nil
    }

    func unpack(_ picture: ScrubPicture) -> CVPixelBuffer? {
        switch picture {
        case .plain(let buffer):
            return buffer
        case .packed(let packed):
            if let buffer = decode(packed) { return buffer }
            // 解码器可能刚失效（切过后台）：重新建一个再试一次
            reset()
            return decode(packed)
        }
    }

    private func decode(_ picture: PackedPicture) -> CVPixelBuffer? {
        guard let session = session(for: picture.format), let sample = Self.sample(for: picture) else { return nil }
        var result: CVPixelBuffer?
        // 不带「异步」标志：返回时已经解好
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr { result = image }
        }
        guard status == noErr, let result else { return nil }
        picture.look.apply(to: result)
        return result
    }

    private func session(for wanted: CMFormatDescription) -> VTDecompressionSession? {
        if let session, let format {
            if CFEqual(format, wanted) { return session }
            if VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: wanted) {
                self.format = wanted
                return session
            }
        }
        reset()
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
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
            NSLog("Nyx：看小图用的解码器没建起来（%d）", Int32(status))
            return nil
        }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = created
        format = wanted
        return created
    }

    private static func sample(for picture: PackedPicture) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        let length = picture.data.count
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = picture.data.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = length
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: picture.format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr else { return nil }
        return sample
    }
}
