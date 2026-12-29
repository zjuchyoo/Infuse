"""临时试验（查清就删）：把一份代码改成试验用的。用法：patch.py <代码文件夹> <old|new|toggle>"""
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
lab = "ToggleLabUITests.swift" if style == "toggle" else "DeepScrollLabUITests.swift"
shutil.copy(here / lab, root / "UITests" / lab)
# 每一帧顺便记一次；转屏、关闭这些事件也记进去
change("App/Support/OrientationLog.swift", "    @objc private func tick() {\n", "    @objc private func tick() {\n        ScrollRecorder.shared.tick()\n")
change("App/Support/OrientationLog.swift", "        text = text.isEmpty ? entry", "        ScrollRecorder.shared.note(item)\n        text = text.isEmpty ? entry")
# 多放些视频：120 个，最后 20 个看过
change("App/Support/TestingLibrary.swift", "(1...40).map", "(1...120).map")
change("App/Support/TestingLibrary.swift", "第 %02d 个", "第 %03d 个")
change("App/Support/TestingLibrary.swift", "if number > 20 {", "if number > 100 {")
# 写明测哪个 App：直接打开测试程序时没有测试配置
change("UITests/PlayerUITests.swift", "let app = XCUIApplication()", 'let app = XCUIApplication(bundleIdentifier: "dev.local.infuse")')
if style == "toggle":
    change(
        "App/Library/LibrarySettings.swift",
        "            defaults.set(shortVideos.isOn, forKey: Keys.hidesShortVideos)\n",
        "            defaults.set(shortVideos.isOn, forKey: Keys.hidesShortVideos)\n"
        '            ScrollRecorder.shared.note("开关变成 \\(shortVideos.isOn)")\n',
    )
if style == "old":
    change(
        "App/Home/HomeView.swift",
        """ForEach(Array(visible.enumerated()), id: \\.offset) { slot in
                                ZStack {
                                    card(for: slot.element).id(slot.element.id)
                                }
                            }""",
        """ForEach(visible) { item in
                                card(for: item)
                            }""",
    )
print(f"{root} 改成了试验版：{style}")
