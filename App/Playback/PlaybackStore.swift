import Foundation

/// 记住每个视频看到哪里、看过几次（存在 App 自己的资料夹里，卸载 App 才会丢）。首页的「未看」「看过 N 次」和进度条也用它。
/// 怎么算、怎么改在 Core 的 `WatchHistory`、`WatchSession` 里，这里管存成文件、通知首页。
///
/// 1.3.2（修「拖进度条偶尔没反应、卡一下」）：
/// - 播放界面开着的时候，存进度不再通知首页（`holdHomeUpdates`）。以前播放中每 5 秒存一次，
///   每次都让盖在下面、看不见的首页把全部视频重新排一遍序、重新算一遍，视频越多越久，正好碰上拖进度条就卡一下。
///   播放界面关掉（或收成小窗）时再通知一次，首页的进度条照样是新的。
/// - 写文件挪到后台：以前在主线程把全部观看记录编码、写盘，看过的视频越多越慢。
@MainActor
final class PlaybackStore: ObservableObject {
    static let shared = PlaybackStore()

    private(set) var history: WatchHistory

    /// 看到哪里：格式和老版本一模一样，不要改
    private let recordsURL: URL
    /// 看过几次（1.6）：单独一个文件，退回老版本也不会被抹掉，见 `WatchHistory`
    private let talliesURL: URL
    private let writeQueue = DispatchQueue(label: "dev.local.infuse.playback-save", qos: .utility)
    /// 播放界面开着：改了记录先不通知首页
    private var holding = false
    private var changedWhileHolding = false

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        recordsURL = folder.appendingPathComponent("playback.json")
        talliesURL = folder.appendingPathComponent("watch-counts.json")
        #if DEBUG
        // 界面自动测试：每个测试都从「没看过」开始（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingResetPlayback") {
            try? FileManager.default.removeItem(at: recordsURL)
            try? FileManager.default.removeItem(at: talliesURL)
        }
        #endif
        history = WatchHistory(records: Self.read(recordsURL) ?? [:], tallies: Self.read(talliesURL) ?? [:])
    }

    func resumePosition(for id: String) -> Double? {
        history.records[id]?.position
    }

    func progress(for id: String) -> Double? {
        guard let record = history.records[id] else { return nil }
        return PlaybackProgress.fraction(position: record.position, duration: record.duration)
    }

    /// 最后一次播放的时间（首页按「上次播放」排序用）
    func lastPlayed(for id: String) -> Date? {
        history.records[id]?.lastPlayed
    }

    /// 看过几次、一共看了多久（1.6）；`count` 是 0 就是「未看」
    func tally(for id: String) -> WatchTally {
        history.tally(for: id)
    }

    /// 视频删掉了：把它的观看记录也删掉
    func forget(_ ids: [String]) {
        change { $0.forget(ids) }
    }

    /// 播放界面存进度和次数；离结尾不到 1 秒算看完，下次从头播。误点（打开不到 10 秒）什么都不存。
    func save(id: String, position: Double, duration: Double, watch: inout WatchSession) {
        var session = watch
        change { $0.save(id: id, position: position, duration: duration, watch: &session, now: Date()) }
        watch = session
    }

    /// 用户在「详细信息」里自己加减次数（1.6）
    func setWatchCount(_ count: Int, for item: VideoItem) {
        change { $0.setCount(count, id: item.id, duration: item.duration) }
    }

    /// 视频改了名、挪了地方：把旧编号的记录抄过来（1.6）
    func copy(from old: String, to new: String) {
        change { $0.copy(from: old, to: new) }
    }

    #if DEBUG
    /// 界面自动测试：写成以前看过 1 次（已经有记录的不动）。正式安装包里没有这段。
    func pretendWatched(_ item: VideoItem, at date: Date) {
        guard !history.contains(item.id) else { return }
        var records = history.records
        records[item.id] = PlaybackRecord(position: nil, duration: item.duration, lastPlayed: date)
        history = WatchHistory(records: records, tallies: history.tallies)
    }
    #endif

    /// 播放界面出现时 true、消失时 false。消失时如果中间存过进度，通知首页一次。
    func holdHomeUpdates(_ hold: Bool) {
        holding = hold
        if !hold, changedWhileHolding {
            changedWhileHolding = false
            objectWillChange.send()
        }
    }

    /// 改记录都走这里：真的改了什么，才通知首页、写文件。
    private func change(_ body: (inout WatchHistory) -> Bool) {
        var next = history
        guard body(&next) else { return }
        if holding {
            changedWhileHolding = true
        } else {
            objectWillChange.send()
        }
        history = next
        persist()
    }

    /// 在后台编码、写盘（按顺序一个一个写，后存的一定后写）。
    private func persist() {
        let snapshot = history
        let recordsURL = recordsURL
        let talliesURL = talliesURL
        writeQueue.async {
            Self.write(snapshot.records, to: recordsURL)
            Self.write(snapshot.tallies, to: talliesURL)
        }
    }

    private static func read<Value: Decodable>(_ url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private nonisolated static func write<Value: Encodable>(_ value: Value, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
