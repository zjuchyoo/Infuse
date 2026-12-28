import AVFoundation
import UIKit

/// 往回拖时盖在视频上的一层（1.2.1）：显示缓存里的小图，播放器不用跟着跳。
/// 手停下或松手、播放器精确跳好以后由 ScrubDriver 拿掉。
///
/// 用 AVSampleBufferDisplayLayer 直接显示 YUV 小图（不转成图片，省内存、省时间）。
/// 缓存里的画面是视频文件里原样的方向，视频要转（比如手机竖着拍的）时这里跟着转，和播放器画面对齐。
/// 自己的底色是透明的：小图还没画出来的那一刻，透出来的是下面播放器的画面，不会闪黑。
final class ScrubOverlayView: UIView {
    private let displayLayer = AVSampleBufferDisplayLayer()
    private var formatDescription: CMVideoFormatDescription?
    private var presentationIndex: Int64 = 0

    /// 画面要转的角度（90 度的整数倍）。
    var rotation: CGFloat = 0 {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isHidden = true
        displayLayer.videoGravity = .resizeAspect
        layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let quarterTurns = Int((rotation / (.pi / 2)).rounded())
        let sideways = quarterTurns % 2 != 0
        displayLayer.setAffineTransform(.identity)
        displayLayer.bounds = sideways
            ? CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
            : CGRect(origin: .zero, size: bounds.size)
        displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        displayLayer.setAffineTransform(CGAffineTransform(rotationAngle: rotation))
        CATransaction.commit()
    }

    /// 显示一张缓存画面。
    func show(_ buffer: CVPixelBuffer) {
        guard let sample = makeSample(buffer) else { return }
        if #available(iOS 17.0, *) {
            let renderer = displayLayer.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
            }
            renderer.enqueue(sample)
        } else {
            // iOS 16 没有 sampleBufferRenderer，直接交给图层，做的是同一件事
            if displayLayer.status == .failed || displayLayer.requiresFlushToResumeDecoding {
                displayLayer.flush()
            }
            displayLayer.enqueue(sample)
        }
        if isHidden {
            isHidden = false
        }
    }

    /// 拿掉，并清掉最后一张（下次显示时不会先闪一下上次的旧画面）。
    func hide() {
        guard !isHidden else { return }
        isHidden = true
        if #available(iOS 17.0, *) {
            displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        } else {
            displayLayer.flushAndRemoveImage()
        }
    }

    private func makeSample(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        if formatDescription == nil
            || !CMVideoFormatDescriptionMatchesImageBuffer(formatDescription!, imageBuffer: buffer) {
            var description: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &description
            )
            formatDescription = description
        }
        guard let formatDescription else { return nil }
        // 时间戳只要一直往后走就行：每张都标成「马上显示」
        presentationIndex += 1
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: presentationIndex, timescale: 600),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        )
        guard status == noErr, let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue!).toOpaque()
            )
        }
        return sample
    }
}
