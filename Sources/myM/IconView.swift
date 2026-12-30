import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers
import ImageIO
import AVFoundation

// MARK: - 보기 방식 (UI-28)

enum PaneViewMode: String {
    case list, icon
}

// MARK: - 아이콘 보기로 여는 폴더

/// 사용자가 아이콘 보기로 바꾼 폴더의 목록. 여기에 있으면 아이콘, 없으면 항상 목록으로 연다.
/// 목록 보기로 되돌리면 지운다. 폴더 안에는 아무것도 쓰지 않는다.
/// 저장 위치: ~/Library/Application Support/myM/icon-folders.json (앱을 시작할 때 한 번만 읽는다)
@MainActor
final class IconFolderStore {
    static let shared = IconFolderStore()
    static let limit = 5000
    /// 목록이 바뀌면 알린다. 같은 폴더를 보고 있는 다른 페인도 함께 바뀐다.
    static let changed = Notification.Name("IconFolderStoreChanged")

    struct Entry: Codable, Sendable {
        var path: String
        /// "볼륨UUID:파일 번호". 번호가 오래 유지되지 않는 볼륨(일부 네트워크 볼륨)에서는 nil이고 경로로만 찾는다.
        var id: String?
        /// 마지막으로 연 날 (yyyy-MM-dd). 상한을 넘으면 오래된 것부터 지운다.
        var lastOpened: String
        /// 이름을 바꿔도 달라지지 않는 열쇠
        var key: String { id ?? "path:" + path }
    }

    nonisolated static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("myM/icon-folders.json")
    }

    private var entries: [String: Entry] = [:]
    /// 경로 → 열쇠. 대부분의 폴더는 여기서 바로 "없음"으로 끝난다.
    private var keyByPath: [String: String] = [:]
    /// 볼륨 UUID → 그 볼륨에 있는 기록 수. 기록이 없는 볼륨에서는 폴더 고유 번호를 묻지 않는다.
    private var countByVolume: [String: Int] = [:]
    /// /Volumes 아래 볼륨의 UUID (빈 문자열 = UUID 없음). 볼륨마다 한 번만 묻고, 연결 상태가 바뀌면 비운다.
    private var volumeUUIDs: [String: String] = [:]
    private var saveScheduled = false
    private let saveQueue = DispatchQueue(label: "io.github.wehong.myM.iconFolders", qos: .utility)

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static var today: String { dayFormatter.string(from: Date()) }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            for entry in saved { insert(entry) }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(self, selector: #selector(volumesChanged(_:)), name: name, object: nil)
        }
    }

    @objc private func volumesChanged(_ note: Notification) {
        volumeUUIDs.removeAll()
    }

    var count: Int { entries.count }

    // MARK: 찾기

    /// 이 폴더를 아이콘 보기로 여는가
    func contains(_ url: URL) -> Bool {
        guard let key = recordKey(for: url), var entry = entries[key] else { return false }
        let path = url.standardizedFileURL.path
        let today = Self.today
        // 이름이 바뀐 폴더는 새 경로로, 마지막으로 연 날은 하루에 한 번만 고친다
        if entry.path != path || entry.lastOpened != today {
            entry.path = path
            entry.lastOpened = today
            insert(entry)
            scheduleSave()
        }
        return true
    }

    /// 이 폴더의 기록을 찾는다. 경로로 먼저 찾고, 고유 번호로 같은 폴더인지 확인한다.
    private func recordKey(for url: URL) -> String? {
        let path = url.standardizedFileURL.path
        if let key = keyByPath[path], let entry = entries[key] {
            guard let recorded = entry.id, let current = Self.fileID(of: url) else { return key }
            if recorded == current { return key }
            // 경로는 같지만 다른 폴더 (원래 폴더의 이름을 바꾸고 같은 이름으로 새로 만든 경우)
            return entries[current] != nil ? current : nil
        }
        guard mayHaveRecords(onVolumeOf: path), let id = Self.fileID(of: url), entries[id] != nil else { return nil }
        return id
    }

    /// 이 경로가 있는 볼륨에 고유 번호가 적힌 기록이 있는가.
    /// /Volumes 밖(시작 디스크)은 묻는 비용이 거의 없으므로 기록이 하나라도 있으면 true.
    private func mayHaveRecords(onVolumeOf path: String) -> Bool {
        guard !countByVolume.isEmpty else { return false }
        let parts = path.split(separator: "/", maxSplits: 2)
        guard parts.count >= 2, parts[0] == "Volumes" else { return true }
        let root = "/Volumes/\(parts[1])"
        let uuid: String
        if let known = volumeUUIDs[root] {
            uuid = known
        } else {
            let values = try? URL(fileURLWithPath: root, isDirectory: true)
                .resourceValues(forKeys: [.volumeUUIDStringKey])
            uuid = values?.volumeUUIDString ?? ""
            volumeUUIDs[root] = uuid
        }
        return countByVolume[uuid] != nil
    }

    // MARK: 바꾸기

    func set(_ url: URL, icon: Bool) {
        if let old = recordKey(for: url) { remove(old) }
        if icon {
            insert(Entry(path: url.standardizedFileURL.path, id: Self.fileID(of: url), lastOpened: Self.today))
            if entries.count > Self.limit {
                // 오래 안 연 것부터 10%를 지운다
                let drop = entries.sorted { $0.value.lastOpened < $1.value.lastOpened }.prefix(Self.limit / 10)
                for (key, _) in drop { remove(key) }
            }
        }
        scheduleSave()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func clear() {
        entries.removeAll()
        keyByPath.removeAll()
        countByVolume.removeAll()
        saveNow()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // 세 사전은 항상 insert / remove로만 함께 바꾼다

    private func insert(_ entry: Entry) {
        let key = entry.key
        remove(key)
        entries[key] = entry
        keyByPath[entry.path] = key
        if let id = entry.id { countByVolume[Self.volume(of: id), default: 0] += 1 }
    }

    private func remove(_ key: String) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        if keyByPath[entry.path] == key { keyByPath[entry.path] = nil }
        if let id = entry.id {
            let volume = Self.volume(of: id)
            let left = (countByVolume[volume] ?? 1) - 1
            countByVolume[volume] = left > 0 ? left : nil
        }
    }

    // MARK: 폴더 고유 번호

    private static func fileID(of url: URL) -> String? {
        let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeSupportsPersistentIDsKey])
        guard let uuid = values?.volumeUUIDString, values?.volumeSupportsPersistentIDs == true else { return nil }
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return "\(uuid):\(info.st_ino)"
    }

    /// "볼륨UUID:파일 번호"에서 볼륨 UUID
    private static func volume(of id: String) -> String {
        String(id.prefix { $0 != ":" })
    }

    // MARK: 저장

    /// 변경이 몰려도 2초에 한 번만 쓴다
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, self.saveScheduled else { return }
            self.save(wait: false)
        }
    }

    /// 바로 쓰고 끝날 때까지 기다린다
    private func saveNow() {
        save(wait: true)
    }

    /// 앱을 끝낼 때: 아직 쓰지 않은 변경이 있으면 쓴다
    func saveIfNeeded() {
        if saveScheduled { saveNow() }
    }

    private func save(wait: Bool) {
        saveScheduled = false
        let snapshot = entries.values.sorted { $0.path < $1.path }
        let write: @Sendable () -> Void = {
            let url = Self.fileURL
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        if wait { saveQueue.sync(execute: write) } else { saveQueue.async(execute: write) }
    }
}

// MARK: - 썸네일과 항목 정보

/// Quick Look 썸네일. 디스크에는 저장하지 않고(macOS가 자체 캐시를 둔다), 스크롤 중 다시 만들지 않도록
/// 메모리에만 잠깐 들고 있는다.
@MainActor
enum IconImages {
    private static let memory: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 600
        return cache
    }()

    /// 썸네일은 세 가지 크기로만 만든다. 크기 슬라이더를 움직일 때마다 새로 만들지 않도록.
    private static func bucket(_ size: CGFloat) -> CGFloat {
        size <= 64 ? 64 : (size <= 128 ? 128 : 256)
    }

    private static func key(_ item: FileItem, size: CGFloat) -> NSString {
        "\(item.url.path)|\(Int(bucket(size)))|\(item.modified?.timeIntervalSince1970 ?? 0)" as NSString
    }

    static func cached(_ item: FileItem, size: CGFloat) -> NSImage? {
        memory.object(forKey: key(item, size: size))
    }

    static func store(_ image: NSImage, for item: FileItem, size: CGFloat) {
        memory.setObject(image, forKey: key(item, size: size))
    }

    static func request(for item: FileItem, size: CGFloat, scale: CGFloat) -> QLThumbnailGenerator.Request {
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: bucket(size), height: bucket(size)),
                                                   scale: scale, representationTypes: .thumbnail)
        // 문서의 썸네일은 흰 종이뿐이라 흰 배경에서 보이지 않는다. 문서 테두리를 그린 모양으로 받는다.
        // 사진과 동영상은 테두리 없이 그대로 보여 준다.
        request.iconMode = !isPicture(item.url)
        return request
    }

    /// 썸네일을 만들 만한 항목인가. 내용이 없는 파일(새 파일 등)은 썸네일이 빈 그림이라 일반 아이콘을 쓴다.
    static func wantsThumbnail(_ item: FileItem) -> Bool {
        !item.isNavigableFolder && item.cloudState != .notDownloaded && item.size != 0
    }

    private static func isPicture(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .audiovisualContent)
    }
}

/// "항목 정보 보기": 폴더 항목 수, 이미지 해상도, 재생 시간, 볼륨 용량. 백그라운드에서 구한다.
enum IconItemInfo {
    static func compute(for item: FileItem, showHidden: Bool) async -> String? {
        let url = item.url
        let values = try? url.resourceValues(forKeys: [.isVolumeKey, .volumeTotalCapacityKey,
                                                       .volumeAvailableCapacityForImportantUsageKey,
                                                       .volumeAvailableCapacityKey, .contentTypeKey])
        if values?.isVolume == true, let total = values?.volumeTotalCapacity {
            let free = values.flatMap(VolumeSpace.free(_:)) ?? 0
            return LF("%@, %@ 사용 가능", Formatters.bytes(Int64(total)), Formatters.bytes(free))
        }
        if item.isNavigableFolder {
            let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            guard let list = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                           options: options) else { return nil }
            return LF("%@개 항목", Formatters.count(list.count))
        }
        guard let type = values?.contentType else { return nil }
        if type.conforms(to: .image),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            return "\(w) × \(h)"
        }
        if type.conforms(to: .audiovisualContent),
           let duration = try? await AVURLAsset(url: url).load(.duration) {
            return Formatters.duration(duration.seconds)
        }
        return nil
    }
}

// MARK: - 아이콘 칸

final class IconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("IconItem")

    let iconView = NSImageView()
    let nameField = NSTextField(wrappingLabelWithString: "")
    let infoField = NSTextField(labelWithString: "")
    let badgeView = NSImageView()
    private let backgroundBox = NSView()
    private var iconSize: NSLayoutConstraint!

    /// 지금 보여 주는 항목 (칸은 재사용되므로 늦게 온 썸네일·정보를 걸러 내는 데 쓴다)
    var fileURL: URL?
    var thumbnailRequest: QLThumbnailGenerator.Request?
    var infoTask: Task<Void, Never>?

    override func loadView() {
        let root = NSView()
        backgroundBox.wantsLayer = true
        backgroundBox.layer?.cornerRadius = 6
        backgroundBox.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        nameField.isSelectable = false   // 이름을 눌러도 글자가 아니라 항목이 선택되도록
        nameField.alignment = .center
        nameField.maximumNumberOfLines = 2
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.cell?.truncatesLastVisibleLine = true
        nameField.translatesAutoresizingMaskIntoConstraints = false
        infoField.alignment = .center
        infoField.textColor = .systemBlue          // Finder의 항목 정보처럼 파란 글씨
        infoField.lineBreakMode = .byTruncatingMiddle
        infoField.translatesAutoresizingMaskIntoConstraints = false
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.contentTintColor = .secondaryLabelColor

        root.addSubview(backgroundBox)
        root.addSubview(iconView)
        root.addSubview(badgeView)
        root.addSubview(nameField)
        root.addSubview(infoField)
        iconSize = iconView.widthAnchor.constraint(equalToConstant: 64)
        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            iconView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            iconSize,
            iconView.heightAnchor.constraint(equalTo: iconView.widthAnchor),
            backgroundBox.topAnchor.constraint(equalTo: iconView.topAnchor, constant: -3),
            backgroundBox.bottomAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 3),
            backgroundBox.leadingAnchor.constraint(equalTo: iconView.leadingAnchor, constant: -3),
            backgroundBox.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 3),
            badgeView.trailingAnchor.constraint(equalTo: iconView.trailingAnchor),
            badgeView.bottomAnchor.constraint(equalTo: iconView.bottomAnchor),
            badgeView.widthAnchor.constraint(equalToConstant: 14),
            badgeView.heightAnchor.constraint(equalToConstant: 14),
            nameField.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            nameField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            nameField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
            infoField.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 1),
            infoField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            infoField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
        ])
        view = root
    }

    func apply(iconSize size: CGFloat, fontSize: CGFloat) {
        iconSize.constant = size
        nameField.font = .systemFont(ofSize: fontSize)
        infoField.font = .systemFont(ofSize: max(9, fontSize - 2))
    }

    override var isSelected: Bool {
        didSet { updateSelection() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateSelection() }
    }

    func updateSelection() {
        let on = isSelected || highlightState == .forSelection
        backgroundBox.layer?.backgroundColor = on ? NSColor.unemphasizedSelectedContentBackgroundColor.cgColor : nil
        if on {
            nameField.drawsBackground = true
            nameField.backgroundColor = .selectedContentBackgroundColor
            nameField.textColor = .alternateSelectedControlTextColor
        } else {
            nameField.drawsBackground = false
            nameField.textColor = .labelColor
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let request = thumbnailRequest {
            QLThumbnailGenerator.shared.cancel(request)
        }
        thumbnailRequest = nil
        infoTask?.cancel()
        infoTask = nil
        fileURL = nil
        infoField.stringValue = ""
        nameField.isEditable = false
        nameField.isSelectable = false
    }
}

// MARK: - 아이콘 보기 뷰

/// 키 입력·포커스·더블클릭·오른쪽 클릭 위치를 페인에 알려 주는 컬렉션 뷰
final class PaneCollectionView: NSCollectionView {
    weak var pane: FilePaneViewController?
    /// 오른쪽 클릭한 칸 (없으면 nil)
    private(set) var clickedIndex: Int?
    private var typeSelectBuffer = ""
    private var typeSelectTime = Date.distantPast

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { pane?.didReceiveFocus() }
        return accepted
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        clickedIndex = indexPathForItem(at: point)?.item
        return super.menu(for: event)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        clickedIndex = nil
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2 {
            let point = convert(event.locationInWindow, from: nil)
            if indexPathForItem(at: point) != nil { pane?.openSelection(nil) }
        }
    }

    override func keyDown(with event: NSEvent) {
        if pane?.handleListKey(event) == true { return }
        // FN-07: 이름 첫 글자로 이동
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if plain, let chars = event.characters, !chars.isEmpty,
           chars.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "_" }) {
            if Date().timeIntervalSince(typeSelectTime) > 1 { typeSelectBuffer = "" }
            typeSelectBuffer += chars
            typeSelectTime = Date()
            pane?.selectItem(startingWith: typeSelectBuffer)
            return
        }
        super.keyDown(with: event)
    }
}
