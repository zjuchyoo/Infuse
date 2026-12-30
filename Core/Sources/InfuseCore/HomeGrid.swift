import Foundation

/// 首页的卡片按哪种大小摆（1.6 从首页挪到这里）。
struct HomeCardSize: Equatable {
    /// 一张至少多宽：一行能放几张放几张
    var minimum: Double
    /// 左右隔多远、上下隔多远
    var spacing: Double
    var rowSpacing: Double
    /// 列表两边留多宽
    var margin: Double

    static let small = HomeCardSize(minimum: 160, spacing: 14, rowSpacing: 22, margin: 16)
    /// iPad、横过来的大屏 iPhone
    static let large = HomeCardSize(minimum: 230, spacing: 20, rowSpacing: 26, margin: 28)

    /// 只看首页真的有多宽，不听系统说的「宽 / 窄」（horizontalSizeClass）。
    ///
    /// 大屏 iPhone（Pro Max 这些）横过来，系统也算「宽」。播放横屏视频时屏幕转横，盖在下面的首页还是竖着那么窄，系统却已经说「宽」了：
    /// 以前首页就在窄窄的一条里按 iPad 摆，一行一张大卡片，总高度变成三倍，滚到的地方跟着乱掉，退出来就停在最下面
    /// （用户 2026-12-29 报的，iPhone 18 Pro Max、iOS 27.2 上量出来的）。
    ///
    /// iPad 竖着就用大卡片；手机只有大屏的横过来才用（那时 800 多，普通 iPhone 横过来 750 左右），都和以前一样。
    static func fitting(width: Double, isPad: Bool) -> HomeCardSize {
        width > (isPad ? 600 : 780) ? large : small
    }
}

/// 首页那些卡片现在怎么摆的（1.6）。
struct HomeGrid: Equatable {
    var size: HomeCardSize
    var count: Int
    /// 第一排离列表最上面多远
    var top: Double
    /// 所有卡片一共占多宽、多高
    var width: Double
    var height: Double

    /// 一行几张，和系统的算法一样：能放几张放几张
    var columns: Int {
        max(1, Int((width + size.spacing) / (size.minimum + size.spacing) + 0.001))
    }

    var rows: Int { (count + columns - 1) / columns }

    /// 一排连同它下面的空隙有多高
    private var step: Double { rows > 0 ? (height + size.rowSpacing) / Double(rows) : 0 }

    /// 一张封面多高：一格有多宽，按 16:9 算
    private var coverHeight: Double {
        (width - Double(columns - 1) * size.spacing) / Double(columns) * 9 / 16
    }

    /// 这些卡片换成 `other` 那么宽，一共该有多高：封面跟着变大变小，下面的字还是那么高。
    ///
    /// 不能只听系统报的：刚换宽度的一瞬间它报的是估的，能差一倍多（量到过 21368，其实是 8798），
    /// 照着算就会先滚到最底下，再跳回来，看着闪一下。
    func height(arrangedAs other: HomeGrid) -> Double {
        let text = step - size.rowSpacing - coverHeight
        // 推不出来（没有卡片；自己当时的高度也是估的，字的高度就不像话）：只能听系统的
        guard rows > 0, other.rows > 0, text > 0, text < 200 else { return other.height }
        return Double(other.rows) * (other.coverHeight + text + other.size.rowSpacing) - other.size.rowSpacing
    }

    /// 离列表最上面 `y` 的地方是第几张（从 0 数，取那一排中间的）。比第一排还高算第一排，比最后一排还低算最后一排。
    func card(at y: Double) -> Int? {
        guard count > 0, step > 0 else { return nil }
        let row = min(max(((y - top) / step).rounded(.down), 0), Double(rows - 1))
        return min(Int(row) * columns + columns / 2, count - 1)
    }

    /// 第几张所在那一排的正中间，离列表最上面多远
    func middle(ofCard card: Int) -> Double {
        top + Double(card / columns) * step + (step - size.rowSpacing) / 2
    }
}

/// 首页的列表滚到哪了，当时是怎么摆的（1.6）。横竖屏一换，一行几张、每张多高都变了，同一个 `y` 已经不是同一个地方。
struct HomeScroll: Equatable {
    /// 滚到哪：系统滚动视图的 contentOffset.y
    var y: Double
    /// 列表露出来多高；顶上、底下各有多少被状态栏、横条占着
    var visibleHeight: Double
    var topInset: Double
    var bottomInset: Double
    /// 列表的内容一共多高
    var contentHeight: Double
    var grid: HomeGrid

    /// 滚到最上面、最下面时的 `y`
    nonisolated(unsafe) static var labOld = false
    private var highest: Double { -topInset }
    private var lowest: Double { max(highest, contentHeight - visibleHeight + bottomInset) }
    /// 没被占着的那块的正中间，比 `y` 低多少
    private var middle: Double { (topInset + visibleHeight - bottomInset) / 2 }

    /// 现在变成 `now` 这样摆了，应该滚到哪才算没动过：
    /// 一样宽就是原来的 `y`，一点不差；换了宽度，原来在屏幕中间的那一排还在中间；本来在最上面的还在最上面。
    func y(whenArrangedAs reported: HomeScroll) -> Double {
        let now = corrected(reported)
        var target = y
        if y <= highest + 1, !Self.labOld || abs(now.grid.width - grid.width) >= 1 {
            // 宽度没变也要看：状态栏一藏一露，「最上面」是多少也跟着变（iPadOS 16 上是 0 和 -24）
            target = now.highest
        } else if abs(now.grid.width - grid.width) >= 1, let card = grid.card(at: y + middle), now.grid.count > 0 {
            target = now.grid.middle(ofCard: min(card, now.grid.count - 1)) - now.middle
        }
        return min(max(target, now.highest), now.lowest)
    }

    /// 系统报的总高度和该有的差出 2%，就是还没量准，换成自己推的（见 HomeGrid.height）。
    private func corrected(_ reported: HomeScroll) -> HomeScroll {
        let height = grid.height(arrangedAs: reported.grid)
        guard abs(height - reported.grid.height) > height * 0.02 else { return reported }
        var now = reported
        now.contentHeight += height - reported.grid.height
        now.grid.height = height
        return now
    }
}
