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
    /// 권한 비트. 권한 열을 켰을 때만 읽는다 (UI-22)
    let mode: Int?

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
        var info = stat()
        self.mode = AppSettings.optionalColumns.contains("permissions") && lstat(url.path, &info) == 0
            ? Int(info.st_mode) : nil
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

// MARK: - 이름 검색 (FN-65에서 MVP로 옮김)

/// 폴더 아래 전체를 훑으며 이름으로 찾는다. 대소문자·한글 자모 분리(NFD)·악센트를 가리지 않고,
/// 띄어 쓴 낱말이 모두 들어 있으면 찾은 것으로 본다. 패키지(.app 등) 안은 들어가지 않는다.
enum NameSearch {
    static let resultLimit = 5000

    static func words(in query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func matches(_ name: String, words: [String]) -> Bool {
        words.allSatisfy { name.localizedStandardContains($0) }
    }

    /// 무엇을 찾을지
    enum Scope {
        /// 숨김 파일 설정에 맞춰 전부
        case all(showHidden: Bool)
        /// 숨김 항목과 숨김 폴더 안의 항목만 (숨김 파일을 켰을 때 이미 찾은 결과에 덧붙이기)
        case hiddenOnly
    }

    /// 찾은 것을 batch 단위로 넘긴다. 끝나면 (찾은 수, 상한에 걸려 멈췄는지)를 돌려준다.
    /// alreadyFound는 이미 찾아 둔 개수로, 상한(resultLimit)을 셀 때 더한다.
    /// isCancelled가 true가 되면 바로 멈춘다. 백그라운드에서 부르는 동기 함수다
    /// (디렉토리 열거는 async 문맥에서 쓸 수 없다).
    static func run(in root: URL, query: String, scope: Scope, alreadyFound: Int = 0,
                    isCancelled: () -> Bool,
                    progress: (_ foldersScanned: Int, _ currentFolder: URL) -> Void = { _, _ in },
                    deliver: ([FileItem]) -> Void) -> (count: Int, truncated: Bool) {
        let words = words(in: query)
        guard !words.isEmpty else { return (0, false) }
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if case .all(showHidden: false) = scope { options.insert(.skipsHiddenFiles) }
        let hiddenOnly: Bool
        if case .hiddenOnly = scope { hiddenOnly = true } else { hiddenOnly = false }
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: FileItem.resourceKeys + [.isHiddenKey], options: options,
            errorHandler: { _, _ in true }   // 읽을 수 없는 폴더는 건너뛴다
        ) else { return (0, false) }

        // hiddenOnly: 숨김 폴더(와 그 아래 폴더)의 경로. 열거는 부모를 먼저 지나가므로 위에서부터 채워진다.
        var hiddenDirs = Set<String>()
        var batch: [FileItem] = []
        var count = alreadyFound
        var lastDelivery = Date()
        var folders = 0
        var lastProgress = Date.distantPast
        while let next = enumerator.nextObject() as? URL {
            if isCancelled() { break }
            // 진행 띠용: 훑은 폴더 수와 지금 보고 있는 폴더 (0.2초에 한 번만 알린다)
            if (try? next.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                folders += 1
                if Date().timeIntervalSince(lastProgress) > 0.2 {
                    progress(folders, next)
                    lastProgress = Date()
                }
            }
            if hiddenOnly {
                let v = try? next.resourceValues(forKeys: [.isHiddenKey, .isDirectoryKey])
                let inHidden = v?.isHidden == true
                    || hiddenDirs.contains(next.deletingLastPathComponent().path)
                if inHidden && v?.isDirectory == true { hiddenDirs.insert(next.path) }
                guard inHidden else { continue }   // 숨김이 아닌 것은 이미 찾아 두었다
            }
            guard matches(next.lastPathComponent, words: words), let item = FileItem(url: next) else { continue }
            batch.append(item)
            count += 1
            if count >= resultLimit {
                deliver(batch)
                return (count, true)
            }
            if batch.count >= 200 || Date().timeIntervalSince(lastDelivery) > 0.3 {
                deliver(batch)
                batch.removeAll()
                lastDelivery = Date()
            }
        }
        if !batch.isEmpty { deliver(batch) }
        return (count, false)
    }

    /// root 아래 경로가 숨김 항목이거나 숨김 폴더 안에 있는지 (root 자신은 보지 않는다).
    /// 숨김 파일을 끌 때 결과에서 걸러 내는 데 쓴다. 같은 폴더를 여러 번 묻지 않도록 cache를 쓴다.
    static func isInHiddenArea(_ url: URL, under root: URL, cache: inout [String: Bool]) -> Bool {
        let rootPath = root.standardizedFileURL.path
        var current = url.standardizedFileURL
        while current.path != rootPath && current.path != "/" && current.path.count > rootPath.count {
            let path = current.path
            let hidden: Bool
            if let known = cache[path] {
                hidden = known
            } else {
                hidden = current.lastPathComponent.hasPrefix(".")
                    || (try? current.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true
                cache[path] = hidden
            }
            if hidden { return true }
            current = current.deletingLastPathComponent()
        }
        return false
    }
}
