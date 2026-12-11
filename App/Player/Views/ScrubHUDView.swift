import UIKit

/// 拖动时的提示（照搬安卓 ScrubOverlay）：
/// - 屏幕顶部一个小胶囊：「目标时间 / 总时长  +0:12」；进度条精调时换成橙色小标签「1/16 精调」；
/// - 控制栏隐藏时，屏幕最底部一条 2pt 的细进度线。
/// 不放在画面中间，避免挡住正在找的画面（安卓 1.0 版的大字被吐槽过）。
final class ScrubHUDView: UIView {
    private let pill = PillView(background: UIColor.black.withAlphaComponent(0.45))
    private let chip = PillView(
        background: UIPalette.orange.withAlphaComponent(0.9),
        textColor: UIPalette.chipText,
        font: .systemFont(ofSize: 12, weight: .semibold)
    )
    private let lineTrack = UIView()
    private let lineFill = CAGradientLayer()
    private var pillTop: NSLayoutConstraint?
    private var chipTop: NSLayoutConstraint?
    private var fraction: CGFloat = 0
    /// 胶囊上现在显示的文字（不带格式）：拖动时每秒更新上百次，文字没变就不重排，主线程留给跳转。
    private var pillKey: String?

    /// 胶囊离屏幕顶部（安全区）的距离：控制栏显示时往下挪，避开标题栏。
    var topOffset: CGFloat = 12 {
        didSet {
            pillTop?.constant = topOffset
            chipTop?.constant = topOffset
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        lineTrack.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        lineFill.colors = [UIPalette.orangeDeep.cgColor, UIPalette.orangeLight.cgColor]
        lineFill.startPoint = CGPoint(x: 0, y: 0.5)
        lineFill.endPoint = CGPoint(x: 1, y: 0.5)
        lineTrack.layer.addSublayer(lineFill)
        for subview in [pill, chip, lineTrack] as [UIView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            subview.alpha = 0
            addSubview(subview)
        }
        let pillTop = pill.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: topOffset)
        let chipTop = chip.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: topOffset)
        self.pillTop = pillTop
        self.chipTop = chipTop
        NSLayoutConstraint.activate([
            pillTop,
            chipTop,
            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            chip.centerXAnchor.constraint(equalTo: centerXAnchor),
            lineTrack.leadingAnchor.constraint(equalTo: leadingAnchor),
            lineTrack.trailingAnchor.constraint(equalTo: trailingAnchor),
            lineTrack.bottomAnchor.constraint(equalTo: bottomAnchor),
            lineTrack.heightAnchor.constraint(equalToConstant: 2),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(target: Double, duration: Double, delta: Double?, fineLevel: Int, showLine: Bool) {
        if let label = FineScrub.label(level: fineLevel) {
            chip.set(text: label)
            chip.alpha = 1
            pill.alpha = 0
        } else {
            let key = [
                TimeFormat.clock(target),
                duration > 0 ? TimeFormat.clock(duration) : "",
                delta.map { TimeFormat.delta($0) } ?? "",
            ].joined(separator: "|")
            if key != pillKey {
                pillKey = key
                pill.set(attributedText: Self.timeText(target: target, duration: duration, delta: delta))
            }
            pill.alpha = 1
            chip.alpha = 0
        }
        lineTrack.alpha = showLine && duration > 0 ? 1 : 0
        fraction = duration > 0 ? CGFloat(min(max(target / duration, 0), 1)) : 0
        layoutLine()
    }

    func hide() {
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) {
            self.pill.alpha = 0
            self.chip.alpha = 0
            self.lineTrack.alpha = 0
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutLine()
    }

    private func layoutLine() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lineFill.frame = CGRect(x: 0, y: 0, width: lineTrack.bounds.width * fraction, height: lineTrack.bounds.height)
        CATransaction.commit()
    }

    private static func timeText(target: Double, duration: Double, delta: Double?) -> NSAttributedString {
        let text = NSMutableAttributedString(
            string: TimeFormat.clock(target),
            attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold),
                .foregroundColor: UIColor.white,
            ]
        )
        if duration > 0 {
            text.append(NSAttributedString(
                string: " / " + TimeFormat.clock(duration),
                attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.55),
                ]
            ))
        }
        if let delta {
            text.append(NSAttributedString(
                string: "  " + TimeFormat.delta(delta),
                attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: UIPalette.orange,
                ]
            ))
        }
        return text
    }
}
