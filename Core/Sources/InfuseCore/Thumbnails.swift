import Foundation

/// 智能缩略图（1.2）：从视频里取几帧候选画面，给每帧打分，挑最「像样」的一帧当封面。
///
/// 要躲开的：片头片尾的黑屏、白屏、淡入淡出、纯色字幕卡、糊成一片的转场。
/// 打分只看缩得很小（约 64×36）的画面，几毫秒就能算完。
enum ThumbnailPicker {
    /// 候选画面的时间点（秒）。避开开头和结尾（片头、片尾字幕），在中间均匀取 `count` 个。
    static func candidateTimes(duration: Double, count: Int = 8) -> [Double] {
        guard duration.isFinite, duration > 0, count > 0 else { return [1] }
        // 很短的视频（实况、几秒的片段）几乎没有片头片尾，取得宽一些。
        let (start, end): (Double, Double) = duration < 20 ? (0.15, 0.85) : (0.08, 0.72)
        if count == 1 { return [duration * (start + end) / 2] }
        return (0..<count).map { index in
            let fraction = start + (end - start) * Double(index) / Double(count - 1)
            return duration * fraction
        }
    }

    /// 1.3.2「重选缩略图」给用户挑的候选时间点（秒）。
    ///
    /// 比自动挑的范围宽（整段的 3%～95%），每批 `count` 张。第 0 批每张落在各自一格的正中间；
    /// 「换一批」（`batch` 加一）把每张挪到格子里别的位置（前 1/4、后 1/4、最前、最后），取到上一批之间的画面。
    /// 4 批之后从头再来。结果从小到大，不会超出视频长度。
    static func choiceTimes(duration: Double, count: Int = 12, batch: Int = 0) -> [Double] {
        guard duration.isFinite, duration > 0, count > 0 else { return [0] }
        let start = 0.03, end = 0.95
        let phases = [0.5, 0.25, 0.75, 0.0]
        let phase = phases[((batch % phases.count) + phases.count) % phases.count]
        let cell = (end - start) / Double(count)
        let last = max(duration - 0.05, 0)
        return (0..<count).map { index in
            min(duration * (start + cell * (Double(index) + phase)), last)
        }
    }

    /// 两张候选画面是不是同一帧（关键帧稀疏的视频，挨得近的时间点会取到同一帧，只显示一张）。
    static func isSameFrame(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) < 0.04
    }

    /// 一帧的各项指标（0～255 的亮度空间）。
    struct Metrics: Equatable {
        /// 平均亮度
        var brightness: Double
        /// 亮度的标准差（对比度）：纯色画面接近 0
        var contrast: Double
        /// 相邻像素亮度差的平均值（清晰度）：糊的画面小
        var sharpness: Double
        /// 色彩丰富度（Hasler & Süsstrunk）：灰蒙蒙的画面小
        var colorfulness: Double
        /// 几乎全黑（亮度 < 20）的像素占比：黑屏、大黑边
        var darkFraction: Double
        /// 几乎全白（亮度 > 240）的像素占比：白屏、过曝
        var brightFraction: Double
    }

    /// 从 RGBA（每像素 4 字节，按行排列）算指标。
    static func metrics(rgba: [UInt8], width: Int, height: Int) -> Metrics {
        let count = width * height
        guard width > 0, height > 0, rgba.count >= count * 4 else {
            return Metrics(brightness: 0, contrast: 0, sharpness: 0, colorfulness: 0, darkFraction: 1, brightFraction: 0)
        }
        var luma = [Double](repeating: 0, count: count)
        var sum = 0.0, sumSq = 0.0
        var rgSum = 0.0, rgSq = 0.0, ybSum = 0.0, ybSq = 0.0
        var dark = 0, bright = 0
        for i in 0..<count {
            let r = Double(rgba[i * 4]), g = Double(rgba[i * 4 + 1]), b = Double(rgba[i * 4 + 2])
            let y = 0.299 * r + 0.587 * g + 0.114 * b
            luma[i] = y
            sum += y
            sumSq += y * y
            if y < 20 { dark += 1 }
            if y > 240 { bright += 1 }
            let rg = r - g
            let yb = 0.5 * (r + g) - b
            rgSum += rg; rgSq += rg * rg
            ybSum += yb; ybSq += yb * yb
        }
        let n = Double(count)
        let mean = sum / n
        let variance = max(sumSq / n - mean * mean, 0)

        var gradient = 0.0
        var pairs = 0
        for row in 0..<height {
            for col in 0..<width {
                let i = row * width + col
                if col + 1 < width { gradient += abs(luma[i + 1] - luma[i]); pairs += 1 }
                if row + 1 < height { gradient += abs(luma[i + width] - luma[i]); pairs += 1 }
            }
        }

        let rgMean = rgSum / n, ybMean = ybSum / n
        let rgStd = sqrt(max(rgSq / n - rgMean * rgMean, 0))
        let ybStd = sqrt(max(ybSq / n - ybMean * ybMean, 0))
        let colorfulness = sqrt(rgStd * rgStd + ybStd * ybStd) + 0.3 * sqrt(rgMean * rgMean + ybMean * ybMean)

        return Metrics(
            brightness: mean,
            contrast: sqrt(variance),
            sharpness: pairs > 0 ? gradient / Double(pairs) : 0,
            colorfulness: colorfulness,
            darkFraction: Double(dark) / n,
            brightFraction: Double(bright) / n
        )
    }

    /// 打分：越高越适合当封面。黑屏、白屏、纯色画面直接给很低的分。
    static func score(_ m: Metrics) -> Double {
        // 一票否决：几乎全黑 / 全白 / 没有纹理的纯色画面（淡入淡出、片头黑场、字幕卡）
        if m.brightness < 22 || m.brightness > 238 || (m.contrast < 10 && m.sharpness < 4) || m.darkFraction > 0.85 || m.brightFraction > 0.8 {
            return -100 + m.contrast * 0.1 + min(m.brightness, 255 - m.brightness) * 0.01
        }
        // 亮度：中间最好（偏暗的片子很常见，所以 70～170 都算满分）
        let exposure: Double
        switch m.brightness {
        case 70...170: exposure = 1
        case ..<70: exposure = (m.brightness - 22) / 48
        default: exposure = (238 - m.brightness) / 68
        }
        let contrast = min(m.contrast / 60, 1)
        let sharpness = min(m.sharpness / 18, 1)
        let color = min(m.colorfulness / 60, 1)
        // 大黑边（上下黑边很常见，占到 30% 以内不扣分）
        let letterbox = max(m.darkFraction - 0.3, 0)
        return 30 * exposure + 25 * contrast + 30 * sharpness + 15 * color - 40 * letterbox
    }

    /// 挑分最高的一帧；分数一样时取靠前的。没有候选时返回 nil。
    static func bestIndex(_ scores: [Double]) -> Int? {
        guard !scores.isEmpty else { return nil }
        var best = 0
        for index in scores.indices where scores[index] > scores[best] {
            best = index
        }
        return best
    }
}
