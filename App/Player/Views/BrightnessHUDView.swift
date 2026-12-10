import UIKit

/// 竖向亮度指示条：上面是百分比，下面是太阳图标；0～100% 白色，超过 100%（画面增亮）的那一段是橙色。
/// 放在屏幕右侧，左手调亮度时不会被手指挡住（和安卓版一样）。
final class BrightnessHUDView: UIView {
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let valueLabel = UILabel()
    private let iconView = UIImageView(image: UIImage(systemName: "sun.max.fill"))
    private let track = UIView()
    private let normalFill = UIView()
    private let boostFill = UIView()
    private var total = 100
    private var maxTotal = 200

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.cornerCurve = .continuous
        alpha = 0
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        valueLabel.textColor = .white
        valueLabel.textAlignment = .center
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.7
        iconView.tintColor = .white
        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        track.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        track.clipsToBounds = true
        normalFill.backgroundColor = .white
        boostFill.backgroundColor = UIPalette.orange
        track.addSubview(normalFill)
        track.addSubview(boostFill)
        for subview in [blur, valueLabel, iconView, track] as [UIView] {
            addSubview(subview)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(total: Int, maxTotal: Int) {
        self.total = total
        self.maxTotal = max(maxTotal, 1)
        valueLabel.text = "\(total)%"
        valueLabel.textColor = total > BrightnessLevel.screenMax ? UIPalette.orange : .white
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.frame = bounds
        layer.cornerRadius = bounds.width / 2
        let width = bounds.width
        valueLabel.frame = CGRect(x: 4, y: 14, width: width - 8, height: 16)
        iconView.frame = CGRect(x: (width - 20) / 2, y: bounds.height - 14 - 20, width: 20, height: 20)
        let barWidth: CGFloat = 8
        let top = valueLabel.frame.maxY + 10
        let bottom = iconView.frame.minY - 10
        track.frame = CGRect(x: (width - barWidth) / 2, y: top, width: barWidth, height: max(bottom - top, 0))
        track.layer.cornerRadius = barWidth / 2
        let height = track.bounds.height
        let screenMax = BrightnessLevel.screenMax
        let normalHeight = height * CGFloat(min(max(total, 0), screenMax)) / CGFloat(maxTotal)
        let boostHeight = height * CGFloat(max(total - screenMax, 0)) / CGFloat(maxTotal)
        normalFill.frame = CGRect(x: 0, y: height - normalHeight, width: barWidth, height: normalHeight)
        boostFill.frame = CGRect(x: 0, y: height - normalHeight - boostHeight, width: barWidth, height: boostHeight)
    }
}
