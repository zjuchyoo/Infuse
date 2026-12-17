import SwiftUI
import UIKit

/// 1.3.2 长按菜单 →「重选缩略图」：从视频里截 12 张候选画面，点一张就换成封面，并且一直记住。
///
/// - 候选画面在整段的 3%～95% 之间均匀取（`ThumbnailPicker.choiceTimes`），比自动挑的范围宽；截好一张显示一张。
/// - 「换一批」取上一批之间的画面（4 批之后从头再来）。
/// - 关键帧稀疏的片子，挨得近的两个时间点可能截到同一帧，只显示一张。
/// - 选过的视频底下有「恢复自动挑选」。
/// - 1.3.5：每张推荐候选都是那个位置前后（最多半秒）最清楚的一帧，糊图少很多。
/// - 1.3.5：上面可以切到「拖动选帧」：拖时间轴看画面，松手后在前后半秒里自动挑最清楚的一帧给你看大图，满意再点「用这张当封面」。
///   （第三种办法在播放页：暂停后点「设为封面」。）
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
    @State private var mode = Mode.suggest
    @StateObject private var picker = FramePicker()

    private enum Mode: Hashable {
        case suggest
        case drag
    }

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
                        Picker("选封面的办法", selection: $mode) {
                            Text("推荐").tag(Mode.suggest)
                            Text("拖动选帧").tag(Mode.drag)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("thumbPick.mode")
                        .padding(.top, 20)
                        if mode == .drag {
                            dragSection
                        } else {
                            suggestSection
                        }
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
            .onChange(of: mode) { _, newMode in
                guard newMode == .drag, let session else { return }
                picker.start(session: session, at: chosenSeconds ?? session.duration * 0.3)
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
                        .allowsHitTesting(false)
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

    // MARK: - 推荐（1.3.2，1.3.5 起每张是附近最清楚的一帧）

    @ViewBuilder
    private var suggestSection: some View {
        Text("点一张换成封面")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Palette.text)
            .padding(.top, 20)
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
        #if DEBUG
        // 界面自动测试读：附近找最清楚的一帧花了多久（正式安装包里没有）
        Text("stats=\(ThumbnailChoiceStats.shared.summary);cands=\(candidates.count)")
            .font(.system(size: 1))
            .opacity(0.01)
            .accessibilityIdentifier("thumbPick.probe")
        #endif
    }

    // MARK: - 拖动选帧（1.3.5）

    @ViewBuilder
    private var dragSection: some View {
        Text("拖动下面的时间轴找画面，松手后会在前后半秒里自动挑最清楚的一帧")
            .font(.system(size: 13))
            .foregroundStyle(Palette.muted)
            .padding(.top, 16)
        ZStack {
            Rectangle().fill(Palette.surfaceHigh)
            if let image = picker.shownImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "film")
                    .font(.system(size: 28))
                    .foregroundStyle(Palette.muted)
            }
            if picker.isSearching {
                ProgressView()
                    .tint(.white)
                    .padding(12)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .overlay(alignment: .bottomTrailing) {
            Text(TimeFormat.clock(picker.shownSeconds))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.5), in: Capsule())
                .padding(8)
        }
        .accessibilityElement()
        .accessibilityLabel("选中的画面")
        // 界面自动测试读：「挑出来的那帧在第几秒@时间轴停在第几秒」，还在拖或在找时是空的
        .accessibilityValue(picker.result.flatMap { result in
            picker.isDragging || picker.isSearching ? nil : String(format: "%.3f@%.3f", result.seconds, picker.position)
        } ?? "")
        .accessibilityIdentifier("thumbPick.dragPreview")
        .padding(.top, 12)

        Slider(
            value: Binding(get: { picker.position }, set: { picker.move(to: $0) }),
            in: 0...max(session?.duration ?? 1, 0.1),
            onEditingChanged: { editing in
                if editing {
                    picker.dragBegan()
                } else {
                    picker.dragEnded()
                }
            }
        )
        .accessibilityLabel("时间轴")
        .accessibilityIdentifier("thumbPick.timeline")
        .padding(.top, 14)

        HStack(spacing: 8) {
            stepButton("−5秒", by: -5)
            stepButton("−1秒", by: -1)
            Spacer(minLength: 0)
            Text("\(TimeFormat.clock(picker.position)) / \(TimeFormat.clock(session?.duration ?? 0))")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Palette.muted)
            Spacer(minLength: 0)
            stepButton("+1秒", by: 1)
            stepButton("+5秒", by: 5)
        }
        .padding(.top, 6)

        Text(pickCaption)
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.muted)
            .padding(.top, 10)
            .accessibilityIdentifier("thumbPick.dragCaption")

        Button {
            if let result = picker.result {
                pick(image: result.image, seconds: result.seconds)
            }
        } label: {
            Label("用这张当封面", systemImage: "checkmark")
        }
        .buttonStyle(CapsuleButtonStyle())
        .disabled(picker.result == nil || picker.isDragging || picker.isSearching)
        .accessibilityIdentifier("thumbPick.useFrame")
        .padding(.top, 12)
    }

    private func stepButton(_ title: String, by seconds: Double) -> some View {
        Button(title) {
            picker.step(by: seconds)
        }
        .font(.system(size: 13, weight: .semibold))
        .buttonStyle(.bordered)
        .disabled(session == nil)
    }

    private var pickCaption: String {
        if picker.isDragging { return "松手后挑最清楚的一帧…" }
        if picker.isSearching { return "正在前后半秒里找最清楚的一帧…" }
        if let result = picker.result {
            return "这是 \(TimeFormat.clock(result.seconds)) 前后最清楚的一帧，满意就点下面的按钮"
        }
        return "这里截不出画面，换个位置试试"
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
                    // 和首页卡片一样铺满 16:9，看到的就是换上以后的样子。
                    // 竖拍视频铺满时图片上下会超出格子：只是裁掉看不见，超出的部分照样能点（1.3.5 点「拖动选帧」点中右上角那张、
                    // 点候选点中下一排就是这个），所以图片本身不接点按，整张卡只在自己的圆角框里能点（下面的 contentShape）。
                    Image(uiImage: candidate.image)
                        .resizable()
                        .scaledToFill()
                        .allowsHitTesting(false)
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
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
            let frame = await session.suggestion(near: time)
            if Task.isCancelled { return }
            pending -= 1
            guard let frame else { continue }
            if candidates.contains(where: { ThumbnailPicker.isSameFrame($0.seconds, frame.seconds) }) { continue }
            candidates.append(Candidate(seconds: frame.seconds, image: frame.image))
        }
    }

    private func pick(_ candidate: Candidate) {
        pick(image: candidate.image, seconds: candidate.seconds)
    }

    private func pick(image: UIImage, seconds: Double) {
        if choices.choose(image, at: seconds, for: item) {
            dismiss()
        } else {
            saveFailed = true
        }
    }
}

/// 1.3.5「拖动选帧」：手指在时间轴上动时给预览（同一时间只截一张，总是截最新的位置），
/// 松手（或点 ±秒）后在前后半秒里找最清楚的一帧当结果。
@MainActor
final class FramePicker: ObservableObject {
    /// 时间轴上的位置（秒）
    @Published private(set) var position: Double = 0
    @Published private(set) var isDragging = false
    @Published private(set) var isSearching = false
    /// 拖动中的预览
    @Published private(set) var preview: ThumbnailChoiceSession.Frame?
    /// 松手后挑出来的最清楚的一帧
    @Published private(set) var result: ThumbnailChoiceSession.Frame?

    private var session: ThumbnailChoiceSession?
    private var previewTarget: Double?
    private var previewRunning = false
    private var searchTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?

    var shownImage: UIImage? {
        if isDragging || isSearching || result == nil { return preview?.image ?? result?.image }
        return result?.image
    }

    var shownSeconds: Double {
        if !isDragging, !isSearching, let result { return result.seconds }
        return position
    }

    /// 第一次切到「拖动选帧」：从现在的封面（自己选过的）或 30% 处开始。
    func start(session: ThumbnailChoiceSession, at seconds: Double) {
        guard self.session == nil else { return }
        self.session = session
        position = clamp(seconds)
        search()
    }

    func dragBegan() {
        isDragging = true
        settleTask?.cancel()
        searchTask?.cancel()
        isSearching = false
    }

    func move(to seconds: Double) {
        position = clamp(seconds)
        if isDragging {
            requestPreview(position)
        } else {
            // 不是手指拖（比如旁白模式下调节、自动测试）：停 0.35 秒后再找
            settleTask?.cancel()
            settleTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard let self, !Task.isCancelled else { return }
                self.search()
            }
        }
    }

    func dragEnded() {
        isDragging = false
        search()
    }

    func step(by seconds: Double) {
        guard session != nil else { return }
        position = clamp(position + seconds)
        search()
    }

    private func clamp(_ seconds: Double) -> Double {
        guard let duration = session?.duration, duration > 0 else { return 0 }
        return min(max(seconds, 0), max(duration - 0.05, 0))
    }

    /// 同一时间只截一张预览；截完看手指是不是又动了，动了就截最新的位置。
    private func requestPreview(_ seconds: Double) {
        previewTarget = seconds
        guard !previewRunning, let session else { return }
        previewRunning = true
        Task { [weak self] in
            while let self, let target = self.previewTarget {
                self.previewTarget = nil
                let frame = await session.preview(at: target)
                if self.isDragging, let frame {
                    self.preview = frame
                }
            }
            self?.previewRunning = false
        }
    }

    private func search() {
        guard let session else { return }
        settleTask?.cancel()
        searchTask?.cancel()
        isSearching = true
        let target = position
        searchTask = Task { [weak self] in
            let frame = await session.pick(near: target)
            guard let self, !Task.isCancelled else { return }
            self.isSearching = false
            self.result = frame
            if let frame {
                self.preview = frame
            }
        }
    }
}
