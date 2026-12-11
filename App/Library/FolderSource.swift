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
    }

    static func scanDocuments() async -> [VideoItem] {
        ensureWelcomeNote()
        let entries = listVideoFiles(in: documentsURL)
        var items: [VideoItem] = []
        items.reserveCapacity(entries.count)
        for entry in entries {
            let info = await VideoFileInfo.load(url: entry.url)
            items.append(VideoItem(
                id: itemID(for: entry.url),
                source: .file(entry.url),
                title: entry.url.deletingPathExtension().lastPathComponent,
                duration: info.duration,
                pixelWidth: info.width,
                pixelHeight: info.height,
                fileSize: entry.size,
                addedDate: entry.added
            ))
        }
        return items
    }

    /// 文件视频的编号：用「相对 Nyx 文件夹（App 的 Documents）的路径」。App 更新后文件夹的完整路径会变，
    /// 用相对路径，观看进度才不会丢。
    static func itemID(for url: URL) -> String {
        let base = documentsURL.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if path.hasPrefix(base + "/") {
            return "file:" + String(path.dropFirst(base.count + 1))
        }
        return "file:" + path
    }

    /// 递归列出文件夹里的视频文件。名字以「.」开头的隐藏文件和文件夹会跳过。
    static func listVideoFiles(in folder: URL) -> [Entry] {
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .contentTypeKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey,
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
                added: values.addedToDirectoryDate ?? values.creationDate ?? .distantPast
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
