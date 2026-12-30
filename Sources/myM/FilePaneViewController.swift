import AppKit
import Quartz
import QuickLookThumbnailing

// MARK: - 목록 뷰

/// UI-24: 목록의 한 줄. 폴더를 펼치면 그 안의 항목이 children으로 채워진다.
final class PaneNode {
    let item: FileItem
    /// nil = 아직 읽지 않음
    var children: [PaneNode]?
    init(item: FileItem) { self.item = item }
}

/// 키 입력과 포커스를 페인에 알려 주는 목록 뷰.
/// 폴더 펼침 삼각형(UI-24)을 위해 NSOutlineView를 쓴다. ←/→로 접고 펼친다.
final class PaneTableView: NSOutlineView {
    weak var pane: FilePaneViewController?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { pane?.didReceiveFocus() }
        return accepted
    }

    // 4.8 서비스 ▸: 고른 파일을 macOS 서비스에 넘긴다. 이렇게 하면 앱 메뉴의 서비스와
    // 오른쪽 클릭 메뉴 끝에 그 파일에 쓸 수 있는 서비스가 나타난다.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if returnType == nil, let sendType, [.fileURL, .URL, .string].contains(sendType),
           pane?.selectedURLs.isEmpty == false {
            return self
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    override func keyDown(with event: NSEvent) {
        if pane?.handleListKey(event) == true { return }
        super.keyDown(with: event)
    }
}

/// 페인 맨 위(툴바 바로 아래)의 가는 막대. 활성 페인일 때만 강조색으로 칠한다 (UI-20).
final class ActiveIndicatorView: NSView {
    var isActive = false {
        didSet { needsDisplay = true }
    }
    /// 대비 증가가 켜져 있으면 막대를 두껍게, 비활성 페인에는 옅은 선을 그린다
    var highContrast = false {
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
        let inactive: NSColor = highContrast ? .separatorColor : .clear
        layer?.backgroundColor = (isActive ? NSColor.controlAccentColor : inactive).cgColor
    }
}

// MARK: - 디렉토리 페인 (2열, 3열)

// MARK: - 검색 진행 띠

/// 검색하는 동안 목록 위에 붙는 띠: 돌아가는 표시, 진행 문구, 중지 단추.
/// 끝나면 체크 표시와 "검색 완료" 문구로 바뀌었다가 잠시 뒤 사라진다.
final class SearchProgressBanner: NSView {
    let spinner = NSProgressIndicator()
    let doneIcon = NSImageView()
    let label = NSTextField(labelWithString: "")
    let stopButton = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        doneIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        doneIcon.contentTintColor = .systemGreen
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stopButton.title = L("중지")
        stopButton.bezelStyle = .rounded
        stopButton.controlSize = .small

        let row = NSStackView(views: [spinner, doneIcon, label, stopButton])
        row.orientation = .horizontal
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            doneIcon.widthAnchor.constraint(equalToConstant: 14),
            doneIcon.heightAnchor.constraint(equalToConstant: 14),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel(L("검색 진행 상황"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
    }

    func showRunning(_ text: String) {
        isHidden = false
        doneIcon.isHidden = true
        spinner.startAnimation(nil)
        stopButton.isHidden = false
        label.stringValue = text
    }

    func showFinished(_ text: String, stopped: Bool) {
        isHidden = false
        spinner.stopAnimation(nil)
        doneIcon.isHidden = false
        doneIcon.image = NSImage(systemSymbolName: stopped ? "stop.circle.fill" : "checkmark.circle.fill",
                                 accessibilityDescription: nil)
        doneIcon.contentTintColor = stopped ? .systemOrange : .systemGreen
        stopButton.isHidden = true
        label.stringValue = text
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func hide() {
        spinner.stopAnimation(nil)
        isHidden = true
    }
}

final class FilePaneViewController: NSViewController,
                                    NSOutlineViewDataSource, NSOutlineViewDelegate,
                                    NSCollectionViewDataSource, NSCollectionViewDelegate,
                                    NSMenuDelegate, NSTextFieldDelegate, NSMenuItemValidation {
    private enum Column {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let date = NSUserInterfaceItemIdentifier("date")
        static let size = NSUserInterfaceItemIdentifier("size")
        static let kind = NSUserInterfaceItemIdentifier("kind")
        /// 선택해서 켜는 열 (UI-22). 설정에는 이 이름으로 저장한다.
        static let created = NSUserInterfaceItemIdentifier("created")
        static let permissions = NSUserInterfaceItemIdentifier("permissions")
        /// 검색 결과에서만 보이는 열: 찾은 항목이 있는 폴더
        static let location = NSUserInterfaceItemIdentifier("location")
    }

    let side: PaneSide
    weak var host: PaneHost?
    private(set) var currentURL: URL

    let tableView = PaneTableView()
    private let scrollView = NSScrollView()
    /// UI-28 아이콘 보기
    let collectionView = PaneCollectionView()
    private let iconScrollView = NSScrollView()
    private let contentContainer = NSView()
    private let iconSizeSlider = NSSlider(value: 64, minValue: 32, maxValue: 256, target: nil, action: nil)
    private(set) var viewMode: PaneViewMode = .list
    private var iconRenameURL: URL?
    /// 지금 키 입력을 받는 목록 (목록 보기 또는 아이콘 보기)
    var focusView: NSView { viewMode == .icon ? collectionView : tableView }

    private let pathControl = NSPathControl()
    private let statusLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    private var upButton: NSButton!
    private let activeIndicator = ActiveIndicatorView()
    private lazy var indicatorHeight: NSLayoutConstraint = self.activeIndicator.heightAnchor.constraint(equalToConstant: 3)

    /// 보고 있는 폴더의 항목 (맨 위 단계)
    private var roots: [PaneNode] = []
    /// 펼쳐 둔 하위 폴더 (표준화한 경로). 목록을 다시 읽어도 펼친 채로 둔다.
    private var expandedPaths: Set<String> = []
    /// 펼친 폴더마다 변경을 지켜본다 (FN-04)
    private var childWatchers: [String: DirectoryWatcher] = [:]
    /// 검색 중이면 검색어 (nil = 보통 목록)
    private(set) var searchQuery: String?
    private var searchTask: Task<Void, Never>?
    private var searchRunning = false
    private var searchTruncated = false
    private var searchStopped = false
    private var searchStarted = Date()
    private let searchBanner = SearchProgressBanner()
    private var bannerHideTask: Task<Void, Never>?
    /// 다시 그리며 펼치는 동안에는 펼침 알림을 사용자 동작으로 보지 않는다
    private var restoringExpansion = false

    private func node(atRow row: Int) -> PaneNode? {
        row >= 0 ? tableView.item(atRow: row) as? PaneNode : nil
    }

    /// 지금 화면에 펼쳐져 보이는 모든 줄 (위에서부터)
    private var visibleNodes: [PaneNode] {
        (0..<tableView.numberOfRows).compactMap { node(atRow: $0) }
    }

    private func visibleItem(for url: URL) -> FileItem? {
        visibleNodes.first { $0.item.url == url }?.item
    }

    /// 같은 항목을 가리키는가. URL끼리 바로 비교하면 안 된다: 디스크에서 읽은 폴더 URL은 끝에 "/"가 붙고,
    /// 한글 이름은 자모가 분리된 형태(NFD)일 수 있다. 경로 문자열로 비교하면 둘 다 같은 것으로 본다.
    nonisolated private static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    /// 목록에서 이름을 편집하고 있는가 (편집 중에는 목록을 자동으로 새로 읽지 않는다)
    private var isEditingName: Bool {
        if tableView.editedRow >= 0 { return true }
        guard let editor = view.window?.firstResponder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSView else { return false }
        return field.isDescendant(of: tableView) || field.isDescendant(of: collectionView)
    }

    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    private var showHidden: Bool { AppSettings.showHiddenFiles }
    private var loadGeneration = 0
    private var pendingRenameURL: URL?
    /// 이름 편집 중이라 미뤄 둔 새로 고침이 있는가
    private var refreshAfterEditing = false
    private var watcher: DirectoryWatcher?
    private var watchedURL: URL?
    /// 보고 있는 폴더의 상위 폴더들 (FN-05). A가 휴지통으로 옮겨지면 macOS는 A의 변경만 알리고
    /// 그 안의 B에는 알리지 않으므로, B를 보고 있을 때는 A도 지켜봐야 한다.
    private var ancestorWatchers: [DirectoryWatcher] = []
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
        pathControl.font = .systemFont(ofSize: AppSettings.rowSize.smallFontSize)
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

        configureCollection()
        iconScrollView.documentView = collectionView
        iconScrollView.hasVerticalScroller = true
        iconScrollView.autohidesScrollers = true
        iconScrollView.borderType = .noBorder
        iconScrollView.isHidden = true
        for content in [scrollView, iconScrollView] {
            content.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: contentContainer.topAnchor),
                content.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
                content.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            ])
        }

        // UI-41: 상태 표시줄 (아이콘 보기에서는 오른쪽에 아이콘 크기 슬라이더)
        statusLabel.font = .systemFont(ofSize: AppSettings.rowSize.smallFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        iconSizeSlider.controlSize = .small
        iconSizeSlider.target = self
        iconSizeSlider.action = #selector(iconSizeSliderChanged(_:))
        iconSizeSlider.isContinuous = true
        iconSizeSlider.toolTip = L("아이콘 크기 (⌘+ / ⌘−)")
        iconSizeSlider.setAccessibilityLabel(L("아이콘 크기"))
        iconSizeSlider.widthAnchor.constraint(equalToConstant: 110).isActive = true
        iconSizeSlider.isHidden = true
        let statusBar = NSStackView(views: [statusLabel, iconSizeSlider])
        statusBar.orientation = .horizontal
        statusBar.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 5, right: 10)

        // 검색 진행 띠 (검색할 때만 보인다)
        searchBanner.isHidden = true
        searchBanner.stopButton.target = self
        searchBanner.stopButton.action = #selector(stopSearchClicked(_:))

        let stack = NSStackView(views: [header, searchBanner, contentContainer, statusBar])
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
            indicatorHeight,

            stack.topAnchor.constraint(equalTo: activeIndicator.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            searchBanner.widthAnchor.constraint(equalTo: stack.widthAnchor),
            contentContainer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor),
            messageLabel.widthAnchor.constraint(lessThanOrEqualTo: contentContainer.widthAnchor, constant: -40),
        ])
        contentContainer.setContentHuggingPriority(.defaultLow, for: .vertical)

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
        tableView.indentationPerLevel = 14
        tableView.autoresizesOutlineColumn = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked(_:))

        // UI-22: 이름, 크기, 수정일, 종류
        addColumn(Column.name, L("이름"), width: 260, sortKey: "name")
        addColumn(Column.size, L("크기"), width: 80, sortKey: "size")
        addColumn(Column.date, L("수정일"), width: 150, sortKey: "date")
        addColumn(Column.created, L("생성일"), width: 150, sortKey: "created")
        addColumn(Column.kind, L("종류"), width: 120, sortKey: "kind")
        addColumn(Column.permissions, L("권한"), width: 90, sortKey: "permissions")
        addColumn(Column.location, L("#목록:위치"), width: 200, sortKey: "location")
        tableView.tableColumns.first { $0.identifier == Column.location }?.isHidden = true
        tableView.outlineTableColumn = tableView.tableColumns.first { $0.identifier == Column.name }
        tableView.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        tableView.tableColumns.first { $0.identifier == Column.name }?.minWidth = 140
        applyOptionalColumns()

        // 열 머리글을 오른쪽 클릭해 추가 열을 켜고 끈다 (UI-22)
        let headerMenu = NSMenu()
        for item in optionalColumnItems() { headerMenu.addItem(item) }
        tableView.headerView?.menu = headerMenu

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

    /// 생성일·권한 열을 켜고 끄는 메뉴 항목 (머리글 메뉴, 보기 옵션 메뉴)
    private func optionalColumnItems() -> [NSMenuItem] {
        [(L("생성일 열"), Column.created), (L("권한 열"), Column.permissions)].map { title, column in
            let item = menuItem(title, #selector(toggleOptionalColumn(_:)))
            item.representedObject = column.rawValue
            return item
        }
    }

    @objc func toggleOptionalColumn(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        var columns = AppSettings.optionalColumns
        if columns.remove(name) == nil { columns.insert(name) }
        AppSettings.optionalColumns = columns   // optionalColumnsChanged로 두 페인이 함께 바뀐다
    }

    /// 켜 둔 추가 열만 보이게 한다. "바이트까지 정확히"면 크기 열도 넓힌다.
    private func applyOptionalColumns() {
        let shown = AppSettings.optionalColumns
        for column in tableView.tableColumns where [Column.created, Column.permissions].contains(column.identifier) {
            column.isHidden = !shown.contains(column.identifier.rawValue)
        }
        if AppSettings.sizeStyle == .exact,
           let size = tableView.tableColumns.first(where: { $0.identifier == Column.size }), size.width < 130 {
            size.width = 130
        }
    }

    @objc private func optionalColumnsChanged(_ note: Notification) {
        applyOptionalColumns()
        tableView.sizeToFit()   // 이름 열을 줄이거나 늘려 새 열이 바로 보이게 한다
        // 권한은 열을 켰을 때만 읽으므로 목록을 다시 읽는다 (이름을 편집하고 있으면 끝난 뒤에)
        if AppSettings.optionalColumns.contains(Column.permissions.rawValue) { refreshAfterOperation() }
    }

    /// FN-05: 보고 있던 볼륨이 해제되면(Finder에서 추출, 연결 끊김 등) 남아 있는 가장 가까운 상위 폴더로 간다
    @objc private func volumeUnmounted(_ note: Notification) {
        guard let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
              currentURL.isInside(volume) else { return }
        var url = volume.standardizedFileURL.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.path) && url.path != "/" {
            url = url.deletingLastPathComponent()
        }
        watchedURL = nil
        navigate(to: url, recordHistory: false)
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
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        displayOptionsChanged(nil)
        NotificationCenter.default.addObserver(self, selector: #selector(iconViewSettingsChanged(_:)),
                                               name: AppSettings.iconViewSettingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(iconFoldersChanged(_:)),
                                               name: IconFolderStore.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(optionalColumnsChanged(_:)),
                                               name: AppSettings.optionalColumnsChanged, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(volumeUnmounted(_:)),
            name: NSWorkspace.didUnmountNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidBecomeActive(_:)),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        reload()   // 앱을 시작할 때는 아무것도 선택하지 않는다
    }

    /// 설정 > 보기의 행 높이·날짜 형식이 바뀌면 다시 그린다
    private func applySmallFonts() {
        let size = AppSettings.rowSize.smallFontSize
        pathControl.font = .systemFont(ofSize: size)
        statusLabel.font = .systemFont(ofSize: size)
    }

    /// NF-32: 손쉬운 사용 > 디스플레이 > 대비 증가
    @objc private func displayOptionsChanged(_ note: Notification?) {
        let high = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        activeIndicator.highContrast = high
        indicatorHeight.constant = high ? 5 : 3
    }

    @objc private func viewSettingsChanged(_ note: Notification) {
        let keep = Set(selectedURLs)
        tableView.rowHeight = AppSettings.rowSize.rowHeight
        applySmallFonts()
        applyOptionalColumns()
        updateIconLayout()
        reloadTree(selecting: keep)
    }

    @objc private func hiddenSettingChanged(_ note: Notification) {
        if searchQuery != nil {
            // 검색 중에는 처음부터 다시 찾지 않는다
            if showHidden { supplementSearchWithHidden() } else { removeHiddenSearchResults() }
            return
        }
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
        if viewMode == .icon {
            return collectionView.selectionIndexPaths.map(\.item).sorted()
                .compactMap { $0 < roots.count ? roots[$0].item.url : nil }
        }
        return tableView.selectedRowIndexes.compactMap { node(atRow: $0)?.item.url }
    }

    /// 오른쪽 클릭한 항목 (빈 곳이면 nil)
    private var clickedURL: URL? {
        if viewMode == .icon {
            guard let index = collectionView.clickedIndex, index < roots.count else { return nil }
            return roots[index].item.url
        }
        return node(atRow: tableView.clickedRow)?.item.url
    }

    /// 오른쪽 클릭이나 더블클릭 대상. 클릭한 항목이 선택에 없으면 그 항목만.
    private var targetURLs: [URL] {
        let selection = selectedURLs
        if let clicked = clickedURL, !selection.contains(clicked) {
            return [clicked]
        }
        return selection
    }

    /// 지금 보기에서 보이는 항목 (목록: 펼친 하위 항목 포함, 아이콘: 이 폴더의 항목)
    private var shownItems: [FileItem] {
        viewMode == .icon ? roots.map(\.item) : visibleNodes.map(\.item)
    }

    /// 주어진 항목들을 고른다 (보기 방식과 관계없이)
    private func selectURLs(_ urls: Set<URL>, scroll: Bool) {
        if viewMode == .icon {
            let paths = Set(roots.indices.filter { urls.contains(roots[$0].item.url) }.map { IndexPath(item: $0, section: 0) })
            collectionView.selectionIndexPaths = paths
            if scroll, let first = paths.min() {
                collectionView.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge)
            }
        } else {
            let rows = IndexSet(visibleNodes.enumerated().filter { urls.contains($0.element.item.url) }.map(\.offset))
            tableView.selectRowIndexes(rows, byExtendingSelection: false)
            if scroll, let first = rows.first { tableView.scrollRowToVisible(first) }
        }
    }

    // MARK: - 탐색 (4.1)

    func navigate(to url: URL, recordHistory: Bool = true, select: URL? = nil) {
        let target = url.standardizedFileURL
        if recordHistory && target != currentURL.standardizedFileURL {
            backStack.append(currentURL)
            forwardStack.removeAll()
        }
        stopSearch()   // 다른 곳으로 가면 검색을 끝낸다
        pendingRenameURL = nil
        if target != currentURL.standardizedFileURL {
            // 다른 폴더로 가면 펼쳐 둔 하위 폴더는 잊는다
            expandedPaths.removeAll()
            childWatchers.removeAll()
        }
        currentURL = target
        UserDefaults.standard.set(target.path, forKey: side.defaultsKey)   // UI-07
        RecentLocations.add(target)                                       // UI-10 최근 위치
        host?.paneDidNavigate(self)
        reload(select: select, selectFirst: select == nil)
    }

    /// 목록을 다시 읽는다. 읽기는 백그라운드에서 한다 (NF-02, NF-06).
    func reload(select: URL? = nil, preserveSelection: Bool = false, selectFirst: Bool = false) {
        if searchQuery != nil {
            leaveIfFolderMissing()
            // 검색 중에는 같은 검색어로 다시 찾는다 (파일 작업 뒤 새로 고침 등)
            runSearch(keep: Set(selectedURLs))
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        let directory = currentURL
        let hidden = showHidden
        let keep = preserveSelection ? Set(selectedURLs) : []
        // 방금 만든 폴더의 이름 편집을 기다리는 중이면, 자동 새로 고침이 끼어들어도 그 폴더를 고른다
        let select = select ?? pendingRenameURL
        let prefix = Self.childPrefix(of: directory)
        let expanded = expandedPaths.filter { $0.hasPrefix(prefix) }

        pathControl.url = directory
        updateNavigationButtons()
        watchIfNeeded(directory)

        Task.detached(priority: .userInitiated) { [weak self] in
            let started = Date()
            let result = Result { try DirectoryLoader.load(directory, showHidden: hidden) }
            // FN-05: 폴더가 없어졌으면 오류 대신 남아 있는 상위 폴더로 간다. 삭제·이동·⌘Z 등 어떤 이유로
            // 없어졌든 목록을 읽을 때는 여기를 거치므로 한 곳에서 처리한다.
            if case .failure = result, let parent = directory.nearestExistingIfMissing {
                await self?.leaveMissingFolder(directory, to: parent)
                return
            }
            // 펼쳐 둔 하위 폴더도 같이 읽는다 (없어진 폴더는 빠진다)
            var children: [String: [FileItem]] = [:]
            for path in expanded {
                if let list = try? DirectoryLoader.load(URL(fileURLWithPath: path, isDirectory: true), showHidden: hidden) {
                    children[path] = list
                }
            }
            let loadedChildren = children
            // NF-02 확인용: 큰 폴더나 느린 읽기는 로그에 남긴다
            let elapsed = Date().timeIntervalSince(started)
            if case .success(let list) = result, list.count >= 1000 || elapsed > 0.5 {
                AppLog.write(LF("폴더 읽기: %@ — %@개, %@ms", "\(directory.path)", "\(list.count)", "\(Int(elapsed * 1000))"))
            }
            await self?.apply(result, children: loadedChildren, generation: generation,
                              select: select, keep: keep, selectFirst: selectFirst)
        }
    }

    private func apply(_ result: Result<[FileItem], Error>, children: [String: [FileItem]], generation: Int,
                       select: URL?, keep: Set<URL>, selectFirst: Bool) {
        guard generation == loadGeneration else { return }   // 더 최근 요청이 있으면 버린다

        // 다시 읽지 못한 하위 폴더(지워짐 등)는 펼침 목록에서 뺀다
        let prefix = Self.childPrefix(of: currentURL)
        expandedPaths = expandedPaths.filter { children[$0] != nil || !$0.hasPrefix(prefix) }
        switch result {
        case .success(let list):
            roots = buildNodes(list, children: children)
            messageLabel.isHidden = true
        case .failure(let error):
            roots = []
            messageLabel.isHidden = false
            if Permissions.isPermissionError(error) {
                messageLabel.stringValue = L("접근 권한 없음\n\n이 폴더를 읽을 권한이 없습니다. 보호된 폴더라면 설정 > 권한에서 전체 디스크 접근 권한을 확인하세요.")
            } else {
                messageLabel.stringValue = LF("폴더를 읽을 수 없습니다\n\n%@", "\(FileErrorAdvice.describe(error))")
            }
        }
        // UI-28: 보기는 폴더에 속한다. 어떤 방법으로 왔든 여기를 거치므로 한 곳에서만 정한다.
        applyViewMode(folderViewMode)
        reloadTree(selecting: [])
        syncChildWatchers()

        // 고를 항목은 목록에 있는 URL로 바꿔 찾는다 (끝의 "/"나 한글 자모 분리 때문에 다르게 보일 수 있다)
        var wanted = Set<URL>()
        if let select, let shown = shownItems.first(where: { Self.samePath($0.url, select) }) {
            wanted = [shown.url]
        } else if !keep.isEmpty {
            wanted = keep
        } else if selectFirst, let first = roots.first {
            wanted = [first.item.url]
        }
        selectURLs(wanted, scroll: true)
        updateStatus()
        host?.pane(self, selectionChanged: selectedURLs)

        if let pending = pendingRenameURL {
            pendingRenameURL = nil
            let selected = selectedURLs
            if selected.count == 1, Self.samePath(selected[0], pending) {
                view.window?.makeFirstResponder(focusView)
                beginRename()
            }
        }
        scheduleCloudPollIfNeeded()
    }

    // MARK: - 검색 (FN-65에서 MVP로 옮김)

    /// 보고 있는 폴더 아래 전체에서 이름으로 찾는다. 빈 검색어면 검색을 끝낸다.
    func startSearch(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { endSearch(); return }
        searchQuery = query
        expandedPaths.removeAll()
        childWatchers.removeAll()
        AppLog.write(LF("검색: \"%@\" — %@", "\(query)", "\(currentURL.path)"))
        runSearch(keep: [])
        updateNavigationButtons()
        host?.paneDidNavigate(self)
    }

    /// 검색을 끝내고 원래 폴더 목록으로 돌아간다
    func endSearch() {
        guard searchQuery != nil else { return }
        let keep = Set(selectedURLs)
        stopSearch()
        reload(select: keep.count == 1 ? keep.first : nil, preserveSelection: keep.count > 1)
        updateNavigationButtons()
        host?.paneDidNavigate(self)
    }

    private func stopSearch() {
        guard searchQuery != nil else { return }
        searchTask?.cancel()
        searchTask = nil
        searchQuery = nil
        searchRunning = false
        searchTruncated = false
        bannerHideTask?.cancel()
        searchBanner.hide()
        updateIconLayout()
        tableView.tableColumns.first { $0.identifier == Column.location }?.isHidden = true
    }

    private func runSearch(keep: Set<URL>) {
        guard let query = searchQuery else { return }
        loadGeneration += 1
        let generation = loadGeneration
        searchTask?.cancel()
        let root = currentURL
        let hidden = showHidden
        roots = []
        searchRunning = true
        searchTruncated = false
        messageLabel.isHidden = true
        tableView.tableColumns.first { $0.identifier == Column.location }?.isHidden = false
        updateIconLayout()   // 아이콘 보기에서는 이름 아래에 위치를 보여 준다
        reloadTree(selecting: [])
        beginSearchBanner()
        updateStatus()
        let started = Date()

        // 찾은 것은 메인 큐에 순서대로 넘긴다 (마지막 batch 다음에 끝 알림이 오도록)
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = NameSearch.run(in: root, query: query, scope: .all(showHidden: hidden),
                                        isCancelled: { Task.isCancelled },
                                        progress: { folders, current in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.showSearchProgress(folders: folders, current: current, generation: generation)
                    }
                }
            }) { batch in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.appendSearchResults(batch, generation: generation, keep: keep)
                    }
                }
            }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finishSearch(count: result.count, truncated: result.truncated,
                                       generation: generation, keep: keep, elapsedMs: elapsed)
                }
            }
        }
    }

    /// 숨김 파일을 켰을 때: 지금 결과는 두고 숨김 항목만 더 찾아 붙인다
    private func supplementSearchWithHidden() {
        guard let query = searchQuery else { return }
        if searchTruncated { runSearch(keep: Set(selectedURLs)); return }   // 상한에 걸렸던 검색은 새로
        let wasRunning = searchRunning
        if wasRunning {
            // 아직 찾는 중이었으면 이어 붙이기가 어긋나므로 숨김 포함으로 새로 찾는다
            runSearch(keep: Set(selectedURLs))
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        searchTask?.cancel()
        let root = currentURL
        let keep = Set(selectedURLs)
        let found = roots.count
        searchRunning = true
        messageLabel.isHidden = true
        beginSearchBanner()
        updateStatus()
        let started = Date()
        searchTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = NameSearch.run(in: root, query: query, scope: .hiddenOnly, alreadyFound: found,
                                        isCancelled: { Task.isCancelled },
                                        progress: { folders, current in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.showSearchProgress(folders: folders, current: current, generation: generation)
                    }
                }
            }) { batch in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.appendSearchResults(batch, generation: generation, keep: keep)
                    }
                }
            }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finishSearch(count: result.count, truncated: result.truncated,
                                       generation: generation, keep: keep, elapsedMs: elapsed)
                }
            }
        }
    }

    /// 숨김 파일을 껐을 때: 다시 찾지 않고 결과에서 숨김 항목만 뺀다
    private func removeHiddenSearchResults() {
        // 숨김 포함으로 아직 찾는 중이면 숨김 없이 새로 찾는다 (계속 찾으면 숨김 항목이 또 붙는다)
        if searchRunning { runSearch(keep: Set(selectedURLs)); return }
        let keep = Set(selectedURLs)
        var cache: [String: Bool] = [:]
        roots = roots.filter { !NameSearch.isInHiddenArea($0.item.url, under: currentURL, cache: &cache) }
        reloadTree(selecting: keep)
        if roots.isEmpty && !searchRunning {
            messageLabel.stringValue = LF("\"%@\"과(와) 일치하는 항목이 없습니다.", "\(searchQuery ?? "")")
            messageLabel.isHidden = false
        }
        updateStatus()
        host?.pane(self, selectionChanged: selectedURLs)
    }

    // MARK: 진행 띠

    private func beginSearchBanner() {
        bannerHideTask?.cancel()
        searchStopped = false
        searchStarted = Date()
        searchBanner.showRunning(L("찾는 중…"))
    }

    private func showSearchProgress(folders: Int, current: URL, generation: Int) {
        guard generation == loadGeneration, searchRunning else { return }
        let path = current.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        searchBanner.showRunning(LF("찾는 중… 폴더 %@개 확인 · 찾은 항목 %@개 · 지금: %@",
                                    Formatters.count(folders), Formatters.count(roots.count), path))
    }

    private func showSearchFinished(count: Int, truncated: Bool) {
        let seconds = String(format: "%.1f", Date().timeIntervalSince(searchStarted))
        let text: String
        if searchStopped {
            text = LF("검색 중지 · 찾은 항목 %@개 · %@초", Formatters.count(count), seconds)
        } else if truncated {
            text = LF("검색 완료 · 처음 %@개까지만 표시 · %@초", Formatters.count(count), seconds)
        } else {
            text = LF("검색 완료 · %@개 · %@초", Formatters.count(count), seconds)
        }
        searchBanner.showFinished(text, stopped: searchStopped)
        // 완료 문구는 잠시 보여 주고 접는다 (상태 표시줄에는 결과 수가 남는다)
        bannerHideTask?.cancel()
        bannerHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled, !self.searchRunning else { return }
            self.searchBanner.hide()
        }
    }

    /// 진행 띠의 "중지": 지금까지 찾은 결과는 남기고 멈춘다
    @objc private func stopSearchClicked(_ sender: Any?) {
        guard searchRunning else { return }
        searchStopped = true
        searchTask?.cancel()
    }

    private func appendSearchResults(_ batch: [FileItem], generation: Int, keep: Set<URL>) {
        guard generation == loadGeneration, searchQuery != nil else { return }
        let selection = keep.union(selectedURLs)
        roots.append(contentsOf: batch.map(PaneNode.init))
        reloadTree(selecting: selection)
        updateStatus()
    }

    private func finishSearch(count: Int, truncated: Bool, generation: Int, keep: Set<URL>, elapsedMs: Int) {
        guard generation == loadGeneration, searchQuery != nil else { return }
        searchRunning = false
        searchTruncated = truncated
        showSearchFinished(count: count, truncated: truncated)
        let selection = keep.union(selectedURLs)
        roots = buildNodes(roots.map(\.item), children: [:])   // 다 찾은 뒤 한 번 정렬
        reloadTree(selecting: selection)
        if roots.isEmpty {
            messageLabel.stringValue = LF("\"%@\"과(와) 일치하는 항목이 없습니다.", "\(searchQuery ?? "")")
            messageLabel.isHidden = false
        }
        updateStatus()
        host?.pane(self, selectionChanged: selectedURLs)
        AppLog.write(LF("검색 끝: %@개, %@ms", "\(count)", "\(elapsedMs)"))
    }

    /// 검색 결과의 "위치" 열: 검색한 폴더를 기준으로 한 경로 (바로 아래면 ".")
    private func locationText(for url: URL) -> String {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        let prefix = Self.childPrefix(of: currentURL)
        if parent == currentURL.standardizedFileURL.path { return "." }
        return parent.hasPrefix(prefix) ? String(parent.dropFirst(prefix.count)) : parent
    }

    // MARK: - 폴더 펼치기 (UI-24)

    /// 이 폴더 안의 경로가 공통으로 갖는 앞부분 ("/Users/me/" 또는 루트면 "/")
    private static func childPrefix(of url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path == "/" ? "/" : path + "/"
    }

    /// 읽어 둔 하위 폴더 내용까지 붙여 줄을 만든다
    private func buildNodes(_ list: [FileItem], children: [String: [FileItem]]) -> [PaneNode] {
        sorted(list).map { item in
            let node = PaneNode(item: item)
            if let sub = children[item.url.standardizedFileURL.path] {
                node.children = buildNodes(sub, children: children)
            }
            return node
        }
    }

    /// 목록을 다시 그리고, 펼쳐 둔 폴더를 다시 펼친 뒤 선택을 되살린다
    private func reloadTree(selecting keep: Set<URL>) {
        tableView.reloadData()
        restoringExpansion = true
        func expand(_ nodes: [PaneNode]) {
            for node in nodes where node.children != nil
                && expandedPaths.contains(node.item.url.standardizedFileURL.path) {
                tableView.expandItem(node)
                expand(node.children ?? [])
            }
        }
        expand(roots)
        restoringExpansion = false
        if viewMode == .icon { collectionView.reloadData() }
        if !keep.isEmpty { selectURLs(keep, scroll: false) }
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? PaneNode else { return }
        let path = node.item.url.standardizedFileURL.path
        expandedPaths.insert(path)
        if node.children == nil {
            node.children = []
            loadChildren(of: node)
        }
        if !restoringExpansion { syncChildWatchers() }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !restoringExpansion, let node = notification.userInfo?["NSObject"] as? PaneNode else { return }
        // 접은 폴더와 그 안에서 펼쳐 둔 폴더는 모두 잊는다
        let path = node.item.url.standardizedFileURL.path
        expandedPaths = expandedPaths.filter { $0 != path && !$0.hasPrefix(path + "/") }
        node.children = nil   // 다음에 펼칠 때 새로 읽는다
        syncChildWatchers()
        updateStatus()
    }

    /// 펼친 폴더의 내용을 백그라운드에서 읽어 붙인다
    private func loadChildren(of node: PaneNode) {
        let url = node.item.isSymlink ? node.item.url.resolvingSymlinksInPath() : node.item.url
        let hidden = showHidden
        let generation = loadGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            let list = (try? DirectoryLoader.load(url, showHidden: hidden)) ?? []
            await self?.attach(list, to: node, generation: generation)
        }
    }

    private func attach(_ list: [FileItem], to node: PaneNode, generation: Int) {
        // 그 사이 다른 폴더로 갔거나 접었으면 버린다
        guard generation == loadGeneration,
              expandedPaths.contains(node.item.url.standardizedFileURL.path) else { return }
        let keep = Set(selectedURLs)
        node.children = sorted(list).map(PaneNode.init)
        tableView.reloadItem(node, reloadChildren: true)
        // 안쪽에 펼쳐 둔 폴더가 있으면 이어서 펼친다
        for child in node.children ?? [] where expandedPaths.contains(child.item.url.standardizedFileURL.path) {
            tableView.expandItem(child)
        }
        let rows = IndexSet(visibleNodes.enumerated().filter { keep.contains($0.element.item.url) }.map(\.offset))
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
    }

    /// 펼친 폴더마다 변경 감시를 붙이고, 접은 폴더의 감시는 뗀다
    private func syncChildWatchers() {
        for path in childWatchers.keys where !expandedPaths.contains(path) {
            childWatchers[path] = nil
        }
        for path in expandedPaths where childWatchers[path] == nil {
            let watcher = DirectoryWatcher { [weak self] in self?.directoryDidChange() }
            watcher.watch(URL(fileURLWithPath: path, isDirectory: true))
            childWatchers[path] = watcher
        }
    }

    /// 업로드·다운로드 중인 iCloud 항목이 보이는 동안 2초마다 상태를 다시 읽는다.
    /// 동기화가 끝나도 폴더 변경 알림은 오지 않으므로, 이렇게 해야 구름 표시가 사라진다.
    private func scheduleCloudPollIfNeeded() {
        guard !cloudPollScheduled,
              visibleNodes.contains(where: { $0.item.cloudState == .uploading || $0.item.cloudState == .downloading })
        else { return }
        cloudPollScheduled = true
        let generation = loadGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            self.cloudPollScheduled = false
            // 그 사이 다른 폴더로 갔거나 이미 새로 읽었으면 그쪽 결과가 다시 판단한다
            guard generation == self.loadGeneration else { return }
            if self.isEditingName {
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

        ancestorWatchers.removeAll()
        var parent = directory.standardizedFileURL.deletingLastPathComponent()
        while parent.path != "/" && !parent.path.isEmpty {
            let watcher = DirectoryWatcher { [weak self] in self?.ancestorDidMove() }
            watcher.watch(parent, events: DirectoryWatcher.goneOnly)
            ancestorWatchers.append(watcher)
            parent = parent.deletingLastPathComponent()
        }
    }

    /// 상위 폴더가 옮겨지거나 지워지거나 이름이 바뀌었다. 활성 페인인지, myM이 앞에 있는지와 관계없이 처리한다.
    private func ancestorDidMove() {
        watchedURL = nil        // 같은 경로에 새 폴더가 생겼을 수도 있으므로 다음에 읽을 때 새로 지켜본다
        directoryDidChange()    // 없어졌으면 남아 있는 상위 폴더로, 아니면 목록을 새로 읽는다
    }

    private func directoryDidChange() {
        guard !autoRefreshScheduled else { return }
        autoRefreshScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)   // 짧은 시간에 몰린 변경은 한 번에
            guard let self else { return }
            self.autoRefreshScheduled = false
            // FN-05: 보던 폴더가 없어졌으면 남아 있는 가장 가까운 상위 폴더로
            let folder = self.currentURL
            if let parent = folder.nearestExistingIfMissing {
                self.leaveMissingFolder(folder, to: parent)
                return
            }
            if self.isEditingName {   // 이름 편집 중에는 건드리지 않고, 편집이 끝나면 읽는다
                self.refreshAfterEditing = true
                return
            }
            if self.searchQuery != nil { return }          // 검색 결과는 변경마다 다시 찾지 않는다
            self.reload(preserveSelection: true)
        }
    }

    /// FN-05: 보고 있던 폴더가 없어져 남아 있는 상위 폴더로 옮긴다
    private func leaveMissingFolder(_ folder: URL, to parent: URL) {
        guard currentURL == folder else { return }   // 그 사이 이미 다른 곳으로 갔다
        AppLog.write(LF("폴더가 없어져 상위로 이동: %@ → %@", folder.path, parent.path))
        watchedURL = nil
        navigate(to: parent, recordHistory: false)
    }

    /// 보고 있는 폴더가 아직 있는지 백그라운드에서 확인한다
    private func leaveIfFolderMissing() {
        let folder = currentURL
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let parent = folder.nearestExistingIfMissing else { return }
            await self?.leaveMissingFolder(folder, to: parent)
        }
    }

    /// 다른 앱에서 돌아왔을 때. 상위 폴더가 통째로 지워지면 그 안의 폴더에는 변경 알림이 오지 않을 수 있다.
    @objc private func appDidBecomeActive(_ note: Notification) {
        leaveIfFolderMissing()
    }

    /// FN-61: myM에서 폴더 이름을 바꾸면(⌘Z 포함) 그 폴더나 그 안을 보던 페인은 같은 폴더에 머물고 경로만 바뀐다.
    /// 뒤로·앞으로 기록과 펼쳐 둔 폴더도 새 경로로 옮긴다.
    func followRename(from old: URL, to new: URL) {
        let oldPath = old.standardizedFileURL.path, newPath = new.standardizedFileURL.path
        func moved(_ url: URL) -> URL { url.followingRename(from: oldPath, to: newPath) ?? url }
        backStack = backStack.map(moved)
        forwardStack = forwardStack.map(moved)
        let expanded = Set(expandedPaths.map { moved(URL(fileURLWithPath: $0, isDirectory: true)).standardizedFileURL.path })
        if expanded != expandedPaths {
            expandedPaths = expanded
            syncChildWatchers()
        }
        guard let target = currentURL.followingRename(from: oldPath, to: newPath)?.standardizedFileURL else { return }
        currentURL = target
        UserDefaults.standard.set(target.path, forKey: side.defaultsKey)
        RecentLocations.add(target)
        host?.paneDidNavigate(self)   // 윈도우 제목의 경로
        if isEditingName {
            refreshAfterEditing = true
        } else {
            reload()
        }
    }

    private func updateNavigationButtons() {
        backButton?.isEnabled = !backStack.isEmpty || searchQuery != nil
        forwardButton?.isEnabled = !forwardStack.isEmpty
        upButton?.isEnabled = currentURL.path != "/"
    }

    // UI-41
    private func updateStatus() {
        let selectedSet = Set(selectedURLs)
        let selectedItems = shownItems.filter { selectedSet.contains($0.url) }
        var parts = [LF("항목 %@개", "\(roots.count)")]
        if searchQuery != nil {
            parts = [LF("검색 결과 %@개", "\(roots.count)")]
            if searchRunning { parts.append(L("찾는 중…")) }
            if searchTruncated { parts.append(LF("%@개까지만 표시", "\(NameSearch.resultLimit)")) }
        }
        if !selectedItems.isEmpty {
            let bytes = selectedItems.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
            parts.append(LF("선택 %@개 (%@)", "\(selectedItems.count)", "\(Formatters.fileSize(bytes))"))
        }
        if let free = VolumeSpace.free(at: currentURL) {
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
            case "created": result = order(a.created ?? .distantPast, b.created ?? .distantPast)
            case "permissions": result = order((a.mode ?? 0) & 0o777, (b.mode ?? 0) & 0o777)
            case "size": result = order(a.size ?? -1, b.size ?? -1)
            case "kind": result = a.kind.localizedStandardCompare(b.kind)
            case "location":
                result = a.url.deletingLastPathComponent().path
                    .localizedStandardCompare(b.url.deletingLastPathComponent().path)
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
        func resort(_ nodes: [PaneNode]) -> [PaneNode] {
            let byURL = Dictionary(nodes.map { ($0.item.url, $0) }, uniquingKeysWith: { a, _ in a })
            return sorted(nodes.map(\.item)).compactMap { byURL[$0.url] }.map { node in
                if let children = node.children { node.children = resort(children) }
                return node
            }
        }
        roots = resort(roots)
        reloadTree(selecting: keep)
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        resortKeepingSelection()
    }

    @objc private func sortSettingChanged(_ note: Notification) {
        resortKeepingSelection()
    }

    // MARK: - NSOutlineViewDataSource / Delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? PaneNode else { return roots.count }
        return node.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? PaneNode else { return roots[index] }
        return node.children?[index] ?? node
    }

    /// 폴더만 펼칠 수 있다 (패키지는 파일처럼 다룬다, UI-27)
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? PaneNode)?.item.isNavigableFolder == true
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item rowItem: Any) -> NSView? {
        guard let column = tableColumn, let node = rowItem as? PaneNode else { return nil }
        let item = node.item
        let tableView = outlineView

        if column.identifier == Column.name {
            let cell = (tableView.makeView(withIdentifier: Column.name, owner: self) as? IconTextCell)
                ?? IconTextCell(identifier: Column.name, editable: true)
            let size = AppSettings.rowSize
            cell.apply(size)
            let icon = NSWorkspace.shared.icon(forFile: item.url.path)
            icon.size = NSSize(width: size.iconSize, height: size.iconSize)
            cell.imageView?.image = icon
            cell.textField?.stringValue = item.displayName
            cell.textField?.delegate = self
            cell.setBadge(symbol: item.cloudState?.symbolName, toolTip: item.cloudState?.label)
            return cell
        }

        let alignment: NSTextAlignment = column.identifier == Column.size ? .right : .left
        let cell = (tableView.makeView(withIdentifier: column.identifier, owner: self) as? PlainTextCell)
            ?? PlainTextCell(identifier: column.identifier, alignment: alignment)
        cell.apply(AppSettings.rowSize)
        switch column.identifier {
        case Column.date: cell.textField?.stringValue = Formatters.dateString(item.modified)
        case Column.size: cell.textField?.stringValue = item.size.map(Formatters.fileSize) ?? "--"
        case Column.created: cell.textField?.stringValue = Formatters.dateString(item.created)
        case Column.permissions: cell.textField?.stringValue = item.mode.map(Formatters.permissions) ?? "--"
        case Column.kind: cell.textField?.stringValue = item.kind
        case Column.location: cell.textField?.stringValue = locationText(for: item.url)
        default: cell.textField?.stringValue = ""
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        selectionChanged()
    }

    private func selectionChanged() {
        updateStatus()
        host?.pane(self, selectionChanged: selectedURLs)
        reloadQuickLookIfShowing()
    }

    // FN-07: 이름 첫 글자로 이동
    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        (item as? PaneNode)?.item.displayName
    }

    // MARK: - 열기 (FN-40)

    @objc private func tableDoubleClicked(_ sender: Any?) {
        guard tableView.clickedRow >= 0 else { return }
        openSelection(sender)
    }

    @objc func openSelection(_ sender: Any?) {
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        if urls.count == 1, let item = visibleItem(for: urls[0]), item.isNavigableFolder {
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
        if searchQuery != nil { endSearch(); return }   // 검색 중이면 원래 목록으로
        moveInHistory(back: true)
    }

    @objc func goForward(_ sender: Any?) {
        moveInHistory(back: false)
    }

    /// 뒤로·앞으로. 그 사이 없어진 폴더는 건너뛰고 남아 있는 다음 폴더로 간다.
    /// 느린 네트워크 볼륨 때문에 화면이 멈추지 않도록, 있는지는 백그라운드에서 확인한다.
    private func moveInHistory(back: Bool) {
        let stack = back ? backStack : forwardStack
        let from = currentURL
        guard !stack.isEmpty else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let index = stack.lastIndex { !Self.samePath($0, from) && $0.nearestExistingIfMissing == nil }
            let fromIsGone = from.nearestExistingIfMissing != nil
            await self?.finishHistoryMove(back: back, stack: stack, index: index, from: from, fromIsGone: fromIsGone)
        }
    }

    private func finishHistoryMove(back: Bool, stack: [URL], index: Int?, from: URL, fromIsGone: Bool) {
        // 확인하는 사이에 다른 곳으로 갔으면 그만둔다
        guard currentURL == from, (back ? backStack : forwardStack) == stack else { return }
        let rest = index.map { Array(stack[..<$0]) } ?? []
        if back { backStack = rest } else { forwardStack = rest }
        guard let index else {   // 남아 있는 폴더가 하나도 없다
            NSSound.beep()
            updateNavigationButtons()
            return
        }
        let target = stack[index]
        if !fromIsGone {
            if back { forwardStack.append(from) } else { backStack.append(from) }
        }
        // 상위 폴더로 돌아가는 뒤로 가기면 방금 나온 폴더를 골라 둔다
        let select = back && Self.samePath(from.deletingLastPathComponent(), target) ? from : nil
        navigate(to: target, recordHistory: false, select: select)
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

    /// 백그라운드 작업이 끝난 뒤의 새로 고침. 이름을 편집하고 있으면 편집이 끝난 뒤로 미룬다.
    func refreshAfterOperation() {
        if isEditingName {
            refreshAfterEditing = true
        } else {
            reload(preserveSelection: true)
        }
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

    // MARK: - 압축·풀기

    @objc func compressSelection(_ sender: Any?) {
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        ArchiveOperations.compress(urls, window: view.window) { [weak self] created in
            self?.finishArchive(created)
        }
    }

    /// 압축 파일이 있는 폴더에 푼다
    @objc func extractHere(_ sender: Any?) {
        let archives = targetURLs.filter(ArchiveOperations.isExtractable)
        for archive in archives {
            ArchiveOperations.extract([archive], to: archive.deletingLastPathComponent(), window: view.window) { [weak self] created in
                self?.finishArchive(created)
            }
        }
    }

    @objc func extractToOtherPane(_ sender: Any?) {
        guard let destination = host?.otherPane(of: self).currentURL else { return }
        let archives = targetURLs.filter(ArchiveOperations.isExtractable)
        ArchiveOperations.extract(archives, to: destination, window: view.window) { [weak self] _ in
            self?.host?.refreshAllPanes()
        }
    }

    /// 만든 압축 파일이나 푼 항목을 고른 채로 목록을 다시 읽는다
    private func finishArchive(_ created: URL?) {
        host?.refreshAllPanes()
        if let created, contains(created) {
            reload(select: created)
        }
    }

    // UI-27: 패키지(.app 등) 안으로 들어가기
    @objc func showPackageContents(_ sender: Any?) {
        guard let url = targetURLs.first, targetURLs.count == 1,
              visibleItem(for: url)?.isPackage == true else { return }
        navigate(to: url)
    }

    /// ⌘⌫, 툴바, 오른쪽 클릭 메뉴의 삭제. 설정 > 파일 작업의 삭제 방식을 따른다.
    @objc func moveToTrash(_ sender: Any?) {
        if AppSettings.deleteMethod == .permanent {
            deletePermanently(sender)   // 항상 확인한다 (FN-31)
            return
        }
        let urls = targetURLs
        guard !urls.isEmpty else { return }
        guard AppSettings.confirmTrash, let window = view.window else {
            trash(urls)
            return
        }
        let alert = NSAlert()
        alert.messageText = LF("%@개 항목을 휴지통으로 옮길까요?", Formatters.count(urls.count))
        alert.informativeText = urls.prefix(5).map { "• \($0.lastPathComponent)" }.joined(separator: "\n")
            + (urls.count > 5 ? LF("\n외 %@개", "\(urls.count - 5)") : "")
        alert.addButton(withTitle: L("휴지통으로 이동"))
        alert.addButton(withTitle: L("취소"))
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.trash(urls) }
        }
    }

    private func trash(_ urls: [URL]) {
        let nextSelection = neighborURL(afterRemoving: urls)
        let folder = currentURL
        let removed = Set(urls)
        FileOperations.trash(urls, window: view.window) { [weak self] in
            guard let self else { return }
            // 옮기는 사이에 다른 폴더로 가거나 다른 항목을 골랐으면 그 선택을 건드리지 않는다
            if self.currentURL == folder, !self.isEditingName, removed.isSuperset(of: self.selectedURLs) {
                self.reload(select: nextSelection)
            } else {
                self.refreshAfterOperation()
            }
            self.host?.otherPane(of: self).refreshAfterOperation()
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
        let rows = shownItems
        guard let firstSelected = selectedURLs.first,
              let firstRow = rows.firstIndex(where: { $0.url == firstSelected }) else { return nil }
        let after = rows[firstRow...].first { !removedSet.contains($0.url) }
        let before = rows[..<firstRow].last { !removedSet.contains($0.url) }
        return (after ?? before)?.url
    }

    // FN-60: 새 폴더를 만들고 바로 이름 편집
    @objc func newFolder(_ sender: Any?) {
        let url = FileOperations.uniqueURL(for: currentURL.appendingPathComponent(L("새 폴더")))
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            FileUndo.shared.registerCreate([url], name: L("새 폴더"))
            AppLog.write(LF("새 폴더: %@", "\(url.path)"))
            showCreatedAndRename(url)
        } catch {
            FileOperations.showError(LF("폴더를 만들 수 없습니다: %@", "\(FileErrorAdvice.describe(error))"), window: view.window)
        }
    }

    // FN-68: 빈 텍스트 파일을 만들고 바로 이름 편집 (확장자를 뺀 부분이 선택된다)
    @objc func newFile(_ sender: Any?) {
        let url = FileOperations.uniqueURL(for: currentURL.appendingPathComponent(L("새 파일.txt")))
        do {
            try Data().write(to: url, options: .withoutOverwriting)   // 그 사이 같은 이름이 생겨도 덮어쓰지 않는다
            FileUndo.shared.registerCreate([url], name: L("새 파일"))
            AppLog.write(LF("새 파일: %@", url.path))
            showCreatedAndRename(url)
        } catch {
            FileOperations.showError(LF("파일을 만들 수 없습니다: %@", FileErrorAdvice.describe(error)), window: view.window)
        }
    }

    /// 방금 만든 항목을 고르고 이름 편집을 시작한다 (새 폴더, 새 파일)
    private func showCreatedAndRename(_ url: URL) {
        if searchQuery != nil {
            // 검색 결과를 보던 중이면 항목이 만들어진 원래 목록으로 돌아간다
            stopSearch()
            host?.paneDidNavigate(self)
        }
        pendingRenameURL = url
        reload(select: url)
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
           let item = visibleItem(for: only), item.isNavigableFolder {
            folder = item.url
        }
        // 설정 > 터미널에서 고른 앱 (기본 터미널 또는 iTerm)
        guard let terminal = TerminalApp.selectedURL else { NSSound.beep(); return }
        OpenWith.open([folder], with: terminal)
    }

    // MARK: - iCloud Drive

    private var cloudTargets: [URL] {
        let targets = Set(targetURLs)
        return visibleNodes.map(\.item).filter { targets.contains($0.url) && $0.isCloudItem }.map(\.url)
    }

    /// iCloud에만 있는 항목을 이 Mac으로 내려받는다.
    @objc func downloadFromICloud(_ sender: Any?) {
        var errors: [String] = []
        for url in cloudTargets {
            do { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
            catch { errors.append("\(url.lastPathComponent): \(FileErrorAdvice.describe(error))") }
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
            catch { errors.append("\(url.lastPathComponent): \(FileErrorAdvice.describe(error))") }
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
                if !self.isEditingName { self.reload(preserveSelection: true) }
            }
        }
    }

    // MARK: - 이름 변경 (FN-61)

    @objc func renameSelection(_ sender: Any?) {
        beginRename()
    }

    func beginRename() {
        if viewMode == .icon { beginIconRename(); return }
        guard tableView.selectedRowIndexes.count == 1, let row = tableView.selectedRowIndexes.first,
              let rowNode = node(atRow: row),
              let nameColumn = tableView.tableColumns.firstIndex(where: { $0.identifier == Column.name }) else { return }
        tableView.scrollRowToVisible(row)
        // 편집은 화면 이름("다운로드")이 아니라 실제 이름("Downloads")으로 한다
        if let cell = tableView.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? NSTableCellView {
            cell.textField?.stringValue = rowNode.item.name
        }
        tableView.editColumn(nameColumn, row: row, with: nil, select: true)

        // 확장자를 뺀 부분만 선택
        guard let cell = tableView.view(atColumn: nameColumn, row: row, makeIfNecessary: false) as? NSTableCellView,
              let editor = cell.textField?.currentEditor() else { return }
        let item = rowNode.item
        let name = item.name as NSString
        let ext = item.sortsAsFolder ? "" : name.pathExtension
        let length = ext.isEmpty ? name.length : name.length - (ext as NSString).length - 1
        editor.selectedRange = NSRange(location: 0, length: max(0, length))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // Esc: 편집 취소
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if let field = control as? NSTextField, let url = iconRenameURL, field.isEditable,
               let item = roots.first(where: { $0.item.url == url })?.item {
                _ = field.abortEditing()
                field.stringValue = item.displayName
                finishIconRename(field)
                view.window?.makeFirstResponder(focusView)
                if refreshAfterEditing {
                    refreshAfterEditing = false
                    reload(preserveSelection: true)
                }
                return true
            }
            let row = tableView.row(for: control)
            if let node = node(atRow: row), let field = control as? NSTextField {
                field.stringValue = node.item.displayName
            }
            view.window?.makeFirstResponder(focusView)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let item: FileItem
        if let url = iconRenameURL, field.isEditable,
           let found = roots.first(where: { $0.item.url == url })?.item {
            item = found
            finishIconRename(field)
        } else {
            let row = tableView.row(for: field)
            guard let found = node(atRow: row)?.item else { return }
            item = found
        }
        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)

        defer { view.window?.makeFirstResponder(focusView) }
        let refresh = refreshAfterEditing
        refreshAfterEditing = false
        guard newName != item.name, newName != item.displayName else {
            field.stringValue = item.displayName
            if refresh { reload(preserveSelection: true) }
            return
        }
        guard !newName.isEmpty, !newName.contains("/"), newName != ".", newName != ".." else {
            field.stringValue = item.displayName
            NSSound.beep()
            if refresh { reload(preserveSelection: true) }
            return
        }
        if !renameItem(item.url, to: newName) {
            field.stringValue = item.displayName
            if refresh { reload(preserveSelection: true) }
        }
    }

    /// 이 페인이 보고 있는 폴더나 펼쳐 둔 하위 폴더에 있는 항목인가
    func contains(_ url: URL) -> Bool {
        if searchQuery != nil {
            return url.standardizedFileURL.path.hasPrefix(Self.childPrefix(of: currentURL))
        }
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        return parent == currentURL.standardizedFileURL.path || expandedPaths.contains(parent)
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
            // 그 폴더를 보거나 펼쳐 둔 페인은 새 경로를 따라간다
            for pane in [self, host?.otherPane(of: self)].compactMap({ $0 }) {
                pane.followRename(from: url, to: destination)
            }
            if contains(url) { reload(select: destination) }
            if let other = host?.otherPane(of: self), other.contains(url) {
                other.reload(preserveSelection: true)
            }
            return true
        } catch {
            FileOperations.showError(LF("이름을 바꿀 수 없습니다: %@", "\(FileErrorAdvice.describe(error))"), window: view.window)
            return false
        }
    }

    // MARK: - 드래그 앤 드롭 (FN-11)

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? PaneNode)?.item.url as NSURL?
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let target = dropTarget(item: item, childIndex: index)
        // 폴더 위에 놓으면 그 폴더로, 펼친 폴더의 항목 사이면 그 폴더로, 그 밖에는 보고 있는 폴더 전체로
        outlineView.setDropItem(target.node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        let destination = target.url
        let urls = Self.fileURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        let destPath = destination.standardizedFileURL.path
        if urls.contains(where: { $0.standardizedFileURL.path == destPath }) { return [] }
        if urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL.path == destPath }) { return [] }
        return dragOperation(for: urls, to: destination, info: info)
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        let destination = dropTarget(item: item, childIndex: index).url
        let urls = Self.fileURLs(from: info.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        let operation = dragOperation(for: urls, to: destination, info: info)
        FileOperations.transfer(urls, to: destination, mode: operation == .copy ? .copy : .move,
                                window: view.window) { [weak self] in
            self?.host?.refreshAllPanes()
        }
        return true
    }

    /// 놓을 곳: 폴더 줄이면 그 폴더, 파일 줄이면 그 파일이 든 폴더(펼친 하위 폴더 또는 보고 있는 폴더)
    private func dropTarget(item: Any?, childIndex: Int) -> (node: PaneNode?, url: URL) {
        guard var node = item as? PaneNode else { return (nil, currentURL) }
        if !node.item.isNavigableFolder {
            guard let parent = tableView.parent(forItem: node) as? PaneNode else { return (nil, currentURL) }
            node = parent
        }
        let url = node.item.isSymlink ? node.item.url.resolvingSymlinksInPath() : node.item.url
        return (node, url)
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
        let clicked = clickedURL
        if let clicked, !selectedURLs.contains(clicked) {
            selectURLs([clicked], scroll: false)
        }

        if clicked == nil {
            // 빈 영역
            menu.addItem(menuItem(L("새 폴더"), #selector(newFolder(_:))))
            menu.addItem(menuItem(L("새 파일"), #selector(newFile(_:))))
            menu.addItem(menuItem(L("붙여넣기"), #selector(paste(_:))))
            menu.addItem(.separator())
            let hidden = menuItem(L("숨김 파일 표시"), #selector(toggleHiddenFiles(_:)))
            hidden.state = showHidden ? .on : .off
            menu.addItem(hidden)
            let options = NSMenuItem(title: L("보기 옵션"), action: nil, keyEquivalent: "")
            options.submenu = viewOptionsMenu()
            menu.addItem(options)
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
        if urls.count == 1, visibleItem(for: urls[0])?.isPackage == true {
            menu.addItem(menuItem(L("패키지 내용 보기"), #selector(showPackageContents(_:))))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem(L("압축"), #selector(compressSelection(_:))))
        if urls.contains(where: ArchiveOperations.isExtractable) {
            menu.addItem(menuItem(L("여기에 풀기"), #selector(extractHere(_:))))
            menu.addItem(menuItem(L("다른 페인에 풀기"), #selector(extractToOtherPane(_:))))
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
        menu.addItem(menuItem(L("정보 보기"), #selector(showInfo(_:))))
        menu.addItem(menuItem(L("경로 복사"), #selector(copyPathToClipboard(_:))))
        menu.addItem(menuItem(L("Finder에서 보기"), #selector(revealInFinder(_:))))
        menu.addItem(menuItem(L("터미널에서 열기"), #selector(openInTerminal(_:))))

        // 4.8: 태그 ▸, 공유 ▸ (서비스 ▸는 macOS가 이 메뉴 끝에 붙인다)
        menu.addItem(.separator())
        let tags = NSMenuItem(title: L("태그"), action: nil, keyEquivalent: "")
        tags.submenu = tagMenu(for: urls)
        menu.addItem(tags)
        let share = NSSharingServicePicker(items: urls.map { $0 as NSURL }).standardShareMenuItem
        share.title = L("공유")
        menu.addItem(share)
    }

    /// 4.8 빈 영역 메뉴의 "보기 옵션 ▸": 보기 방식, 정렬, 지금 보기에서 쓸 수 있는 선택 항목.
    /// 체크 표시는 validateMenuItem에서 정한다.
    private func viewOptionsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(menuItem(L("목록으로 보기"), #selector(showAsList(_:))))
        menu.addItem(menuItem(L("아이콘으로 보기"), #selector(showAsIcons(_:))))
        menu.addItem(.separator())
        let sort = NSMenuItem(title: L("정렬 기준"), action: nil, keyEquivalent: "")
        let sortMenu = NSMenu()
        for (title, key) in Self.sortChoices {
            let item = menuItem(title, #selector(sortByKey(_:)))
            item.representedObject = key
            sortMenu.addItem(item)
        }
        sort.submenu = sortMenu
        menu.addItem(sort)
        menu.addItem(menuItem(L("폴더를 항상 위에 정렬"), #selector(toggleFoldersFirst(_:))))
        menu.addItem(.separator())
        if viewMode == .icon {
            menu.addItem(menuItem(L("아이콘 크게"), #selector(biggerIcons(_:))))
            menu.addItem(menuItem(L("아이콘 작게"), #selector(smallerIcons(_:))))
            menu.addItem(menuItem(L("항목 정보 보기"), #selector(toggleIconItemInfo(_:))))
        } else {
            for item in optionalColumnItems() { menu.addItem(item) }
        }
        return menu
    }

    static var sortChoices: [(String, String)] {
        [(L("이름"), "name"), (L("크기"), "size"), (L("수정일"), "date"), (L("생성일"), "created"), (L("종류"), "kind")]
    }

    @objc func toggleFoldersFirst(_ sender: Any?) {
        AppSettings.foldersFirst.toggle()
    }

    // MARK: - 정보 보기 · 태그 (4.8)

    /// ⌘I: 인스펙터를 펼치고 강조한다
    @objc func showInfo(_ sender: Any?) {
        host?.showInfo(for: self)
    }

    /// Finder의 기본 태그(색깔)와 고른 항목에 이미 붙은 태그. 모두에 붙은 태그는 체크 표시.
    private func tagMenu(for urls: [URL]) -> NSMenu {
        let menu = NSMenu()
        let current = urls.map { Set((try? $0.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []) }
        let common = current.dropFirst().reduce(current.first ?? []) { $0.intersection($1) }
        let any = current.reduce(Set<String>()) { $0.union($1) }

        // NSWorkspace.fileLabels: 0번은 "없음", 1~7번이 빨강·주황… 같은 Finder 색깔 태그
        let labels = Array(NSWorkspace.shared.fileLabels.dropFirst())
        let colors = Array(NSWorkspace.shared.fileLabelColors.dropFirst())
        var names = labels
        names += any.subtracting(labels).sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        for (index, name) in names.enumerated() {
            let item = NSMenuItem(title: name, action: #selector(toggleTag(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = name
            item.state = common.contains(name) ? .on : (any.contains(name) ? .mixed : .off)
            if index < colors.count {
                item.image = Self.dot(colors[index])
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(menuItem(L("태그 편집…"), #selector(editTags(_:))))
        return menu
    }

    private static func dot(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    /// 고른 항목 모두에 태그를 붙인다. 이미 모두에 붙어 있으면 뗀다.
    @objc private func toggleTag(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? String else { return }
        let urls = targetURLs
        let removing = sender.state == .on
        var errors: [String] = []
        for url in urls {
            var tags = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
            if removing {
                tags.removeAll { $0 == tag }
            } else if !tags.contains(tag) {
                tags.append(tag)
            } else {
                continue
            }
            do { try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey) }
            catch { errors.append("\(url.lastPathComponent): \(FileErrorAdvice.describe(error))") }
        }
        let changed = "\(urls.count - errors.count)"
        AppLog.write(removing ? LF("태그 떼기: %@ — %@개", "\(tag)", changed) : LF("태그 붙이기: %@ — %@개", "\(tag)", changed))
        if !errors.isEmpty {
            FileOperations.showErrors(title: L("태그를 바꾸지 못한 항목이 있습니다"), errors, window: view.window)
        }
        host?.pane(self, selectionChanged: selectedURLs)   // 인스펙터의 태그 칸도 새로
    }

    /// 다른 이름의 태그는 인스펙터의 태그 칸에서 쓴다
    @objc private func editTags(_ sender: Any?) {
        host?.showInfo(for: self)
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
        case #selector(moveToTrash(_:)):
            menuItem.title = AppSettings.deleteMethod == .permanent ? L("영구 삭제…") : L("휴지통으로 이동")
            return !targetURLs.isEmpty
        case #selector(toggleFoldersFirst(_:)):
            menuItem.state = AppSettings.foldersFirst ? .on : .off
            return true
        case #selector(toggleOptionalColumn(_:)):
            let name = menuItem.representedObject as? String ?? ""
            menuItem.state = AppSettings.optionalColumns.contains(name) ? .on : .off
            return viewMode == .list
        case #selector(openSelection(_:)), #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)),
             #selector(deletePermanently(_:)), #selector(copy(_:)),
             #selector(copyPathToClipboard(_:)), #selector(duplicateSelection(_:)),
             #selector(makeAlias(_:)), #selector(makeSymlink(_:)), #selector(quickLookSelection(_:)),
             #selector(compressSelection(_:)):
            return !targetURLs.isEmpty
        case #selector(showInfo(_:)):
            return !targetURLs.isEmpty
        case #selector(extractHere(_:)), #selector(extractToOtherPane(_:)):
            return targetURLs.contains(where: ArchiveOperations.isExtractable)
        case #selector(showPackageContents(_:)):
            let urls = targetURLs
            return urls.count == 1 && visibleItem(for: urls[0])?.isPackage == true
        case #selector(renameSelection(_:)):
            return selectedURLs.count == 1
        case #selector(showAsList(_:)):
            menuItem.state = viewMode == .list ? .on : .off
            return true
        case #selector(showAsIcons(_:)):
            menuItem.state = viewMode == .icon ? .on : .off
            return true
        case #selector(toggleIconItemInfo(_:)):
            menuItem.state = AppSettings.showIconItemInfo ? .on : .off
            return true
        case #selector(biggerIcons(_:)), #selector(smallerIcons(_:)):
            return viewMode == .icon
        case #selector(sortByKey(_:)):
            let key = menuItem.representedObject as? String
            menuItem.state = tableView.sortDescriptors.first?.key == key ? .on : .off
            return true
        case #selector(paste(_:)), #selector(pasteAsMove(_:)):
            return !Self.fileURLs(from: NSPasteboard.general).isEmpty
        default:
            return true
        }
    }
}

// MARK: - 서비스 메뉴 (4.8)

extension PaneTableView: NSServicesMenuRequestor {
    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let urls = pane?.selectedURLs, !urls.isEmpty else { return false }
        pboard.clearContents()
        return pboard.writeObjects(urls.map { $0 as NSURL })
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
            case 123, 124, 125, 126:   // ←, →, ↓, ↑
                focusView.keyDown(with: event)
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

// MARK: - 아이콘 보기 (UI-28)

extension FilePaneViewController {
    /// 지금 폴더를 어떤 보기로 여는가: 아이콘 보기로 바꾼 폴더만 아이콘, 나머지는 항상 목록
    fileprivate var folderViewMode: PaneViewMode {
        IconFolderStore.shared.contains(currentURL) ? .icon : .list
    }

    fileprivate func configureCollection() {
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 10
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        collectionView.collectionViewLayout = layout
        collectionView.pane = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.controlBackgroundColor]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(IconItem.self, forItemWithIdentifier: IconItem.identifier)
        collectionView.menu = tableView.menu
        collectionView.registerForDraggedTypes([.fileURL])
        collectionView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        collectionView.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        collectionView.setAccessibilityLabel(side == .left ? L("왼쪽 페인 아이콘 보기") : L("오른쪽 페인 아이콘 보기"))
        updateIconLayout()
    }

    /// 아이콘 크기·글자 크기·항목 정보에 맞춰 칸 크기를 정한다
    fileprivate func updateIconLayout() {
        guard let layout = collectionView.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        let size = AppSettings.iconSize
        let font = AppSettings.rowSize.fontSize
        let nameHeight = ceil(font * 1.25) * 2 + 2
        let infoHeight = (AppSettings.showIconItemInfo || searchQuery != nil) ? ceil(font * 1.2) : 0
        layout.itemSize = NSSize(width: max(size + 28, 90), height: size + 10 + nameHeight + infoHeight)
        iconSizeSlider.doubleValue = Double(size)
    }

    // MARK: 보기 전환

    /// 사용자가 보기를 골랐을 때. 이 폴더의 보기로 기억하고, 같은 폴더를 보는 다른 페인도 함께 바뀐다.
    func chooseViewMode(_ mode: PaneViewMode) {
        if mode != folderViewMode {
            AppLog.write(LF("보기 변경: %@ — %@", mode == .icon ? L("아이콘") : L("목록"), currentURL.path))
            IconFolderStore.shared.set(currentURL, icon: mode == .icon)   // iconFoldersChanged로 화면이 바뀐다
        }
        view.window?.makeFirstResponder(focusView)
    }

    /// 아이콘 보기로 여는 폴더 목록이 바뀌었을 때 (이 페인, 다른 페인, 설정 창의 기록 지우기)
    @objc fileprivate func iconFoldersChanged(_ note: Notification) {
        let mode = folderViewMode
        guard mode != viewMode else {
            host?.paneViewModeChanged(self)
            return
        }
        let keep = Set(selectedURLs)
        applyViewMode(mode)
        reloadTree(selecting: [])
        selectURLs(keep, scroll: true)
        selectionChanged()
    }

    /// 화면에 보이는 목록만 바꾼다. 내용과 선택은 부른 쪽에서 채운다.
    fileprivate func applyViewMode(_ mode: PaneViewMode) {
        guard mode != viewMode else { return }
        let hadFocus = view.window?.firstResponder === focusView
        viewMode = mode
        scrollView.isHidden = mode == .icon
        iconScrollView.isHidden = mode == .list
        iconSizeSlider.isHidden = mode == .list
        if mode == .icon { updateIconLayout() }
        if hadFocus { view.window?.makeFirstResponder(focusView) }
        host?.paneViewModeChanged(self)
    }

    /// 아이콘 크기나 항목 정보 보기가 바뀌었을 때
    @objc fileprivate func iconViewSettingsChanged(_ note: Notification) {
        updateIconLayout()
        guard viewMode == .icon else { return }
        let keep = Set(selectedURLs)
        collectionView.reloadData()
        selectURLs(keep, scroll: false)
    }

    @objc func showAsList(_ sender: Any?) { chooseViewMode(.list) }
    @objc func showAsIcons(_ sender: Any?) { chooseViewMode(.icon) }

    @objc func biggerIcons(_ sender: Any?) { AppSettings.iconSize = AppSettings.iconSize + 16 }
    @objc func smallerIcons(_ sender: Any?) { AppSettings.iconSize = AppSettings.iconSize - 16 }

    @objc fileprivate func iconSizeSliderChanged(_ sender: NSSlider) {
        AppSettings.iconSize = CGFloat(sender.doubleValue.rounded())
    }

    @objc func toggleIconItemInfo(_ sender: Any?) {
        AppSettings.showIconItemInfo.toggle()
    }

    /// 보기 > 정렬 기준. 같은 기준을 다시 고르면 순서를 뒤집는다.
    @objc func sortByKey(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let current = tableView.sortDescriptors.first
        let ascending = current?.key == key ? !(current?.ascending ?? true) : true
        tableView.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
    }

    // MARK: 키보드 (목록·아이콘 공통)

    func handleListKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 48:        // Tab: 활성 페인 전환
            switchToOtherPane()
        case 36, 76:    // Return: 이름 변경 (FN-61)
            beginRename()
        case 120:       // F2: 이름 변경
            beginRename()
        case 49 where event.modifierFlags.intersection([.command, .option, .control]).isEmpty:
            toggleQuickLook()   // Space: Quick Look 전체 창 (FN-51)
        case 53 where searchQuery != nil:
            endSearch()         // Esc: 검색을 끝내고 원래 목록으로
        default:
            return false
        }
        return true
    }

    /// 아이콘 보기에서 입력한 글자로 시작하는 첫 항목을 고른다
    func selectItem(startingWith prefix: String) {
        guard let found = roots.first(where: {
            $0.item.displayName.range(of: prefix, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }) else { NSSound.beep(); return }
        selectURLs([found.item.url], scroll: true)
        selectionChanged()
    }

    // MARK: 이름 변경 (아이콘)

    fileprivate func beginIconRename(retry: Bool = true) {
        let urls = selectedURLs
        guard urls.count == 1, let index = roots.firstIndex(where: { $0.item.url == urls[0] }) else { return }
        let path = IndexPath(item: index, section: 0)
        collectionView.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
        collectionView.layoutSubtreeIfNeeded()
        guard let cell = collectionView.item(at: path) as? IconItem else {
            // 목록을 막 다시 그린 직후에는 칸이 아직 없을 수 있다: 한 번만 다시 해 본다
            if retry {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.beginIconRename(retry: false) }
                }
            }
            return
        }
        let item = roots[index].item
        let field = cell.nameField
        iconRenameURL = item.url
        field.stringValue = item.name   // 화면 이름이 아니라 실제 이름으로 편집
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.textColor = .labelColor
        field.delegate = self
        view.window?.makeFirstResponder(field)
        if let editor = field.currentEditor() {
            let name = item.name as NSString
            let ext = item.sortsAsFolder ? "" : name.pathExtension
            let length = ext.isEmpty ? name.length : name.length - (ext as NSString).length - 1
            editor.selectedRange = NSRange(location: 0, length: max(0, length))
        }
    }

    fileprivate func finishIconRename(_ field: NSTextField) {
        iconRenameURL = nil
        field.isEditable = false
        field.isSelectable = false
        // 선택 색으로 되돌린다
        for case let cell as IconItem in collectionView.visibleItems() where cell.nameField === field {
            cell.updateSelection()
        }
    }

    // MARK: NSCollectionViewDataSource / Delegate

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        viewMode == .icon ? roots.count : 0
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: IconItem.identifier, for: indexPath)
        guard let iconCell = cell as? IconItem, indexPath.item < roots.count else { return cell }
        let file = roots[indexPath.item].item
        let size = AppSettings.iconSize
        iconCell.apply(iconSize: size, fontSize: AppSettings.rowSize.fontSize)
        iconCell.fileURL = file.url
        iconCell.nameField.stringValue = file.displayName
        iconCell.nameField.toolTip = file.displayName
        iconCell.badgeView.image = file.cloudState.flatMap { NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: $0.label) }
        iconCell.view.setAccessibilityLabel(file.displayName)

        // 썸네일: 먼저 일반 아이콘을 보여 주고, Quick Look 썸네일이 오면 바꾼다
        if let cached = IconImages.cached(file, size: size) {
            iconCell.iconView.image = cached
        } else {
            let icon = NSWorkspace.shared.icon(forFile: file.url.path)
            icon.size = NSSize(width: size, height: size)
            iconCell.iconView.image = icon
            if IconImages.wantsThumbnail(file) {
                let request = IconImages.request(for: file, size: size, scale: view.window?.backingScaleFactor ?? 2)
                iconCell.thumbnailRequest = request
                let url = file.url
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak iconCell] representation, _ in
                    guard let image = representation?.nsImage else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            IconImages.store(image, for: file, size: size)
                            if iconCell?.fileURL == url { iconCell?.iconView.image = image }
                        }
                    }
                }
            }
        }

        // 이름 아래 줄: 검색 결과면 위치, 아니면 "항목 정보 보기"가 켜져 있을 때만
        iconCell.infoField.stringValue = ""
        if searchQuery != nil {
            iconCell.infoField.textColor = .secondaryLabelColor
            iconCell.infoField.stringValue = locationText(for: file.url)
        } else if AppSettings.showIconItemInfo {
            iconCell.infoField.textColor = .systemBlue
            let url = file.url
            let hidden = AppSettings.showHiddenFiles
            iconCell.infoTask = Task { [weak iconCell] in
                let text = await IconItemInfo.compute(for: file, showHidden: hidden)
                guard !Task.isCancelled, iconCell?.fileURL == url else { return }
                iconCell?.infoField.stringValue = text ?? ""
            }
        }
        return iconCell
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        selectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        selectionChanged()
    }

    // 드래그 앤 드롭 (FN-11)
    func collectionView(_ collectionView: NSCollectionView,
                        pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        indexPath.item < roots.count ? roots[indexPath.item].item.url as NSURL : nil
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let destination = iconDropDestination(index: proposedDropIndexPath.pointee.item,
                                              operation: proposedDropOperation.pointee)
        if destination == currentURL { proposedDropOperation.pointee = .before }
        let urls = Self.fileURLs(from: draggingInfo.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        let destPath = destination.standardizedFileURL.path
        if urls.contains(where: { $0.standardizedFileURL.path == destPath }) { return [] }
        if urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL.path == destPath }) { return [] }
        return dragOperation(for: urls, to: destination, info: draggingInfo)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        let destination = iconDropDestination(index: indexPath.item, operation: dropOperation)
        let urls = Self.fileURLs(from: draggingInfo.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        let operation = dragOperation(for: urls, to: destination, info: draggingInfo)
        FileOperations.transfer(urls, to: destination, mode: operation == .copy ? .copy : .move,
                                window: view.window) { [weak self] in
            self?.host?.refreshAllPanes()
        }
        return true
    }

    /// 폴더 아이콘 위에 놓으면 그 폴더, 그 밖에는 보고 있는 폴더
    private func iconDropDestination(index: Int, operation: NSCollectionView.DropOperation) -> URL {
        if operation == .on, index >= 0, index < roots.count, roots[index].item.isNavigableFolder {
            let item = roots[index].item
            return item.isSymlink ? item.url.resolvingSymlinksInPath() : item.url
        }
        return currentURL
    }
}
