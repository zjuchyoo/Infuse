import Foundation

/// 一个视频的观看记录。
struct PlaybackRecord: Codable, Equatable {
    /// 下次接着播的位置（秒）；nil 表示从头开始（没看过进度或已看完）
    var position: Double?
    var duration: Double
    var lastPlayed: Date
}

/// 记住每个视频看到哪里（存在 App 自己的资料夹里，卸载 App 才会丢）。首页的「没看过」小圆点和进度条也用它。
@MainActor
final class PlaybackStore: ObservableObject {
    static let shared = PlaybackStore()

    @Published private(set) var records: [String: PlaybackRecord] = [:]

    private let fileURL: URL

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
        var changed = false
        for id in ids where records.removeValue(forKey: id) != nil {
            changed = true
        }
        if changed { persist() }
    }

    /// 保存当前位置；离结尾不到 1 秒算看完，下次从头播。
    func save(id: String, position: Double, duration: Double) {
        let stored = PlaybackProgress.positionToStore(position: position, duration: duration)
        if let old = records[id], old.position == stored, old.duration == duration {
            return
        }
        records[id] = PlaybackRecord(position: stored, duration: duration, lastPlayed: Date())
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
