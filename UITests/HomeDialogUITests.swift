import XCTest

/// 首页弹出来的系统页面：删除前的确认、选文件夹。
///
/// 最低系统降到 iOS 16 时加的（2026-12-28）：代码是同一份，可这两样是系统画的，旧系统上的样子和脾气跟新系统不一样。
final class HomeDialogUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// 删除要先问一句，确认了卡片才消失。
    @MainActor
    func testDeleteAsksFirst() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        // 相册和 Nyx 文件夹里各有一个，相册里的会晚一点出来
        let deadline = Date().addingTimeInterval(30)
        while ui.cardCount(AppDriver.landscapeVideo) < 2 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
        }
        let before = ui.cardCount(AppDriver.landscapeVideo)
        // 还是只有一个（相册权限没给上）就不删：别的测试还要用它
        try XCTSkipIf(before < 2, "首页只有一个横屏测试视频，不删")

        ui.longPressMenu(on: AppDriver.landscapeVideo, choose: "删除")
        XCTAssertTrue(ui.app.buttons["重选缩略图"].waitForNonExistence(timeout: 10), "长按菜单应该收起来")
        let confirm = ui.waitForDeleteQuestion()
        XCTAssertEqual(ui.cardCount(AppDriver.landscapeVideo), before, "还没确认，不应该删")
        confirm.tap()

        // 删的是相册里的那个时，系统还会再问一次
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let asked = Date().addingTimeInterval(8)
        while ui.cardCount(AppDriver.landscapeVideo) == before && Date() < asked {
            for place in [ui.app, springboard] {
                for title in ["Delete", "删除"] where place.alerts.buttons[title].exists {
                    ui.screenshot("系统再问一次")
                    place.alerts.buttons[title].tap()
                }
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        ui.waitForCount(AppDriver.landscapeVideo, before - 1, "确认删除之后应该少一张卡片")
    }

    /// 多选以后点底下的「删除」，也要先问一句；不确认就什么都不删，还在多选。
    @MainActor
    func testDeleteSelectedAsksFirst() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        ui.longPressMenu(on: AppDriver.landscapeVideo, choose: "多选")
        ui.waitForSelectionCount(1)
        ui.app.buttons["home.deleteSelected"].tap()
        let confirm = ui.waitForDeleteQuestion()
        // 新系统的 iPhone 上没有「取消」，点旁边就是取消。点标题那里：顶上正中间是灵动岛，点了 App 收不到
        let cancel = ui.app.buttons["取消"]
        if cancel.exists {
            cancel.tap()
        } else {
            ui.app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.115)).tap()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10), "取消以后，问的那句应该收起来")
        ui.waitForSelectionCount(1)
        XCTAssertTrue(ui.app.buttons.matching(identifier: AppDriver.landscapeVideo).firstMatch.exists, "没确认，不应该删")
    }

    /// 选文件夹的页面关掉以后，再点「添加文件夹」还能打开。
    /// iPhone 上往下一划就关掉；iPad 上划不动（新旧系统都一样），点左上角的「取消」（新系统上是个叉）。
    @MainActor
    func testFolderPickerOpensAgain() throws {
        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        ui.chooseAddFolder()
        let picker = ui.waitForFolderPicker("点「添加文件夹」应该弹出选文件夹的页面")
        Thread.sleep(forTimeInterval: 1.5)
        ui.screenshot("选文件夹")

        if UIDevice.current.userInterfaceIdiom == .pad {
            ui.tapInPicker(["Cancel", "取消", "Close", "关闭"], only: .button, "选文件夹的页面应该能取消")
        } else {
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
                forDuration: 0.1,
                thenDragTo: ui.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
                withVelocity: .fast,
                thenHoldForDuration: 0
            )
        }
        if !picker.waitForNonExistence(timeout: 10) {
            ui.screenshot("关掉之后")
            XCTFail("选文件夹的页面应该关掉了")
        }
        Thread.sleep(forTimeInterval: 1)

        ui.chooseAddFolder()
        ui.waitForFolderPicker("关掉以后，再点「添加文件夹」应该还能打开")
        ui.screenshot("再次打开选文件夹")
    }

    /// 「添加文件夹」整条路走一遍：选一个文件夹 → 里面的视频出现在首页、能打开 → 关掉 Nyx 再打开还在 → 移除以后不显示了，文件还在。
    ///
    /// 只在 iPad 上测：iPhone 上选文件夹的页面走法不一样。
    @MainActor
    func testAddedFolderShowsItsVideos() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPhone 上选文件夹的页面走法不一样")
        let folder = try SimulatorFiles.makeFolderOnMyPad("测试影片")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("海边.mp4")
        try FileManager.default.copyItem(at: try SimulatorFiles.nyxDocuments().appendingPathComponent("portrait.mp4"), to: video)

        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        ui.chooseAddFolder()
        ui.waitForFolderPicker("点「添加文件夹」应该弹出选文件夹的页面")
        ui.tapInPicker(["On My iPad", "我的 iPad", "我的iPad"], "左边应该有「我的 iPad」")
        ui.tapInPicker(["测试影片"], above: 45, "「我的 iPad」里应该有刚放进去的文件夹")
        let inside = ui.app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '海边'")).firstMatch
        if !inside.waitForExistence(timeout: 10) {
            ui.screenshot("点了文件夹之后")
            print("选文件夹的页面（点了文件夹之后）：\n\(ui.app.debugDescription)")
            XCTFail("点文件夹应该进到里面，看得到里面的视频")
        }
        ui.tapInPicker(["Open", "打开"], "选文件夹的页面应该有「打开」")

        let card = ui.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video:' AND label CONTAINS '海边'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "选好文件夹以后，里面的视频应该出现在首页")
        ui.screenshot("添加了文件夹")
        card.tap()
        XCTAssertTrue(ui.app.staticTexts["player.probe"].waitForExistence(timeout: 40), "点了视频，播放界面没有打开")
        ui.waitForProbe("添加的文件夹里的视频应该能放", timeout: 60) { $0["ready"] == "1" }
        ui.app.buttons["player.close"].tap()
        XCTAssertTrue(ui.app.staticTexts["player.probe"].waitForNonExistence(timeout: 15), "播放界面应该关掉了")

        ui.app.terminate()
        ui.app.launch()
        XCTAssertTrue(card.waitForExistence(timeout: 45), "关掉 Nyx 再打开，添加过的文件夹应该还在")

        ui.app.buttons["home.moreMenu"].tap()
        let entry = ui.app.buttons["添加的文件夹（1）"]
        XCTAssertTrue(entry.waitForExistence(timeout: 10), "「…」菜单里应该有「添加的文件夹（1）」")
        entry.tap()
        let remove = ui.app.buttons["移除"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "添加的文件夹页面没有打开")
        XCTAssertTrue(ui.app.staticTexts["1 个视频"].exists, "应该写着这个文件夹里有几个视频")
        ui.screenshot("添加的文件夹")
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 10), "移除以后，清单里不应该还有它")
        ui.app.buttons["完成"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 15), "移除以后，里面的视频不应该还在首页")
        XCTAssertTrue(FileManager.default.fileExists(atPath: video.path), "移除只是不显示，不能删文件")
    }

    /// 在「文件」里把一个视频分享给 Nyx：切到 Nyx 直接打开，存进了 Nyx 文件夹，首页也有它。
    ///
    /// 只在 iPad 上测：「文件」在 iPhone 上走法不一样，存和打开是同一份代码。
    @MainActor
    func testVideoSharedFromFilesOpens() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPhone 上「文件」的走法不一样")
        let folder = try SimulatorFiles.makeFolderOnMyPad("分享用")
        let documents = try SimulatorFiles.nyxDocuments()
        let saved = documents.appendingPathComponent("山顶.mp4")
        try? FileManager.default.removeItem(at: saved)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: saved)
        }
        try FileManager.default.copyItem(
            at: documents.appendingPathComponent("portrait.mp4"), to: folder.appendingPathComponent("山顶.mp4")
        )

        let ui = AppDriver(test: self)
        ui.waitForCard(AppDriver.landscapeVideo)
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()
        let myPad = ["On My iPad", "我的 iPad", "我的iPad"]
        if !files.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", myPad)).firstMatch.waitForExistence(timeout: 15) {
            // 左边那一栏收着
            ui.tapInPicker(["Show Sidebar", "显示边栏", "Browse", "浏览"], in: files, "「文件」应该能打开左边那一栏")
        }
        ui.tapInPicker(myPad, in: files, "「文件」里应该有「我的 iPad」")
        ui.tapInPicker(["分享用"], in: files, above: 45, "「我的 iPad」里应该有刚放进去的文件夹")

        let name = files.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '山顶'")).firstMatch
        if !name.waitForExistence(timeout: 15) {
            ui.screenshot("点了文件夹之后")
            print("「文件」（点了文件夹之后）：\n\(files.debugDescription)")
            XCTFail("文件夹里应该有刚放进去的视频")
        }
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -45)).press(forDuration: 1.2)
        ui.tapInPicker(["Share", "Share…", "共享", "分享"], in: files, "长按视频的菜单里应该有「共享」")
        ui.tapNyxInShareSheet(of: files)

        XCTAssertTrue(ui.app.wait(for: .runningForeground, timeout: 30), "选了 Nyx 应该切过去")
        XCTAssertTrue(ui.app.staticTexts["player.probe"].waitForExistence(timeout: 60), "分享进来的视频应该直接打开")
        ui.waitForProbe("分享进来的视频应该能放", timeout: 60) { $0["ready"] == "1" }
        ui.screenshot("分享进来的视频")
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path), "应该存进 Nyx 文件夹")
        ui.app.buttons["player.close"].tap()
        let card = ui.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'video:' AND label CONTAINS '山顶'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "首页应该有分享进来的视频")
    }
}

private extension AppDriver {
    /// 删除前问的那句话里的「删除」。没问就算没过。
    func waitForDeleteQuestion() -> XCUIElement {
        let confirm = app.buttons.matching(NSPredicate(
            format: "identifier == 'home.confirmDelete' OR (label == '删除' AND identifier != 'home.deleteSelected')"
        )).firstMatch
        if !confirm.waitForExistence(timeout: 10) {
            screenshot("点了删除之后")
            XCTFail("点「删除」应该先问一句")
        }
        Thread.sleep(forTimeInterval: 0.6)
        screenshot("删除前的确认")
        return confirm
    }

    func chooseAddFolder() {
        app.buttons["home.moreMenu"].tap()
        let entry = app.buttons["添加文件夹"]
        if !entry.waitForExistence(timeout: 10) {
            screenshot("点了「…」之后")
            XCTFail("「…」菜单里应该有「添加文件夹」")
        }
        entry.tap()
    }

    /// 在选文件夹的页面里点一下写着其中一个名字的东西（模拟器的系统是英文的）。
    /// 有好几个就点最左边的：已经在「我的 iPad」里时，左边那一栏和上面的标题都叫这个名字。
    /// 按位置点，不问系统点不点得到：这一页是别的程序画的，旧系统上常说点不到。
    /// - Parameter files: 不是在 Nyx 里，是在「文件」App 里（长得一样）。
    /// - Parameter kind: 只找这一种东西。
    /// - Parameter above: 往上挪多少再点。文件夹要点图标，点名字是改名。
    func tapInPicker(
        _ names: [String], in files: XCUIApplication? = nil, only kind: XCUIElement.ElementType = .any, above: CGFloat = 0, _ message: String
    ) {
        let place = files ?? app
        // 慢的机器上问一遍要好几秒，这里至少要问两遍
        let deadline = Date().addingTimeInterval(60)
        var last: CGRect?
        while true {
            let now = leftmostFrame(of: names, only: kind, in: place)
            // 连着两次都在同一个地方才点：页面刚弹出来时还在动
            if let now, now == last {
                place.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                    dx: now.midX - place.frame.minX,
                    dy: (above > 0 ? now.minY - above : now.midY) - place.frame.minY
                )).tap()
                Thread.sleep(forTimeInterval: 2)
                return
            }
            if Date() > deadline {
                screenshot("失败：\(message)")
                print("界面结构（没找到 \(names)）：\n\(place.debugDescription)")
                XCTFail(message)
                return
            }
            last = now
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// 写着其中一个名字的东西里，最左边那个在哪。
    ///
    /// 选文件夹的页面是别的程序画的，新系统上（iPadOS 26.5）找它里面的东西有两个坑，16.1 上都没有：
    /// - `app.snapshot()` 把整个界面一次记下来，里面只有 Nyx 自己，没有这一页，所以要一个个去问；
    /// - 只要 Nyx 这边有一个对得上的，问的时候就不去那一页里找了。那一页在 Nyx 这边放了一条叫「Cancel」的（只有 1 宽，看不见，不是按钮），
    ///   所以找关闭按钮时要写明只找按钮（`only: .button`）。
    private func leftmostFrame(of names: [String], only kind: XCUIElement.ElementType, in place: XCUIApplication) -> CGRect? {
        place.descendants(matching: kind).matching(NSPredicate(format: "label IN %@", names))
            .allElementsBoundByIndex
            // 不用 `frame`：问的时候要是没了，`frame` 会让测试直接停掉，`snapshot()` 只是报个错，过一会儿再问
            .compactMap { try? $0.snapshot().frame }
            // 看不见的细条不算
            .filter { $0.width > 10 && $0.height > 10 }
            .min { $0.minX < $1.minX }
    }

    /// 在「分享」的那一排 App 里点 Nyx。
    /// 每个 App 叫什么，系统对测试程序保密（全是同一个占位的词），所以认图标：Nyx 的是深色底，「更多」和模拟器自带的那几个都不是。
    func tapNyxInShareSheet(of files: XCUIApplication) {
        let sheet = files.descendants(matching: .any).matching(identifier: "ActivityListView").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 20), "点「共享」应该弹出分享的页面")
        Thread.sleep(forTimeInterval: 2)
        screenshot("分享")
        let screen = files.frame
        // 图标在每一格的上半截，60×60。取右上角那一块：「月亮的暗面」只有这边从上到下都是深色，左边是亮的月牙
        let spots = sheet.cells.allElementsBoundByIndex.map { CGPoint(x: $0.frame.midX + 18, y: $0.frame.minY + 34) }
        let shades = colors(at: spots.map { CGPoint(x: ($0.x - screen.minX) / screen.width, y: ($0.y - screen.minY) / screen.height) })
        guard let nyx = zip(spots, shades).first(where: { max($1.0, $1.1, $1.2) < 0.35 })?.0 else {
            print("界面结构（分享的页面）：\n\(files.debugDescription)")
            XCTFail("分享的那一排 App 里应该有 Nyx（\(spots.count) 格，颜色：\(shades)）")
            return
        }
        files.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: nyx.x - screen.minX, dy: nyx.y - screen.minY)).tap()
    }

    /// 选文件夹的页面是系统的另一个程序画的，认它顶上那一条。
    @discardableResult
    func waitForFolderPicker(_ message: String) -> XCUIElement {
        let bar = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        // 刚开机的模拟器第一次打开这一页，要画半分钟以上
        if !bar.waitForExistence(timeout: 60) {
            screenshot("失败：\(message)")
            print("首页界面结构（没看到选文件夹的页面）：\n\(app.debugDescription)")
            XCTFail(message)
        }
        return bar
    }
}

/// 模拟器里的程序能直接读写别的 App 的文件（真机上不行）。测试靠这个往「我的 iPad」里放一个文件夹。
private enum SimulatorFiles {
    struct NotFound: Error, CustomStringConvertible {
        let description: String
    }

    static func makeFolderOnMyPad(_ name: String) throws -> URL {
        let storage = try container("group.com.apple.FileProvider.LocalStorage", in: "Containers/Shared/AppGroup")
        let folder = storage.appendingPathComponent("File Provider Storage/\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func nyxDocuments() throws -> URL {
        try container("dev.local.infuse", in: "Containers/Data/Application").appendingPathComponent("Documents", isDirectory: true)
    }

    /// 每个 App 的文件夹名字是一串随机编号，是谁的写在里面的一个小文件里。
    private static func container(_ identifier: String, in place: String) throws -> URL {
        // 测试程序自己的文件夹在 …/data/Containers/Data/Application/<编号>，往上找到 data
        var data = URL(fileURLWithPath: NSHomeDirectory())
        while data.lastPathComponent != "data" && data.pathComponents.count > 1 { data.deleteLastPathComponent() }
        let all = try FileManager.default.contentsOfDirectory(at: data.appendingPathComponent(place), includingPropertiesForKeys: nil)
        for folder in all {
            let info = NSDictionary(contentsOf: folder.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist"))
            if info?["MCMMetadataIdentifier"] as? String == identifier { return folder }
        }
        throw NotFound(description: "模拟器里没找到 \(identifier) 的文件夹（\(all.count) 个里都不是）")
    }
}
