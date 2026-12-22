import Foundation

// 左右滑、拖进度条用的「提前备好的画面」。1.2.1 起只备往回的二十多秒；1.4 起当前位置前后各 60 秒都备。
//
// 为什么要它：AVPlayer 每次精确跳转都要从前一个关键帧解起，下载的片子 10 秒才一个关键帧，每秒只能换几张到十几张画面。
// 做法：在后台把当前位置前后各 60 秒解出来，缩小、压缩后存在内存里（播放时画出来的也顺手存）；
// 手指动的时候只负责换图，不让播放器跳；手停下或松手时再让播放器精确跳过去，跳好后换回原画。
//
// 这里只有纯逻辑（哪些时间有画面、下一段先备哪里、内存满了扔哪些、什么时候要让一让），
// 画面本身在 App 的 ScrubFrameCache，解码、压缩在 ScrubFiller / ScrubPicture。

/// 备好的画面的目录：每张画面的时间、编号、占多少内存，按时间排好。
struct ScrubFrameIndex {
    struct Entry: Equatable {
        let time: Double
        let id: Int
        let bytes: Int
    }

    /// 相邻两张画面之间最少隔多久（秒）：每秒最多 30 张。常见的 24、25、30 帧的片子等于每一帧都有，60 帧的隔一帧存一张。
    static let defaultSpacing = 1.0 / 30
    /// 比这短的空档不算没备好（秒）。
    static let minimumGap = 0.05

    private(set) var entries: [Entry] = []
    /// 一共占多少内存（字节）。
    private(set) var byteCount = 0

    var spacing = ScrubFrameIndex.defaultSpacing
    /// 视频一帧的时长（秒）。帧率很低的视频，两张画面本来就隔得远，不能当成没备好。
    var frameDuration = 1.0 / 30

    /// 手指下的位置离最近的一张画面超过这么远（秒），就当作这里没备好。
    var maxGap: Double { max(0.25, frameDuration * 2.5) }

    var count: Int { entries.count }
    var isEmpty: Bool { entries.isEmpty }

    /// 第一个时间 ≥ `time` 的位置。
    private func lowerBound(_ time: Double) -> Int {
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].time < time {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    /// 这个时间的画面值不值得存：离已有的画面太近（不到间隔的 3/4）就不存。
    func wants(_ time: Double) -> Bool {
        guard time.isFinite, time >= 0 else { return false }
        let limit = spacing * 0.75
        let index = lowerBound(time)
        if index < entries.count, entries[index].time - time < limit { return false }
        if index > 0, time - entries[index - 1].time < limit { return false }
        return true
    }

    /// 存进目录；离已有画面太近时不存，返回 false（App 就把这张画面扔掉）。
    @discardableResult
    mutating func insert(time: Double, id: Int, bytes: Int = 0) -> Bool {
        guard wants(time) else { return false }
        entries.insert(Entry(time: time, id: id, bytes: bytes), at: lowerBound(time))
        byteCount += bytes
        return true
    }

    /// 离 `time` 最近、而且不超过 `maxGap` 的画面。
    func nearest(to time: Double) -> Entry? {
        guard !entries.isEmpty, time.isFinite else { return nil }
        let index = lowerBound(time)
        var best: Entry?
        for candidate in [index - 1, index] where candidate >= 0 && candidate < entries.count {
            let entry = entries[candidate]
            if best == nil || abs(entry.time - time) < abs(best!.time - time) {
                best = entry
            }
        }
        guard let best, abs(best.time - time) <= maxGap else { return nil }
        return best
    }

    /// 手指停在 `time` 时该显示哪一张：和播放器停下来的是同一帧（开始时间不晚于 `time` 的最后一张），
    /// 这样松手换回原画时不会来回跳一帧。那一帧没备到就用最近的一张。
    func picture(at time: Double) -> Entry? {
        guard time.isFinite else { return nil }
        let index = lowerBound(time + 0.001)
        if index > 0, time - entries[index - 1].time <= max(frameDuration, spacing) * 1.5 {
            return entries[index - 1]
        }
        return nearest(to: time)
    }

    /// `range` 里没备好的几段（从早到晚）。每张画面管它前后各半个 `maxGap`。
    func uncovered(in range: ClosedRange<Double>) -> [ClosedRange<Double>] {
        let half = maxGap / 2
        var gaps: [ClosedRange<Double>] = []
        var cursor = range.lowerBound
        var index = lowerBound(range.lowerBound - half)
        while index < entries.count, entries[index].time - half <= range.upperBound {
            let time = entries[index].time
            if time - half > cursor {
                gaps.append(cursor...(time - half))
            }
            cursor = max(cursor, time + half)
            index += 1
        }
        if cursor < range.upperBound {
            gaps.append(cursor...range.upperBound)
        }
        return gaps.filter { $0.upperBound - $0.lowerBound >= Self.minimumGap }
    }

    /// `range` 里已有画面的时间。
    func times(in range: ClosedRange<Double>) -> [Double] {
        var result: [Double] = []
        var index = lowerBound(range.lowerBound)
        while index < entries.count, entries[index].time <= range.upperBound {
            result.append(entries[index].time)
            index += 1
        }
        return result
    }

    /// 从 `time` 往一个方向，连着备好了多少秒（中间断开就停）。最多数到 `limit` 秒，够用就不往下数。
    func ready(from time: Double, forward: Bool, limit: Double) -> Double {
        guard let start = nearest(to: time) else { return 0 }
        var index = lowerBound(start.time)
        var reached = start.time
        while abs(reached - time) < limit {
            let next = forward ? index + 1 : index - 1
            guard next >= 0, next < entries.count, abs(entries[next].time - reached) <= maxGap else { break }
            index = next
            reached = entries[next].time
        }
        return min(max(forward ? reached - time : time - reached, 0), limit)
    }

    /// 超过 `limit` 字节时，扔掉离 `anchor`（手指 / 播放位置）最远的，返回扔掉的编号。前后一视同仁。
    mutating func evict(toBytes limit: Int, around anchor: Double) -> [Int] {
        // 按时间排好的，最远的一定在两头：每次比一比头和尾，扔远的那个
        var low = 0
        var high = entries.count
        var removed: [Int] = []
        while byteCount > max(limit, 0), low < high {
            let first = entries[low]
            let last = entries[high - 1]
            if abs(first.time - anchor) >= abs(last.time - anchor) {
                removed.append(first.id)
                byteCount -= first.bytes
                low += 1
            } else {
                removed.append(last.id)
                byteCount -= last.bytes
                high -= 1
            }
        }
        if !removed.isEmpty {
            entries = Array(entries[low..<high])
        }
        return removed
    }

    /// 全部清空，返回所有编号。
    mutating func removeAll() -> [Int] {
        let ids = entries.map(\.id)
        entries.removeAll()
        byteCount = 0
        return ids
    }
}

/// 手指（或播放）正往哪边走。
enum ScrubHeading: Equatable {
    case none
    case forward
    case backward
}

/// 后台备画面的快慢。
enum ScrubFillPace: Equatable {
    /// 先让开（解码器让给播放器，或者没必要备）
    case paused
    /// 播放中：只用一小部分力气，不和播放抢
    case gentle
    /// 暂停、手指停着：全速
    case full
}

/// 后台下一段该备哪里、什么时候备。
enum ScrubPrefetch {
    /// 当前位置前后各备多长（秒）：左右滑从屏幕一边划到另一边正好是 60 秒。
    static let fullReach = 60.0
    /// 手指前面已经连着备好这么多秒，手指动的时候就先不忙着备。
    static let comfortable = 15.0

    /// 内存不够备满 60 秒时，前后各能备多长（秒）。留一成余地，免得刚备好就因为超了一点又扔掉。
    static func reach(budget: Int, bytesPerPicture: Int, picturesPerSecond: Double) -> Double {
        guard bytesPerPicture > 0, picturesPerSecond > 0 else { return fullReach }
        let seconds = Double(max(budget, 0)) * 0.9 / Double(bytesPerPicture) / picturesPerSecond
        return min(fullReach, seconds / 2)
    }

    /// 一段最长备多少秒视频：按关键帧间隔，限制在 4～10 秒。
    /// 解码总是从这段开头之前的关键帧解起、解到下一个关键帧之前（见 ScrubFiller），路上解出来的都留下，不白解。
    static func chunkLength(keyFrameInterval: Double) -> Double {
        guard keyFrameInterval.isFinite, keyFrameInterval > 0 else { return 5 }
        return min(max(keyFrameInterval, 4), 10)
    }

    /// 要让 `anchor`（手指 / 播放位置）前后各 `reach` 秒都备好，下一段备哪里；都有了返回 nil。
    /// 先备离 `anchor` 近的，一样近时先备后面的；手指正往一个方向走时，另一个方向按两倍距离算，往后排。
    /// `skipping`：备过但还是没出画面的地方（坏的片段、片头之前），不再反复备。
    static func nextRange(
        index: ScrubFrameIndex,
        anchor: Double,
        reach: Double,
        chunk: Double,
        duration: Double,
        heading: ScrubHeading = .none,
        skipping attempted: [ClosedRange<Double>] = []
    ) -> ClosedRange<Double>? {
        guard anchor.isFinite, reach > 0, chunk > 0 else { return nil }
        let position = duration > 0 ? min(max(anchor, 0), duration) : max(anchor, 0)
        let low = max(0, position - reach)
        let high = duration > 0 ? min(duration, position + reach) : position + reach
        guard high > low else { return nil }
        var gaps = index.uncovered(in: low...high)
        for skip in attempted {
            gaps = gaps.flatMap { subtract(skip, from: $0) }
        }
        gaps = gaps.filter { $0.upperBound - $0.lowerBound >= ScrubFrameIndex.minimumGap }

        var best: (cost: Double, range: ClosedRange<Double>)?
        func consider(_ range: ClosedRange<Double>, distance: Double, against: ScrubHeading) {
            let cost = distance * (heading == against ? 2 : 1)
            if best == nil || cost < best!.cost {
                best = (cost, range)
            }
        }
        for gap in gaps {
            // 往后的：从空档开头（或手指下）备起。手指下这一段从前面最近的关键帧解起，前面那一截顺路就有了
            if gap.upperBound - position >= ScrubFrameIndex.minimumGap {
                let start = max(gap.lowerBound, position)
                consider(start...min(start + chunk, gap.upperBound), distance: start - position, against: .backward)
            }
            // 往回的：从空档离手指近的那头备起
            if position - gap.lowerBound >= ScrubFrameIndex.minimumGap {
                let end = min(gap.upperBound, position)
                consider(max(end - chunk, gap.lowerBound)...end, distance: position - end, against: .forward)
            }
        }
        return best?.range
    }

    /// 现在该用多大力气备画面。
    /// - `playerSeeking`：播放器正在跳转，用户在等它出画面；
    /// - `fingerMoving`：手指在动（停下 0.25 秒才算停）；`ready`：手指前进方向上已经连着备好了多少秒；
    /// - `savePower`：开着省电模式，或者手机已经很烫。
    static func pace(
        isPlaying: Bool,
        playerSeeking: Bool,
        fingerMoving: Bool,
        ready: Double,
        savePower: Bool
    ) -> ScrubFillPace {
        // 1.3.3 的教训：后台解码和播放器的跳转抢解码器，进度条就拖不动。播放器在跳时一律让开
        if playerSeeking { return .paused }
        if fingerMoving {
            // 手指在没备好的地方动，画面全靠播放器跳，不添乱；前面还有富余，也不用急
            return ready > 0 && ready < comfortable ? .full : .paused
        }
        if isPlaying { return savePower ? .paused : .gentle }
        return savePower ? .gentle : .full
    }

    /// `range` 去掉 `cut` 之后剩下的部分。
    static func subtract(_ cut: ClosedRange<Double>, from range: ClosedRange<Double>) -> [ClosedRange<Double>] {
        guard cut.overlaps(range) else { return [range] }
        var pieces: [ClosedRange<Double>] = []
        if cut.lowerBound > range.lowerBound {
            pieces.append(range.lowerBound...cut.lowerBound)
        }
        if cut.upperBound < range.upperBound {
            pieces.append(cut.upperBound...range.upperBound)
        }
        return pieces
    }
}
