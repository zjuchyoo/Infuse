import AVFoundation
import CoreImage

/// 画面增亮的渲染：给视频加一个 Core Image 颜色立方体，颜色曲线见 Core 里的 BrightnessBoost（有自动测试）。
/// 只有亮度超过 100% 时才挂到视频上（见 BrightnessController），100% 以内画面不经过这里。
final class BoostRenderer: @unchecked Sendable {
    /// 颜色立方体每边的格数。曲线很平滑，24 格插值误差肉眼看不出，生成一次只要几毫秒。
    static let dimension = 24

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "dev.local.infuse.boost", qos: .userInteractive)
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
    private var cube: Data?
    private var requested = 0.0
    private var built = 0.0

    /// 设置增亮强度（0～1）。新的颜色表在后台生成，生成好后在主线程调用 `completion`。
    func setStrength(_ strength: Double, completion: @escaping @MainActor @Sendable () -> Void) {
        lock.lock()
        requested = strength
        lock.unlock()
        queue.async { [weak self] in
            guard let self, self.rebuildIfNeeded() else { return }
            Task { @MainActor in
                completion()
            }
        }
    }

    func makeComposition(for asset: AVAsset) -> AVVideoComposition {
        AVVideoComposition(asset: asset) { [weak self] request in
            guard let self else {
                request.finish(with: request.sourceImage, context: nil)
                return
            }
            self.render(request)
        }
    }

    private func rebuildIfNeeded() -> Bool {
        lock.lock()
        let target = requested
        let current = built
        lock.unlock()
        guard target != current else { return false }
        var data: Data?
        if target > 0 {
            let values = BrightnessBoost.cube(strength: target, dimension: Self.dimension)
            data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        }
        lock.lock()
        cube = data
        built = target
        lock.unlock()
        return true
    }

    /// 每一帧都会调用（在后台线程）。
    private func render(_ request: AVAsynchronousCIImageFilteringRequest) {
        let source = request.sourceImage
        var image = brightened(source) ?? source
        // 像素不是正方形的片子（DVD 转的那种）：给来的是没拉宽的画面，要按显示尺寸铺满，不然右边空一块黑的（1.4 底层试验里查出来的）。
        // 差一点点（1088 行只显示 1080 行）不是这种情况，照原样放
        let frame = source.extent
        if frame.width > 0, frame.height > 0 {
            let scaleX = request.renderSize.width / frame.width
            let scaleY = request.renderSize.height / frame.height
            if abs(scaleX - 1) > 0.02 || abs(scaleY - 1) > 0.02 {
                image = image
                    .transformed(by: CGAffineTransform(translationX: -frame.minX, y: -frame.minY))
                    .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            }
        }
        request.finish(with: image, context: nil)
    }

    /// 按现在的强度调亮；强度是 0 时返回 nil（不用调）。可以在任意线程调用。
    /// 播放器的画面和拖动时用的小图（1.4，见 ScrubViewer）都走这里，两边颜色一样。
    func brightened(_ source: CIImage) -> CIImage? {
        lock.lock()
        let data = cube
        lock.unlock()
        guard let data, let filter = CIFilter(name: "CIColorCubeWithColorSpace") else { return nil }
        filter.setValue(source, forKey: kCIInputImageKey)
        filter.setValue(Self.dimension, forKey: "inputCubeDimension")
        filter.setValue(data, forKey: "inputCubeData")
        if let colorSpace {
            filter.setValue(colorSpace, forKey: "inputColorSpace")
        }
        return filter.outputImage?.cropped(to: source.extent)
    }
}
