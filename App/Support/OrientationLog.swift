#if DEBUG
import QuartzCore
import SwiftUI
import UIKit

/// 只在界面自动测试（Debug 编译）里用：每一帧看一次界面方向，记下每次变化。
///
/// 1.3.7：用户说从播放页回首页时屏幕「横竖屏快速变化几次」。界面测试读一次界面要好几秒，
/// 看不到一闪而过的转动，所以由 App 自己逐帧记下来，首页探针 `home.orientLog` 把整串交给测试数。
/// 记法：P 竖屏、L / R 两种横屏，`@秒数` 是 App 启动后的时间；`close`、`pipHide`、`dismissed` 是播放界面的事件；
/// `d1`～`d6` 是系统报的手机方向（`UIDeviceOrientation` 的数值：1 竖、3 / 4 横、5 / 6 平放）。
@MainActor
final class OrientationLog: NSObject, ObservableObject {
    static let shared = OrientationLog()

    @Published private(set) var text = ""
    private var last: String?
    private var lastDevice: UIDeviceOrientation?
    private var link: CADisplayLink?
    private let start = CACurrentMediaTime()

    func startIfNeeded() {
        guard link == nil else { return }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func mark(_ event: String) {
        append(event)
    }

    @objc private func tick() {
        ScrollRecorder.shared.tick()
        let device = UIDevice.current.orientation
        if device != lastDevice {
            lastDevice = device
            append("d\(device.rawValue)")
        }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let value: String
        switch scene.interfaceOrientation {
        case .portrait: value = "P"
        case .portraitUpsideDown: value = "U"
        case .landscapeLeft: value = "L"
        case .landscapeRight: value = "R"
        default: value = "?"
        }
        guard value != last else { return }
        last = value
        append(value)
    }

    private func append(_ item: String) {
        let entry = item + String(format: "@%.2f", CACurrentMediaTime() - start)
        ScrollRecorder.shared.note(item)
        text = text.isEmpty ? entry : text + " " + entry
        NSLog("Nyx 方向记录：%@", entry)
    }
}

/// 首页上看不见的探针：把方向记录给界面测试读。
struct OrientationLogProbe: View {
    @ObservedObject private var log = OrientationLog.shared

    var body: some View {
        Color.clear
            .frame(width: 2, height: 2)
            .accessibilityElement()
            .accessibilityLabel(log.text.isEmpty ? "-" : log.text)
            .accessibilityIdentifier("home.orientLog")
            .onAppear { log.startIfNeeded() }
    }
}
#endif
