import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// App 自己的文件夹：「文件」App →「我的 iPhone / 我的 iPad」→「Nyx」（1.1.3 以前叫 Infuse，文件夹名跟着 App 显示的名字变，里面的东西不变）。
enum FolderSource {
    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    struct Entry: Sendable {
        let url: URL
        let size: Int64
        let added: Date
        let modified: Date
    }

    static func scanDocuments() async -> [VideoItem] {
        ensureWelcomeNote()
        #if DEBUG
        renameVideosIfTesting()
        #endif
        return await scan(folder: documentsURL, origin: .nyxFolder) { itemID(for: $0) }
    }

    #if DEBUG
    private static var didRenameForTesting = false

    /// 界面自动测试：像用户在「文件」App 里那样，给 Nyx 文件夹里的视频改名（开头加「改过名 」，已经加过的去掉）。
    /// 每次打开 App 只改一次。正式安装包里没有这段。
    private static func renameVideosIfTesting() {
        guard !didRenameForTesting, ProcessInfo.processInfo.arguments.contains("-uiTestingRenameVideos") else { return }
        didRenameForTesting = true
        let mark = "改过名 "
        for entry in listVideoFiles(in: documentsURL) {
            let name = entry.url.lastPathComponent
            let newName = name.hasPrefix(mark) ? String(name.dropFirst(mark.count)) : mark + name
            try? FileManager.default.moveItem(at: entry.url, to: entry.url.deletingLastPathComponent().appendingPathComponent(newName))
        }
    }
    #endif

    /// 1.2：扫描用户添加的文件夹。编号是「folder:文件夹编号/相对路径」，文件夹改了名、挪了位置也不变。
    static func scanAddedFolder(id: UUID, name: String, url: URL) async -> [VideoItem] {
        await scan(folder: url, origin: .addedFolder(id: id, name: name)) { file in
            "folder:\(id.uuidString)/" + (relativePath(of: file, in: url) ?? file.lastPathComponent)
        }
    }

    private static func scan(folder: URL, origin: VideoOrigin, id: (URL) -> String) async -> [VideoItem] {
        let entries = listVideoFiles(in: folder)
        var items: [VideoItem] = []
        items.reserveCapacity(entries.count)
        for entry in entries {
            let info = await VideoFileInfo.cached(entry)
            items.append(VideoItem(
                id: id(entry.url),
                source: .file(entry.url),
                origin: origin,
                title: entry.url.deletingPathExtension().lastPathComponent,
                duration: info.duration,
                pixelWidth: info.width,
                pixelHeight: info.height,
                fileSize: entry.size,
                addedDate: entry.added,
                relativePath: relativePath(of: entry.url, in: folder)
            ))
        }
        return items
    }

    /// 文件相对文件夹的路径，例如「电影/片子.mp4」；不在这个文件夹里时是 nil。
    static func relativePath(of file: URL, in folder: URL) -> String? {
        let base = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let path = file.resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count + 1))
    }

    /// 文件视频的编号：用「相对 Nyx 文件夹（App 的 Documents）的路径」。App 更新后文件夹的完整路径会变，
    /// 用相对路径，观看进度才不会丢。
    static func itemID(for url: URL) -> String {
        if let relative = relativePath(of: url, in: documentsURL) {
            return "file:" + relative
        }
        return "file:" + url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// 递归列出文件夹里的视频文件。名字以「.」开头的隐藏文件和文件夹会跳过。
    static func listVideoFiles(in folder: URL) -> [Entry] {
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .contentTypeKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey,
            .contentModificationDateKey,
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        let keySet = Set(keys)
        var entries: [Entry] = []
        while let url = enumerator.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: keySet),
                  values.isRegularFile == true,
                  let type = values.contentType,
                  type.conforms(to: .movie)
            else { continue }
            entries.append(Entry(
                url: url,
                size: Int64(values.fileSize ?? 0),
                added: values.addedToDirectoryDate ?? values.creationDate ?? .distantPast,
                modified: values.contentModificationDate ?? .distantPast
            ))
        }
        return entries
    }

    /// 文件夹里有东西，「文件」App 才会显示 Nyx 文件夹；第一次打开时放一个说明文件。
    /// 只放一次：用户删掉后不会再出现。
    private static func ensureWelcomeNote() {
        let defaults = UserDefaults.standard
        let key = "createdWelcomeNote"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        let url = documentsURL.appendingPathComponent("把视频放到这里.txt")
        let text = """
        把 MP4 等视频文件放进这个「Nyx」文件夹（放在里面的子文件夹也可以），
        回到 Nyx 首页往下拉刷新，就能看到它们。

        这个说明文件可以删掉。
        """
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// 读取视频文件的时长和画面尺寸（已考虑竖拍视频的旋转）。
enum VideoFileInfo {
    struct Info: Sendable {
        var duration: Double = 0
        var width = 0
        var height = 0
    }

    /// 读过的文件记下来（App 开着时有效）：每次回到首页都会刷新列表，不用每个文件都重新读一遍。
    private static let memo = InfoMemo()

    static func cached(_ entry: FolderSource.Entry) async -> Info {
        let key = "\(entry.url.path)|\(entry.size)|\(entry.modified.timeIntervalSince1970)"
        if let info = await memo.get(key) { return info }
        let info = await load(url: entry.url)
        await memo.set(key, info)
        return info
    }

    static func load(url: URL) async -> Info {
        let asset = AVURLAsset(url: url)
        var info = Info()
        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite, seconds > 0 { info.duration = seconds }
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let loaded = try? await track.load(.naturalSize, .preferredTransform) {
            let rect = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
            info.width = Int(abs(rect.width).rounded())
            info.height = Int(abs(rect.height).rounded())
        }
        return info
    }
}

private actor InfoMemo {
    private var values: [String: VideoFileInfo.Info] = [:]

    func get(_ key: String) -> VideoFileInfo.Info? { values[key] }

    func set(_ key: String, _ value: VideoFileInfo.Info) { values[key] = value }
}
