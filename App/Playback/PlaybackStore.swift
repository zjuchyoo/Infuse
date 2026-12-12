import Foundation

/// 一个视频的观看记录。
struct PlaybackRecord: Codable, Equatable {
    /// 下次接着播的位置（秒）；nil 表示从头开始（没看过进度或已看完）
    var position: Double?
    var duration: Double
    var lastPlayed: Date
}

/// 记住每个视频看到哪里（存在 App 自己的资料夹里，卸载 App 才会丢）。首页的「没看过」小圆点和进度条也用它。
///
/// 1.3.2（修「拖进度条偶尔没反应、卡一下」）：
/// - 播放界面开着的时候，存进度不再通知首页（`holdHomeUpdates`）。以前播放中每 5 秒存一次，
///   每次都让盖在下面、看不见的首页把全部视频重新排一遍序、重新算一遍，视频越多越久，正好碰上拖进度条就卡一下。
///   播放界面关掉（或收成小窗）时再通知一次，首页的进度条照样是新的。
/// - 写文件挪到后台：以前在主线程把全部观看记录编码、写盘，看过的视频越多越慢。
@MainActor
final class PlaybackStore: ObservableObject {
    static let shared = PlaybackStore()

    private(set) var records: [String: PlaybackRecord] = [:]

    private let fileURL: URL
    private let writeQueue = DispatchQueue(label: "dev.local.infuse.playback-save", qos: .utility)
    /// 播放界面开着：改了记录先不通知首页
    private var holding = false
    private var changedWhileHolding = false

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("playback.json")
        #if DEBUG
        // 界面自动测试：每个测试都从「没看过」开始（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingResetPlayback") {
            try? FileManager.default.removeItem(at: fileURL)
        }
        #endif
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: PlaybackRecord].self, from: data) {
            records = saved
        }
    }

    func resumePosition(for id: String) -> Double? {
        records[id]?.position
    }

    func isUnwatched(_ id: String) -> Bool {
        records[id] == nil
    }

    func progress(for id: String) -> Double? {
        guard let record = records[id] else { return nil }
        return PlaybackProgress.fraction(position: record.position, duration: record.duration)
    }

    /// 最后一次播放的时间（首页「最近播放」排序用）
    func lastPlayed(for id: String) -> Date? {
        records[id]?.lastPlayed
    }

    /// 视频删掉了：把它的观看记录也删掉
    func forget(_ ids: [String]) {
        guard ids.contains(where: { records[$0] != nil }) else { return }
        notifyChange()
        for id in ids {
            records.removeValue(forKey: id)
        }
        persist()
    }

    /// 保存当前位置；离结尾不到 1 秒算看完，下次从头播。
    func save(id: String, position: Double, duration: Double) {
        let stored = PlaybackProgress.positionToStore(position: position, duration: duration)
        if let old = records[id], old.position == stored, old.duration == duration {
            return
        }
        notifyChange()
        records[id] = PlaybackRecord(position: stored, duration: duration, lastPlayed: Date())
        persist()
    }

    /// 播放界面出现时 true、消失时 false。消失时如果中间存过进度，通知首页一次。
    func holdHomeUpdates(_ hold: Bool) {
        holding = hold
        if !hold, changedWhileHolding {
            changedWhileHolding = false
            objectWillChange.send()
        }
    }

    private func notifyChange() {
        if holding {
            changedWhileHolding = true
        } else {
            objectWillChange.send()
        }
    }

    /// 在后台编码、写盘（按顺序一个一个写，后存的一定后写）。
    private func persist() {
        let snapshot = records
        let url = fileURL
        writeQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
