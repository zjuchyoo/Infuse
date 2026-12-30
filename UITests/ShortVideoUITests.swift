import XCTest

/// 1.6：自动隐藏短视频。刚装好就开着，不到 10 分钟的不在首页显示；几分钟自己能改，也能关掉。
///
/// 别的测试都把它关着（测试视频不到 3 分钟，开着首页就空了），这里带 -uiTestingHideShortVideos，从刚装好的样子开始。
/// -uiTestingManyVideos 让首页多出 40 个视频，1 分钟到 40 分钟各一个（只在 Debug 编译里生效）。
final class ShortVideoUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testHidesUnderTenMinutesAndCanBeChanged() throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingManyVideos", "-uiTestingHideShortVideos"])
        waitForShown(31, "刚装好，应该只显示 10 分钟以上的", ui)
        let note = ui.app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '没显示'")).firstMatch
        XCTAssertTrue(note.label.contains("个不到 10 分钟的"), "应该写着没显示的有几个：\(note.label)")
        ui.screenshot("只显示 10 分钟以上的", intoLog: true)

        // 点加号
        ui.openShortVideoSettings(expecting: "隐藏短视频：10 分钟以内")
        waitForSummary("首页显示 31 个", ui)
        ui.app.steppers["short.stepper"].buttons.element(boundBy: 1).tap()
        waitForSummary("首页显示 30 个", ui)
        // 直接打字：点进去就清空，打新的
        ui.app.textFields["short.minutes"].tap()
        ui.app.textFields["short.minutes"].typeText("20")
        waitForSummary("首页显示 21 个", ui)
        ui.screenshot("改成 20 分钟", intoLog: true)
        ui.app.buttons["short.done"].tap()
        waitForShown(21, "改成 20 分钟以后", ui)

        // 关掉 App 再打开还记得
        ui.app.terminate()
        ui.app.launchArguments.removeAll { $0 == "-uiTestingResetPlayback" }
        ui.app.launch()
        waitForShown(21, "重开 App，还是 20 分钟", ui)

        // 点进输入框又没打字：不变
        ui.openShortVideoSettings(expecting: "隐藏短视频：20 分钟以内")
        ui.app.textFields["short.minutes"].tap()
        waitForSummary("首页显示 21 个", ui)
        ui.app.buttons["short.done"].tap()
        waitForShown(21, "没打字就关掉，还是 20 分钟", ui)

        // 全藏起来了：空白页说清楚为什么，点一下就能改
        ui.openShortVideoSettings(expecting: "隐藏短视频：20 分钟以内")
        ui.app.textFields["short.minutes"].tap()
        ui.app.textFields["short.minutes"].typeText("999")
        ui.app.buttons["short.done"].tap()
        let change = ui.app.buttons["home.changeShortVideos"]
        XCTAssertTrue(change.waitForExistence(timeout: 10), "视频全藏起来时，空白页应该有「改分钟数」")
        ui.screenshot("全藏起来了", intoLog: true)
        change.tap()
        ui.switchShortVideos(on: false)
        waitForSummary("多短的视频都显示", ui)
        ui.app.buttons["short.done"].tap()
        // 40 个，再加上那 4 个不到 3 分钟的测试视频：相册里的可能没有，Nyx 文件夹里的可能被「删除」那几项测试删过
        let everything = ui.app.staticTexts.matching(NSPredicate(format: "label MATCHES '4[0-4] 个视频'")).firstMatch
        if !everything.waitForExistence(timeout: 10) {
            ui.screenshot("失败：关掉以后没有全部显示", intoLog: true)
            XCTFail("关掉以后应该全部显示")
        }
        XCTAssertFalse(note.exists, "全部显示了，就不该再写「没显示几个」")
    }

    @MainActor
    private func waitForShown(_ count: Int, _ message: String, _ ui: AppDriver) {
        if !ui.app.staticTexts["\(count) 个视频"].waitForExistence(timeout: 30) {
            ui.screenshot("失败：\(message)", intoLog: true)
            let line = ui.app.staticTexts.matching(NSPredicate(format: "label ENDSWITH '个视频'")).firstMatch
            XCTFail("\(message)：应该写着「\(count) 个视频」，现在是「\(line.exists ? line.label : "没有")」")
        }
    }

    @MainActor
    private func waitForSummary(_ text: String, _ ui: AppDriver) {
        let summary = ui.app.staticTexts["short.summary"]
        let deadline = Date().addingTimeInterval(10)
        while !(summary.exists && summary.label.contains(text)) {
            if Date() > deadline {
                ui.screenshot("失败：\(text)", intoLog: true)
                XCTFail("下面应该写着「\(text)」，现在是「\(summary.exists ? summary.label : "没有")」")
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }
}

extension AppDriver {
    /// 「…」→「隐藏短视频：10 分钟以内」
    func openShortVideoSettings(expecting title: String) {
        app.buttons["home.moreMenu"].tap()
        let entry = app.buttons[title]
        if !entry.waitForExistence(timeout: 10) {
            screenshot("「…」菜单", intoLog: true)
            XCTFail("「…」菜单里应该有「\(title)」")
        }
        entry.tap()
        XCTAssertTrue(app.switches["short.toggle"].waitForExistence(timeout: 10), "「隐藏短视频」页面没有打开")
    }

    func switchShortVideos(on: Bool) {
        let toggle = app.switches["short.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "「隐藏短视频」页面里应该有开关")
        let wanted = on ? "1" : "0"
        guard toggle.value as? String != wanted else { return }
        // 整行都算这个开关，点中间点到的是字：点最右边。
        // 按 0.1 秒，和真手指差不多：测试工具的 tap() 按下和抬起几乎同时，机器慢的时候开关接不到（两种写法对比过，run 52511844006）。
        // iPad 上按 0.8 秒：按一下，系统的键盘焦点就要把界面翻一遍找方向键停在哪，慢机器上要 0.15～0.55 秒，
        // 松手的消息晚到，开关就当没点（run 52580047172，见 NOTES.md「1.6」第 7 条）。iPhone 没有这一套。
        let seconds = UIDevice.current.userInterfaceIdiom == .pad ? 0.8 : 0.1
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).press(forDuration: seconds)
        let deadline = Date().addingTimeInterval(5)
        while toggle.value as? String != wanted && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if toggle.value as? String != wanted { screenshot("开关没拨过去", intoLog: true) }
        XCTAssertEqual(toggle.value as? String, wanted, "开关应该拨过去了")
    }
}
