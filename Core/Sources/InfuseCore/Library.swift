import Foundation

/// 首页的排序方式（1.2；1.6 每种都能反过来，加了看过次数和随机）。rawValue 存进设置，不要改。
enum LibrarySortOrder: String, CaseIterable, Codable {
    case newest
    case oldest
    case recentlyPlayed
    case leastRecentlyPlayed
    case mostWatched
    case leastWatched
    case name
    case nameReversed
    case longest
    case shortest
    case largest
    case smallest
    case random

    /// 排序按钮上的短名字
    var title: String {
        switch self {
        case .newest: return "最新添加"
        case .oldest: return "最早添加"
        case .recentlyPlayed: return "最近播放"
        case .leastRecentlyPlayed: return "最久没看"
        case .mostWatched: return "看得最多"
        case .leastWatched: return "看得最少"
        case .name: return "按名称"
        case .nameReversed: return "名称倒序"
        case .longest: return "时长最长"
        case .shortest: return "时长最短"
        case .largest: return "文件最大"
        case .smallest: return "文件最小"
        case .random: return "随机"
        }
    }

    /// 菜单里选中的那一行下面的小字：现在是哪个方向
    var hint: String {
        switch self {
        case .newest: return "新的在前，再点一次反过来"
        case .oldest: return "旧的在前，再点一次反过来"
        case .recentlyPlayed: return "刚看过的在前，再点一次反过来"
        case .leastRecentlyPlayed: return "最久没看的在前，再点一次反过来"
        case .mostWatched: return "多的在前，再点一次反过来"
        case .leastWatched: return "少的在前，再点一次反过来"
        case .name: return "从 A 到 Z，再点一次反过来"
        case .nameReversed: return "从 Z 到 A，再点一次反过来"
        case .longest: return "长的在前，再点一次反过来"
        case .shortest: return "短的在前，再点一次反过来"
        case .largest: return "大的在前，再点一次反过来"
        case .smallest: return "小的在前，再点一次反过来"
        case .random: return "再点一次重新洗"
        }
    }

    /// 是菜单里的哪一行
    var key: LibrarySortKey {
        LibrarySortKey.allCases.first { $0.orders.contains(self) } ?? .added
    }

    /// 点了菜单里的一行以后怎么排：点别的就换过去，点已经选中的就反过来。
    func choosing(_ key: LibrarySortKey) -> LibrarySortOrder {
        let orders = key.orders
        guard let index = orders.firstIndex(of: self) else { return orders[0] }
        return orders[(index + 1) % orders.count]
    }
}

/// 排序菜单里的一行（1.6）：按什么排。
enum LibrarySortKey: CaseIterable {
    case added
    case lastPlayed
    case watchCount
    case name
    case duration
    case size
    case random

    var title: String {
        switch self {
        case .added: return "添加时间"
        case .lastPlayed: return "上次播放"
        case .watchCount: return "看过次数"
        case .name: return "名称"
        case .duration: return "时长"
        case .size: return "文件大小"
        case .random: return "随机"
        }
    }

    /// 第一次点是前一个，再点是后一个
    var orders: [LibrarySortOrder] {
        switch self {
        case .added: return [.newest, .oldest]
        case .lastPlayed: return [.recentlyPlayed, .leastRecentlyPlayed]
        case .watchCount: return [.mostWatched, .leastWatched]
        case .name: return [.name, .nameReversed]
        case .duration: return [.longest, .shortest]
        case .size: return [.largest, .smallest]
        case .random: return [.random]
        }
    }
}

/// 自动隐藏短视频（1.6，代替 1.2 的「隐藏实况和短片」）：不到几分钟的不在首页显示，几分钟用户自己定。
struct ShortVideoRule: Equatable {
    static let defaultMinutes = 10
    static let minuteRange = 1...999

    /// 关掉以后多短的都显示；分钟数留着，再打开还是原来的
    var isOn: Bool
    private(set) var minutes: Int

    init(isOn: Bool = true, minutes: Int = defaultMinutes) {
        self.isOn = isOn
        self.minutes = Self.clamp(minutes)
    }

    mutating func setMinutes(_ value: Int) {
        minutes = Self.clamp(value)
    }

    /// 时长读不出来（0）的照常显示；正好 10 分钟的也显示。
    func hides(duration: Double) -> Bool {
        guard isOn, duration.isFinite, duration > 0 else { return false }
        return duration < Double(minutes) * 60
    }

    /// 用户手打的分钟数：只认数字，最多三位。空的、0 是 nil（还没打完，先不改）。
    static func minutes(typed text: String) -> Int? {
        guard let value = Int(digits(typed: text)), minuteRange.contains(value) else { return nil }
        return value
    }

    /// 输入框里留下的字：全角数字换成普通数字，别的去掉。
    static func digits(typed text: String) -> String {
        String(text.compactMap(\.wholeNumberValue).filter { (0...9).contains($0) }.map(String.init).joined().prefix(3))
    }

    private static func clamp(_ value: Int) -> Int {
        min(max(value, minuteRange.lowerBound), minuteRange.upperBound)
    }
}

/// 首页排序和过滤用到的一个视频的信息（App 里的 VideoItem 转过来，Core 里才能测试）。
struct LibraryEntry: Equatable {
    var id: String
    var title: String
    var duration: Double
    var size: Int64
    var added: Date
    /// 最后一次播放的时间；没播过是 nil
    var lastPlayed: Date?
    /// 看过几次（1.6）
    var watchCount = 0
}

enum LibraryArrange {
    /// 首页要显示的视频（按顺序）：去掉「不再显示」的和太短的，再排序。
    static func arrange(
        _ entries: [LibraryEntry],
        order: LibrarySortOrder,
        shortVideos: ShortVideoRule,
        hidden: Set<String>,
        shuffleSeed: Int = 0
    ) -> [LibraryEntry] {
        let visible = entries.filter { !hidden.contains($0.id) && !shortVideos.hides(duration: $0.duration) }
        return sort(visible, by: order, shuffleSeed: shuffleSeed)
    }

    /// 排序。比较不出先后时按「最新添加」，再按编号，保证每次刷新顺序都一样。
    /// 时长、大小读不出来的，没播过的（按上次播放排时），正着反着都排在最后。
    static func sort(_ entries: [LibraryEntry], by order: LibrarySortOrder, shuffleSeed: Int = 0) -> [LibraryEntry] {
        if order == .random { return shuffle(entries, seed: shuffleSeed) }
        return entries.sorted { a, b in
            switch order {
            case .newest, .random:
                break
            case .oldest:
                if a.added != b.added { return a.added < b.added }
            case .name, .nameReversed:
                let result = a.title.localizedStandardCompare(b.title)
                if result != .orderedSame { return (result == .orderedAscending) == (order == .name) }
            case .longest, .shortest:
                if let first = isFirst(known(a.duration), known(b.duration), bigFirst: order == .longest) { return first }
            case .largest, .smallest:
                if let first = isFirst(known(a.size), known(b.size), bigFirst: order == .largest) { return first }
            case .recentlyPlayed, .leastRecentlyPlayed:
                if let first = isFirst(a.lastPlayed, b.lastPlayed, bigFirst: order == .recentlyPlayed) { return first }
            case .mostWatched, .leastWatched:
                if a.watchCount != b.watchCount { return (a.watchCount > b.watchCount) == (order == .mostWatched) }
                // 次数一样：多的在前时刚看过的靠前，少的在前时最久没看的靠前；都没看过的按最新添加
                if a.watchCount > 0,
                   let first = isFirst(a.lastPlayed, b.lastPlayed, bigFirst: order == .mostWatched) { return first }
            }
            if a.added != b.added { return a.added > b.added }
            return a.id < b.id
        }
    }

    private static func known<Value: Comparable & Numeric>(_ value: Value) -> Value? {
        value > 0 ? value : nil
    }

    /// `a` 是不是排在 `b` 前面；分不出先后是 nil。没有数的一律排在有数的后面。
    private static func isFirst<Value: Comparable>(_ a: Value?, _ b: Value?, bigFirst: Bool) -> Bool? {
        switch (a, b) {
        case let (x?, y?): return x == y ? nil : (x > y) == bigFirst
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil): return nil
        }
    }

    /// 随机：同一个种子每次洗出来都一样（刷新、重开 App 顺序不变），新加的视频插进来也不打乱别的。
    private static func shuffle(_ entries: [LibraryEntry], seed: Int) -> [LibraryEntry] {
        entries
            .map { (key: shuffleKey(id: $0.id, seed: seed), entry: $0) }
            .sorted { ($0.key, $0.entry.id) < ($1.key, $1.entry.id) }
            .map(\.entry)
    }

    private static func shuffleKey(id: String, seed: Int) -> UInt64 {
        // 编号只差最后一两个字的，指纹也很接近：再搅几下，不然同一个文件夹的会挤在一起
        var key = Fingerprint.hash("\(seed)|\(id)")
        key = (key ^ (key >> 30)) &* 0xbf58_476d_1ce4_e5b9
        key = (key ^ (key >> 27)) &* 0x94d0_49bb_1331_11eb
        return key ^ (key >> 31)
    }

    /// 全选 / 取消全选：已经全选了就清空，否则选上全部。
    static func toggleAll(selected: Set<String>, visible: [String]) -> Set<String> {
        let all = Set(visible)
        return all.isSubset(of: selected) ? [] : all
    }
}

/// 从别的 App 分享进来、或者导入的文件，在 Nyx 文件夹里重名时换个名字：「片子 2.mp4」「片子 3.mp4」……
enum ImportNaming {
    static func uniqueName(for fileName: String, existing: Set<String>) -> String {
        guard existing.contains(fileName) else { return fileName }
        let ns = fileName as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            if !existing.contains(candidate) { return candidate }
            index += 1
        }
    }
}

/// 缩略图磁盘缓存的文件名：用编号、大小、时长算一个稳定的指纹（FNV-1a 64 位）。
/// 视频换了（同名但大小变了）就会重新挑。
enum ThumbnailKey {
    static let version = "v2"

    static func fileName(id: String, size: Int64, duration: Double) -> String {
        hash("\(version)|\(id)|\(size)|\(Int((duration * 10).rounded()))") + ".jpg"
    }

    /// 1.3.2：用户自己选的封面的文件名。和自动挑的分开，也不带 `version`：
    /// 以后改自动挑选的算法（`version` 加一）时，用户选过的封面不能跟着丢。
    static func choiceFileName(id: String, size: Int64, duration: Double) -> String {
        "pick-" + hash("pick|\(id)|\(size)|\(Int((duration * 10).rounded()))") + ".jpg"
    }

    private static func hash(_ text: String) -> String {
        String(Fingerprint.hash(text), radix: 16)
    }
}

/// FNV-1a 64 位：同样的字每次算出来都一样（系统自带的 `hashValue` 每次开 App 都变，不能用来存）。
enum Fingerprint {
    static func hash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
