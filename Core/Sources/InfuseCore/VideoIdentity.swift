import Foundation

/// 认出「是不是同一个视频」（1.6）。
///
/// 视频的编号就是它放在哪、叫什么，改名或挪文件夹以后编号就变了，进度、次数都会跟丢。
/// 内容没变的话，文件大小（精确到字节）和时长不会变，就靠这两样认。
struct VideoIdentity: Codable, Equatable {
    var size: Int64
    var duration: Double

    /// 大小或时长读不出来的，没法认
    var isUsable: Bool { size > 0 && duration > 0 }

    func isSame(as other: VideoIdentity) -> Bool {
        size == other.size && abs(duration - other.duration) < 1
    }
}

enum MovedVideos {
    struct Entry: Equatable {
        var id: String
        var identity: VideoIdentity

        fileprivate var fileName: String { (id as NSString).lastPathComponent }
    }

    /// 清单里少了几个、又多了几个：找出其实是改了名、挪了地方的。返回「新编号 → 旧编号」，一个旧的最多配一个新的。
    ///
    /// 同一个视频存了好几份时会有好几个一样大的：文件名没变的先配（整个文件夹改名、挪地方就是这样），
    /// 剩下的按 `lost` 的顺序配（反正内容一样，配给哪个都不会错）。
    static func pair(lost: [Entry], fresh: [Entry]) -> [String: String] {
        var left = Dictionary(grouping: lost.filter(\.identity.isUsable), by: \.identity.size)
        var result: [String: String] = [:]
        for sameName in [true, false] {
            for new in fresh where new.identity.isUsable && result[new.id] == nil {
                guard let index = left[new.identity.size]?.firstIndex(where: {
                    $0.identity.isSame(as: new.identity) && (!sameName || $0.fileName == new.fileName)
                }) else { continue }
                result[new.id] = left[new.identity.size]?.remove(at: index).id
            }
        }
        return result
    }
}
