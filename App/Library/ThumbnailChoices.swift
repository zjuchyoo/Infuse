import Foundation
import UIKit

/// 1.3.2「重选缩略图」：记住哪些视频的封面是用户自己选的、选的是第几秒。
///
/// 图本身由 `ThumbnailLoader` 存在 Application Support/ChosenThumbnails 里；这里存「第几秒」（UserDefaults），
/// 首页卡片和「重选缩略图」页面都看它：选了或恢复了，卡片马上换图。
/// 编号用 `VideoItem.choiceKey`（视频编号 + 文件大小 + 时长），重启 App、重新扫描都不变；视频换了内容（大小或时长变了）就不认了。
@MainActor
final class ThumbnailChoices: ObservableObject {
    static let shared = ThumbnailChoices()

    /// choiceKey → 选的那张在第几秒
    @Published private(set) var seconds: [String: Double]

    private let defaults = UserDefaults.standard
    private static let key = "home.chosenThumbnails"

    init() {
        #if DEBUG
        // 界面自动测试：从「都没选过」开始（正式安装包里没有这段）
        if ProcessInfo.processInfo.arguments.contains("-uiTestingResetThumbnails") {
            UserDefaults.standard.removeObject(forKey: Self.key)
            let folder = ThumbnailLoader.shared.choiceFolder
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                try? FileManager.default.removeItem(at: file)
            }
        }
        #endif
        seconds = (defaults.dictionary(forKey: Self.key) as? [String: Double]) ?? [:]
    }

    /// 自己选过的话，选的是第几秒；没选过是 nil。
    func chosenSeconds(for item: VideoItem) -> Double? {
        seconds[item.choiceKey]
    }

    /// 用这张当封面，并且一直记住。
    @discardableResult
    func choose(_ image: UIImage, at time: Double, for item: VideoItem) -> Bool {
        guard ThumbnailLoader.shared.saveChoice(image, for: item) else { return false }
        seconds[item.choiceKey] = time
        save()
        return true
    }

    /// 不要自己选的了，回到自动挑的。
    func reset(_ item: VideoItem) {
        ThumbnailLoader.shared.removeChoice(for: item)
        seconds[item.choiceKey] = nil
        save()
    }

    /// 视频改了名、挪了地方：把旧的那张抄过来（1.6）。已经重新选过的不动。
    func copyChoice(from oldKey: String, to item: VideoItem) {
        guard let time = seconds[oldKey], seconds[item.choiceKey] == nil,
              ThumbnailLoader.shared.copyChoice(from: oldKey, to: item)
        else { return }
        seconds[item.choiceKey] = time
        save()
    }

    /// 视频删掉了（图由 `ThumbnailLoader.forget` 删）
    func forget(_ items: [VideoItem]) {
        var changed = false
        for item in items where seconds[item.choiceKey] != nil {
            seconds[item.choiceKey] = nil
            changed = true
        }
        if changed { save() }
    }

    private func save() {
        defaults.set(seconds, forKey: Self.key)
    }
}
