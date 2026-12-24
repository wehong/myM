import AppKit

/// 1열: 즐겨찾기와 위치(볼륨). UI-10 ~ UI-13
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    final class Section {
        let title: String
        var entries: [Entry]
        init(title: String, entries: [Entry]) {
            self.title = title
            self.entries = entries
        }
    }

    final class Entry {
        let url: URL
        let name: String
        let icon: NSImage
        let isVolume: Bool
        let isEjectable: Bool
        let detail: String?
        /// 사용자가 추가한 즐겨찾기면 true (삭제·이름 변경 가능)
        let isCustom: Bool
        init(url: URL, name: String, icon: NSImage, isVolume: Bool, isEjectable: Bool, detail: String?,
             isCustom: Bool = false) {
            self.url = url
            self.name = name
            self.icon = icon
            self.isVolume = isVolume
            self.isEjectable = isEjectable
            self.detail = detail
            self.isCustom = isCustom
        }
    }

    var onSelect: ((URL) -> Void)?

    private static let favoriteDragType = NSPasteboard.PasteboardType("io.github.wehong.myM.sidebar-favorite")
    private var favoritesSection: Section? { sections.first { $0.title == "즐겨찾기" } }

    private let outlineView = NSOutlineView()
    private var sections: [Section] = []
    private let headerID = NSUserInterfaceItemIdentifier("SidebarHeader")
    private let entryID = NSUserInterfaceItemIdentifier("SidebarEntry")

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.floatsGroupRows = false
        outlineView.dataSource = self
        outlineView.delegate = self
        // 마우스를 뗄 때 이동한다 (끌기를 시작할 때는 이동하지 않도록 선택 변경 대신 클릭 동작을 쓴다)
        outlineView.target = self
        outlineView.action = #selector(rowClicked(_:))
        // 즐겨찾기 순서 바꾸기
        outlineView.registerForDraggedTypes([Self.favoriteDragType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)
        outlineView.draggingDestinationFeedbackStyle = .gap
        outlineView.backgroundColor = .clear

        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu

        scroll.documentView = outlineView
        view = scroll
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        reloadSections()
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didMountNotification, object: nil)
        nc.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
        nc.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didRenameVolumeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged(_:)),
                                               name: FavoritesStore.changed, object: nil)
    }

    /// 사이드바 즐겨찾기(기본 항목 포함)에 이미 있는 폴더인가
    func isFavorite(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return sections.first(where: { $0.title == "즐겨찾기" })?.entries
            .contains { $0.url.standardizedFileURL.path == path } ?? false
    }

    // UI-12: 볼륨 연결·해제 시 자동 갱신
    @objc private func volumesChanged(_ note: Notification) {
        reloadSections()
    }

    private func reloadSections() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let favoriteURLs: [URL] = [
            home,
            fm.urls(for: .desktopDirectory, in: .userDomainMask).first,
            fm.urls(for: .documentDirectory, in: .userDomainMask).first,
            fm.urls(for: .downloadsDirectory, in: .userDomainMask).first,
            URL(fileURLWithPath: "/Applications", isDirectory: true),
        ].compactMap { $0 }

        var favorites = favoriteURLs
            .filter { fm.fileExists(atPath: $0.path) }
            .map { url in
                Entry(url: url,
                      name: fm.displayName(atPath: url.path),
                      icon: Self.smallIcon(for: url),
                      isVolume: false,
                      isEjectable: false,
                      detail: url.path)
            }

        // iCloud Drive: 다운로드 폴더 다음에 둔다
        if let cloud = ICloudDrive.folderURL {
            let icon = NSImage(systemSymbolName: "icloud", accessibilityDescription: "iCloud Drive") ?? Self.smallIcon(for: cloud)
            let entry = Entry(url: cloud, name: "iCloud Drive", icon: icon,
                              isVolume: false, isEjectable: false, detail: "iCloud Drive")
            let insertAt = min(4, favorites.count)
            favorites.insert(entry, at: insertAt)
        }

        // 사용자가 추가한 즐겨찾기 (없어진 폴더는 흐리게 남겨 두지 않고 건너뛴다)
        for fav in FavoritesStore.items where fm.fileExists(atPath: fav.path) {
            let url = URL(fileURLWithPath: fav.path, isDirectory: true)
            favorites.append(Entry(url: url, name: fav.name, icon: Self.smallIcon(for: url),
                                   isVolume: false, isEjectable: false, detail: fav.path, isCustom: true))
        }

        let keys: [URLResourceKey] = [
            .volumeLocalizedNameKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey,
            .volumeIsLocalKey,
        ]
        let volumeURLs = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        let volumes = volumeURLs.map { url -> Entry in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let name = v?.volumeLocalizedName ?? fm.displayName(atPath: url.path)
            let ejectable = (v?.volumeIsEjectable ?? false) || (v?.volumeIsRemovable ?? false) || !(v?.volumeIsLocal ?? true)
            var detail: String? = nil
            if let free = v?.volumeAvailableCapacityForImportantUsage {
                detail = "남은 공간 \(Formatters.bytes(free))"
            }
            return Entry(url: url, name: name, icon: Self.smallIcon(for: url),
                         isVolume: true, isEjectable: ejectable, detail: detail)
        }

        // 사용자가 끌어서 정한 순서 (기본 항목 포함). 순서에 없는 항목은 원래 자리 순으로 뒤에 붙는다
        let order = FavoriteOrder.paths
        favorites = favorites.enumerated().sorted { a, b in
            let ia = order.firstIndex(of: a.element.url.standardizedFileURL.path) ?? (order.count + a.offset)
            let ib = order.firstIndex(of: b.element.url.standardizedFileURL.path) ?? (order.count + b.offset)
            return ia < ib
        }.map(\.element)

        sections = [
            Section(title: "위치", entries: volumes),
            Section(title: "즐겨찾기", entries: favorites),
        ]
        outlineView.reloadData()
        outlineView.expandItem(nil, expandChildren: true)
    }

    private static func smallIcon(for url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    // MARK: - NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return sections.count }
        if let section = item as? Section { return section.entries.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let section = item as? Section { return section.entries[index] }
        return sections[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is Section
    }

    // MARK: - NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        item is Section
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is Entry
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let section = item as? Section {
            let cell = (outlineView.makeView(withIdentifier: headerID, owner: self) as? NSTableCellView)
                ?? makeHeaderCell()
            cell.textField?.stringValue = section.title
            return cell
        }
        guard let entry = item as? Entry else { return nil }
        let cell = (outlineView.makeView(withIdentifier: entryID, owner: self) as? IconTextCell)
            ?? IconTextCell(identifier: entryID, editable: false)
        cell.imageView?.image = entry.icon
        cell.textField?.stringValue = entry.name
        cell.toolTip = entry.detail
        return cell
    }

    private func makeHeaderCell() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = headerID
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // UI-13: 항목을 고르면 활성 페인이 그 위치로 이동
    @objc private func rowClicked(_ sender: Any?) {
        let row = outlineView.clickedRow
        guard row >= 0, let entry = outlineView.item(atRow: row) as? Entry else { return }
        onSelect?(entry.url)
        outlineView.deselectAll(nil)   // 같은 항목을 다시 눌러도 동작하도록
    }

    // MARK: - 즐겨찾기 끌어서 순서 바꾸기

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let entry = item as? Entry, !entry.isVolume else { return nil }   // 볼륨은 끌 수 없다
        let pbItem = NSPasteboardItem()
        pbItem.setString(entry.url.standardizedFileURL.path, forType: Self.favoriteDragType)
        return pbItem
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard (info.draggingSource as? NSOutlineView) === outlineView,
              info.draggingPasteboard.string(forType: Self.favoriteDragType) != nil,
              let favorites = favoritesSection else { return [] }

        if let section = item as? Section, section === favorites {
            // 즐겨찾기 머리글 위에 놓으면 맨 끝으로
            if index == NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(favorites, dropChildIndex: favorites.entries.count)
            }
            return .move
        }
        if let entry = item as? Entry, let i = favorites.entries.firstIndex(where: { $0 === entry }) {
            // 항목 위에 놓으면 그 항목 앞으로
            outlineView.setDropItem(favorites, dropChildIndex: i)
            return .move
        }
        return []   // 위치(볼륨) 그룹에는 놓을 수 없다
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        guard let path = info.draggingPasteboard.string(forType: Self.favoriteDragType),
              let favorites = favoritesSection else { return false }
        var paths = favorites.entries.map { $0.url.standardizedFileURL.path }
        guard let from = paths.firstIndex(of: path) else { return false }
        var to = index < 0 ? paths.count : min(index, paths.count)
        paths.remove(at: from)
        if from < to { to -= 1 }
        paths.insert(path, at: to)
        FavoriteOrder.paths = paths
        reloadSections()
        return true
    }

    // MARK: - 오른쪽 클릭 메뉴 (볼륨 추출)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow
        guard row >= 0, let entry = outlineView.item(atRow: row) as? Entry else { return }
        let open = NSMenuItem(title: "열기", action: #selector(openClicked(_:)), keyEquivalent: "")
        open.target = self
        open.representedObject = entry.url
        menu.addItem(open)
        if entry.isCustom {
            menu.addItem(.separator())
            let rename = NSMenuItem(title: "이름 변경…", action: #selector(renameFavoriteClicked(_:)), keyEquivalent: "")
            rename.target = self
            rename.representedObject = entry
            menu.addItem(rename)
            let remove = NSMenuItem(title: "즐겨찾기에서 제거", action: #selector(removeFavoriteClicked(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = entry
            menu.addItem(remove)
        }
        if entry.isVolume && entry.isEjectable {
            let eject = NSMenuItem(title: "\"\(entry.name)\" 추출", action: #selector(ejectClicked(_:)), keyEquivalent: "")
            eject.target = self
            eject.representedObject = entry.url
            menu.addItem(eject)
        }
    }

    @objc private func openClicked(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { onSelect?(url) }
    }

    @objc private func renameFavoriteClicked(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? Entry, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "즐겨찾기 이름 변경"
        alert.informativeText = "사이드바에 보이는 이름만 바뀝니다. 폴더 이름은 그대로입니다.\n\(entry.url.path)"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = entry.name
        alert.accessoryView = field
        alert.addButton(withTitle: "변경")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            FavoritesStore.rename(path: entry.url.standardizedFileURL.path, to: name)
        }
    }

    @objc private func removeFavoriteClicked(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? Entry else { return }
        FavoritesStore.remove(path: entry.url.standardizedFileURL.path)
    }

    @objc private func ejectClicked(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "볼륨을 추출할 수 없습니다"
            alert.runModal()
        }
    }
}
