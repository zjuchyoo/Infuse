import SwiftUI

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

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }
}
