import AVFoundation
import UIKit

/// 显示视频画面的视图（AVPlayerLayer）。
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // layerClass 保证了类型
        layer as! AVPlayerLayer
    }

    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 自己不接收触摸、只让里面的按钮接收：空白处的点击、滑动会落到下面的手势层。
class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

final class PassthroughStackView: UIStackView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// 上下渐变的半透明黑色，让控制栏的白字在亮画面上也看得清。
final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    init(colors: [UIColor]) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        if let gradient = layer as? CAGradientLayer {
            gradient.colors = colors.map(\.cgColor)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 半透明胶囊里的一行字（可带一个小图标）：倍速、双击快进、续播提示、拖动时间。
final class PillView: UIView {
    private let label = UILabel()
    private let iconView = UIImageView()
    private let textColor: UIColor
    private let font: UIFont

    init(
        background: UIColor = UIColor.black.withAlphaComponent(0.55),
        textColor: UIColor = .white,
        font: UIFont = .systemFont(ofSize: 14, weight: .semibold)
    ) {
        self.textColor = textColor
        self.font = font
        super.init(frame: .zero)
        backgroundColor = background
        isUserInteractionEnabled = false
        layer.cornerCurve = .continuous
        label.textColor = textColor
        label.font = font
        iconView.tintColor = textColor
        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        iconView.isHidden = true
        let stack = UIStackView(arrangedSubviews: [iconView, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    func set(text: String, symbol: String? = nil) {
        label.attributedText = nil
        label.text = text
        label.textColor = textColor
        label.font = font
        setSymbol(symbol)
    }

    func set(attributedText: NSAttributedString) {
        label.attributedText = attributedText
        setSymbol(nil)
    }

    private func setSymbol(_ symbol: String?) {
        if let symbol {
            iconView.image = UIImage(systemName: symbol)
            iconView.isHidden = false
        } else {
            iconView.isHidden = true
        }
    }
}
