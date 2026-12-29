import Foundation

/// 首页的设置（1.2）：排序方式、自动隐藏多短的视频（1.6）、「不再显示」的视频、播放时要不要显示滑动数据（1.4）。存在 UserDefaults 里。
@MainActor
final class LibrarySettings: ObservableObject {
    static let shared = LibrarySettings()

    @Published var sortOrder: LibrarySortOrder {
        didSet { defaults.set(sortOrder.rawValue, forKey: Keys.sort) }
    }

    /// 1.6「随机」这次是怎么洗的：存着，刷新、重开 App 顺序都不变，再点一次「随机」才换
    @Published private(set) var shuffleSeed: Int {
        didSet { defaults.set(shuffleSeed, forKey: Keys.shuffle) }
    }

    /// 1.6：不到几分钟的不在首页显示。代替 1.2 的「实况和短片」（存在 home.shortClips，留着没动，退回旧版还认得）。
    @Published var shortVideos: ShortVideoRule {
        didSet {
            defaults.set(shortVideos.isOn, forKey: Keys.hidesShortVideos)
            defaults.set(shortVideos.minutes, forKey: Keys.shortVideoMinutes)
        }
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
        static let hidesShortVideos = "home.hidesShortVideos"
        static let shortVideoMinutes = "home.shortVideoMinutes"
        static let hidden = "home.hiddenIDs"
        static let scrubStats = "player.showsScrubStats"
        static let shuffle = "home.shuffleSeed"
    }

    init() {
        #if DEBUG
        // 界面自动测试：每个测试都从默认设置开始（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingResetPlayback") {
            for key in [Keys.sort, Keys.hidesShortVideos, Keys.shortVideoMinutes, Keys.hidden, Keys.scrubStats, Keys.shuffle] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            // 测试视频都不到 3 分钟：平时先关掉自动隐藏，不然首页是空的。专门测它时带上后面这个开关
            if !ProcessInfo.processInfo.arguments.contains("-uiTestingHideShortVideos") {
                UserDefaults.standard.set(false, forKey: Keys.hidesShortVideos)
            }
        }
        #endif
        sortOrder = defaults.string(forKey: Keys.sort).flatMap(LibrarySortOrder.init(rawValue:)) ?? .newest
        // 没设过的（包括从旧版升上来的）：开着，10 分钟
        shortVideos = ShortVideoRule(
            isOn: defaults.object(forKey: Keys.hidesShortVideos) as? Bool ?? true,
            minutes: defaults.object(forKey: Keys.shortVideoMinutes) as? Int ?? ShortVideoRule.defaultMinutes
        )
        hiddenIDs = Set(defaults.stringArray(forKey: Keys.hidden) ?? [])
        showsScrubStats = defaults.bool(forKey: Keys.scrubStats)
        shuffleSeed = defaults.integer(forKey: Keys.shuffle)
    }

    /// 点了排序菜单里的一行（1.6）：点别的换过去，点已经选中的反过来，点「随机」重新洗。
    func chooseSort(_ key: LibrarySortKey) {
        if key == .random {
            shuffleSeed = Int.random(in: 1...Int.max)
        }
        sortOrder = sortOrder.choosing(key)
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
