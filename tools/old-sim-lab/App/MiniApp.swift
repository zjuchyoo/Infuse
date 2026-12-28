import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 启动参数选写法：-busy 首页一直在刷新；-later 等长按菜单收好再问；-alert 换成普通提示框；-reopen 先收再开选文件夹
private func has(_ flag: String) -> Bool { ProcessInfo.processInfo.arguments.contains(flag) }

final class Settings: ObservableObject {
    @Published var order = 0
    @Published var short = 1
    @Published var stats = false
    @Published var ticks = 0
}

struct Item: Identifiable { let id: Int }

@main
struct MiniApp: App {
    @StateObject private var settings = Settings()

    init() {
        Spy.note("======== 打开，参数 \(ProcessInfo.processInfo.arguments.dropFirst().joined(separator: " "))")
        Spy.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            Home()
                .environmentObject(settings)
                .preferredColorScheme(.dark)
                .tint(.orange)
        }
    }
}

struct Home: View {
    @EnvironmentObject private var settings: Settings
    @State private var error: String?
    @State private var notice: String?
    @State private var asks = false
    @State private var detail: Item?
    @State private var cover: Item?
    @State private var showHidden = false
    @State private var showFolders = false
    @State private var showPicker = false
    @State private var selecting = false
    @State private var picked = "还没选"
    private let names = ["最新添加的在前", "最早添加的在前", "按名称", "时长（长的在前）", "文件（大的在前）", "最近播放"]

    var body: some View {
        let _ = Spy.note("画首页")
        ZStack {
            LinearGradient(colors: [Color(red: 0.1, green: 0.08, blue: 0.16), .black], startPoint: .top, endPoint: .center).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 20, alignment: .top)], alignment: .leading, spacing: 26) {
                        ForEach(0..<9) { card($0) }
                    }
                    .padding(.top, 18)
                }
                .padding(.horizontal, 28)
            }
            .refreshable { try? await Task.sleep(for: .seconds(1)); settings.ticks += 1 }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack {
                    Spacer()
                    Button(role: .destructive) { ask() } label: { Label("删除", systemImage: "trash") }
                        .accessibilityIdentifier("bar.delete")
                }
                .padding()
                .background(.ultraThinMaterial)
            }
        }
        .task {
            guard has("-busy") else { return }
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(200))
                settings.ticks += 1
            }
        }
        .alert("打不开这个视频", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
        .alert(notice ?? "", isPresented: noticeBinding) {
            Button("好", role: .cancel) {}
        } message: { Text(notice ?? "") }
        .modifier(DeleteQuestion(asks: $asks))
        .sheet(item: $detail) { item in Text("详细信息 \(item.id)") }
        .sheet(item: $cover) { item in Text("重选缩略图 \(item.id)") }
        .sheet(isPresented: $showHidden) { Text("已隐藏的视频页") }
        .sheet(isPresented: $showFolders) { Text("添加的文件夹页") }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            Spy.note("选好了：\(result)")
            switch result {
            case .success(let url):
                let started = url.startAccessingSecurityScopedResource()
                let files = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? ["读不了"]
                let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                picked = "\(url.lastPathComponent)，权限 \(started)，里面 \(files)，书签 \(bookmark?.count ?? 0)"
            case .failure(let error):
                picked = "失败 \(error)"
            }
            Spy.note(picked)
        }
        .onChange(of: asks) { Spy.note("要不要问：\($0)") }
        .onChange(of: showPicker) { Spy.note("要不要选文件夹：\($0)") }
        .background(GeometryReader { _ in Color.clear })
    }

    private var errorBinding: Binding<Bool> { Binding(get: { error != nil }, set: { if !$0 { error = nil } }) }
    private var noticeBinding: Binding<Bool> { Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }) }

    private func ask() {
        Spy.note("点了删除")
        if has("-later") {
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                asks = true
            }
        } else {
            asks = true
        }
    }

    private func pickFolder() {
        Spy.note("点了添加文件夹（现在 showPicker=\(showPicker)）")
        if has("-reopen"), showPicker {
            showPicker = false
            DispatchQueue.main.async { showPicker = true }
        } else {
            showPicker = true
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Text("Mini").font(.custom("BodoniSvtyTwoITCTT-BookIta", size: 46, relativeTo: .largeTitle))
                    .accessibilityIdentifier("home.title")
                Spacer(minLength: 0)
                Button("播放") { FullScreen.show() }.accessibilityIdentifier("play")
                Button("多选") { selecting.toggle() }.accessibilityIdentifier("select")
                moreMenu
            }
            .padding(.top, 18)
            HStack(alignment: .center, spacing: 10) {
                sortMenu
                Spacer(minLength: 0)
                Text(picked).accessibilityIdentifier("picked")
                Text("9 个视频 \(settings.ticks)").font(.system(size: 12.5, weight: .medium).monospacedDigit())
            }
            .padding(.top, 14)
        }
        .font(.system(size: 16))
        .foregroundStyle(.orange)
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: $settings.order) {
                ForEach(0..<6, id: \.self) { Text(names[$0]).tag($0) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 12, weight: .bold))
                Text(names[settings.order]).font(.system(size: 13.5, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Color.gray.opacity(0.3), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.gray, lineWidth: 1))
            .contentShape(Capsule())
        }
        .accessibilityLabel("排序")
        .accessibilityValue(names[settings.order])
        .accessibilityIdentifier("home.sortMenu")
    }

    private var moreMenu: some View {
        Menu {
            Button("多选", systemImage: "checkmark.circle") { selecting = true }
            Menu {
                Picker("实况和短片", selection: $settings.short) {
                    ForEach(0..<4, id: \.self) { Text("隐藏 \($0) 分钟以内的").tag($0) }
                }
            } label: {
                Label("实况和短片：隐藏 \(settings.short) 分钟", systemImage: "livephoto")
            }
            Divider()
            Button("添加文件夹", systemImage: "folder.badge.plus") { pickFolder() }
            Button("已隐藏的视频（0）", systemImage: "eye.slash") { showHidden = true }.disabled(true)
            Divider()
            Toggle(isOn: $settings.stats) { Label("显示滑动数据", systemImage: "speedometer") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .bold))
                .frame(width: 38, height: 38)
                .background(Color.gray.opacity(0.3), in: Circle())
                .overlay(Circle().strokeBorder(Color.gray, lineWidth: 1))
                .contentShape(Circle())
        }
        .accessibilityLabel("更多")
        .accessibilityValue(settings.stats ? "开着" : "关着")
        .accessibilityIdentifier("home.moreMenu")
    }

    /// 像竖拍视频的封面：9:16 的图铺满 16:9 的格子，上下超出一大截，再裁成圆角
    private static let tall: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 360, height: 640)).image { context in
        UIColor.brown.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 360, height: 640))
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 310, width: 360, height: 20))
    }

    private func cover(_ n: Int) -> some View {
        Rectangle()
            .fill(Color(hue: Double(n) / 9, saturation: 0.5, brightness: 0.6))
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if has("-tall") {
                    if has("-nohit") {
                        Image(uiImage: Self.tall).resizable().scaledToFill().allowsHitTesting(false)
                    } else {
                        Image(uiImage: Self.tall).resizable().scaledToFill()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func card(_ n: Int) -> some View {
        Button {
            Spy.note("点了卡片 \(n)")
            picked = "点了 \(n)"
        } label: {
            VStack(alignment: .leading) {
                cover(n)
                Text("视频 \(n)")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Press())
        .contextMenu {
            Button("多选", systemImage: "checkmark.circle") { selecting = true }
            Button("详细信息", systemImage: "info.circle") { picked = "长按了 \(n)" }
            Divider()
            Button("重选缩略图", systemImage: "photo") { cover = Item(id: n) }
            Button("删除", systemImage: "trash", role: .destructive) { ask() }
        }
        .accessibilityIdentifier("card\(n)")
    }
}

struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.965 : 1)
    }
}

/// 删除前问一句：现在的写法（确认菜单），或者普通提示框
struct DeleteQuestion: ViewModifier {
    @Binding var asks: Bool

    func body(content: Content) -> some View {
        if has("-alert") {
            content.alert("删除「视频」？", isPresented: $asks) {
                Button("删除", role: .destructive) { Spy.note("确认删除") }.accessibilityIdentifier("home.confirmDelete")
                Button("取消", role: .cancel) {}
            } message: { Text("文件会直接删掉，不能恢复。") }
        } else {
            content.confirmationDialog("删除「视频」？", isPresented: $asks, titleVisibility: .visible) {
                Button("删除", role: .destructive) { Spy.note("确认删除") }.accessibilityIdentifier("home.confirmDelete")
                Button("取消", role: .cancel) {}
            } message: { Text("文件会直接删掉，不能恢复。") }
        }
    }
}

/// 像 Nyx 的播放界面那样，用 UIKit 全屏盖上去，再收起来
final class FullScreen: UIViewController {
    static func show() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let controller = FullScreen()
        controller.modalPresentationStyle = .fullScreen
        scene?.windows.first?.rootViewController?.present(controller, animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .darkGray
        let button = UIButton(type: .system, primaryAction: UIAction(title: "关掉") { [weak self] _ in self?.dismiss(animated: true) })
        button.accessibilityIdentifier = "player.close"
        button.frame = CGRect(x: 30, y: 60, width: 120, height: 60)
        view.addSubview(button)
    }
}
