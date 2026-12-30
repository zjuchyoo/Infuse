#if DEBUG
import Foundation

/// 只在界面自动测试（Debug 编译）里用：首页多出一批视频，列表才滚得起来。
/// 启动参数 -uiTestingManyVideos 多 40 个，1 分钟到 40 分钟各一个；-uiTestingHugeLibrary 多 120 个，有的毛病要滚得很靠下才有。
///
/// 用的是同样两个测试视频文件，编号、名字、添加时间各不一样，「第 01 个」最新。
/// 最后 20 个写成以前看过 1 次（编号越大看得越早），和用了一阵子的首页差不多：有看过的，有没看过的。
@MainActor
enum TestingLibrary {
    private static let count: Int = {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiTestingHugeLibrary") { return 120 }
        return arguments.contains("-uiTestingManyVideos") ? 40 : 0
    }()

    static func extraVideos(from files: [VideoItem]) -> [VideoItem] {
        guard count > 0, !files.isEmpty else { return [] }
        let sources = files.sorted { $0.title < $1.title }
        let now = Date()
        return (1...count).map { number in
            let source = sources[number % sources.count]
            let item = VideoItem(
                id: "testing:\(number)",
                source: source.source,
                origin: source.origin,
                title: String(format: "第 %02d 个", number),
                // 120 个的那种写真的时长：写长了，封面截不到画面，一直是灰的
                duration: count > 40 ? source.duration : Double(number) * 60,
                pixelWidth: source.pixelWidth,
                pixelHeight: source.pixelHeight,
                fileSize: source.fileSize + Int64(number),
                addedDate: now.addingTimeInterval(-86_400 * Double(number))
            )
            if number > count - 20 {
                PlaybackStore.shared.pretendWatched(item, at: now.addingTimeInterval(-3_600 * Double(number)))
            }
            return item
        }
    }
}
#endif
