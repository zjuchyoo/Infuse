import Foundation

enum VideoSource: Hashable, Sendable {
    /// 系统相册里的视频（PHAsset 的 localIdentifier）
    case photo(localIdentifier: String)
    /// Nyx 文件夹或用户添加的文件夹里的视频文件
    case file(URL)
}

/// 视频是从哪里来的（详细信息里显示）。
enum VideoOrigin: Hashable, Sendable {
    case photos
    /// App 自己的「Nyx」文件夹
    case nyxFolder
    /// 1.2：用户在首页「添加文件夹」加进来的文件夹
    case addedFolder(id: UUID, name: String)

    var label: String {
        switch self {
        case .photos: return "相册"
        case .nyxFolder: return "Nyx 文件夹"
        case .addedFolder(_, let name): return "添加的文件夹「\(name)」"
        }
    }
}

struct VideoItem: Identifiable, Hashable, Sendable {
    let id: String
    let source: VideoSource
    let origin: VideoOrigin
    let title: String
    let duration: Double
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSize: Int64
    let addedDate: Date
    /// 文件视频：相对它所在文件夹的路径（例如「电影/片子.mp4」）；相册视频是 nil
    var relativePath: String? = nil

    /// 卡片第二行的小字，例如「1080p · 1.2 GB」
    var metaLine: String {
        [ResolutionLabel.label(width: pixelWidth, height: pixelHeight), SizeFormat.string(bytes: fileSize)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var fileURL: URL? {
        if case .file(let url) = source { return url }
        return nil
    }

    var isPhoto: Bool {
        if case .photo = source { return true }
        return false
    }
}
