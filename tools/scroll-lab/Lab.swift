// 临时：首页列表的小模型。看完一个视频，它的次数变了、换了位置，几种写法的列表会不会自己动。
// 自己开、自己滚、自己开关一个全屏的「播放界面」，量列表动了多少，打印完就退出。
import SwiftUI
import UIKit

struct Item: Identifiable {
    let id: Int
    var count = 0
}

enum Style: String, CaseIterable {
    case item = "按视频认"
    case slot = "按第几格认"
    case box = "按第几格认、里面按视频"
    case outer = "按第几格认、外面又写了视频"
    case token = "换了顺序整个重建"
}

enum Moment: String {
    case closing = "正在关的时候换"
    case covered = "还盖着的时候换"
    case after = "关好以后换"
    case bare = "没开播放界面就换"
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    private(set) var items: [Item] = []
    private(set) var style = Style.item
    private(set) var round = 0

    var sorted: [Item] {
        items.sorted { $0.count != $1.count ? $0.count < $1.count : $0.id < $1.id }
    }

    func reset(_ style: Style) {
        objectWillChange.send()
        self.style = style
        items = (0..<120).map { Item(id: $0) }
        round += 1
    }

    func watch(_ id: Int) {
        objectWillChange.send()
        items[id].count += 1
    }
}

struct Card: View {
    let item: Item

    var body: some View {
        Button {} label: {
            VStack(alignment: .leading, spacing: 0) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(hue: Double(item.id) / 120, saturation: 0.6, brightness: 0.6))
                    .overlay { Text("\(item.id)").font(.largeTitle.bold()) }
                Text("第 \(item.id) 个").font(.system(size: 14.5, weight: .semibold)).lineLimit(1).padding(.top, 10)
                Text(item.count > 0 ? "看过 \(item.count) 次" : "1080p").font(.system(size: 11.5)).padding(.top, 4)
            }
            .frame(height: Layout.card)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("删除") {} }
    }
}

enum Layout {
    static let card: CGFloat = 156
    static let gap: CGFloat = 22
    static let header: CGFloat = 110
    static let top: CGFloat = 18
}

struct Home: View {
    @ObservedObject private var store = Store.shared

    var body: some View {
        let visible = store.sorted
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Nyx").font(.system(size: 46)).frame(height: Layout.header)
                    if store.style == .token {
                        grid(visible).id(visible.map { "\($0.id)" }.joined(separator: ","))
                    } else {
                        grid(visible)
                    }
                    Text("到底了").frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .refreshable {}
        }
        .id(store.round)
        .preferredColorScheme(.dark)
        .task { await Driver.shared.run() }
    }

    private func grid(_ visible: [Item]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 14, alignment: .top)], alignment: .leading, spacing: Layout.gap) {
            switch store.style {
            case .item, .token:
                ForEach(visible) { item in Card(item: item) }
            case .slot:
                ForEach(Array(visible.enumerated()), id: \.offset) { slot in Card(item: slot.element) }
            case .box:
                ForEach(Array(visible.enumerated()), id: \.offset) { slot in
                    ZStack { Card(item: slot.element).id(slot.element.id) }
                }
            case .outer:
                ForEach(Array(visible.enumerated()), id: \.offset) { slot in
                    Card(item: slot.element).id(slot.element.id)
                }
            }
        }
        .padding(.top, Layout.top)
    }
}

/// 假的播放界面：和 Nyx 的一样全屏盖上、藏状态栏，快要消失时通知首页。
final class Cover: UIViewController {
    private let isLandscape: Bool
    var onClosing: () -> Void = {}

    init(isLandscape: Bool) {
        self.isLandscape = isLandscape
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .darkGray
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { isLandscape ? .landscapeRight : .portrait }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { isLandscape ? .landscapeRight : .portrait }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        onClosing()
    }
}

@MainActor
final class Driver {
    static let shared = Driver()
    private var started = false
    private let store = Store.shared

    private var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first
    }

    private func scrollView() -> UIScrollView? {
        var found: UIScrollView?
        func look(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > (found?.contentSize.height ?? 0) { found = scroll }
            view.subviews.forEach(look)
        }
        if let root = window?.rootViewController?.view { look(root) }
        return found
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func run() async {
        guard !started else { return }
        started = true
        // 不受视图重建影响：放到单独的任务里
        Task { await self.runAll() }
    }

    private func runAll() async {
        setvbuf(stdout, nil, _IONBF, 0)
        print("探针 系统 \(UIDevice.current.systemVersion)")
        for style in Style.allCases {
            let moments: [(Moment, Bool)] = style == .item
                ? [(.closing, false), (.closing, true), (.covered, false), (.after, false), (.bare, false)]
                : [(.closing, false), (.closing, true), (.after, false)]
            for (moment, isLandscape) in moments {
                for start in [0, 900] as [CGFloat] {
                    for row in [0, 2] {
                        await one(style, moment, isLandscape: isLandscape, start: start, row: row)
                    }
                }
            }
        }
        print("探针 全部量完")
        exit(0)
    }

    private func one(_ style: Style, _ moment: Moment, isLandscape: Bool, start: CGFloat, row: Int) async {
        store.reset(style)
        await pause(0.5)
        let name = "\(style.rawValue)｜\(moment.rawValue)\(isLandscape ? "（横屏视频）" : "")｜先滚 \(Int(start))｜看屏幕上第 \(row + 1) 排"
        guard let scroll = scrollView(), let root = window?.rootViewController else {
            print("探针 \(name)：找不到列表")
            return
        }
        if start > 0 {
            scroll.setContentOffset(CGPoint(x: 0, y: start), animated: true)
            await pause(0.6)
        }
        let inset = scroll.adjustedContentInset.top
        let above = scroll.contentOffset.y + inset - Layout.header - Layout.top
        let firstRow = max(0, Int((above / (Layout.card + Layout.gap)).rounded(.up)))
        let picked = (firstRow + row) * 2
        let before = scroll.contentOffset.y
        let heightBefore = scroll.contentSize.height

        if moment == .bare {
            store.watch(picked)
        } else {
            let cover = Cover(isLandscape: isLandscape)
            if moment == .closing { cover.onClosing = { [store] in store.watch(picked) } }
            await withCheckedContinuation { done in root.present(cover, animated: true) { done.resume() } }
            await pause(0.2)
            if moment == .covered {
                store.watch(picked)
                await pause(0.2)
            }
            await withCheckedContinuation { done in cover.dismiss(animated: true) { done.resume() } }
            if moment == .after {
                await pause(0.3)
                store.watch(picked)
            }
        }
        await pause(0.8)
        let now = scrollView()
        let after = now?.contentOffset.y ?? -1
        let bottom = (now?.contentSize.height ?? 0) - (now?.bounds.height ?? 0) + (now?.adjustedContentInset.bottom ?? 0)
        print("探针 \(name)：动了 \(Int(after - before))（\(Int(before)) → \(Int(after))，最底下是 \(Int(bottom))，内容高 \(Int(heightBefore)) → \(Int(now?.contentSize.height ?? 0))，看的是第 \(picked) 个）")
    }
}

@main
struct LabApp: App {
    var body: some Scene {
        WindowGroup { Home() }
    }
}
