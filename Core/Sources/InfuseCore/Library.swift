import Foundation

/// 首页的排序方式（1.2）。rawValue 存进设置，不要改。
enum LibrarySortOrder: String, CaseIterable, Codable {
    case newest
    case oldest
    case name
    case longest
    case largest
    case recentlyPlayed

    /// 菜单里显示的名字
    var title: String {
        switch self {
        case .newest: return "最新添加"
        case .oldest: return "最早添加"
        case .name: return "名称"
        case .longest: return "时长（长的在前）"
        case .largest: return "文件大小（大的在前）"
        case .recentlyPlayed: return "最近播放"
        }
    }
}

/// 「隐藏实况和短片」的门槛（1.2）。实况照片存成的视频一般只有 2～3 秒。
enum ShortClipFilter: Int, CaseIterable, Codable {
    case off = 0
    case under5 = 5
    case under10 = 10
    case under30 = 30
    case under60 = 60
    case under180 = 180

    /// 短于这个秒数的视频不显示；0 表示都显示。
    var seconds: Double { Double(rawValue) }

    var title: String {
        switch self {
        case .off: return "都显示"
        case .under5: return "隐藏 5 秒以内的"
        case .under10: return "隐藏 10 秒以内的"
        case .under30: return "隐藏 30 秒以内的"
        case .under60: return "隐藏 1 分钟以内的"
        case .under180: return "隐藏 3 分钟以内的"
        }
    }

    /// 默认藏掉 5 秒以内的：实况照片存成的视频、误触录下的几秒钟。
    static let `default` = ShortClipFilter.under5

    /// 时长读不出来（0）的不算短片，照常显示。
    func hides(duration: Double) -> Bool {
        guard self != .off, duration.isFinite, duration > 0 else { return false }
        return duration < seconds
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
}

enum LibraryArrange {
    /// 首页要显示的视频（按顺序）：去掉「不再显示」的和短片，再排序。
    static func arrange(
        _ entries: [LibraryEntry],
        order: LibrarySortOrder,
        shortClips: ShortClipFilter,
        hidden: Set<String>
    ) -> [LibraryEntry] {
        let visible = entries.filter { !hidden.contains($0.id) && !shortClips.hides(duration: $0.duration) }
        return sort(visible, by: order)
    }

    /// 排序。比较不出先后时按「最新添加」，再按编号，保证每次刷新顺序都一样。
    static func sort(_ entries: [LibraryEntry], by order: LibrarySortOrder) -> [LibraryEntry] {
        entries.sorted { a, b in
            switch order {
            case .newest:
                break
            case .oldest:
                if a.added != b.added { return a.added < b.added }
            case .name:
                let result = a.title.localizedStandardCompare(b.title)
                if result != .orderedSame { return result == .orderedAscending }
            case .longest:
                if a.duration != b.duration { return a.duration > b.duration }
            case .largest:
                if a.size != b.size { return a.size > b.size }
            case .recentlyPlayed:
                switch (a.lastPlayed, b.lastPlayed) {
                case let (x?, y?) where x != y: return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                default: break
                }
            }
            if a.added != b.added { return a.added > b.added }
            return a.id < b.id
        }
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
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
