import AVFoundation
import Photos

enum PlayerItemLoader {
    enum LoadError: LocalizedError {
        case notFound
        case unavailable

        var errorDescription: String? {
            switch self {
            case .notFound:
                return "在相册里找不到这个视频了，可能已经被删除。"
            case .unavailable:
                return "系统没能取到这个视频。如果它只存在 iCloud 上，请检查网络后再试。"
            }
        }
    }

    static func makePlayerItem(for item: VideoItem) async throws -> AVPlayerItem {
        switch item.source {
        case .file(let url):
            return AVPlayerItem(url: url)

        case .photo(let localIdentifier):
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
                throw LoadError.notFound
            }
            let options = PHVideoRequestOptions()
            // 只存在 iCloud 上的视频：由系统的照片服务下载（和在「照片」App 里点开一样），Infuse 自己不联网。
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .automatic
            return try await withCheckedThrowingContinuation { continuation in
                let once = ResumeOnce()
                PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { playerItem, info in
                    guard once.claim() else { return }
                    if let playerItem {
                        continuation.resume(returning: playerItem)
                    } else if let error = info?[PHImageErrorKey] as? Error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(throwing: LoadError.unavailable)
                    }
                }
            }
        }
    }
}
