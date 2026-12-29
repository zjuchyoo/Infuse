import SwiftUI
import UIKit

/// 手机横过来、竖回去，首页的列表还停在原来的地方（1.6）。铺在所有卡片背后，看不见，也点不到。
///
/// 系统自己保不住：竖着一行 2 张，横着一行 3 张，一共多高差得很远，它却还停在原来那么远的地方，那里已经是别的视频了。
/// 最常碰到的是横着拿手机看完一个视频，退出来，再竖回去。
///
/// 做法：一直记着用户自己滚到了哪。宽度一变，就算出那个地方现在在哪（见 HomeScroll），滚过去；记着的不变，所以转回来一点不差。
/// 用户再滚一下，才从新的地方重新记。找不到系统的滚动视图时什么也不做，和没有它一样。
struct HomeScrollKeeper: UIViewRepresentable {
    let size: HomeCardSize
    let count: Int

    func makeUIView(context: Context) -> HomeScrollKeeperView { HomeScrollKeeperView() }

    func updateUIView(_ view: HomeScrollKeeperView, context: Context) {
        view.size = size
        view.count = count
        view.lookSoon()
    }
}

final class HomeScrollKeeperView: UIView {
    var size = HomeCardSize.small
    var count = 0

    private weak var scroll: UIScrollView?
    private var watching: NSKeyValueObservation?

    /// 用户自己滚到的地方，和当时是怎么摆的
    private var chosen: HomeScroll?
    /// 上次看的时候，卡片一共占多宽、列表有多宽
    private var widths: [CGFloat] = []
    /// 替用户滚到了哪。用户后来自己滚过，就是 nil
    private var placed: Double?
    /// 刚换了宽度、刚从播放界面底下回来时，系统可能还会自己挪几下：接下来这么多帧里一直扶着
    private var framesToHold = 0
    private var link: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("不从文件里建") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        var parent = superview
        while let current = parent, !(current is UIScrollView) { parent = current.superview }
        if let found = parent as? UIScrollView, found !== scroll {
            scroll = found
            watching = found.observe(\.contentOffset) { [weak self] _, _ in self?.lookSoon() }
        }
        if chosen != nil { hold() }
        lookSoon()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        lookSoon()
    }

    /// 等这一轮排完版再看：排到一半时，列表的位置、宽度、高度有的变了，有的还没变。
    nonisolated func lookSoon() {
        DispatchQueue.main.async { [weak self] in self?.look() }
    }

    private func look() {
        // 播放界面盖着时，首页不在屏幕上：这时候变的都不是用户滚的
        guard window != nil, let scroll, bounds.width > 0 else { return }
        let now = arrangement(in: scroll)
        if widths != [bounds.width, scroll.bounds.width] {
            widths = [bounds.width, scroll.bounds.width]
            if chosen != nil { hold() }
        }
        if framesToHold > 0, !scroll.isTracking, let chosen {
            let target = chosen.y(whenArrangedAs: now)
            if abs(target - now.y) >= 0.5 {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            }
            placed = target
            return
        }
        framesToHold = 0
        // 还在替用户滚到的地方：接着记原来的
        if let placed, abs(now.y - placed) < 1, chosen != nil { return }
        placed = nil
        chosen = now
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
        framesToHold = 60
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        look()
        framesToHold -= 1
        guard framesToHold <= 0 else { return }
        framesToHold = 0
        link?.invalidate()
        link = nil
    }
}
