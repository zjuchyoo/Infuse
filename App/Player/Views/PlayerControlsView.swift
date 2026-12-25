import UIKit

/// 控制栏：顶部「返回、标题、设为封面（1.3.5，只在暂停时出现）、小窗播放（1.3）、横竖屏切换」；中间「后退 10 秒、播放/暂停、前进 10 秒」；
/// 底部「当前时间、总时长、进度条」。空白处不接收触摸，点击、滑动会落到下面的手势层。
///
/// 出现时**不压暗画面**（1.4 以前垫了一整屏 30% 的黑色，用户要求点一下屏幕亮度不变）。
/// 白色的按钮和字在很亮的画面上要看得清，靠每个底下各垫一小块半透明的黑（`backdropColor`）。
final class PlayerControlsView: PassthroughView {
    let closeButton = UIButton(type: .system)
    let rotateButton = UIButton(type: .system)
    /// 1.3：画中画（小窗播放）。设备不支持画中画时藏起来。
    let pipButton = UIButton(type: .system)
    /// 1.3.5：暂停时把当前画面设为首页封面。播放中藏起来（看到的画面在变，按了不知道截的是哪一帧）。
    let coverButton = UIButton(type: .system)
    let backwardButton = UIButton(type: .system)
    let playButton = UIButton(type: .system)
    let forwardButton = UIButton(type: .system)
    let seekBar = SeekBar()

    /// 按钮和字底下垫的那一小块
    private static let backdropColor = UIColor.black.withAlphaComponent(0.45)

    private let titleLabel = UILabel()
    private let currentLabel = UILabel()
    private let durationLabel = UILabel()
    private let centerStack = PassthroughStackView()
    /// 右上角：小窗按钮 + 横竖屏按钮（iPad 上横竖屏按钮藏起来，小窗按钮自动靠右）
    private let topRightStack = PassthroughStackView()

    /// 转圈时把中间的按钮藏起来，免得叠在一起。
    /// 视频准备好以后才能截画面；准备好之前「设为封面」一直藏着。
    var coverAvailable = false {
        didSet { refreshCoverButton() }
    }
    private var isPlaying = false

    var centerButtonsHidden = false {
        didSet { centerStack.alpha = centerButtonsHidden ? 0 : 1 }
    }

    init(title: String) {
        super.init(frame: .zero)
        Self.style(closeButton, symbol: "chevron.backward", pointSize: 20, label: "返回")
        Self.styleRotateButton(rotateButton)
        Self.stylePipButton(pipButton)
        Self.styleCoverButton(coverButton)
        coverButton.isHidden = true
        Self.style(backwardButton, symbol: "gobackward.10", pointSize: 28, label: "后退 10 秒")
        Self.style(playButton, symbol: "play.fill", pointSize: 32, label: "播放")
        Self.style(forwardButton, symbol: "goforward.10", pointSize: 28, label: "前进 10 秒")
        for (button, size) in [(backwardButton, 56), (playButton, 72), (forwardButton, 56)] as [(UIButton, CGFloat)] {
            button.backgroundColor = Self.backdropColor
            button.layer.cornerRadius = size / 2
            button.widthAnchor.constraint(equalToConstant: size).isActive = true
            button.heightAnchor.constraint(equalToConstant: size).isActive = true
        }
        // 界面自动测试用的名字（用户看不到）
        closeButton.accessibilityIdentifier = "player.close"
        rotateButton.accessibilityIdentifier = "player.rotate"
        pipButton.accessibilityIdentifier = "player.pip"
        coverButton.accessibilityIdentifier = "player.setCover"
        playButton.accessibilityIdentifier = "player.playPause"
        currentLabel.accessibilityIdentifier = "player.currentTime"
        seekBar.accessibilityIdentifier = "player.seekBar"

        titleLabel.text = title
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        // 地方不够时缩短片名，不去挤右上角的按钮
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for label in [currentLabel, durationLabel] {
            label.textColor = .white
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.text = TimeFormat.clock(0)
        }

        for button in [backwardButton, playButton, forwardButton] {
            centerStack.addArrangedSubview(button)
        }
        centerStack.axis = .horizontal
        centerStack.alignment = .center
        centerStack.spacing = 44

        topRightStack.addArrangedSubview(coverButton)
        topRightStack.addArrangedSubview(pipButton)
        topRightStack.addArrangedSubview(rotateButton)
        topRightStack.axis = .horizontal
        topRightStack.alignment = .center
        topRightStack.spacing = 10

        let views: [UIView] = [
            closeButton, titleLabel, topRightStack, centerStack, currentLabel, durationLabel, seekBar,
        ]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // 返回按钮能按到的是 44×44，看得见的和右上角的小窗按钮一样大（36×34）
        addBackdrop(behind: closeButton, height: 34, overhang: -4)
        addBackdrop(behind: titleLabel, height: 34, overhang: 11)
        for label in [currentLabel, durationLabel] {
            addBackdrop(behind: label, height: 20, overhang: 8)
        }

        let safe = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            closeButton.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),

            topRightStack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            topRightStack.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            rotateButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
            coverButton.heightAnchor.constraint(equalToConstant: 34),
            pipButton.widthAnchor.constraint(equalToConstant: 36),
            pipButton.heightAnchor.constraint(equalToConstant: 34),

            titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 13),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: topRightStack.leadingAnchor, constant: -19),
            titleLabel.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),

            centerStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            seekBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
            seekBar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            seekBar.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -6),
            seekBar.heightAnchor.constraint(equalToConstant: 32),

            // 垫的小底和进度条两头对齐（进度条自己两边各留 10pt）；往上让开一点，拖动时圆点变大也碰不到
            currentLabel.leadingAnchor.constraint(equalTo: seekBar.leadingAnchor, constant: 18),
            currentLabel.bottomAnchor.constraint(equalTo: seekBar.topAnchor, constant: -3),
            durationLabel.trailingAnchor.constraint(equalTo: seekBar.trailingAnchor, constant: -18),
            durationLabel.centerYAnchor.constraint(equalTo: currentLabel.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 在 `view` 底下垫一小块两头圆的半透明黑色；`overhang` 是左右各多出来多少。
    private func addBackdrop(behind view: UIView, height: CGFloat, overhang: CGFloat) {
        let backdrop = UIView()
        backdrop.backgroundColor = Self.backdropColor
        backdrop.layer.cornerRadius = height / 2
        backdrop.isUserInteractionEnabled = false
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        insertSubview(backdrop, belowSubview: view)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -overhang),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: overhang),
            backdrop.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            backdrop.heightAnchor.constraint(equalToConstant: height),
        ])
    }

    func setPlaying(_ playing: Bool) {
        let config = UIImage.SymbolConfiguration(pointSize: 32, weight: .semibold)
        playButton.setImage(UIImage(systemName: playing ? "pause.fill" : "play.fill", withConfiguration: config), for: .normal)
        playButton.accessibilityLabel = playing ? "暂停" : "播放"
        isPlaying = playing
        refreshCoverButton()
    }

    private func refreshCoverButton() {
        let hidden = isPlaying || !coverAvailable
        if coverButton.isHidden != hidden {
            coverButton.isHidden = hidden
        }
    }

    func setTime(current: Double, duration: Double) {
        currentLabel.text = TimeFormat.clock(current)
        durationLabel.text = TimeFormat.clock(duration)
    }

    /// 横竖屏按钮上的字：「横屏」或「竖屏」（点了会变成什么）。
    func setRotateTitle(_ title: String) {
        guard rotateButton.configuration?.title != title else { return }
        rotateButton.configuration?.title = title
        rotateButton.accessibilityLabel = "切换到" + title
    }

    /// 右上角的半透明胶囊按钮：图标 + 文字，一眼能看出是切横竖屏的。
    private static func styleRotateButton(_ button: UIButton) {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = backdropColor
        config.baseForegroundColor = .white
        config.image = UIImage(
            systemName: "rotate.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        )
        config.imagePadding = 5
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 13)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
            return outgoing
        }
        config.title = "横屏"
        button.configuration = config
        button.accessibilityLabel = "切换到横屏"
    }

    /// 小窗按钮：和横竖屏按钮一样的半透明圆胶囊，只有图标。
    private static func stylePipButton(_ button: UIButton) {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = backdropColor
        config.baseForegroundColor = .white
        config.image = UIImage(
            systemName: "pip.enter",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        )
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 8, bottom: 7, trailing: 8)
        button.configuration = config
        button.accessibilityLabel = "小窗播放"
    }

    /// 「设为封面」：和小窗按钮一样的半透明胶囊，图标 + 文字。
    private static func styleCoverButton(_ button: UIButton) {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = backdropColor
        config.baseForegroundColor = .white
        config.image = UIImage(
            systemName: "photo",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        )
        config.imagePadding = 5
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
            return outgoing
        }
        config.title = "设为封面"
        button.configuration = config
        button.accessibilityLabel = "把现在的画面设为封面"
    }

    private static func style(_ button: UIButton, symbol: String, pointSize: CGFloat, label: String) {
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        button.tintColor = .white
        button.accessibilityLabel = label
    }
}
