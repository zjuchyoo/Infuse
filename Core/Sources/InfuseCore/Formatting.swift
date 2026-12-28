import Foundation

/// 时长：1:02:03、4:05、0:09。和安卓版一样，不足一秒的部分直接舍去。
enum TimeFormat {
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours):\(twoDigits(minutes)):\(twoDigits(secs))"
        }
        return "\(minutes):\(twoDigits(secs))"
    }

    /// 拖动时显示的变化量：+0:12、-1:05。
    static func delta(_ seconds: Double) -> String {
        (seconds < 0 ? "-" : "+") + clock(abs(seconds))
    }

    /// 一共看了多久（1.6）：35 秒、41 分钟、1 小时 12 分钟。
    static func spoken(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 秒" }
        let total = Int(seconds)
        if total < 60 { return "\(total) 秒" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours == 0 { return "\(minutes) 分钟" }
        return minutes == 0 ? "\(hours) 小时" : "\(hours) 小时 \(minutes) 分钟"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

/// 文件大小：1.2 GB、820 MB、96 KB。规则和安卓版相同。
enum SizeFormat {
    static func string(bytes: Int64) -> String? {
        if bytes <= 0 { return nil }
        if bytes >= 1_000_000_000 {
            return String(format: "%.1f GB", Double(bytes) / 1_073_741_824.0)
        }
        if bytes >= 1_000_000 {
            return "\(bytes / 1_048_576) MB"
        }
        return "\(max(bytes / 1024, 1)) KB"
    }
}

/// 清晰度标签。按短边算，竖着拍的视频也能认对。规则和安卓版相同。
enum ResolutionLabel {
    static func label(width: Int, height: Int) -> String? {
        let shortSide = min(width, height)
        switch shortSide {
        case ...0: return nil
        case 2100...: return "4K"
        case 1400...: return "2K"
        case 1000...: return "1080p"
        case 700...: return "720p"
        case 460...: return "480p"
        default: return "\(shortSide)p"
        }
    }
}
