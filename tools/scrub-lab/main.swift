// 底层试验（1.4）：在云端 Mac 上直接编译 App 里备画面的那两个文件（ScrubFiller、ScrubPicture），拿真的系统解码器来测。
// 不编整个 App、不开模拟器，几分钟出结果。改了那两个文件、或者 Core 的 FrameCache 就会自动跑（.github/workflows/scrub-lab.yml）。
//
//   swiftc -O -swift-version 5 -o lab tools/scrub-lab/main.swift App/Player/{ScrubFiller,ScrubPicture,ScrubViewer,BoostRenderer}.swift Core/Sources/InfuseCore/*.swift
//   ./lab check tools/scrub-lab/films 0 3     对不对：每种结构的片子，备好的每张画面是不是那个时间该有的那一帧、有没有花、
//                                            和播放器停下来的是不是同一帧、调亮以后颜色一不一样（分成 3 份跑，这是第 0 份）
//   ./lab sharp                              清不清楚：拿照片当画面，和 1.3.7 的存法比，哪个更像原画
//   ./lab make speed.mp4                     生成 1080p、10 秒一个关键帧的片子
//   ./lab speed speed.mp4                    快不快：备一张要多久、一张多大、滑动时每秒能换几张；
//                                            抢不抢：后台备画面时，播放掉不掉帧，播放器跳转慢不慢
//
// check 有错就以失败退出；speed 是云端虚拟机上的数字，只用来前后对比，不代表真机。
import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox

setvbuf(stdout, nil, _IOLBF, 0)

func spin(timeout: Double, _ condition: () -> Bool) {
    let end = CACurrentMediaTime() + timeout
    while !condition(), CACurrentMediaTime() < end {
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
    }
}

func ms(_ seconds: Double) -> String { String(format: "%.1f", seconds * 1000) }

/// 这个程序现在占多少内存（MB，和 iOS 判断要不要关掉 App 时看的是同一个数）。
func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return status == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : -1
}

// MARK: - 看一张画面

/// 画面里的帧号（最上面一排黑白方块）和 64×36 的缩影（用来查有没有花）。
struct LabLook {
    static let bits = 12
    let number: Int
    let thumb: [Int]

    /// `width`、`height`：片子原来的尺寸（方块的位置按原尺寸算）。
    init?(_ buffer: CVPixelBuffer, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let raw = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let base = raw.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        func luma(_ x: Double, _ y: Double) -> Int {
            let cx = min(max(Int(x * Double(w)), 1), w - 2)
            let cy = min(max(Int(y * Double(h)), 1), h - 2)
            var sum = 0
            for dy in -1...1 { for dx in -1...1 { sum += Int(base[(cy + dy) * stride + cx + dx]) } }
            return sum / 9
        }
        let block = Double(width / 16)
        var value = 0
        for bit in 0..<Self.bits {
            let x = (Double(2 + bit) + 0.5) * block / Double(width)
            let y = 1.5 * block / Double(height)
            value = value << 1 | (luma(x, y) > 125 ? 1 : 0)
        }
        number = value
        var grid: [Int] = []
        for row in 0..<36 { for column in 0..<64 { grid.append(luma((Double(column) + 0.5) / 64, (Double(row) + 0.5) / 36)) } }
        thumb = grid
    }

    /// 平均每个点差多少（0～255）。
    func difference(_ other: LabLook) -> Double {
        var sum = 0
        for (a, b) in zip(thumb, other.thumb) { sum += abs(a - b) }
        return Double(sum) / Double(thumb.count)
    }
}

// MARK: - 模仿 App 里的 ScrubFrameCache：按 Core 的规则一段一段备

final class LabShelf {
    let filler: ScrubFiller
    let duration: Double
    let keyFrameInterval: Double
    var index = ScrubFrameIndex()
    var pictures: [Int: ScrubPicture] = [:]
    var attempted: [ClosedRange<Double>] = []
    var jobs = 0
    var peakMemory = 0
    var endings: [String] = []
    /// 每一段实际从哪解到哪
    var spans: [ClosedRange<Double>] = []
    private var nextID = 0

    /// 这台虚拟机没有编码芯片，按 App 的规则（.automatic）会改存没压缩的小图，所以平时专门测压缩的。
    init(asset: AVAsset, track: AVAssetTrack, duration: Double, keyFrameInterval: Double, recipe: PicturePacker.Recipe, mode: PicturePacker.Mode = .packed) {
        filler = ScrubFiller(asset: asset, track: track, packer: PicturePacker(recipe: recipe, mode: mode))
        self.duration = duration
        self.keyFrameInterval = keyFrameInterval
        if track.nominalFrameRate > 1 { index.frameDuration = 1 / Double(track.nominalFrameRate) }
    }

    /// 和 App 里一样：手指在 `time`、每秒走 `velocity` 秒视频，先解开哪几张。
    func wishes(at time: Double, velocity: Double) -> [ScrubViewer.Wish] {
        var seen = Set<Int>()
        return ScrubLookAhead.times(target: time, velocity: velocity, spacing: max(index.spacing, index.frameDuration)).compactMap { time in
            guard let entry = index.picture(at: time), seen.insert(entry.id).inserted, let picture = pictures[entry.id] else { return nil }
            return ScrubViewer.Wish(id: entry.id, time: entry.time, picture: picture)
        }
    }

    func store(_ batch: [TimedPicture]) {
        peakMemory = max(peakMemory, footprint())
        for item in batch where index.insert(time: item.time, id: nextID, bytes: item.picture.byteCount) {
            pictures[nextID] = item.picture
            nextID += 1
        }
        // 和 App 里的 ScrubFrameCache.store 一样
        if filler.packer.usesPlainPictures, index.spacing < 1.0 / 15 {
            index.spacing = 1.0 / 15
            attempted.removeAll()
        }
    }

    /// 开始备下一段；没有要备的返回 false。`isPlaying`：播放中一次要一整段（见 ScrubPrefetch.pieceLength）。
    func startNext(anchor: Double, reach: Double, isPlaying: Bool = false, finish: @escaping () -> Void) -> Bool {
        guard let range = ScrubPrefetch.nextRange(
            index: index, anchor: anchor, reach: reach,
            chunk: ScrubPrefetch.pieceLength(keyFrameInterval: keyFrameInterval, isPlaying: isPlaying),
            duration: duration, skipping: attempted
        ) else { return false }
        jobs += 1
        filler.start(
            ScrubFiller.Job(range: range, keep: max(anchor - reach, 0)...(anchor + reach), existing: index),
            urgent: true,
            began: { [weak self] in self?.spans.append($0) },
            deliver: { [weak self] in self?.store($0) },
            finish: { [weak self] ending in
                guard let self else { return }
                self.endings.append("\(ending)")
                if case let .done(tried) = ending { self.attempted += self.index.uncovered(in: tried) }
                finish()
            }
        )
        return true
    }

    func fillAll(anchor: Double, reach: Double, timeout: Double = 60) {
        let end = CACurrentMediaTime() + timeout
        while CACurrentMediaTime() < end, jobs < 60 {
            var finished = false
            guard startNext(anchor: anchor, reach: reach, finish: { finished = true }) else { return }
            spin(timeout: timeout) { finished }
        }
    }
}

// MARK: - 1. 对不对

struct LabFrame {
    let time: Double
    let look: LabLook
}

/// 系统自己解码（AVAssetReader）得到的标准答案。
func systemFrames(_ asset: AVAsset, _ track: AVAssetTrack, width: Int, height: Int) throws -> [LabFrame] {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    ])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? NSError(domain: "lab", code: 1) }
    var frames: [LabFrame] = []
    while let sample = output.copyNextSampleBuffer() {
        autoreleasepool {
            guard let buffer = CMSampleBufferGetImageBuffer(sample), let look = LabLook(buffer, width: width, height: height) else { return }
            frames.append(LabFrame(time: CMSampleBufferGetPresentationTimeStamp(sample).seconds, look: look))
        }
    }
    return frames
}

/// 压缩着读出来的头几个样本长什么样（时间在哪条时间线上、从哪里开始）。
func dumpSamples(_ asset: AVAsset, _ track: AVAssetTrack, from start: Double, count: Int) {
    guard let reader = try? AVAssetReader(asset: asset) else { return }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 90_000), duration: .positiveInfinity)
    guard reader.startReading() else { print("    读不了：\(String(describing: reader.error))"); return }
    var line: [String] = []
    while line.count < count, let sample = output.copyNextSampleBuffer() {
        let n = CMSampleBufferGetNumSamples(sample)
        let traits = SampleTraits(sample)
        var marks = traits.isKey ? "K" : (traits.neededByOthers ? "" : "b")
        if let raw = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
           let first = (raw as NSArray).firstObject as? NSDictionary, first[kCMSampleAttachmentKey_DoNotDisplay] != nil {
            marks += "藏"
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        let out = CMSampleBufferGetOutputPresentationTimeStamp(sample).seconds
        line.append(String(format: "%.3f", pts) + (abs(pts - out) > 0.0005 ? String(format: "→%.3f", out) : "") + marks + (n == 1 ? "" : "×\(n)"))
    }
    reader.cancelReading()
    print("    从 \(String(format: "%.2f", start)) 秒读：" + line.joined(separator: " "))
}

var problems = 0

func checkFilm(_ url: URL) {
    let name = url.deletingPathExtension().lastPathComponent
    let asset = AVURLAsset(url: url)
    guard let track = asset.tracks(withMediaType: .video).first else {
        print("✘ \(name)：打不开")
        problems += 1
        return
    }
    let size = track.naturalSize
    var width = Int(size.width), height = Int(size.height)
    if let format = track.formatDescriptions.first {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format as! CMFormatDescription)
        width = Int(dimensions.width)
        height = Int(dimensions.height)
    }
    let duration = asset.duration.seconds
    let segments = track.segments.map { segment in
        let map = segment.timeMapping
        return segment.isEmpty
            ? String(format: "空 %.3f 秒", map.target.duration.seconds)
            : String(format: "%.3f→%.3f", map.source.start.seconds, map.target.start.seconds)
    }.joined(separator: "、")
    let truth: [LabFrame]
    do {
        truth = try systemFrames(asset, track, width: width, height: height)
    } catch {
        print("－ \(name)：这台机器自己也解不了（\(error.localizedDescription)），跳过")
        return
    }
    let middle = duration * 0.55
    let recipe = PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, budget: 220 << 20)
    let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 5, recipe: recipe)
    let began = CACurrentMediaTime()
    shelf.fillAll(anchor: middle, reach: 60)
    let seconds = CACurrentMediaTime() - began

    // 每张备好的画面：帧号对应的时间要和标准答案一样，画面不能花
    let unpacker = PictureUnpacker()
    var wrong: [String] = []
    var ugly = 0
    var worst = 0.0
    var opened = 0
    var timesOf: [Int: [Double]] = [:] // 时间线开头是空的片子，第一帧会出现两次
    let start = track.segments.first { !$0.isEmpty }?.timeMapping.target.start.seconds ?? 0
    var expected = ScrubFrameIndex()
    expected.frameDuration = shelf.index.frameDuration
    for frame in truth {
        timesOf[frame.look.number, default: []].append(frame.time)
        if frame.time >= start - 0.001 { expected.insert(time: frame.time, id: frame.look.number) }
    }
    var numberAt: [(time: Double, number: Int)] = []
    for entry in shelf.index.entries {
        guard let picture = shelf.pictures[entry.id], let buffer = unpacker.unpack(picture),
              let look = LabLook(buffer, width: width, height: height)
        else { continue }
        opened += 1
        numberAt.append((entry.time, look.number))
        if let same = truth.first(where: { $0.look.number == look.number && abs($0.time - entry.time) < 0.002 }) {
            let difference = same.look.difference(look)
            worst = max(worst, difference)
            if difference > 6 { ugly += 1 }
        } else {
            wrong.append(String(format: "%.3f 秒是第 %ld 帧（应在 %@）", entry.time, look.number,
                                timesOf[look.number].map { String(format: "%.3f", $0[0]) } ?? "没有"))
        }
    }
    // 标准答案里有、我们没备到的（60 帧的片子隔一帧存一张，按 Core 的规则数该有几张）
    let spacing = truth.count > 1 ? (truth.last!.time - truth.first!.time) / Double(truth.count - 1) : 0.04
    let expectedCount = expected.count
    let missing = truth.filter { $0.time >= start - 0.001 && shelf.index.nearest(to: $0.time) == nil }.count
    // 前后两张最多隔多久（稳稳的才匀）
    let widest = zip(shelf.index.entries, shelf.index.entries.dropFirst()).map { $1.time - $0.time }.max() ?? 0
    let holes = shelf.index.uncovered(in: (truth.first?.time ?? 0)...(truth.last?.time ?? 0))

    // 播放器精确跳过去，停下来的那一帧，要和我们在同一时间备好的是同一帧
    let item = AVPlayerItem(asset: asset)
    let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    ])
    item.add(video)
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    spin(timeout: 10) { item.status != .unknown }
    var compared = 0
    var mismatched: [String] = []
    for step in 1...10 {
        let target = duration * Double(step) / 11 + 0.013
        var done = false
        player.seek(to: CMTime(seconds: target, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in done = true }
        spin(timeout: 5) { done }
        var landed: (time: Double, number: Int)?
        spin(timeout: 1.5) {
            var display = CMTime.invalid
            let now = item.currentTime()
            guard let buffer = video.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &display),
                  let look = LabLook(buffer, width: width, height: height), display.isValid,
                  abs(display.seconds - target) < 0.3
            else { return false }
            landed = (display.seconds, look.number)
            return true
        }
        guard let landed, let shown = shelf.index.picture(at: target),
              let ours = numberAt.first(where: { $0.time == shown.time })
        else { continue }
        compared += 1
        if ours.number != landed.number, spacing >= 0.025 || abs(ours.number - landed.number) > 1 {
            mismatched.append(String(format: "%.3f 秒：播放器第 %ld 帧（%.3f），备好的第 %ld 帧（%.3f）", target, landed.number, landed.time, ours.number, ours.time))
        }
    }

    let bytes = shelf.index.count > 0 ? shelf.index.byteCount / shelf.index.count : 0
    let enough = shelf.index.count >= expectedCount * 99 / 100
    let good = wrong.isEmpty && ugly == 0 && missing == 0 && mismatched.isEmpty && enough && opened == shelf.index.count
    if !good { problems += 1 }
    print("\(good ? "✔" : "✘") \(name)：\(truth.count) 帧，备了 \(shelf.index.count) 张（该有 \(expectedCount)），"
        + "时间不对 \(wrong.count)，花 \(ugly)（最多差 \(String(format: "%.1f", worst))），没盖到 \(missing)，"
        + "和播放器比 \(compared) 处、不同 \(mismatched.count)，相邻两张最多隔 \(ms(widest)) 毫秒，一张 \(bytes / 1000) KB，"
        + "分 \(shelf.jobs) 段、\(String(format: "%.1f", seconds)) 秒，时间线 \(segments)")
    for text in wrong.prefix(4) { print("    时间不对：" + text) }
    for text in mismatched.prefix(4) { print("    和播放器不同：" + text) }
    if !holes.isEmpty { print("    空档：" + holes.prefix(4).map { String(format: "%.2f～%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: "、")) }
    if !good {
        print("    每段的结果：" + shelf.endings.joined(separator: " "))
        let have = Set(numberAt.map(\.number))
        let lost = expected.entries.map(\.id).filter { !have.contains($0) }
        print("    漏掉 \(lost.count) 帧：" + lost.prefix(40).map(String.init).joined(separator: " "))
    }
    checkKeyFrames(asset, track, duration: duration)
    if shelf.filler.nudges > 0 { print("    等画面等太久、催了 \(shelf.filler.nudges) 次") }
    if !good {
        dumpSamples(asset, track, from: 0, count: 8)
        dumpSamples(asset, track, from: middle, count: 8)
        if !enough { huntMissing(asset, track) }
    }
    describeColors(video, item, shelf)
    let turned = abs(track.preferredTransform.b) > 0.5
    compareBrightened(asset, player: player, item: item, shelf: shelf, at: [duration * 0.3, duration * 0.62],
                      turned: turned, isHDR: track.hasMediaCharacteristic(.containsHDRVideo))
}

/// 看目录找到的关键帧，和系统从半路读起时给的第一张，要是同一张。
func checkKeyFrames(_ asset: AVAsset, _ track: AVAssetTrack, duration: Double) {
    let finder = KeyFrameFinder(track: track)
    var same = 0, total = 0
    var different: [String] = []
    for step in 1...9 {
        let time = CMTime(seconds: duration * Double(step) / 10 + 0.013, preferredTimescale: 90_000)
        guard let reader = try? AVAssetReader(asset: asset) else { continue }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = CMTimeRange(start: time, duration: CMTime(value: 1, timescale: 1000))
        guard reader.startReading() else { continue }
        var first: Double?
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 { first = CMSampleBufferGetOutputPresentationTimeStamp(sample).seconds; break }
        }
        reader.cancelReading()
        guard let first else { continue }
        total += 1
        let found = finder.last(before: time)?.seconds
        // 片头之前藏着的关键帧：从片头读起是对的
        if let found, abs(found - first) < 0.0005 || (first < 0 && found < 0.7) {
            same += 1
        } else {
            different.append(String(format: "%.2f 秒：系统 %.3f，目录 %@", time.seconds, first, found.map { String(format: "%.3f", $0) } ?? "没找到"))
        }
    }
    print("    \(same == total ? "✔" : "－") 看目录找关键帧：\(same)/\(total) 处和系统一样" + (different.isEmpty ? "" : "；" + different.prefix(4).joined(separator: "，")))
}

/// 漏画面时用：同一个片子换几种解码设置各解一遍，看哪些画面没交出来、系统给了什么理由。
func huntMissing(_ asset: AVAsset, _ track: AVAssetTrack) {
    let now: VTDecodeFrameFlags = [._EnableAsynchronousDecompression]
    let setups: [(name: String, flags: VTDecodeFrameFlags, realTime: Bool?, strip: Bool, pack: Bool)] = [
        ("同步", [], nil, false, false),
        ("异步", now, nil, false, false),
        ("异步、不赶时间（App 现在用的）", now, false, false, false),
        ("异步、赶时间", now, true, false, false),
        ("异步、不赶时间、去掉「没人靠它」的标记", now, false, true, false),
        ("异步、不赶时间、接着压缩", now, false, false, true),
    ]
    for setup in setups {
        guard let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = true
        reader.add(output)
        guard reader.startReading() else { return }
        let packer = PicturePacker(recipe: PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, budget: 1), mode: .packed)
        let lock = NSLock()
        var session: VTDecompressionSession?
        var total = 0, images = 0, packed = 0
        var reasons: [String: Int] = [:]
        var lost: [String] = []
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0, let format = CMSampleBufferGetFormatDescription(sample) else { continue }
            if session == nil {
                VTDecompressionSessionCreate(
                    allocator: nil, formatDescription: format, decoderSpecification: nil,
                    imageBufferAttributes: [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary,
                    outputCallback: nil, decompressionSessionOut: &session
                )
                if let session, let realTime = setup.realTime {
                    VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: realTime ? kCFBooleanTrue : kCFBooleanFalse)
                }
            }
            guard let session else { print("    \(setup.name)：解码器没建起来"); return }
            let traits = SampleTraits(sample)
            if setup.strip, let raw = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
               let first = (raw as NSArray).firstObject as? NSMutableDictionary {
                first.removeObject(forKey: kCMSampleAttachmentKey_IsDependedOnByOthers)
            }
            let number = Int((CMSampleBufferGetOutputPresentationTimeStamp(sample).seconds * Double(track.nominalFrameRate)).rounded())
            total += 1
            let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: setup.flags, infoFlagsOut: nil) { status, info, image, _, _ in
                lock.lock()
                if image != nil {
                    images += 1
                } else {
                    reasons["状态 \(status) 标志 \(info.rawValue)", default: 0] += 1
                    lost.append("\(number)\(traits.neededByOthers ? "" : "b")")
                }
                lock.unlock()
                if let image, setup.pack {
                    packer.pack(image) { picture in
                        lock.lock()
                        if picture != nil { packed += 1 }
                        lock.unlock()
                    }
                }
            }
            if status != noErr {
                lock.lock()
                reasons["直接返回 \(status)", default: 0] += 1
                lock.unlock()
            }
        }
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        packer.finish()
        lock.lock()
        print("    \(setup.name)：\(total) 帧交出来 \(images)" + (setup.pack ? "、压缩好 \(packed)" : "") + "，没交的：\(reasons)，第 "
            + lost.prefix(16).joined(separator: " ") + " 帧")
        lock.unlock()
    }
}

/// 播放器和小图的颜色标记一不一样（没写颜色信息的片子，两边要按同一种猜）。
func describeColors(_ video: AVPlayerItemVideoOutput, _ item: AVPlayerItem, _ shelf: LabShelf) {
    func tags(_ buffer: CVPixelBuffer?) -> String {
        guard let buffer else { return "没拿到" }
        return [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey].map { key in
            (CVBufferCopyAttachment(buffer, key, nil) as? String).map { $0.replacingOccurrences(of: "ITU_R_", with: "") } ?? "无"
        }.joined(separator: "/")
    }
    let theirs = video.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil)
    let ours = shelf.pictures.values.first.flatMap { PictureUnpacker().unpack($0) }
    let a = tags(theirs), b = tags(ours)
    print("    颜色标记（色域/曲线/矩阵）：播放器 \(a)，小图 \(b)" + (a == b ? "" : " ← 不一样"))
}

/// 亮度超过 100%：播放器调亮的画面，和拖动时用的小图调亮以后，颜色要一样。
func compareBrightened(_ asset: AVAsset, player: AVPlayer, item: AVPlayerItem, shelf: LabShelf, at times: [Double], turned: Bool, isHDR: Bool) {
    let renderer = BoostRenderer()
    var ready = false
    renderer.setStrength(0.6) { ready = true }
    spin(timeout: 5) { ready }
    let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    item.add(video)
    item.videoComposition = renderer.makeComposition(for: asset)
    let viewer = ScrubViewer()
    let points = [(0.2, 0.42), (0.5, 0.42), (0.8, 0.42)]
    var lines: [String] = []
    var worst = 0
    var sizes = ""
    for time in times {
        var done = false
        player.seek(to: CMTime(seconds: time, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in done = true }
        spin(timeout: 5) { done }
        var theirs: CVPixelBuffer?
        spin(timeout: 3) {
            var display = CMTime.invalid
            guard let buffer = video.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &display),
                  display.isValid, abs(display.seconds - time) < 0.2
            else { return false }
            theirs = buffer
            return true
        }
        viewer.setTint(renderer)
        viewer.want(Array(shelf.wishes(at: time, velocity: 0).prefix(1)))
        var ours: CVPixelBuffer?
        spin(timeout: 2) { ours = viewer.best(near: time, shown: nil)?.buffer; return ours != nil }
        guard let theirs, let ours else { lines.append("没拿到画面"); worst = 999; continue }
        sizes = "\(CVPixelBufferGetWidth(theirs))×\(CVPixelBufferGetHeight(theirs))/\(CVPixelBufferGetWidth(ours))×\(CVPixelBufferGetHeight(ours))"
        for (x, y) in points {
            // 小图是文件里原样的方向，播放器给的是转好的
            let a = turned ? color(theirs, 1 - y, x) : color(theirs, x, y), b = color(ours, x, y)
            worst = max(worst, zip(a, b).map { abs($0 - $1) }.max() ?? 0)
            lines.append("\(a)/\(b)")
        }
    }
    item.videoComposition = nil
    let good = worst <= 6 || isHDR
    if !good { problems += 1 }
    print("    \(good ? "✔" : "✘") 调亮以后的颜色\(isHDR ? "（HDR，App 里这时不用小图，只看看）" : "")：最多差 \(worst)（播放器/小图，红绿蓝 0～255，\(sizes)）："
        + (good ? lines.prefix(4) : lines.prefix(6)).joined(separator: " "))
}

private let colorContext = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

/// 画面里一点的颜色（周围 3×3 平均）：按画面自己的颜色标记换算成 sRGB。
func color(_ buffer: CVPixelBuffer, _ x: Double, _ y: Double) -> [Int] {
    let image = CIImage(cvPixelBuffer: buffer)
    let side = 3
    let left = Int(x * Double(CVPixelBufferGetWidth(buffer))) - 1
    let top = Int(y * Double(CVPixelBufferGetHeight(buffer))) - 1
    let rect = CGRect(x: left, y: CVPixelBufferGetHeight(buffer) - top - side, width: side, height: side)
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    colorContext.render(image, toBitmap: &pixels, rowBytes: side * 4, bounds: rect, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    return (0..<3).map { channel in
        (0..<side * side).reduce(0) { $0 + Int(pixels[$1 * 4 + channel]) } / (side * side)
    }
}

/// 模仿手指：每次屏幕刷新（120Hz）往前走一点，数 `seconds` 秒里换了几张不同的画面、最长多久没换。
func swipe(_ shelf: LabShelf, _ viewer: ScrubViewer, from start: Double, speed: Double, seconds: Double) -> (pictures: Int, longest: Double) {
    var shown: Double?
    var changes = 0
    var longest = 0.0
    let began = CACurrentMediaTime()
    var last = began
    var tick = 0
    while true {
        let now = CACurrentMediaTime()
        guard now - began < seconds else { break }
        let target = start + speed * (now - began)
        viewer.want(shelf.wishes(at: target, velocity: speed))
        if let entry = shelf.index.picture(at: target), let better = viewer.best(near: entry.time, shown: shown), better.time != shown {
            shown = better.time
            changes += 1
            longest = max(longest, now - last)
            last = now
        }
        tick += 1
        let next = began + Double(tick) / 120
        while CACurrentMediaTime() < next { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001)) }
    }
    return (changes, max(longest, CACurrentMediaTime() - last))
}

// MARK: - 2、3 用的 1080p 片子

/// 1920×1080、24 帧、约 10 秒一个关键帧、有 B 帧，画面里有在动的花纹（像真的片子一样不好压）。
func makeSpeedFilm(_ url: URL, seconds: Int) throws {
    try? FileManager.default.removeItem(at: url)
    let width = 1920, height = 1080
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 5_000_000,
            AVVideoMaxKeyFrameIntervalKey: 250,
            AVVideoAllowFrameReorderingKey: true,
        ] as [String: Any],
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? NSError(domain: "lab", code: 2) }
    writer.startSession(atSourceTime: .zero)
    // 一张大花纹，每帧挪一点再写进去
    var seed: UInt32 = 12345
    let side = 2048
    var texture = [UInt8](repeating: 0, count: side * side)
    for y in 0..<side {
        for x in 0..<side {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let wave = 60 * sin(Double(x) / 37) + 50 * cos(Double(y) / 53)
            texture[y * side + x] = UInt8(min(max(128 + wave + Double(seed >> 27) - 16, 16), 235))
        }
    }
    for frame in 0..<(seconds * 24) {
        while !input.isReadyForMoreMediaData { usleep(1000) }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &created)
        guard let buffer = created else { throw NSError(domain: "lab", code: 3) }
        CVPixelBufferLockBaseAddress(buffer, [])
        let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let dx = (frame * 3) % (side - width), dy = (frame * 2) % (side - height)
        texture.withUnsafeBufferPointer { source in
            for y in 0..<height {
                memcpy(luma + y * stride, source.baseAddress! + (y + dy) * side + dx, width)
            }
        }
        let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
        memset(chroma, Int32(100 + (frame / 24) % 50), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 24)) else {
            throw writer.error ?? NSError(domain: "lab", code: 4)
        }
    }
    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    guard writer.status == .completed else { throw writer.error ?? NSError(domain: "lab", code: 5) }
}

/// 播 `seconds` 秒，数播放器真正换了几张画面、最长多久没换。
func playback(_ player: AVPlayer, _ output: AVPlayerItemVideoOutput, seconds: Double) -> (frames: Int, longest: Double) {
    var times = Set<Int>()
    var last = CACurrentMediaTime()
    var longest = 0.0
    let end = last + seconds
    while CACurrentMediaTime() < end {
        let now = CACurrentMediaTime()
        let itemTime = output.itemTime(forHostTime: now)
        if output.hasNewPixelBuffer(forItemTime: itemTime) {
            var display = CMTime.invalid
            if output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &display) != nil, display.isValid {
                if times.insert(Int((display.seconds * 24).rounded())).inserted {
                    if times.count > 1 { longest = max(longest, now - last) }
                    last = now
                }
            }
        }
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
    }
    return (times.count, longest)
}

/// 从半路读起：几种办法各要多久。再核对看目录找到的关键帧，和系统读文件时给的第一张是不是同一张。
func measureOpening(_ asset: AVAsset, _ track: AVAssetTrack, duration: Double) {
    let positions = (1...6).map { duration * Double($0) / 7 + 0.31 }
    func average(_ values: [Double]) -> String { ms(values.reduce(0, +) / Double(max(values.count, 1))) }
    var keys: [Double] = []
    for (name, length) in [("一直读到片尾", CMTime.positiveInfinity), ("只读 1 毫秒", CMTime(value: 1, timescale: 1000)), ("只读 11 秒", CMTime(value: 11, timescale: 1))] {
        var starts: [Double] = [], firsts: [Double] = [], stops: [Double] = []
        for position in positions {
            let begin = CACurrentMediaTime()
            guard let reader = try? AVAssetReader(asset: asset) else { continue }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: position, preferredTimescale: 90_000), duration: length)
            guard reader.startReading() else { continue }
            let started = CACurrentMediaTime()
            var first: CMSampleBuffer?
            while let sample = output.copyNextSampleBuffer() {
                if CMSampleBufferGetNumSamples(sample) > 0 { first = sample; break }
            }
            let got = CACurrentMediaTime()
            reader.cancelReading()
            stops.append(CACurrentMediaTime() - got)
            starts.append(started - begin)
            firsts.append(got - started)
            if length == .positiveInfinity, let first { keys.append(CMSampleBufferGetOutputPresentationTimeStamp(first).seconds) }
        }
        print("从半路打开 · \(name)：开始 \(average(starts)) 毫秒，第一张 \(average(firsts))，叫停 \(average(stops))（最慢 \(ms(stops.max() ?? 0))）")
    }
    let finder = KeyFrameFinder(track: track)
    var costs: [Double] = []
    var found: [Double?] = []
    for position in positions {
        let begin = CACurrentMediaTime()
        let time = CMTime(seconds: position, preferredTimescale: 90_000)
        let key = finder.last(before: time)
        _ = finder.first(after: time)
        costs.append(CACurrentMediaTime() - begin)
        found.append(key?.seconds)
    }
    let same = zip(keys, found).filter { pair in pair.1.map { abs($0 - pair.0) < 0.0005 } ?? false }.count
    print("看目录找前后两个关键帧：平均 \(average(costs)) 毫秒，最慢 \(ms(costs.max() ?? 0))；和系统给的一样的有 \(same)/\(keys.count) 处")
}

func speedAndPlayback(_ url: URL) {
    let asset = AVURLAsset(url: url)
    guard let track = asset.tracks(withMediaType: .video).first else { return }
    let duration = asset.duration.seconds
    let anchor = duration / 2
    let size = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.intValue ?? 0
    print(String(format: "片子：1920×1080、24 帧、%.0f 秒、每秒 %.1f 兆比特", duration, Double(size) * 8 / duration / 1e6))
    measureOpening(asset, track, duration: duration)

    for recipe in [
        PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, budget: 220 << 20),
        PicturePacker.Recipe(longEdge: 960, bytesPerPicture: 28_000, budget: 120 << 20),
    ] {
        let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe)
        let before = footprint()
        shelf.peakMemory = before
        let began = CACurrentMediaTime()
        shelf.fillAll(anchor: anchor, reach: 12, timeout: 60)
        let seconds = CACurrentMediaTime() - began
        let count = shelf.index.count
        let unpacker = PictureUnpacker()
        var costs: [Double] = []
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<150 {
            guard let entry = shelf.index.entries.randomElement(using: &generator), let picture = shelf.pictures[entry.id] else { continue }
            let start = CACurrentMediaTime()
            _ = unpacker.unpack(picture)
            costs.append(CACurrentMediaTime() - start)
        }
        costs.sort()
        print("备画面时占的内存：开始前 \(before) MB，最多 \(shelf.peakMemory) MB，其中存下的画面 \(shelf.index.byteCount >> 20) MB")
        let plain = shelf.pictures.values.contains { if case .plain = $0 { return true } else { return false } }
        let each = count > 0 ? shelf.index.byteCount / count : 0
        print("长边 \(recipe.longEdge)：备 \(count) 张用了 \(String(format: "%.1f", seconds)) 秒（每秒 \(Int(Double(count) / seconds)) 张），分 \(shelf.jobs) 段，催了 \(shelf.filler.nudges) 次，压一张等 \(ms(shelf.filler.packer.measuredCost ?? 0)) 毫秒，"
            + "一张 \(each / 1000) KB，前后各 60 秒约 \((each * 24 * 120) >> 20) MB\(plain ? "（没压缩！）" : "")；"
            + "解开一张：平均 \(ms(costs.reduce(0, +) / Double(max(costs.count, 1)))) 毫秒，95% 在 \(ms(costs.isEmpty ? 0 : costs[costs.count * 95 / 100])) 毫秒内，最慢 \(ms(costs.last ?? 0))")
        guard recipe.longEdge == 1280 else { continue }
        // 亮度 200%：解开以后还要调亮
        let renderer = BoostRenderer()
        var isReady = false
        renderer.setStrength(1) { isReady = true }
        spin(timeout: 5) { isReady }
        // 滑动：每秒走 12、24 秒视频，旁边没有备 / 慢慢备 / 全速备；最后一种是亮度 200%
        for (name, pace, tint) in [
            ("旁边没在备", ScrubFillPace?.none, BoostRenderer?.none),
            ("旁边慢慢备", .gentle, nil),
            ("旁边全速备（对照）", .full, nil),
            ("亮度 200%、旁边没在备", nil, renderer),
        ] {
            let other = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe)
            var running = true
            if let pace {
                other.filler.setPace(pace)
                func next() {
                    guard running else { return }
                    _ = other.startNext(anchor: 20, reach: 15, finish: { next() })
                }
                next()
                spin(timeout: 0.4) { false }
            }
            var parts: [String] = []
            for speed in [12.0, -12, 24, -24] {
                let viewer = ScrubViewer()
                let start = speed > 0 ? anchor - 10 : anchor + 10
                if let tint {
                    // 和 App 里一样：强度定下来以后，先把当前位置旁边的几张解开、调亮
                    viewer.setTint(tint)
                    viewer.want(shelf.wishes(at: start, velocity: 0))
                    spin(timeout: 0.4) { false }
                }
                let result = swipe(shelf, viewer, from: start, speed: speed, seconds: 0.8)
                parts.append("每秒走 \(Int(speed)) 秒→每秒换 \(Int(Double(result.pictures) / 0.8)) 张、最长 \(ms(result.longest)) 毫秒")
            }
            running = false
            other.filler.stop()
            print("滑动 · \(name)：" + parts.joined(separator: "，"))
            spin(timeout: 2) { ScrubFiller.runningNow == 0 }
        }
        shelf.filler.release()
    }

    // 压缩太慢的机器自动改存没压缩的小图：这台虚拟机没有编码芯片，应该会改
    do {
        let recipe = PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, budget: 220 << 20)
        let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe, mode: .automatic)
        let began = CACurrentMediaTime()
        shelf.fillAll(anchor: anchor, reach: 12, timeout: 60)
        let seconds = CACurrentMediaTime() - began
        let plain = shelf.pictures.values.filter { if case .plain = $0 { return true } else { return false } }.count
        let holes = shelf.index.uncovered(in: (anchor - 12)...(anchor + 12)).count
        print("自动改存没压缩的：压一张等 \(ms(shelf.filler.packer.measuredCost ?? 0)) 毫秒，\(shelf.filler.packer.usesPlainPictures ? "改了" : "没改")；"
            + "备 \(shelf.index.count) 张用了 \(String(format: "%.1f", seconds)) 秒，其中没压缩的 \(plain) 张，没盖到的空档 \(holes) 处")
        shelf.filler.release()
    }

    let item = AVPlayerItem(asset: asset)
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    ])
    item.add(output)
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    spin(timeout: 15) { item.status != .unknown }
    let recipe = PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, budget: 220 << 20)

    func seek(_ time: Double) -> Double {
        var done = false
        let start = CACurrentMediaTime()
        player.seek(to: CMTime(seconds: time, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in done = true }
        spin(timeout: 20) { done }
        return CACurrentMediaTime() - start
    }

    // 播放：什么都不做 / 慢慢备 / 全速备（全速只是对照，App 播放中不会这样）
    for (name, pace) in [("不备画面", ScrubFillPace?.none), ("播放中慢慢备", .alongside), ("全速备（对照）", .full), ("不备画面（再来一次）", nil)] {
        _ = seek(5)
        let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe)
        var running = true
        if let pace {
            shelf.filler.setPace(pace)
            func next() {
                guard running else { return }
                _ = shelf.startNext(anchor: player.currentTime().seconds, reach: 60, isPlaying: true, finish: { next() })
            }
            next()
        }
        player.play()
        spin(timeout: 5) { player.timeControlStatus == .playing }
        _ = playback(player, output, seconds: 0.5)
        let position = player.currentTime().seconds
        let result = playback(player, output, seconds: 6)
        let advanced = player.currentTime().seconds - position
        running = false
        shelf.filler.stop()
        player.pause()
        let ready = shelf.index.ready(from: player.currentTime().seconds, forward: true, limit: 60)
        print("播放 6 秒 · \(name)：换了 \(result.frames) 张（该有 \(Int(advanced * 24))），最长 \(ms(result.longest)) 毫秒没换；这段时间备了 \(shelf.index.count) 张，后面连着备好 \(String(format: "%.0f", ready)) 秒"
            + (shelf.endings.contains("tooSlow") ? "，跟不上、停了 \(shelf.endings.filter { $0 == "tooSlow" }.count) 次" : ""))
        spin(timeout: 1) { ScrubFiller.runningNow == 0 }
    }

    // 播放器精确跳转：旁边什么都没有 / 正在全速备、跳之前让开 / 正在全速备、不让开（对照）
    for (name, fills, yields) in [("旁边没有备画面", false, false), ("正在备、跳之前让开", true, true), ("正在备、不让开（对照）", true, false)] {
        let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe)
        var running = true
        if fills {
            func next() {
                guard running else { return }
                _ = shelf.startNext(anchor: anchor, reach: 60, finish: { next() })
            }
            next()
            spin(timeout: 0.6) { false }
        }
        var costs: [Double] = []
        for step in 0..<6 {
            if fills, yields { shelf.filler.setPace(.paused) }
            costs.append(seek(12 + Double(step) * 7.7))
            if fills, yields {
                shelf.filler.setPace(.full)
                spin(timeout: 0.25) { false }
            }
        }
        running = false
        shelf.filler.stop()
        print("播放器精确跳一次 · \(name)：平均 \(ms(costs.reduce(0, +) / Double(costs.count))) 毫秒，最慢 \(ms(costs.max() ?? 0))")
        spin(timeout: 1) { ScrubFiller.runningNow == 0 }
    }

    // 跳到新地方停 1 秒（后台马上开始备这里），手指按下 0.1 秒后慢慢往前滑：头一下、后面几下播放器各要跳多久
    for (name, fills) in [("旁边没有备画面", false), ("正在备、手指按下就让开", true)] {
        var firsts: [Double] = []
        var others: [Double] = []
        for place in [33.47, 14.2, 53.9] {
            let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe)
            var running = true
            _ = seek(place)
            if fills {
                func next() {
                    guard running else { return }
                    _ = shelf.startNext(anchor: place, reach: 60, finish: { next() })
                }
                next()
            }
            spin(timeout: 1) { false }
            if fills { shelf.filler.setPace(.paused) }
            spin(timeout: 0.1) { false }
            firsts.append(seek(place + 0.35))
            for step in 2...6 { others.append(seek(place + 0.35 * Double(step))) }
            running = false
            shelf.filler.stop()
            spin(timeout: 1) { ScrubFiller.runningNow == 0 }
        }
        print("刚跳到新地方就往前滑 · \(name)：头一下 \(firsts.map { ms($0) }.joined(separator: " / ")) 毫秒，"
            + "后面每下平均 \(ms(others.reduce(0, +) / Double(others.count)))，最慢 \(ms(others.max() ?? 0))")
    }

    // 停在新地方：过多久前后各连着备好几秒。一次要一整段是 1.4 原来的做法，拿来对照
    for (name, whole) in [("一次要一整段（对照）", true), ("一次只要一小截", false)] {
        let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe, mode: .plain)
        let place = 34.6
        var running = true
        func next() {
            guard running else { return }
            _ = shelf.startNext(anchor: place, reach: 30, isPlaying: whole, finish: { next() })
        }
        let began = CACurrentMediaTime()
        next()
        var parts: [String] = []
        for mark in [0.5, 1, 2, 3, 5] {
            spin(timeout: max(began + mark - CACurrentMediaTime(), 0)) { false }
            let behind = shelf.index.ready(from: place, forward: false, limit: 60)
            let ahead = shelf.index.ready(from: place, forward: true, limit: 60)
            parts.append(String(format: "%.1f 秒后 前 %.1f / 后 %.1f", mark, behind, ahead))
        }
        running = false
        shelf.filler.stop()
        print("停在 \(place) 秒 · \(name)：" + parts.joined(separator: "，") + "；依次解了 "
            + shelf.spans.map { String(format: "%.1f～%.1f", $0.lowerBound, $0.upperBound) }.joined(separator: "、"))
        spin(timeout: 2) { ScrubFiller.runningNow == 0 }
    }

    // 中间有一小段早就备好的（播放时抄下来的）：也要一口气解完这一整截，不能停在那里、留下后面的又从头解
    do {
        let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe, mode: .plain)
        shelf.index.spacing = 1.0 / 15
        var finished = false
        shelf.filler.start(
            ScrubFiller.Job(range: 36...37, keep: 35...37, existing: shelf.index), urgent: true,
            began: { _ in }, deliver: { shelf.store($0) }, finish: { _ in finished = true }
        )
        spin(timeout: 20) { finished }
        let before = shelf.index.count
        finished = false
        _ = shelf.startNext(anchor: 33.5, reach: 30, finish: { finished = true })
        spin(timeout: 20) { finished }
        let span = shelf.spans.last ?? 0...0
        let holes = shelf.index.uncovered(in: span)
        let good = before > 0 && span.upperBound - span.lowerBound > 9 && holes.isEmpty
        if !good { problems += 1 }
        print("\(good ? "✔" : "✘") 中间早就备好 \(before) 张：接着备一段，解了 "
            + String(format: "%.1f～%.1f", span.lowerBound, span.upperBound) + "，一共 \(shelf.index.count) 张，还空着 \(holes.count) 处")
        shelf.filler.release()
    }

    // 叫停、让开要多久真正停下来
    let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: recipe)
    var stops: [Double] = []
    for _ in 0..<5 {
        shelf.index = ScrubFrameIndex()
        _ = shelf.startNext(anchor: anchor, reach: 60, finish: {})
        spin(timeout: 0.4) { false }
        let start = CACurrentMediaTime()
        shelf.filler.stop()
        spin(timeout: 10) { ScrubFiller.runningNow == 0 }
        stops.append(CACurrentMediaTime() - start)
    }
    print("叫停后多久退出：平均 \(ms(stops.reduce(0, +) / Double(stops.count))) 毫秒，最慢 \(ms(stops.max() ?? 0))；同时最多 \(ScrubFiller.peakRunning) 段在解")
}

// MARK: - 4. 清不清楚

/// 拿系统自带的照片当 1080p 画面，比两种存法哪个离原画近：1.3.7 的（长边 720、不压缩），和 1.4 的（长边 1280、压缩）。
/// 都放大回 1080p 再比，用信噪比（分贝）：越高越像原画。
func compareSharpness() {
    let folder = URL(fileURLWithPath: "/System/Library/Desktop Pictures")
    let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
        .filter { ["heic", "jpg", "jpeg", "png", "tiff"].contains($0.pathExtension.lowercased()) && !$0.path.contains("/.") }
        .sorted { $0.path < $1.path }
    let context = CIContext()
    let space = CGColorSpace(name: CGColorSpace.itur_709)!
    var transfer: VTPixelTransferSession?
    VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
    guard let transfer else { return }
    func buffer(_ width: Int, _ height: Int) -> CVPixelBuffer {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &created)
        return created!
    }
    func scaled(_ source: CVPixelBuffer, _ width: Int, _ height: Int) -> CVPixelBuffer {
        let target = buffer(width, height)
        CVBufferPropagateAttachments(source, target)
        VTPixelTransferSessionTransferImage(transfer, from: source, to: target)
        return target
    }
    /// 亮度的信噪比
    func quality(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(a, .readOnly)
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(a, .readOnly)
            CVPixelBufferUnlockBaseAddress(b, .readOnly)
        }
        let width = CVPixelBufferGetWidth(a), height = CVPixelBufferGetHeight(a)
        let pa = CVPixelBufferGetBaseAddressOfPlane(a, 0)!.assumingMemoryBound(to: UInt8.self)
        let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        let sa = CVPixelBufferGetBytesPerRowOfPlane(a, 0), sb = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        var sum = 0
        for y in 0..<height { for x in 0..<width {
            let d = Int(pa[y * sa + x]) - Int(pb[y * sb + x])
            sum += d * d
        } }
        let mean = max(Double(sum) / Double(width * height), 0.0001)
        return 10 * log10(255 * 255 / mean)
    }
    let packer = PicturePacker(recipe: PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, budget: 1), mode: .packed)
    let unpacker = PictureUnpacker()
    var old: [Double] = [], new: [Double] = [], bytes: [Int] = []
    // 每张照片切几块不同的地方，按 1080p 的样子摆好；同一块连着压几张，让编码器稳下来，和真的片子一样
    for url in files.prefix(12) {
        guard let photo = CIImage(contentsOf: url), photo.extent.width >= 1920, photo.extent.height >= 1080 else { continue }
        let scale = max(1920 / photo.extent.width, 1080 / photo.extent.height)
        for zoom in [scale, min(scale * 2, 1)] {
            let image = photo.transformed(by: CGAffineTransform(scaleX: zoom, y: zoom))
            let center = CGRect(x: image.extent.midX - 960, y: image.extent.midY - 540, width: 1920, height: 1080)
            let original = buffer(1920, 1080)
            CVBufferSetAttachment(original, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(original, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(original, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            context.render(image.transformed(by: CGAffineTransform(translationX: -center.minX, y: -center.minY)),
                           to: original, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080), colorSpace: space)
            let lock = NSLock()
            var result: ScrubPicture?
            for _ in 0..<6 {
                packer.pack(original) { picture in
                    lock.lock()
                    if let picture { result = picture }
                    lock.unlock()
                }
            }
            packer.finish()
            lock.lock()
            let packed = result
            lock.unlock()
            guard let packed, let opened = unpacker.unpack(packed) else { continue }
            old.append(quality(original, scaled(scaled(original, 720, 404), 1920, 1080)))
            new.append(quality(original, scaled(opened, 1920, 1080)))
            bytes.append(packed.byteCount)
        }
    }
    guard !old.isEmpty else { print("清不清楚：这台机器上没有照片可用（找到 \(files.count) 个文件）"); return }
    let better = zip(old, new).filter { $0.1 > $0.0 }.count
    func list(_ values: [Double]) -> String { values.map { String(format: "%.1f", $0) }.joined(separator: " ") }
    print("清不清楚（\(old.count) 个画面，越高越像原画）：1.3.7 平均 \(String(format: "%.1f", old.reduce(0, +) / Double(old.count)))，"
        + "1.4 平均 \(String(format: "%.1f", new.reduce(0, +) / Double(new.count)))；1.4 更像原画的有 \(better) 个，一张平均 \(bytes.reduce(0, +) / bytes.count / 1000) KB")
    print("    1.3.7：\(list(old))\n    1.4：  \(list(new))\n    大小（KB）：\(bytes.map { String($0 / 1000) }.joined(separator: " "))")
}

// MARK: - 主程序

let arguments = CommandLine.arguments
func argument(_ index: Int, _ fallback: String) -> String { arguments.count > index ? arguments[index] : fallback }

switch argument(1, "check") {
case "make":
    do { try makeSpeedFilm(URL(fileURLWithPath: argument(2, "speed.mp4")), seconds: 100) } catch {
        print("1080p 片子没生成出来：\(error)")
        exit(1)
    }
case "sharp":
    compareSharpness()
case "speed":
    print("==== 快不快、抢不抢（虚拟机上的数字，只用来前后对比）====")
    speedAndPlayback(URL(fileURLWithPath: argument(2, "speed.mp4")))
default:
    let films = URL(fileURLWithPath: argument(2, "tools/scrub-lab/films"))
    let part = Int(argument(3, "0")) ?? 0, parts = Int(argument(4, "1")) ?? 1
    let urls = ((try? FileManager.default.contentsOfDirectory(at: films, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "mp4" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    for (n, url) in urls.enumerated() where n % parts == part { autoreleasepool { checkFilm(url) } }
    if urls.isEmpty { problems += 1; print("✘ 没找到片子") }
    print(problems == 0 ? "第 \(part) 份：画面和时间全部对得上" : "第 \(part) 份：有 \(problems) 段片子不对")
    exit(problems == 0 ? 0 : 1)
}
