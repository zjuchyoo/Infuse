import Foundation

/// 亮度 0% ～ 200%：0～100% 是屏幕亮度；超过 100% 时屏幕保持最亮，多出来的部分是「画面增亮」。
enum BrightnessLevel {
    static let screenMax = 100
    static let boostedMax = 200
    /// 手指每往上滑 1pt 增加的百分比。安卓版是每像素 0.05%，按手机屏幕密度折算约每 pt 0.15%，
    /// 横屏时从下滑到上约变化 65%。
    static let percentPerPoint = 0.15

    /// 手势：`start` 是按下时的总亮度，`dragUp` 是手指往上移动的距离（pt，往下为负）。
    static func total(start: Int, dragUp: Double, maxTotal: Int) -> Int {
        let value = start + Int(dragUp * percentPerPoint)
        return min(max(value, 0), maxTotal)
    }

    /// 屏幕亮度（0～1）
    static func screenBrightness(total: Int) -> Double {
        Double(min(max(total, 0), screenMax)) / Double(screenMax)
    }

    /// 画面增亮强度（0～1），200% 时为 1。
    static func boostStrength(total: Int) -> Double {
        Double(min(max(total - screenMax, 0), screenMax)) / Double(screenMax)
    }

    /// 由当前屏幕亮度（0～1）和增亮强度算出总亮度百分比。
    static func total(screenBrightness: Double, boostStrength: Double) -> Int {
        if boostStrength > 0 {
            return screenMax + Int((min(boostStrength, 1) * Double(screenMax)).rounded())
        }
        return Int((min(max(screenBrightness, 0), 1) * Double(screenMax)).rounded())
    }
}

/// 画面增亮的颜色曲线（照搬安卓 BrightnessBoost 的着色器）：
/// 在线性光里做曝光增益（200% 时 ×4），黑色保持黑色；再用「肩部」把高光平滑地压到 1 以下，不会过曝成一片白。
/// 安卓版第一版用伽马提亮，用户反馈「只是变白了，亮度没怎么变」，所以不能改回伽马。
enum BrightnessBoost {
    static func toLinear(_ value: Double) -> Double {
        pow(max(value, 0), 2.2)
    }

    static func toGamma(_ value: Double) -> Double {
        pow(max(value, 0), 1 / 2.2)
    }

    /// 膝点以下原样保留，以上平滑地逼近 1。
    static func shoulder(_ value: Double, knee: Double) -> Double {
        if value <= knee { return value }
        let range = max(1 - knee, 0.0001)
        return knee + range * (1 - exp(-(value - knee) / range))
    }

    /// 输入、输出都是普通的 sRGB 颜色值（0～1）。`strength`：0（不增亮）～ 1（200%）。
    static func apply(red: Double, green: Double, blue: Double, strength: Double) -> (red: Double, green: Double, blue: Double) {
        let s = min(max(strength, 0), 1)
        let gain = 1 + 3 * s
        var r = toLinear(red) * gain
        var g = toLinear(green) * gain
        var b = toLinear(blue) * gain
        // 稍微加一点饱和度，免得提亮后发灰。
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let saturation = 1 + 0.15 * s
        r = max(luma + (r - luma) * saturation, 0)
        g = max(luma + (g - luma) * saturation, 0)
        b = max(luma + (b - luma) * saturation, 0)
        let knee = 1 - 0.6 * s
        return (
            toGamma(shoulder(r, knee: knee)),
            toGamma(shoulder(g, knee: knee)),
            toGamma(shoulder(b, knee: knee))
        )
    }

    /// 生成 Core Image 颜色立方体（CIColorCubeWithColorSpace）用的查找表：
    /// `dimension`³ 个点，每个点 RGBA 四个 Float，红色变化最快、其次绿色、最后蓝色。
    static func cube(strength: Double, dimension: Int) -> [Float] {
        let n = max(dimension, 2)
        var data = [Float](repeating: 0, count: n * n * n * 4)
        let step = 1 / Double(n - 1)
        var index = 0
        for blue in 0..<n {
            for green in 0..<n {
                for red in 0..<n {
                    let out = apply(
                        red: Double(red) * step,
                        green: Double(green) * step,
                        blue: Double(blue) * step,
                        strength: strength
                    )
                    data[index] = Float(out.red)
                    data[index + 1] = Float(out.green)
                    data[index + 2] = Float(out.blue)
                    data[index + 3] = 1
                    index += 4
                }
            }
        }
        return data
    }
}
