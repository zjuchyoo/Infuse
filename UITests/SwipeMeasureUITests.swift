import XCTest

/// 1.3.4 起的实测：直接在画面上左右滑（不用进度条）时，画面换得勤不勤、每跳一次要多久、有没有用上提前备好的画面。
/// sw= 里 r 是手指在动时每秒换几张、z 是画面没跟上手指最长多少毫秒（1.4）。
/// 只打印数字（日志里搜「实测探针」，云端流程只把带「探针」的行打进日志），不设门槛；关键帧稀疏的那段视频只有云端流程勾了 sparse 才有，没有就跳过。
final class SwipeMeasureUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testMeasureSwipeOnSmallVideoPaused() throws {
        try measure(AppDriver.portraitVideo, "360×640 两秒一个关键帧", playing: false)
    }

    @MainActor
    func testMeasureSwipeOnSmallVideoPlaying() throws {
        try measure(AppDriver.portraitVideo, "360×640 两秒一个关键帧", playing: true)
    }

    @MainActor
    func testMeasureSwipeOnSparseVideoPaused() throws {
        try measure(SwipeMeasure.sparseVideo, "1280×720 十秒一个关键帧", playing: false)
    }

    @MainActor
    func testMeasureSwipeOnSparseVideoPlaying() throws {
        try measure(SwipeMeasure.sparseVideo, "1280×720 十秒一个关键帧", playing: true)
    }

    /// 1.4：模拟器没有编码芯片，默认会自动改存没压缩的小图；这两项用很小的压缩画面，压缩、解开都很快，更接近真机。
    @MainActor
    func testMeasureSmallPicturesOnSparseVideoPaused() throws {
        try measure(SwipeMeasure.sparseVideo, "1280×720 十秒一个关键帧 压缩的小图", playing: false, arguments: ["-uiTestingSmallPictures"])
    }

    @MainActor
    func testMeasureSmallPicturesOnSparseVideoPlaying() throws {
        try measure(SwipeMeasure.sparseVideo, "1280×720 十秒一个关键帧 压缩的小图", playing: true, arguments: ["-uiTestingSmallPictures"])
    }

    /// 1.4：刚跳到新地方、旁边还没备好时，头两下滑动慢在哪：同一台机器上轮流关掉一样，看差多少。
    /// 云端每台机器快慢差很多，只有同一轮里的才能互相比。
    @MainActor
    func testMeasureFirstSwipesAfterAJumpRoundOne() throws {
        try measureFirstSwipes(round: 1)
    }

    @MainActor
    func testMeasureFirstSwipesAfterAJumpRoundTwo() throws {
        try measureFirstSwipes(round: 2)
    }

    @MainActor
    private func measureFirstSwipes(round: Int) throws {
        for (name, arguments) in [
            ("都开着", []), ("后台不备", ["-uiTestingNoFill"]), ("不抄画面", ["-uiTestingNoCapture"]),
            ("都关掉", ["-uiTestingNoFill", "-uiTestingNoCapture"]),
        ] {
            let ui = AppDriver(test: self, extraArguments: ["-uiTestingSmallPictures"] + arguments)
            guard ui.app.buttons.matching(identifier: SwipeMeasure.sparseVideo).firstMatch.waitForExistence(timeout: 30) else {
                throw XCTSkip("首页没有 \(SwipeMeasure.sparseVideo)（关键帧稀疏的视频只有云端流程勾了 sparse 才有）")
            }
            ui.openVideo(SwipeMeasure.sparseVideo)
            Thread.sleep(forTimeInterval: 1)
            ui.setControls(visible: false)
            SwipeMeasure(ui: ui, name: "第 \(round) 轮 \(name)").runFirstSwipes()
            ui.app.terminate()
        }
    }

    /// 1.4：边播边备慢在哪：同一台机器上轮流换开关，各播 10 秒，看存下几张、后台一批（4 张）忙多久、歇多久。
    @MainActor
    func testMeasureFillingWhilePlayingSmallVideo() throws {
        try measureFilling(AppDriver.portraitVideo, "360×640")
    }

    @MainActor
    func testMeasureFillingWhilePlayingSparseVideo() throws {
        try measureFilling(SwipeMeasure.sparseVideo, "1280×720")
    }

    @MainActor
    private func measureFilling(_ video: String, _ film: String) throws {
        let small = "-uiTestingSmallPictures", plain = "-uiTestingPlainPictures"
        for (name, arguments) in [
            ("压缩的小图", [small]), ("没压缩", [plain]),
            ("压缩的小图、后台不备", [small, "-uiTestingNoFill"]), ("压缩的小图、不抄画面", [small, "-uiTestingNoCapture"]),
            ("没压缩、后台不备", [plain, "-uiTestingNoFill"]),
        ] {
            let ui = AppDriver(test: self, startPaused: false, extraArguments: arguments)
            guard ui.app.buttons.matching(identifier: video).firstMatch.waitForExistence(timeout: 30) else {
                throw XCTSkip("首页没有 \(video)（关键帧稀疏的视频只有云端流程勾了 sparse 才有）")
            }
            ui.openVideo(video)
            let first = ui.probe()
            // 中间不读探针：读一次也要费不少处理器
            Thread.sleep(forTimeInterval: 10)
            let last = ui.probe()
            let played = (Double(last["pos"] ?? "") ?? 0) - (Double(first["pos"] ?? "") ?? 0)
            print("实测探针（边播边备 \(film) \(name)）播了 \(String(format: "%.1f", played)) 秒：存下 \(first["cache"] ?? "-") → \(last["cache"] ?? "-") 张，"
                + "前后备好 \(last["around"] ?? "-") 秒，后台「几批:忙:歇:催」\(last["fill"] ?? "-")，跟不上 \(last["slow"] ?? "-")，解码 \(last["jobs"] ?? "-")")
            ui.app.terminate()
        }
    }

    /// 1.5：拖进度条时每秒换几张、最长卡多久。用很小的压缩画面，压缩、解开都很快，更接近真机。
    @MainActor
    func testMeasureSeekBarOnSmallVideo() throws {
        try measureSeekBar(AppDriver.portraitVideo, "360×640 两秒一个关键帧")
    }

    @MainActor
    func testMeasureSeekBarOnSparseVideo() throws {
        try measureSeekBar(SwipeMeasure.sparseVideo, "1280×720 十秒一个关键帧")
    }

    @MainActor
    private func measureSeekBar(_ video: String, _ film: String) throws {
        let ui = AppDriver(test: self, extraArguments: ["-uiTestingSmallPictures"])
        guard ui.app.buttons.matching(identifier: video).firstMatch.waitForExistence(timeout: 30) else {
            throw XCTSkip("首页没有 \(video)（关键帧稀疏的视频只有云端流程勾了 sparse 才有）")
        }
        ui.openVideo(video)
        SwipeMeasure(ui: ui, name: "进度条 \(film)").runSeekBar()
    }

    /// 1.5：播放中一下滑到没备过的地方，前后多久备好；播放掉不掉帧。
    @MainActor
    func testMeasureFillAfterAJumpOnSmallVideo() throws {
        try measureFillAfterAJump(AppDriver.portraitVideo, "360×640 两秒一个关键帧")
    }

    @MainActor
    func testMeasureFillAfterAJumpOnSparseVideo() throws {
        try measureFillAfterAJump(SwipeMeasure.sparseVideo, "1280×720 十秒一个关键帧")
    }

    @MainActor
    private func measureFillAfterAJump(_ video: String, _ film: String) throws {
        let ui = AppDriver(test: self, startPaused: false, extraArguments: ["-uiTestingSmallPictures"])
        guard ui.app.buttons.matching(identifier: video).firstMatch.waitForExistence(timeout: 30) else {
            throw XCTSkip("首页没有 \(video)（关键帧稀疏的视频只有云端流程勾了 sparse 才有）")
        }
        ui.openVideo(video)
        ui.waitForProbe("播放 4 秒后控制栏应该自动隐藏", timeout: 15) { $0["controls"] == "hidden" }
        SwipeMeasure(ui: ui, name: "播放中跳到新地方 \(film)").runFillAfterAJump()
    }

    /// 1.4：边播边滑，松手后多久停好、接着播。主要看落点离前一个关键帧多远（播放器要从关键帧一张张解过来），
    /// 所以把落点也打出来，两个版本按同样远的比。
    @MainActor
    func testMeasureLandingWhilePlaying() throws {
        try measureLandings("边播边滑", arguments: [])
    }

    /// 对照：后台不备画面（1.3.7 不认识这个开关，等于再量一遍）。
    @MainActor
    func testMeasureLandingWhilePlayingWithoutFilling() throws {
        try measureLandings("边播边滑 后台不备", arguments: ["-uiTestingNoFill"])
    }

    @MainActor
    private func measureLandings(_ name: String, arguments: [String]) throws {
        let ui = AppDriver(test: self, startPaused: false, extraArguments: arguments)
        guard ui.app.buttons.matching(identifier: SwipeMeasure.sparseVideo).firstMatch.waitForExistence(timeout: 30) else {
            throw XCTSkip("首页没有 \(SwipeMeasure.sparseVideo)（关键帧稀疏的视频只有云端流程勾了 sparse 才有）")
        }
        ui.openVideo(SwipeMeasure.sparseVideo)
        ui.waitForProbe("播放 4 秒后控制栏应该自动隐藏", timeout: 15) { $0["controls"] == "hidden" }
        SwipeMeasure(ui: ui, name: name).runLandings()
    }

    /// 播放中的几项打开视频就播（模拟器上播放中点按钮会让测试一直等 App 空闲，所以不点播放键）。
    @MainActor
    private func measure(_ video: String, _ name: String, playing: Bool, arguments: [String] = []) throws {
        let ui = AppDriver(test: self, startPaused: !playing, extraArguments: arguments)
        let card = ui.app.buttons.matching(identifier: video).firstMatch
        if !card.waitForExistence(timeout: 20) {
            ui.app.swipeDown()
            guard card.waitForExistence(timeout: 20) else {
                throw XCTSkip("首页没有 \(video)（关键帧稀疏的视频只有云端流程勾了 sparse 才有）")
            }
        }
        ui.openVideo(video)
        let measure = SwipeMeasure(ui: ui, name: name + (playing ? " 播放中" : " 暂停"))
        if playing {
            ui.waitForProbe("播放 4 秒后控制栏应该自动隐藏", timeout: 15) { $0["controls"] == "hidden" }
            measure.runPlaying()
        } else {
            Thread.sleep(forTimeInterval: 1)
            ui.setControls(visible: false)
            measure.runPaused()
        }
    }
}

@MainActor
private struct SwipeMeasure {
    static let sparseVideo = "video:1280x720"

    let ui: AppDriver
    let name: String

    private func swipe(_ label: String, _ from: CGFloat, _ to: CGFloat, speed: CGFloat, record: Bool = true) -> String? {
        let before = ui.probe()
        let start = ui.app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.62))
        let end = ui.app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.62))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: 0.05)
        ui.waitForProbe("\(label)：松手后画面应该停好", timeout: 8) { $0["land"] != nil && $0["land"] != "-" }
        Thread.sleep(forTimeInterval: 0.3)
        let after = ui.probe()
        guard record else { return nil }
        let line = "\(label)：\(before["pos"] ?? "?") → \(after["pos"] ?? "?") 秒（滑之前前 15 秒里缓存了 \(before["behind"] ?? "-") 张），sw=\(after["sw"] ?? "-")，"
            + "停好 \(after["land"] ?? "-") 毫秒，缓存 \(after["cache"] ?? "-") 张，解码 \(after["jobs"] ?? "-")，"
            + "精确跳转耗时 \(after["cost"] ?? "-")，关键帧间隔 \(after["gop"] ?? "-")，"
            + "滑之前前后备好 \(before["around"] ?? "-") 秒、占 \(before["mem"] ?? "-") MB"
        print("实测探针（\(name)）\(line)")
        return line
    }

    func runFirstSwipes() {
        _ = swipe("快进到中间", 0.1, 0.7, speed: 1500, record: false)
        Thread.sleep(forTimeInterval: 1)
        _ = swipe("慢往前", 0.3, 0.5, speed: 150)
        _ = swipe("紧接着慢往回", 0.5, 0.3, speed: 150)
        Thread.sleep(forTimeInterval: 3)
        _ = swipe("等 3 秒再慢往回", 0.5, 0.35, speed: 150)
    }

    func runPaused() {
        var lines: [String?] = []
        _ = swipe("快进到中间", 0.1, 0.7, speed: 1500, record: false)
        lines.append(swipe("慢往前", 0.3, 0.5, speed: 150))
        lines.append(swipe("紧接着慢往回（刚滑过的地方）", 0.5, 0.3, speed: 150))
        Thread.sleep(forTimeInterval: 5)
        lines.append(swipe("等 5 秒后慢往回", 0.5, 0.35, speed: 150))
        lines.append(swipe("快往回", 0.6, 0.4, speed: 1500))
        lines.append(swipe("慢往前（刚往回滑过、缓存里有的地方）", 0.3, 0.55, speed: 150))
        // 1.4：等后台备一会儿，往前、往回各来一次慢的和快的
        Thread.sleep(forTimeInterval: 12)
        lines.append(swipe("备好以后慢往前", 0.4, 0.6, speed: 150))
        lines.append(swipe("备好以后慢往回", 0.6, 0.4, speed: 150))
        lines.append(swipe("备好以后快往前", 0.3, 0.6, speed: 1500))
        lines.append(swipe("备好以后快往回", 0.6, 0.3, speed: 1500))
        print("实测探针汇总（\(name)）：" + lines.compactMap { $0 }.joined(separator: " ｜ "))
    }

    /// 播放中慢慢滑十二次（每四次里三次往回、一次往前），每次打出落点、离前一个关键帧多远、松手后多久停好。
    func runLandings() {
        drag(0.2, 0.55, speed: 1500)
        for n in 1...12 {
            Thread.sleep(forTimeInterval: 2)
            var before = ui.probe()
            // 快放完、太靠前就先挪开，不然后面几次都不是边播边滑
            let position = Double(before["pos"] ?? "") ?? 0
            if position > 145 || position < 16 {
                if position > 145 { drag(0.9, 0.1, speed: 1500) } else { drag(0.2, 0.55, speed: 1500) }
                Thread.sleep(forTimeInterval: 2)
                before = ui.probe()
            }
            let isForward = n % 4 == 0
            if isForward { drag(0.3, 0.45, speed: 150) } else { drag(0.5, n % 2 == 0 ? 0.4 : 0.33, speed: 150) }
            // 播放器还没跳到时，pos 就是手指最后指的地方；已经跳到了就看最后盖上的那张画面的时间
            var target: Double?
            var after = ui.probe()
            let deadline = Date().addingTimeInterval(8)
            while (after["land"] ?? "-") == "-", Date() < deadline {
                target = Double(after["pos"] ?? "")
                Thread.sleep(forTimeInterval: 0.05)
                after = ui.probe()
            }
            let landed = target ?? Double(after["overlay"] ?? "")
            let away = landed.map { String(format: "%.1f", $0.truncatingRemainder(dividingBy: 10)) } ?? "-"
            print("实测探针（松手后 \(name)）第 \(n) 次\(isForward ? "往前" : "往回")：\(before["playing"] == "1" ? "播着" : "停着")，从 \(before["pos"] ?? "-") 附近滑到 "
                + "\(landed.map { String(format: "%.2f", $0) } ?? "-")\(target == nil ? "（看画面估的）" : "")，离关键帧 \(away) 秒，"
                + "停好 \(after["land"] ?? "-") 毫秒，sw=\(after["sw"] ?? "-")，"
                + "前 15 秒 \(before["behind"] ?? "-") 张，前后备好 \(before["around"] ?? "-") 秒，解码 \(after["jobs"] ?? "-")")
        }
    }

    private func drag(_ from: CGFloat, _ to: CGFloat, speed: CGFloat) {
        let start = ui.app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.62))
        let end = ui.app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.62))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: 0.05)
    }

    /// 打开后马上、过一会儿、再过一会儿，各拖几下进度条。
    func runSeekBar() {
        var lines: [String] = []
        func drag(_ label: String, _ from: CGFloat, _ to: CGFloat, speed: CGFloat) {
            ui.setControls(visible: true)
            let bar = ui.app.descendants(matching: .any)["player.seekBar"]
            let before = ui.probe()
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: from, dy: 0.5))
            let end = bar.coordinate(withNormalizedOffset: CGVector(dx: to, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: 0.05)
            ui.waitForProbe("\(label)：松手后画面应该停好", timeout: 8) { $0["land"] != nil && $0["land"] != "-" }
            let after = ui.probe()
            lines.append("\(label)：\(before["pos"] ?? "-") → \(after["pos"] ?? "-") 秒，sw=\(after["sw"] ?? "-")，停好 \(after["land"] ?? "-") 毫秒，"
                + "拖之前整部片子 \(before["ov"] ?? "-")、前后备好 \(before["around"] ?? "-") 秒、占 \(before["mem"] ?? "-") MB")
            print("实测探针（\(name)）\(lines.last ?? "")")
        }
        Thread.sleep(forTimeInterval: 1)
        drag("刚打开慢拖", 0.1, 0.6, speed: 150)
        drag("快拖回来", 0.6, 0.15, speed: 800)
        Thread.sleep(forTimeInterval: 6)
        drag("过 6 秒慢拖", 0.15, 0.7, speed: 150)
        drag("慢拖回来", 0.7, 0.3, speed: 150)
        Thread.sleep(forTimeInterval: 15)
        drag("再过 15 秒慢拖", 0.3, 0.9, speed: 150)
        drag("快拖回来", 0.9, 0.2, speed: 800)
        drag("很慢地拖一小段", 0.2, 0.35, speed: 50)
        print("实测探针汇总（\(name)）：" + lines.joined(separator: " ｜ "))
    }

    /// 连着往前滑两下，落到没备过的地方，接着看 10 秒：前后各备好多少秒（读一次探针要一阵，所以把真正过了多久也写上）。
    func runFillAfterAJump() {
        drag(0.1, 0.8, speed: 1500)
        drag(0.1, 0.8, speed: 1500)
        let landed = Date()
        ui.waitForProbe("松手后画面应该停好", timeout: 8) { $0["land"] != nil && $0["land"] != "-" }
        var parts: [String] = []
        var rates: [String] = []
        var last: [String: String] = [:]
        while Date().timeIntervalSince(landed) < 11 {
            last = ui.probe()
            parts.append(String(format: "%.1f 秒 ", Date().timeIntervalSince(landed)) + (last["around"] ?? "-"))
            rates.append(last["fps"] ?? "-")
            Thread.sleep(forTimeInterval: 0.6)
        }
        print("实测探针（\(name)）落在 \(last["pos"] ?? "-") 秒之前，前后备好：\(parts.joined(separator: "，"))；播放每秒几张 \(rates.joined(separator: " "))；"
            + "整部片子 \(last["ov"] ?? "-")，后台「几次:忙:歇:催」\(last["fill"] ?? "-")，走一帧 \(last["dec"] ?? "-") 毫秒，跟不上 \(last["slow"] ?? "-")、掉过帧 \(last["careful"] ?? "-")，还在播 \(last["playing"] ?? "-")")
        _ = swipe("接着慢往回", 0.6, 0.4, speed: 150)
        _ = swipe("再慢往前", 0.4, 0.6, speed: 150)
    }

    func runPlaying() {
        var lines: [String?] = []
        _ = swipe("快进", 0.2, 0.55, speed: 1500, record: false)
        // 快进落地后边播边看：当前位置之前 15 秒里攒了几张（只靠播放时顺手存的话，每播 1 秒多 15 张）
        let landed = ui.probe()
        Thread.sleep(forTimeInterval: 2)
        let later = ui.probe()
        Thread.sleep(forTimeInterval: 4)
        let latest = ui.probe()
        func played(_ probe: [String: String]) -> Double {
            (Double(probe["pos"] ?? "") ?? 0) - (Double(landed["pos"] ?? "") ?? 0)
        }
        let line = "快进落地后：\(landed["pos"] ?? "?") 秒时前 15 秒有 \(landed["behind"] ?? "-") 张；"
            + "播了 \(String(format: "%.1f", played(later))) 秒后 \(later["behind"] ?? "-") 张（只靠顺手存约多 \(Int(played(later) * 15)) 张）；"
            + "播了 \(String(format: "%.1f", played(latest))) 秒后 \(latest["behind"] ?? "-") 张（约多 \(Int(played(latest) * 15)) 张）；解码 \(latest["jobs"] ?? "-")；"
            + "前后备好 \(landed["around"] ?? "-") → \(later["around"] ?? "-") → \(latest["around"] ?? "-") 秒，"
            + "后台「几批:忙:歇:催」\(latest["fill"] ?? "-")，跟不上 \(latest["slow"] ?? "-")"
        print("实测探针（\(name)）\(line)")
        lines.append(line)
        Thread.sleep(forTimeInterval: 1)
        lines.append(swipe("快进后播 3 秒再慢往回", 0.5, 0.3, speed: 150))
        Thread.sleep(forTimeInterval: 6)
        lines.append(swipe("播 6 秒后慢往回（刚看过的地方）", 0.5, 0.4, speed: 150))
        lines.append(swipe("慢往前", 0.3, 0.45, speed: 150))
        print("实测探针汇总（\(name)）：" + lines.compactMap { $0 }.joined(separator: " ｜ "))
    }
}
