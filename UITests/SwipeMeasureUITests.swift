import XCTest

/// 1.3.4 实测：直接在画面上左右滑（不用进度条）时，画面换得勤不勤、每跳一次要多久、往回有没有用上提前解好的画面。
/// 只打印数字（日志里搜「实测探针」，云端流程只把带「探针」的行打进日志），不设门槛；关键帧稀疏的那段视频只有云端流程勾了 sparse 才有，没有就跳过。
final class SwipeMeasureUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testMeasureSwipeOnSmallVideo() throws {
        let ui = AppDriver(test: self)
        ui.openVideo(AppDriver.portraitVideo)
        SwipeMeasure(ui: ui, name: "360×640 两秒一个关键帧").run()
    }

    @MainActor
    func testMeasureSwipeOnSparseVideo() throws {
        let ui = AppDriver(test: self)
        let card = ui.app.buttons.matching(identifier: SwipeMeasure.sparseVideo).firstMatch
        guard card.waitForExistence(timeout: 20) else {
            throw XCTSkip("没有放关键帧稀疏的测试视频（云端流程没勾 sparse）")
        }
        ui.openVideo(SwipeMeasure.sparseVideo)
        ui.waitForProbe("横屏视频打开后应该自动转成横屏", timeout: 8) { $0["orient"] == "landscape" }
        Thread.sleep(forTimeInterval: 1)
        SwipeMeasure(ui: ui, name: "1280×720 十秒一个关键帧").run()
    }
}

@MainActor
private struct SwipeMeasure {
    static let sparseVideo = "video:1280x720"

    let ui: AppDriver
    let name: String

    func run() {
        ui.setControls(visible: false)
        var lines: [String] = []
        func swipe(_ label: String, _ from: CGFloat, _ to: CGFloat, speed: CGFloat, record: Bool = true) {
            let before = ui.probe()
            let start = ui.app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.62))
            let end = ui.app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.62))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: 0.05)
            ui.waitForProbe("\(label)：松手后画面应该停好", timeout: 8) { $0["land"] != nil && $0["land"] != "-" }
            Thread.sleep(forTimeInterval: 0.3)
            let after = ui.probe()
            guard record else { return }
            let line = "\(label)：\(before["pos"] ?? "?") → \(after["pos"] ?? "?") 秒，sw=\(after["sw"] ?? "-")，"
                + "停好 \(after["land"] ?? "-") 毫秒，缓存 \(after["cache"] ?? "-") 张，解码 \(after["jobs"] ?? "-")，关键帧间隔 \(after["gop"] ?? "-")"
            print("实测探针（\(name)）\(line)")
            lines.append(line)
        }
        // 暂停着：先快进到 36 秒附近（不记）
        swipe("快进到中间", 0.1, 0.7, speed: 1500, record: false)
        swipe("暂停 慢往前", 0.3, 0.5, speed: 150)
        swipe("暂停 紧接着慢往回（刚滑过的地方）", 0.5, 0.3, speed: 150)
        Thread.sleep(forTimeInterval: 5)
        swipe("暂停 等 5 秒后慢往回", 0.5, 0.35, speed: 150)
        swipe("暂停 快往回", 0.6, 0.4, speed: 1500)
        swipe("暂停 慢往前", 0.3, 0.55, speed: 150)
        // 边播边滑
        ui.setControls(visible: true)
        ui.app.buttons["player.playPause"].tap()
        ui.setControls(visible: false)
        ui.waitForProbe("点了播放应该在播", timeout: 5) { $0["playing"] == "1" }
        Thread.sleep(forTimeInterval: 6)
        swipe("播放中 慢往回（缓存里有的地方）", 0.5, 0.35, speed: 150)
        Thread.sleep(forTimeInterval: 3)
        swipe("播放中 快进", 0.2, 0.6, speed: 1500, record: false)
        Thread.sleep(forTimeInterval: 3)
        swipe("播放中 快进后播 3 秒再慢往回（大多没缓存）", 0.5, 0.3, speed: 150)
        Thread.sleep(forTimeInterval: 2)
        swipe("播放中 慢往前", 0.3, 0.45, speed: 150)
        print("实测探针汇总（\(name)）：" + lines.joined(separator: " ｜ "))
    }
}
