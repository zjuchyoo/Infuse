import Foundation

/// 首页的设置（1.2）：排序方式、隐藏短片的门槛、「不再显示」的视频。存在 UserDefaults 里。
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

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let sort = "home.sortOrder"
        static let shortClips = "home.shortClips"
        static let hidden = "home.hiddenIDs"
    }

    init() {
        #if DEBUG
        // 界面自动测试：每个测试都从默认设置开始（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingResetPlayback") {
            for key in [Keys.sort, Keys.shortClips, Keys.hidden] {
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
