import Foundation
import Photos
import UniformTypeIdentifiers

/// 首页的视频清单：相册里的视频 + Nyx 文件夹里的视频 + 用户添加的文件夹里的视频。
@MainActor
final class VideoLibrary: ObservableObject {
    /// 全部视频（还没过滤、没排序；首页显示什么由 `arranged` 决定）
    @Published private(set) var items: [VideoItem] = []
    @Published private(set) var photoCount = 0
    @Published private(set) var fileCount = 0
    @Published private(set) var folderCount = 0
    @Published private(set) var photoStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var isLoading = false

    private var reloadTask: Task<Void, Never>?
    private var reloadRequested = false

    /// 刷新清单。正在刷新时又有人要刷新（比如刚导入了一个文件），等这一轮完了再刷一轮，保证结果里有新东西。
    func reload() async {
        reloadRequested = true
        if let running = reloadTask {
            await running.value
            return
        }
        let task = Task { @MainActor in
            while reloadRequested {
                reloadRequested = false
                await performReload()
            }
        }
        reloadTask = task
        await task.value
        reloadTask = nil
    }

    private func performReload() async {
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

        var folderItems: [VideoItem] = []
        var seenPaths = Set(files.compactMap { $0.fileURL?.standardizedFileURL.path })
        for (id, url) in AddedFolders.shared.resolvedFolders() {
            let name = AddedFolders.shared.name(of: id)
            for item in await FolderSource.scanAddedFolder(id: id, name: name, url: url) {
                // 两个添加的文件夹有重叠（一个套着另一个）时，同一个文件只列一次
                guard let path = item.fileURL?.standardizedFileURL.path, seenPaths.insert(path).inserted else { continue }
                folderItems.append(item)
            }
        }

        photoCount = photos.count
        fileCount = files.count
        folderCount = folderItems.count
        var all = photos + files + folderItems
        #if DEBUG
        all += TestingLibrary.extraVideos(from: files)
        #endif
        // 1.6：先认出改了名、挪了地方的，再给首页，免得闪一下「未看」
        KnownVideos.shared.follow(all)
        items = all
    }

    /// 首页要显示的视频：去掉「不再显示」的和太短的，按设置排序。
    func arranged(settings: LibrarySettings, playback: PlaybackStore) -> [VideoItem] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = byID.values.map { item in
            LibraryEntry(
                id: item.id,
                title: item.title,
                duration: item.duration,
                size: item.fileSize,
                added: item.addedDate,
                lastPlayed: playback.lastPlayed(for: item.id),
                watchCount: playback.tally(for: item.id).count
            )
        }
        return LibraryArrange
            .arrange(
                entries,
                order: settings.sortOrder,
                shortVideos: settings.shortVideos,
                hidden: settings.hiddenIDs,
                shuffleSeed: settings.shuffleSeed
            )
            .compactMap { byID[$0.id] }
    }

    /// 首页显示几个、因为太短藏起来几个（「不再显示」的两边都不算）。`rule`：换成这个规则会怎样
    func counts(settings: LibrarySettings, rule: ShortVideoRule? = nil) -> (shown: Int, short: Int) {
        let rule = rule ?? settings.shortVideos
        let candidates = items.filter { !settings.hiddenIDs.contains($0.id) }
        let short = candidates.filter { rule.hides(duration: $0.duration) }.count
        return (candidates.count - short, short)
    }

    // MARK: - 删除

    struct DeleteOutcome {
        var deleted = 0
        var failed: [String] = []
    }

    /// 删除视频。文件直接删掉；相册里的交给系统删（系统会再弹框确认，删掉的进「最近删除」）。
    func delete(_ targets: [VideoItem]) async -> DeleteOutcome {
        var outcome = DeleteOutcome()
        var removedIDs: [String] = []

        for item in targets {
            guard let url = item.fileURL else { continue }
            do {
                try await Task.detached { try FileManager.default.removeItem(at: url) }.value
                outcome.deleted += 1
                removedIDs.append(item.id)
            } catch {
                outcome.failed.append(item.title)
            }
        }

        let photoIDs = targets.compactMap { item -> String? in
            if case .photo(let identifier) = item.source { return identifier }
            return nil
        }
        if !photoIDs.isEmpty {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: photoIDs, options: nil)
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(assets)
                }
                outcome.deleted += assets.count
                removedIDs += targets.filter(\.isPhoto).map(\.id)
            } catch {
                // 用户在系统弹框里点了「不允许」：什么也不做，也不算失败
                let nsError = error as NSError
                let cancelled = nsError.domain == PHPhotosErrorDomain && nsError.code == PHPhotosError.userCancelled.rawValue
                if !cancelled {
                    outcome.failed += targets.filter(\.isPhoto).map(\.title)
                }
            }
        }

        if !removedIDs.isEmpty {
            PlaybackStore.shared.forget(removedIDs)
            KnownVideos.shared.forget(removedIDs)
            LibrarySettings.shared.unhide(removedIDs)
            for item in targets where removedIDs.contains(item.id) {
                ThumbnailLoader.shared.forget(item)
            }
            ThumbnailChoices.shared.forget(targets.filter { removedIDs.contains($0.id) })
            await reload()
        }
        return outcome
    }

    // MARK: - 从别的 App 分享进来（1.2）

    enum ImportError: LocalizedError {
        case notVideo
        case copyFailed(String)

        var errorDescription: String? {
            switch self {
            case .notVideo: return "这个文件不是 Nyx 能播放的视频。"
            case .copyFailed(let reason): return "没能把视频存进 Nyx 文件夹：\(reason)"
            }
        }
    }

    /// 别的 App 用「分享」或「用其他应用打开」交给 Nyx 的视频：存进 Nyx 文件夹（已经在 Nyx 能读的地方就不复制），
    /// 刷新清单，返回这个视频，好直接播放。
    func importShared(_ url: URL) async throws -> VideoItem? {
        guard url.isFileURL else { return nil }
        // 用户添加的文件夹里的视频（在「文件」App 里点开的）：原地播放，不复制
        for (_, folder) in AddedFolders.shared.resolvedFolders() where FolderSource.relativePath(of: url, in: folder) != nil {
            await reload()
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            if let item = items.first(where: { $0.fileURL?.resolvingSymlinksInPath().standardizedFileURL.path == path }) {
                return item
            }
        }
        let destination = try await Task.detached(priority: .userInitiated) {
            try SharedImport.place(url)
        }.value
        await reload()
        let path = destination.resolvingSymlinksInPath().standardizedFileURL.path
        return items.first { $0.fileURL?.resolvingSymlinksInPath().standardizedFileURL.path == path }
    }
}

/// 把分享进来的文件放进 Nyx 文件夹（在后台线程做：大文件复制要好几秒）。
enum SharedImport {
    static func place(_ url: URL) throws -> URL {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }

        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType, !type.conforms(to: .movie) {
            throw VideoLibrary.ImportError.notVideo
        }

        let documents = FolderSource.documentsURL
        let fileManager = FileManager.default
        if let relative = FolderSource.relativePath(of: url, in: documents) {
            // 已经在 Nyx 文件夹里（在「文件」App 里点了 Nyx 文件夹里的视频）：原地播放
            guard relative.hasPrefix("Inbox/") else { return url }
            // 老办法「拷贝到 Nyx」会放进 Inbox：挪到 Nyx 文件夹最外层
            let name = uniqueName(for: url.lastPathComponent, in: documents, size: fileSize(url))
            let target = documents.appendingPathComponent(name)
            if fileManager.fileExists(atPath: target.path) {
                try? fileManager.removeItem(at: url)
                return target
            }
            do {
                try fileManager.moveItem(at: url, to: target)
            } catch {
                throw VideoLibrary.ImportError.copyFailed(error.localizedDescription)
            }
            return target
        }

        var coordinatorError: NSError?
        var result: Result<URL, Error> = .failure(VideoLibrary.ImportError.copyFailed("系统没有交出文件"))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readable in
            let name = uniqueName(for: url.lastPathComponent, in: documents, size: fileSize(readable))
            let target = documents.appendingPathComponent(name)
            if fileManager.fileExists(atPath: target.path) {
                // 同名、同样大小：之前分享过同一个视频，不再存一份
                result = .success(target)
                return
            }
            do {
                try fileManager.copyItem(at: readable, to: target)
                result = .success(target)
            } catch {
                result = .failure(VideoLibrary.ImportError.copyFailed(error.localizedDescription))
            }
        }
        if let coordinatorError {
            throw VideoLibrary.ImportError.copyFailed(coordinatorError.localizedDescription)
        }
        return try result.get()
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)
    }

    /// Nyx 文件夹里没有这个名字就用原名；有同名同大小的文件就用那个（同一个视频）；否则换个名字。
    private static func uniqueName(for name: String, in folder: URL, size: Int64) -> String {
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        if existing.contains(name), size >= 0, fileSize(folder.appendingPathComponent(name)) == size {
            return name
        }
        return ImportNaming.uniqueName(for: name, existing: existing)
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
            let taken = asset.creationDate ?? .distantPast
            // 1.6：「添加时间」按存进相册的时间排。以前按拍摄日期，自带老日期的片子刚存进来就沉底了
            var added: Date?
            if #available(iOS 26.0, *) {
                added = asset.addedDate
            }
            items.append(VideoItem(
                id: "photo:" + asset.localIdentifier,
                source: .photo(localIdentifier: asset.localIdentifier),
                origin: .photos,
                title: stem.isEmpty ? dateTitle(taken) : stem,
                duration: asset.duration,
                pixelWidth: asset.pixelWidth,
                pixelHeight: asset.pixelHeight,
                fileSize: fileSize(of: primary),
                addedDate: added ?? taken,
                takenDate: added == nil ? nil : asset.creationDate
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
