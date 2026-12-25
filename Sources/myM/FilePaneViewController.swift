import AppKit
import Quartz

// MARK: - 테이블 뷰

/// 키 입력과 포커스를 페인에 알려 주는 테이블 뷰.
final class PaneTableView: NSTableView {
    weak var pane: FilePaneViewController?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { pane?.didReceiveFocus() }
        return accepted
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48:        // Tab: 활성 페인 전환
            pane?.switchToOtherPane()
        case 36, 76:    // Return: 이름 변경 (FN-61)
            pane?.beginRename()
        case 120:       // F2: 이름 변경
            pane?.beginRename()
        case 49 where event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
            pane?.toggleQuickLook()   // Space: Quick Look 전체 창 (FN-51)
        default:
            super.keyDown(with: event)
        }
    }
}

/// 페인 맨 위(툴바 바로 아래)의 가는 막대. 활성 페인일 때만 강조색으로 칠한다 (UI-20).
final class ActiveIndicatorView: NSView {
    var isActive = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // 강조색은 사용자가 시스템 설정에서 고른 색(기본 파란색)을 따른다
        layer?.backgroundColor = (isActive ? NSColor.controlAccentColor : NSColor.clear).cgColor
    }
}

// MARK: - 디렉토리 페인 (2열, 3열)

final class FilePaneViewController: NSViewController,
                                    NSTableViewDataSource, NSTableViewDelegate,
                                    NSMenuDelegate, NSTextFieldDelegate, NSMenuItemValidation {
    private enum Column {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let date = NSUserInterfaceItemIdentifier("date")
        static let size = NSUserInterfaceItemIdentifier("size")
        static let kind = NSUserInterfaceItemIdentifier("kind")
    }

    let side: PaneSide
    weak var host: PaneHost?
    private(set) var currentURL: URL

    let tableView = PaneTableView()
    private let scrollView = NSScrollView()
    private let pathControl = NSPathControl()
    private let statusLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    private var upButton: NSButton!
    private let activeIndicator = ActiveIndicatorView()

    private var items: [FileItem] = []
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    private var showHidden: Bool { AppSettings.showHiddenFiles }
    private var loadGeneration = 0
    private var pendingRenameURL: URL?
    private var watcher: DirectoryWatcher?
    private var watchedURL: URL?
    private var autoRefreshScheduled = false
    private var cloudPollScheduled = false

    init(side: PaneSide, initialURL: URL) {
        self.side = side
        self.currentURL = initialURL
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - 화면 구성

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 500))
        activeIndicator.translatesAutoresizingMaskIntoConstraints = false

        backButton = iconButton("chevron.left", L("뒤로"), #selector(goBack(_:)))
        forwardButton = iconButton("chevron.right", L("앞으로"), #selector(goForward(_:)))
        upButton = iconButton("arrow.up", L("상위 폴더"), #selector(goUp(_:)))

        // UI-21: 경로 표시줄
        pathControl.pathStyle = .standard
        pathControl.controlSize = .small
        pathControl.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pathControl.target = self
        pathControl.action = #selector(pathControlClicked(_:))
        pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [backButton, forwardButton, upButton, pathControl])
        header.orientation = .horizontal
        header.spacing = 4
        header.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)

        configureTable()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        // UI-41: 상태 표시줄
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        let statusBar = NSStackView(views: [statusLabel])
        statusBar.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 5, right: 10)

        let stack = NSStackView(views: [header, scrollView, statusBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.defaultLow, for: .vertical)

        // 권한 없음 등 안내 문구 (OP-08)
        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.isHidden = true

        root.addSubview(activeIndicator)
        root.addSubview(stack)
        root.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            // 툴바 아래(safe area) 맨 위에 3pt 막대
            activeIndicator.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            activeIndicator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            activeIndicator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            activeIndicator.heightAnchor.constraint(equalToConstant: 3),

            stack.topAnchor.constraint(equalTo: activeIndicator.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -40),
        ])
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        view = root
    }

    private func configureTable() {
        tableView.pane = self
        tableView.style = .fullWidth
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.rowHeight = AppSettings.rowSize.rowHeight
        tableView.setAccessibilityLabel(side == .left ? L("왼쪽 페인 파일 목록") : L("오른쪽 페인 파일 목록"))
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked(_:))

        // UI-22: 이름, 크기, 수정일, 종류
        addColumn(Column.name, L("이름"), width: 260, sortKey: "name")
        addColumn(Column.size, L("크기"), width: 80, sortKey: "size")
        addColumn(Column.date, L("수정일"), width: 150, sortKey: "date")
        addColumn(Column.kind, L("종류"), width: 120, sortKey: "kind")
        tableView.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]

        // 오른쪽 클릭 메뉴 (4.8)
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        // FN-11: 드래그 앤 드롭
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        tableView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        tableView.draggingDestinationFeedbackStyle = .regular
    }

    private func addColumn(_ id: NSUserInterfaceItemIdentifier, _ title: String, width: CGFloat, sortKey: String) {
        let column = NSTableColumn(identifier: id)
        column.title = title
        column.width = width
        column.minWidth = 50
        column.sortDescriptorPrototype = NSSortDescriptor(key: sortKey, ascending: true)
        if id == Column.size { column.headerCell.alignment = .right }
        tableView.addTableColumn(column)
    }

    private func iconButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)   // NF-31: VoiceOver
        return button
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(sortSettingChanged(_:)),
                                               name: AppSettings.foldersFirstChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hiddenSettingChanged(_:)),
                                               name: AppSettings.showHiddenFilesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(viewSettingsChanged(_:)),
                                               name: AppSettings.viewSettingsChanged, object: nil)
        reload()   // 앱을 시작할 때는 아무것도 선택하지 않는다
    }

    /// 설정 > 보기의 행 높이·날짜 형식이 바뀌면 다시 그린다
    @objc private func viewSettingsChanged(_ note: Notification) {
        let keep = tableView.selectedRowIndexes
        tableView.rowHeight = AppSettings.rowSize.rowHeight
        tableView.reloadData()
        tableView.selectRowIndexes(keep, byExtendingSelection: false)
    }

    @objc private func hiddenSettingChanged(_ note: Notification) {
        reload(preserveSelection: true)
    }

    // MARK: - 활성 상태

    func setActive(_ active: Bool) {
        _ = view   // 뷰가 아직 없으면 만든다
        activeIndicator.isActive = active
    }

    func didReceiveFocus() {
        host?.paneDidBecomeActive(self)
    }

    func switchToOtherPane() {
        host?.switchActivePane(from: self)
    }

    var selectedURLs: [URL] {
        tableView.selectedRowIndexes.compactMap { $0 < items.count ? items[$0].url : nil }
    }

    /// 오른쪽 클릭이나 더블클릭 대상. 클릭한 행이 선택에 없으면 그 행만.
    private var targetURLs: [URL] {
        let clicked = tableView.clickedRow
        if clicked >= 0 && clicked < items.count && !tableView.selectedRowIndexes.contains(clicked) {
            return [items[clicked].url]
        }
        return selectedURLs
    }

    // MARK: - 탐색 (4.1)

    func navigate(to url: URL, recordHistory: Bool = true, select: URL? = nil) {
        let target = url.standardizedFileURL
        if recordHistory && target != currentURL.standardizedFileURL {
            backStack.append(currentURL)
            forwardStack.removeAll()
        }
        currentURL = target
        UserDefaults.standard.set(target.path, forKey: side.defaultsKey)   // UI-07
        RecentLocations.add(target)                                       // UI-10 최근 위치
        host?.paneDidNavigate(self)
        reload(select: select, selectFirst: select == nil)
    }

    /// 목록을 다시 읽는다. 읽기는 백그라운드에서 한다 (NF-02, NF-06).
    func reload(select: URL? = nil, preserveSelection: Bool = false, selectFirst: Bool = false) {
        loadGeneration += 1
        let generation = loadGeneration
        let directory = currentURL
        let hidden = showHidden
        let keep = preserveSelection ? Set(selectedURLs) : []

        pathControl.url = directory
        updateNavigationButtons()
        watchIfNeeded(directory)

        Task.detached(priority: .userInitiated) { [weak self] in
            let started = Date()
            let result = Result { try DirectoryLoader.load(directory, showHidden: hidden) }
            // NF-02 확인용: 큰 폴더나 느린 읽기는 로그에 남긴다
            let elapsed = Date().timeIntervalSince(started)
            if case .success(let list) = result, list.count >= 1000 || elapsed > 0.5 {
                AppLog.write(LF("폴더 읽기: %@ — %@개, %@ms", "\(directory.path)", "\(list.count)", "\(Int(elapsed * 1000))"))
            }
            await self?.apply(result, generation: generation, select: select, keep: keep, selectFirst: selectFirst)
        }
    }

    private func apply(_ result: Result<[FileItem], Error>, generation: Int,
                       select: URL?, keep: Set<URL>, selectFirst: Bool) {
        guard generation == loadGeneration else { return }   // 더 최근 요청이 있으면 버린다

        switch result {
        case .success(let list):
            items = sorted(list)
            messageLabel.isHidden = true
        case .failure(let error):
            items = []
            messageLabel.isHidden = false
            if Permissions.isPermissionError(error) {
                messageLabel.stringValue = L("접근 권한 없음\n\n이 폴더를 읽을 권한이 없습니다. 보호된 폴더라면 설정 > 권한에서 전체 디스크 접근 권한을 확인하세요.")
            } else {
                messageLabel.stringValue = LF("폴더를 읽을 수 없습니다\n\n%@", "\(error.localizedDescription)")
            }
        }
        tableView.reloadData()

        var rows = IndexSet()
        if let select, let row = items.firstIndex(where: { $0.url.standardizedFileURL == select.standardizedFileURL }) {
            rows.insert(row)
        } else if !keep.isEmpty {
            for (i, item) in items.enumerated() where keep.contains(item.url) { rows.insert(i) }
        } else if selectFirst && !items.isEmpty {
            rows.insert(0)
        }
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        if let first = rows.first { tableView.scrollRowToVisible(first) }
        updateStatus()
        host?.pane(self, selectionChanged: selectedURLs)

        if let pending = pendingRenameURL, rows.count == 1, items[rows.first!].url == pending {
            pendingRenameURL = nil
            beginRename()
        }
        scheduleCloudPollIfNeeded()
    }

    /// 업로드·다운로드 중인 iCloud 항목이 보이는 동안 2초마다 상태를 다시 읽는다.
    /// 동기화가 끝나도 폴더 변경 알림은 오지 않으므로, 이렇게 해야 구름 표시가 사라진다.
    private func scheduleCloudPollIfNeeded() {
        guard !cloudPollScheduled,
              items.contains(where: { $0.cloudState == .uploading || $0.cloudState == .downloading }) else { return }
        cloudPollScheduled = true
        let generation = loadGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            self.cloudPollScheduled = false
            // 그 사이 다른 폴더로 갔거나 이미 새로 읽었으면 그쪽 결과가 다시 판단한다
            guard generation == self.loadGeneration else { return }
            if self.tableView.editedRow >= 0 {
                self.scheduleCloudPollIfNeeded()   // 이름 편집 중이면 다음 차례로 미룬다
                return
            }
            self.reload(preserveSelection: true)
        }
    }

    // FN-04: 보고 있는 폴더가 바뀌면 1초 안에 목록에 반영
    private func watchIfNeeded(_ directory: URL) {
        guard watchedURL != directory else { return }
        watchedURL = directory
        if watcher == nil {
            watcher = DirectoryWatcher { [weak self] in self?.directoryDidChange() }
        }
        watcher?.watch(directory)
    }

    private func directoryDidChange() {
        guard !autoRefreshScheduled else { return }
        autoRefreshScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)   // 짧은 시간에 몰린 변경은 한 번에
            guard let self else { return }
            self.autoRefreshScheduled = false
            // FN-05: 보던 폴더가 없어졌으면 남아 있는 가장 가까운 상위 폴더로
            var url = self.currentURL
            while !FileManager.default.fileExists(atPath: url.path) && url.path != "/" {
                url = url.deletingLastPathComponent()
            }
            if url != self.currentURL {
                self.watchedURL = nil
                self.navigate(to: url, recordHistory: false)
                return
            }
            if self.tableView.editedRow >= 0 { return }   // 이름 편집 중에는 건드리지 않는다
            self.reload(preserveSelection: true)
        }
    }

    private func updateNavigationButtons() {
        backButton?.isEnabled = !backStack.isEmpty
        forwardButton?.isEnabled = !forwardStack.isEmpty
        upButton?.isEnabled = currentURL.path != "/"
    }

    // UI-41
    private func updateStatus() {
        let selection = tableView.selectedRowIndexes
        var parts = [LF("항목 %@개", "\(items.count)")]
        if !selection.isEmpty {
            let bytes = selection.reduce(Int64(0)) { sum, row in
                row < items.count ? sum + (items[row].size ?? 0) : sum
            }
            parts.append(LF("선택 %@개 (%@)", "\(selection.count)", "\(Formatters.bytes(bytes))"))
        }
        if let free = try? currentURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            parts.append(LF("남은 공간 %@", "\(Formatters.bytes(free))"))
        }
        if showHidden { parts.append(L("숨김 파일 표시 중")) }
        statusLabel.stringValue = parts.joined(separator: " · ")
    }

    // MARK: - 정렬 (UI-23)

    private func sorted(_ list: [FileItem]) -> [FileItem] {
        let descriptor = tableView.sortDescriptors.first ?? NSSortDescriptor(key: "name", ascending: true)
        let ascending = descriptor.ascending
        let key = descriptor.key ?? "name"
        let foldersFirst = AppSettings.foldersFirst

        func order<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
            a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
        }

        return list.sorted { a, b in
            if foldersFirst && a.sortsAsFolder != b.sortsAsFolder {
                return a.sortsAsFolder
            }
            let result: ComparisonResult
            switch key {
            case "date": result = order(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case "size": result = order(a.size ?? -1, b.size ?? -1)
            case "kind": result = a.kind.localizedStandardCompare(b.kind)
            default: result = a.displayName.localizedStandardCompare(b.displayName)
            }
            if result == .orderedSame {
                return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
            }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    private func resortKeepingSelection() {
        let keep = Set(selectedURLs)
        items = sorted(items)
        tableView.reloadData()
        let rows = IndexSet(items.indices.filter { keep.contains(items[$0].url) })
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        resortKeepingSelection()
    }

    @objc private func sortSettingChanged(_ note: Notification) {
        resortKeepingSelection()
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, row < items.count else { return nil }
        let item = items[row]

        if column.identifier == Column.name {
            let cell = (tableView.makeView(withIdentifier: Column.name, owner: self) as? IconTextCell)
                ?? IconTextCell(identifier: Column.name, editable: true)
            let icon = NSWorkspace.shared.icon(forFile: item.url.path)
            icon.size = NSSize(width: 16, height: 16)
            cell.imageView?.image = icon
            cell.textField?.stringValue = item.displayName
            cell.textField?.delegate = self
            cell.setBadge(symbol: item.cloudState?.symbolName, toolTip: item.cloudState?.label)
            return cell
        }

        let alignment: NSTextAlignment = column.identifier == Column.size ? .right : .left
        let cell = (tableView.makeView(withIdentifier: column.identifier, owner: self) as? PlainTextCell)
            ?? PlainTextCell(identifier: column.identifier, alignment: alignment)
        switch column.identifier {
        case Column.date: cell.textField?.stringValue = Formatters.dateString(item.modified)
        case Column.size: cell.textField?.stringValue = item.size.map(Formatters.bytes) ?? "--"
        case Column.kind: cell.textField?.stringValue = item.kind
        default: cell.textField?.stringValue = ""
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateStatus()
        host?.pane(self, selectionChanged: selectedURLs)
        reloadQuickLookIfShowing()
    }

    // FN-07: 이름 첫 글자로 이동
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        row < items.count ? items[row].displayName : nil
    }

    // MARK: - 열기 (FN-40)

    @objc private func tableDoubleClicked(_ sender: Any?) {
        guard tableView.clickedRow >= 0 else { return }
        openSelection(sender)
    }

    @objc func openSelection(_ sender: Any?) {
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        if urls.count == 1, let item = items.first(where: { $0.url == urls[0] }), item.isNavigableFolder {
            navigate(to: item.isSymlink ? item.url.resolvingSymlinksInPath() : item.url)
            return
        }
        for url in urls {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        OpenWith.open(targetURLs, with: app)
    }

    @objc private func openWithOther(_ sender: Any?) {
        OpenWith.chooseOther(for: targetURLs, window: view.window)
    }

    // MARK: - 이동 명령

    @objc func goBack(_ sender: Any?) {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(currentURL)
        let from = currentURL
        navigate(to: previous, recordHistory: false, select: from.deletingLastPathComponent() == previous ? from : nil)
    }

    @objc func goForward(_ sender: Any?) {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(currentURL)
        navigate(to: next, recordHistory: false)
    }

    @objc func goUp(_ sender: Any?) {
        guard currentURL.path != "/" else { return }
        let from = currentURL
        navigate(to: currentURL.deletingLastPathComponent(), select: from)
    }

    @objc func goHome(_ sender: Any?) {
        navigate(to: FileManager.default.homeDirectoryForCurrentUser)
    }

    @objc func goDesktop(_ sender: Any?) {
        if let url = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first { navigate(to: url) }
    }

    @objc func goDownloads(_ sender: Any?) {
        if let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first { navigate(to: url) }
    }

    @objc func goApplications(_ sender: Any?) {
        navigate(to: URL(fileURLWithPath: "/Applications", isDirectory: true))
    }

    @objc private func pathControlClicked(_ sender: Any?) {
        guard let url = pathControl.clickedPathItem?.url,
              url.standardizedFileURL != currentURL.standardizedFileURL else { return }
        navigate(to: url)
    }

    // FN-03: 경로 직접 입력
    @objc func goToPath(_ sender: Any?) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = L("폴더로 이동")
        alert.informativeText = L("경로를 입력하세요. ~는 홈 폴더를 뜻합니다.")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.stringValue = currentURL.path
        alert.accessoryView = field
        alert.addButton(withTitle: L("#폴더로 이동 버튼:이동"))
        alert.addButton(withTitle: L("취소"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let path = (field.stringValue.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
                FileOperations.showError(LF("\"%@\" 경로를 찾을 수 없습니다.", "\(path)"), window: window)
                return
            }
            let url = URL(fileURLWithPath: path)
            if isDir.boolValue {
                self.navigate(to: url)
            } else {
                self.navigate(to: url.deletingLastPathComponent(), select: url)
            }
        }
    }

    // MARK: - 보기 명령

    @objc func toggleHiddenFiles(_ sender: Any?) {
        // UI-25: 두 페인에 함께 적용, 설정 창의 "숨김 파일 표시"와 같은 값
        AppSettings.showHiddenFiles.toggle()
    }

    @objc func refresh(_ sender: Any?) {
        reload(preserveSelection: true)
    }

    // MARK: - 파일 작업

    @objc func copyToOtherPane(_ sender: Any?) {
        transferToOtherPane(.copy)
    }

    @objc func moveToOtherPane(_ sender: Any?) {
        transferToOtherPane(.move)
    }

    // FN-10: 기본은 바로 실행. 설정 > 파일 작업에서 켜면 대상 경로를 확인한 뒤 실행한다.
    private func transferToOtherPane(_ mode: TransferMode) {
        guard let host else { return }
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        let destination = host.otherPane(of: self).currentURL
        let start = { [weak self] in
            FileOperations.transfer(urls, to: destination, mode: mode, window: self?.view.window) { [weak self] in
                self?.host?.refreshAllPanes()
            }
        }
        guard AppSettings.confirmTransfers, let window = view.window else {
            start()
            return
        }
        let verb = mode == .copy ? L("복사") : L("이동")
        let alert = NSAlert()
        alert.messageText = LF("%@개 항목을 %@할까요?", "\(urls.count)", "\(verb)")
        alert.informativeText = LF("대상: %@", "\(destination.path)")
        alert.addButton(withTitle: verb)
        alert.addButton(withTitle: L("취소"))
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { start() }
        }
    }

    // FN-62: 복제 (⌘D), 별칭·심볼릭 링크 만들기
    @objc func duplicateSelection(_ sender: Any?) {
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        FileOperations.duplicate(urls, window: view.window) { [weak self] in
            self?.host?.refreshAllPanes()
        }
    }

    @objc func makeAlias(_ sender: Any?) {
        let created = FileOperations.makeAliases(targetURLs, window: view.window)
        if let first = created.first { reload(select: first) }
    }

    @objc func makeSymlink(_ sender: Any?) {
        let created = FileOperations.makeSymlinks(targetURLs, window: view.window)
        if let first = created.first { reload(select: first) }
    }

    // UI-27: 패키지(.app 등) 안으로 들어가기
    @objc func showPackageContents(_ sender: Any?) {
        guard let url = targetURLs.first, targetURLs.count == 1,
              items.first(where: { $0.url == url })?.isPackage == true else { return }
        navigate(to: url)
    }

    @objc func moveToTrash(_ sender: Any?) {
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        let nextSelection = neighborURL(afterRemoving: urls)
        FileOperations.trash(urls, window: view.window) { [weak self] in
            guard let self else { return }
            self.reload(select: nextSelection)
            self.host?.otherPane(of: self).reload(preserveSelection: true)
        }
    }

    @objc func deletePermanently(_ sender: Any?) {
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        FileOperations.deletePermanently(urls, window: view.window) { [weak self] in
            self?.host?.refreshAllPanes()
        }
    }

    /// 삭제 후 커서를 둘 이웃 항목.
    private func neighborURL(afterRemoving removed: [URL]) -> URL? {
        let removedSet = Set(removed)
        guard let firstRow = tableView.selectedRowIndexes.first, firstRow < items.count else { return nil }
        let after = items[firstRow...].first { !removedSet.contains($0.url) }
        let before = items[..<firstRow].last { !removedSet.contains($0.url) }
        return (after ?? before)?.url
    }

    // FN-60: 새 폴더를 만들고 바로 이름 편집
    @objc func newFolder(_ sender: Any?) {
        let url = FileOperations.uniqueURL(for: currentURL.appendingPathComponent(L("새 폴더")))
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            FileUndo.shared.registerCreate([url], name: L("새 폴더"))
            AppLog.write(LF("새 폴더: %@", "\(url.path)"))
            pendingRenameURL = url
            reload(select: url)
        } catch {
            FileOperations.showError(LF("폴더를 만들 수 없습니다: %@", "\(error.localizedDescription)"), window: view.window)
        }
    }

    // FN-12: 클립보드
    @objc func copy(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    @objc func paste(_ sender: Any?) {
        pasteFiles(mode: .copy)
    }

    @objc func pasteAsMove(_ sender: Any?) {
        pasteFiles(mode: .move)
    }

    private func pasteFiles(mode: TransferMode) {
        let urls = Self.fileURLs(from: NSPasteboard.general)
        guard !urls.isEmpty else { return }
        FileOperations.transfer(urls, to: currentURL, mode: mode, window: view.window) { [weak self] in
            self?.host?.refreshAllPanes()
        }
    }

    @objc func copyPathToClipboard(_ sender: Any?) {
        let paths = targetURLs.map(\.path)
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    @objc func revealInFinder(_ sender: Any?) {
        let urls = targetURLs
        if urls.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting([currentURL])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    @objc func openInTerminal(_ sender: Any?) {
        var folder = currentURL
        if let only = targetURLs.first, targetURLs.count == 1,
           let item = items.first(where: { $0.url == only }), item.isNavigableFolder {
            folder = item.url
        }
        // 설정 > 터미널에서 고른 앱 (기본 터미널 또는 iTerm)
        guard let terminal = TerminalApp.selectedURL else { NSSound.beep(); return }
        OpenWith.open([folder], with: terminal)
    }

    // MARK: - iCloud Drive

    private var cloudTargets: [URL] {
        let targets = Set(targetURLs)
        return items.filter { targets.contains($0.url) && $0.isCloudItem }.map(\.url)
    }

    /// iCloud에만 있는 항목을 이 Mac으로 내려받는다.
    @objc func downloadFromICloud(_ sender: Any?) {
        var errors: [String] = []
        for url in cloudTargets {
            do { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
            catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if !errors.isEmpty {
            FileOperations.showErrors(title: L("다운로드를 시작하지 못했습니다"), errors, window: view.window)
        }
        refreshCloudStatusSoon()
    }

    /// 이 Mac의 사본만 지우고 iCloud에는 남긴다.
    @objc func removeICloudDownload(_ sender: Any?) {
        var errors: [String] = []
        for url in cloudTargets {
            do { try FileManager.default.evictUbiquitousItem(at: url) }
            catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if !errors.isEmpty {
            FileOperations.showErrors(title: L("다운로드를 제거하지 못했습니다"), errors, window: view.window)
        }
        refreshCloudStatusSoon()
    }

    /// 동기화 상태는 폴더 변경 알림 없이 바뀌므로 몇 번 다시 읽는다.
    private func refreshCloudStatusSoon() {
        Task { @MainActor [weak self] in
            for delay in [1.0, 3.0, 8.0, 20.0] as [Double] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self else { return }
                if self.tableView.editedRow < 0 { self.reload(preserveSelection: true) }
            }
        }
    }

    // MARK: - 이름 변경 (FN-61)

    @objc func renameSelection(_ sender: Any?) {
        beginRename()
    }

    func beginRename() {
        guard tableView.selectedRowIndexes.count == 1, let row = tableView.selectedRowIndexes.first,
              row < items.count,
              let nameColumn = tableView.tableColumns.firstIndex(where: { $0.identifier == Column.name }) else { return }
        tableView.scrollRowToVisible(row)
        // 편집은 화면 이름("다운로드")이 아니라 실제 이름("Downloads")으로 한다
        if let cell = tableView.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? NSTableCellView {
            cell.textField?.stringValue = items[row].name
        }
        tableView.editColumn(nameColumn, row: row, with: nil, select: true)

        // 확장자를 뺀 부분만 선택
        guard let cell = tableView.view(atColumn: nameColumn, row: row, makeIfNecessary: false) as? NSTableCellView,
              let editor = cell.textField?.currentEditor() else { return }
        let item = items[row]
        let name = item.name as NSString
        let ext = item.sortsAsFolder ? "" : name.pathExtension
        let length = ext.isEmpty ? name.length : name.length - (ext as NSString).length - 1
        editor.selectedRange = NSRange(location: 0, length: max(0, length))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // Esc: 편집 취소
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            let row = tableView.row(for: control)
            if row >= 0 && row < items.count, let field = control as? NSTextField {
                field.stringValue = items[row].displayName
            }
            view.window?.makeFirstResponder(tableView)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let row = tableView.row(for: field)
        guard row >= 0 && row < items.count else { return }
        let item = items[row]
        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        defer { view.window?.makeFirstResponder(tableView) }
        guard newName != item.name, newName != item.displayName else {
            field.stringValue = item.displayName
            return
        }
        guard !newName.isEmpty, !newName.contains("/"), newName != ".", newName != ".." else {
            field.stringValue = item.displayName
            NSSound.beep()
            return
        }
        if !renameItem(item.url, to: newName) {
            field.stringValue = item.displayName
        }
    }

    /// 이 페인이 보고 있는 폴더에 있는 항목인가
    func contains(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == currentURL.standardizedFileURL.path
    }

    /// 이름을 바꾼다 (목록 편집, 인스펙터에서 공통). 성공하면 true. ⌘Z로 되돌릴 수 있다.
    @discardableResult
    func renameItem(_ url: URL, to rawName: String) -> Bool {
        let newName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard newName != url.lastPathComponent else { return true }
        guard !newName.isEmpty, !newName.contains("/"), newName != ".", newName != ".." else {
            NSSound.beep()
            return false
        }
        let destination = url.deletingLastPathComponent().appendingPathComponent(newName)
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            FileUndo.shared.registerRename(from: url, to: destination)
            AppLog.write(LF("이름 변경: %@ → %@", "\(url.path)", "\(newName)"))
            if contains(url) { reload(select: destination) }
            if let other = host?.otherPane(of: self), other.contains(url) {
                other.reload(preserveSelection: true)
            }
            return true
        } catch {
            FileOperations.showError(LF("이름을 바꿀 수 없습니다: %@", "\(error.localizedDescription)"), window: view.window)
            return false
        }
    }

    // MARK: - 드래그 앤 드롭 (FN-11)

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        row < items.count ? items[row].url as NSURL : nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let destination = dropDestination(row: row, operation: dropOperation)
        if destination == currentURL {
            tableView.setDropRow(-1, dropOperation: .on)   // 폴더가 아닌 곳에 놓으면 현재 폴더 전체로
        }
        let urls = Self.fileURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        let destPath = destination.standardizedFileURL.path
        if urls.contains(where: { $0.standardizedFileURL.path == destPath }) { return [] }
        if urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL.path == destPath }) { return [] }
        return dragOperation(for: urls, to: destination, info: info)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let destination = dropDestination(row: row, operation: dropOperation)
        let urls = Self.fileURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        let operation = dragOperation(for: urls, to: destination, info: info)
        FileOperations.transfer(urls, to: destination, mode: operation == .copy ? .copy : .move,
                                window: view.window) { [weak self] in
            self?.host?.refreshAllPanes()
        }
        return true
    }

    private func dropDestination(row: Int, operation: NSTableView.DropOperation) -> URL {
        if operation == .on, row >= 0, row < items.count, items[row].isNavigableFolder {
            return items[row].url
        }
        return currentURL
    }

    /// Finder와 같은 규칙: 같은 볼륨은 이동, 다른 볼륨은 복사. Option = 복사, Command = 이동.
    private func dragOperation(for urls: [URL], to destination: URL, info: NSDraggingInfo) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        if mask == .copy { return .copy }
        if mask == .generic { return .move }
        let sameVolume = urls.first.map { $0.isOnSameVolume(as: destination) } ?? false
        if sameVolume && mask.contains(.move) { return .move }
        if mask.contains(.copy) { return .copy }
        return mask.contains(.move) ? .move : []
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) ?? []
        return objects.compactMap { $0 as? URL }
    }

    // MARK: - 오른쪽 클릭 메뉴 (4.8)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clicked = tableView.clickedRow
        if clicked >= 0 && !tableView.selectedRowIndexes.contains(clicked) {
            tableView.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        }

        if clicked < 0 {
            // 빈 영역
            menu.addItem(menuItem(L("새 폴더"), #selector(newFolder(_:))))
            menu.addItem(menuItem(L("붙여넣기"), #selector(paste(_:))))
            menu.addItem(.separator())
            let hidden = menuItem(L("숨김 파일 표시"), #selector(toggleHiddenFiles(_:)))
            hidden.state = showHidden ? .on : .off
            menu.addItem(hidden)
            menu.addItem(menuItem(L("새로 고침"), #selector(refresh(_:))))
            menu.addItem(.separator())
            menu.addItem(menuItem(L("터미널에서 열기"), #selector(openInTerminal(_:))))
            return
        }

        let urls = targetURLs
        menu.addItem(menuItem(L("열기"), #selector(openSelection(_:))))

        // FN-41 ~ FN-43: 다음으로 열기
        let openWith = NSMenuItem(title: L("다음으로 열기"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let candidates = OpenWith.candidates(for: urls)
        if let def = candidates.defaultApp {
            submenu.addItem(appMenuItem(def, isDefault: true))
            if !candidates.apps.isEmpty { submenu.addItem(.separator()) }
        }
        for app in candidates.apps {
            submenu.addItem(appMenuItem(app, isDefault: false))
        }
        if candidates.defaultApp == nil && candidates.apps.isEmpty {
            let none = NSMenuItem(title: L("연결할 수 있는 앱 없음"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            submenu.addItem(none)
        }
        submenu.addItem(.separator())
        submenu.addItem(menuItem(L("기타…"), #selector(openWithOther(_:))))
        openWith.submenu = submenu
        menu.addItem(openWith)

        menu.addItem(.separator())
        menu.addItem(menuItem(L("다른 페인으로 복사"), #selector(copyToOtherPane(_:))))
        menu.addItem(menuItem(L("다른 페인으로 이동"), #selector(moveToOtherPane(_:))))
        menu.addItem(.separator())
        menu.addItem(menuItem(L("이름 변경"), #selector(renameSelection(_:))))
        menu.addItem(menuItem(L("복제"), #selector(duplicateSelection(_:))))
        menu.addItem(menuItem(L("별칭 만들기"), #selector(makeAlias(_:))))
        menu.addItem(menuItem(L("심볼릭 링크 만들기"), #selector(makeSymlink(_:))))
        if urls.count == 1, items.first(where: { $0.url == urls[0] })?.isPackage == true {
            menu.addItem(menuItem(L("패키지 내용 보기"), #selector(showPackageContents(_:))))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem(L("훑어보기 (Space)"), #selector(quickLookSelection(_:))))
        menu.addItem(menuItem(L("휴지통으로 이동"), #selector(moveToTrash(_:))))
        if !cloudTargets.isEmpty {
            menu.addItem(.separator())
            menu.addItem(menuItem(L("지금 다운로드"), #selector(downloadFromICloud(_:))))
            menu.addItem(menuItem(L("다운로드 제거 (iCloud에는 유지)"), #selector(removeICloudDownload(_:))))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem(L("경로 복사"), #selector(copyPathToClipboard(_:))))
        menu.addItem(menuItem(L("Finder에서 보기"), #selector(revealInFinder(_:))))
        menu.addItem(menuItem(L("터미널에서 열기"), #selector(openInTerminal(_:))))
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func appMenuItem(_ app: URL, isDefault: Bool) -> NSMenuItem {
        let title = OpenWith.displayName(app) + (isDefault ? L(" (기본)") : "")
        let item = NSMenuItem(title: title, action: #selector(openWithApp(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = app
        item.image = OpenWith.icon(app)
        return item
    }

    // MARK: - Quick Look 창 제어 (응답자 체인에서 이 페인이 맡는다)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    // MARK: - 메뉴 활성화 조건

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return true }
        switch action {
        case #selector(toggleHiddenFiles(_:)):
            menuItem.state = showHidden ? .on : .off
            return true
        case #selector(goBack(_:)):
            return !backStack.isEmpty
        case #selector(goForward(_:)):
            return !forwardStack.isEmpty
        case #selector(goUp(_:)):
            return currentURL.path != "/"
        case #selector(openSelection(_:)), #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)),
             #selector(moveToTrash(_:)), #selector(deletePermanently(_:)), #selector(copy(_:)),
             #selector(copyPathToClipboard(_:)), #selector(duplicateSelection(_:)),
             #selector(makeAlias(_:)), #selector(makeSymlink(_:)), #selector(quickLookSelection(_:)):
            return !targetURLs.isEmpty
        case #selector(showPackageContents(_:)):
            let urls = targetURLs
            return urls.count == 1 && items.first(where: { $0.url == urls[0] })?.isPackage == true
        case #selector(renameSelection(_:)):
            return tableView.selectedRowIndexes.count == 1
        case #selector(paste(_:)), #selector(pasteAsMove(_:)):
            return !Self.fileURLs(from: NSPasteboard.general).isEmpty
        default:
            return true
        }
    }
}

// MARK: - Quick Look 전체 창 (FN-51)

extension FilePaneViewController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// Space: Quick Look 창을 열고 닫는다
    func toggleQuickLook() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else if !selectedURLs.isEmpty {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    @objc func quickLookSelection(_ sender: Any?) {
        toggleQuickLook()
    }

    /// 선택이 바뀌면 열려 있는 Quick Look 창도 따라간다
    func reloadQuickLookIfShowing() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.isVisible, (panel.dataSource as AnyObject?) === self else { return }
        panel.reloadData()
    }

    // Quick Look 창은 메인 스레드에서 이 메서드들을 부른다
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { selectedURLs.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let url: URL? = MainActor.assumeIsolated {
            let urls = selectedURLs
            return index >= 0 && index < urls.count ? urls[index] : nil
        }
        return url.map { $0 as NSURL }
    }

    /// Quick Look 창에서 화살표 키를 누르면 목록의 선택을 옮긴다
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated {
            guard let event, event.type == .keyDown else { return false }
            switch event.keyCode {
            case 125, 126:   // ↓, ↑
                tableView.keyDown(with: event)
                panel.reloadData()
                return true
            case 49:         // Space: 닫기
                panel.orderOut(nil)
                return true
            default:
                return false
            }
        }
    }
}
