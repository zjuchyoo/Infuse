import UIKit

/// 双击快进/快退的提示（照搬安卓 DoubleTapIndicator）：被点的那半边出现一块椭圆形的半透明白色，
/// 中间是箭头和「10 秒」；连续双击会累加成「20 秒」「30 秒」。
final class DoubleTapIndicatorView: UIView {
    private let panel = UIView()
    private let shape = CAShapeLayer()
    private let iconView = UIImageView()
    private let label = UILabel()
    private var forward = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        panel.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        panel.layer.mask = shape
        panel.alpha = 0
        addSubview(panel)

        iconView.tintColor = .white
        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        label.textColor = .white
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        let stack = UIStackView(arrangedSubviews: [iconView, label])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: panel.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `seconds`：这一串双击累计跳了多少秒（正数）。
    func show(forward: Bool, seconds: Int) {
        let sideChanged = forward != self.forward
        self.forward = forward
        iconView.image = UIImage(systemName: forward ? "forward.fill" : "backward.fill")
        label.text = "\(seconds) 秒"
        if sideChanged {
            panel.alpha = 0
        }
        setNeedsLayout()
        layoutIfNeeded()
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState]) {
            self.panel.alpha = 1
        }
    }

    func hide() {
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState]) {
            self.panel.alpha = 0
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width / 2
        let height = bounds.height
        panel.frame = CGRect(x: forward ? bounds.width - width : 0, y: 0, width: width, height: height)
        // 比这半边更宽更高的椭圆：靠屏幕中间的一侧是弧形，靠屏幕边的一侧超出屏幕。
        let oval = CGRect(x: forward ? 0 : -width, y: -height * 0.3, width: width * 2, height: height * 1.6)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = panel.bounds
        shape.path = UIBezierPath(ovalIn: oval).cgPath
        CATransaction.commit()
    }
}
