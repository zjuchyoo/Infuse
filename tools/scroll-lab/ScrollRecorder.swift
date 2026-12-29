#if DEBUG
import QuartzCore
import UIKit

/// 临时试验（查清就删）：逐帧看首页那个列表滚到哪、内容多高、多宽，变了就写一行到「文件」里的 scroll-log.txt。
/// 编译前由 tools/scroll-lab/patch.py 拷进 App，正式代码里没有它。
@MainActor
final class ScrollRecorder {
    static let shared = ScrollRecorder()
    private weak var scroll: UIScrollView?
    private var last = ""
    private let start = CACurrentMediaTime()
    private let handle: FileHandle?

    private init() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("scroll-log.txt")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        let arguments = ProcessInfo.processInfo.arguments
        let label = arguments.firstIndex(of: "-uiTestingLabel").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        write("======== \(label ?? "没写名字")")
    }

    func note(_ text: String) { write("-- " + text) }

    func tick() {
        if scroll == nil {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            scroll = windows.compactMap { $0.rootViewController?.view }.compactMap(Self.find).first
        }
        guard let scroll else { return }
        let text = String(
            format: "y=%.0f 内容高=%.0f 屏幕=%.0fx%.0f 上下留白=%.0f/%.0f %@%@",
            scroll.contentOffset.y, scroll.contentSize.height, scroll.bounds.width, scroll.bounds.height,
            scroll.adjustedContentInset.top, scroll.adjustedContentInset.bottom,
            scroll.window == nil ? "不在屏幕上" : "在屏幕上",
            scroll.isTracking || scroll.isDecelerating ? " 手指滑的" : ""
        )
        guard text != last else { return }
        last = text
        write(text)
    }

    private func write(_ text: String) {
        handle?.write(Data((String(format: "%7.2f ", CACurrentMediaTime() - start) + text + "\n").utf8))
    }

    private static func find(_ view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for child in view.subviews {
            if let found = find(child) { return found }
        }
        return nil
    }
}
#endif
