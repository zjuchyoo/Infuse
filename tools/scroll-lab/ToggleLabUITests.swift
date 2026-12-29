import XCTest

/// 临时试验（查清就删）：「隐藏短视频」的开关，慢机器上刚开机那两遍点了没反应。
/// 同一个位置，一种点得极快（按下、抬起几乎同时，测试工具默认这样），一种按 0.1 秒（真手指点一下大约这么久）。
/// 没反应就再点，数第几下才拨过去；App 自己也记下开关变了几次（scroll-log.txt）。
/// 毛病只在刚开机那两遍出现，所以分两组，一组先试极快的，一组先试像手指的，各用一台刚开机的机器。
final class ToggleQuickFirstUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = true }

    @MainActor func test1Quick() { flipSwitch(self, "极快", hold: nil) }
    @MainActor func test2Quick() { flipSwitch(self, "极快", hold: nil) }
    @MainActor func test3Quick() { flipSwitch(self, "极快", hold: nil) }
    @MainActor func test4Finger() { flipSwitch(self, "按 0.1 秒", hold: 0.1) }
    @MainActor func test5Finger() { flipSwitch(self, "按 0.1 秒", hold: 0.1) }
}

final class ToggleFingerFirstUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = true }

    @MainActor func test1Finger() { flipSwitch(self, "按 0.1 秒", hold: 0.1) }
    @MainActor func test2Finger() { flipSwitch(self, "按 0.1 秒", hold: 0.1) }
    @MainActor func test3Finger() { flipSwitch(self, "按 0.1 秒", hold: 0.1) }
    @MainActor func test4Quick() { flipSwitch(self, "极快", hold: nil) }
    @MainActor func test5Quick() { flipSwitch(self, "极快", hold: nil) }
}

@MainActor
private func flipSwitch(_ test: XCTestCase, _ name: String, hold: TimeInterval?) {
    let ui = AppDriver(test: test, extraArguments: ["-uiTestingLabel", "开关，\(name)"])
    ui.waitForCard(AppDriver.portraitVideo)
    ui.openShortVideoSettings(expecting: "隐藏短视频：关")
    let toggle = ui.app.switches["short.toggle"]
    for attempt in 1...4 {
        let point = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        if let hold { point.press(forDuration: hold) } else { point.tap() }
        let deadline = Date().addingTimeInterval(4)
        while toggle.value as? String != "1" && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if toggle.value as? String == "1" {
            print("探针 开关 \(name)：第 \(attempt) 下拨过去了")
            return
        }
        print("探针 开关 \(name)：第 \(attempt) 下没反应")
    }
    XCTFail("开关 \(name)：点了 4 下都没反应")
}
