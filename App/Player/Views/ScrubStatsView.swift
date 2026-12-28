import UIKit

/// 1.4：首页「…」菜单里打开「显示滑动数据」后，播放界面左上角的几行小字：
/// 上一次滑动每秒换了几张画面、最长卡了多久、松手后多久停好，和现在前后各备好了多少秒。
final class ScrubStatsView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.5)
        isUserInteractionEnabled = false
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        label.numberOfLines = 0
        label.textColor = .white
        // 数字等宽：跳动时字不会左右晃
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.accessibilityIdentifier = "player.scrubStats"
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ lines: [String]) {
        let text = lines.joined(separator: "\n")
        if label.text != text {
            label.text = text
        }
    }
}
