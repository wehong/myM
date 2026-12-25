import AppKit

// MARK: - 설정값

/// 앱을 시작할 때 두 페인이 열 폴더.
enum StartLocation: String {
    case fixedFolder   // 지정한 폴더 (기본: 홈)
    case lastUsed      // 마지막으로 작업한 폴더
}

enum AppSettings {
    enum Key {
        static let showHiddenFiles = "showHiddenFiles"
        static let foldersFirst = "foldersFirst"
        static let startLocation = "startLocation"
        static let startFolderPath = "startFolderPath"
        static let fdaNoticeSuppressed = "fdaNoticeSuppressed"
        static let terminalApp = "terminalApp"
        static let appearanceMode = "appearanceMode"
    }

    static let foldersFirstChanged = Notification.Name("myM.foldersFirstChanged")
    static let showHiddenFilesChanged = Notification.Name("myM.showHiddenFilesChanged")

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.showHiddenFiles: false,
            Key.foldersFirst: true,
            Key.startLocation: StartLocation.fixedFolder.rawValue,
            Key.terminalApp: TerminalApp.terminal.rawValue,
            Key.appearanceMode: AppearanceMode.system.rawValue,
        ])
    }

    /// 화면 모드. 바꾸면 바로 앱 전체에 적용한다.
    @MainActor
    static var appearanceMode: AppearanceMode {
        get { AppearanceMode(rawValue: UserDefaults.standard.string(forKey: Key.appearanceMode) ?? "") ?? .system }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.appearanceMode)
            applyAppearance()
        }
    }

    /// 저장된 화면 모드를 앱 전체(모든 창)에 적용한다.
    @MainActor
    static func applyAppearance() {
        NSApp.appearance = appearanceMode.appearance
    }

    static var terminalApp: TerminalApp {
        get { TerminalApp(rawValue: UserDefaults.standard.string(forKey: Key.terminalApp) ?? "") ?? .terminal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.terminalApp) }
    }

    /// 숨김 파일 표시. 두 페인에 함께 적용되고 다음 실행 때도 유지된다 (설정 창, ⇧⌘.).
    static var showHiddenFiles: Bool {
        get { UserDefaults.standard.bool(forKey: Key.showHiddenFiles) }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.showHiddenFiles)
            NotificationCenter.default.post(name: showHiddenFilesChanged, object: nil)
        }
    }

    static var startLocation: StartLocation {
        get { StartLocation(rawValue: UserDefaults.standard.string(forKey: Key.startLocation) ?? "") ?? .fixedFolder }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.startLocation) }
    }

    /// 지정한 시작 폴더. 설정되지 않았거나 없어진 폴더면 홈 폴더.
    static var startFolder: URL {
        get {
            let home = FileManager.default.homeDirectoryForCurrentUser
            guard let path = UserDefaults.standard.string(forKey: Key.startFolderPath) else { return home }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return home }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set { UserDefaults.standard.set(newValue.path, forKey: Key.startFolderPath) }
    }

    static var foldersFirst: Bool {
        get { UserDefaults.standard.bool(forKey: Key.foldersFirst) }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.foldersFirst)
            NotificationCenter.default.post(name: foldersFirstChanged, object: nil)
        }
    }
}

// MARK: - 화면 모드

enum AppearanceMode: String, CaseIterable {
    case system   // 시스템 설정 따름
    case light
    case dark

    var title: String {
        switch self {
        case .system: return "시스템 설정 따름"
        case .light: return "라이트"
        case .dark: return "다크"
        }
    }

    /// nil이면 시스템 설정(제어 센터·시스템 설정의 모양)을 따른다.
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - 터미널 앱 (FN-63)

enum TerminalApp: String {
    case terminal   // macOS 기본 터미널
    case iTerm      // iTerm2 (설치된 경우만 선택 가능)

    static let terminalBundleID = "com.apple.Terminal"
    static let iTermBundleID = "com.googlecode.iterm2"

    static var iTermURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: iTermBundleID)
    }

    static var isITermInstalled: Bool { iTermURL != nil }

    /// 설정에서 고른 터미널. iTerm을 골랐지만 지워졌으면 기본 터미널.
    static var selectedURL: URL? {
        if AppSettings.terminalApp == .iTerm, let url = iTermURL { return url }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminalBundleID)
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
    }
}

// MARK: - 사용자 즐겨찾기 (사이드바)

struct CustomFavorite: Codable, Equatable {
    var path: String
    var name: String
}

/// 사용자가 "즐겨찾기에 추가"로 넣은 항목. 기본 항목(홈, 다운로드 등)은 여기에 저장하지 않는다.
enum FavoritesStore {
    static let changed = Notification.Name("myM.favoritesChanged")
    private static let key = "customFavorites"

    static var items: [CustomFavorite] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let list = try? JSONDecoder().decode([CustomFavorite].self, from: data) else { return [] }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: key)
            }
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return items.contains { $0.path == path }
    }

    static func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !contains(url) else { return }
        items.append(CustomFavorite(path: path, name: FileManager.default.displayName(atPath: path)))
    }

    static func remove(path: String) {
        items.removeAll { $0.path == path }
    }

    static func rename(path: String, to name: String) {
        var list = items
        guard let i = list.firstIndex(where: { $0.path == path }) else { return }
        list[i].name = name
        items = list
    }
}

/// 사이드바 즐겨찾기의 표시 순서 (기본 항목과 사용자 항목 모두, 폴더 경로로 기억한다).
enum FavoriteOrder {
    private static let key = "favoriteOrder"

    static var paths: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// MARK: - iCloud Drive

enum ICloudDrive {
    /// 사용자의 iCloud Drive 폴더. iCloud Drive를 쓰지 않으면 nil.
    static var folderURL: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

/// iCloud 항목의 동기화 상태 (최신 상태면 nil).
enum CloudState: Sendable {
    case notDownloaded   // iCloud에만 있음
    case downloading
    case uploading

    var symbolName: String {
        switch self {
        case .notDownloaded: return "icloud.and.arrow.down"
        case .downloading: return "arrow.down.circle"
        case .uploading: return "icloud.and.arrow.up"
        }
    }

    var label: String {
        switch self {
        case .notDownloaded: return "iCloud에만 있음"
        case .downloading: return "다운로드 중"
        case .uploading: return "업로드 중"
        }
    }

    static let resourceKeys: [URLResourceKey] = [
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
        .ubiquitousItemIsDownloadingKey,
        .ubiquitousItemIsUploadingKey,
        .ubiquitousItemIsUploadedKey,
        .isDirectoryKey,
    ]

    /// iCloud 항목이 아니면 isCloud = false
    static func read(_ v: URLResourceValues) -> (isCloud: Bool, state: CloudState?) {
        guard v.isUbiquitousItem == true else { return (false, nil) }
        // 업로드 중이거나, 아직 iCloud에 올라가지 않고 차례를 기다리는 중
        // "업로드됨(isUploaded)" 값은 iCloud 권한이 없는 앱에는 업로드가 끝나도 false로 오는 경우가 있어 쓰지 않는다.
        // macOS가 실제로 업로드하고 있다고 알려 줄 때만 업로드 중으로 본다.
        if v.ubiquitousItemIsUploading == true { return (true, .uploading) }
        if v.ubiquitousItemIsDownloading == true { return (true, .downloading) }
        if let status = v.ubiquitousItemDownloadingStatus, status == .notDownloaded { return (true, .notDownloaded) }
        return (true, nil)
    }
}

// MARK: - 폴더 변경 감지 (FN-04)

/// 폴더 안에 항목이 생기거나 지워지거나 이름이 바뀌면 알려 준다.
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func watch(_ url: URL) {
        stop()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .link], queue: .main)
        let handler = onChange
        src.setEventHandler {
            MainActor.assumeIsolated { handler() }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    deinit {
        source?.cancel()
    }
}

// MARK: - 권한

enum Permissions {
    /// 전체 디스크 접근 권한 여부. 판단할 수 없으면 nil.
    /// 이 권한이 있어야만 열리는 보호 파일·폴더를 차례로 열어 본다.
    static func hasFullDiskAccess() -> Bool? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fm = FileManager.default

        // 1) 사용자 개인정보 보호 데이터베이스: 모든 Mac에 있고, 권한이 있을 때만 읽힌다
        let tcc = home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
        if fm.fileExists(atPath: tcc.path) {
            if let handle = try? FileHandle(forReadingFrom: tcc) {
                try? handle.close()
                return true
            }
            return false
        }

        // 2) 그 밖의 보호 폴더 (하나라도 있으면 그걸로 판단)
        for folder in ["Library/Safari", "Library/Mail", "Library/Messages"] {
            let url = home.appendingPathComponent(folder, isDirectory: true)
            guard fm.fileExists(atPath: url.path) else { continue }
            return (try? fm.contentsOfDirectory(atPath: url.path)) != nil
        }
        return nil
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoPermissionError { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain,
           underlying.code == Int(EPERM) || underlying.code == Int(EACCES) {
            return true
        }
        return false
    }
}

// MARK: - 포맷

enum Formatters {
    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static let byteCount: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static let number: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    static func bytes(_ value: Int64) -> String {
        byteCount.string(fromByteCount: value)
    }

    static func bytesDetailed(_ value: Int64) -> String {
        let exact = number.string(from: NSNumber(value: value)) ?? "\(value)"
        return "\(bytes(value)) (\(exact)바이트)"
    }

    static func dateString(_ date: Date?) -> String {
        guard let date else { return "--" }
        return Formatters.date.string(from: date)
    }

    static func permissions(_ mode: Int) -> String {
        let letters: [Character] = ["r", "w", "x"]
        var result = ""
        for bit in stride(from: 8, through: 0, by: -1) {
            result.append((mode & (1 << bit)) != 0 ? letters[(8 - bit) % 3] : "-")
        }
        return result
    }
}

// MARK: - 공통 셀

/// 아이콘 + 이름 셀. 디렉토리 페인(편집 가능)과 사이드바(편집 불가)에서 함께 쓴다.
final class IconTextCell: NSTableCellView {
    private let badgeView = NSImageView()

    init(identifier: NSUserInterfaceItemIdentifier, editable: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown

        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.isEditable = editable
        label.isSelectable = editable
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.contentTintColor = .secondaryLabelColor
        badgeView.isHidden = true

        addSubview(icon)
        addSubview(label)
        addSubview(badgeView)
        imageView = icon
        textField = label

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            badgeView.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeView.widthAnchor.constraint(equalToConstant: 14),
            badgeView.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    /// 이름 오른쪽의 작은 표시 (iCloud 상태 등). nil이면 숨긴다.
    func setBadge(symbol: String?, toolTip: String?) {
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip) {
            badgeView.image = image
            badgeView.toolTip = toolTip
            badgeView.isHidden = false
        } else {
            badgeView.image = nil
            badgeView.toolTip = nil
            badgeView.isHidden = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// 텍스트만 있는 셀 (수정일, 크기, 종류 열).
final class PlainTextCell: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier, alignment: NSTextAlignment) {
        super.init(frame: .zero)
        self.identifier = identifier
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        label.alignment = alignment
        label.textColor = .secondaryLabelColor
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

extension URL {
    /// 같은 볼륨에 있는지 비교한다 (드래그 시 이동/복사 기본값 결정용).
    func isOnSameVolume(as other: URL) -> Bool {
        let a = (try? resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let b = (try? other.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        guard let a, let b else { return false }
        return a.isEqual(b)
    }
}
