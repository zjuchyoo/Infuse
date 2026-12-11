// 拖动实验（在云端 Mac 上运行，不编 App、不开模拟器，几分钟就跑完）：
//   swift tools/scrub-lab.swift <工作文件夹>
// 生成「关键帧间隔很长」的视频（像下载的电影），量 AVPlayer 在各种拖动方式下每秒能换几张画面：
// - 精确跳转一次要多久，和离上一个关键帧多远有没有关系；
// - 连续往前精确跳转时，播放器会不会接着往下解码（还是每次都从关键帧重来）；
// - 用倍速播放代替跳转时，4/8/16/32 倍速下显示的是连续画面还是只有关键帧；倒放呢；
// - 自己顺序解码（AVAssetReader）每秒能解多少帧。
// 云端 Mac 是 Intel 虚拟机，解码靠 CPU，比 iPhone 慢；这里主要看「行为」，绝对速度只作参考。
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import QuartzCore

setvbuf(stdout, nil, _IOLBF, 0)

struct Failure: Error, CustomStringConvertible {
    let description: String
}

final class Flag: @unchecked Sendable {
    var done = false
    var finished = false
    var end: CFTimeInterval = 0
}

final class ChaseState: @unchecked Sendable {
    var inFlight = false
    var lastSent = 0.0
    var lastRate: Float = 0
    var lags: [Double] = []
}

/// 让主线程的 RunLoop 转起来（AVPlayer 的回调要靠它），直到条件满足或超时。
func spin(timeout: Double, until condition: () -> Bool = { false }) {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while Date() < deadline && !condition() {
        RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
    }
}

// MARK: - 生成视频

struct VideoSpec {
    let name: String
    let width: Int
    let height: Int
    let seconds: Int
    let fps: Int32
    let keyFrameInterval: Int // 帧
    let bitrate: Int
}

func makeVideo(_ spec: VideoSpec, in folder: URL) throws -> URL {
    let url = folder.appendingPathComponent("\(spec.name).mp4")
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: spec.width,
        AVVideoHeightKey: spec.height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: spec.bitrate,
            AVVideoMaxKeyFrameIntervalKey: spec.keyFrameInterval,
            AVVideoMaxKeyFrameIntervalDurationKey: Double(spec.keyFrameInterval) / Double(spec.fps),
            AVVideoAllowFrameReorderingKey: true,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        ] as [String: Any],
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: spec.width,
        kCVPixelBufferHeightKey as String: spec.height,
    ])
    guard writer.canAdd(input) else { throw Failure(description: "不能添加视频轨道") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? Failure(description: "开始写入失败") }
    writer.startSession(atSourceTime: .zero)
    guard let pool = adaptor.pixelBufferPool else { throw Failure(description: "没有像素缓冲池") }

    let space = CGColorSpaceCreateDeviceRGB()
    let width = CGFloat(spec.width)
    let height = CGFloat(spec.height)
    let fps = Int(spec.fps)
    let barWidth = width / 16
    for frame in 0..<(spec.seconds * fps) {
        while !input.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.002)
        }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        guard let buffer = created else { throw Failure(description: "创建像素缓冲失败") }
        CVPixelBufferLockBaseAddress(buffer, [])
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: spec.width,
            height: spec.height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else {
            throw Failure(description: "创建画布失败")
        }
        // 底色缓慢渐变（不要突变：突变会让编码器自己插关键帧），一条白条匀速扫过，几个方块按帧号变化
        let t = Double(frame) / Double(fps)
        let r = 0.5 + 0.4 * sin(t * 0.21)
        let g = 0.5 + 0.4 * sin(t * 0.13 + 1)
        let b = 0.5 + 0.4 * sin(t * 0.17 + 2)
        context.setFillColor(red: r, green: g, blue: b, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let x = CGFloat(frame % (fps * 2)) / CGFloat(fps * 2) * (width - barWidth)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: x, y: 0, width: barWidth, height: height))
        let block = width / 24
        for bit in 0..<12 {
            let on = (frame >> bit) & 1 == 1
            context.setFillColor(red: on ? 0 : 1, green: on ? 0 : 1, blue: on ? 0 : 1, alpha: 1)
            context.fill(CGRect(x: CGFloat(bit) * block * 1.5 + block, y: height * 0.1, width: block, height: block))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: spec.fps)) else {
            throw writer.error ?? Failure(description: "写入第 \(frame) 帧失败")
        }
    }
    input.markAsFinished()
    let flag = Flag()
    writer.finishWriting { flag.done = true }
    spin(timeout: 120) { flag.done }
    guard writer.status == .completed else { throw writer.error ?? Failure(description: "收尾失败") }
    return url
}

// MARK: - 视频结构

func isSync(_ sample: CMSampleBuffer) -> Bool {
    guard let raw = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) else { return true }
    let attachments = raw as NSArray
    guard let first = attachments.firstObject as? NSDictionary else { return true }
    return !((first.object(forKey: kCMSampleAttachmentKey_NotSync) as? Bool) ?? false)
}

struct Structure {
    let syncTimes: [Double]
    let frameCount: Int
    let reordered: Bool
}

func structure(of asset: AVAsset) throws -> Structure {
    guard let track = asset.tracks(withMediaType: .video).first else { throw Failure(description: "没有视频轨道") }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? Failure(description: "读不了") }
    var sync: [Double] = []
    var frames = 0
    var reordered = false
    while let sample = output.copyNextSampleBuffer() {
        let count = CMSampleBufferGetNumSamples(sample)
        if count == 0 { continue }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let dts = CMSampleBufferGetDecodeTimeStamp(sample)
        if dts.isValid && CMTimeCompare(dts, pts) != 0 { reordered = true }
        if isSync(sample) { sync.append(pts.seconds) }
        frames += count
    }
    return Structure(syncTimes: sync, frameCount: frames, reordered: reordered)
}

// MARK: - 实验

final class Lab {
    let name: String
    let asset: AVURLAsset
    let item: AVPlayerItem
    let player: AVPlayer
    let output: AVPlayerItemVideoOutput
    let fps: Double
    let keyFrames: Set<Int>
    let duration: Double

    init(name: String, url: URL, fps: Double, syncTimes: [Double]) throws {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        player.isMuted = true
        spin(timeout: 20) { item.status != .unknown }
        guard item.status == .readyToPlay else { throw item.error ?? Failure(description: "视频没准备好") }
        self.name = name
        self.fps = fps
        self.keyFrames = Set(syncTimes.map { Int(($0 * fps).rounded()) })
        self.asset = asset
        self.item = item
        self.output = output
        self.player = player
        self.duration = item.duration.seconds
    }

    /// 跳转并等完成，返回耗时（秒）。
    @discardableResult
    func seek(to time: Double, exact: Bool) -> Double {
        let flag = Flag()
        let start = CACurrentMediaTime()
        let tolerance: CMTime = exact ? .zero : .positiveInfinity
        player.seek(to: CMTime(seconds: time, preferredTimescale: 90_000), toleranceBefore: tolerance, toleranceAfter: tolerance) { finished in
            flag.end = CACurrentMediaTime()
            flag.finished = finished
            flag.done = true
        }
        spin(timeout: 30) { flag.done }
        return flag.done ? flag.end - start : 30
    }

    /// 按 120Hz 取播放器新出的画面，返回每张画面的视频时间。`tick` 每次取之前调用（传入已过去的秒数）。
    func sample(seconds: Double, tick: ((Double) -> Void)? = nil) -> [Double] {
        var shown: [Double] = []
        let start = CACurrentMediaTime()
        var next = start
        while CACurrentMediaTime() - start < seconds {
            let now = CACurrentMediaTime()
            if now >= next {
                next += 1.0 / 120.0
                tick?(now - start)
                let itemTime = output.itemTime(forHostTime: now)
                if output.hasNewPixelBuffer(forItemTime: itemTime) {
                    var display = CMTime.invalid
                    if output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &display) != nil, display.isValid {
                        shown.append(display.seconds)
                    }
                }
            }
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.0005))
        }
        return shown
    }

    func describe(_ shown: [Double], wall: Double) -> String {
        guard !shown.isEmpty else { return "一张画面都没有" }
        let frames = shown.map { Int(($0 * fps).rounded()) }
        let distinct = Set(frames).count
        let keys = frames.filter { keyFrames.contains($0) }.count
        var maxGap = 0.0
        for (a, b) in zip(shown, shown.dropFirst()) {
            maxGap = max(maxGap, abs(b - a))
        }
        return String(
            format: "画面 %.1f 张/秒（不同的 %ld 张），其中关键帧占 %.0f%%，相邻两张最大相隔 %.2f 秒视频",
            Double(shown.count) / wall, distinct, 100 * Double(keys) / Double(shown.count), maxGap
        )
    }

    // 1. 精确跳转耗时和离关键帧多远的关系
    func exactSeekCost(keyFrameAt base: Double) {
        print("【1】精确跳转一次要多久（先跳到很远的地方，再精确跳到「关键帧 \(Int(base)) 秒 + 偏移」）")
        for offset in [0.0, 1.0, 3.0, 6.0, 9.9] {
            seek(to: duration - 5, exact: false)
            let cost = seek(to: base + offset, exact: true)
            print(String(format: "  偏移 %4.1f 秒：%4.0f 毫秒", offset, cost * 1000))
        }
        for _ in 0..<3 {
            seek(to: duration - 5, exact: false)
            let cost = seek(to: base + 4.5, exact: false)
            print(String(format: "  对照：关键帧跳转（不精确）%4.0f 毫秒", cost * 1000))
        }
    }

    // 2. 连续往前 / 往后小步精确跳转，看每一步的耗时会不会越来越长
    func chainedExactSeeks(from start: Double, span: Double, step: Double) {
        print(String(format: "【2】从 %.0f 秒起，每次往前精确跳 %.2f 秒（像手指慢慢往前拖）", start, step))
        seek(to: start, exact: true)
        var t = start
        var costs: [(Double, Double)] = []
        while t + step < start + span {
            t += step
            costs.append((t - start, seek(to: t, exact: true)))
        }
        report(costs)
        print(String(format: "【2b】再从 %.2f 秒往后精确跳回来（像手指慢慢往回拖）", t))
        costs = []
        let end = t
        while t - step > start {
            t -= step
            costs.append((end - t, seek(to: t, exact: true)))
        }
        report(costs)
    }

    private func report(_ costs: [(Double, Double)]) {
        guard !costs.isEmpty else { return }
        let picks = [0, costs.count / 4, costs.count / 2, 3 * costs.count / 4, costs.count - 1]
        for index in picks {
            print(String(format: "  走了 %5.2f 秒时：这一步 %4.0f 毫秒", costs[index].0, costs[index].1 * 1000))
        }
        let average = costs.map { $0.1 }.reduce(0, +) / Double(costs.count)
        print(String(format: "  平均每步 %.0f 毫秒 → 每秒最多换 %.1f 张画面", average * 1000, 1 / max(average, 0.001)))
    }

    // 3. 倍速播放（正放、倒放）
    func rates(_ rates: [Double], from start: Double, seconds: Double) {
        print("【3】倍速播放：canPlayFastForward=\(item.canPlayFastForward) canPlayReverse=\(item.canPlayReverse) canPlayFastReverse=\(item.canPlayFastReverse)")
        for rate in rates {
            player.rate = 0
            seek(to: start, exact: true)
            _ = sample(seconds: 0.1)
            let t0 = player.currentTime().seconds
            let wall0 = CACurrentMediaTime()
            player.rate = Float(rate)
            let shown = sample(seconds: seconds)
            let wall = CACurrentMediaTime() - wall0
            let t1 = player.currentTime().seconds
            player.rate = 0
            print(String(format: "  %+5.0f 倍：实际 %+6.1f 倍，", rate, (t1 - t0) / wall) + describe(shown, wall: wall))
        }
    }

    // 4. 模拟手指以固定速度拖：三种追法比一比
    enum Chase { case exactSeeks, keyFrameSeeks, rate }

    func chase(_ mode: Chase, speed: Double, from start: Double, seconds: Double) {
        player.rate = 0
        seek(to: start, exact: true)
        _ = sample(seconds: 0.1)
        let state = ChaseState()
        state.lastSent = start
        let wall0 = CACurrentMediaTime()
        let shown = sample(seconds: seconds) { elapsed in
            let target = start + speed * elapsed
            switch mode {
            case .exactSeeks, .keyFrameSeeks:
                guard !state.inFlight, abs(target - state.lastSent) >= 1 / self.fps else { return }
                state.inFlight = true
                state.lastSent = target
                let tolerance: CMTime = mode == .exactSeeks ? .zero : .positiveInfinity
                self.player.seek(to: CMTime(seconds: target, preferredTimescale: 90_000), toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in
                    DispatchQueue.main.async { state.inFlight = false }
                }
            case .rate:
                let position = self.player.currentTime().seconds
                state.lags.append(target - position)
                let wanted = Float(min(max(speed + 6 * (target - position), 0), 64))
                if abs(wanted - state.lastRate) > 0.08 * max(1, state.lastRate) {
                    self.player.rate = wanted
                    state.lastRate = wanted
                }
            }
        }
        let lags = state.lags
        let wall = CACurrentMediaTime() - wall0
        player.rate = 0
        let name: String
        switch mode {
        case .exactSeeks: name = "连续精确跳转"
        case .keyFrameSeeks: name = "连续关键帧跳转"
        case .rate: name = "倍速追手指"
        }
        var line = String(format: "  手指每秒拖 %2.0f 秒视频 · %@：", speed, name) + describe(shown, wall: wall)
        if !lags.isEmpty {
            let tail = lags.suffix(lags.count / 2)
            line += String(format: "，后半段平均落后手指 %.2f 秒", tail.reduce(0, +) / Double(max(tail.count, 1)))
        } else if let last = shown.last {
            line += String(format: "，结束时落后手指 %.2f 秒", start + speed * seconds - last)
        }
        print(line)
    }
}

// 5. 自己顺序解码的速度
func decodeThroughput(url: URL, from: Double, seconds: Double) throws {
    let asset = AVURLAsset(url: url)
    guard let track = asset.tracks(withMediaType: .video).first else { return }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    ])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    reader.timeRange = CMTimeRange(
        start: CMTime(seconds: from, preferredTimescale: 600),
        duration: CMTime(seconds: seconds, preferredTimescale: 600)
    )
    let start = CACurrentMediaTime()
    guard reader.startReading() else { throw reader.error ?? Failure(description: "读不了") }
    var count = 0
    var firstPTS = -1.0
    var firstAt = 0.0
    while let sample = output.copyNextSampleBuffer() {
        guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
        if firstPTS < 0 {
            firstPTS = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            firstAt = CACurrentMediaTime() - start
        }
        count += 1
    }
    let wall = CACurrentMediaTime() - start
    print(String(
        format: "【5】AVAssetReader 从 %.1f 秒顺序解码 %.0f 秒：%ld 帧用了 %.2f 秒 = 每秒 %.0f 帧；第一帧是 %.2f 秒处的，%.0f 毫秒后出来",
        from, seconds, count, wall, Double(count) / wall, firstPTS, firstAt * 1000
    ))
}

// MARK: - 主程序

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "scrub-lab")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

let specs = [
    // 关键帧间隔 10 秒（300 帧），像很多下载的电影
    VideoSpec(name: "gop10s-360p", width: 640, height: 360, seconds: 120, fps: 30, keyFrameInterval: 300, bitrate: 800_000),
    VideoSpec(name: "gop10s-720p", width: 1280, height: 720, seconds: 90, fps: 30, keyFrameInterval: 300, bitrate: 2_500_000),
]

for spec in specs {
    print("")
    print("==================== \(spec.name) ====================")
    do {
        let made = CACurrentMediaTime()
        let url = try makeVideo(spec, in: folder)
        let info = try structure(of: AVURLAsset(url: url))
        let gaps = zip(info.syncTimes, info.syncTimes.dropFirst()).map { $1 - $0 }
        print(String(
            format: "生成用了 %.0f 秒；%ld 帧，关键帧 %ld 个（平均间隔 %.1f 秒），%@",
            CACurrentMediaTime() - made, info.frameCount, info.syncTimes.count,
            gaps.isEmpty ? 0 : gaps.reduce(0, +) / Double(gaps.count),
            info.reordered ? "有 B 帧（解码顺序≠显示顺序）" : "没有 B 帧"
        ))
        print("关键帧位置（秒）：" + info.syncTimes.prefix(14).map { String(format: "%.1f", $0) }.joined(separator: " "))

        let lab = try Lab(name: spec.name, url: url, fps: Double(spec.fps), syncTimes: info.syncTimes)
        let base = info.syncTimes.count > 3 ? info.syncTimes[3] : 30
        lab.exactSeekCost(keyFrameAt: base)
        lab.chainedExactSeeks(from: base, span: 9.9, step: 0.25)
        lab.rates([1, 2, 4, 8, 16, 32], from: 5, seconds: 2)
        lab.rates([-1, -2, -4, -8, -16], from: lab.duration - 5, seconds: 2)
        print("【4】模拟手指匀速拖 3 秒")
        for speed in [5.0, 20.0, 40.0] {
            lab.chase(.exactSeeks, speed: speed, from: 2, seconds: 3)
            lab.chase(.keyFrameSeeks, speed: speed, from: 2, seconds: 3)
            lab.chase(.rate, speed: speed, from: 2, seconds: 3)
        }
        try decodeThroughput(url: url, from: base + 5, seconds: 20)
    } catch {
        print("出错：\(error)")
    }
}
print("")
print("实验结束")
