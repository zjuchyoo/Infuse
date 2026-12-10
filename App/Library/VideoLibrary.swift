import Foundation
import Photos

/// 首页的视频清单：相册里的视频 + Infuse 文件夹里的视频。
@MainActor
final class VideoLibrary: ObservableObject {
    @Published private(set) var items: [VideoItem] = []
    @Published private(set) var photoCount = 0
    @Published private(set) var fileCount = 0
    @Published private(set) var photoStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var isLoading = false

    func reload() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        photoStatus = status

        var photos: [VideoItem] = []
        if status == .authorized || status == .limited {
            photos = await Task.detached(priority: .userInitiated) {
                PhotoSource.fetchVideos()
            }.value
        }
        let files = await FolderSource.scanDocuments()

        photoCount = photos.count
        fileCount = files.count
        items = (photos + files).sorted { $0.addedDate > $1.addedDate }
    }
}

/// 相册：只取「视频」类型。实况照片、GIF 在相册里是照片类型，天然不会混进来；
/// 「已隐藏」相簿里的视频默认也不会返回。
enum PhotoSource {
    static func fetchVideos() -> [VideoItem] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: .video, options: options)

        var items: [VideoItem] = []
        items.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            let primary = resources.first(where: { $0.type == .video }) ?? resources.first
            let fileName = primary?.originalFilename ?? ""
            let stem = (fileName as NSString).deletingPathExtension
            let added = asset.creationDate ?? .distantPast
            items.append(VideoItem(
                id: "photo:" + asset.localIdentifier,
                source: .photo(localIdentifier: asset.localIdentifier),
                title: stem.isEmpty ? dateTitle(added) : stem,
                duration: asset.duration,
                pixelWidth: asset.pixelWidth,
                pixelHeight: asset.pixelHeight,
                fileSize: fileSize(of: primary),
                addedDate: added
            ))
        }
        return items
    }

    /// 相册不直接提供文件大小；这个属性系统一直有，但没写进公开文档，所以先确认它存在再读。
    private static func fileSize(of resource: PHAssetResource?) -> Int64 {
        guard let resource, resource.responds(to: NSSelectorFromString("fileSize")) else { return 0 }
        return (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter
    }()

    private static func dateTitle(_ date: Date) -> String {
        date == .distantPast ? "视频" : dateFormatter.string(from: date)
    }
}
