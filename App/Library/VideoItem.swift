import Foundation

enum VideoSource: Hashable, Sendable {
    /// 系统相册里的视频（PHAsset 的 localIdentifier）
    case photo(localIdentifier: String)
    /// Infuse 文件夹（或以后授权的文件夹）里的视频文件
    case file(URL)
}

struct VideoItem: Identifiable, Hashable, Sendable {
    let id: String
    let source: VideoSource
    let title: String
    let duration: Double
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSize: Int64
    let addedDate: Date

    /// 卡片第二行的小字，例如「1080p · 1.2 GB」
    var metaLine: String {
        [ResolutionLabel.label(width: pixelWidth, height: pixelHeight), SizeFormat.string(bytes: fileSize)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
