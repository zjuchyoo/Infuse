import Foundation

/// 1.2：用户在首页「添加文件夹」加进来的文件夹（比如「文件」App 里「我的 iPhone」下的别的文件夹、iCloud 云盘里的文件夹）。
///
/// iOS 只在用户亲手选过文件夹之后才让 App 读它。选完存一份「书签」，下次打开 App 用书签重新拿到读写权限。
/// 书签存在 Application Support/folders.json。
@MainActor
final class AddedFolders: ObservableObject {
    static let shared = AddedFolders()

    struct Folder: Codable, Identifiable, Equatable {
        let id: UUID
        var name: String
        var bookmark: Data
    }

    enum AddError: LocalizedError {
        case insideNyxFolder
        case alreadyAdded(String)
        case noAccess

        var errorDescription: String? {
            switch self {
            case .insideNyxFolder:
                return "这个文件夹就在 Nyx 文件夹里面，里面的视频本来就会显示，不用再添加。"
            case .alreadyAdded(let name):
                return "「\(name)」已经添加过了。"
            case .noAccess:
                return "系统没有给 Nyx 读这个文件夹的权限，请换个文件夹再试。"
            }
        }
    }

    @Published private(set) var folders: [Folder] = []

    /// 已经拿到读权限的文件夹（编号 → 地址）。App 开着的时候一直保持，播放时才读得到文件。
    private var accessing: [UUID: URL] = [:]
    private let fileURL: URL

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("folders.json")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([Folder].self, from: data) {
            folders = saved
        }
    }

    /// 用户在文件夹选择器里选好了文件夹。
    func add(_ url: URL) throws {
        let started = url.startAccessingSecurityScopedResource()
        let documents = FolderSource.documentsURL.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if path == documents || path.hasPrefix(documents + "/") {
            if started { url.stopAccessingSecurityScopedResource() }
            throw AddError.insideNyxFolder
        }
        for (id, existing) in resolvedFolders() where existing.resolvingSymlinksInPath().standardizedFileURL.path == path {
            if started { url.stopAccessingSecurityScopedResource() }
            throw AddError.alreadyAdded(folders.first { $0.id == id }?.name ?? url.lastPathComponent)
        }
        guard let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            if started { url.stopAccessingSecurityScopedResource() }
            throw AddError.noAccess
        }
        let folder = Folder(id: UUID(), name: url.lastPathComponent, bookmark: bookmark)
        folders.append(folder)
        if started { accessing[folder.id] = url }
        persist()
    }

    func remove(_ id: UUID) {
        if let url = accessing.removeValue(forKey: id) {
            url.stopAccessingSecurityScopedResource()
        }
        folders.removeAll { $0.id == id }
        persist()
    }

    /// 每个文件夹现在的地址（顺便拿读权限）。书签过期的会重新存一份；彻底找不到的（文件夹被删了）跳过。
    func resolvedFolders() -> [(UUID, URL)] {
        var result: [(UUID, URL)] = []
        var changed = false
        for index in folders.indices {
            let folder = folders[index]
            if let url = accessing[folder.id] {
                result.append((folder.id, url))
                continue
            }
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
                continue
            }
            if url.startAccessingSecurityScopedResource() {
                accessing[folder.id] = url
            }
            if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                folders[index].bookmark = fresh
                changed = true
            }
            result.append((folder.id, url))
        }
        if changed { persist() }
        return result
    }

    func name(of id: UUID) -> String {
        folders.first { $0.id == id }?.name ?? "文件夹"
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(folders) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
