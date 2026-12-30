import AVFoundation
import AVKit
import Combine
import UIKit

/// Infuse 自己的播放界面。全部用 UIKit 写：手势直接拿到每一次手指移动，没有中间层。
///
/// 手势（照搬安卓版）：
/// - 左右滑：从最左划到最右 = 60 秒，画面实时跟着手指（ScrubDriver）；
/// - 左半屏上下滑：亮度 0～200%（BrightnessController）；右半屏上下滑什么也不做（音量只用实体按键）；
/// - 单击：显示/隐藏控制栏；双击左/右半边：后退/前进 10 秒（连续双击累加）；长按：2 倍速，松手恢复。
/// 从屏幕最上、最下边缘开始的滑动留给系统（通知中心、回主屏幕），不当成手势。
///
/// 画中画（1.3）：播放中回到桌面或切到别的 App，自动变成系统小窗继续播；点右上角的小窗按钮也能手动打开，
/// 这时播放界面先收起、回到首页，点小窗上的「还原」再把同一个播放界面弹出来，进度接着走。
///
/// 所有手势都挂在最底层的根视图上：不管上面盖着什么提示层、控制栏是显示还是隐藏，空白处的触摸都会送到手势。
/// 只有控制栏显示时按在按钮、进度条上的触摸，交给按钮和进度条自己处理。
@MainActor
final class PlayerViewController: UIViewController, UIGestureRecognizerDelegate {
    private enum PanMode {
        case none
        case seek
        case brightness
    }

    private let video: VideoItem
    private let playerItem: AVPlayerItem
    private let player: AVPlayer
    private let scrubber: ScrubDriver
    /// 拖动用的、提前备好的画面（1.2.1；1.4 起前后各 60 秒）
    private let frameCache: ScrubFrameCache
    private let brightness: BrightnessController
    private let store = PlaybackStore.shared

    private let playerView = PlayerLayerView()
    private let scrubOverlay = ScrubOverlayView()
    private let doubleTapView = DoubleTapIndicatorView()
    private let scrubHUD = ScrubHUDView()
    private let brightnessHUD = BrightnessHUDView()
    private let speedPill = PillView()
    private let toastPill = PillView()
    /// 1.4：「显示滑动数据」打开时左上角的几行小字
    private let scrubStatsView = ScrubStatsView()
    private var scrubStatsTimer: Timer?
    private let spinner = UIActivityIndicatorView(style: .large)
    private let controls: PlayerControlsView

    private let pan = UIPanGestureRecognizer(target: nil, action: nil)
    private let singleTap = UITapGestureRecognizer(target: nil, action: nil)
    private let doubleTap = UITapGestureRecognizer(target: nil, action: nil)
    private let longPress = UILongPressGestureRecognizer(target: nil, action: nil)

    private var duration: Double = 0
    private var isReady = false
    private var isClosing = false
    /// 用户想不想播放（拖动时播放器会临时暂停，但这个不变）
    private var wantsToPlay = false
    /// 1.4：Nyx 自己关小窗时视频正在播，关掉以后要接着播。
    private var resumesAfterPip = false
    private var controlsVisible = true

    /// iPhone 播放界面现在要的方向：打开时按视频决定，点横竖屏按钮后换成另一种。
    private var orientation: PlayerOrientation
    /// 用户点过横竖屏按钮：之后不再自动改方向。
    private var userChoseOrientation = false
    /// 打开播放界面之前首页的方向。关掉时手机平放、读不出手机方向就转回这个。
    private var homeOrientation: PlayerOrientation?
    /// 1.3.7：正在转向首页的方向，转完要做的事（退出播放界面）
    private var afterReturnTurn: (() -> Void)?
    /// 1.4：这次转向首页的方向，系统已经开始转了；第几次转（免得上一次的「等太久就退」管到这一次）
    private var returnTurnStarted = false
    private var returnTurnToken = 0
    /// 打开了手机方向通知（要在收尾时关掉）
    private var watchingDeviceOrientation = false

    private var panMode = PanMode.none
    /// 这次滑动手指按下的位置（用来判断是左右滑还是上下滑）
    private var panTouchStart: CGPoint?
    private var swipeStart: Double = 0
    private var swipeTarget: Double = 0
    private var brightnessStart = BrightnessLevel.screenMax
    private var doubleTaps = DoubleTapAccumulator()
    private var isSpeeding = false {
        didSet { frameCache.setSpedUp(isSpeeding) }
    }
    private var lastSaveTime: CFTimeInterval = 0
    /// 1.6：这次打开看了多少，存进度时用它算「看过几次」。准备好了、知道时长以后才有
    private var watch: WatchSession?
    /// 1.3.5：「设为封面」正在截画面（防连点）
    private var isSavingCover = false

    private var timeObserver: Any?
    private var cancellables = Set<AnyCancellable>()
    private var hideControlsTask: Task<Void, Never>?
    private var spinnerTask: Task<Void, Never>?
    private var doubleTapResetTask: Task<Void, Never>?
    private var brightnessHideTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    // 画中画（1.3）
    private var pipController: AVPictureInPictureController?
    /// 小窗正在显示（从「将要开始」到「已经结束」）
    private var pipActive = false
    /// 这次小窗是点按钮打开的：打开后收起播放界面
    private var pipFromButton = false
    /// 播放界面已经收起，只剩小窗在播
    private var pipHidden = false
    /// 收起播放界面之前的方向，还原时转回来
    private var orientationBeforePipHide: PlayerOrientation?
    /// 切到后台后等一下自动小窗，没起来再暂停
    private var backgroundPauseTask: Task<Void, Never>?
    #if DEBUG
    private var pipStartCount = 0
    /// 系统关小窗时把播放器停下了、Nyx 又接着播的次数
    private var pipResumeCount = 0
    /// 见 notePip
    private var pipLog: [String] = []
    private let openedAt = CACurrentMediaTime()
    /// 播放中往前最多备好过几秒、备不过来停过几次
    private var bestAheadWhilePlaying = 0.0
    private var timesFellBehind = 0
    private var wasFallingBehind = false
    #endif

    init(video: VideoItem, playerItem: AVPlayerItem) {
        self.video = video
        self.playerItem = playerItem
        let player = AVPlayer(playerItem: playerItem)
        self.player = player
        scrubber = ScrubDriver(player: player)
        frameCache = ScrubFrameCache(playerItem: playerItem)
        brightness = BrightnessController(playerItem: playerItem)
        controls = PlayerControlsView(title: video.title)
        orientation = PlayerOrientation.initial(for: VideoShape(width: video.pixelWidth, height: video.pixelHeight))
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 界面

    override func viewDidLoad() {
        super.viewDidLoad()
        // 1.3.7：关掉时要知道手机现在是横着还是竖着拿的（首页跟着手机转）
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        watchingDeviceOrientation = true
        view.backgroundColor = .black
        player.actionAtItemEnd = .pause
        playerView.player = player
        scrubber.frameCache = frameCache
        scrubber.overlay = scrubOverlay
        frameCache.onRotationKnown = { [weak self] rotation in
            self?.scrubOverlay.rotation = rotation
        }
        #if DEBUG
        scrubber.onOverlayKeptForTesting = { [weak self] in
            self?.playerView.isHidden = true
        }
        #endif

        speedPill.alpha = 0
        toastPill.alpha = 0
        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false

        let layers: [UIView] = [
            playerView, scrubOverlay, doubleTapView, scrubHUD, brightnessHUD, speedPill, toastPill, spinner,
            scrubStatsView, controls,
        ]
        for layer in layers {
            layer.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(layer)
        }
        let safe = view.safeAreaLayoutGuide
        var constraints: [NSLayoutConstraint] = []
        for fullScreen in [playerView, scrubOverlay, doubleTapView, scrubHUD, controls] as [UIView] {
            constraints += [
                fullScreen.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                fullScreen.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                fullScreen.topAnchor.constraint(equalTo: view.topAnchor),
                fullScreen.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ]
        }
        let hudHeight = brightnessHUD.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.45)
        hudHeight.priority = .defaultHigh
        constraints += [
            brightnessHUD.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            brightnessHUD.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            brightnessHUD.widthAnchor.constraint(equalToConstant: 44),
            brightnessHUD.heightAnchor.constraint(lessThanOrEqualToConstant: 210),
            hudHeight,
            speedPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            speedPill.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            toastPill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastPill.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -72),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            // 在顶上那排按钮、拖动时的时间提示下面
            scrubStatsView.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 14),
            scrubStatsView.topAnchor.constraint(equalTo: safe.topAnchor, constant: 100),
        ]
        NSLayoutConstraint.activate(constraints)

        setUpGestures()
        setUpControls()
        setUpObservers()
        setUpPictureInPicture()
        controls.rotateButton.isHidden = isPad
        controls.setRotateTitle(orientation.buttonTitle)
        controls.setPlaying(false)
        controls.setTime(current: 0, duration: video.duration)
        scrubHUD.topOffset = 60
        setUpScrubStats()

        try? AVAudioSession.sharedInstance().setActive(true)
        updateSpinner()
        #if DEBUG
        installTestProbe()
        #endif
    }

    override var prefersStatusBarHidden: Bool { true }

    override var prefersHomeIndicatorAutoHidden: Bool { !controlsVisible }

    /// 从屏幕边缘滑进来时，先给 App 一次机会（第一次滑只会出现小横条），避免调亮度时误触回到主屏幕。
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    // MARK: - 横竖屏（iPhone：跟随视频方向，可以用「横屏/竖屏」按钮切换；iPad：跟随设备方向）

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    private var orientationMask: UIInterfaceOrientationMask {
        orientation == .landscape ? .landscape : .portrait
    }

    /// 现在屏幕实际是横的还是竖的（转动中按目标尺寸算）。
    private var currentOrientation: PlayerOrientation {
        view.bounds.width > view.bounds.height ? .landscape : .portrait
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        isPad ? .all : orientationMask
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        !isPad && orientation == .landscape ? .landscapeRight : .portrait
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从小窗还原回来：转回收起之前的方向
        if let saved = orientationBeforePipHide {
            orientation = saved
            orientationBeforePipHide = nil
        }
        if homeOrientation == nil, let scene = windowScene {
            homeOrientation = scene.interfaceOrientation.isLandscape ? .landscape : .portrait
        }
        applyOrientation()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 有的系统版本在弹出动画期间不转：出现后再请求一次（已经是这个方向就什么也不做）
        applyOrientation()
        // 1.3.2：播放界面盖住首页时，存进度不让首页跟着重算（视频多了会卡进度条）
        PlayerScreen.isShowing = true
        store.holdHomeUpdates(true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 关掉或收成小窗：首页要露出来了，把这段时间存的进度、要刷新的清单补上
        PlayerScreen.isShowing = false
        store.holdHomeUpdates(false)
        NotificationCenter.default.post(name: PlayerScreen.didHide, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        controls.setRotateTitle(currentOrientation.buttonTitle)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard afterReturnTurn != nil else { return }
        returnTurnStarted = true
        let token = returnTurnToken
        #if DEBUG
        OrientationLog.shared.mark("turning")
        // 界面测试：照着手机特别忙时的样子，刚开始转就卡住 5 秒
        if ProcessInfo.processInfo.arguments.contains("-uiTestingSlowTurn") {
            DispatchQueue.main.async { Thread.sleep(forTimeInterval: 5) }
        }
        #endif
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            #if DEBUG
            OrientationLog.shared.mark("turned")
            #endif
            // 这时系统还在收拾这次转动，等它收拾完（下一轮）再退出
            DispatchQueue.main.async {
                guard let self, token == self.returnTurnToken else { return }
                self.finishReturnTurn()
            }
        }
    }

    /// 1.3.7：回首页后首页会是什么方向。首页横竖都支持、跟着手机转，所以按手机现在怎么拿；
    /// 手机平放或读不出来时，按打开播放界面之前首页的方向。
    private var returnOrientation: PlayerOrientation? {
        switch UIDevice.current.orientation {
        case .landscapeLeft, .landscapeRight: return .landscape
        case .portrait: return .portrait
        default: return homeOrientation
        }
    }

    /// 1.3.7：退出播放界面前，先把屏幕转到首页会用的方向，转完再退。
    ///
    /// 以前是转回「打开前首页的方向」并且同时开始退出：手机已经横过来拿时，先转成竖屏，
    /// 首页出来后又跟着手机转回横屏；转动和退出动画叠在一起时还会多抖几下。
    /// 现在目标就是手机的方向（首页出来不会再转），而且等转完才退，所以最多转一次。
    private func turnToReturnOrientation(then action: @escaping () -> Void) {
        guard !isPad, let target = returnOrientation, target != currentOrientation else {
            action()
            return
        }
        orientation = target
        afterReturnTurn = action
        returnTurnStarted = false
        returnTurnToken += 1
        applyOrientation()
        waitForReturnTurn(token: returnTurnToken, looks: 1)
    }

    /// 转完会自己退出（`viewWillTransition`）；这里只管万一：系统没转（请求失败），等 1.5 秒就照样退出。
    ///
    /// 1.4：已经在转就等它转完：转到一半就退，首页会按转之前的方向排版，甚至横躺在屏幕上。
    /// 半秒看一眼，数看了几眼、不数过了几秒：手机很忙时主线程会一卡好几秒，按秒数一醒来就「等太久了」，其实还没转完。
    private func waitForReturnTurn(token: Int, looks: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, token == self.returnTurnToken, self.afterReturnTurn != nil else { return }
            guard looks >= (self.returnTurnStarted ? 10 : 3) else {
                self.waitForReturnTurn(token: token, looks: looks + 1)
                return
            }
            #if DEBUG
            OrientationLog.shared.mark("gaveUp")
            #endif
            self.finishReturnTurn()
        }
    }

    private func finishReturnTurn() {
        guard let action = afterReturnTurn else { return }
        afterReturnTurn = nil
        action()
    }

    /// 把屏幕转到 `orientation`。iOS 16 以后，播放界面只支持横屏时系统不会自己转过去，要主动请求。
    private func applyOrientation() {
        guard !isPad else { return }
        setNeedsUpdateOfSupportedInterfaceOrientations()
        guard let scene = windowScene else { return }
        let wanted = orientation == .landscape ? "横屏" : "竖屏"
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientationMask)) { error in
            NSLog("Nyx：转到%@失败：%@", wanted, error.localizedDescription)
        }
    }

    private var windowScene: UIWindowScene? {
        view.window?.windowScene
            ?? presentingViewController?.view.window?.windowScene
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    @objc private func rotateTapped() {
        guard !isPad else { return }
        orientation = currentOrientation.toggled
        userChoseOrientation = true
        applyOrientation()
        scheduleAutoHide()
    }

    /// 视频文件里没写尺寸时，等能播放了按实际画面再决定一次横竖屏（用户点过按钮就不改）。
    private func refineOrientationIfUnknown() {
        guard !isPad, !userChoseOrientation,
              VideoShape(width: video.pixelWidth, height: video.pixelHeight) == .square
        else { return }
        let size = playerItem.presentationSize
        let shape = VideoShape(width: Int(size.width.rounded()), height: Int(size.height.rounded()))
        guard shape != .square else { return }
        let wanted = PlayerOrientation.initial(for: shape)
        if wanted != orientation {
            orientation = wanted
            applyOrientation()
        }
    }

    // MARK: - 初始化各部分

    private func setUpGestures() {
        pan.addTarget(self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        doubleTap.addTarget(self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        singleTap.addTarget(self, action: #selector(handleSingleTap(_:)))
        singleTap.require(toFail: doubleTap)
        longPress.addTarget(self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.5
        for recognizer in [pan, doubleTap, singleTap, longPress] as [UIGestureRecognizer] {
            recognizer.delegate = self
            view.addGestureRecognizer(recognizer)
        }
    }

    private func setUpControls() {
        controls.closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        controls.rotateButton.addTarget(self, action: #selector(rotateTapped), for: .touchUpInside)
        controls.pipButton.addTarget(self, action: #selector(pipTapped), for: .touchUpInside)
        controls.coverButton.addTarget(self, action: #selector(setCoverTapped), for: .touchUpInside)
        controls.playButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        controls.backwardButton.addTarget(self, action: #selector(backwardTapped), for: .touchUpInside)
        controls.forwardButton.addTarget(self, action: #selector(forwardTapped), for: .touchUpInside)

        let seekBar = controls.seekBar
        seekBar.duration = video.duration
        seekBar.onScrubBegan = { [weak self] in
            self?.seekBarBegan()
        }
        seekBar.onScrubChanged = { [weak self] value in
            self?.seekBarChanged(value)
        }
        seekBar.onScrubEnded = { [weak self] value in
            self?.seekBarEnded(value)
        }
        seekBar.onFineLevelChanged = { [weak self] level in
            self?.seekBarFineLevelChanged(level)
        }

        brightness.onFrameRefreshNeeded = { [weak self] in
            self?.refreshPausedFrame()
        }
        // 1.4：亮度超过 100% 时，拖动用的小图也按同样的强度调亮
        brightness.onBoostChanged = { [weak self] renderer in
            self?.frameCache.boostChanged(renderer)
        }
    }

    /// 1.4：左上角的滑动数据，平时关着（首页「…」菜单里打开）。
    private func setUpScrubStats() {
        guard LibrarySettings.shared.showsScrubStats else {
            scrubStatsView.isHidden = true
            return
        }
        updateScrubStats()
        // 每秒更新 5 次，够看清了，也不耽误拖动
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateScrubStats()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrubStatsTimer = timer
    }

    private func updateScrubStats() {
        let ready = frameCache.readySeconds(around: scrubber.currentTime)
        scrubStatsView.show(scrubber.stats.report(ScrubStats.Surroundings(
            behind: ready.behind,
            ahead: ready.ahead,
            overview: frameCache.overview.map { ($0.count, $0.spacing) },
            landing: scrubber.lastLandingMs,
            megabytes: frameCache.byteCount >> 20,
            decoding: frameCache.decodingCost,
            packing: frameCache.packingCost,
            opening: frameCache.openingCost?.average,
            isPlain: frameCache.usesPlainPictures,
            fallsBehind: frameCache.fallsBehind,
            playing: frameCache.playingFrameRate
        )))
    }

    private func setUpObservers() {
        playerItem.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.itemStatusChanged(status)
            }
            .store(in: &cancellables)

        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.updateSpinner()
                self?.frameCache.playerStatusChanged(status)
            }
            .store(in: &cancellables)

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] _ in
            // 回调就在主线程（queue: .main）
            MainActor.assumeIsolated {
                if let self {
                    self.tick()
                }
            }
        }

        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(itemDidPlayToEnd(_:)),
            name: .AVPlayerItemDidPlayToEndTime, object: playerItem
        )
        center.addObserver(
            self, selector: #selector(audioRouteChanged(_:)),
            name: AVAudioSession.routeChangeNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(audioInterrupted(_:)),
            name: AVAudioSession.interruptionNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(didEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(willEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
        center.addObserver(
            self, selector: #selector(didBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    // MARK: - 播放器状态

    private func itemStatusChanged(_ status: AVPlayerItem.Status) {
        switch status {
        case .readyToPlay:
            itemBecameReady()
        case .failed:
            showPlaybackError()
        default:
            break
        }
    }

    private func itemBecameReady() {
        guard !isReady, !isClosing else { return }
        isReady = true
        let seconds = playerItem.duration.seconds
        duration = seconds.isFinite && seconds > 0 ? seconds : video.duration
        controls.seekBar.duration = duration
        controls.coverAvailable = true

        let videoTrack = playerItem.tracks.first { $0.assetTrack?.mediaType == .video }?.assetTrack
        // 视频本身已经带画面处理（比如在「照片」里编辑过）时不能叠加增亮，亮度最高 100%。
        brightness.boostAvailable = videoTrack != nil && playerItem.videoComposition == nil
        if let videoTrack {
            Task { [weak self] in
                guard let fps = try? await videoTrack.load(.nominalFrameRate), fps > 1 else { return }
                self?.scrubber.frameDuration = 1 / Double(fps)
            }
            // 在后台量这个视频的关键帧间隔，左右滑时用它定「精确帧 / 关键帧」的门槛（读不了就按 5 秒估）
            let asset = playerItem.asset
            Task { [weak self] in
                let interval = await KeyFrameProbe.interval(of: asset)
                guard let self else { return }
                if let interval {
                    self.scrubber.keyFrameInterval = interval
                    self.frameCache.setKeyFrameInterval(interval)
                }
                #if DEBUG
                self.keyFrameProbeResult = interval.map { String(format: "%.2f", $0) } ?? "none"
                #endif
            }
        }

        watch = WatchSession(tally: store.tally(for: video.id), duration: duration, rule: Self.watchRule)

        // 拖动用的画面：在后台备好当前位置前后各 60 秒的（左右滑用），和整部片子疏疏的一套（拖进度条用）
        frameCache.prepare(duration: duration)
        if let resume = store.resumePosition(for: video.id), resume > 0, resume < duration - 1 {
            scrubber.seek(to: resume)
            showToast("从 \(TimeFormat.clock(resume)) 继续播放")
        }
        refreshTimeDisplay()
        refineOrientationIfUnknown()
        #if DEBUG
        // 界面自动测试：打开后先不播。模拟器很慢，播放中控制栏 4 秒就自动隐藏，测试来不及操作（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingStartPaused") {
            controls.setPlaying(false)
            updateSpinner()
            return
        }
        #endif
        startPlayback()
        updateSpinner()
    }

    /// 看满多少算看过一次、不到多少算误点。
    private static var watchRule: WatchRule {
        #if DEBUG
        // 界面自动测试等不了 1 分钟，缩短成几秒（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingQuickCount") {
            return WatchRule(full: 4, ignored: 1)
        }
        #endif
        return .standard
    }

    private func showPlaybackError() {
        guard !isClosing, presentedViewController == nil else { return }
        let message = playerItem.error?.localizedDescription ?? "这个视频没法播放。"
        let alert = UIAlertController(title: "播放出错", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { [weak self] _ in
            self?.close()
        })
        present(alert, animated: true)
    }

    /// 每秒 30 次：更新进度条和时间；播放中每 5 秒存一次进度。
    private func tick() {
        guard isReady, !isClosing else { return }
        frameCache.playbackMoved(to: scrubber.currentTime)
        // 1.6：手指在拖的时候播放器是停着的，那段时间另外算（见 dragged）
        if !scrubber.isScrubbing {
            watch?.tick(position: scrubber.currentTime, time: CACurrentMediaTime(), rate: Double(player.rate))
        }
        if controlsVisible, !scrubber.isScrubbing, !controls.seekBar.isDragging {
            refreshTimeDisplay()
        }
        // 1.3.2：手指正在拖（进度条或左右滑）时不存，松手后下一次再存，拖的时候主线程只管跟手
        if wantsToPlay, !scrubber.isScrubbing, !controls.seekBar.isDragging, CACurrentMediaTime() - lastSaveTime >= 5 {
            saveProgress()
        }
    }

    private func refreshTimeDisplay() {
        let now = scrubber.currentTime
        controls.seekBar.setValue(now)
        controls.setTime(current: now, duration: duration)
    }

    /// 存进度和「看过几次」。`position`：不是现在的位置时才传（放完了存片尾）。
    private func saveProgress(at position: Double? = nil) {
        guard isReady, duration > 0, var session = watch else { return }
        lastSaveTime = CACurrentMediaTime()
        store.save(id: video.id, position: position ?? scrubber.currentTime, duration: duration, watch: &session)
        watch = session
    }

    // MARK: - 播放 / 暂停

    private func startPlayback() {
        guard isReady, !isClosing else { return }
        if duration > 0, scrubber.currentTime >= duration - 0.25 {
            scrubber.seek(to: 0)
        }
        wantsToPlay = true
        player.play()
        controls.setPlaying(true)
        scheduleAutoHide()
    }

    private func pausePlayback() {
        wantsToPlay = false
        resumesAfterPip = false
        player.pause()
        controls.setPlaying(false)
        saveProgress()
        hideControlsTask?.cancel()
    }

    @objc private func playPauseTapped() {
        if wantsToPlay {
            pausePlayback()
        } else {
            startPlayback()
        }
    }

    @objc private func backwardTapped() {
        jump(by: -Double(DoubleTapAccumulator.step))
        scheduleAutoHide()
    }

    @objc private func forwardTapped() {
        jump(by: Double(DoubleTapAccumulator.step))
        scheduleAutoHide()
    }

    private func jump(by seconds: Double) {
        guard isReady, duration > 0 else { return }
        let target = SwipeSeek.clamp(scrubber.currentTime + seconds, duration: duration)
        scrubber.seek(to: target)
        refreshTimeDisplay()
    }

    /// 暂停时改了增亮强度：原地精确跳一下，让当前画面按新的强度重画。
    private func refreshPausedFrame() {
        guard isReady, player.timeControlStatus == .paused, !scrubber.isScrubbing else { return }
        scrubber.seek(to: scrubber.currentTime)
    }

    // MARK: - 设为封面（1.3.5）

    /// 暂停时把屏幕上这一帧存成首页封面（和「重选缩略图」里自己选的存法一样，一直记住）。
    /// 只截一帧、只在暂停时（按钮播放中是藏着的），不碰拖动和播放器的跳转。
    @objc private func setCoverTapped() {
        guard isReady, !wantsToPlay, !isSavingCover, !scrubber.isScrubbing, !controls.seekBar.isDragging else { return }
        isSavingCover = true
        let time = playerItem.currentTime()
        let generator = AVAssetImageGenerator(asset: playerItem.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = ThumbnailLoader.coverSize
        // 要的就是屏幕上这一帧，不许取附近的
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // 「照片」里编辑过的视频带着自己的画面处理，封面也按处理后的样子截；增亮不算（那是看片时临时加的）
        if !brightness.boostAvailable, let composition = playerItem.videoComposition {
            generator.videoComposition = composition
        }
        let video = video
        Task { [weak self] in
            let result = try? await generator.image(at: time)
            guard let self else { return }
            self.isSavingCover = false
            guard let result else {
                self.showToast("没截到画面，请再试一次")
                return
            }
            let actual = CMTimeGetSeconds(result.actualTime)
            let seconds = actual.isFinite ? actual : CMTimeGetSeconds(time)
            if ThumbnailChoices.shared.choose(UIImage(cgImage: result.image), at: seconds, for: video) {
                self.showToast("已设为封面（\(TimeFormat.clock(seconds))）")
            } else {
                self.showToast("没存上，手机空间可能不够了")
            }
        }
    }

    // MARK: - 关闭

    @objc private func closeTapped() {
        close()
    }

    /// 关掉播放界面。`completion`：完全退出后再做的事（1.2：别的 App 分享进来一个视频时，先关掉正在放的再打开新的）。
    func close(then completion: (() -> Void)? = nil) {
        guard !isClosing else { return }
        #if DEBUG
        OrientationLog.shared.mark("close")
        #endif
        afterReturnTurn = nil // 收成小窗的转动还没完就关掉：不再执行那次收起
        scrubber.endScrubbing(at: nil)
        saveProgress()
        isClosing = true
        player.pause()
        brightness.restoreScreen(currentScreen)
        if pipActive {
            pipController?.stopPictureInPicture()
        }
        tearDown()
        // 播放界面已经收起（只剩小窗）：没有界面要退，直接收尾
        guard presentingViewController != nil else {
            pipHidden = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            completion?()
            return
        }
        // iPhone：先转到首页会用的方向（跟着手机），转完再退出
        turnToReturnOrientation { [weak self] in
            guard let self else { return }
            let window = self.view.window
            HomeLayout.checkSoon(in: window)
            self.dismiss(animated: completion == nil) {
                #if DEBUG
                OrientationLog.shared.mark("dismissed")
                #endif
                HomeLayout.checkSoon(in: window)
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                completion?()
            }
        }
    }

    private func tearDown() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        cancellables.removeAll()
        scrubStatsTimer?.invalidate()
        scrubStatsTimer = nil
        frameCache.shutDown()
        if watchingDeviceOrientation {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
            watchingDeviceOrientation = false
        }
        pipController?.canStartPictureInPictureAutomaticallyFromInline = false
        pipController?.delegate = nil
        if PictureInPictureKeeper.hidden === self {
            PictureInPictureKeeper.hidden = nil
        }
        NotificationCenter.default.removeObserver(self)
        for task in [hideControlsTask, spinnerTask, doubleTapResetTask, brightnessHideTask, toastTask, backgroundPauseTask] {
            task?.cancel()
        }
        #if DEBUG
        testProbeTimer?.invalidate()
        testProbeTimer = nil
        #endif
    }

    private var currentScreen: UIScreen? {
        view.window?.windowScene?.screen
    }

    // MARK: - 系统事件

    @objc nonisolated private func itemDidPlayToEnd(_ note: Notification) {
        Task { @MainActor in
            self.playbackEnded()
        }
    }

    private func playbackEnded() {
        guard !isClosing else { return }
        wantsToPlay = false
        controls.setPlaying(false)
        // 看完了：下次从头播
        watch?.playedToEnd()
        saveProgress(at: duration)
        setControls(visible: true)
    }

    /// 拔掉耳机或断开蓝牙耳机：暂停，防止突然外放。
    @objc nonisolated private func audioRouteChanged(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
        else { return }
        Task { @MainActor in
            self.pauseFromSystem()
        }
    }

    /// 来电、闹钟等打断：系统已经暂停了播放器，这里同步按钮状态。
    @objc nonisolated private func audioInterrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began
        else { return }
        Task { @MainActor in
            self.pauseFromSystem()
        }
    }

    private func pauseFromSystem() {
        notePip("系统打断")
        resumesAfterPip = false
        guard !isClosing, wantsToPlay else { return }
        pausePlayback()
        setControls(visible: true)
    }

    /// 切到后台：恢复原来的屏幕亮度、存进度。小窗在播（或正要自动变小窗）就接着播，否则暂停。
    @objc private func didEnterBackground() {
        guard !isClosing else { return }
        // 后台占着大块内存容易被系统关掉，系统也不让用解码器：备好的画面先扔掉，回来再备
        frameCache.setInBackground(true, at: scrubber.currentTime)
        brightness.restoreScreen(currentScreen)
        saveProgress()
        notePip("进后台(想播\(wantsToPlay),小窗\(pipActive),能开\(pipController?.isPictureInPicturePossible == true))")
        guard wantsToPlay, !pipActive else { return }
        if let pip = pipController, pip.canStartPictureInPictureAutomaticallyFromInline, pip.isPictureInPicturePossible {
            // 系统正在把画面变成小窗（有时比这个通知晚一点到）：等一下，小窗没起来再暂停
            backgroundPauseTask?.cancel()
            backgroundPauseTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard let self, !Task.isCancelled, !self.isClosing else { return }
                if !self.pipActive, UIApplication.shared.applicationState == .background, self.wantsToPlay {
                    self.notePip("小窗没起来就停下")
                    self.pausePlayback()
                }
            }
            return
        }
        pausePlayback()
    }

    @objc private func willEnterForeground() {
        guard !isClosing else { return }
        notePip("回来")
        backgroundPauseTask?.cancel()
        backgroundPauseTask = nil
        frameCache.setInBackground(false, at: scrubber.currentTime)
        brightness.reapplyScreen(currentScreen)
    }

    /// 1.3：回桌面自动变了小窗，用户又直接点开 Nyx（播放界面还在）：关掉小窗，接着在大画面里播。
    @objc private func didBecomeActive() {
        notePip("在前台了(想播\(wantsToPlay),小窗\(pipActive))")
        guard !isClosing, pipActive, !pipHidden, presentingViewController != nil else { return }
        stopPictureInPicture()
    }

    /// 1.4：Nyx 自己关小窗，换回大画面。视频正在播的话，关掉以后要接着播：
    /// 机器很忙时，系统关小窗会顺手把播放器停下（iPad 模拟器上碰到过一次）。
    private func stopPictureInPicture() {
        resumesAfterPip = wantsToPlay
        pipController?.stopPictureInPicture()
        #if DEBUG
        // 界面测试：照着系统偶尔会做的那样，关小窗时把播放器停下
        if ProcessInfo.processInfo.arguments.contains("-uiTestingPauseWhenPipStops") {
            player.pause()
        }
        #endif
    }

    // MARK: - 控制栏

    private func setControls(visible: Bool) {
        controlsVisible = visible
        if visible {
            refreshTimeDisplay()
            controls.isHidden = false
        }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.controls.alpha = visible ? 1 : 0
        } completion: { _ in
            // 淡出后整个拿掉：隐藏的按钮不会再挡住任何触摸
            if !self.controlsVisible {
                self.controls.isHidden = true
            }
        }
        scrubHUD.topOffset = visible ? 60 : 12
        setNeedsUpdateOfHomeIndicatorAutoHidden()
        if visible {
            scheduleAutoHide()
        } else {
            hideControlsTask?.cancel()
        }
    }

    /// 播放中 4 秒没操作就隐藏控制栏；暂停时一直显示。
    private func scheduleAutoHide() {
        hideControlsTask?.cancel()
        guard controlsVisible, wantsToPlay else { return }
        hideControlsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.wantsToPlay, !self.isInteracting {
                self.setControls(visible: false)
            }
        }
    }

    private var isInteracting: Bool {
        panMode != .none || scrubber.isScrubbing || controls.seekBar.isDragging || isSpeeding
    }

    // MARK: - 转圈（缓冲超过 0.6 秒才显示，拖动时从不显示）

    private var isBuffering: Bool {
        !isReady || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
    }

    private var spinnerAllowed: Bool {
        !isClosing && !scrubber.isScrubbing && !controls.seekBar.isDragging
    }

    private func updateSpinner() {
        if isBuffering, spinnerAllowed {
            guard spinnerTask == nil, !spinner.isAnimating else { return }
            spinnerTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let self, !Task.isCancelled else { return }
                self.spinnerTask = nil
                if self.isBuffering, self.spinnerAllowed {
                    self.spinner.startAnimating()
                    self.controls.centerButtonsHidden = true
                }
            }
        } else {
            spinnerTask?.cancel()
            spinnerTask = nil
            if spinner.isAnimating {
                spinner.stopAnimating()
                controls.centerButtonsHidden = false
            }
        }
    }

    // MARK: - 手势

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 控制栏显示时，按在按钮、进度条上的触摸交给它们自己
        if isOnControl(touch.view) { return false }
        guard gestureRecognizer === pan else { return true }
        // 最上、最下边缘留给系统手势（通知中心、回主屏幕）
        let point = touch.location(in: view)
        let insets = view.safeAreaInsets
        let top = max(insets.top, 20)
        let bottom = max(insets.bottom, 20)
        guard point.y > top, point.y < view.bounds.height - bottom else { return false }
        if pan.numberOfTouches == 0 {
            panTouchStart = point
            if isReady { scrubber.fingerDown() }
        }
        return true
    }

    private func isOnControl(_ touched: UIView?) -> Bool {
        var current = touched
        while let candidate = current, candidate !== view {
            if candidate is UIControl { return true }
            current = candidate.superview
        }
        return false
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            // 按「手指按下的位置 → 现在的位置」判断方向；拿不到按下的位置时用速度判断
            let location = recognizer.location(in: view)
            let translation = recognizer.translation(in: view)
            let start = panTouchStart ?? CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            let velocity = recognizer.velocity(in: view)
            let axis = PanAxis.decide(
                dx: Double(location.x - start.x),
                dy: Double(location.y - start.y),
                velocityX: Double(velocity.x),
                velocityY: Double(velocity.y)
            )
            #if DEBUG
            // 记下系统在「开始滑动」那一刻报的数，自动测试的日志里能看到（t：系统报的位移，d：按下点算的位移，v：速度）
            lastPanBegan = String(
                format: "t%.1f,%.1f d%.1f,%.1f v%.0f,%.0f",
                translation.x, translation.y, location.x - start.x, location.y - start.y, velocity.x, velocity.y
            )
            #endif
            switch axis {
            case .horizontal:
                if isReady, duration > 0 {
                    panMode = .seek
                    beginSwipeSeek()
                } else {
                    panMode = .none
                }
            case .vertical:
                if start.x < view.bounds.width / 2 {
                    panMode = .brightness
                    beginBrightness()
                } else {
                    panMode = .none
                }
            }
            // 从「手指确认开始滑动」的那一点开始计算，和安卓版一样
            recognizer.setTranslation(.zero, in: view)
        case .changed:
            let translation = recognizer.translation(in: view)
            switch panMode {
            case .seek:
                updateSwipeSeek(dx: Double(translation.x))
            case .brightness:
                updateBrightness(dragUp: Double(-translation.y))
            case .none:
                break
            }
        case .ended, .cancelled, .failed:
            switch panMode {
            case .seek:
                endSwipeSeek()
            case .brightness:
                endBrightness()
            case .none:
                break
            }
            panMode = .none
            panTouchStart = nil
        default:
            break
        }
    }

    // MARK: 左右滑动快进

    private func beginSwipeSeek() {
        hideControlsTask?.cancel()
        swipeStart = scrubber.currentTime
        swipeTarget = swipeStart
        scrubber.beginScrubbing(
            source: .swipe,
            secondsPerPoint: SwipeSeek.fullWidthSeconds / max(Double(view.bounds.width), 1)
        )
        watch?.dragBegan(position: swipeStart, time: CACurrentMediaTime())
        updateSpinner()
        showSwipeHUD()
    }

    private func updateSwipeSeek(dx: Double) {
        swipeTarget = SwipeSeek.target(
            start: swipeStart,
            dx: dx,
            width: Double(view.bounds.width),
            duration: duration
        )
        scrubber.scrub(to: swipeTarget)
        watch?.dragged(to: swipeTarget, time: CACurrentMediaTime())
        showSwipeHUD()
        if controlsVisible {
            controls.seekBar.setValue(swipeTarget)
            controls.setTime(current: swipeTarget, duration: duration)
        }
    }

    private func endSwipeSeek() {
        scrubber.endScrubbing(at: swipeTarget)
        scrubHUD.hide()
        updateSpinner()
        scheduleAutoHide()
    }

    private func showSwipeHUD() {
        scrubHUD.show(
            target: swipeTarget,
            duration: duration,
            delta: swipeTarget - swipeStart,
            fineLevel: 0,
            showLine: !controlsVisible
        )
    }

    // MARK: 进度条

    private func seekBarBegan() {
        guard isReady else { return }
        hideControlsTask?.cancel()
        scrubber.beginScrubbing(source: .seekBar, secondsPerPoint: controls.seekBar.secondsPerPoint)
        watch?.dragBegan(position: scrubber.currentTime, time: CACurrentMediaTime())
        updateSpinner()
    }

    private func seekBarChanged(_ value: Double) {
        guard isReady else { return }
        scrubber.scrub(to: value)
        watch?.dragged(to: value, time: CACurrentMediaTime())
        controls.setTime(current: value, duration: duration)
    }

    private func seekBarFineLevelChanged(_ level: Int) {
        if scrubber.isScrubbing {
            scrubber.secondsPerPoint = controls.seekBar.secondsPerPoint
        }
        if level > 0 {
            scrubHUD.show(
                target: controls.seekBar.value,
                duration: duration,
                delta: nil,
                fineLevel: level,
                showLine: false
            )
        } else {
            scrubHUD.hide()
        }
    }

    private func seekBarEnded(_ value: Double) {
        guard isReady else { return }
        scrubber.endScrubbing(at: value)
        scrubHUD.hide()
        updateSpinner()
        scheduleAutoHide()
    }

    // MARK: 亮度

    private func beginBrightness() {
        brightnessHideTask?.cancel()
        brightnessStart = brightness.startTotal(screen: currentScreen)
        brightnessHUD.update(total: brightnessStart, maxTotal: brightness.maxTotal)
        UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState]) {
            self.brightnessHUD.alpha = 1
        }
    }

    private func updateBrightness(dragUp: Double) {
        let total = BrightnessLevel.total(start: brightnessStart, dragUp: dragUp, maxTotal: brightness.maxTotal)
        brightness.apply(total: total, screen: currentScreen)
        brightnessHUD.update(total: brightness.total, maxTotal: brightness.maxTotal)
    }

    private func endBrightness() {
        brightness.gestureEnded()
        brightnessHideTask?.cancel()
        brightnessHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState]) {
                self.brightnessHUD.alpha = 0
            }
        }
        scheduleAutoHide()
    }

    // MARK: 单击、双击、长按

    @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
        // 连续双击快进的 0.75 秒内，单击不切换控制栏（和安卓版一样）
        guard doubleTaps.total == 0 else { return }
        setControls(visible: !controlsVisible)
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard isReady, duration > 0 else { return }
        let forward = recognizer.location(in: view).x >= view.bounds.width / 2
        let total = doubleTaps.register(forward: forward)
        jump(by: forward ? Double(DoubleTapAccumulator.step) : -Double(DoubleTapAccumulator.step))
        doubleTapView.show(forward: forward, seconds: abs(total))
        doubleTapResetTask?.cancel()
        doubleTapResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard let self, !Task.isCancelled else { return }
            self.doubleTaps.reset()
            self.doubleTapView.hide()
        }
        scheduleAutoHide()
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            // 只在播放中才加速
            guard isReady, wantsToPlay, player.rate > 0 else { return }
            isSpeeding = true
            hideControlsTask?.cancel()
            player.rate = 2
            speedPill.set(text: "2.0 倍速", symbol: "forward.fill")
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState]) {
                self.speedPill.alpha = 1
            }
        case .ended, .cancelled, .failed:
            guard isSpeeding else { return }
            isSpeeding = false
            if wantsToPlay {
                player.rate = 1
            }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) {
                self.speedPill.alpha = 0
            }
            scheduleAutoHide()
        default:
            break
        }
    }

    // MARK: - 小提示

    private func showToast(_ text: String) {
        toastPill.set(text: text)
        toastTask?.cancel()
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) {
            self.toastPill.alpha = 1
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState]) {
                self.toastPill.alpha = 0
            }
        }
    }

    // MARK: - 画中画（1.3）

    /// 界面测试用：回桌面、开关小窗时都发生了什么，记成「事件@打开以后第几秒/放到第几秒」。
    /// 小窗的测试没过时，靠它看出是谁把视频停下的。正式包里什么都不做。
    private func notePip(_ event: @autoclosure () -> String) {
        #if DEBUG
        let entry = event() + String(format: "@%.1f/%.1f", CACurrentMediaTime() - openedAt, player.currentTime().seconds)
        pipLog.append(entry)
        if pipLog.count > 24 { pipLog.removeFirst() }
        // 也写进系统日志：和系统自己开、关小窗的记录对得上先后
        NSLog("Nyx 小窗：%@", entry)
        #endif
    }

    #if DEBUG
    /// 界面测试用：播放速度一变，记下系统说的原因（有人调了暂停、切到后台、被打断）；媒体服务断了也记。
    private func watchWhoStopsPlayback() {
        NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification, object: player)
            .map { Self.reason(of: $0) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reason in
                guard let self else { return }
                self.notePip("速度\(self.player.rate)因为\(reason)")
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereLostNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.notePip("媒体服务断了") }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.notePip("媒体服务重启了") }
            .store(in: &cancellables)
    }

    nonisolated private static func reason(of note: Notification) -> String {
        guard let value = note.userInfo?[AVPlayer.rateDidChangeReasonKey] else { return "没说" }
        let text = (value as? AVPlayer.RateDidChangeReason)?.rawValue ?? String(describing: value)
        return text.replacingOccurrences(of: "AVPlayerRateDidChangeReason", with: "")
    }
    #endif

    private func setUpPictureInPicture() {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let pip = AVPictureInPictureController(playerLayer: playerView.playerLayer)
        else {
            controls.pipButton.isHidden = true
            return
        }
        pip.delegate = self
        // 播放中回到桌面、切到别的 App：自动变小窗
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        pipController = pip
        controls.pipButton.isEnabled = pip.isPictureInPicturePossible
        pip.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] possible in
                self?.controls.pipButton.isEnabled = possible
            }
            .store(in: &cancellables)
        // 在小窗上点了播放 / 暂停：同步播放界面的按钮和「想不想播」
        player.publisher(for: \.rate)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] rate in
                guard let self, self.pipActive, !self.isClosing else { return }
                self.syncPlayStateFromPlayer(rate: rate)
            }
            .store(in: &cancellables)
        #if DEBUG
        watchWhoStopsPlayback()
        #endif
    }

    @objc private func pipTapped() {
        guard let pip = pipController, pip.isPictureInPicturePossible, !pipActive else { return }
        if !wantsToPlay {
            startPlayback()
        }
        pipFromButton = true
        pip.startPictureInPicture()
    }

    private func syncPlayStateFromPlayer(rate: Float) {
        let playing = rate > 0
        guard playing != wantsToPlay else { return }
        notePip(playing ? "播放器自己播了" : "播放器自己停了")
        wantsToPlay = playing
        controls.setPlaying(playing)
        if !playing {
            saveProgress()
        }
    }

    private func pipWillStart() {
        notePip("小窗要开")
        pipActive = true
        backgroundPauseTask?.cancel()
        backgroundPauseTask = nil
        if scrubber.isScrubbing {
            scrubber.endScrubbing(at: nil)
            scrubHUD.hide()
        }
        if isSpeeding {
            isSpeeding = false
            speedPill.alpha = 0
            if wantsToPlay { player.rate = 1 }
        }
        frameCache.setSuspended(true, at: scrubber.currentTime)
        #if DEBUG
        pipStartCount += 1
        #endif
    }

    private func pipDidStart() {
        notePip("小窗开了")
        guard pipFromButton else { return }
        pipFromButton = false
        hideForPictureInPicture()
    }

    private func pipFailedToStart(_ error: Error) {
        NSLog("Nyx：小窗没打开：%@", error.localizedDescription)
        notePip("小窗没开成")
        pipActive = false
        pipFromButton = false
        frameCache.setSuspended(false, at: scrubber.currentTime)
        if presentingViewController != nil {
            showToast("小窗没打开")
        }
    }

    private func pipDidStop() {
        notePip("小窗关了(想播\(wantsToPlay),接着播\(resumesAfterPip),速度\(player.rate))")
        pipActive = false
        pipFromButton = false
        guard !isClosing else { return }
        // 小窗上点了关闭（不是还原），播放界面又已经收起：整个关掉，进度已存好
        if pipHidden {
            pipHidden = false
            close()
            return
        }
        frameCache.setSuspended(false, at: scrubber.currentTime)
        syncPlayStateFromPlayer(rate: player.rate)
        // 已经放到片尾的不算停下（再播就从头放了）；人又离开 Nyx 了也不播
        if resumesAfterPip, !wantsToPlay, UIApplication.shared.applicationState != .background,
           duration <= 0 || scrubber.currentTime < duration - 0.5 {
            startPlayback()
            #if DEBUG
            pipResumeCount += 1
            #endif
        }
        resumesAfterPip = false
        refreshTimeDisplay()
        if wantsToPlay {
            scheduleAutoHide()
        } else {
            setControls(visible: true)
        }
    }

    /// 点按钮打开小窗后：收起播放界面回到首页，小窗接着播。播放器和这个界面都留着，还原时原样弹回来。
    private func hideForPictureInPicture() {
        guard !isClosing, presentingViewController != nil else { return }
        #if DEBUG
        OrientationLog.shared.mark("pipHide")
        #endif
        pipHidden = true
        PictureInPictureKeeper.hidden = self
        saveProgress()
        hideControlsTask?.cancel()
        brightness.restoreScreen(currentScreen)
        // 还原时转回现在的方向（没转的话就是原样）
        orientationBeforePipHide = orientation
        turnToReturnOrientation { [weak self] in
            guard let self, self.pipHidden, !self.isClosing, self.presentingViewController != nil else { return }
            let window = self.view.window
            HomeLayout.checkSoon(in: window)
            self.dismiss(animated: true) { HomeLayout.checkSoon(in: window) }
        }
    }

    /// 把收起的播放界面弹回来（小窗上点「还原」，或在首页又点了同一个视频）。
    private func presentAgain(completion: @escaping () -> Void) {
        guard pipHidden, !isClosing else {
            completion()
            return
        }
        pipHidden = false
        if PictureInPictureKeeper.hidden === self {
            PictureInPictureKeeper.hidden = nil
        }
        // 1.3.7：还在转向首页方向、还没退出就点了还原：不退了，转回原来的方向
        if presentingViewController != nil {
            afterReturnTurn = nil
            if let saved = orientationBeforePipHide {
                orientation = saved
                orientationBeforePipHide = nil
                applyOrientation()
            }
            completion()
            return
        }
        guard let presenter = PlayerLauncher.topViewController() else {
            completion()
            return
        }
        presenter.present(self, animated: true) { [weak self] in
            if let self {
                self.brightness.reapplyScreen(self.currentScreen)
                self.frameCache.moved(to: self.scrubber.currentTime)
            }
            completion()
        }
    }

    /// 在首页又点了正在小窗里播的视频：弹回播放界面，关掉小窗，进度接着走。
    func restoreFromPictureInPicture() {
        presentAgain { [weak self] in
            guard let self, self.pipActive else { return }
            self.stopPictureInPicture()
        }
    }

    var videoID: String { video.id }

    // MARK: - 界面自动测试用的探针（只在 Debug 编译里有，正式安装包里没有）

    #if DEBUG
    private let testProbe = UILabel()
    private var testProbeTimer: Timer?
    private var lastPanBegan = "-"
    /// 量出来的关键帧间隔（秒）；还没量完是「-」，读不了是「none」
    private var keyFrameProbeResult = "-"

    /// 一个看不见的小标签，每 0.1 秒把播放位置、横竖屏、控制栏状态写进无障碍文字里，测试程序读它。
    private func installTestProbe() {
        testProbe.isAccessibilityElement = true
        testProbe.accessibilityIdentifier = "player.probe"
        testProbe.isUserInteractionEnabled = false
        testProbe.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
        view.addSubview(testProbe)
        updateTestProbe()
        testProbeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateTestProbe()
            }
        }
    }

    private func updateTestProbe() {
        let landscape = view.bounds.width > view.bounds.height
        let around = frameCache.readySeconds(around: scrubber.currentTime)
        if player.rate > 0 {
            bestAheadWhilePlaying = max(bestAheadWhilePlaying, around.ahead)
        }
        if frameCache.fallsBehind, !wasFallingBehind { timesFellBehind += 1 }
        wasFallingBehind = frameCache.fallsBehind
        // 分成两段拼、写明类型：写成一大串，编译器会算不过来（报 unable to type-check）
        let playback: [String] = [
            "pos=" + String(format: "%.2f", scrubber.currentTime),
            "ready=" + (isReady ? "1" : "0"),
            "playing=" + (player.rate > 0 ? "1" : "0"),
            "orient=" + (landscape ? "landscape" : "portrait"),
            "controls=" + (controlsVisible ? "visible" : "hidden"),
            "pan=\(panMode)",
            "bright=\(brightness.total)", // 整数：不能用 %f 格式化（会读出 0）
            "boost=" + (brightness.boostAttached ? "1" : "0"),
            "began=" + lastPanBegan,
            // 发过的精确 / 关键帧跳转次数，精确跳转一次实测要多少毫秒（往前/往后），关键帧间隔（秒）
            "seeks=\(scrubber.exactSeekCount)/\(scrubber.keyFrameSeekCount)",
            "cost=" + String(format: "%.0f/%.0f", scrubber.forwardSeekCost * 1000, scrubber.backwardSeekCost * 1000),
            "gop=" + keyFrameProbeResult,
            // 1.2.1：备好了几张画面、拖动时换过几次备好的画面、最后盖上的那张的时间
            "cache=\(frameCache.frameCount)",
            "hits=\(scrubber.cachedFrameCount)",
            "overlay=" + (scrubber.lastOverlayTime.map { String(format: "%.2f", $0) } ?? "-"),
            // 1.3.3：开过几次后台解码 / 同时最多几个在跑；上次松手后多少毫秒画面才停到手指下
            "jobs=\(frameCache.jobsStarted)/\(frameCache.peakRunningJobs)",
            "land=" + (scrubber.lastLandingMs.map { String(format: "%.0f", $0) } ?? "-"),
            // 1.3.4：上一次（或正在进行的）拖动的实测数字，格式见 ScrubStats.summary
            "sw=" + scrubber.stats.summary(now: CACurrentMediaTime()),
            "behind=\(frameCache.framesBefore(scrubber.currentTime, seconds: 15))",
        ]
        let prepared: [String] = [
            // 1.4：前后各连着备好了多少秒、一共占多少 MB（后面带 plain 是没压缩）
            "around=" + String(format: "%.1f/%.1f", around.behind, around.ahead),
            "mem=\(frameCache.byteCount >> 20)" + (frameCache.usesPlainPictures ? "plain" : ""),
            // 1.4：播放时备得比播得慢，先停着
            "slow=" + (frameCache.fallsBehind ? "1" : "0"),
            // 1.4：播放中往前最多备好过几秒、备不过来停过几次。App 自己记着：云端模拟器忙的时候，测试问一次探针要好几秒
            "best=" + String(format: "%.1f", bestAheadWhilePlaying),
            "gaveUp=\(timesFellBehind)",
            // 1.5：整部片子那套：备了几张 / 平均隔多久一张（秒）/ 还有几个关键帧没备；没有这一套是「-」
            "ov=" + (frameCache.overview.map { "\($0.count)/" + String(format: "%.1f", $0.spacing) + "/\($0.pending)" } ?? "-"),
            // 1.5：播放器实际每秒放出来几张 / 片子每秒几张；掉过帧、这一阵不赶着备（1）
            "fps=" + (frameCache.playingFrameRate.map { String(format: "%.1f/%.1f", $0.rate, $0.nominal) } ?? "-"),
            "careful=" + (frameCache.isCautious ? "1" : "0"),
            // 1.5：后台走一帧片子要多少毫秒（解、缩小、压缩）
            "dec=" + (frameCache.decodingCost.map { String(format: "%.1f", $0 * 1000) } ?? "-"),
            // 1.4：解一会儿、歇一会儿的时候：歇过几次、每次平均忙 / 歇多少毫秒、催过解码器几次
            "fill=" + frameCache.fillingPace,
            // 1.4：解开一张（调亮时连调亮一起）要多少毫秒：平均/最长
            "open=" + (frameCache.openingCost.map { String(format: "%.0f/%.0f", $0.average * 1000, $0.longest * 1000) } ?? "-"),
            // 1.3：画中画支不支持（没按钮就是 0）、现在能不能开、开过几次
            "pip=" + (pipController == nil ? "unsupported" : (pipActive ? "active" : "off")),
            "pipPossible=" + (pipController?.isPictureInPicturePossible == true ? "1" : "0"),
            "pipStarts=\(pipStartCount)",
            "pipResumes=\(pipResumeCount)",
            // 1.6：这次打开看了几秒（放的 + 手指拖的）
            "watched=" + String(format: "%.1f", watch?.watched ?? 0),
        ]
        // 1.5：回桌面、开关小窗时发生的事，见 notePip
        let smallWindow = "pipLog=" + (pipLog.isEmpty ? "-" : pipLog.joined(separator: " "))
        let text = (playback + prepared + [smallWindow]).joined(separator: ";")
        // 内容没变就不重设
        if testProbe.accessibilityLabel != text {
            testProbe.accessibilityLabel = text
        }
    }
    #endif
}


// MARK: - 画中画的系统回调（都在主线程上来）

extension PlayerViewController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        MainActor.assumeIsolated { self.pipWillStart() }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        MainActor.assumeIsolated { self.pipDidStart() }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        MainActor.assumeIsolated { self.pipFailedToStart(error) }
    }

    #if DEBUG
    nonisolated func pictureInPictureControllerWillStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        MainActor.assumeIsolated { self.notePip("小窗要关") }
    }
    #endif

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        MainActor.assumeIsolated { self.pipDidStop() }
    }

    /// 小窗上点了「还原」：播放界面收起了就弹回来，没收起（自动小窗）就直接回去。
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        MainActor.assumeIsolated {
            self.presentAgain {
                completionHandler(true)
            }
        }
    }
}

/// 点按钮开小窗后播放界面收起了，这里留着它（播放器、小窗都挂在它身上），还原时再弹出来。
@MainActor
enum PictureInPictureKeeper {
    static var hidden: PlayerViewController?
}
