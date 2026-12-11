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
    @State private var deleteTargets: [VideoItem] = []
    @State private var showDeleteConfirm = false
    @State private var showHidden = false
    @State private var showFolders = false
    @State private var showFolderPicker = false
    @State private var importingName: String?
    @State private var notice: Notice?

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 12, alignment: .top)]

    var body: some View {
        let visible = library.arranged(settings: settings, playback: playback)
        ZStack {
            Palette.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header(visible: visible)
                    accessNotice
                    if visible.isEmpty {
                        if !library.isLoading { emptyState }
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                            ForEach(visible) { item in
                                card(for: item)
                            }
                        }
                        .padding(.top, 16)
                    }
                    footer
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .refreshable { await library.reload() }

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
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await library.reload() }
            }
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
        .confirmationDialog(deleteTitle, isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                let targets = deleteTargets
                Task { await delete(targets) }
            }
            .accessibilityIdentifier("home.confirmDelete")
            Button("取消", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .sheet(item: $detailItem) { item in
            VideoDetailView(item: item)
        }
        .sheet(isPresented: $showHidden) {
            HiddenVideosView()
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
                unwatched: playback.isUnwatched(item.id),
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
                    unwatched: playback.isUnwatched(item.id)
                )
            }
            .buttonStyle(.plain)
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
                Button("删除", systemImage: "trash", role: .destructive) {
                    askDelete([item])
                }
            }
            // 界面自动测试按画面尺寸找视频（用户看不到）
            .accessibilityIdentifier("video:\(item.pixelWidth)x\(item.pixelHeight)")
        }
    }

    // MARK: - 顶部

    private func header(visible: [VideoItem]) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(picking.isActive ? "选择视频" : "视频")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Palette.text)
                Text(subtitle(visible: visible))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
            if picking.isActive {
                Button(LibraryArrange.toggleAll(selected: picking.ids, visible: visible.map(\.id)).isEmpty ? "全不选" : "全选") {
                    debugLog("all")
                    picking.ids = LibraryArrange.toggleAll(selected: picking.ids, visible: visible.map(\.id))
                }
                .accessibilityIdentifier("home.selectAll")
                Button("完成") {
                    stopSelecting()
                }
                .fontWeight(.semibold)
                .accessibilityIdentifier("home.selectDone")
            } else {
                sortMenu
                moreMenu
            }
        }
        .font(.system(size: 16))
        .foregroundStyle(Palette.orange)
        .padding(.top, 24)
        .padding(.bottom, 2)
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: $settings.sortOrder) {
                ForEach(LibrarySortOrder.allCases, id: \.self) { order in
                    Text(order.title).tag(order)
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down.circle")
                .font(.system(size: 24))
                .frame(width: 34, height: 34)
        }
        .accessibilityLabel("排序")
        .accessibilityIdentifier("home.sortMenu")
    }

    private var moreMenu: some View {
        Menu {
            Button("多选", systemImage: "checkmark.circle") {
                startSelecting(with: nil)
            }
            Menu {
                Picker("实况和短片", selection: $settings.shortClips) {
                    ForEach(ShortClipFilter.allCases, id: \.self) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
            } label: {
                Label("实况和短片：\(settings.shortClips == .off ? "都显示" : "隐藏 \(shortLabel)")", systemImage: "livephoto")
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
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 24))
                .frame(width: 34, height: 34)
        }
        .accessibilityLabel("更多")
        .accessibilityIdentifier("home.moreMenu")
    }

    private var shortLabel: String {
        let seconds = settings.shortClips.rawValue
        return seconds >= 60 ? "\(seconds / 60) 分钟以内" : "\(seconds) 秒以内"
    }

    /// 「不再显示」的视频里，现在还在的有几个
    private var hiddenCount: Int {
        library.items.filter { settings.hiddenIDs.contains($0.id) }.count
    }

    private func subtitle(visible: [VideoItem]) -> String {
        if library.isLoading && library.items.isEmpty { return "正在读取…" }
        if picking.isActive { return "已选 \(picking.ids.count) 个" }
        var parts = ["\(visible.count) 个", "相册 \(library.photoCount) 个", "Nyx 文件夹 \(library.fileCount) 个"]
        if !folders.folders.isEmpty { parts.append("添加的文件夹 \(library.folderCount) 个") }
        var text = parts.joined(separator: " · ")
        var notShown: [String] = []
        let shortCount = library.shortClipCount(settings: settings)
        if shortCount > 0 { notShown.append("\(shortCount) 个短片") }
        if hiddenCount > 0 { notShown.append("\(hiddenCount) 个已隐藏") }
        if !notShown.isEmpty { text += "\n没显示：" + notShown.joined(separator: "、") }
        return text
    }

    @ViewBuilder
    private var accessNotice: some View {
        switch library.photoStatus {
        case .denied, .restricted:
            NoticeCard(
                message: "没有相册权限，所以看不到相册里的视频。",
                actionTitle: "去设置里打开",
                action: { openSettings() }
            )
            .padding(.top, 14)
        case .limited:
            NoticeCard(
                message: "现在只能看到你挑选过的部分相册视频。想看全部，请在设置里把「照片」改成「完全访问」。",
                actionTitle: "去设置",
                action: { openSettings() }
            )
            .padding(.top, 14)
        default:
            EmptyView()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "film.stack")
                .font(.system(size: 40))
                .foregroundStyle(Palette.muted)
            Text(library.items.isEmpty ? "还没有视频" : "视频都被隐藏了")
                .font(.headline)
                .foregroundStyle(Palette.text)
            Text(library.items.isEmpty
                ? "相册里的视频会自动出现。\n也可以把视频放进「文件」App →「我的 iPhone」→「Nyx」，再回来往下拉刷新；\n或者点右上角「…」→「添加文件夹」。"
                : "点右上角「…」，可以找回「不再显示」的视频，或者改「实况和短片」的设置。")
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private var footer: some View {
        Text("Nyx \(AppInfo.version)（编译号 \(AppInfo.build)）")
            .font(.system(size: 11))
            .foregroundStyle(Palette.muted.opacity(0.7))
            .frame(maxWidth: .infinity)
            .padding(.top, 28)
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
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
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
            .background(Palette.surfaceHigh, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
            .background(Palette.surfaceHigh, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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

/// 一条提示（弹框）
private struct Notice {
    var title: String
    var message: String
}

private struct NoticeCard: View {
    let message: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(Palette.text)
            Button(actionTitle, action: action)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private extension View {
    /// 只在界面自动测试（Debug 编译）里存在：报告首页现在是横屏还是竖屏。正式安装包里什么也不加。
    @ViewBuilder
    func homeTestProbe() -> some View {
        #if DEBUG
        background(
            GeometryReader { proxy in
                Color.clear
                    .frame(width: 2, height: 2)
                    .accessibilityElement()
                    .accessibilityLabel(proxy.size.width > proxy.size.height ? "orient=landscape" : "orient=portrait")
                    .accessibilityIdentifier("home.probe")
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
