import Foundation

/// 디렉토리 목록의 한 항목.
struct FileItem: Hashable, Sendable {
    let url: URL
    /// 실제 파일 이름 (이름 변경·복사에 쓴다)
    let name: String
    /// 화면에 보이는 이름. 폴더는 로컬라이즈된 이름("Downloads" → "다운로드")
    let displayName: String
    let isDirectory: Bool
    let isPackage: Bool
    let isSymlink: Bool
    let size: Int64?
    let modified: Date?
    let created: Date?
    let kind: String
    /// iCloud Drive 안의 항목인가
    let isCloudItem: Bool
    /// 동기화 상태 (최신이면 nil)
    let cloudState: CloudState?

    static let resourceKeys: [URLResourceKey] = CloudState.resourceKeys + [
        .nameKey,
        .localizedNameKey,
        .isDirectoryKey,
        .isPackageKey,
        .isSymbolicLinkKey,
        .fileSizeKey,
        .contentModificationDateKey,
        .creationDateKey,
        .localizedTypeDescriptionKey,
    ]

    init?(url: URL) {
        guard let v = try? url.resourceValues(forKeys: Set(Self.resourceKeys)) else { return nil }
        self.url = url
        self.name = v.name ?? url.lastPathComponent
        self.isDirectory = v.isDirectory ?? false
        // 파일은 실제 이름을 그대로 보여 준다 (확장자 숨김 설정에 따라 이름이 바뀌지 않도록).
        self.displayName = self.isDirectory ? (v.localizedName ?? self.name) : self.name
        self.isPackage = v.isPackage ?? false
        self.isSymlink = v.isSymbolicLink ?? false
        self.size = (v.isDirectory ?? false) ? nil : v.fileSize.map(Int64.init)
        self.modified = v.contentModificationDate
        self.created = v.creationDate
        self.kind = v.localizedTypeDescription ?? ""
        let cloud = CloudState.read(v)
        self.isCloudItem = cloud.isCloud
        self.cloudState = cloud.state
    }

    /// 페인 안에서 들어갈 수 있는 폴더인가. 패키지(.app 등)는 파일처럼 다룬다 (UI-27).
    var isNavigableFolder: Bool {
        if isDirectory && !isPackage { return true }
        if isSymlink {
            let resolved = url.resolvingSymlinksInPath()
            let v = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
        }
        return false
    }

    /// 정렬에서 폴더로 취급할지 여부.
    var sortsAsFolder: Bool { isDirectory && !isPackage }
}

enum DirectoryLoader {
    static func load(_ directory: URL, showHidden: Bool) throws -> [FileItem] {
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: FileItem.resourceKeys,
            options: options
        )
        return urls.compactMap(FileItem.init(url:))
    }
}
