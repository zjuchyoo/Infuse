import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct HomeView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var playback: PlaybackStore
    @EnvironmentObject private var settings: LibrarySettings
    @EnvironmentObject private var folders: AddedFolders
    @Environment(\.scenePhase) private var scenePhase

    @State private var opening: VideoItem?
    @State private var openToken = UUID()
    @State private var showOpening = false
    @State private var errorMessage: String?

    // 1.2
    /// 多选的状态放在一个对象里（不用 @State）：长按菜单、卡片、底栏的点击都改同一份，不会各改各的。
    @StateObject private var picking = SelectionModel()
    @State private var detailItem: VideoItem?
    // 1.3.2「重选缩略图」
    @State private var thumbnailItem: VideoItem?
    /// 播放界面开着时回到前台，没刷新清单，等关掉播放界面再刷
    @State private var reloadAfterPlayer = false
    @ObservedObject private var choices = ThumbnailChoices.shared
    @State private var deleteTargets: [VideoItem] = []
    @State private var showDeleteConfirm = false
    @State private var showHidden = false
    @State private var showFolders = false
    // 1.6
    @State private var showShortVideos = false
    @State private var showFolderPicker = false
    @State private var importingName: String?
    @State private var notice: Notice?

    var body: some View {
        let visible = library.arranged(settings: settings, playback: playback)
        ZStack {
            NightBackground()

            // 1.6：卡片多大，看首页真的有多宽（见 HomeCardSize.fitting）
            GeometryReader { proxy in
                let size = HomeCardSize.fitting(width: proxy.size.width, isPad: UIDevice.current.userInterfaceIdiom == .pad)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header(visible: visible)
                        accessNotice
                        if visible.isEmpty {
                            if !library.isLoading { emptyState }
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: size.minimum), spacing: size.spacing, alignment: .top)],
                                alignment: .leading,
                                spacing: size.rowSpacing
                            ) {
                                ForEach(visible) { item in
                                    card(for: item)
                                }
                            }
                            .background(
                                HomeScrollKeeper(size: size, count: visible.count, statusBar: proxy.safeAreaInsets.top)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            )
                            .padding(.top, 18)
                        }
                        footer
                    }
                    .padding(.horizontal, size.margin)
                    .padding(.bottom, 28)
                }
                .refreshable { await library.reload() }
            }

            if showOpening, let opening {
                openingOverlay(for: opening)
            }
            if let importingName {
                importOverlay(name: importingName)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if picking.isActive {
                selectionBar(visible: visible)
            }
        }
        .task { await library.reload() }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            // 1.3.2：播放界面开着时（比如下拉控制中心再回来）先不刷新清单：刷新会让首页把全部视频重排一遍，
            // 视频多了会卡住正在拖的进度条。等播放界面关掉再刷。
            if PlayerScreen.isShowing {
                reloadAfterPlayer = true
            } else {
                Task { await library.reload() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: PlayerScreen.didHide)) { _ in
            guard reloadAfterPlayer else { return }
            reloadAfterPlayer = false
            Task { await library.reload() }
        }
        .task(id: opening?.id) {
            // 本机视频一般瞬间就能打开；超过 0.3 秒才显示「正在打开」，避免闪一下。
            showOpening = false
            guard opening != nil else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled, opening != nil { showOpening = true }
        }
        .onOpenURL { url in
            Task { await importShared(url) }
        }
        .alert("打不开这个视频", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert(notice?.title ?? "", isPresented: noticeBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(notice?.message ?? "")
        }
        .modifier(DeleteQuestion(title: deleteTitle, message: deleteMessage, isPresented: $showDeleteConfirm) {
            let targets = deleteTargets
            Task { await delete(targets) }
        })
        .sheet(item: $detailItem) { item in
            VideoDetailView(item: item)
        }
        .sheet(item: $thumbnailItem) { item in
            ThumbnailChoiceView(item: item)
        }
        .sheet(isPresented: $showHidden) {
            HiddenVideosView()
        }
        .sheet(isPresented: $showShortVideos) {
            ShortVideosView()
        }
        .sheet(isPresented: $showFolders) {
            AddedFoldersView(onAdd: {
                showFolders = false
                // 等这一页收起来再弹文件夹选择器，否则系统不弹
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    showFolderPicker = true
                }
            })
        }
        .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder]) { result in
            addFolder(result)
        }
        // 1.4：告诉播放界面首页现在是横着排还是竖着排，退出播放后核对用
        .background(
            GeometryReader { proxy in
                let isLandscape = proxy.size.width > proxy.size.height
                Color.clear
                    .onAppear { HomeLayout.isLandscape = isLandscape }
                    .onChange(of: isLandscape) { HomeLayout.isLandscape = $0 }
            }
        )
        .homeTestProbe()
    }

    // MARK: - 视频卡片

    /// 多选时换成另一种卡片（只管勾选，没有长按菜单）。
    /// 不和平时共用一个带长按菜单的按钮：长按菜单刚收起时，下一下点击可能还会落到刚才长按的那张卡片上，
    /// 结果点别的卡片反而把刚选中的那张取消了。换成新的视图就没有这个问题。
    @ViewBuilder
    private func card(for item: VideoItem) -> some View {
        if picking.isActive {
            let chosen = picking.ids.contains(item.id)
            VideoCard(
                item: item,
                progress: playback.progress(for: item.id),
                watchCount: playback.tally(for: item.id).count,
                selected: chosen
            )
            .onTapGesture { toggle(item) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { toggle(item) }
            // 界面自动测试按画面尺寸找视频（用户看不到）
            .accessibilityIdentifier("video:\(item.pixelWidth)x\(item.pixelHeight)")
            .id("select:" + item.id)
        } else {
            Button {
                open(item)
            } label: {
                VideoCard(
                    item: item,
                    progress: playback.progress(for: item.id),
                    watchCount: playback.tally(for: item.id).count
                )
            }
            .buttonStyle(PressableCardStyle())
            .contextMenu {
                Button("多选", systemImage: "checkmark.circle") {
                    // 等长按菜单完全收起再进入多选，免得收起动画里的点击落到别的地方
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        startSelecting(with: item)
                    }
                }
                Button("不再显示", systemImage: "eye.slash") {
                    settings.hide([item.id])
                }
                Button("详细信息", systemImage: "info.circle") {
                    detailItem = item
                }
                Divider()
                // 1.3.2：用户要求放在「删除」旁边
                Button("重选缩略图", systemImage: "photo.on.rectangle.angled") {
                    thumbnailItem = item
                }
                Button("删除", systemImage: "trash", role: .destructive) {
                    askDelete([item])
                }
            }
            // 界面自动测试按画面尺寸找视频（用户看不到）
            .accessibilityIdentifier("video:\(item.pixelWidth)x\(item.pixelHeight)")
            // 自己选过封面的，界面自动测试能读到「自选封面 第几秒」
            .accessibilityValue(choices.chosenSeconds(for: item).map { String(format: "自选封面 %.3f", $0) } ?? "")
        }
    }

    // MARK: - 顶部

    private func header(visible: [VideoItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if picking.isActive {
                        Text("选择视频")
                            .font(.system(size: 30, weight: .heavy))
                            .foregroundStyle(Palette.text)
                    } else {
                        // 标题用 iPhone/iPad 自带的 Bodoni 斜体，像古典书籍的书名
                        Text("Nyx")
                            .font(.custom("BodoniSvtyTwoITCTT-BookIta", size: 46, relativeTo: .largeTitle))
                            .foregroundStyle(Palette.text)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("home.title")
                    }
                }
                // 两种标题高度不同，固定高度，进出多选时下面的内容不会跳
                .frame(minHeight: 56, alignment: .leading)
                Spacer(minLength: 0)
                if picking.isActive {
                    Button(LibraryArrange.toggleAll(selected: picking.ids, visible: visible.map(\.id)).isEmpty ? "全不选" : "全选") {
                        debugLog("all")
                        picking.ids = LibraryArrange.toggleAll(selected: picking.ids, visible: visible.map(\.id))
                    }
                    .buttonStyle(CapsuleButtonStyle())
                    .accessibilityIdentifier("home.selectAll")
                    Button("完成") {
                        stopSelecting()
                    }
                    .buttonStyle(CapsuleButtonStyle(prominent: true))
                    .accessibilityIdentifier("home.selectDone")
                } else {
                    moreMenu
                }
            }
            .padding(.top, 18)

            if picking.isActive {
                Text(subtitle(visible: visible))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted)
                    .padding(.top, 10)
            } else {
                HStack(alignment: .center, spacing: 10) {
                    sortMenu
                    Spacer(minLength: 0)
                    Text(countLine(visible: visible))
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.top, 14)
                Text(sourceLine)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted.opacity(0.85))
                    .padding(.top, 10)
                if let notShown = notShownLine {
                    Label(notShown, systemImage: "eye.slash")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted.opacity(0.85))
                        .padding(.top, 4)
                }
            }
        }
        .font(.system(size: 16))
        .foregroundStyle(Palette.orange)
        .padding(.bottom, 2)
    }

    private var sortMenu: some View {
        Menu {
            if #available(iOS 17.0, *) {
                sortRows
            } else {
                // iOS 16 的菜单不显示行里的第二行小字，改写在菜单最上面
                Section(settings.sortOrder == .random ? settings.sortOrder.hint : "现在是\(settings.sortOrder.hint)") {
                    sortRows
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.orange)
                Text(settings.sortOrder.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Palette.surface.opacity(0.85), in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .accessibilityLabel("排序")
        .accessibilityValue(settings.sortOrder.title)
        .accessibilityIdentifier("home.sortMenu")
    }

    /// 1.6：选中的那行打勾、写着现在是哪个方向，再点一次就反过来。
    /// 用开关而不是选择器：选择器里点已经选中的那行，收不到
    private var sortRows: some View {
        ForEach(LibrarySortKey.allCases, id: \.self) { key in
            Toggle(isOn: Binding(
                get: { settings.sortOrder.key == key },
                set: { _ in settings.chooseSort(key) }
            )) {
                Text(key.title)
                if settings.sortOrder.key == key {
                    Text(settings.sortOrder.hint)
                }
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("多选", systemImage: "checkmark.circle") {
                startSelecting(with: nil)
            }
            // 1.6：代替 1.2 的「实况和短片」
            Button("隐藏短视频：\(settings.shortVideos.isOn ? "\(settings.shortVideos.minutes) 分钟以内" : "关")", systemImage: "timer") {
                showShortVideos = true
            }
            Divider()
            Button("添加文件夹", systemImage: "folder.badge.plus") {
                showFolderPicker = true
            }
            if !folders.folders.isEmpty {
                Button("添加的文件夹（\(folders.folders.count)）", systemImage: "folder") {
                    showFolders = true
                }
            }
            Button("已隐藏的视频（\(hiddenCount)）", systemImage: "eye.slash") {
                showHidden = true
            }
            .disabled(hiddenCount == 0)
            Divider()
            // 1.4：播放时左上角显示每秒换几张画面，方便对照手感
            Toggle(isOn: $settings.showsScrubStats) {
                Label("显示滑动数据", systemImage: "speedometer")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Palette.text)
                .frame(width: 38, height: 38)
                .background(Palette.surface.opacity(0.85), in: Circle())
                .overlay(Circle().strokeBorder(Palette.hairline, lineWidth: 1))
                .contentShape(Circle())
        }
        .accessibilityLabel("更多")
        .accessibilityIdentifier("home.moreMenu")
    }

    /// 「不再显示」的视频里，现在还在的有几个
    private var hiddenCount: Int {
        library.items.filter { settings.hiddenIDs.contains($0.id) }.count
    }

    /// 多选时标题下面那行
    private func subtitle(visible: [VideoItem]) -> String {
        "已选 \(picking.ids.count) 个 · 共 \(visible.count) 个"
    }

    /// 排序按钮右边：一共显示了几个
    private func countLine(visible: [VideoItem]) -> String {
        if library.isLoading && library.items.isEmpty { return "正在读取…" }
        return "\(visible.count) 个视频"
    }

    /// 各个来源各有几个
    private var sourceLine: String {
        var parts = ["相册 \(library.photoCount)", "Nyx 文件夹 \(library.fileCount)"]
        if !folders.folders.isEmpty { parts.append("添加的文件夹 \(library.folderCount)") }
        return parts.joined(separator: "  ·  ")
    }

    /// 有没显示出来的视频时，说一声是哪些
    private var notShownLine: String? {
        var notShown: [String] = []
        let shortCount = library.counts(settings: settings).short
        if shortCount > 0 { notShown.append("\(shortCount) 个不到 \(settings.shortVideos.minutes) 分钟的") }
        if hiddenCount > 0 { notShown.append("\(hiddenCount) 个已隐藏") }
        return notShown.isEmpty ? nil : "没显示：" + notShown.joined(separator: "、")
    }

    @ViewBuilder
    private var accessNotice: some View {
        switch library.photoStatus {
        case .denied, .restricted:
            NoticeCard(
                message: "没有相册权限，所以看不到相册里的视频。" + photoSwitchPlace,
                actionTitle: "去设置里打开",
                action: { openSettings() }
            )
            .padding(.top, 14)
        case .limited:
            NoticeCard(
                message: "现在只能看到你挑选过的部分相册视频。想看全部，请在设置里把「照片」改成「\(fullAccessName)」。" + photoSwitchPlace,
                actionTitle: "去设置",
                action: { openSettings() }
            )
            .padding(.top, 14)
        default:
            EmptyView()
        }
    }

    /// 「照片」权限里看全部的那一项：iOS 17 起叫「完全访问」，以前叫「所有照片」
    private var fullAccessName: String {
        if #available(iOS 17.0, *) { return "完全访问" }
        return "所有照片"
    }

    /// 巨魔装的 App 在「设置」里没有自己的那一页（巨魔的规矩），只能从照片权限那边找
    private var photoSwitchPlace: String {
        AppInfo.isTrollStore ? "位置：「设置」→「隐私与安全性」→「照片」→「Nyx」。" : ""
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            MoonIllustration()
                .padding(.bottom, 6)
            Text(library.items.isEmpty ? "还没有视频" : "视频都被隐藏了")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Palette.text)
            if library.items.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    EmptyHint(icon: "photo.on.rectangle", text: "相册里的视频会自动出现在这里。")
                    EmptyHint(icon: "folder", text: "把视频放进「文件」App →「\(deviceFolderName)」→「Nyx」，再回来往下拉刷新。")
                    EmptyHint(icon: "folder.badge.plus", text: "或者点右上角「…」→「添加文件夹」。")
                }
                .padding(16)
                .frame(maxWidth: 380, alignment: .leading)
                .background(Palette.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Palette.hairline, lineWidth: 1)
                )
                .padding(.top, 4)
            } else {
                if hiddenCount > 0 {
                    Text("点右上角「…」，可以找回「不再显示」的视频。")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Palette.muted)
                        .multilineTextAlignment(.center)
                }
                if library.counts(settings: settings).short > 0 {
                    Text("不到 \(settings.shortVideos.minutes) 分钟的自动藏起来了。")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Palette.muted)
                    Button("改分钟数") { showShortVideos = true }
                        .buttonStyle(CapsuleButtonStyle())
                        .accessibilityIdentifier("home.changeShortVideos")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
    }

    /// 「文件」App 里本机那一栏的名字
    private var deviceFolderName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "我的 iPad" : "我的 iPhone"
    }

    private var footer: some View {
        HStack(spacing: 5) {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 10))
            Text("Nyx \(AppInfo.version)\(AppInfo.isTrollStore ? " 巨魔版" : "")（编译号 \(AppInfo.build)）")
                .font(.system(size: 11))
        }
        .foregroundStyle(Palette.muted.opacity(0.6))
        .frame(maxWidth: .infinity)
        .padding(.top, 36)
    }

    // MARK: - 多选

    private func startSelecting(with item: VideoItem?) {
        debugLog("start:\(item.map(Self.shortName) ?? "-")")
        picking.ids = item.map { [$0.id] } ?? []
        withAnimation(.easeOut(duration: 0.2)) { picking.isActive = true }
    }

    private func stopSelecting() {
        debugLog("stop")
        withAnimation(.easeOut(duration: 0.2)) { picking.isActive = false }
        picking.ids = []
    }

    private func toggle(_ item: VideoItem) {
        debugLog("tap:\(Self.shortName(item))")
        if picking.ids.contains(item.id) {
            picking.ids.remove(item.id)
        } else {
            picking.ids.insert(item.id)
        }
        debugLog("n=\(picking.ids.count)")
    }

    private func debugLog(_ entry: String) {
        #if DEBUG
        picking.log.append(entry)
        #endif
    }

    private static func shortName(_ item: VideoItem) -> String {
        "\(item.isPhoto ? "p" : "f")\(item.pixelWidth)x\(item.pixelHeight)"
    }

    private var selectLogText: String {
        #if DEBUG
        return picking.log.joined(separator: " ")
        #else
        return ""
        #endif
    }

    private func selectionBar(visible: [VideoItem]) -> some View {
        let chosen = visible.filter { picking.ids.contains($0.id) }
        return HStack {
            Button {
                settings.hide(chosen.map(\.id))
                stopSelecting()
            } label: {
                Label("不再显示", systemImage: "eye.slash")
            }
            .accessibilityIdentifier("home.hideSelected")
            Spacer()
            Text("已选 \(chosen.count) 个")
                .font(.system(size: 13))
                .foregroundStyle(Palette.muted)
                .accessibilityIdentifier("home.selectionCount")
                .accessibilityValue(selectLogText)
            Spacer()
            Button(role: .destructive) {
                askDelete(chosen)
            } label: {
                Label("删除", systemImage: "trash")
            }
            .foregroundStyle(chosen.isEmpty ? Palette.muted : Palette.danger)
            .accessibilityIdentifier("home.deleteSelected")
        }
        .disabled(chosen.isEmpty)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(chosen.isEmpty ? Palette.muted : Palette.orange)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(Palette.hairline).frame(height: 0.5)
        }
    }

    // MARK: - 删除

    private func askDelete(_ items: [VideoItem]) {
        guard !items.isEmpty else { return }
        deleteTargets = items
        showDeleteConfirm = true
    }

    private var deleteTitle: String {
        deleteTargets.count == 1 ? "删除「\(deleteTargets[0].title)」？" : "删除这 \(deleteTargets.count) 个视频？"
    }

    private var deleteMessage: String {
        let photos = deleteTargets.filter(\.isPhoto).count
        let files = deleteTargets.count - photos
        var lines: [String] = []
        if files > 0 {
            lines.append(photos > 0 ? "\(files) 个文件会直接删掉，不能恢复。" : "文件会直接删掉，不能恢复。")
        }
        if photos > 0 {
            lines.append(files > 0
                ? "相册里的 \(photos) 个会进「最近删除」，系统还会再问你一次。"
                : "会从相册里删掉（进「最近删除」，30 天内能找回），系统还会再问你一次。")
        }
        return lines.joined(separator: "\n")
    }

    private func delete(_ targets: [VideoItem]) async {
        let outcome = await library.delete(targets)
        if picking.isActive { stopSelecting() }
        if !outcome.failed.isEmpty {
            notice = Notice(
                title: "有 \(outcome.failed.count) 个没删掉",
                message: outcome.failed.prefix(5).joined(separator: "\n")
            )
        }
    }

    // MARK: - 添加文件夹 / 分享进来

    private func addFolder(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            do {
                try folders.add(url)
                Task { await library.reload() }
            } catch {
                notice = Notice(title: "没有添加", message: error.localizedDescription)
            }
        case .failure(let error):
            notice = Notice(title: "没有添加", message: error.localizedDescription)
        }
    }

    private func importShared(_ url: URL) async {
        importingName = url.deletingPathExtension().lastPathComponent
        defer { importingName = nil }
        do {
            if let item = try await library.importShared(url) {
                importingName = nil
                open(item)
            }
        } catch {
            notice = Notice(title: "没能打开", message: error.localizedDescription)
        }
    }

    private func importOverlay(name: String) -> some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .tint(Palette.orange)
                Text("正在把「\(name)」存进 Nyx 文件夹…")
                    .font(.subheadline)
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("大视频要复制一会儿，存好就自动播放。")
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
            }
            .padding(24)
            .frame(maxWidth: 340)
            .background(Palette.surfaceHigh, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
            .padding(.horizontal, 24)
        }
    }

    // MARK: - 打开视频

    private func open(_ item: VideoItem) {
        guard opening == nil else { return }
        let token = UUID()
        openToken = token
        opening = item
        Task {
            do {
                let playerItem = try await PlayerItemLoader.makePlayerItem(for: item)
                guard openToken == token else { return }
                opening = nil
                PlayerLauncher.present(video: item, playerItem: playerItem)
            } catch {
                guard openToken == token else { return }
                opening = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func openingOverlay(for item: VideoItem) -> some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .tint(Palette.orange)
                Text("正在打开「\(item.title)」…")
                    .font(.subheadline)
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Text("如果视频只存在 iCloud 上，系统要先把它取回来。")
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
                Button("取消") {
                    openToken = UUID()
                    opening = nil
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.orange)
                .padding(.top, 4)
            }
            .padding(24)
            .frame(maxWidth: 340)
            .background(Palette.surfaceHigh, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
            .padding(.horizontal, 24)
        }
    }

    private var noticeBinding: Binding<Bool> {
        Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// 删除前问一句。iPhone 上从屏幕底下弹出来，iPad 上用屏幕中间的提示框。
///
/// iPad 上「从底下弹出来」会变成一个气泡，要挂在某个东西旁边；挂在整个首页上时，iPadOS 16 找不到地方画：
/// 什么都看不见，还蒙着一层透明的东西，把下一次点击吃掉，看着像点了「删除」没反应。
private struct DeleteQuestion: ViewModifier {
    let title: String
    let message: String
    @Binding var isPresented: Bool
    let delete: () -> Void

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.alert(title, isPresented: $isPresented) { buttons } message: { Text(message) }
        } else {
            content.confirmationDialog(title, isPresented: $isPresented, titleVisibility: .visible) { buttons } message: { Text(message) }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button("删除", role: .destructive, action: delete)
            .accessibilityIdentifier("home.confirmDelete")
        Button("取消", role: .cancel) {}
    }
}

/// 一条提示（弹框）
private struct Notice {
    var title: String
    var message: String
}

private struct NoticeCard: View {
    let message: String
    let actionTitle: String
    let action: () -> Void

    /// 「照片带感叹号」iOS 18 才有，旧系统用感叹号
    private var icon: String {
        if #available(iOS 18.0, *) { return "photo.badge.exclamationmark" }
        return "exclamationmark.triangle"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.orange)
                .frame(width: 32, height: 32)
                .background(Palette.orange.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Button(actionTitle, action: action)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Palette.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Palette.orange.opacity(0.25), lineWidth: 1)
        )
    }
}

/// 胶囊形的小按钮（多选时的「全选」「完成」）
struct CapsuleButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(prominent ? Palette.chipText : Palette.text)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background {
                if prominent {
                    Capsule().fill(Palette.warmGradient)
                } else {
                    Capsule().fill(Palette.surface.opacity(0.85))
                    Capsule().strokeBorder(Palette.hairline, lineWidth: 1)
                }
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// 空白页的一行提示（左边小图标）
private struct EmptyHint: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.orange)
                .frame(width: 22, alignment: .center)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 13.5))
                .foregroundStyle(Palette.text.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 空白页的插图：夜里一弯橙色的月亮，外面一圈淡淡的光，旁边几颗星星。用图形画的，不是图片。
private struct MoonIllustration: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Palette.orange.opacity(0.22), Palette.orange.opacity(0)],
                        center: .center,
                        startRadius: 10,
                        endRadius: 80
                    )
                )
                .frame(width: 160, height: 160)
            Circle()
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                .frame(width: 112, height: 112)
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Palette.orangeLight, Palette.orangeDeep],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 58, height: 58)
                .mask(
                    ZStack {
                        Rectangle()
                        Circle()
                            .frame(width: 50, height: 50)
                            .offset(x: 17, y: -11)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                )
                .offset(x: -4, y: 2)
            Image(systemName: "sparkle")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.text.opacity(0.85))
                .offset(x: 34, y: -30)
            Image(systemName: "sparkle")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Palette.text.opacity(0.55))
                .offset(x: 46, y: 6)
            Image(systemName: "sparkle")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(Palette.text.opacity(0.4))
                .offset(x: -40, y: -26)
        }
        .frame(width: 160, height: 140)
        .accessibilityHidden(true)
    }
}

private extension View {
    /// 只在界面自动测试（Debug 编译）里存在：报告首页现在是横屏还是竖屏。正式安装包里什么也不加。
    @ViewBuilder
    func homeTestProbe() -> some View {
        #if DEBUG
        background(
            ZStack(alignment: .topLeading) {
                GeometryReader { proxy in
                    Color.clear
                        .frame(width: 2, height: 2)
                        .accessibilityElement()
                        .accessibilityLabel(proxy.size.width > proxy.size.height ? "orient=landscape" : "orient=portrait")
                        .accessibilityIdentifier("home.probe")
                }
                // 1.3.7：逐帧的方向记录（数回首页时转了几次）
                OrientationLogProbe()
            }
        )
        #else
        self
        #endif
    }
}

/// 多选：在不在多选、选了哪些。
@MainActor
final class SelectionModel: ObservableObject {
    @Published var isActive = false
    @Published var ids = Set<String>()
    #if DEBUG
    /// 界面测试用：多选时发生了什么（开始、勾了谁、退出），读在「已选 N 个」的 accessibilityValue 里
    @Published var log: [String] = []
    #endif
}
