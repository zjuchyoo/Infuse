import Photos
import SwiftUI

// 1.2 首页弹出的几个页面：详细信息、已隐藏的视频、添加的文件夹；1.6 加了隐藏短视频。

/// 长按菜单 →「详细信息」
struct VideoDetailView: View {
    let item: VideoItem
    @EnvironmentObject private var playback: PlaybackStore
    @Environment(\.dismiss) private var dismiss
    @State private var tech: VideoTechInfo?
    @State private var thumbnail: UIImage?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            // 1.6：竖着的图以前占大半屏，把「看过几次」挤到下面去了，要翻一页才看得到
                            .frame(maxHeight: thumbnail.size.height > thumbnail.size.width ? 260 : nil)
                            .frame(maxWidth: .infinity)
                            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    }
                    row("名称", item.title)
                    row("来源", item.origin.label)
                    if let path = item.relativePath {
                        row("位置", path)
                    }
                }
                watchSection
                Section {
                    row("时长", item.duration > 0 ? TimeFormat.clock(item.duration) : "读不出来")
                    row("画面", resolutionText, id: "detail.resolution")
                    row("大小", SizeFormat.string(bytes: item.fileSize).map { "\($0)（\(item.fileSize.formatted()) 字节）" } ?? "读不出来")
                    if let tech {
                        if tech.onlyInCloud {
                            row("编码", "视频只在 iCloud 上，打开播放后才知道")
                        } else {
                            row("视频编码", tech.videoCodec ?? "—")
                            if let rate = tech.frameRate {
                                row("帧率", String(format: "%.2f 帧/秒", rate).replacingOccurrences(of: ".00 ", with: " "))
                            }
                            if let bitRate = tech.bitRate {
                                row("平均码率", bitRateText(bitRate))
                            }
                            row("音频", tech.audioTracks == 0 ? "没有声音" : "\(tech.audioCodec ?? "—")" + (tech.audioTracks > 1 ? "（\(tech.audioTracks) 条音轨）" : ""))
                        }
                    } else {
                        HStack {
                            Text("编码").foregroundStyle(Palette.muted)
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                Section {
                    if !item.isPhoto {
                        row("放进文件夹的时间", dateText(item.addedDate))
                    } else if let taken = item.takenDate {
                        row("存进相册的时间", dateText(item.addedDate))
                        row("拍摄时间", dateText(taken))
                    } else {
                        row("拍摄 / 存入时间", dateText(item.addedDate))
                    }
                }
            }
            .navigationTitle("详细信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("detail.done")
                }
            }
            .task {
                thumbnail = ThumbnailLoader.shared.cached(for: item)
                tech = await VideoTechInfo.load(for: item)
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.orange)
    }

    /// 1.6：看过几次（数错了自己加减）、一共看了多久、上次什么时候看、看到哪
    private var watchSection: some View {
        let tally = playback.tally(for: item.id)
        return Section {
            HStack(spacing: 12) {
                Text("看过")
                    .foregroundStyle(Palette.muted)
                Spacer(minLength: 8)
                Text("\(tally.count) 次")
                    .monospacedDigit()
                    .foregroundStyle(Palette.text)
                    .accessibilityIdentifier("detail.watchCount")
                Stepper(
                    "看过几次",
                    // 按住加减号会连着跳：每次都读最新的数，不用画这一行时的旧数
                    value: Binding(
                        get: { playback.tally(for: item.id).count },
                        set: { playback.setWatchCount($0, for: item) }
                    ),
                    in: 0...WatchTally.maxCount
                )
                .labelsHidden()
                .accessibilityIdentifier("detail.watchStepper")
            }
            .font(.system(size: 14))
            if tally.seconds >= 1 {
                row("一共看了", TimeFormat.spoken(tally.seconds))
            }
            row("上次播放", playback.lastPlayed(for: item.id).map(dateText) ?? "还没放过")
            if let position = playback.resumePosition(for: item.id) {
                row("看到", "\(TimeFormat.clock(position)) / \(TimeFormat.clock(item.duration))")
            }
        } footer: {
            Text("数错了可以自己加减，减到 0 就变回「未看」。看了多久从 1.6 开始记。")
        }
    }

    private var resolutionText: String {
        guard item.pixelWidth > 0, item.pixelHeight > 0 else { return "读不出来" }
        let label = ResolutionLabel.label(width: item.pixelWidth, height: item.pixelHeight).map { "（\($0)）" } ?? ""
        return "\(item.pixelWidth) × \(item.pixelHeight)\(label)"
    }

    private func row(_ title: String, _ value: String, id: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .foregroundStyle(Palette.muted)
            Spacer(minLength: 8)
            Text(value)
                .foregroundStyle(Palette.text)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.system(size: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id ?? "detail.\(title)")
    }

    private func bitRateText(_ bitsPerSecond: Double) -> String {
        bitsPerSecond >= 1_000_000
            ? String(format: "%.1f Mbps", bitsPerSecond / 1_000_000)
            : String(format: "%.0f kbps", bitsPerSecond / 1_000)
    }

    private func dateText(_ date: Date) -> String {
        guard date != .distantPast else { return "不知道" }
        return Self.formatter.string(from: date)
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter
    }()
}

/// 「…」→「已隐藏的视频」：长按「不再显示」的视频都在这里，可以恢复。
struct HiddenVideosView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var settings: LibrarySettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let hidden = library.items
            .filter { settings.hiddenIDs.contains($0.id) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        NavigationStack {
            List {
                if hidden.isEmpty {
                    Text("没有隐藏的视频了")
                        .foregroundStyle(Palette.muted)
                } else {
                    Section {
                        ForEach(hidden) { item in
                            HStack(spacing: 12) {
                                ThumbnailView(item: item)
                                    .frame(width: 96)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.system(size: 14))
                                        .foregroundStyle(Palette.text)
                                        .lineLimit(2)
                                    Text([item.duration > 0 ? TimeFormat.clock(item.duration) : nil, item.metaLine.isEmpty ? nil : item.metaLine]
                                        .compactMap { $0 }.joined(separator: " · "))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Palette.muted)
                                }
                                Spacer(minLength: 4)
                                Button("恢复") {
                                    withAnimation { settings.unhide([item.id]) }
                                }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("hidden.restore")
                            }
                        }
                    } footer: {
                        Text("恢复后会重新出现在首页。")
                    }
                }
            }
            .navigationTitle("已隐藏的视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("全部恢复") {
                        settings.unhideAll()
                        dismiss()
                    }
                    .disabled(hidden.isEmpty)
                    .accessibilityIdentifier("hidden.restoreAll")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.orange)
    }
}

/// 「…」→「隐藏短视频」（1.6）：不到几分钟的不在首页显示，几分钟自己打字或者点加减号。
struct ShortVideosView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var settings: LibrarySettings
    @Environment(\.dismiss) private var dismiss
    /// 输入框里的字。没在打字时就是现在的分钟数
    @State private var text = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("自动隐藏短视频", isOn: $settings.shortVideos.isOn)
                        .accessibilityIdentifier("short.toggle")
                    if settings.shortVideos.isOn {
                        minutesRow
                    }
                } footer: {
                    Text(footer)
                        .accessibilityIdentifier("short.summary")
                }
            }
            .navigationTitle("隐藏短视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("short.done")
                }
            }
            .onAppear { text = String(settings.shortVideos.minutes) }
            .onDisappear { store() }
            // 点进输入框先清空（原来的数变成灰字），直接打新的；打完离开才存，没打就还是原来的数
            .onChange(of: isTyping) { if $0 { text = "" } else { store() } }
            .onChange(of: text) { text = ShortVideoRule.digits(typed: $0) }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
        .tint(Palette.orange)
    }

    private var minutesRow: some View {
        HStack(spacing: 8) {
            Text("短于")
            Spacer(minLength: 8)
            TextField(String(settings.shortVideos.minutes), text: $text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .focused($isTyping)
                .frame(width: 58, height: 34)
                .background(Palette.surfaceHigh, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityIdentifier("short.minutes")
            Text("分钟")
            Stepper(
                "几分钟",
                value: Binding(
                    get: { rule.minutes },
                    set: { value in
                        settings.shortVideos.setMinutes(value)
                        text = String(settings.shortVideos.minutes)
                    }
                ),
                in: ShortVideoRule.minuteRange
            )
            .labelsHidden()
            .accessibilityIdentifier("short.stepper")
        }
    }

    /// 正在打的数还没存，先按它算给用户看会藏几个
    private var rule: ShortVideoRule {
        var rule = settings.shortVideos
        if isTyping, let minutes = ShortVideoRule.minutes(typed: text) { rule.setMinutes(minutes) }
        return rule
    }

    private func store() {
        if let minutes = ShortVideoRule.minutes(typed: text) { settings.shortVideos.setMinutes(minutes) }
        text = String(settings.shortVideos.minutes)
    }

    private var footer: String {
        let counts = library.counts(settings: settings, rule: rule)
        guard rule.isOn else { return "关着，多短的视频都显示。现在首页有 \(counts.shown) 个。" }
        return "不到 \(rule.minutes) 分钟的有 \(counts.short) 个，藏起来了；首页显示 \(counts.shown) 个。只是不在首页显示，视频都还在。"
    }
}

/// 「…」→「添加的文件夹」：看看加了哪些文件夹，不要的可以移除（只是不在 Nyx 里显示，文件夹和视频都不会被删）。
struct AddedFoldersView: View {
    @EnvironmentObject private var library: VideoLibrary
    @EnvironmentObject private var folders: AddedFolders
    @Environment(\.dismiss) private var dismiss
    let onAdd: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(folders.folders) { folder in
                        HStack {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(Palette.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.name)
                                    .foregroundStyle(Palette.text)
                                Text("\(count(in: folder.id)) 个视频")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Palette.muted)
                            }
                            Spacer()
                            Button("移除", role: .destructive) {
                                folders.remove(folder.id)
                                Task { await library.reload() }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                } footer: {
                    Text("移除只是不在 Nyx 里显示这个文件夹，文件夹和里面的视频都不会被删。")
                }
                Section {
                    Button("添加文件夹", systemImage: "folder.badge.plus", action: onAdd)
                }
            }
            .navigationTitle("添加的文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Palette.orange)
    }

    private func count(in folderID: UUID) -> Int {
        library.items.filter {
            if case .addedFolder(let id, _) = $0.origin { return id == folderID }
            return false
        }.count
    }
}
