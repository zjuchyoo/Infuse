import Photos
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var playback: PlaybackStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var opening: VideoItem?
    @State private var openToken = UUID()
    @State private var showOpening = false
    @State private var errorMessage: String?

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 12, alignment: .top)]

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    accessNotice
                    if library.items.isEmpty {
                        if !library.isLoading { emptyState }
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                            ForEach(library.items) { item in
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
                                // 界面自动测试按画面尺寸找视频（用户看不到）
                                .accessibilityIdentifier("video:\(item.pixelWidth)x\(item.pixelHeight)")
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
        .alert("打不开这个视频", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .homeTestProbe()
    }

    // MARK: - 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("视频")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(Palette.text)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
        }
        .padding(.top, 24)
        .padding(.bottom, 2)
    }

    private var subtitle: String {
        if library.isLoading && library.items.isEmpty { return "正在读取…" }
        return "\(library.items.count) 个 · 相册 \(library.photoCount) 个 · Infuse 文件夹 \(library.fileCount) 个"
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
            Text("还没有视频")
                .font(.headline)
                .foregroundStyle(Palette.text)
            Text("相册里的视频会自动出现。\n也可以把视频放进「文件」App →「我的 iPhone」→「Infuse」，再回来往下拉刷新。")
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private var footer: some View {
        Text("Infuse \(AppInfo.version)（编译号 \(AppInfo.build)）")
            .font(.system(size: 11))
            .foregroundStyle(Palette.muted.opacity(0.7))
            .frame(maxWidth: .infinity)
            .padding(.top, 28)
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
