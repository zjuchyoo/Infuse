import Combine
import SwiftUI
import UIKit

/// 手机横过来、竖回去，首页的列表还停在原来的地方（1.6）。铺在所有卡片背后，看不见，也点不到。
///
/// 系统自己保不住：竖着一行 2 张，横着一行 3 张，一共多高差得很远，它却还停在原来那么远的地方，那里已经是别的视频了。
/// 最常碰到的是横着拿手机看完一个视频，退出来，再竖回去。
///
/// 做法：一直记着用户自己滚到了哪。宽度一变（或者状态栏藏了、露了），就算出那个地方现在在哪（见 HomeScroll），滚过去；记着的不变，所以转回来一点不差。
/// 用户再滚一下，才从新的地方重新记。找不到系统的滚动视图时什么也不做，和没有它一样。
///
/// 放回去要在系统排版的那一下里做完（`layoutSubviews`）。等排完再挪就晚了一拍，不对的地方已经画到屏幕上：
/// 横着退出视频，播放界面往下滑，底下先露出别的视频，再跳到原来那几个。
struct HomeScrollKeeper: UIViewRepresentable {
    let size: HomeCardSize
    let count: Int
    /// 顶上状态栏占多高。它藏了、露了，列表不一定会动，得靠这个数变了来叫醒下面的 HomeScrollKeeperView
    let statusBar: CGFloat

    func makeUIView(context: Context) -> HomeScrollKeeperView { HomeScrollKeeperView() }

    func updateUIView(_ view: HomeScrollKeeperView, context: Context) {
        view.size = size
        view.count = count
        view.statusBar = statusBar
        view.lookSoon()
    }
}

final class HomeScrollKeeperView: UIView {
    var size = HomeCardSize.small
    var count = 0
    var statusBar: CGFloat = 0 { didSet { if statusBar != oldValue { note("首页说状态栏 \(Int(oldValue)) → \(Int(statusBar))") } } }

    private weak var scroll: UIScrollView?
    private var watching: AnyCancellable?

    /// 用户自己滚到的地方，和当时是怎么摆的
    private var chosen: HomeScroll?
    /// 上次看的时候，卡片一共占多宽、列表有多宽、顶上状态栏占多高。
    /// 看视频时状态栏是藏着的，旧 iPad（iPadOS 16.1 上看到的）会把这一条还给首页，列表跟着挪 24：那是系统挪的，不是用户滚的
    private var shape: [CGFloat] = []
    /// 替用户滚到了哪。用户后来自己滚过，就是 nil
    private var placed: Double?
    /// 刚换了宽度、状态栏刚藏刚露、刚从播放界面底下回来时，系统可能还会自己挪几下：接下来这么多帧里一直扶着
    private var framesToHold = 0
    private var link: CADisplayLink?
    /// 一轮里最多还能挪几次。万一系统和我们互相推，不能在一次排版里推个没完，那样整个 App 会卡住
    private var movesLeft = HomeScrollKeeperView.movesPerRound
    private static let movesPerRound = 5

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("不从文件里建") }

    static let lab = UserDefaults.standard.string(forKey: "labKeeper") ?? "new"
    private func note(_ text: String) {
        #if DEBUG
        ScrollRecorder.shared.note("扶手：" + text)
        #endif
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        HomeScroll.labOld = Self.lab == "old"
        note(window == nil ? "离开屏幕" : "回到屏幕，窗口顶上 \(Int(window!.safeAreaInsets.top))，记着 \(chosen.map { "\(Int($0.y))/\(Int($0.topInset))" } ?? "没有")")
        if Self.lab == "off" { return }
        guard window != nil else { return }
        var parent = superview
        while let current = parent, !(current is UIScrollView) { parent = current.superview }
        if let found = parent as? UIScrollView, found !== scroll {
            scroll = found
            watching = found.publisher(for: \.contentOffset).sink { [weak self] _ in self?.moved() }
        }
        if chosen != nil { hold() }
        setNeedsLayout()
        lookSoon()
    }

    /// 列表动了。正扶着的时候是系统自己挪的：叫这次排版顺带放回去，别等到下一轮
    private func moved() {
        if framesToHold > 0 { setNeedsLayout() }
        lookSoon()
    }

    /// 外面几层都排好了才轮到这里：列表多宽、多高、留白多少，都已经是新的
    override func layoutSubviews() {
        super.layoutSubviews()
        _ = putBack()
        lookSoon()
    }

    /// 等这一轮忙完再看。记用户滚到哪，要用全都排好以后的数。
    func lookSoon() {
        DispatchQueue.main.async { [weak self] in self?.look() }
    }

    private func look() {
        movesLeft = Self.movesPerRound
        // 播放界面盖着时，首页不在屏幕上：这时候变的都不是用户滚的
        guard let scroll, isReady, !putBack() else { return }
        framesToHold = 0
        let now = arrangement(in: scroll)
        // 还在替用户滚到的地方：接着记原来的
        if let placed, abs(now.y - placed) < 1, chosen != nil { return }
        placed = nil
        if chosen?.y != now.y || chosen?.topInset != now.topInset { note("记下 \(Int(now.y))/\(Int(now.topInset))") }
        chosen = now
    }

    private var isReady: Bool { window != nil && bounds.width > 0 }

    /// 该扶的时候，把列表放回该在的地方。返回是不是正扶着（那时列表在哪不是用户滚的，不能记）。
    private func putBack() -> Bool {
        guard let scroll, isReady else { return false }
        let shape = [bounds.width, scroll.bounds.width] + (Self.lab == "old" ? [] : [statusBar, window?.safeAreaInsets.top ?? 0])
        if self.shape != shape {
            note("摆法变了 \(self.shape.map { Int($0) }) → \(shape.map { Int($0) })")
            self.shape = shape
            if chosen != nil { hold() }
        }
        guard framesToHold > 0, !scroll.isTracking, let chosen else { return false }
        let now = arrangement(in: scroll)
        let target = chosen.y(whenArrangedAs: now)
        placed = target
        if abs(target - now.y) >= 0.5, movesLeft > 0 {
            movesLeft -= 1
            note("放回去 \(Int(now.y)) → \(Int(target))，留白 \(Int(now.topInset))，还扶 \(framesToHold) 帧")
            // 转屏时系统正在做动画：直接到，不跟着动画滑过去
            UIView.performWithoutAnimation {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            }
        }
        return true
    }

    private func arrangement(in scroll: UIScrollView) -> HomeScroll {
        let inset = scroll.adjustedContentInset
        let grid = convert(bounds, to: scroll)
        return HomeScroll(
            y: scroll.contentOffset.y,
            visibleHeight: scroll.bounds.height,
            topInset: inset.top,
            bottomInset: inset.bottom,
            contentHeight: scroll.contentSize.height,
            grid: HomeGrid(size: size, count: count, top: grid.minY, width: grid.width, height: grid.height)
        )
    }

    /// 数帧、不数秒：手机忙的时候一帧能拖很久，按秒数一醒来就过了。
    private func hold() {
        framesToHold = Self.lab == "short" ? 3 : 60
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        look()
        framesToHold -= 1
        guard framesToHold <= 0 else { return }
        note("松手，列表在 \(Int(scroll?.contentOffset.y ?? -1))")
        framesToHold = 0
        link?.invalidate()
        link = nil
    }
}
