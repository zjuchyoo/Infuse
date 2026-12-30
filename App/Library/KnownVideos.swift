import Foundation

/// 1.6：视频改名、挪文件夹以后，次数、进度、自己选的封面、「不再显示」都跟着走。
///
/// 视频的编号就是它放在哪、叫什么，一改名就成了「新视频」，以前记的全跟丢。
/// 这里记着上次的清单里每个视频有多大、多长；刷新清单时发现少了几个、又多了几个一样大一样长的
/// （怎么配见 Core 的 `MovedVideos`），就把旧编号的东西抄给新编号。
@MainActor
final class KnownVideos {
    static let shared = KnownVideos()

    private var known: [String: VideoIdentity]
    private let fileURL: URL
    private let writeQueue = DispatchQueue(label: "dev.local.infuse.known-videos-save", qos: .utility)

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("known-videos.json")
        #if DEBUG
        // 界面自动测试：从什么都没记过开始（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingResetPlayback") {
            try? FileManager.default.removeItem(at: fileURL)
        }
        #endif
        known = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String: VideoIdentity].self, from: $0) } ?? [:]
    }

    /// 清单刷新好了、交给首页之前调用。
    func follow(_ items: [VideoItem]) {
        let present = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var lost = known.filter { present[$0.key] == nil }
        if !lost.isEmpty {
            let pairs = MovedVideos.pair(
                lost: lost
                    .map { MovedVideos.Entry(id: $0.key, identity: $0.value) }
                    .sorted { rank($0) > rank($1) },
                fresh: present.values
                    .filter { known[$0.id] == nil }
                    .map { MovedVideos.Entry(id: $0.id, identity: $0.identity) }
                    .sorted { $0.id < $1.id }
            )
            for (newID, oldID) in pairs {
                guard let item = present[newID], let identity = lost.removeValue(forKey: oldID) else { continue }
                carry(from: oldID, identity, to: item)
            }
        }

        var next = present.compactMapValues { $0.identity.isUsable ? $0.identity : nil }
        // 不见了的：记过东西的留着（文件夹可能只是暂时连不上，也可能过几天才放回来），没记过的不用留
        for (id, identity) in lost where hasTraces(id, identity) {
            next[id] = identity
        }
        guard next != known else { return }
        known = next
        persist()
    }

    /// 在 Nyx 里删掉的：不用再等它回来
    func forget(_ ids: [String]) {
        let before = known.count
        for id in ids { known[id] = nil }
        if known.count != before { persist() }
    }

    private func carry(from old: String, _ identity: VideoIdentity, to item: VideoItem) {
        PlaybackStore.shared.copy(from: old, to: item.id)
        ThumbnailChoices.shared.copyChoice(from: coverKey(old, identity), to: item)
        if LibrarySettings.shared.hiddenIDs.contains(old) {
            LibrarySettings.shared.hide([item.id])
        }
    }

    /// 记过东西没有：观看记录、不再显示、自己选的封面
    private func hasTraces(_ id: String, _ identity: VideoIdentity) -> Bool {
        PlaybackStore.shared.history.contains(id)
            || LibrarySettings.shared.hiddenIDs.contains(id)
            || ThumbnailChoices.shared.seconds[coverKey(id, identity)] != nil
    }

    /// 同一个视频有好几份都不见了时，先认哪份：最近放过的，然后是记过东西的，再按编号（保证每次一样）
    private func rank(_ entry: MovedVideos.Entry) -> (Date, Int, String) {
        (
            PlaybackStore.shared.lastPlayed(for: entry.id) ?? .distantPast,
            hasTraces(entry.id, entry.identity) ? 1 : 0,
            entry.id
        )
    }

    private func coverKey(_ id: String, _ identity: VideoIdentity) -> String {
        ThumbnailKey.choiceFileName(id: id, size: identity.size, duration: identity.duration)
    }

    private func persist() {
        let snapshot = known
        let url = fileURL
        writeQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
