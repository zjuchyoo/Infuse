import SwiftUI
import UIKit

/// 1.3.2 长按菜单 →「重选缩略图」：从视频里截 12 张候选画面，点一张就换成封面，并且一直记住。
///
/// - 候选画面在整段的 3%～95% 之间均匀取（`ThumbnailPicker.choiceTimes`），比自动挑的范围宽；截好一张显示一张。
/// - 「换一批」取上一批之间的画面（4 批之后从头再来）。
/// - 关键帧稀疏的片子，挨得近的两个时间点可能截到同一帧，只显示一张。
/// - 选过的视频底下有「恢复自动挑选」。
/// - 相册里只在 iCloud 上的视频本机没有原片，截不了，页面上会说明。
struct ThumbnailChoiceView: View {
    let item: VideoItem
    @ObservedObject private var choices = ThumbnailChoices.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var session: ThumbnailChoiceSession?
    @State private var opened = false
    @State private var batch = 0
    @State private var candidates: [Candidate] = []
    @State private var pending = 0
    @State private var current: UIImage?
    @State private var saveFailed = false

    private struct Candidate: Identifiable {
        let id = UUID()
        let seconds: Double
        let image: UIImage
    }

    private var chosenSeconds: Double? { choices.chosenSeconds(for: item) }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: sizeClass == .regular ? 200 : 150), spacing: 12, alignment: .top)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    currentSection
                    if opened && session == nil {
                        unavailableNote
                    } else {
                        Text("点一张换成封面")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .padding(.top, 24)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                            ForEach(candidates) { candidate in
                                tile(candidate)
                            }
                            ForEach(0..<pending, id: \.self) { _ in
                                placeholderTile
                            }
                        }
                        .padding(.top, 12)
                        if opened && pending == 0 && candidates.isEmpty {
                            Text("这个视频截不出画面。")
                                .font(.system(size: 13))
                                .foregroundStyle(Palette.muted)
                                .padding(.top, 8)
                        }
                        Button {
                            batch += 1
                        } label: {
                            Label("换一批", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(CapsuleButtonStyle())
                        .disabled(session == nil)
                        .accessibilityIdentifier("thumbPick.more")
                        .padding(.top, 18)
                    }
                    if chosenSeconds != nil {
                        Button {
                            choices.reset(item)
                            dismiss()
                        } label: {
                            Label("恢复自动挑选", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(CapsuleButtonStyle())
                        .accessibilityIdentifier("thumbPick.reset")
                        .padding(.top, 12)
                    }
                }
                .padding(.horizontal, sizeClass == .regular ? 24 : 16)
                .padding(.vertical, 16)
            }
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("重选缩略图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("thumbPick.cancel")
                }
            }
            .alert("没存上", isPresented: $saveFailed) {
                Button("好", role: .cancel) {}
            } message: {
                Text("手机空间可能不够了，请再试一次。")
            }
            .task {
                current = ThumbnailLoader.shared.cached(for: item)
            }
            .task(id: batch) {
                await load(batch: batch)
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.orange)
    }

    // MARK: - 现在的封面

    private var currentSection: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Rectangle().fill(Palette.surfaceHigh)
                if let current {
                    Image(uiImage: current)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(Palette.muted)
                }
            }
            .frame(width: 128, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                Text(currentCaption)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .accessibilityIdentifier("thumbPick.currentCaption")
            }
            Spacer(minLength: 0)
        }
    }

    private var currentCaption: String {
        if let chosenSeconds {
            return "现在的封面：你选的（\(TimeFormat.clock(chosenSeconds))）"
        }
        return "现在的封面：自动挑的"
    }

    private var unavailableNote: some View {
        Text(item.isPhoto
            ? "这个视频只在 iCloud 上，手机里没有原片，没法截画面。在「照片」里打开一次让它下载下来，再回来选。"
            : "这个视频读不出来，没法截画面。")
            .font(.system(size: 13.5))
            .foregroundStyle(Palette.muted)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.top, 24)
            .accessibilityIdentifier("thumbPick.unavailable")
    }

    // MARK: - 候选画面

    private func tile(_ candidate: Candidate) -> some View {
        let isCurrent = chosenSeconds.map { ThumbnailPicker.isSameFrame($0, candidate.seconds) } ?? false
        return Button {
            pick(candidate)
        } label: {
            Rectangle()
                .fill(Palette.surfaceHigh)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay {
                    // 和首页卡片一样铺满 16:9，看到的就是换上以后的样子
                    Image(uiImage: candidate.image)
                        .resizable()
                        .scaledToFill()
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(TimeFormat.clock(candidate.seconds))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.5), in: Capsule())
                        .padding(6)
                }
                .overlay(alignment: .topLeading) {
                    if isCurrent {
                        Text("现在用的")
                            .font(.system(size: 9.5, weight: .heavy))
                            .foregroundStyle(Palette.chipText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Palette.warmGradient, in: Capsule())
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isCurrent ? Palette.orange : Palette.hairline, lineWidth: isCurrent ? 2.5 : 1)
                )
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityLabel("用 \(TimeFormat.clock(candidate.seconds)) 的画面当封面")
        // 界面自动测试读这个值，知道这张是第几秒
        .accessibilityValue(String(format: "%.3f", candidate.seconds))
        .accessibilityIdentifier("thumbPick.candidate")
    }

    private var placeholderTile: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Palette.surface)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay { ProgressView().tint(Palette.muted) }
            .accessibilityHidden(true)
    }

    // MARK: - 动作

    private func load(batch: Int) async {
        candidates = []
        if !opened {
            session = await ThumbnailLoader.shared.choiceSession(for: item)
            opened = true
        }
        guard let session else {
            pending = 0
            return
        }
        let times = ThumbnailPicker.choiceTimes(duration: session.duration, batch: batch)
        pending = times.count
        for time in times {
            if Task.isCancelled { return }
            let frame = await session.frame(at: time)
            if Task.isCancelled { return }
            pending -= 1
            guard let frame else { continue }
            if candidates.contains(where: { ThumbnailPicker.isSameFrame($0.seconds, frame.seconds) }) { continue }
            candidates.append(Candidate(seconds: frame.seconds, image: frame.image))
        }
    }

    private func pick(_ candidate: Candidate) {
        if choices.choose(candidate.image, at: candidate.seconds, for: item) {
            dismiss()
        } else {
            saveFailed = true
        }
    }
}
