import Foundation

/// 首页的设置（1.2）：排序方式、隐藏短片的门槛、「不再显示」的视频、播放时要不要显示滑动数据（1.4）。存在 UserDefaults 里。
@MainActor
final class LibrarySettings: ObservableObject {
    static let shared = LibrarySettings()

    @Published var sortOrder: LibrarySortOrder {
        didSet { defaults.set(sortOrder.rawValue, forKey: Keys.sort) }
    }

    @Published var shortClips: ShortClipFilter {
        didSet { defaults.set(shortClips.rawValue, forKey: Keys.shortClips) }
    }

    /// 「不再显示」的视频编号
    @Published private(set) var hiddenIDs: Set<String> {
        didSet { defaults.set(Array(hiddenIDs).sorted(), forKey: Keys.hidden) }
    }

    /// 1.4：播放时在左上角显示每秒换几张画面、最长卡了多久（平时关着）
    @Published var showsScrubStats: Bool {
        didSet { defaults.set(showsScrubStats, forKey: Keys.scrubStats) }
    }

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let sort = "home.sortOrder"
        static let shortClips = "home.shortClips"
        static let hidden = "home.hiddenIDs"
        static let scrubStats = "player.showsScrubStats"
    }

    init() {
        #if DEBUG
        // 界面自动测试：每个测试都从默认设置开始（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingResetPlayback") {
            for key in [Keys.sort, Keys.shortClips, Keys.hidden, Keys.scrubStats] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        #endif
        sortOrder = defaults.string(forKey: Keys.sort).flatMap(LibrarySortOrder.init(rawValue:)) ?? .newest
        if defaults.object(forKey: Keys.shortClips) != nil {
            shortClips = ShortClipFilter(rawValue: defaults.integer(forKey: Keys.shortClips)) ?? .default
        } else {
            shortClips = .default
        }
        hiddenIDs = Set(defaults.stringArray(forKey: Keys.hidden) ?? [])
        showsScrubStats = defaults.bool(forKey: Keys.scrubStats)
    }

    func hide(_ ids: some Sequence<String>) {
        hiddenIDs.formUnion(ids)
    }

    func unhide(_ ids: some Sequence<String>) {
        hiddenIDs.subtract(ids)
    }

    func unhideAll() {
        hiddenIDs = []
    }
}
