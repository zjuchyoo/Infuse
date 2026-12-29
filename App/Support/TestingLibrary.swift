#if DEBUG
import Foundation

/// 只在界面自动测试（Debug 编译）里用：启动参数 -uiTestingManyVideos 让首页多出 40 个视频，列表才滚得起来。
///
/// 用的是同样两个测试视频文件，编号、名字、时长、添加时间各不一样：「第 01 个」最新、1 分钟，「第 40 个」最旧、40 分钟。
/// 后 20 个写成以前看过 1 次（编号越大看得越早），和用了一阵子的首页差不多：有看过的，有没看过的。
@MainActor
enum TestingLibrary {
    private static let isOn = ProcessInfo.processInfo.arguments.contains("-uiTestingManyVideos")

    static func extraVideos(from files: [VideoItem]) -> [VideoItem] {
        guard isOn, !files.isEmpty else { return [] }
        let sources = files.sorted { $0.title < $1.title }
        let now = Date()
        return (1...40).map { number in
            let source = sources[number % sources.count]
            let item = VideoItem(
                id: "testing:\(number)",
                source: source.source,
                origin: source.origin,
                title: String(format: "第 %02d 个", number),
                duration: Double(number) * 60,
                pixelWidth: source.pixelWidth,
                pixelHeight: source.pixelHeight,
                fileSize: source.fileSize + Int64(number),
                addedDate: now.addingTimeInterval(-86_400 * Double(number))
            )
            if number > 20 {
                PlaybackStore.shared.pretendWatched(item, at: now.addingTimeInterval(-3_600 * Double(number)))
            }
            return item
        }
    }
}
#endif
