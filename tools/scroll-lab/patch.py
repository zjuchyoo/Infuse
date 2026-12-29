"""临时试验（查清就删）：把一份代码改成试验用的。用法：patch.py <代码文件夹> <new|old>

new：现在的代码，只加记录。old：把毛病放回去（听系统说的「宽」，不扶列表），看新写的测试抓不抓得到。"""
import pathlib
import shutil
import sys

here = pathlib.Path(__file__).resolve().parent
root, style = pathlib.Path(sys.argv[1]), sys.argv[2]


def change(path, old, new):
    file = root / path
    text = file.read_text(encoding="utf-8")
    assert text.count(old) == 1, f"{path} 里要改的那段有 {text.count(old)} 处"
    file.write_text(text.replace(old, new), encoding="utf-8")


shutil.copy(here / "ScrollRecorder.swift", root / "App/Support/ScrollRecorder.swift")
shutil.copy(here / "DeepScrollLabUITests.swift", root / "UITests/DeepScrollLabUITests.swift")
# 每一帧顺便记一次；转屏、关闭这些事件也记进去
change("App/Support/OrientationLog.swift", "    @objc private func tick() {\n", "    @objc private func tick() {\n        ScrollRecorder.shared.tick()\n")
change("App/Support/OrientationLog.swift", "        text = text.isEmpty ? entry", "        ScrollRecorder.shared.note(item)\n        text = text.isEmpty ? entry")
# 写明测哪个 App：直接打开测试程序时没有测试配置
change("UITests/PlayerUITests.swift", "let app = XCUIApplication()", 'let app = XCUIApplication(bundleIdentifier: "dev.local.infuse")')
# 多放些视频：加了 -uiTestingLabel（深滚试验）时 120 个，最后 20 个看过；没加时还是 40 个
change("App/Support/TestingLibrary.swift", "return (1...40).map", 'let many = ProcessInfo.processInfo.arguments.contains("-uiTestingLabel")\n        return (1...(many ? 120 : 40)).map')
change("App/Support/TestingLibrary.swift", '"第 %02d 个"', '(many ? "第 %03d 个" : "第 %02d 个")')
change("App/Support/TestingLibrary.swift", "if number > 20 {", "if number > (many ? 100 : 20) {")
# 写真的时长，封面才截得出来（写着 1 小时、文件只有 3 分钟的，封面一直是灰的）：顺便看转屏时封面闪不闪灰
change("App/Support/TestingLibrary.swift", "duration: Double(number) * 60,", "duration: many ? source.duration : Double(number) * 60,")
# 扶了一下也记一笔
change(
    "App/Home/HomeScrollKeeper.swift",
    "                scroll.setContentOffset(",
    '                ScrollRecorder.shared.note("扶：\\(Int(now.y)) → \\(Int(target))，第一排在 \\(Int(now.grid.top))，卡片一共高 \\(Int(now.grid.height))，还剩 \\(framesToHold) 帧，这轮还能挪 \\(movesLeft) 次")\n                scroll.setContentOffset(',
)
if style == "old":
    change(
        "App/Home/HomeView.swift",
        "    @Environment(\\.scenePhase) private var scenePhase\n",
        "    @Environment(\\.scenePhase) private var scenePhase\n    @Environment(\\.horizontalSizeClass) private var sizeClass\n",
    )
    change(
        "App/Home/HomeView.swift",
        "HomeCardSize.fitting(width: proxy.size.width, isPad: UIDevice.current.userInterfaceIdiom == .pad)",
        "sizeClass == .regular ? HomeCardSize.large : .small",
    )
    change("App/Home/HomeScrollKeeper.swift", "        framesToHold = 60\n", "        return\n")
print(f"{root} 改成了试验版：{style}")
