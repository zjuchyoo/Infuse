// 底层试验（1.4）：在云端 Mac 上直接编译 App 里备画面的那几个文件（ScrubShelf、ScrubFiller、ScrubPicture、ScrubViewer），拿真的系统解码器来测。
// 不编整个 App、不开模拟器，几分钟出结果。改了那几个文件、或者 Core 里备画面的规则就会自动跑（.github/workflows/scrub-lab.yml）。
//
//   swiftc -O -swift-version 5 -o lab tools/scrub-lab/main.swift App/Player/{ScrubShelf,ScrubFiller,ScrubPicture,ScrubViewer,BoostRenderer}.swift Core/Sources/InfuseCore/*.swift
//   ./lab check tools/scrub-lab/films 0 3     对不对：每种结构的片子，备好的每张画面是不是那个时间该有的那一帧、有没有花、
//                                            和播放器停下来的是不是同一帧、调亮以后颜色一不一样（分成 3 份跑，这是第 0 份）
//   ./lab sharp                              清不清楚：拿照片当画面，和 1.3.7 的存法比，哪个更像原画
//   ./lab make speed.mp4                     生成 1080p、10 秒一个关键帧的片子
//   ./lab make small.mp4                     生成 320×180、24 帧、5 秒一个关键帧、长 5 分钟的片子：这台机器备它，和手机备 1080p 差不多快
//                                            （640×360 的一张要 8～16 毫秒，播放中两秒多就判成追不上、停了，量不到赶的过程）
//   ./lab speed speed.mp4                    快不快：备一张要多久、一张多大、滑动时每秒能换几张
//   ./lab play speed.mp4 small.mp4           抢不抢：到了新地方赶着备画面时，播放掉不掉帧，播放器跳转慢不慢；多久备好
//   ./lab long small.mp4 840                 只比播放：不备 / 1.4 那样 / 1.5 轮流放 840 秒，看谁少放了画面
//
// check、play 有错就以失败退出；speed、play 里的快慢是云端虚拟机上的数字，只用来前后对比，不代表真机。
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

// MARK: - App 里真正在用的那一份

protocol PictureSource {
    /// 手指在 `time`、每秒走 `velocity` 秒片子：先解开哪几张
    func wishes(at time: Double, velocity: Double) -> [ScrubViewer.Wish]
    /// 手指在 `time` 该显示哪一张（它的时间）
    func shown(at time: Double) -> Double?
}

extension ScrubShelf: PictureSource {
    func shown(at time: Double) -> Double? { prepared(at: time)?.time }
}

/// 和 App 里一样打开一个片子，停在 `position`，马上开始备。
///
/// 这台虚拟机没有编码芯片，按 App 的规则（.automatic）会改存没压缩的小图，所以平时专门测压缩的。
func openShelf(
    _ asset: AVAsset, _ track: AVAssetTrack, duration: Double, keyFrameInterval: Double,
    recipe: PicturePacker.Recipe, mode: PicturePacker.Mode = .packed, at position: Double, start: Bool = true
) -> ScrubShelf {
    let shelf = ScrubShelf(packer: PicturePacker(recipe: recipe, mode: mode))
    shelf.setDuration(duration)
    if track.nominalFrameRate > 1 { shelf.setFrameDuration(1 / Double(track.nominalFrameRate)) }
    shelf.setKeyFrameInterval(keyFrameInterval)
    shelf.moved(to: position)
    shelf.attach(ScrubFiller(asset: asset, track: track, packer: shelf.packer))
    shelf.isOpen = start
    shelf.plan()
    return shelf
}

/// 等它把该备的都备好。
@discardableResult
func fill(_ shelf: ScrubShelf, timeout: Double = 60) -> Bool {
    spin(timeout: 5) { shelf.planner.overview.knowsKeyFrames }
    spin(timeout: timeout) { shelf.isIdle }
    return shelf.isIdle
}

func close(_ shelf: ScrubShelf) {
    shelf.isOpen = false
    shelf.plan()
    spin(timeout: 5) { shelf.isIdle && ScrubFiller.runningNow == 0 }
    shelf.release()
}

let labRecipe = PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, nearby: 200 << 20, overview: 60 << 20)
/// 云端机器没有编码芯片，压一张大的要十几到三十毫秒，播放中备不过来、两秒多就自己停了，看不出抢不抢。
/// 压很小的只要两三毫秒，和手机压大的差不多快：量快慢、抢不抢时用它（界面测试的 -uiTestingSmallPictures 也是这样）。
let quickRecipe = PicturePacker.Recipe(longEdge: 320, bytesPerPicture: 8_000, nearby: 44 << 20, overview: 16 << 20)

// MARK: - 只要 ScrubFiller：量它自己的快慢时用，快慢由试验定，一段一段往两边备

final class LabShelf: PictureSource {
    let filler: ScrubFiller
    let duration: Double
    let keyFrameInterval: Double
    var index = ScrubFrameIndex()
    var pictures: [Int: ScrubPicture] = [:]
    var attempted: [ClosedRange<Double>] = []
    var jobs = 0
    var peakMemory = 0
    /// 每一段实际从哪解到哪、量到的快慢
    var spans: [ClosedRange<Double>] = []
    var costs: [Double] = []
    private var nextID = 0

    init(asset: AVAsset, track: AVAssetTrack, duration: Double, keyFrameInterval: Double, recipe: PicturePacker.Recipe, mode: PicturePacker.Mode = .packed) {
        filler = ScrubFiller(asset: asset, track: track, packer: PicturePacker(recipe: recipe, mode: mode))
        self.duration = duration
        self.keyFrameInterval = keyFrameInterval
        if track.nominalFrameRate > 1 { index.frameDuration = 1 / Double(track.nominalFrameRate) }
    }

    func wishes(at time: Double, velocity: Double) -> [ScrubViewer.Wish] {
        var seen = Set<Int>()
        return ScrubLookAhead.times(target: time, velocity: velocity, spacing: max(index.spacing, index.frameDuration)).compactMap { time in
            guard let entry = index.picture(at: time), seen.insert(entry.id).inserted, let picture = pictures[entry.id] else { return nil }
            return ScrubViewer.Wish(id: entry.id, time: entry.time, picture: picture)
        }
    }

    func shown(at time: Double) -> Double? { index.picture(at: time)?.time }

    func store(_ batch: [TimedPicture]) {
        peakMemory = max(peakMemory, footprint())
        for item in batch where index.insert(time: item.time, id: nextID, bytes: item.picture.byteCount) {
            pictures[nextID] = item.picture
            nextID += 1
        }
    }

    /// 开始备下一段；没有要备的返回 false。
    func startNext(anchor: Double, reach: Double, isPlaying: Bool = false, finish: @escaping () -> Void) -> Bool {
        guard let range = ScrubPrefetch.nextRange(
            index: index, anchor: anchor, reach: reach,
            chunk: ScrubPrefetch.pieceLength(keyFrameInterval: keyFrameInterval, isPlaying: isPlaying),
            duration: duration, skipping: attempted
        ) else { return false }
        jobs += 1
        filler.start(
            .stretch(ScrubFiller.Stretch(range: range, keep: max(anchor - reach, 0)...(anchor + reach), existing: index)),
            urgent: true,
            began: { [weak self] in self?.spans.append($0) },
            deliver: { [weak self] in self?.store($0) },
            finish: { [weak self] ending, report in
                guard let self else { return }
                if let cost = report.cost { self.costs.append(cost) }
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
    let shelf = openShelf(asset, track, duration: duration, keyFrameInterval: 5, recipe: labRecipe, at: middle)
    var endings: [String] = []
    shelf.onJob = { job, ending in
        if let ending { endings.append("\(describe(job.errand))→\(ending)") }
    }
    let began = CACurrentMediaTime()
    let filled = fill(shelf)
    let seconds = CACurrentMediaTime() - began
    let index = shelf.planner.nearby

    var timesOf: [Int: [Double]] = [:] // 时间线开头是空的片子，第一帧会出现两次
    let start = track.segments.first { !$0.isEmpty }?.timeMapping.target.start.seconds ?? 0
    var expected = ScrubFrameIndex()
    expected.frameDuration = index.frameDuration
    for frame in truth {
        timesOf[frame.look.number, default: []].append(frame.time)
        if frame.time >= start - 0.001 { expected.insert(time: frame.time, id: frame.look.number) }
    }
    // 每张备好的画面：帧号对应的时间要和标准答案一样，画面不能花
    func verify(_ entries: [ScrubFrameIndex.Entry], in shelf: ScrubShelf) -> Verdict {
        let unpacker = PictureUnpacker()
        var verdict = Verdict()
        for entry in entries {
            guard let picture = shelf.picture(id: entry.id), let buffer = unpacker.unpack(picture),
                  let look = LabLook(buffer, width: width, height: height)
            else { continue }
            verdict.opened += 1
            verdict.numbers.append((entry.time, look.number))
            if let same = truth.first(where: { $0.look.number == look.number && abs($0.time - entry.time) < 0.002 }) {
                let difference = same.look.difference(look)
                verdict.worst = max(verdict.worst, difference)
                if difference > 6 { verdict.ugly += 1 }
            } else {
                verdict.wrong.append(String(format: "%.3f 秒是第 %ld 帧（应在 %@）", entry.time, look.number,
                                            timesOf[look.number].map { String(format: "%.3f", $0[0]) } ?? "没有"))
            }
        }
        return verdict
    }
    let verdict = verify(index.entries, in: shelf)
    // 标准答案里有、我们没备到的（60 帧的片子隔一帧存一张，按 Core 的规则数该有几张）
    let spacing = truth.count > 1 ? (truth.last!.time - truth.first!.time) / Double(truth.count - 1) : 0.04
    let expectedCount = expected.count
    let missing = truth.filter { $0.time >= start - 0.001 && index.nearest(to: $0.time) == nil }.count
    // 前后两张最多隔多久（稳稳的才匀）
    let widest = zip(index.entries, index.entries.dropFirst()).map { $1.time - $0.time }.max() ?? 0
    let whole = (truth.first?.time ?? 0)...(truth.last?.time ?? 0)
    let holes = index.uncovered(in: whole)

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
        guard let landed, let shown = index.picture(at: target),
              let ours = verdict.numbers.first(where: { $0.time == shown.time })
        else { continue }
        compared += 1
        if ours.number != landed.number, spacing >= 0.025 || abs(ours.number - landed.number) > 1 {
            mismatched.append(String(format: "%.3f 秒：播放器第 %ld 帧（%.3f），备好的第 %ld 帧（%.3f）", target, landed.number, landed.time, ours.number, ours.time))
        }
    }

    let bytes = index.count > 0 ? index.byteCount / index.count : 0
    let enough = index.count >= expectedCount * 99 / 100
    let good = filled && verdict.wrong.isEmpty && verdict.ugly == 0 && missing == 0 && mismatched.isEmpty && enough && verdict.opened == index.count
    if !good { problems += 1 }
    print("\(good ? "✔" : "✘") \(name)：\(truth.count) 帧，备了 \(index.count) 张（该有 \(expectedCount)），"
        + "时间不对 \(verdict.wrong.count)，花 \(verdict.ugly)（最多差 \(String(format: "%.1f", verdict.worst))），没盖到 \(missing)，"
        + "和播放器比 \(compared) 处、不同 \(mismatched.count)，相邻两张最多隔 \(ms(widest)) 毫秒，一张 \(bytes / 1000) KB，"
        + "\(endings.count) 趟、\(String(format: "%.1f", seconds)) 秒，时间线 \(segments)")
    for text in verdict.wrong.prefix(4) { print("    时间不对：" + text) }
    for text in mismatched.prefix(4) { print("    和播放器不同：" + text) }
    if !holes.isEmpty { print("    空档：" + holes.prefix(4).map { String(format: "%.2f～%.2f", $0.lowerBound, $0.upperBound) }.joined(separator: "、")) }
    if !good {
        if !filled { print("    一直没备完") }
        print("    每趟的结果：" + endings.prefix(20).joined(separator: " "))
        let have = Set(verdict.numbers.map(\.number))
        let lost = expected.entries.map(\.id).filter { !have.contains($0) }
        print("    漏掉 \(lost.count) 帧：" + lost.prefix(40).map(String.init).joined(separator: " "))
    }

    // 整部片子那套（1.5）：不给前后 60 秒留内存，就只剩它自己备：先是单独的关键帧，再是关键帧之间
    let recipe = PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, nearby: 0, overview: 60 << 20)
    let thin = openShelf(asset, track, duration: duration, keyFrameInterval: 5, recipe: recipe, at: middle)
    var tasks: [String] = []
    var failed = 0
    thin.onJob = { job, ending in
        if ending == nil { tasks.append(describe(job.errand)) }
        if ending == .failed { failed += 1 }
    }
    let thinDone = fill(thin)
    let set = thin.planner.overview.index
    let thinVerdict = verify(set.entries, in: thin)
    let keys = checkKeyFrames(asset, track, duration: duration)
    // 每个关键帧都要有；离得太近的只要一张
    let absent = keys.filter { key in !set.entries.contains { abs($0.time - key) < set.spacing * 0.75 + 0.001 } }
    // 片子里的每一帧，附近都要有一张：最多差四分之三个间隔再加一帧。这台机器太慢、不补密的除外
    let isTooSlow = (thin.planner.coarseCost ?? thin.planner.fineCost) >= ScrubOverview.slowest
    let farthest = truth.filter { $0.time >= start - 0.001 }.map { frame in
        guard let near = set.around(frame.time, duration: duration)?.entry else { return Double.infinity }
        return abs(near.time - frame.time)
    }.max() ?? 0
    let isDense = isTooSlow || farthest <= set.spacing * 0.75 + widest + 0.001
    let gaps = set.uncovered(in: whole)
    let thinGood = thinDone && thinVerdict.wrong.isEmpty && thinVerdict.ugly == 0 && thinVerdict.opened == set.count && absent.isEmpty && isDense && failed == 0
    if !thinGood { problems += 1 }
    print("    \(thinGood ? "✔" : "✘") 整部片子那套：关键帧 \(keys.count) 个、没备到 \(absent.count)，一共 \(set.count) 张、隔 \(ms(set.spacing)) 毫秒，"
        + "时间不对 \(thinVerdict.wrong.count)，花 \(thinVerdict.ugly)（最多差 \(String(format: "%.1f", thinVerdict.worst))），离得最远的一帧差 \(ms(farthest)) 毫秒\(isTooSlow ? "（这台机器太慢，没补密）" : "")，"
        + "空档 \(gaps.map { String(format: "%.2f～%.2f", $0.lowerBound, $0.upperBound) }.prefix(4).joined(separator: " "))，"
        + "\(tasks.count) 趟、没成 \(failed)，走一帧 \(ms(thin.planner.coarseCost ?? 0)) 毫秒")
    if !thinGood {
        for text in thinVerdict.wrong.prefix(4) { print("        时间不对：" + text) }
        print("        " + tasks.prefix(20).joined(separator: " ") + (thinDone ? "" : "，一直没备完"))
    }
    close(thin)

    if let nudges = shelf.filler?.nudges, nudges > 0 { print("    等画面等太久、催了 \(nudges) 次") }
    if !good {
        dumpSamples(asset, track, from: 0, count: 8)
        dumpSamples(asset, track, from: middle, count: 8)
        if !enough { huntMissing(asset, track) }
    }
    describeColors(video, item, index.entries.first.flatMap { shelf.picture(id: $0.id) })
    let turned = abs(track.preferredTransform.b) > 0.5
    compareBrightened(asset, player: player, item: item, shelf: shelf, at: [duration * 0.3, duration * 0.62],
                      turned: turned, isHDR: track.hasMediaCharacteristic(.containsHDRVideo))
    close(shelf)
}

/// 核对备好的画面的结果。
struct Verdict {
    var opened = 0
    var numbers: [(time: Double, number: Int)] = []
    var wrong: [String] = []
    var ugly = 0
    var worst = 0.0
}

func describe(_ errand: ScrubErrand) -> String {
    switch errand {
    case let .nearby(range, coarse): return String(format: "%@%.1f～%.1f", coarse ? "疏" : "", range.lowerBound, range.upperBound)
    case let .keyFrames(times): return "关键帧×\(times.count)"
    case let .between(range): return String(format: "补%.1f～%.1f", range.lowerBound, range.upperBound)
    }
}

/// 看目录找到的关键帧，和系统从半路读起时给的第一张，要是同一张；整部片子的关键帧，和从头读到尾数出来的一样。返回整部片子的关键帧。
func checkKeyFrames(_ asset: AVAsset, _ track: AVAssetTrack, duration: Double) -> [Double] {
    let finder = KeyFrameFinder(track: track)
    let listed = finder.all() ?? []
    var counted: [Double] = []
    if let reader = try? AVAssetReader(asset: asset) {
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        if reader.startReading() {
            while let sample = output.copyNextSampleBuffer() {
                guard CMSampleBufferGetNumSamples(sample) > 0, SampleTraits(sample).isKey else { continue }
                let time = CMSampleBufferGetOutputPresentationTimeStamp(sample).seconds
                if time >= -0.0005, time < duration { counted.append(time) }
            }
        }
    }
    counted.sort()
    let sameList = listed.count == counted.count && zip(listed, counted).allSatisfy { abs($0 - $1) < 0.0005 }
    if !sameList {
        problems += 1
        print("    ✘ 整部片子的关键帧：目录里 \(listed.count) 个（\(listed.prefix(5).map { String(format: "%.3f", $0) }.joined(separator: " "))…），"
            + "读出来 \(counted.count) 个（\(counted.prefix(5).map { String(format: "%.3f", $0) }.joined(separator: " "))…）")
    }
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
    print("    \(same == total ? "✔" : "－") 看目录找关键帧：\(same)/\(total) 处和系统一样" + (different.isEmpty ? "" : "；" + different.prefix(4).joined(separator: "，"))
        + "；整部片子 \(listed.count) 个" + (sameList ? "，和从头读到尾的一样" : ""))
    return listed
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
        let packer = PicturePacker(recipe: labRecipe, mode: .packed)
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
func describeColors(_ video: AVPlayerItemVideoOutput, _ item: AVPlayerItem, _ picture: ScrubPicture?) {
    func tags(_ buffer: CVPixelBuffer?) -> String {
        guard let buffer else { return "没拿到" }
        return [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey].map { key in
            (CVBufferCopyAttachment(buffer, key, nil) as? String).map { $0.replacingOccurrences(of: "ITU_R_", with: "") } ?? "无"
        }.joined(separator: "/")
    }
    let theirs = video.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil)
    let ours = picture.flatMap { PictureUnpacker().unpack($0) }
    let a = tags(theirs), b = tags(ours)
    print("    颜色标记（色域/曲线/矩阵）：播放器 \(a)，小图 \(b)" + (a == b ? "" : " ← 不一样"))
}

/// 亮度超过 100%：播放器调亮的画面，和拖动时用的小图调亮以后，颜色要一样。
func compareBrightened(_ asset: AVAsset, player: AVPlayer, item: AVPlayerItem, shelf: ScrubShelf, at times: [Double], turned: Bool, isHDR: Bool) {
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
/// `each`：每次刷新前做点什么。
func swipe(
    _ shelf: PictureSource, _ viewer: ScrubViewer, from start: Double, speed: Double, seconds: Double, each: (Double) -> Void = { _ in }
) -> (pictures: Int, longest: Double) {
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
        each(target)
        viewer.want(shelf.wishes(at: target, velocity: speed))
        if let time = shelf.shown(at: target), let better = viewer.best(near: time, shown: shown), better.time != shown {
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

// MARK: - 2、3 用的片子

struct SpeedFilm {
    var width = 1920, height = 1080, fps = 24, seconds = 100, keyFrames = 250, bitRate = 5_000_000
    static let large = SpeedFilm()
    static let small = SpeedFilm(width: 320, height: 180, fps: 24, seconds: 300, keyFrames: 120, bitRate: 500_000)
}

/// 有 B 帧，画面里有在动的花纹（像真的片子一样不好压），最上面画着帧号（见 LabLook）。
func makeSpeedFilm(_ url: URL, _ film: SpeedFilm) throws {
    try? FileManager.default.removeItem(at: url)
    let width = film.width, height = film.height
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: film.bitRate,
            AVVideoMaxKeyFrameIntervalKey: film.keyFrames,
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
    let block = width / 16
    for frame in 0..<(film.seconds * film.fps) {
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
        for bit in 0..<LabLook.bits {
            let isOn = frame >> (LabLook.bits - 1 - bit) & 1 == 1
            for y in block..<(block * 2) { memset(luma + y * stride + (2 + bit) * block, isOn ? 235 : 16, block) }
        }
        let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
        memset(chroma, Int32(100 + (frame / film.fps) % 50), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(film.fps))) else {
            throw writer.error ?? NSError(domain: "lab", code: 4)
        }
    }
    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    guard writer.status == .completed else { throw writer.error ?? NSError(domain: "lab", code: 5) }
}

/// 备好的每一张（两套都算），画面里的帧号和它的时间对不对得上。返回看了几张、错的。
func checkNumbers(_ shelf: ScrubShelf, fps: Double, width: Int, height: Int) -> (count: Int, wrong: [String]) {
    let unpacker = PictureUnpacker()
    var seen = Set<Int>()
    var wrong: [String] = []
    for entry in shelf.planner.nearby.entries + shelf.planner.overview.index.entries where seen.insert(entry.id).inserted {
        autoreleasepool {
            guard let picture = shelf.picture(id: entry.id), let buffer = unpacker.unpack(picture),
                  let look = LabLook(buffer, width: width, height: height)
            else { wrong.append(String(format: "%.3f 秒：解不开", entry.time)); return }
            let expected = Int((entry.time * fps).rounded()) & (1 << LabLook.bits - 1)
            if look.number != expected { wrong.append(String(format: "%.3f 秒是第 %ld 帧（该是 %ld）", entry.time, look.number, expected)) }
        }
    }
    return (seen.count, wrong)
}

/// 关键帧：整部片子的都找出来要多久；一张一张单独读要多久，和从半路打开 AVAssetReader 读到的是不是一模一样。
func measureKeyFrames(_ asset: AVAsset, _ track: AVAssetTrack) {
    func bytes(_ sample: CMSampleBuffer?) -> Data? {
        guard let sample, let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var data = Data(count: CMBlockBufferGetDataLength(block))
        let length = data.count
        let status = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        return status == noErr ? data : nil
    }
    let finder = KeyFrameFinder(track: track)
    var begin = CACurrentMediaTime()
    let keys = finder.all() ?? []
    let listing = CACurrentMediaTime() - begin
    let reader = KeyFrameReader(asset: asset, finder: finder)
    var singles: [Double] = [], openings: [Double] = []
    var same = 0, missed = 0
    for key in keys.prefix(40) {
        begin = CACurrentMediaTime()
        let single = reader.sample(at: key)
        singles.append(CACurrentMediaTime() - begin)
        if single == nil { missed += 1 }
        begin = CACurrentMediaTime()
        var other: CMSampleBuffer?
        if let assetReader = try? AVAssetReader(asset: asset) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            assetReader.add(output)
            assetReader.timeRange = CMTimeRange(start: CMTime(seconds: key + 0.001, preferredTimescale: 90_000), duration: CMTime(value: 1, timescale: 1000))
            assetReader.startReading()
            while let sample = output.copyNextSampleBuffer() {
                if CMSampleBufferGetNumSamples(sample) > 0 { other = sample; break }
            }
            assetReader.cancelReading()
        }
        openings.append(CACurrentMediaTime() - begin)
        if let one = bytes(single), one == bytes(other) { same += 1 }
    }
    func average(_ values: [Double]) -> String { ms(values.reduce(0, +) / Double(max(values.count, 1))) }
    if same != singles.count { problems += 1 }
    print("\(same == singles.count ? "✔" : "✘") 关键帧：整部片子 \(keys.count) 个，找出来用了 \(ms(listing)) 毫秒；单独读一个平均 \(average(singles)) 毫秒、最慢 \(ms(singles.max() ?? 0))"
        + "（每次重新打开要 \(average(openings))），读不到 \(missed) 个，和重新打开读到的一样的 \(same)/\(singles.count)")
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

// MARK: - 2. 快不快

func speed(_ url: URL) {
    let asset = AVURLAsset(url: url)
    guard let track = asset.tracks(withMediaType: .video).first else { problems += 1; print("✘ 片子打不开"); return }
    let duration = asset.duration.seconds
    let anchor = duration / 2
    let size = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.intValue ?? 0
    print(String(format: "片子：1920×1080、24 帧、%.0f 秒、每秒 %.1f 兆比特", duration, Double(size) * 8 / duration / 1e6))
    measureOpening(asset, track, duration: duration)
    measureKeyFrames(asset, track)

    let small = PicturePacker.Recipe(longEdge: 960, bytesPerPicture: 28_000, nearby: 92 << 20, overview: 28 << 20)
    for recipe in [labRecipe, small] {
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
        // 编码器给的大小慢慢调到原定的：头 48 张和后面的分开看
        let sizes = shelf.pictures.sorted { $0.key < $1.key }.map(\.value.byteCount)
        let first = sizes.prefix(48), rest = sizes.dropFirst(48)
        func average(_ values: some Collection<Int>) -> Int { values.isEmpty ? 0 : values.reduce(0, +) / values.count }
        let perSecond = Double(count) / max((shelf.index.entries.last?.time ?? 0) - (shelf.index.entries.first?.time ?? 0), 1)
        print("长边 \(recipe.longEdge)：备 \(count) 张用了 \(String(format: "%.1f", seconds)) 秒（每秒 \(Int(Double(count) / seconds)) 张），分 \(shelf.jobs) 段，催了 \(shelf.filler.nudges) 次，"
            + "走一帧 \(ms(shelf.costs.reduce(0, +) / Double(max(shelf.costs.count, 1)))) 毫秒，压一张等 \(ms(shelf.filler.packer.measuredCost ?? 0)) 毫秒，"
            + "原定一张 \(recipe.bytesPerPicture / 1000) KB，头 48 张 \(average(first) / 1000) KB，后面 \(average(rest) / 1000) KB，前后各 60 秒约 \(Int(Double(average(rest)) * perSecond * 120) >> 20) MB；"
            + "解开一张：平均 \(ms(costs.reduce(0, +) / Double(max(costs.count, 1)))) 毫秒，95% 在 \(ms(costs.isEmpty ? 0 : costs[costs.count * 95 / 100])) 毫秒内，最慢 \(ms(costs.last ?? 0))")
        guard recipe.longEdge == 1280 else { continue }
        // 亮度 200%：解开以后还要调亮
        let renderer = BoostRenderer()
        var isReady = false
        renderer.setStrength(1) { isReady = true }
        spin(timeout: 5) { isReady }
        // 滑动：每秒走 12、24 秒视频，旁边没有备 / 慢慢备 / 赶着备 / 全速备；最后一种是亮度 200%
        for (name, pace, tint) in [
            ("旁边没在备", ScrubFillPace?.none, BoostRenderer?.none),
            ("旁边慢慢备", .gentle(hurry: false), nil),
            ("旁边赶着备", .gentle(hurry: true), nil),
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
        let recipe = PicturePacker.Recipe(longEdge: 1280, bytesPerPicture: 48_000, nearby: 120 << 20, overview: 40 << 20)
        let began = CACurrentMediaTime()
        let shelf = openShelf(asset, track, duration: duration, keyFrameInterval: 10.4, recipe: recipe, mode: .automatic, at: anchor)
        let done = fill(shelf, timeout: 60)
        let seconds = CACurrentMediaTime() - began
        let nearby = shelf.planner.nearby, overview = shelf.planner.overview.index
        func plain(_ index: ScrubFrameIndex) -> Int {
            index.entries.filter { if case .plain? = shelf.picture(id: $0.id) { return true } else { return false } }.count
        }
        let ready = shelf.planner.ready(around: anchor)
        let numbers = checkNumbers(shelf, fps: 24, width: 1920, height: 1080)
        let good = done && numbers.wrong.isEmpty && shelf.byteCount <= 162 << 20
        if !good { problems += 1 }
        print("\(good ? "✔" : "✘") 自动改存没压缩的：压一张等 \(ms(shelf.packer.measuredCost ?? 0)) 毫秒，\(shelf.packer.usesPlainPictures ? "改了" : "没改")；"
            + "\(done ? "备完" : "没备完") 用了 \(String(format: "%.1f", seconds)) 秒，前后 60 秒那套 \(nearby.count) 张（没压缩的 \(plain(nearby))），"
            + "整部片子那套 \(overview.count) 张（没压缩的 \(plain(overview))），前后各备好 \(Int(ready.behind)) / \(Int(ready.ahead)) 秒，占 \(shelf.byteCount >> 20) MB；"
            + "核对 \(numbers.count) 张，错 \(numbers.wrong.count)" + (numbers.wrong.isEmpty ? "" : "：" + numbers.wrong.prefix(4).joined(separator: "，")))
        close(shelf)
    }

    // 中间有一小段早就备好的（播放时抄下来的）：也要一口气解完这一整截，不能停在那里、留下后面的又从头解
    do {
        let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: labRecipe, mode: .plain)
        shelf.index.spacing = 1.0 / 15
        var finished = false
        shelf.filler.start(
            .stretch(ScrubFiller.Stretch(range: 36...37, keep: 35...37, existing: shelf.index)), urgent: true,
            began: { _ in }, deliver: { shelf.store($0) }, finish: { _, _ in finished = true }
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

    // 叫停要多久真正停下来
    let shelf = LabShelf(asset: asset, track: track, duration: duration, keyFrameInterval: 10.4, recipe: labRecipe)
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

// MARK: - 3. 抢不抢：和 App 里一样边播边备

/// 播放器和备好的画面一起开着，按 App 里的顺序（ScrubDriver、ScrubFrameCache）告诉 ScrubShelf 发生了什么。
final class Room {
    let asset: AVURLAsset, track: AVAssetTrack, duration: Double, fps: Double, width: Int, height: Int
    let item: AVPlayerItem, player: AVPlayer
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
    ])
    var shelf: ScrubShelf?

    init?(_ url: URL) {
        asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { return nil }
        self.track = track
        duration = asset.duration.seconds
        fps = Double(track.nominalFrameRate.rounded())
        width = Int(track.naturalSize.width)
        height = Int(track.naturalSize.height)
        item = AVPlayerItem(asset: asset)
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        spin(timeout: 15) { [item] in item.status != .unknown }
    }

    func open(at position: Double, keyFrameInterval: Double) -> ScrubShelf {
        let shelf = openShelf(asset, track, duration: duration, keyFrameInterval: keyFrameInterval, recipe: quickRecipe, at: position)
        self.shelf = shelf
        return shelf
    }

    func closeShelf() {
        if let shelf { close(shelf) }
        shelf = nil
    }

    /// 播放器精确跳一次，返回用了多久。`yields`：后台要不要让开（App 里总是让开，不让开是对照）。
    func seek(_ time: Double, yields: Bool = true) -> Double {
        if yields { shelf?.seekStarted(exact: true) }
        var done = false
        let start = CACurrentMediaTime()
        player.seek(to: CMTime(seconds: time, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in done = true }
        spin(timeout: 20) { done }
        let cost = CACurrentMediaTime() - start
        shelf?.moved(to: time)
        if yields { shelf?.seekEnded() }
        return cost
    }

    /// 后台从 `began` 起做了哪些事：几时开始、备哪里、用了多久、结果、存下几张；每种力气各用了多久。
    final class Diary {
        private let shelf: ScrubShelf
        private let began = CACurrentMediaTime()
        private var lines: [String] = []
        private var startedAt = 0.0
        private var had = 0
        private var paces: [String: Double] = [:]
        private var last = CACurrentMediaTime()

        private var pictures: Int { shelf.planner.nearby.count + shelf.planner.overview.index.count }

        init(_ shelf: ScrubShelf) {
            self.shelf = shelf
            startedAt = began
            had = shelf.planner.nearby.count + shelf.planner.overview.index.count
            shelf.onJob = { [weak self] job, ending in
                guard let self else { return }
                let now = CACurrentMediaTime()
                guard let ending else {
                    self.startedAt = now
                    self.had = self.pictures
                    return
                }
                var result = ""
                switch ending {
                case .done: break
                case .stopped: result = "被叫停"
                case .tooSlow: result = "追不上"
                case .failed: result = "没成"
                }
                self.lines.append(String(format: "%.2f+%.2f %@ %@%d张", self.startedAt - self.began, now - self.startedAt, describe(job.errand), result, self.pictures - self.had))
            }
        }

        /// 现在在做什么、用多大力气；顺便记下各用了多久。
        @discardableResult
        func look() -> String {
            let now = CACurrentMediaTime()
            let name: String
            switch shelf.planner.currentPace(at: now) {
            case nil: name = "没活"
            case .paused?: name = shelf.planner.fallsBehind(at: now) ? "停（跟不上）" : "让开"
            case .full?: name = "全速"
            case .gentle(let hurry)?, .alongside(let hurry)?: name = hurry ? "赶" : "慢"
            }
            paces[name, default: 0] += now - last
            last = now
            return name + (shelf.planner.job.map { "·" + describe($0.errand) } ?? "")
        }

        var text: String {
            "    力气：" + paces.sorted { $0.value > $1.value }.map { String(format: "%@ %.1f 秒", $0.key, $0.value) }.joined(separator: "、")
                + "\n    经过：" + lines.prefix(60).joined(separator: "；") + (shelf.planner.job.map { "；手上 " + describe($0.errand) } ?? "")
        }
    }

    struct Playback {
        var frames = 0
        var expected = 0
        /// 换得晚的几次：第几秒、隔了多久、当时后台在做什么
        var lateMoments: [String] = []
        /// 隔了一帧半以上才换下一张的次数、最长一次
        var late = 0
        var longest = 0.0
        /// 开始播以后多久，前后各连着备好这么多秒
        var readyAt: [Int: Double] = [:]
        var rates: [Double] = []
    }

    /// 播 `seconds` 秒，数播放器真正换了几张画面、最长多久没换。
    func play(seconds: Double, diary: Diary? = nil) -> Playback {
        var result = Playback()
        var doing = ""
        shelf?.playerChanged(isPlaying: false, isBuffering: true)
        player.play()
        spin(timeout: 5) { [player] in player.timeControlStatus == .playing }
        shelf?.playerChanged(isPlaying: true, isBuffering: false)
        let videoTrack = item.tracks.first { $0.assetTrack?.mediaType == .video }
        let began = CACurrentMediaTime()
        let from = player.currentTime().seconds
        var times = Set<Int>()
        var last = began, told = began, asked = began
        while CACurrentMediaTime() - began < seconds {
            let now = CACurrentMediaTime()
            let itemTime = output.itemTime(forHostTime: now)
            if output.hasNewPixelBuffer(forItemTime: itemTime) {
                var display = CMTime.invalid
                if output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &display) != nil, display.isValid,
                   times.insert(Int((display.seconds * fps).rounded())).inserted {
                    if times.count > 1 {
                        result.longest = max(result.longest, now - last)
                        if now - last > 1.5 / fps + 0.002 {
                            result.late += 1
                            result.lateMoments.append(String(format: "%.1f 秒隔 %.0f 毫秒%@", now - began, (now - last) * 1000, doing.isEmpty ? "" : "（\(doing)）"))
                        }
                    }
                    last = now
                }
            }
            if now - told >= 1.0 / 30 {
                told = now
                shelf?.played(to: player.currentTime().seconds)
                if let shelf {
                    let ready = shelf.planner.ready(around: player.currentTime().seconds)
                    for goal in [15, 30, 45] where result.readyAt[goal] == nil && min(ready.behind, ready.ahead) >= Double(goal) - 1 {
                        result.readyAt[goal] = now - began
                    }
                }
                if let diary { doing = diary.look() }
            }
            if now - asked >= 0.5 {
                asked = now
                let rate = Double(videoTrack?.currentVideoFrameRate ?? 0)
                result.rates.append(rate)
                shelf?.playbackSeen(rate: rate, nominal: fps)
            }
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
        }
        result.frames = times.count
        result.expected = Int((player.currentTime().seconds - from) * fps)
        player.pause()
        shelf?.playerChanged(isPlaying: false, isBuffering: false)
        return result
    }
}

/// 播放时后台怎么备。
enum FillWay: String, CaseIterable {
    case none = "不备画面", gentle = "慢慢备（1.4 那样）", real = "1.5 的规矩"
    /// 只是对照，App 播放中不会这样
    case full = "全速备（对照）"
}

struct FillRun {
    var playback: Room.Playback
    /// 1.5 的规矩：备好的画面；慢慢备、全速备：备的那一份
    var shelf: ScrubShelf?
    var other: LabShelf?
    var diary: Room.Diary?
}

/// 跳到 `place` 接着播 `seconds` 秒，同时按 `way` 备画面。看完结果要 `endRun`。
func playOnce(_ room: Room, _ way: FillWay, at place: Double, keyFrameInterval: Double, seconds: Double) -> FillRun {
    _ = room.seek(3)
    var other: LabShelf?
    var running = true
    if way == .real {
        _ = room.open(at: 3, keyFrameInterval: keyFrameInterval)
        spin(timeout: 1) { false }
    } else if way != .none {
        let shelf = LabShelf(asset: room.asset, track: room.track, duration: room.duration, keyFrameInterval: keyFrameInterval, recipe: quickRecipe)
        shelf.filler.setPace(way == .full ? .full : .alongside(hurry: false))
        other = shelf
    }
    _ = room.seek(place)
    func next() {
        guard running, let other else { return }
        _ = other.startNext(anchor: room.player.currentTime().seconds, reach: 60, isPlaying: true, finish: { next() })
    }
    next()
    let diary = room.shelf.map { Room.Diary($0) }
    let playback = room.play(seconds: seconds, diary: diary)
    running = false
    other?.filler.stop()
    return FillRun(playback: playback, shelf: room.shelf, other: other, diary: diary)
}

func endRun(_ run: FillRun, _ room: Room) {
    room.closeShelf()
    spin(timeout: 3) { ScrubFiller.runningNow == 0 }
    run.other?.filler.release()
}

/// 只比一件事：边放边备会不会少放画面。三种办法轮流放，每轮换个先后，放到时间用完为止。
/// 云端机器自己也会卡一下，一两轮看不出来，要很多轮加起来比。
func playManyTimes(_ url: URL, keyFrameInterval: Double, seconds: Double, limit: Double) {
    guard let room = Room(url) else { problems += 1; print("✘ 片子打不开"); return }
    print("---- \(room.width)×\(room.height)、\(Int(room.fps)) 帧，每次播 \(Int(seconds)) 秒 ----")
    let ways: [FillWay] = [.none, .gentle, .real]
    let end = CACurrentMediaTime() + limit
    var round = 0
    while CACurrentMediaTime() + Double(ways.count) * (seconds + 3) < end {
        round += 1
        for turn in ways.indices {
            autoreleasepool {
                let way = ways[(turn + round) % ways.count]
                let run = playOnce(room, way, at: room.duration * 0.55, keyFrameInterval: keyFrameInterval, seconds: seconds)
                let result = run.playback
                let pictures = run.shelf.map { $0.planner.nearby.count + $0.planner.overview.index.count } ?? run.other?.index.count ?? 0
                let cost = run.shelf?.decodingCost ?? run.other.map { $0.costs.reduce(0, +) / Double(max($0.costs.count, 1)) } ?? 0
                print("第 \(round) 轮 · \(way.rawValue)：换了 \(result.frames) 张（该有 \(result.expected)），换得晚 \(result.late) 次，最长 \(ms(result.longest)) 毫秒没换，"
                    + "备好 \(pictures) 张，走一帧 \(ms(cost)) 毫秒\(run.shelf.map { $0.planner.isCautious(at: CACurrentMediaTime()) } == true ? "，掉帧、放慢了" : "")"
                    + (result.lateMoments.isEmpty ? "" : "；换得晚的：" + result.lateMoments.prefix(12).joined(separator: "；")))
                endRun(run, room)
            }
        }
    }
    print("放了 \(round) 轮")
}

/// `seconds`、`rounds`：每次播多久、「不备」和「1.5 的规矩」轮流播几遍。
func playAndFill(_ url: URL, keyFrameInterval: Double, seconds: Double, rounds: Int, patience: Double) {
    guard let room = Room(url) else { problems += 1; print("✘ 片子打不开"); return }
    let name = "\(room.width)×\(room.height)、\(Int(room.fps)) 帧、\(Int(room.duration)) 秒"
    print("---- \(name) ----")
    let place = room.duration * 0.55
    func timeline(_ times: [Int: Double]) -> String {
        [15, 30, 45].map { goal in "±\(goal) 秒 " + (times[goal].map { String(format: "%.1f", $0) } ?? "没到") }.joined(separator: "、")
    }
    /// 核对备好的每一张
    func numbers(_ shelf: ScrubShelf) -> String {
        let result = checkNumbers(shelf, fps: room.fps, width: room.width, height: room.height)
        if !result.wrong.isEmpty || result.count == 0 { problems += 1 }
        return result.wrong.isEmpty && result.count > 0 ? "核对 \(result.count) 张都对" : "✘ 核对 \(result.count) 张，错 \(result.wrong.count)：\(result.wrong.prefix(4).joined(separator: "，"))"
    }

    // 1. 播放：跳到新地方接着播。不备 / 1.5 的规矩轮流来几遍；慢慢备（1.4 那样）、全速（只是对照，App 播放中不会这样）各一遍
    var sums: [FillWay: (frames: Int, expected: Int, late: Int, longest: Double)] = [:]
    for round in 1...rounds {
        for way in FillWay.allCases {
            if round > 1, way == .gentle || way == .full { continue }
            let run = playOnce(room, way, at: place, keyFrameInterval: keyFrameInterval, seconds: seconds)
            let result = run.playback
            let sum = sums[way] ?? (0, 0, 0, 0)
            sums[way] = (sum.frames + result.frames, sum.expected + result.expected, sum.late + result.late, max(sum.longest, result.longest))
            var tail = ""
            if let shelf = run.shelf {
                let ready = shelf.planner.ready(around: room.player.currentTime().seconds)
                tail = "；多久备好（秒）：\(timeline(result.readyAt))，播完时前 \(Int(ready.behind)) / 后 \(Int(ready.ahead))，整部片子 \(shelf.planner.overview.index.count) 张，"
                    + "走一帧 \(ms(shelf.decodingCost ?? 0)) 毫秒、可跳过 \(Int(shelf.planner.skippable * 100))%\(shelf.planner.isCautious(at: CACurrentMediaTime()) ? "，掉帧、放慢了" : "")，" + numbers(shelf)
            } else if let other = run.other {
                let position = room.player.currentTime().seconds
                tail = "；播完时前 \(Int(other.index.ready(from: position, forward: false, limit: 60))) / 后 \(Int(other.index.ready(from: position, forward: true, limit: 60)))，"
                    + "\(other.jobs) 趟、存下 \(other.index.count) 张，走一帧 \(ms(other.costs.reduce(0, +) / Double(max(other.costs.count, 1)))) 毫秒"
            }
            print("播放 · \(way.rawValue)：换了 \(result.frames) 张（该有 \(result.expected)），换得晚 \(result.late) 次，最长 \(ms(result.longest)) 毫秒没换"
                + "，系统说每秒 \(result.rates.map { String(format: "%.0f", $0) }.joined(separator: " ")) 张" + tail)
            if !result.lateMoments.isEmpty { print("    换得晚的：" + result.lateMoments.prefix(8).joined(separator: "；")) }
            if let diary = run.diary { print(diary.text) }
            endRun(run, room)
        }
    }
    for way in [FillWay.none, .real] {
        if let sum = sums[way] {
            print("播放合计 · \(way.rawValue)：换了 \(sum.frames) 张（该有 \(sum.expected)），换得晚 \(sum.late) 次，最长 \(ms(sum.longest)) 毫秒")
        }
    }

    // 2. 播放器精确跳转：旁边没有备 / 正在备、按 App 的规矩让开 / 不让开（对照）
    for (name, fills, yields) in [("旁边没有备画面", false, false), ("正在备、跳之前让开", true, true), ("正在备、不让开（对照）", true, false)] {
        if fills {
            _ = room.open(at: place, keyFrameInterval: keyFrameInterval)
            spin(timeout: 0.6) { false }
        }
        var costs: [Double] = []
        for step in 0..<6 {
            costs.append(room.seek(room.duration * (0.12 + Double(step) * 0.077), yields: yields))
            if fills { spin(timeout: 0.25) { false } }
        }
        print("播放器精确跳一次 · \(name)：平均 \(ms(costs.reduce(0, +) / Double(costs.count))) 毫秒，最慢 \(ms(costs.max() ?? 0))")
        room.closeShelf()
    }

    // 3. 暂停着跳到新地方：多久备好；停 1 秒、3 秒以后来回滑，每秒换几张、最长多久没换
    do {
        let shelf = room.open(at: 3, keyFrameInterval: keyFrameInterval)
        spin(timeout: 0.5) { false }
        _ = room.seek(place)
        let began = CACurrentMediaTime()
        let viewer = ScrubViewer()
        var parts: [String] = []
        func stroke(_ speed: Double) {
            let start = shelf.planner.anchor
            shelf.fingerDown()
            viewer.want(shelf.wishes(at: start, velocity: 0))
            shelf.scrubbingBegan(at: start, source: .swipe)
            let result = swipe(shelf, viewer, from: start, speed: speed, seconds: 1) { shelf.fingerMoved(to: $0, speed: speed) }
            shelf.scrubbingEnded(at: start + speed)
            parts.append(String(format: "%.1f 秒时每秒走 %.0f 秒→每秒换 %d 张、最长 %@ 毫秒", CACurrentMediaTime() - began - 1, speed, result.pictures, ms(result.longest)))
        }
        spin(timeout: 1) { false }
        for speed in [20.0, -20] { stroke(speed) }
        spin(timeout: 1) { false }
        for speed in [30.0, -30] { stroke(speed) }
        print("暂停着跳到新地方就滑：" + parts.joined(separator: "，"))
        room.closeShelf()

        let still = room.open(at: 3, keyFrameInterval: keyFrameInterval)
        spin(timeout: 0.5) { false }
        _ = room.seek(place)
        let diary = Room.Diary(still)
        let from = CACurrentMediaTime()
        var readyAt: [Int: Double] = [:]
        var keysAt: Double?, allAt: Double?
        spin(timeout: patience) {
            let ready = still.planner.ready(around: place)
            for goal in [15, 30, 45] where readyAt[goal] == nil && min(ready.behind, ready.ahead) >= Double(goal) - 1 {
                readyAt[goal] = CACurrentMediaTime() - from
            }
            diary.look()
            if keysAt == nil, still.planner.overview.hasEveryKeyFrame { keysAt = CACurrentMediaTime() - from }
            if still.isIdle { allAt = CACurrentMediaTime() - from }
            return allAt != nil
        }
        let overview = still.planner.overview.index
        print("暂停着停在新地方，多久备好（秒）：\(timeline(readyAt))，整部片子的关键帧 \(keysAt.map { String(format: "%.1f", $0) } ?? "没到")，全部 \(allAt.map { String(format: "%.1f", $0) } ?? "\(Int(patience)) 秒还没完")；"
            + "整部片子 \(overview.count) 张、隔 \(String(format: "%.2f", overview.spacing)) 秒，占 \(still.byteCount >> 20) MB，" + numbers(still))
        print(diary.text)
        room.closeShelf()
    }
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
    let packer = PicturePacker(recipe: labRecipe, mode: .packed)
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
    let file = URL(fileURLWithPath: argument(2, "speed.mp4"))
    do { try makeSpeedFilm(file, file.lastPathComponent.hasPrefix("small") ? .small : .large) } catch {
        print("片子没生成出来：\(error)")
        exit(1)
    }
case "sharp":
    compareSharpness()
case "speed":
    print("==== 快不快（虚拟机上的数字，只用来前后对比）====")
    speed(URL(fileURLWithPath: argument(2, "speed.mp4")))
    exit(problems == 0 ? 0 : 1)
case "play":
    print("==== 抢不抢（虚拟机上的数字，只用来前后对比）====")
    // 大片子这台机器备不过来：只看追不上时会不会自己停、不耽误播放
    playAndFill(URL(fileURLWithPath: argument(2, "speed.mp4")), keyFrameInterval: 10.4, seconds: 6, rounds: 2, patience: 20)
    playAndFill(URL(fileURLWithPath: argument(3, "small.mp4")), keyFrameInterval: 5, seconds: 12, rounds: 3, patience: 40)
    exit(problems == 0 ? 0 : 1)
case "long":
    print("==== 边放边备会不会少放画面（很多轮加起来比）====")
    playManyTimes(URL(fileURLWithPath: argument(2, "small.mp4")), keyFrameInterval: 5, seconds: 12, limit: Double(argument(3, "840")) ?? 840)
    exit(problems == 0 ? 0 : 1)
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
