#if DEBUG
import SwiftUI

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

/// 界面自动测试用：首页滚到哪里了（顶上那块离屏幕顶多远），变化大的都记下来，看得出是什么时候跳的。
@MainActor
final class HomeScrollLog: ObservableObject {
    static let shared = HomeScrollLog()

    @Published private(set) var text = "-"
    private var last: CGFloat?
    private let start = Date()

    func report(_ offset: CGFloat) {
        if let last, abs(offset - last) < 30 { return }
        last = offset
        text += String(format: " %.0f@%.2f", offset, Date().timeIntervalSince(start))
    }
}

/// 首页上看不见的探针：把滚动记录给界面测试读。
struct HomeScrollProbe: View {
    @ObservedObject private var log = HomeScrollLog.shared

    var body: some View {
        Color.clear
            .frame(width: 2, height: 2)
            .accessibilityElement()
            .accessibilityLabel(log.text)
            .accessibilityIdentifier("home.scrollLog")
    }
}
#endif
