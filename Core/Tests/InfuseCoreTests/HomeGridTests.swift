import XCTest
@testable import InfuseCore

/// 数都是从模拟器里量的：iPhone 18 Pro Max（屏幕 440×956），首页 124 个视频。
final class HomeGridTests: XCTestCase {
    /// 竖着：一行 2 张，62 排
    private func upright(y: Double, count: Int = 124) -> HomeScroll {
        HomeScroll(
            y: y, visibleHeight: 956, topInset: 62, bottomInset: 34, contentHeight: 11_308,
            grid: HomeGrid(size: .small, count: count, top: 137, width: 408, height: 11_063)
        )
    }

    /// 横着：一行 3 张，42 排
    private func sideways(y: Double, count: Int = 124) -> HomeScroll {
        HomeScroll(
            y: y, visibleHeight: 440, topInset: 0, bottomInset: 20, contentHeight: 9_038,
            grid: HomeGrid(size: .large, count: count, top: 137, width: 776, height: 8_793)
        )
    }

    // MARK: - 卡片多大

    func testPhones() {
        // 竖着的手机都是小卡片
        for width in [375.0, 402, 440] {
            XCTAssertEqual(HomeCardSize.fitting(width: width, isPad: false), .small, "\(width)")
        }
        // 横过来（宽度去掉了两边的圆角）：普通的还是小卡片，大屏的才换大卡片
        for width in [724.0, 734, 750, 756] {
            XCTAssertEqual(HomeCardSize.fitting(width: width, isPad: false), .small, "\(width)")
        }
        for width in [808.0, 814, 832] {
            XCTAssertEqual(HomeCardSize.fitting(width: width, isPad: false), .large, "\(width)")
        }
    }

    func testPads() {
        // 最小的竖着、11 寸竖着和横着、最大的横着；和别的 App 分屏，占大半边
        for width in [744.0, 834, 1_194, 1_376, 785] {
            XCTAssertEqual(HomeCardSize.fitting(width: width, isPad: true), .large, "\(width)")
        }
        // 分屏只占小半边、一半
        for width in [320.0, 375, 592] {
            XCTAssertEqual(HomeCardSize.fitting(width: width, isPad: true), .small, "\(width)")
        }
    }

    // MARK: - 一行几张、第几张在哪

    func testColumns() {
        XCTAssertEqual(upright(y: 0).grid.columns, 2)
        XCTAssertEqual(upright(y: 0).grid.rows, 62)
        XCTAssertEqual(sideways(y: 0).grid.columns, 3)
        XCTAssertEqual(sideways(y: 0).grid.rows, 42)
        // 正好放得下 2 张、差一点点放不下
        XCTAssertEqual(HomeGrid(size: .small, count: 9, top: 0, width: 334, height: 100).columns, 2)
        XCTAssertEqual(HomeGrid(size: .small, count: 9, top: 0, width: 333, height: 100).columns, 1)
        // 再窄也有一行
        XCTAssertEqual(HomeGrid(size: .small, count: 9, top: 0, width: 50, height: 100).columns, 1)
        // iPad 11 寸：竖着 3 张，横着 4 张
        XCTAssertEqual(HomeGrid(size: .large, count: 9, top: 0, width: 778, height: 100).columns, 3)
        XCTAssertEqual(HomeGrid(size: .large, count: 9, top: 0, width: 1_138, height: 100).columns, 4)
    }

    func testCardAtPlace() {
        let grid = upright(y: 0).grid
        XCTAssertEqual(grid.card(at: -500), 1, "比第一排还高")
        XCTAssertEqual(grid.card(at: 137), 1)
        XCTAssertEqual(grid.card(at: 137 + 179), 3)
        XCTAssertEqual(grid.card(at: 99_999), 123, "比最后一排还低")
        XCTAssertNil(HomeGrid(size: .small, count: 0, top: 0, width: 408, height: 0).card(at: 10))
        // 最后一排没放满：不能数到没有的那张
        XCTAssertEqual(sideways(y: 0).grid.card(at: 99_999), 123)
    }

    func testMiddleOfCardIsInsideItsOwnRow() {
        for grid in [upright(y: 0).grid, sideways(y: 0).grid] {
            for card in 0..<124 {
                let found = grid.card(at: grid.middle(ofCard: card))
                XCTAssertEqual(found.map { $0 / grid.columns }, card / grid.columns, "第 \(card) 张")
            }
        }
    }

    // MARK: - 转屏以后放回哪

    func testSameWidthGoesBackExactly() {
        for y in [-62, 0, 478, 1_446, 8_194, 10_386.0] {
            XCTAssertEqual(upright(y: y).y(whenArrangedAs: upright(y: 10_400)), y)
        }
    }

    func testTurningKeepsTheMiddleRowInTheMiddle() {
        for y in stride(from: 600.0, through: 10_000, by: 37) {
            let before = upright(y: y)
            let card = before.grid.card(at: y + (62 + 956 - 34) / 2)
            let after = sideways(y: before.y(whenArrangedAs: sideways(y: 0)))
            guard let card, after.y > 1, after.y < 9_038 - 440 + 20 - 1 else { continue }
            // 横着时屏幕正中间那一排，里面有原来中间的那张
            let middle = after.grid.card(at: after.y + (440 - 20) / 2)
            XCTAssertEqual(middle.map { $0 / 3 }, card / 3, "滚到 \(y)")
        }
    }

    /// 刚换宽度的一瞬间，系统报的总高度是估的。照着算会先滚到别处再跳回来（录屏里看得见闪一下）
    func testWrongHeightsWhileTurningDoNotMatter() {
        // 自己推的和量到的几乎一样
        XCTAssertEqual(upright(y: 0).grid.height(arrangedAs: sideways(y: 0).grid), 8_793, accuracy: 10)
        XCTAssertEqual(sideways(y: 0).grid.height(arrangedAs: upright(y: 0).grid), 11_063, accuracy: 10)

        // 横过来时量到过的：21368、7487；竖回去时量到过的：16072、12998
        for y in [600, 1_446, 6_030, 10_386.0] {
            for wrong in [21_368, 7_487.0] {
                var turning = sideways(y: 6_092)
                turning.contentHeight += wrong - turning.grid.height
                turning.grid.height = wrong
                let settled = upright(y: y).y(whenArrangedAs: sideways(y: 0))
                XCTAssertEqual(upright(y: y).y(whenArrangedAs: turning), settled, accuracy: 10, "滚到 \(y)，报的 \(wrong)")
            }
            for wrong in [16_072, 12_998, 5_000.0] {
                var turning = upright(y: 4_816)
                turning.contentHeight += wrong - turning.grid.height
                turning.grid.height = wrong
                XCTAssertEqual(upright(y: y).y(whenArrangedAs: turning), y, "滚到 \(y)，报的 \(wrong)")
            }
        }
    }

    /// 记下来的那次高度就不对：推不出字有多高，退回去听系统的，不能算出离谱的地方
    func testWrongHeightWhenRemembered() {
        for wrong in [100, 3_000, 40_000.0] {
            var start = upright(y: 1_000)
            start.grid.height = wrong
            XCTAssertEqual(start.grid.height(arrangedAs: sideways(y: 0).grid), 8_793)
            let target = start.y(whenArrangedAs: sideways(y: 0))
            XCTAssertTrue((0...9_038 - 420).contains(target), "\(target)")
        }
    }

    func testTopStaysTop() {
        XCTAssertEqual(upright(y: -62).y(whenArrangedAs: sideways(y: 515)), 0)
        XCTAssertEqual(sideways(y: 0).y(whenArrangedAs: upright(y: 300)), -62)
    }

    /// iPadOS 16：看视频时状态栏藏起来，「最上面」从 -24 变成 0，回来又变回 -24。宽度一直没变
    func testTopStaysTopWhenTheStatusBarHides() {
        func pad(y: Double, statusBar: Double) -> HomeScroll {
            HomeScroll(
                y: y, visibleHeight: 1_194, topInset: statusBar, bottomInset: 20, contentHeight: 3_586,
                grid: HomeGrid(size: .large, count: 44, top: 137, width: 778, height: 3_349)
            )
        }
        XCTAssertEqual(pad(y: -24, statusBar: 24).y(whenArrangedAs: pad(y: 0, statusBar: 0)), 0)
        XCTAssertEqual(pad(y: 0, statusBar: 0).y(whenArrangedAs: pad(y: 0, statusBar: 24)), -24)
        // 只滚下去一点点：藏起来时最多只能到 0，露出来还在原来的地方
        XCTAssertEqual(pad(y: -10, statusBar: 24).y(whenArrangedAs: pad(y: 0, statusBar: 0)), 0)
        XCTAssertEqual(pad(y: -10, statusBar: 24).y(whenArrangedAs: pad(y: 0, statusBar: 24)), -10)
        // 滚下去了的，状态栏藏不藏都不动
        XCTAssertEqual(pad(y: 500, statusBar: 24).y(whenArrangedAs: pad(y: 500, statusBar: 0)), 500)
    }

    func testNeverScrollsPastTheEnds() {
        // 竖着滚到最下面，横过来不会滚过头
        let bottom = upright(y: 10_386).y(whenArrangedAs: sideways(y: 0))
        XCTAssertLessThanOrEqual(bottom, 9_038 - 440 + 20)
        XCTAssertGreaterThan(bottom, 8_000)
        // 刚滚下去一点点，横过来不会滚到比最上面还高
        XCTAssertGreaterThanOrEqual(upright(y: -40).y(whenArrangedAs: sideways(y: 0)), 0)
        // 内容还没有一屏高
        var short = upright(y: 0, count: 2)
        short.contentHeight = 400
        XCTAssertEqual(upright(y: 5_000).y(whenArrangedAs: short), -62)
    }

    func testFewerVideosThanBefore() {
        // 转屏的同时视频少了（比如看完隐藏掉一批）：原来中间的那张没有了，去最后一排
        var few = sideways(y: 0, count: 10)
        few.grid.height = 4 * 237 - 26
        few.contentHeight = few.grid.height + 245
        let target = upright(y: 8_000).y(whenArrangedAs: few)
        XCTAssertGreaterThan(target, 0)
        XCTAssertLessThanOrEqual(target, few.contentHeight - 440 + 20)
        // 一个都没有
        var none = sideways(y: 0, count: 0)
        none.grid.height = 0
        none.contentHeight = 245
        XCTAssertEqual(upright(y: 8_000).y(whenArrangedAs: none), 0)
    }
}
