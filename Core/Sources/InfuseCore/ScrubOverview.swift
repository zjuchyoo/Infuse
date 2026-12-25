import Foundation

/// 整部片子的小图（1.5）：拖进度条用。
///
/// 手指在进度条上一秒能划过几分钟的片子，「当前位置前后各 60 秒」远远不够；1.4 只能让播放器跳到最近的关键帧，
/// 10 分钟的片子 10 秒一个关键帧，8 秒拖完整条，每秒只换得了 8 张，手机再快也一样。
/// 现在在后台给整部片子备一套疏一点的画面，手指划到哪都有得换，播放器不用跟着跳：
/// 1. 先备关键帧：每张都能单独解，两小时的片子也只要几秒；
/// 2. 片子不长、关键帧又隔得远的，再把关键帧之间补密：进度条上每挪一点就有一张新的。
///
/// 画面和前后 60 秒那套一样大、一样清楚，只是疏；内存单独算，不会被那一套挤掉。
struct ScrubOverview {
    /// 想要多少张：进度条差不多一个点一张，再密手指也分不出来。
    static let wanted = 800.0
    /// 两张最少隔多久（秒）：很短的片子不用更密，手指旁边每一帧都有，是前后 60 秒那套的事。
    static let closest = 0.2
    /// 关键帧一次备几张；手指在动时少备几张，好随时换别的。
    static let batch = 32
    static let shortBatch = 8
    /// 最多给这么长的一截补密（秒）。半小时以内的片子就是整部；更长的，补当前位置前后的。
    static let longestWindow = 1800.0
    /// 补密一共最多花多久解码（秒）。4K、60 帧的片子解得慢，补的那一截就短一些。
    static let effort = 90.0
    /// 片子走一帧超过这么久的机器不补密（秒）：没有解码芯片，补一遍要好几分钟，白耗电。
    static let slowest = 0.008

    let duration: Double
    let budget: Int
    private(set) var index = ScrubFrameIndex()
    private(set) var ids: Set<Int> = []
    /// 关键帧在哪都知道了（看目录，不到半秒）。
    private(set) var knowsKeyFrames = false
    /// 挑好的、还没备的关键帧，从早到晚。
    private(set) var pending: [Double] = []
    /// 补过但还是没画面的地方，不再反复补。
    private var attempted: [ClosedRange<Double>] = []
    /// 关键帧太密、太多时挑着备，相邻两张至少隔这么久。
    private var leastApart: Double { index.spacing * 0.75 }

    init(duration: Double, frameDuration: Double, budget: Int, bytesPerPicture: Int) {
        self.duration = max(duration, 0)
        self.budget = budget
        // 相邻两张最近可以只隔 0.75 份，留好余地
        let fits = Double(max(budget, 0)) * 0.75 / Double(max(bytesPerPicture, 1))
        index.frameDuration = frameDuration
        index.spacing = max(self.duration / max(min(Self.wanted, fits), 1), Self.closest)
    }

    var frameDuration: Double {
        get { index.frameDuration }
        set { index.frameDuration = newValue }
    }

    /// 内存用完了：不再备新的。
    var isFull: Bool { index.byteCount >= budget }

    /// 每个关键帧（挑过的）都备好了。
    var hasEveryKeyFrame: Bool { knowsKeyFrames && pending.isEmpty }

    // MARK: 存

    /// 收下一张。离已有的太近、内存用完了就不收，返回 false。
    mutating func insert(time: Double, id: Int, bytes: Int) -> Bool {
        guard duration > 0, !isFull, index.insert(time: time, id: id, bytes: bytes) else { return false }
        ids.insert(id)
        // 紧挨着它的关键帧不用备了
        let first = firstPending(notBefore: time - leastApart)
        var last = first
        while last < pending.count, pending[last] < time + leastApart { last += 1 }
        pending.removeSubrange(first..<last)
        return true
    }

    /// 拿掉一张（存着的画面坏了、解不开）。
    mutating func remove(id: Int) {
        guard ids.remove(id) != nil else { return }
        index.remove(id: id)
    }

    // MARK: 拿

    /// `time` 附近最近的一张，和它两边隔多久。那里的关键帧还没备完时返回 nil：先让播放器自己跳关键帧。
    func picture(at time: Double) -> (entry: ScrubFrameIndex.Entry, gap: Double)? {
        guard let (entry, gap) = index.around(time, duration: duration) else { return nil }
        let length = gap.upperBound - gap.lowerBound
        if length <= index.maxGap { return (entry, length) }
        guard knowsKeyFrames, !hasPending(within: gap) else { return nil }
        return (entry, length)
    }

    private func hasPending(within gap: ClosedRange<Double>) -> Bool {
        let next = firstPending(notBefore: gap.lowerBound)
        return next < pending.count && pending[next] <= gap.upperBound
    }

    private func firstPending(notBefore time: Double) -> Int {
        var low = 0
        var high = pending.count
        while low < high {
            let mid = (low + high) / 2
            if pending[mid] < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: 1. 关键帧

    /// 目录里的关键帧（从早到晚）。看不了目录的片子不调用，就一直没有这一套。
    mutating func setKeyFrames(_ times: [Double]) {
        knowsKeyFrames = true
        var last = -Double.infinity
        pending = times.filter { time in
            guard time.isFinite, time >= 0, time - last >= leastApart else { return false }
            last = time
            return true
        }
        // 前后 60 秒那套路过时已经收下的
        pending.removeAll { !index.wants($0) }
    }

    /// 剩下的关键帧都解不出来，不备了；已经备好的接着用。
    mutating func skipPending() {
        pending.removeAll()
    }

    /// 接下来备哪几个关键帧：从手指 / 播放位置往两边，近的先来；手指正往一边走时，另一边按四倍距离算。
    /// 只要 `within` 秒以内的，最多 `limit` 个。没有了返回空的。
    func nextKeyFrames(near anchor: Double, heading: ScrubHeading = .none, within: Double = .greatestFiniteMagnitude, limit: Int = batch) -> [Double] {
        guard !isFull, !pending.isEmpty, anchor.isFinite else { return [] }
        var right = firstPending(notBefore: anchor)
        var left = right - 1
        var result: [Double] = []
        while result.count < limit {
            let ahead = right < pending.count ? (pending[right] - anchor) * (heading == .backward ? 4 : 1) : .infinity
            let behind = left >= 0 ? (anchor - pending[left]) * (heading == .forward ? 4 : 1) : .infinity
            guard min(ahead, behind) <= within else { break }
            if ahead <= behind {
                result.append(pending[right])
                right += 1
            } else {
                result.append(pending[left])
                left -= 1
            }
        }
        return result
    }

    /// 这几个关键帧解过了（有没有出画面都算），不再备。
    mutating func finished(keyFrames times: [Double]) {
        let done = Set(times)
        pending.removeAll { done.contains($0) }
    }

    // MARK: 2. 关键帧之间补密

    /// 接下来补哪一段。`cost`：片子每走一帧要多久（秒，能跳过的都跳过）。关键帧还没备完、不用补、补完了返回 nil。
    func nextBetween(near anchor: Double, heading: ScrubHeading = .none, piece: Double, cost: Double) -> ClosedRange<Double>? {
        guard hasEveryKeyFrame, !isFull, cost < Self.slowest, anchor.isFinite, frameDuration > 0 else { return nil }
        let perSecond = max(cost, 0.0001) / frameDuration
        let window = min(Self.longestWindow, Self.effort / perSecond)
        let position = min(max(anchor, 0), duration)
        var low = position - window / 2
        var high = position + window / 2
        if low < 0 { high -= low; low = 0 }
        if high > duration { low -= high - duration; high = duration }
        low = max(low, 0)
        return ScrubPrefetch.nextRange(
            index: index, anchor: position, reach: max(position - low, high - position), chunk: piece,
            duration: duration, heading: heading, skipping: attempted
        )
    }

    /// `tried` 这一截解过了：还空着的就是解不出画面，不再补。
    mutating func finished(between tried: ClosedRange<Double>) {
        attempted += index.uncovered(in: tried)
    }
}
