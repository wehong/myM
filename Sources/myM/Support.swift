import AppKit

// MARK: - 화면 문구 (한국어 / 영어)

/// 화면 문구를 이 Mac의 언어로 바꾼다. 키는 한국어 원문이다.
/// en.lproj/Localizable.strings에 영어, ko.lproj에 원문(한국어)이 있다.
/// 한국어도 영어도 아닌 언어의 Mac에서는 개발 언어(en)인 영어로 나온다.
func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

/// 값이 끼어드는 문구. 형식 문자열의 %@ 자리에 순서대로 넣는다 (영어 문구는 %2$@처럼 순서를 바꿀 수 있다).
func LF(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), arguments: args)
}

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
        static let confirmTransfers = "confirmTransfers"
        static let maxConcurrentTransfers = "maxConcurrentTransfers"
        static let dateStyle = "dateStyle"
        static let rowSize = "rowSize"
        static let autoFolderSize = "autoFolderSize"
        static let recordRecentLocations = "recordRecentLocations"
        static let cacheLimitMB = "cacheLimitMB"
        static let iconSize = "iconSize"
        static let showIconItemInfo = "showIconItemInfo"
        static let deleteMethod = "deleteMethod"
        static let confirmTrash = "confirmTrash"
        static let conflictDefault = "conflictDefault"
        static let sizeStyle = "sizeStyle"
        static let optionalColumns = "optionalColumns"
    }

    static let foldersFirstChanged = Notification.Name("myM.foldersFirstChanged")
    static let showHiddenFilesChanged = Notification.Name("myM.showHiddenFilesChanged")
    /// 날짜 형식·행 높이가 바뀜 → 목록을 다시 그린다
    static let viewSettingsChanged = Notification.Name("myM.viewSettingsChanged")
    /// 아이콘 크기, 항목 정보 보기 (인스펙터는 다시 그릴 필요가 없어 따로 알린다)
    static let iconViewSettingsChanged = Notification.Name("myM.iconViewSettingsChanged")

    /// 삭제 방식이 바뀜 → 툴바 단추의 이름을 바꾼다
    static let deleteMethodChanged = Notification.Name("myM.deleteMethodChanged")
    /// 목록에 보일 추가 열(생성일, 권한)이 바뀜
    static let optionalColumnsChanged = Notification.Name("myM.optionalColumnsChanged")

    static let defaultIconSize: CGFloat = 64

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            Key.showHiddenFiles: false,
            Key.foldersFirst: true,
            Key.startLocation: StartLocation.fixedFolder.rawValue,
            Key.terminalApp: TerminalApp.terminal.rawValue,
            Key.appearanceMode: AppearanceMode.system.rawValue,
            Key.confirmTransfers: false,
            Key.maxConcurrentTransfers: 2,
            Key.dateStyle: DateDisplayStyle.medium.rawValue,
            Key.rowSize: RowSize.medium.rawValue,
            Key.autoFolderSize: true,
            Key.recordRecentLocations: true,
            Key.cacheLimitMB: 50,
            Key.iconSize: Double(defaultIconSize),
            Key.showIconItemInfo: false,
            Key.deleteMethod: DeleteMethod.trash.rawValue,
            Key.confirmTrash: false,
            Key.conflictDefault: ConflictDefault.ask.rawValue,
            Key.sizeStyle: SizeDisplayStyle.decimal.rawValue,
        ])
        Formatters.applyDateStyle()
    }

    /// 3.6: ⌘⌫와 툴바 휴지통 단추가 하는 일 (기본: 휴지통으로 이동)
    static var deleteMethod: DeleteMethod {
        get { DeleteMethod(rawValue: UserDefaults.standard.string(forKey: Key.deleteMethod) ?? "") ?? .trash }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.deleteMethod)
            NotificationCenter.default.post(name: deleteMethodChanged, object: nil)
        }
    }

    /// 3.6: 휴지통으로 옮기기 전에 확인할지 (기본: 끔). 영구 삭제는 이 값과 관계없이 항상 확인한다 (FN-31).
    static var confirmTrash: Bool {
        get { UserDefaults.standard.bool(forKey: Key.confirmTrash) }
        set { UserDefaults.standard.set(newValue, forKey: Key.confirmTrash) }
    }

    /// 3.6: 복사·이동할 곳에 같은 이름이 있을 때 (기본: 매번 묻기)
    static var conflictDefault: ConflictDefault {
        get { ConflictDefault(rawValue: UserDefaults.standard.string(forKey: Key.conflictDefault) ?? "") ?? .ask }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.conflictDefault) }
    }

    /// 3.6: 파일 크기 표기 형식
    static var sizeStyle: SizeDisplayStyle {
        get { SizeDisplayStyle(rawValue: UserDefaults.standard.string(forKey: Key.sizeStyle) ?? "") ?? .decimal }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.sizeStyle)
            NotificationCenter.default.post(name: viewSettingsChanged, object: nil)
        }
    }

    /// UI-22: 추가로 보일 열 (기본: 없음). 두 페인이 같이 쓴다.
    static var optionalColumns: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Key.optionalColumns) ?? []) }
        set {
            UserDefaults.standard.set(newValue.sorted(), forKey: Key.optionalColumns)
            NotificationCenter.default.post(name: optionalColumnsChanged, object: nil)
        }
    }

    /// FN-10: F5/F6 전에 확인 시트를 띄울지 (기본: 끔)
    static var confirmTransfers: Bool {
        get { UserDefaults.standard.bool(forKey: Key.confirmTransfers) }
        set { UserDefaults.standard.set(newValue, forKey: Key.confirmTransfers) }
    }

    /// FN-22: 동시에 실행할 복사·이동 작업 수 (1~4, 기본 2)
    static var maxConcurrentTransfers: Int {
        get { min(4, max(1, UserDefaults.standard.integer(forKey: Key.maxConcurrentTransfers))) }
        set { UserDefaults.standard.set(min(4, max(1, newValue)), forKey: Key.maxConcurrentTransfers) }
    }

    static var dateStyle: DateDisplayStyle {
        get { DateDisplayStyle(rawValue: UserDefaults.standard.string(forKey: Key.dateStyle) ?? "") ?? .medium }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.dateStyle)
            Formatters.applyDateStyle()
            NotificationCenter.default.post(name: viewSettingsChanged, object: nil)
        }
    }

    static var rowSize: RowSize {
        get { RowSize(rawValue: UserDefaults.standard.string(forKey: Key.rowSize) ?? "") ?? .medium }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.rowSize)
            NotificationCenter.default.post(name: viewSettingsChanged, object: nil)
        }
    }

    /// 인스펙터에서 폴더 크기를 자동으로 계산할지 (기본: 켬)
    /// 최근 위치 기록 (기본: 켬). 끄면 목록을 비우고 사이드바의 "최근 위치"를 숨긴다.
    static var recordRecentLocations: Bool {
        get { UserDefaults.standard.bool(forKey: Key.recordRecentLocations) }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.recordRecentLocations)
            if newValue {
                NotificationCenter.default.post(name: RecentLocations.changed, object: nil)
            } else {
                RecentLocations.clear()   // 알림도 여기서 나간다
            }
        }
    }

    /// UI-28: 아이콘 보기의 아이콘 크기 (32~256pt, 기본 64). 두 페인이 같이 쓴다.
    static var iconSize: CGFloat {
        get { min(256, max(32, CGFloat(UserDefaults.standard.double(forKey: Key.iconSize)))) }
        set {
            let value = min(256, max(32, newValue))
            guard value != iconSize else { return }
            UserDefaults.standard.set(Double(value), forKey: Key.iconSize)
            NotificationCenter.default.post(name: iconViewSettingsChanged, object: nil)
        }
    }

    /// UI-28: 아이콘 보기의 "항목 정보 보기" (기본 끔, Finder와 같음)
    static var showIconItemInfo: Bool {
        get { UserDefaults.standard.bool(forKey: Key.showIconItemInfo) }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.showIconItemInfo)
            NotificationCenter.default.post(name: iconViewSettingsChanged, object: nil)
        }
    }

    /// OP-04: 캐시 상한 (MB). 고를 수 있는 값: 10, 50, 100, 500
    static let cacheLimitChoices = [10, 50, 100, 500]
    static var cacheLimitMB: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: Key.cacheLimitMB)
            return cacheLimitChoices.contains(value) ? value : 50
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.cacheLimitMB)
            FolderSizeCache.shared.applyLimit()
        }
    }

    static var autoFolderSize: Bool {
        get { UserDefaults.standard.bool(forKey: Key.autoFolderSize) }
        set { UserDefaults.standard.set(newValue, forKey: Key.autoFolderSize) }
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

// MARK: - 파일 작업 설정 (설정 > 파일 작업)

enum DeleteMethod: String, CaseIterable {
    case trash, permanent

    var title: String {
        switch self {
        case .trash: return L("휴지통으로 이동")
        case .permanent: return L("영구 삭제")
        }
    }
}

enum ConflictDefault: String, CaseIterable {
    case ask, keepBoth, skip, replace

    var title: String {
        switch self {
        case .ask: return L("매번 묻기")
        case .keepBoth: return L("둘 다 유지")
        case .skip: return L("건너뛰기")
        case .replace: return L("파일은 대치, 폴더는 묻기")
        }
    }
}

// MARK: - 보기 설정 (설정 > 보기)

enum SizeDisplayStyle: String, CaseIterable {
    case decimal, binary, exact

    var title: String {
        switch self {
        case .decimal: return L("Finder와 같게 (1KB = 1,000바이트)")
        case .binary: return L("1,024 단위 (1KB = 1,024바이트)")
        case .exact: return L("바이트까지 정확히 (1,234,567바이트)")
        }
    }
}

enum DateDisplayStyle: String, CaseIterable {
    case short, medium, long

    /// "짧게 (26. 12. 25. 오후 3:04)"처럼 이 Mac의 언어·지역 형식으로 보기를 붙인다
    var title: String {
        let name: String
        switch self {
        case .short: name = L("짧게")
        case .medium: name = L("보통")
        case .long: name = L("길게")
        }
        let f = DateFormatter()
        configure(f)
        return "\(name) (\(f.string(from: Date())))"
    }

    /// 목록·인스펙터의 날짜 형식을 정한다.
    /// "짧게"는 연도를 두 자리로 직접 지정한다. 한국어 지역 형식에서는 시스템의 짧은 형식이
    /// 보통 형식과 똑같이 "2026. 12. 25."로 나오기 때문이다 (영어는 12/25/26 그대로).
    func configure(_ f: DateFormatter) {
        switch self {
        case .short:
            f.locale = .current
            f.setLocalizedDateFormatFromTemplate("yyMMdd jmm")
        case .medium:
            f.dateStyle = .medium
            f.timeStyle = .short
        case .long:
            f.dateStyle = .long
            f.timeStyle = .medium
        }
    }
}

/// NF-32: 목록·인스펙터의 글자 크기. 행 높이와 아이콘 크기도 함께 바뀐다.
/// (macOS는 다른 앱에 시스템 "텍스트 크기" 값을 알려 주지 않아 앱 안에서 고른다.
///  사이드바는 시스템 설정 > 화면 모드 > 사이드바 아이콘 크기를 그대로 따른다.)
enum RowSize: String, CaseIterable {
    case small, medium, large, extraLarge

    var title: String {
        switch self {
        case .small: return L("작게")
        case .medium: return L("보통")
        case .large: return L("크게")
        case .extraLarge: return L("아주 크게")
        }
    }

    var rowHeight: CGFloat {
        switch self {
        case .small: return 18
        case .medium: return 20
        case .large: return 24
        case .extraLarge: return 28
        }
    }

    /// 목록 본문 글자
    var fontSize: CGFloat {
        switch self {
        case .small: return 11
        case .medium: return 13
        case .large: return 15
        case .extraLarge: return 17
        }
    }

    /// 인스펙터 맨 위의 파일·폴더 이름 (속성 글자보다 확실히 크게)
    var titleFontSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 17
        case .large: return 19
        case .extraLarge: return 22
        }
    }

    /// 상태 표시줄·경로·인스펙터 속성 같은 작은 글자
    var smallFontSize: CGFloat {
        switch self {
        case .small: return 10
        case .medium: return 11
        case .large: return 13
        case .extraLarge: return 15
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .small: return 14
        case .medium: return 16
        case .large: return 18
        case .extraLarge: return 20
        }
    }
}

// MARK: - 최근 위치 (UI-10)

/// 페인에서 들어갔던 폴더 (최근 것부터 8개)
enum RecentLocations {
    static let changed = Notification.Name("myM.recentLocationsChanged")
    private static let key = "recentLocations"
    static let limit = 8

    static var paths: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set {
            UserDefaults.standard.set(Array(newValue.prefix(limit)), forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    static func add(_ url: URL) {
        guard AppSettings.recordRecentLocations else { return }
        let path = url.standardizedFileURL.path
        guard paths.first != path else { return }
        var list = paths.filter { $0 != path }
        list.insert(path, at: 0)
        paths = list
    }

    static func clear() {
        paths = []
    }
}

// MARK: - 화면 모드

enum AppearanceMode: String, CaseIterable {
    case system   // 시스템 설정 따름
    case light
    case dark

    var title: String {
        switch self {
        case .system: return L("시스템 설정 따름")
        case .light: return L("라이트")
        case .dark: return L("다크")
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
        case .notDownloaded: return L("iCloud에만 있음")
        case .downloading: return L("다운로드 중")
        case .uploading: return L("업로드 중")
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

/// 폴더 안에 항목이 생기거나 지워지거나 이름이 바뀌면 알려 준다. 볼륨이 해제되어 폴더에 접근할 수 없게 된 때도 알린다(.revoke).
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    /// 폴더 안의 변경까지 모두
    static let anyChange: DispatchSource.FileSystemEvent = [.write, .rename, .delete, .link, .revoke]
    /// 폴더 자신이 옮겨지거나 지워지거나 접근할 수 없게 된 때만
    static let goneOnly: DispatchSource.FileSystemEvent = [.rename, .delete, .revoke]

    func watch(_ url: URL, events: DispatchSource.FileSystemEvent = DirectoryWatcher.anyChange) {
        stop()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: events, queue: .main)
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

    /// 설정 > 보기 > 날짜 형식을 목록·인스펙터의 날짜에 적용한다
    static func applyDateStyle() {
        date.dateFormat = nil
        date.dateStyle = .none
        date.timeStyle = .none
        AppSettings.dateStyle.configure(date)
    }

    /// 개수: 12,345 (이 Mac의 지역 형식)
    static func count(_ n: Int) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal)
    }

    /// 재생 시간: 1:05, 1:02:03
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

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

    private static let binaryByteCount: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .binary
        return f
    }()

    /// 용량 (남은 공간, 진행률 등). 설정 > 보기 > 크기 표기의 단위를 따른다.
    static func bytes(_ value: Int64) -> String {
        (AppSettings.sizeStyle == .binary ? binaryByteCount : byteCount).string(fromByteCount: value)
    }

    /// 파일 크기 (목록의 크기 열, 선택한 항목의 합계). "바이트까지 정확히"면 전체 자릿수로 보인다.
    static func fileSize(_ value: Int64) -> String {
        guard AppSettings.sizeStyle == .exact else { return bytes(value) }
        return LF("%@바이트", number.string(from: NSNumber(value: value)) ?? "\(value)")
    }

    static func bytesDetailed(_ value: Int64) -> String {
        let exact = number.string(from: NSNumber(value: value)) ?? "\(value)"
        return LF("%@ (%@바이트)", "\(bytes(value))", "\(exact)")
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

// MARK: - 볼륨 용량

enum VolumeSpace {
    static let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]

    /// 남은 공간. "중요한 용도" 값은 APFS가 아닌 볼륨(exFAT, 네트워크 등)에서 0으로 올 수 있어
    /// 일반 값과 견주어 큰 쪽을 쓴다. 알 수 없으면 nil.
    static func free(_ v: URLResourceValues) -> Int64? {
        [v.volumeAvailableCapacityForImportantUsage, v.volumeAvailableCapacity.map(Int64.init)].compactMap { $0 }.max()
    }

    static func free(at url: URL) -> Int64? {
        var fresh = url
        fresh.removeAllCachedResourceValues()   // URL이 기억해 둔 예전 값을 쓰지 않도록
        return (try? fresh.resourceValues(forKeys: keys)).flatMap(free(_:))
    }
}

// MARK: - 공통 셀

/// 아이콘 + 이름 셀. 디렉토리 페인(편집 가능)과 사이드바(편집 불가)에서 함께 쓴다.
final class IconTextCell: NSTableCellView {
    private let badgeView = NSImageView()
    private var iconWidth: NSLayoutConstraint!
    private var iconHeight: NSLayoutConstraint!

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

        iconWidth = icon.widthAnchor.constraint(equalToConstant: 16)
        iconHeight = icon.heightAnchor.constraint(equalToConstant: 16)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconWidth, iconHeight,
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            badgeView.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeView.widthAnchor.constraint(equalToConstant: 14),
            badgeView.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    /// 설정의 글자 크기에 맞춘다 (디렉토리 페인만. 사이드바는 시스템 크기를 따른다)
    func apply(_ size: RowSize) {
        iconWidth.constant = size.iconSize
        iconHeight.constant = size.iconSize
        textField?.font = .systemFont(ofSize: size.fontSize)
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

    func apply(_ size: RowSize) {
        textField?.font = .monospacedDigitSystemFont(ofSize: size.fontSize, weight: .regular)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

extension URL {
    /// 이 경로가 없어졌으면 남아 있는 가장 가까운 상위 폴더, 아직 있으면 nil (FN-05).
    /// "없음"이 확실할 때만 없어진 것으로 본다. 권한이 없거나 네트워크가 응답하지 않는 것은 없어진 것이 아니다.
    /// 느린 볼륨에서는 오래 걸릴 수 있으므로 되도록 백그라운드에서 부른다.
    var nearestExistingIfMissing: URL? {
        func isMissing(_ url: URL) -> Bool {
            var info = stat()
            guard stat(url.path, &info) != 0 else { return false }
            return errno == ENOENT || errno == ENOTDIR
        }
        var url = standardizedFileURL
        guard isMissing(url) else { return nil }
        while url.path != "/" && isMissing(url) { url = url.deletingLastPathComponent() }
        return url
    }

    /// old 폴더의 이름이 new로 바뀌었을 때 이 경로가 새로 갖는 경로. 그 폴더와 관계없으면 nil.
    func followingRename(from old: String, to new: String) -> URL? {
        let path = standardizedFileURL.path
        if path == old { return URL(fileURLWithPath: new, isDirectory: true) }
        guard path.hasPrefix(old + "/") else { return nil }
        return URL(fileURLWithPath: new + path.dropFirst(old.count), isDirectory: true)
    }

    /// 폴더 자신이거나 그 아래에 있는가 ("/Volumes/A"와 "/Volumes/AB"를 헷갈리지 않도록 "/"까지 본다)
    func isInside(_ folder: URL) -> Bool {
        let path = standardizedFileURL.path, base = folder.standardizedFileURL.path
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// 같은 볼륨에 있는지 비교한다 (드래그 시 이동/복사 기본값 결정용).
    func isOnSameVolume(as other: URL) -> Bool {
        let a = (try? resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let b = (try? other.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        guard let a, let b else { return false }
        return a.isEqual(b)
    }
}
