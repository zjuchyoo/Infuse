import XCTest

/// 1.3.2「重选缩略图」的界面测试：长按 →「重选缩略图」→ 点一张候选画面 → 首页卡片换成这张，
/// 关掉 App 再打开还是这张；再进去点「恢复自动挑选」回到自动挑的。
///
/// 测试视频每秒换一种底色（见 tools/make-test-videos.swift），所以能从卡片截图的颜色看出换上的是第几秒的画面。
/// 启动参数 -uiTestingResetThumbnails（只在 Debug 编译生效）：先清掉以前选过的封面。
final class ThumbnailChoiceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testChosenThumbnailIsRememberedAndCanBeReset() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingResetThumbnails"])
        let landscape = AppDriver.landscapeVideo

        // 1. 打开「重选缩略图」，等候选画面截出来
        ui.longPressMenu(on: landscape, choose: "重选缩略图")
        let candidates = ui.app.buttons.matching(identifier: "thumbPick.candidate")
        waitUntil("候选画面应该截出 6 张以上", timeout: 60, ui: ui) { candidates.count >= 6 }
        let caption = ui.app.staticTexts["thumbPick.currentCaption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5), "应该显示现在的封面")
        XCTAssertTrue(caption.label.contains("自动挑的"), "没选过时应该是「自动挑的」：\(caption.label)")
        ui.screenshot("重选缩略图")

        // 候选画面按时间从前往后，各不相同
        // 1.3.5 起每张要在附近多截几帧，截得慢一些：一次读出现在有的几张再比（读的时候可能又多出来几张）
        let shown = candidates.allElementsBoundByIndex
        let times = shown.compactMap { Double($0.value as? String ?? "") }
        XCTAssertEqual(times.count, shown.count, "每张候选都应该带着第几秒")
        XCTAssertEqual(times, times.sorted(), "候选画面应该按时间排")
        XCTAssertEqual(Set(times.map { Int(($0 * 100).rounded()) }).count, times.count, "候选画面不应该重复")

        // 2. 点第 3 张
        let pick = candidates.element(boundBy: 2)
        let seconds = try XCTUnwrap(Double(pick.value as? String ?? ""), "读不到候选画面的时间")
        pick.tap()
        XCTAssertTrue(candidates.firstMatch.waitForNonExistence(timeout: 10), "选好之后页面应该关掉")

        let chosenCards = ui.app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND value BEGINSWITH %@", landscape, "自选封面")
        )
        waitUntil("选了以后应该正好有一张卡片是自选封面", timeout: 10, ui: ui) { chosenCards.count == 1 }
        XCTAssertEqual(chosenSeconds(chosenCards.firstMatch), seconds, accuracy: 0.01, "记住的时间不对")
        checkCardColor(chosenCards.firstMatch, seconds: seconds, ui: ui, "选了以后")

        // 3. 关掉 App 再打开（这次不清选过的封面）：还是这张
        ui.app.terminate()
        ui.app.launchArguments.removeAll { $0 == "-uiTestingResetThumbnails" }
        ui.app.launch()
        ui.waitForCard(landscape)
        waitUntil("重新打开 App 以后应该还是自选封面", timeout: 20, ui: ui) { chosenCards.count == 1 }
        XCTAssertEqual(chosenSeconds(chosenCards.firstMatch), seconds, accuracy: 0.01, "重新打开后记住的时间变了")
        checkCardColor(chosenCards.firstMatch, seconds: seconds, ui: ui, "重新打开以后")

        // 4. 再进去：显示「你选的」，选中的那张标着「现在用的」；点「恢复自动挑选」
        let menuItem = ui.app.buttons["重选缩略图"]
        for _ in 1...2 where !menuItem.exists {
            chosenCards.firstMatch.press(forDuration: 1.5)
            _ = menuItem.waitForExistence(timeout: 12)
        }
        XCTAssertTrue(menuItem.exists, "长按自选封面的卡片应该有「重选缩略图」")
        menuItem.tap()
        XCTAssertTrue(caption.waitForExistence(timeout: 15), "重选缩略图页面没有打开")
        XCTAssertTrue(caption.label.contains("你选的"), "选过以后应该是「你选的」：\(caption.label)")
        waitUntil("候选画面没截出来", timeout: 60, ui: ui) { candidates.count >= 6 }
        ui.screenshot("选过以后再进来")
        let reset = ui.app.buttons["thumbPick.reset"]
        if !reset.isHittable { ui.app.swipeUp() }
        XCTAssertTrue(reset.waitForExistence(timeout: 5), "选过以后应该有「恢复自动挑选」")
        reset.tap()
        XCTAssertTrue(caption.waitForNonExistence(timeout: 10), "点「恢复自动挑选」后页面应该关掉")
        waitUntil("恢复以后不应该再有自选封面", timeout: 10, ui: ui) { chosenCards.count == 0 }
    }

    /// 1.3.6 修的毛病：竖拍视频的候选画面铺满 16:9 时图片上下超出格子，超出的部分看不见却还能点，
    /// 结果点「拖动选帧」点中了右上角那张，点一张候选点中了下一排的。用竖拍视频：先点「拖动选帧」应该切过去（不能选中候选），
    /// 再切回推荐点第 3 张，记住的应该就是第 3 张。
    @MainActor
    func testPortraitVideoTapsHitTheRightPlace() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingResetThumbnails"])
        let portrait = AppDriver.portraitVideo

        ui.longPressMenu(on: portrait, choose: "重选缩略图")
        let candidates = ui.app.buttons.matching(identifier: "thumbPick.candidate")
        waitUntil("竖拍视频的候选应该截出 6 张以上", timeout: 90, ui: ui) { candidates.count >= 6 }
        Thread.sleep(forTimeInterval: 1)
        ui.screenshot("竖拍视频的候选")

        let chosenCards = ui.app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND value BEGINSWITH %@", portrait, "自选封面")
        )
        let dragTab = ui.app.buttons["拖动选帧"]
        XCTAssertTrue(dragTab.waitForExistence(timeout: 5), "应该有「拖动选帧」")
        dragTab.tap()
        let preview = ui.app.descendants(matching: .any).matching(identifier: "thumbPick.dragPreview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "点「拖动选帧」应该切过去，而不是点中了候选（页面被关掉）")
        XCTAssertEqual(chosenCards.count, 0, "点「拖动选帧」不应该选中候选")

        ui.app.buttons["推荐"].tap()
        waitUntil("切回推荐后候选应该还在", timeout: 90, ui: ui) { candidates.count >= 6 }
        Thread.sleep(forTimeInterval: 1)
        let pick = candidates.element(boundBy: 2)
        let seconds = try XCTUnwrap(Double(pick.value as? String ?? ""), "读不到候选画面的时间")
        pick.tap()
        XCTAssertTrue(candidates.firstMatch.waitForNonExistence(timeout: 10), "选好之后页面应该关掉")
        waitUntil("选了以后应该正好有一张卡片是自选封面", timeout: 10, ui: ui) { chosenCards.count == 1 }
        print("实测探针 竖拍点第 3 张：点的是 \(seconds)，记住的是 \(chosenSeconds(chosenCards.firstMatch))")
        XCTAssertEqual(chosenSeconds(chosenCards.firstMatch), seconds, accuracy: 0.01, "点第 3 张，记住的应该就是第 3 张")
    }

    /// 1.3.5「拖动选帧」：切过去 → 拖时间轴到 70% → 松手后挑出一帧（离时间轴停的地方不超过半秒）→ 点「+1秒」再挑一次 →
    /// 「用这张当封面」→ 首页卡片换成这一帧。顺便打印推荐候选「附近找最清楚的一帧」花了多久。
    @MainActor
    func testDragTimelinePicksNearbyFrameAndSavesIt() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingResetThumbnails"])
        let landscape = AppDriver.landscapeVideo

        ui.longPressMenu(on: landscape, choose: "重选缩略图")
        let candidates = ui.app.buttons.matching(identifier: "thumbPick.candidate")
        waitUntil("推荐候选应该截出 6 张以上", timeout: 90, ui: ui) { candidates.count >= 6 }
        let probe = ui.app.descendants(matching: .any).matching(identifier: "thumbPick.probe").firstMatch
        if probe.exists { print("实测探针 推荐候选：\(probe.label)") }

        let dragTab = ui.app.buttons["拖动选帧"]
        XCTAssertTrue(dragTab.waitForExistence(timeout: 5), "应该有「拖动选帧」")
        dragTab.tap()
        let preview = ui.app.descendants(matching: .any).matching(identifier: "thumbPick.dragPreview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "切过去应该有大图")
        var picked = (seconds: -1.0, position: -1.0)
        waitUntil("切过去后应该先挑出一帧", timeout: 30, ui: ui) {
            picked = Self.pickedValue(preview)
            return picked.seconds >= 0
        }
        let first = picked
        print("实测探针 拖动选帧 一开始：\(first)")
        ui.screenshot("拖动选帧")

        let slider = ui.app.sliders["thumbPick.timeline"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5), "应该有时间轴")
        func hasPickedNearby() -> Bool {
            picked = Self.pickedValue(preview)
            return picked.seconds >= 0 && picked.position > first.position + 5
        }
        // 模拟器忙的时候，它的「手指」偶尔刚拖一点就断了，也不抬起来（1.4、1.5 都有，App 以为还按着）：没反应就再拖一次
        for attempt in 1...3 {
            slider.adjust(toNormalizedSliderPosition: 0.7)
            let deadline = Date().addingTimeInterval(25)
            while !hasPickedNearby(), Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
            if hasPickedNearby() { break }
            print("实测探针 拖动选帧 第 \(attempt) 次拖了没反应：时间轴 \(slider.value ?? "-")，大图「\(preview.value ?? "-")」（空的是还按着、还在找）")
        }
        waitUntil("拖到 70% 以后应该在那附近重新挑一帧", timeout: 15, ui: ui) { hasPickedNearby() }
        XCTAssertEqual(picked.seconds, picked.position, accuracy: 0.55, "挑出来的帧应该在时间轴位置前后半秒里")
        let afterDrag = picked
        print("实测探针 拖动选帧 拖到 70%：\(afterDrag)")

        ui.app.buttons["+1秒"].tap()
        waitUntil("点「+1秒」后应该往后挪 1 秒再挑一帧", timeout: 30, ui: ui) {
            picked = Self.pickedValue(preview)
            return picked.seconds >= 0 && abs(picked.position - (afterDrag.position + 1)) < 0.05
        }
        XCTAssertEqual(picked.seconds, picked.position, accuracy: 0.55, "+1秒后挑出来的帧应该在前后半秒里")
        if probe.exists { print("实测探针 加上拖动选帧：\(probe.label)") }

        let use = ui.app.buttons["thumbPick.useFrame"]
        if !use.isHittable { ui.app.swipeUp() }
        XCTAssertTrue(use.isEnabled, "挑好以后「用这张当封面」应该能点")
        use.tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 10), "点了以后页面应该关掉")

        let chosenCards = ui.app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND value BEGINSWITH %@", landscape, "自选封面")
        )
        waitUntil("应该正好有一张卡片是自选封面", timeout: 10, ui: ui) { chosenCards.count == 1 }
        XCTAssertEqual(chosenSeconds(chosenCards.firstMatch), picked.seconds, accuracy: 0.01, "记住的时间应该是挑出来的那帧")
        checkCardColor(chosenCards.firstMatch, seconds: picked.seconds, ui: ui, "拖动选帧以后")
    }

    /// 1.3.5 播放页「设为封面」：暂停时才有按钮（播放中藏起来）；按了以后首页卡片就是暂停时的那一帧。
    /// 视频在播时模拟器上的点按要等很久才落下，控制栏早就自己淡出了，所以「播放中藏起来」放到最后查，不在播放中再去点暂停。
    @MainActor
    func testSetCoverFromPausedPlayer() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingResetThumbnails"])
        let landscape = AppDriver.landscapeVideo
        ui.openVideo(landscape)

        let setCover = ui.app.buttons["player.setCover"]
        XCTAssertTrue(setCover.waitForExistence(timeout: 5), "暂停时应该有「设为封面」")

        // 往前跳 20 秒，停稳后设为封面
        let forward = ui.app.buttons["前进 10 秒"]
        forward.tap()
        forward.tap()
        let start = ui.waitForPosition("前进两次以后应该在 15 秒以后", timeout: 10) { $0 >= 15 }
        Thread.sleep(forTimeInterval: 1)
        let position = ui.position()
        print("实测探针 设为封面：跳到 \(start)，停在 \(position)")
        setCover.tap()
        let toast = ui.app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "已设为封面")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 10), "按了以后应该提示「已设为封面」")
        ui.screenshot("设为封面")

        ui.app.buttons["player.close"].tap()
        let chosenCards = ui.app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND value BEGINSWITH %@", landscape, "自选封面")
        )
        waitUntil("回到首页应该正好有一张卡片是自选封面", timeout: 20, ui: ui) { chosenCards.count == 1 }
        let seconds = chosenSeconds(chosenCards.firstMatch)
        XCTAssertEqual(seconds, position, accuracy: 0.1, "封面应该是暂停时屏幕上那一帧")
        checkCardColor(chosenCards.firstMatch, seconds: seconds, ui: ui, "播放页设为封面以后")

        // 再打开一次：一开始暂停有按钮，点播放后按钮应该藏起来
        ui.openVideo(landscape)
        XCTAssertTrue(setCover.waitForExistence(timeout: 5), "再打开（暂停）时应该有「设为封面」")
        ui.app.buttons["player.playPause"].tap()
        ui.waitForProbe("点播放后应该在播", timeout: 10) { $0["playing"] == "1" }
        XCTAssertTrue(setCover.waitForNonExistence(timeout: 3), "播放中不应该有「设为封面」")
    }

    @MainActor
    private static func pickedValue(_ element: XCUIElement) -> (seconds: Double, position: Double) {
        let parts = (element.value as? String ?? "").split(separator: "@")
        guard parts.count == 2, let seconds = Double(parts[0]), let position = Double(parts[1]) else { return (-1, -1) }
        return (seconds, position)
    }

    // MARK: - 小工具

    @MainActor
    private func chosenSeconds(_ card: XCUIElement) -> Double {
        let value = card.value as? String ?? ""
        return Double(value.replacingOccurrences(of: "自选封面 ", with: "")) ?? -1
    }

    /// 卡片缩略图上半部分的颜色应该是第 `seconds` 秒的底色（看两处，躲开扫过的白条）。
    @MainActor
    private func checkCardColor(_ card: XCUIElement, seconds: Double, ui: AppDriver, _ step: String, file: StaticString = #filePath, line: UInt = #line) {
        let expected = TestVideoPalette.colorIndex(at: seconds)
        let deadline = Date().addingTimeInterval(8)
        var seen: [Int?] = []
        repeat {
            let image = card.screenshot().image
            let frame = card.frame
            // 缩略图是卡片上面 16:9 的那块；取它 35% 高度的地方（避开底部压暗和左上角「未看」）
            let thumbHeight = frame.width * 9 / 16
            let y = min(thumbHeight * 0.35 / max(frame.height, 1), 0.9)
            seen = [0.6, 0.85].map { TestVideoPalette.nearestColorIndex(in: image, at: CGPoint(x: $0, y: y)) }
            if seen.contains(expected) { return }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        ui.screenshot("颜色不对：\(step)")
        XCTFail("\(step)：卡片缩略图应该是第 \(seconds) 秒的颜色 \(expected)，看到的是 \(seen)", file: file, line: line)
    }

    @MainActor
    private func waitUntil(_ message: String, timeout: TimeInterval, ui: AppDriver, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                ui.screenshot("失败：\(message)")
                print("界面结构（\(message)）：\n\(ui.app.debugDescription)")
                XCTFail(message, file: file, line: line)
                return
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
}
