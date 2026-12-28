import UIKit

/// 记录员：谁弹出、谁收起、手指点在哪、首页什么时候重画，都写进 NYX_LOG 指的文件（模拟器里的程序能直接写 Mac 上的文件）。
@MainActor
final class Spy: NSObject {
    static let shared = Spy()
    nonisolated static let path = ProcessInfo.processInfo.environment["NYX_LOG"]
    private var last = ""
    private var link: CADisplayLink?

    nonisolated static func note(_ text: String) {
        guard let path else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "\(formatter.string(from: Date())) \(text)\n"
        if let file = FileHandle(forWritingAtPath: path) {
            file.seekToEndOfFile()
            file.write(Data(line.utf8))
            try? file.close()
        } else {
            try? line.write(toFile: path, atomically: false, encoding: .utf8)
        }
    }

    /// 是谁叫的：调用栈里前几个系统函数的名字
    nonisolated static func callers(_ count: Int = 14) -> String {
        Thread.callStackSymbols.dropFirst(2).prefix(count).map { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            return parts.count > 3 ? "\(parts[1]):\(parts[3...].joined(separator: " ").prefix(90))" : line
        }.joined(separator: "\n        ")
    }

    func install() {
        Self.swap(UIViewController.self, "presentViewController:animated:completion:", #selector(UIViewController.spy_present(_:animated:completion:)))
        Self.swap(UIViewController.self, "dismissViewControllerAnimated:completion:", #selector(UIViewController.spy_dismiss(animated:completion:)))
        Self.swap(UIWindow.self, "sendEvent:", #selector(UIWindow.spy_sendEvent(_:)))
        Self.swap(UIContextMenuInteraction.self, "dismissMenu", #selector(UIContextMenuInteraction.spy_dismissMenu))
        Self.swap(UIButton.self, "setMenu:", #selector(UIButton.spy_setMenu(_:)))
        let link = CADisplayLink(target: self, selector: #selector(look))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private static func swap(_ type: AnyClass, _ old: String, _ new: Selector) {
        guard let a = class_getInstanceMethod(type, NSSelectorFromString(old)), let b = class_getInstanceMethod(type, new) else {
            note("换不了 \(type) \(old)")
            return
        }
        // 只在父类里有的方法，先加到自己身上，免得改了父类
        if class_addMethod(type, NSSelectorFromString(old), method_getImplementation(b), method_getTypeEncoding(b)) {
            class_replaceMethod(type, new, method_getImplementation(a), method_getTypeEncoding(a))
        } else {
            method_exchangeImplementations(a, b)
        }
    }

    /// 每一帧看一眼现在弹着什么，变了就记
    @objc private func look() {
        var parts: [String] = []
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                var chain: [String] = []
                var top = window.rootViewController
                while let next = top?.presentedViewController {
                    chain.append("\(type(of: next))\(next.isBeingPresented ? "+" : "")\(next.isBeingDismissed ? "-" : "")")
                    top = next
                }
                var found: [String] = []
                func search(_ view: UIView, _ depth: Int) {
                    let name = "\(type(of: view))"
                    if name.contains("ContextMenu") || name.contains("Popover") { found.append(name); return }
                    if depth < 5 { view.subviews.forEach { search($0, depth + 1) } }
                }
                search(window, 0)
                if !chain.isEmpty || !found.isEmpty {
                    parts.append("\(type(of: window)) 弹着[\(chain.joined(separator: ">"))] 菜单[\(Set(found).sorted().joined(separator: ","))]")
                }
            }
        }
        let now = parts.isEmpty ? "什么都没弹" : parts.joined(separator: "；")
        if now != last {
            last = now
            Self.note("看到：\(now)")
        }
    }
}

extension UIViewController {
    private var spyName: String { "\(type(of: self))" }

    @objc func spy_present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)?) {
        let busy = presentedViewController.map { "\(type(of: $0))\($0.isBeingDismissed ? "（正在收）" : "")" } ?? "没有"
        Spy.note("要弹出 \(type(of: controller))，由 \(type(of: self))；它已经弹着：\(busy)；样式 \(controller.modalPresentationStyle.rawValue)")
        spy_present(controller, animated: animated, completion: completion)
        let after = presentedViewController.map { "\(type(of: $0))" } ?? "没有"
        Spy.note("  弹完看：\(after)")
        if let popover = controller.popoverPresentationController {
            Spy.note("  气泡挂在 \(popover.sourceView.map { "\(type(of: $0)) \($0.bounds)" } ?? "没有") 的 \(popover.sourceRect)")
        }
    }

    @objc func spy_dismiss(animated: Bool, completion: (() -> Void)?) {
        Spy.note("要收起，由 \(type(of: self))；它弹着：\(presentedViewController.map { "\(type(of: $0))" } ?? "没有")\n        \(Spy.callers())")
        spy_dismiss(animated: animated, completion: completion)
    }
}

extension UIWindow {
    @objc func spy_sendEvent(_ event: UIEvent) {
        for touch in event.allTouches ?? [] where touch.phase == .began || touch.phase == .ended || touch.phase == .cancelled {
            let point = touch.location(in: nil)
            let phase = touch.phase == .began ? "按下" : touch.phase == .ended ? "抬起" : "被取消"
            Spy.note("手指\(phase) (\(Int(point.x)), \(Int(point.y))) 落在 \(touch.view.map { "\(type(of: $0))" } ?? "没有")，窗口 \(type(of: self))")
        }
        spy_sendEvent(event)
    }
}

extension UIContextMenuInteraction {
    @objc func spy_dismissMenu() {
        Spy.note("菜单被叫收起\n        \(Spy.callers())")
        spy_dismissMenu()
    }
}

extension UIButton {
    @objc func spy_setMenu(_ menu: UIMenu?) {
        Spy.note("按钮换菜单：\(accessibilityIdentifier ?? accessibilityLabel ?? "-")，\(menu?.children.count ?? 0) 项")
        spy_setMenu(menu)
    }
}
