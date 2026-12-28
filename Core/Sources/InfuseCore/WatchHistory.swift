import Foundation

/// 一个视频看到哪里了（playback.json 里的一条）。格式从 1.0 到现在没变过，不要改：退回旧版本时进度才不会丢。
struct PlaybackRecord: Codable, Equatable {
    /// 下次接着播的位置（秒）；nil 表示从头开始（没看过进度或已看完）
    var position: Double?
    var duration: Double
    var lastPlayed: Date
}

/// 全部观看记录：每个视频看到哪里、看过几次。存成文件、通知首页由 `PlaybackStore` 做，这里只管怎么改。
///
/// 次数（1.6）单独放一份，不和进度写在一起：1.5 不认识次数，要是写在一起，退回 1.5 一存进度，次数就全被抹掉了。
struct WatchHistory: Equatable {
    private(set) var records: [String: PlaybackRecord]
    private(set) var tallies: [String: WatchTally]

    init(records: [String: PlaybackRecord] = [:], tallies: [String: WatchTally] = [:]) {
        self.records = records
        self.tallies = tallies
        // 有进度、没有次数的：1.6 以前看的
        for (id, record) in records where tallies[id] == nil {
            self.tallies[id] = .fromOldRecord(position: record.position, duration: record.duration)
        }
    }

    func tally(for id: String) -> WatchTally {
        tallies[id] ?? WatchTally()
    }

    /// 这个视频记过什么没有
    func contains(_ id: String) -> Bool {
        records[id] != nil || tallies[id] != nil
    }

    // 下面几个返回「真的改了什么没有」

    /// 播放界面存进度：位置、次数、上次播放的时间。误点（不到 10 秒）什么都不动。
    mutating func save(id: String, position: Double, duration: Double, watch: inout WatchSession, now: Date) -> Bool {
        guard watch.isWorthSaving else { return false }
        let stored = PlaybackProgress.positionToStore(position: position, duration: duration)
        let oldTally = tally(for: id)
        var newTally = oldTally
        watch.apply(to: &newTally)
        if let old = records[id], old.position == stored, old.duration == duration, newTally == oldTally {
            return false
        }
        records[id] = PlaybackRecord(position: stored, duration: duration, lastPlayed: now)
        tallies[id] = newTally
        return true
    }

    /// 用户在「详细信息」里自己改次数。
    mutating func setCount(_ count: Int, id: String, duration: Double) -> Bool {
        let old = tally(for: id)
        var new = old
        new.setCount(count, duration: duration)
        guard new != old else { return false }
        tallies[id] = new
        return true
    }

    mutating func forget(_ ids: [String]) -> Bool {
        var changed = false
        for id in ids where contains(id) {
            records[id] = nil
            tallies[id] = nil
            changed = true
        }
        return changed
    }

    /// 视频改了名、挪了地方：把旧编号的记录抄给新编号。旧的留着（放视频的文件夹可能只是暂时连不上）。
    mutating func copy(from old: String, to new: String) -> Bool {
        guard contains(old), !contains(new) else { return false }
        records[new] = records[old]
        tallies[new] = tallies[old]
        return true
    }
}
