import Foundation

// 往回拖用的已解码画面缓存（1.2.1）。
//
// 为什么要它：AVPlayer 往回的精确跳转每次都要从前一个关键帧重新解码（拖动实验里 85～125 毫秒一次），
// 往回拖每秒只能换 8～12 张画面；下载的片子关键帧稀疏，更慢。往前拖时播放器接着上次的解码往下走，很快，不用缓存。
// 做法：事先把当前位置之前的一段画面解码成小图存在内存里（播放时顺手存下播过的画面，暂停 / 拖动时在后台补齐），
// 往回拖时直接把手指下最近的那张小图盖在画面上，不让播放器跳；手停下或松手时再让播放器精确跳过去，跳好后拿掉小图。
//
// 这里只有纯逻辑（时间、编号、该解哪一段、内存满了扔哪些），画面本身（CVPixelBuffer）在 App 的 ScrubFrameCache 里。

/// 缓存的目录：每张画面的时间和编号，按时间排好。
struct ScrubFrameIndex {
    struct Entry: Equatable {
        let time: Double
        let id: Int
    }

    /// 相邻两张缓存画面之间最少隔多久（秒）：每秒 15 张。左右滑常见速度每秒 10～40 秒视频，
    /// 每次屏幕刷新都能换一张新画面；再密只是费内存。
    static let spacing = 1.0 / 15
    /// 比这短的空档不算没缓存（秒）。
    static let minimumGap = 0.05

    private(set) var entries: [Entry] = []

    /// 视频一帧的时长（秒）。帧率很低的视频，两张画面本来就隔得远，不能当成没缓存。
    var frameDuration = 1.0 / 30

    /// 手指下的位置离最近的一张缓存画面超过这么远（秒），就当作这里没缓存。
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
        let limit = Self.spacing * 0.75
        let index = lowerBound(time)
        if index < entries.count, entries[index].time - time < limit { return false }
        if index > 0, time - entries[index - 1].time < limit { return false }
        return true
    }

    /// 存进目录；离已有画面太近时不存，返回 false（App 就把这张画面扔掉）。
    @discardableResult
    mutating func insert(time: Double, id: Int) -> Bool {
        guard wants(time) else { return false }
        entries.insert(Entry(time: time, id: id), at: lowerBound(time))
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

    /// `range` 里没缓存的几段（从早到晚）。每张画面管它前后各半个 `maxGap`。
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

    /// `range` 里已有画面的时间（后台解码时跳过这些，不重复存）。
    func times(in range: ClosedRange<Double>) -> [Double] {
        var result: [Double] = []
        var index = lowerBound(range.lowerBound)
        while index < entries.count, entries[index].time <= range.upperBound {
            result.append(entries[index].time)
            index += 1
        }
        return result
    }

    /// 超过 `limit` 张时扔掉离 `anchor`（手指 / 播放位置）最远的，返回扔掉的编号。
    /// 在 `anchor` 之后的画面按两倍距离算，先扔：往回拖要的是前面的画面。
    mutating func evict(toCount limit: Int, around anchor: Double) -> [Int] {
        let excess = entries.count - max(limit, 0)
        guard excess > 0 else { return [] }
        let ranked = entries.indices.sorted { a, b in
            Self.distance(entries[a].time, from: anchor) > Self.distance(entries[b].time, from: anchor)
        }
        let doomed = Set(ranked.prefix(excess))
        var removed: [Int] = []
        var kept: [Entry] = []
        kept.reserveCapacity(entries.count - excess)
        for (index, entry) in entries.enumerated() {
            if doomed.contains(index) {
                removed.append(entry.id)
            } else {
                kept.append(entry)
            }
        }
        entries = kept
        return removed
    }

    static func distance(_ time: Double, from anchor: Double) -> Double {
        time <= anchor ? anchor - time : (time - anchor) * 2
    }

    /// 全部清空，返回所有编号。
    mutating func removeAll() -> [Int] {
        let ids = entries.map(\.id)
        entries.removeAll()
        return ids
    }
}

/// 后台下一段该解码哪里。
enum ScrubPrefetch {
    /// 一段最长解多少秒视频：按关键帧间隔，限制在 2～8 秒。
    /// 解码总是从这段开头之前的关键帧解起，一段太短会反复解同一个关键帧开头的那部分。
    static func chunkLength(keyFrameInterval: Double) -> Double {
        guard keyFrameInterval.isFinite, keyFrameInterval > 0 else { return 4 }
        return min(max(keyFrameInterval, 2), 8)
    }

    /// 要让 `anchor`（手指 / 暂停的位置）之前 `window` 秒都有缓存，下一段解哪里；都有了返回 nil。
    /// 先解离 `anchor` 最近的空档（往回拖最先要它），一段最长 `chunk` 秒。
    /// `skipping`：解过但还是没出画面的地方（坏的片段、片头之前），不再反复解。
    static func nextRange(
        index: ScrubFrameIndex,
        anchor: Double,
        window: Double,
        chunk: Double,
        duration: Double,
        skipping attempted: [ClosedRange<Double>] = []
    ) -> ClosedRange<Double>? {
        guard anchor.isFinite, window > 0, chunk > 0 else { return nil }
        let upper = duration > 0 ? min(max(anchor, 0), duration) : max(anchor, 0)
        let lower = max(0, upper - window)
        guard upper > lower else { return nil }
        var gaps = index.uncovered(in: lower...upper)
        for skip in attempted {
            gaps = gaps.flatMap { subtract(skip, from: $0) }
        }
        gaps = gaps.filter { $0.upperBound - $0.lowerBound >= ScrubFrameIndex.minimumGap }
        guard let nearest = gaps.max(by: { $0.upperBound < $1.upperBound }) else { return nil }
        return max(nearest.lowerBound, nearest.upperBound - chunk)...nearest.upperBound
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
