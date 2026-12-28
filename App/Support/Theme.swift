import SwiftUI
import UIKit

/// 配色沿用安卓版（InfuseColors）。
enum Palette {
    static let background = Color(hex: 0x0B0B0E)
    static let surface = Color(hex: 0x17171C)
    static let surfaceHigh = Color(hex: 0x222229)
    static let text = Color(hex: 0xF3F3F5)
    static let muted = Color(hex: 0x9C9CA6)
    static let orange = Color(hex: 0xFF7A12)
    static let orangeDeep = Color(hex: 0xFF4D00)
    static let orangeLight = Color(hex: 0xFFA21A)
    static let danger = Color(hex: 0xFF453A)

    // 1.3.1 首页美化
    /// 卡片、按钮外面那圈很细的亮边
    static let hairline = Color.white.opacity(0.08)
    /// 夜空背景顶部那层带一点紫的深蓝
    static let nightTop = Color(hex: 0x15131F)
    /// 「未看」小标签上的深色字
    static let chipText = Color(hex: 0x1A0E00)
    /// 橙色渐变（进度条、小标签、月亮）
    static let warmGradient = LinearGradient(
        colors: [orangeDeep, orangeLight],
        startPoint: .leading,
        endPoint: .trailing
    )
}

/// 1.3.1 首页背景：深色夜空。顶上一层很淡的紫蓝，右上角一点暖橙色的光，再撒几颗很淡的星星。
/// 整体还是接近纯黑，不抢视频封面的颜色。
struct NightBackground: View {
    var body: some View {
        ZStack {
            Palette.background
            LinearGradient(
                colors: [Palette.nightTop, Palette.background],
                startPoint: .top,
                endPoint: UnitPoint(x: 0.5, y: 0.45)
            )
            RadialGradient(
                colors: [Palette.orange.opacity(0.16), Palette.orange.opacity(0)],
                center: UnitPoint(x: 0.92, y: -0.04),
                startRadius: 0,
                endRadius: 360
            )
            Starfield()
                .mask(
                    LinearGradient(
                        colors: [.white, .white.opacity(0)],
                        startPoint: .top,
                        endPoint: UnitPoint(x: 0.5, y: 0.32)
                    )
                )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// 固定位置的几十颗小星星（每次画的都一样，不闪不动）。
private struct Starfield: View {
    var body: some View {
        Canvas { context, size in
            var seed: UInt64 = 0x4E59_5821
            func next() -> Double {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Double(seed >> 33) / Double(1 << 31)
            }
            for _ in 0..<46 {
                let point = CGPoint(x: next() * size.width, y: next() * min(size.height, 360))
                let radius = 0.5 + next() * 0.9
                let alpha = 0.15 + next() * 0.4
                let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(alpha)))
            }
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// 播放界面（UIKit）用的同一套颜色。
enum UIPalette {
    static let orange = UIColor(hex: 0xFF7A12)
    static let orangeDeep = UIColor(hex: 0xFF4D00)
    static let orangeLight = UIColor(hex: 0xFFA21A)
    /// 精调小标签上的深色字
    static let chipText = UIColor(hex: 0x1A0E00)
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    /// 是不是巨魔（TrollStore）版：编译时填的（project.yml 的 NYX_EDITION），自签版是空的。
    static var isTrollStore: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NyxEdition") as? String == "TrollStore"
    }
}
