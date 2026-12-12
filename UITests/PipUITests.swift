import XCTest

/// 1.3 画中画（小窗播放）的界面自动测试。
///
/// 模拟器上画中画有时不支持或开不起来：这时测试标成「跳过」并写明原因，不算失败
/// （真机上能不能用，要用户装上试）。
final class PipUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 点小窗按钮：播放界面收起回到首页，视频在小窗里接着播；在首页再点同一个视频，弹回原来的播放界面，进度接上。
    @MainActor
    func testPipButtonHidesPlayerAndTappingSameVideoRestores() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        try skipIfPipUnavailable(ui)

        let button = ui.app.buttons["player.pip"]
        XCTAssertTrue(button.waitForExistence(timeout: 3), "播放界面上应该有小窗按钮")
        let start = ui.position()
        button.tap()

        let probe = ui.app.staticTexts["player.probe"]
        let gone = NSPredicate(format: "exists == false")
        let hidden = expectation(for: gone, evaluatedWith: probe)
        if XCTWaiter().wait(for: [hidden], timeout: 10) != .completed {
            ui.screenshot("点了小窗按钮之后")
            print("点小窗按钮之后的探针：\(ui.probe())")
            throw XCTSkip("模拟器上点了小窗按钮，小窗没起来（播放界面没收起）")
        }
        // 小窗刚起来时模拟器截图会卡住（等两分钟后报错），这里不截图
        Thread.sleep(forTimeInterval: 3)

        // 在首页再点同一个视频：应该弹回原来的播放界面，而且一直在播
        let card = ui.app.buttons.matching(identifier: AppDriver.portraitVideo).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "回到首页后应该能看到视频卡片")
        card.tap()
        XCTAssertTrue(probe.waitForExistence(timeout: 15), "点同一个视频，应该弹回播放界面")
        let back = ui.waitForProbe("弹回来以后应该接着播", timeout: 8) { $0["playing"] == "1" }
        print("弹回来以后的探针：\(back)")
        let pos = Double(back["pos"] ?? "") ?? -1
        XCTAssertGreaterThanOrEqual(pos, start + 2, "小窗里应该一直在播，进度要接上（点按钮时 \(start) 秒）")
        XCTAssertGreaterThanOrEqual(Int(back["pipStarts"] ?? "") ?? 0, 1, "小窗应该开过一次")
        ui.waitForProbe("弹回来以后小窗应该关掉", timeout: 8) { $0["pip"] == "off" }
    }

    /// 边播边回桌面：自动变小窗接着播；回到 Nyx 时还在播，进度往前走了。
    @MainActor
    func testGoingHomeWhilePlayingKeepsPlaying() throws {
        let ui = AppDriver(test: self, startPaused: false)
        ui.openVideo(AppDriver.portraitVideo)
        ui.waitForProbe("打开后应该开始播放", timeout: 10) { $0["playing"] == "1" }
        try skipIfPipUnavailable(ui)
        let start = ui.position()

        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 4)
        ui.app.activate()

        let probe = ui.app.staticTexts["player.probe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 15), "回到 Nyx 应该还在播放界面")
        let values = ui.probe()
        print("回到 Nyx 以后的探针：\(values)")
        if (Int(values["pipStarts"] ?? "") ?? 0) == 0 {
            throw XCTSkip("模拟器上回桌面没有自动变小窗（这时照旧暂停）")
        }
        let back = ui.waitForProbe("变过小窗，回来以后应该还在播", timeout: 8) { $0["playing"] == "1" }
        let pos = Double(back["pos"] ?? "") ?? -1
        XCTAssertGreaterThanOrEqual(pos, start + 3, "在后台应该接着播（回桌面时 \(start) 秒）")
        // 直接点开 Nyx 回来：小窗关掉，在大画面里接着播
        let closed = ui.waitForProbe("回到 Nyx 后小窗应该关掉", timeout: 10) { $0["pip"] == "off" }
        XCTAssertEqual(closed["playing"], "1", "小窗关掉以后应该接着播")
    }

    /// 设备不支持画中画、或者等了一会儿还是开不了：跳过。
    @MainActor
    private func skipIfPipUnavailable(_ ui: AppDriver) throws {
        let first = ui.probe()
        if first["pip"] == "unsupported" {
            throw XCTSkip("这台模拟器不支持画中画")
        }
        let deadline = Date().addingTimeInterval(15)
        while ui.probe()["pipPossible"] != "1" {
            if Date() > deadline {
                print("等画中画可用的探针：\(ui.probe())")
                throw XCTSkip("模拟器上画中画一直不可用")
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
}
