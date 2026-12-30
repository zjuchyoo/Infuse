#if DEBUG
import QuartzCore
import UIKit

/// 临时试验（查清就删）：逐帧看首页那个列表滚到哪、内容多高、多宽，变了就写一行到「文件」里的 scroll-log.txt；
/// 不是手指滑的时候，位置、内容、大小每被改一次也记一笔，写明是主线程的第几轮（同一轮里改的，屏幕上看不见中间的样子）。
/// 编译前由 tools/scroll-lab/patch.py 拷进 App，正式代码里没有它。
@MainActor
final class ScrollRecorder {
    static let shared = ScrollRecorder()
    private weak var scroll: UIScrollView?
    private var watching: [NSKeyValueObservation] = []
    private var last = "", lastChange = "", lastShown = ""
    private var round = 0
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
        let label = arguments.firstIndex(of: "-labKeeper").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        write("======== \(label ?? "没写名字")")
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.round += 1 }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        // 系统在每轮睡觉前把画面交上去（顺序 2000000）。紧跟在它后面看一眼：这时列表在哪，屏幕上就是哪
        let shown = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.shown() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), shown, .commonModes)
    }

    private func shown() {
        guard let scroll, scroll.window != nil, !scroll.isTracking, !scroll.isDecelerating else { return }
        let text = String(format: "y=%.0f 大小=%.0fx%.0f 内容高=%.0f", scroll.contentOffset.y, scroll.bounds.width, scroll.bounds.height, scroll.contentSize.height)
        guard text != lastShown else { return }
        lastShown = text
        note("★上屏：\(text)")
    }

    func note(_ text: String) { write("-- " + text) }

    func tick() {
        if scroll == nil {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            scroll = windows.compactMap { $0.rootViewController?.view }.compactMap(Self.find).first
            if let scroll { watch(scroll) }
        }
        guard let scroll else { return }
        let text = String(
            format: "y=%.0f 内容高=%.0f 屏幕=%.0fx%.0f 上下留白=%.0f/%.0f（自己写的 %.0f，规矩 %ld） 窗口顶上=%.0f 状态栏%@ %@%@",
            scroll.contentOffset.y, scroll.contentSize.height, scroll.bounds.width, scroll.bounds.height,
            scroll.adjustedContentInset.top, scroll.adjustedContentInset.bottom,
            scroll.contentInset.top, scroll.contentInsetAdjustmentBehavior.rawValue,
            scroll.window?.safeAreaInsets.top ?? -1,
            scroll.window?.windowScene?.statusBarManager?.isStatusBarHidden == true ? "藏着" : "露着",
            scroll.window == nil ? "不在屏幕上" : "在屏幕上",
            scroll.isTracking || scroll.isDecelerating ? " 手指滑的" : ""
        )
        guard text != last else { return }
        last = text
        write(text)
    }

    private func watch(_ scroll: UIScrollView) {
        watching = [
            scroll.observe(\.contentOffset) { [weak self] scroll, _ in MainActor.assumeIsolated { self?.changed("位置", scroll) } },
            scroll.observe(\.contentSize) { [weak self] scroll, _ in MainActor.assumeIsolated { self?.changed("内容", scroll) } },
            scroll.observe(\.frame) { [weak self] scroll, _ in MainActor.assumeIsolated { self?.changed("外框", scroll) } },
            scroll.observe(\.bounds) { [weak self] scroll, _ in MainActor.assumeIsolated { self?.changed("里框", scroll) } },
        ]
    }

    private func changed(_ what: String, _ scroll: UIScrollView) {
        guard !scroll.isTracking, !scroll.isDecelerating else { return }
        let text = String(
            format: "y=%.0f 内容=%.0fx%.0f 大小=%.0fx%.0f 留白=%.0f",
            scroll.contentOffset.y, scroll.contentSize.width, scroll.contentSize.height,
            scroll.bounds.width, scroll.bounds.height, scroll.adjustedContentInset.top
        )
        guard text != lastChange else { return }
        lastChange = text
        note("第 \(round) 轮改了\(what)：\(text)")
    }

    private func write(_ text: String) {
        handle?.write(Data((String(format: "%8.3f ", CACurrentMediaTime() - start) + text + "\n").utf8))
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
