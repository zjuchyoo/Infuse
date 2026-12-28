import UIKit

/// 播放界面底部的进度条（照搬安卓 PlayerSeekbar）：
/// - 按下时跳到手指位置，之后按手指的相对移动前进，画面实时跟着变（和左右滑动用同一套跳转策略）；
/// - 拖动时手指往上移进入精调：离开 48 / 112 / 176pt 分别是 1/4、1/16、1/64 速，换档时轻震一下；
/// - 拖动时轨道变粗、圆点变大并带橙色光圈。
final class SeekBar: UIControl {
    var duration: Double = 0 {
        didSet { updateLayers(animated: false) }
    }

    private(set) var value: Double = 0
    private(set) var isDragging = false
    private(set) var fineLevel = 0

    var onScrubBegan: (@MainActor () -> Void)?
    var onScrubChanged: (@MainActor (Double) -> Void)?
    var onScrubEnded: (@MainActor (Double) -> Void)?
    var onFineLevelChanged: (@MainActor (Int) -> Void)?

    private let edge: CGFloat = 10
    /// 轨道底下一圈半透明的黑：控制栏不再压暗画面，很亮的画面上也要看得见轨道
    private let trackEdgeLayer = CALayer()
    private let trackLayer = CALayer()
    private let playedLayer = CAGradientLayer()
    private let playedMask = CALayer()
    private let haloLayer = CALayer()
    private let thumbLayer = CALayer()
    private let haptics = UISelectionFeedbackGenerator()
    private var lastX: CGFloat = 0
    private var startY: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        trackEdgeLayer.backgroundColor = UIColor.black.withAlphaComponent(0.35).cgColor
        trackLayer.backgroundColor = UIColor.white.withAlphaComponent(0.3).cgColor
        playedLayer.colors = [UIPalette.orangeDeep.cgColor, UIPalette.orangeLight.cgColor]
        playedLayer.startPoint = CGPoint(x: 0, y: 0.5)
        playedLayer.endPoint = CGPoint(x: 1, y: 0.5)
        playedMask.backgroundColor = UIColor.black.cgColor
        playedLayer.mask = playedMask
        haloLayer.backgroundColor = UIPalette.orange.withAlphaComponent(0.35).cgColor
        haloLayer.opacity = 0
        thumbLayer.backgroundColor = UIColor.white.cgColor
        thumbLayer.shadowColor = UIColor.black.cgColor
        thumbLayer.shadowOpacity = 0.6
        thumbLayer.shadowRadius = 2
        thumbLayer.shadowOffset = .zero
        for sublayer in [trackEdgeLayer, trackLayer, playedLayer, haloLayer, thumbLayer] as [CALayer] {
            layer.addSublayer(sublayer)
        }
        isAccessibilityElement = true
        accessibilityLabel = "播放进度"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 1.3.2：能按到的范围比看得见的条宽：上面多 14pt、下面多 8pt。
    /// 进度条只有 32pt 高，手指按得稍微偏上（按在时间数字附近）以前完全没反应。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: UIEdgeInsets(top: -14, left: 0, bottom: -8, right: 0)).contains(point)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 32)
    }

    private var trackWidth: CGFloat {
        max(bounds.width - edge * 2, 1)
    }

    /// 1.5：手指现在挪一个点，走多少秒片子（精调时变小）。
    var secondsPerPoint: Double {
        duration / Double(trackWidth) * FineScrub.scale(level: fineLevel)
    }

    /// 播放中更新位置；拖动时不受影响。
    func setValue(_ seconds: Double) {
        guard !isDragging else { return }
        value = seconds
        updateLayers(animated: false)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLayers(animated: false)
    }

    private func updateLayers(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated {
            CATransaction.setAnimationDuration(0.15)
        }
        let trackHeight: CGFloat = isDragging ? 5 : 3.5
        let thumbRadius: CGFloat = isDragging ? 8 : 6
        let midY = bounds.midY
        let fraction = duration > 0 ? CGFloat(min(max(value / duration, 0), 1)) : 0
        let trackRect = CGRect(x: edge, y: midY - trackHeight / 2, width: trackWidth, height: trackHeight)
        trackEdgeLayer.frame = trackRect.insetBy(dx: -1, dy: -1)
        trackEdgeLayer.cornerRadius = trackHeight / 2 + 1
        trackLayer.frame = trackRect
        trackLayer.cornerRadius = trackHeight / 2
        playedLayer.frame = trackRect
        playedMask.frame = CGRect(x: 0, y: 0, width: trackWidth * fraction, height: trackHeight)
        playedMask.cornerRadius = trackHeight / 2
        let center = CGPoint(x: edge + trackWidth * fraction, y: midY)
        thumbLayer.bounds = CGRect(x: 0, y: 0, width: thumbRadius * 2, height: thumbRadius * 2)
        thumbLayer.cornerRadius = thumbRadius
        thumbLayer.position = center
        let haloRadius = thumbRadius + 6
        haloLayer.bounds = CGRect(x: 0, y: 0, width: haloRadius * 2, height: haloRadius * 2)
        haloLayer.cornerRadius = haloRadius
        haloLayer.position = center
        haloLayer.opacity = isDragging ? 1 : 0
        CATransaction.commit()
    }

    // MARK: - 触摸

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard duration > 0 else { return false }
        let point = touch.location(in: self)
        isDragging = true
        fineLevel = 0
        lastX = point.x
        startY = point.y
        let fraction = Double(min(max((point.x - edge) / trackWidth, 0), 1))
        value = fraction * duration
        haptics.prepare()
        onScrubBegan?()
        onScrubChanged?(value)
        updateLayers(animated: true)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let point = touch.location(in: self)
        let level = FineScrub.level(lift: Double(startY - point.y))
        if level != fineLevel {
            fineLevel = level
            haptics.selectionChanged()
            haptics.prepare()
            onFineLevelChanged?(level)
        }
        let dx = point.x - lastX
        lastX = point.x
        if dx != 0 {
            value = FineScrub.advance(
                from: value,
                dx: Double(dx),
                trackWidth: Double(trackWidth),
                duration: duration,
                level: level
            )
            onScrubChanged?(value)
            updateLayers(animated: false)
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        finishDragging()
    }

    override func cancelTracking(with event: UIEvent?) {
        finishDragging()
    }

    private func finishDragging() {
        guard isDragging else { return }
        isDragging = false
        if fineLevel != 0 {
            fineLevel = 0
            onFineLevelChanged?(0)
        }
        updateLayers(animated: true)
        onScrubEnded?(value)
    }
}
