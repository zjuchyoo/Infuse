import CoreImage
import CoreVideo
import Foundation

/// 拖动时把手指下的画面解开（1.4）。
///
/// 备好的画面是压缩着存的。主线程只说「要看哪几张」，解开在自己的队列里做，做好了主线程来拿，不会拖慢手指：
/// - 永远先解最新要看的：手指走得太快、来不及解的旧画面直接跳过；
/// - 解好的留着最近一二十张，来回蹭时不用再解；
/// - 亮度超过 100% 时，解开后用播放器的同一张颜色表调亮，两边看起来一样。
final class ScrubViewer: @unchecked Sendable {
    /// 要解开的一张。
    struct Wish {
        let id: Int
        let time: Double
        let picture: ScrubPicture
    }

    /// 解开了的一张，可以直接显示。
    struct Opened: @unchecked Sendable {
        let id: Int
        let time: Double
        let buffer: CVPixelBuffer
    }

    /// 又解好了几张（在主线程调用，忙的时候几张合成一次）。
    var onOpened: (() -> Void)?
    /// 这一张解不开（在主线程调用）。
    var onBroken: ((Int) -> Void)?

    private let queue = DispatchQueue(label: "dev.local.infuse.scrub-view", qos: .userInteractive)
    // 只在 queue 里用
    private let unpacker = PictureUnpacker()
    private let tinter = PictureTinter()

    private let lock = NSLock()
    private var wishes: [Wish] = []
    private var opening: Int?
    /// 最近用过的在后面
    private var opened: [Opened] = []
    private var working = false
    private var notified = false
    /// 清空一次加一：清空之前开始解的，解出来也不要
    private var generation = 0
    private var tint: BoostRenderer?
    private var costs = (count: 0, total: 0.0, longest: 0.0)

    /// 解开一张（亮度超过 100% 时连调亮一起算）要多久（秒）：平均、最长。还没解过是 nil。
    var openingCost: (average: Double, longest: Double)? {
        lock.lock()
        defer { lock.unlock() }
        return costs.count > 0 ? (costs.total / Double(costs.count), costs.longest) : nil
    }

    /// 留几张：普通的一张约 1.4MB；调亮过的是 RGB，一张约 3.7MB，少留几张。
    private var capacity: Int { tint == nil ? 24 : 12 }

    /// 换一批要看的（最想看的放最前面），上一批里还没开始解的就不要了。
    func want(_ list: [Wish]) {
        lock.lock()
        var missing: [Wish] = []
        for wish in list where wish.id != opening {
            if let index = opened.firstIndex(where: { $0.id == wish.id }) {
                opened.append(opened.remove(at: index))
            } else {
                missing.append(wish)
            }
        }
        wishes = missing
        let start = !working && !missing.isEmpty
        if start { working = true }
        lock.unlock()
        if start {
            queue.async { [self] in work() }
        }
    }

    /// 解好的里面，比屏幕上现在的（`shown`）更靠近 `time` 的一张；没有更好的返回 nil。
    func best(near time: Double, shown: Double?) -> Opened? {
        lock.lock()
        defer { lock.unlock() }
        guard let better = ScrubLookAhead.better(among: opened.map(\.time), target: time, shown: shown) else { return nil }
        return opened.first { $0.time == better }
    }

    /// 播放器的画面调亮了 / 不调亮了 / 换了强度：已经解好的颜色不对了，重新解。
    func setTint(_ renderer: BoostRenderer?) {
        lock.lock()
        tint = renderer
        costs = (0, 0, 0)
        lock.unlock()
        flush()
        if let renderer {
            // 第一次调亮要现准备显卡程序，得等一会儿：先拿一小块空画面调一次，真滑的时候就不卡
            queue.async { [self] in tinter.warmUp(with: renderer) }
        }
    }

    /// 解好的、排队等着解的，全部扔掉。
    func flush() {
        lock.lock()
        generation += 1
        wishes.removeAll()
        opened.removeAll()
        lock.unlock()
    }

    /// 连解码器一起放掉（切到后台、关掉播放界面时），下次用时重新建。
    func release() {
        flush()
        queue.async { [self] in
            unpacker.reset()
            tinter.reset()
        }
    }

    // MARK: - 在自己的队列里

    private func work() {
        while true {
            lock.lock()
            guard !wishes.isEmpty else {
                working = false
                opening = nil
                lock.unlock()
                return
            }
            let wish = wishes.removeFirst()
            opening = wish.id
            let token = generation
            let tint = self.tint
            lock.unlock()

            let began = DispatchTime.now().uptimeNanoseconds
            let buffer = autoreleasepool { () -> CVPixelBuffer? in
                guard let plain = unpacker.unpack(wish.picture) else { return nil }
                guard let tint else { return plain }
                return tinter.brighten(plain, with: tint) ?? plain
            }
            let cost = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9

            lock.lock()
            opening = nil
            costs = (costs.count + 1, costs.total + cost, max(costs.longest, cost))
            let stillWanted = token == generation
            if stillWanted, let buffer {
                opened.append(Opened(id: wish.id, time: wish.time, buffer: buffer))
                if opened.count > capacity {
                    opened.removeFirst(opened.count - capacity)
                }
            }
            let tell = stillWanted && buffer != nil && !notified
            if tell { notified = true }
            lock.unlock()

            if tell {
                DispatchQueue.main.async { [weak self] in self?.tellOpened() }
            } else if stillWanted, buffer == nil {
                DispatchQueue.main.async { [weak self] in self?.onBroken?(wish.id) }
            }
        }
    }

    private func tellOpened() {
        lock.lock()
        notified = false
        lock.unlock()
        onOpened?()
    }
}

/// 亮度超过 100% 时，把解开的小图调亮。只在一个队列里用。
private final class PictureTinter {
    private var context: CIContext?
    private var pool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)
    private var isWarm = false

    func reset() {
        context = nil
        pool = nil
        isWarm = false
    }

    func warmUp(with renderer: BoostRenderer) {
        guard !isWarm else { return }
        var blank: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
        ] as CFDictionary, &blank)
        guard let blank else { return }
        // 颜色信息写得和常见的片子一样：不一样的话，准备出来的是另一套显卡程序，白热身
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] {
            CVBufferSetAttachment(blank, key, value, .shouldPropagate)
        }
        isWarm = brighten(blank, with: renderer) != nil
    }

    /// 强度是 0（没在调亮）时返回 nil，直接用原图。
    func brighten(_ source: CVPixelBuffer, with renderer: BoostRenderer) -> CVPixelBuffer? {
        let image = CIImage(cvPixelBuffer: source)
        guard let brighter = renderer.brightened(image) else { return nil }
        let context = self.context ?? CIContext(options: [.cacheIntermediates: false])
        self.context = context
        guard let target = makeBuffer(width: CVPixelBufferGetWidth(source), height: CVPixelBufferGetHeight(source)) else { return nil }
        // 存成和原图一样的色域、亮度曲线，显示时和播放器那边走同样的换算
        guard let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709) else { return nil }
        let destination = CIRenderDestination(pixelBuffer: target)
        destination.colorSpace = space
        do {
            _ = try context.startTask(toRender: brighter, from: image.extent, to: destination, at: .zero).waitUntilCompleted()
        } catch {
            return nil
        }
        CVBufferPropagateAttachments(source, target)
        CVBufferRemoveAttachment(target, kCVImageBufferYCbCrMatrixKey) // 已经是 RGB 了
        CVBufferSetAttachment(target, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
        return target
    }

    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pool == nil || poolSize != (width, height) {
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
            ] as CFDictionary, &created)
            pool = created
            poolSize = (width, height)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }
}
