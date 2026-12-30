import AppKit

/// 두 페인과 인스펙터를 묶어 주는 쪽. 페인은 이 프로토콜로만 바깥과 이야기한다.
@MainActor
protocol PaneHost: AnyObject {
    func paneDidBecomeActive(_ pane: FilePaneViewController)
    func pane(_ pane: FilePaneViewController, selectionChanged urls: [URL])
    func paneDidNavigate(_ pane: FilePaneViewController)
    func otherPane(of pane: FilePaneViewController) -> FilePaneViewController
    func switchActivePane(from pane: FilePaneViewController)
    func refreshAllPanes()
    func showInfo(for pane: FilePaneViewController)
    func paneViewModeChanged(_ pane: FilePaneViewController)
}

enum PaneSide: String {
    case left, right
    var defaultsKey: String { "pane.\(rawValue).path" }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate, PaneHost {
    static let frameAutosaveName = "MainWindow"
    static let defaultContentSize = NSSize(width: 1280, height: 780)   // UI-06 기본 배치 기준
    static let minimumSize = NSSize(width: 1000, height: 600)          // UI-05

    let sidebar: SidebarViewController
    let leftPane: FilePaneViewController
    let rightPane: FilePaneViewController
    let inspector: InspectorViewController
    let splitController: MainSplitViewController
    private(set) var activePane: FilePaneViewController

    init() {
        let sidebarVC = SidebarViewController()
        let inspectorVC = InspectorViewController()
        let left = FilePaneViewController(side: .left, initialURL: Self.startURL(for: .left))
        let right = FilePaneViewController(side: .right, initialURL: Self.startURL(for: .right))
        sidebar = sidebarVC
        inspector = inspectorVC
        leftPane = left
        rightPane = right
        activePane = left
        splitController = MainSplitViewController(sidebar: sidebarVC, left: left, right: right, inspector: inspectorVC)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "myM"
        window.minSize = Self.minimumSize
        window.tabbingMode = .disallowed      // UI-01 단일 윈도우
        window.isReleasedWhenClosed = false

        super.init(window: window)

        window.delegate = self
        leftPane.host = self
        rightPane.host = self
        splitController.router = self
        sidebar.onSelect = { [weak self] url in
            self?.activePane.navigate(to: url)
            self?.focusActivePane()
        }
        sidebar.onEject = { [weak self] url in self?.eject(url) }

        window.contentViewController = splitController
        window.setContentSize(Self.defaultContentSize)

        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        // UI-07: 저장된 위치·크기가 있으면 복원
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)

        if !MainSplitViewController.hasSavedDividerPositions {
            Task { @MainActor [weak self] in
                self?.splitController.applyDefaultDividerPositions()
            }
        }

        leftPane.setActive(true)
        updateWindowTitle()

        // FN-33: 실행 취소로 파일이 바뀌면 두 페인을 새로 읽는다
        FileUndo.shared.onChange = { [weak self] in self?.refreshAllPanes() }
        FileUndo.shared.onRename = { [weak self] old, new in
            guard let self else { return }
            for pane in [self.leftPane, self.rightPane] { pane.followRename(from: old, to: new) }
        }
        // UI-42: 툴바 진행 표시
        TransferCenter.shared.onChange = { [weak self] in self?.updateTransferIndicator() }
        // 3.6: 삭제 방식을 바꾸면 툴바 단추의 이름도 바뀐다
        NotificationCenter.default.addObserver(self, selector: #selector(deleteMethodChanged(_:)),
                                               name: AppSettings.deleteMethodChanged, object: nil)
        // FN-55: 인스펙터에서 이름·태그를 바꾸면
        inspector.onRename = { [weak self] url, newName in
            guard let self else { return false }
            let pane = self.leftPane.contains(url) ? self.leftPane : (self.rightPane.contains(url) ? self.rightPane : self.activePane)
            return pane.renameItem(url, to: newName)
        }
        inspector.onChanged = { [weak self] in self?.refreshAllPanes() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - 실행 취소 관리자 (FN-33)

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        FileUndo.shared.manager
    }

    // FN-24: 작업 중에 창을 닫으면 종료 확인으로 넘긴다 (창만 닫히고 작업이 남는 일이 없도록)
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if TransferCenter.shared.hasActiveJobs {
            NSApp.terminate(nil)
            return false
        }
        return true
    }

    /// 설정 > 일반 > 시작 위치에 따라 페인의 첫 폴더를 정한다.
    private static func startURL(for side: PaneSide) -> URL {
        if AppSettings.startLocation == .lastUsed,
           let path = UserDefaults.standard.string(forKey: side.defaultsKey) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return AppSettings.startFolder
    }

    func focusActivePane() {
        window?.makeFirstResponder(activePane.focusView)
    }

    private func updateWindowTitle() {
        window?.title = FileManager.default.displayName(atPath: activePane.currentURL.path)
        if let query = activePane.searchQuery {
            window?.subtitle = LF("\"%@\" 검색 — %@", "\(query)", "\(activePane.currentURL.path)")
        } else {
            window?.subtitle = activePane.currentURL.path
        }
    }

    // MARK: - 레이아웃 초기화 (설정 창)

    func resetLayout() {
        guard let window else { return }
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(Self.frameAutosaveName)")
        MainSplitViewController.clearSavedDividerPositions()

        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        let screen = window.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let contentRect = NSRect(origin: .zero, size: Self.defaultContentSize)
            var frameSize = window.frameRect(forContentRect: contentRect).size
            frameSize.width = min(frameSize.width, visible.width)
            frameSize.height = min(frameSize.height, visible.height)
            let frame = NSRect(
                x: visible.midX - frameSize.width / 2,
                y: visible.midY - frameSize.height / 2,
                width: frameSize.width,
                height: frameSize.height
            )
            window.setFrame(frame, display: true, animate: false)
        }
        AppSettings.iconSize = AppSettings.defaultIconSize
        splitController.showAllColumns()
        splitController.applyDefaultDividerPositions()
        window.saveFrame(usingName: Self.frameAutosaveName)
    }

    // MARK: - 창 단위 명령 (메뉴·툴바에서 호출)

    @objc func swapPanes(_ sender: Any?) {
        let leftURL = leftPane.currentURL
        leftPane.navigate(to: rightPane.currentURL)
        rightPane.navigate(to: leftURL)
    }

    @objc func syncOtherPane(_ sender: Any?) {
        otherPane(of: activePane).navigate(to: activePane.currentURL)
    }

    private lazy var connectServerController: ConnectServerController = {
        let c = ConnectServerController()
        c.onConnected = { [weak self] mountURL in
            guard let self else { return }
            self.activePane.navigate(to: mountURL)   // 연결되면 활성 페인이 서버로 이동
            self.focusActivePane()
        }
        return c
    }()

    /// 이동 > 서버에 연결… (⌘K): SMB 공유 폴더를 마운트한다.
    @objc func connectToServer(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        connectServerController.present(over: window)
    }

    /// 파일 > 추출 (⌘E, FN-64): 활성 페인이 보고 있는 외장·네트워크 볼륨을 꺼낸다.
    @objc func ejectVolume(_ sender: Any?) {
        guard let volume = ejectableVolume(containing: activePane.currentURL) else {
            NSSound.beep()
            return
        }
        eject(volume)
    }

    /// 볼륨을 꺼낸다 (⌘E, 사이드바의 추출 단추와 오른쪽 클릭 메뉴)
    private func eject(_ volume: URL) {
        // 그 볼륨을 보고 있는 페인은 먼저 홈 폴더로 옮긴다
        let home = FileManager.default.homeDirectoryForCurrentUser
        for pane in [leftPane, rightPane] where pane.currentURL.isInside(volume) {
            pane.navigate(to: home)
        }
        let name = FileManager.default.displayName(atPath: volume.path)
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
            AppLog.write(LF("볼륨 추출: %@", "\(volume.path)"))
        } catch {
            FileOperations.showError(LF("\"%@\"을(를) 추출할 수 없습니다: %@", "\(name)", "\(FileErrorAdvice.describe(error))"), window: window)
        }
    }

    private func ejectableVolume(containing url: URL) -> URL? {
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey, .volumeIsRootFileSystemKey]
        guard let v = try? url.resourceValues(forKeys: keys), let volume = v.volume,
              v.volumeIsRootFileSystem != true else { return nil }
        let ejectable = (v.volumeIsEjectable ?? false) || (v.volumeIsRemovable ?? false) || !(v.volumeIsLocal ?? true)
        return ejectable ? volume : nil
    }

    /// 툴바의 진행 표시를 누르면 작업 창을 띄운다
    @objc func showTransfers(_ sender: Any?) {
        TransferCenter.shared.showPanel(near: window)
    }

    /// 파일 > 즐겨찾기 추가: 활성 페인의 현재 폴더를 사이드바 즐겨찾기에 넣는다.
    @objc func addToFavorites(_ sender: Any?) {
        let url = activePane.currentURL
        if sidebar.isFavorite(url) {
            FileOperations.showError(LF("\"%@\" 폴더는 이미 즐겨찾기에 있습니다.", "\(FileManager.default.displayName(atPath: url.path))"), window: window)
            return
        }
        FavoritesStore.add(url)
    }

    // MARK: - PaneHost

    func paneDidBecomeActive(_ pane: FilePaneViewController) {
        guard pane !== activePane else { return }
        activePane.setActive(false)
        activePane = pane
        pane.setActive(true)
        inspector.show(pane.selectedURLs)
        updateWindowTitle()
        syncSearchField()
        updateViewModeControl()
    }

    func pane(_ pane: FilePaneViewController, selectionChanged urls: [URL]) {
        if pane === activePane {
            inspector.show(urls)
        }
    }

    func paneDidNavigate(_ pane: FilePaneViewController) {
        if pane === activePane {
            updateWindowTitle()
            syncSearchField()
        }
    }

    /// 4.8 정보 보기 (⌘I): 인스펙터를 펼치고 잠깐 강조해 눈길을 끈다
    func showInfo(for pane: FilePaneViewController) {
        paneDidBecomeActive(pane)
        splitController.revealInspector()
        inspector.show(pane.selectedURLs)
        inspector.flash()
    }

    func otherPane(of pane: FilePaneViewController) -> FilePaneViewController {
        pane === leftPane ? rightPane : leftPane
    }

    func switchActivePane(from pane: FilePaneViewController) {
        window?.makeFirstResponder(otherPane(of: pane).focusView)
    }

    func refreshAllPanes() {
        leftPane.refreshAfterOperation()
        rightPane.refreshAfterOperation()
    }

    // MARK: - 툴바 (UI-40)

    private enum ToolbarID {
        static let back = NSToolbarItem.Identifier("back")
        static let forward = NSToolbarItem.Identifier("forward")
        static let newFolder = NSToolbarItem.Identifier("newFolder")
        static let copy = NSToolbarItem.Identifier("copyToOther")
        static let move = NSToolbarItem.Identifier("moveToOther")
        static let trash = NSToolbarItem.Identifier("trash")
        static let hidden = NSToolbarItem.Identifier("hidden")
        static let progress = NSToolbarItem.Identifier("transferProgress")
        static let search = NSToolbarItem.Identifier("search")
        static let viewMode = NSToolbarItem.Identifier("viewMode")
    }

    /// 검색 칸 (⌘F). 활성 페인의 폴더 아래 전체에서 이름으로 찾는다. Return으로 시작, 비우거나 Esc로 끝.
    private lazy var searchItem: NSSearchToolbarItem = {
        let item = NSSearchToolbarItem(itemIdentifier: ToolbarID.search)
        item.label = L("검색")
        item.paletteLabel = L("검색")
        item.toolTip = L("이 폴더와 하위 폴더에서 이름으로 찾기 (⌘F)")
        let field = item.searchField
        field.placeholderString = L("이름으로 찾기")
        field.sendsWholeSearchString = true      // Return을 눌러야 찾는다 (큰 폴더를 글자마다 훑지 않도록)
        field.sendsSearchStringImmediately = false
        field.target = self
        field.action = #selector(searchFieldSubmitted(_:))
        field.delegate = self
        return item
    }()

    @objc private func searchFieldSubmitted(_ sender: NSSearchField) {
        activePane.startSearch(sender.stringValue)
        if !sender.stringValue.isEmpty { window?.makeFirstResponder(activePane.focusView) }
    }

    /// 검색 칸의 ⓧ 단추나 Esc로 비웠을 때
    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        activePane.endSearch()
    }

    @objc func focusSearch(_ sender: Any?) {
        searchItem.beginSearchInteraction()
    }

    /// 활성 페인이 바뀌거나 이동하면 검색 칸을 그 페인의 검색어로 맞춘다
    private func syncSearchField() {
        let text = activePane.searchQuery ?? ""
        if searchItem.searchField.stringValue != text {
            searchItem.searchField.stringValue = text
        }
    }

    /// UI-28: 활성 페인의 보기 방식 (목록 / 아이콘)
    private lazy var viewModeControl: NSSegmentedControl = {
        let images = [NSImage(systemSymbolName: "list.bullet", accessibilityDescription: L("목록으로 보기"))!,
                      NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: L("아이콘으로 보기"))!]
        let control = NSSegmentedControl(images: images, trackingMode: .selectOne,
                                         target: self, action: #selector(viewModeControlChanged(_:)))
        control.setToolTip(L("목록으로 보기 (⌘1)"), forSegment: 0)
        control.setToolTip(L("아이콘으로 보기 (⌘2)"), forSegment: 1)
        return control
    }()

    @objc private func viewModeControlChanged(_ sender: NSSegmentedControl) {
        activePane.chooseViewMode(sender.selectedSegment == 1 ? .icon : .list)
    }

    private func updateViewModeControl() {
        viewModeControl.selectedSegment = activePane.viewMode == .icon ? 1 : 0
    }

    func paneViewModeChanged(_ pane: FilePaneViewController) {
        if pane === activePane { updateViewModeControl() }
    }

    /// 숨김 파일 표시 단추: 켜져 있으면 눌린 모양 + 강조색 눈, 꺼져 있으면 빗금 친 눈
    private lazy var hiddenToggle: NSButton = {
        let button = NSButton(image: NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)!,
                              target: self, action: #selector(hiddenToggleClicked(_:)))
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .toolbar
        NotificationCenter.default.addObserver(self, selector: #selector(hiddenSettingChanged(_:)),
                                               name: AppSettings.showHiddenFilesChanged, object: nil)
        return button
    }()

    @objc private func hiddenToggleClicked(_ sender: NSButton) {
        AppSettings.showHiddenFiles = sender.state == .on
    }

    @objc private func hiddenSettingChanged(_ note: Notification) {
        updateHiddenToggle()
    }

    private func updateHiddenToggle() {
        let on = AppSettings.showHiddenFiles
        let title = on ? L("숨김 파일 보는 중 (누르면 숨기기, ⇧⌘.)") : L("숨김 파일 숨기는 중 (누르면 보이기, ⇧⌘.)")
        hiddenToggle.state = on ? .on : .off
        hiddenToggle.image = NSImage(systemSymbolName: on ? "eye.fill" : "eye.slash",
                                     accessibilityDescription: title)
        hiddenToggle.contentTintColor = on ? .controlAccentColor : nil
        hiddenToggle.toolTip = title
        hiddenToggle.setAccessibilityLabel(title)
    }

    /// UI-42: 진행 중인 작업이 있을 때만 보이는 진행 막대
    private lazy var transferIndicator: TransferIndicatorView = {
        let view = TransferIndicatorView()
        view.target = self
        view.action = #selector(showTransfers(_:))
        return view
    }()

    private func updateTransferIndicator() {
        let summary = TransferCenter.shared.summary
        transferIndicator.update(summary)
        if summary.count == 0 { sidebar.refreshFreeSpace() }   // 작업이 끝나면 남은 용량이 달라진다
    }

    private func updateDeleteItem(_ item: NSToolbarItem) {
        let permanent = AppSettings.deleteMethod == .permanent
        let title = permanent ? L("영구 삭제…") : L("휴지통으로 이동")
        item.label = title
        item.paletteLabel = title
        item.toolTip = title
        item.image = NSImage(systemSymbolName: permanent ? "trash.slash" : "trash", accessibilityDescription: title)
    }

    @objc private func deleteMethodChanged(_ note: Notification) {
        for item in window?.toolbar?.items ?? [] where item.itemIdentifier == ToolbarID.trash {
            updateDeleteItem(item)
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, ToolbarID.back, ToolbarID.forward, ToolbarID.viewMode, .flexibleSpace,
         ToolbarID.newFolder, ToolbarID.copy, ToolbarID.move, ToolbarID.trash, ToolbarID.hidden,
         .flexibleSpace, ToolbarID.progress, ToolbarID.search, .toggleInspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func make(_ label: String, _ symbol: String, _ action: Selector) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = label
            item.paletteLabel = label
            item.toolTip = label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.action = action
            item.target = nil          // 응답자 체인 → 활성 페인
            item.isBordered = true
            return item
        }
        switch itemIdentifier {
        case ToolbarID.search:
            return searchItem
        case ToolbarID.viewMode:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = L("보기")
            item.paletteLabel = L("보기 방식")
            item.view = viewModeControl
            updateViewModeControl()
            return item
        case ToolbarID.progress:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = L("작업")
            item.paletteLabel = L("작업 진행")
            item.toolTip = L("진행 중인 작업 (누르면 작업 창)")
            item.view = transferIndicator
            return item
        case ToolbarID.back:
            return make(L("뒤로"), "chevron.left", #selector(FilePaneViewController.goBack(_:)))
        case ToolbarID.forward:
            return make(L("앞으로"), "chevron.right", #selector(FilePaneViewController.goForward(_:)))
        case ToolbarID.newFolder:
            return make(L("새 폴더"), "folder.badge.plus", #selector(FilePaneViewController.newFolder(_:)))
        case ToolbarID.copy:
            return make(L("다른 페인으로 복사 (F5)"), "doc.on.doc", #selector(FilePaneViewController.copyToOtherPane(_:)))
        case ToolbarID.move:
            return make(L("다른 페인으로 이동 (F6)"), "arrow.right.doc.on.clipboard", #selector(FilePaneViewController.moveToOtherPane(_:)))
        case ToolbarID.trash:
            let item = make("", "trash", #selector(FilePaneViewController.moveToTrash(_:)))
            updateDeleteItem(item)
            return item
        case ToolbarID.hidden:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = L("숨김 파일")
            item.paletteLabel = L("숨김 파일 표시")
            item.view = hiddenToggle
            updateHiddenToggle()
            return item
        default:
            return nil   // .toggleSidebar, .toggleInspector 등 시스템 항목
        }
    }
}

/// 4열 분할 뷰: 사이드바 | 왼쪽 페인 | 오른쪽 페인 | 인스펙터 (UI-02)
final class MainSplitViewController: NSSplitViewController {
    static let autosaveName = "MainSplit"
    static let sidebarDefaultWidth: CGFloat = 180     // UI-06
    static let inspectorDefaultWidth: CGFloat = 280   // UI-06

    weak var router: MainWindowController?

    private let sidebarVC: NSViewController
    private let leftVC: NSViewController
    private let rightVC: NSViewController
    private let inspectorVC: NSViewController

    init(sidebar: NSViewController, left: NSViewController, right: NSViewController, inspector: NSViewController) {
        sidebarVC = sidebar
        leftVC = left
        rightVC = right
        inspectorVC = inspector
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static var hasSavedDividerPositions: Bool {
        UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(autosaveName)") != nil
    }

    static func clearSavedDividerPositions() {
        UserDefaults.standard.removeObject(forKey: "NSSplitView Subview Frames \(autosaveName)")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 150
        sidebarItem.maximumThickness = 320
        sidebarItem.canCollapse = true

        let leftItem = NSSplitViewItem(viewController: leftVC)
        leftItem.minimumThickness = 260
        let rightItem = NSSplitViewItem(viewController: rightVC)
        rightItem.minimumThickness = 260

        let inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorVC)
        inspectorItem.minimumThickness = 220
        inspectorItem.maximumThickness = 480
        inspectorItem.canCollapse = true

        addSplitViewItem(sidebarItem)
        addSplitViewItem(leftItem)
        addSplitViewItem(rightItem)
        addSplitViewItem(inspectorItem)

        splitView.autosaveName = Self.autosaveName   // UI-03 열 폭 유지
    }

    /// 인스펙터가 접혀 있으면 펼친다
    func revealInspector() {
        if let item = splitViewItems.last, item.isCollapsed {
            item.animator().isCollapsed = false
        }
    }

    func showAllColumns() {
        for item in splitViewItems where item.isCollapsed {
            item.isCollapsed = false
        }
    }

    /// UI-06 기본 열 폭: 사이드바 180, 인스펙터 280, 두 페인은 남은 폭을 반씩.
    func applyDefaultDividerPositions() {
        view.layoutSubtreeIfNeeded()
        let total = splitView.bounds.width
        let divider = splitView.dividerThickness
        let paneWidth = max(260, (total - Self.sidebarDefaultWidth - Self.inspectorDefaultWidth - divider * 3) / 2)
        splitView.setPosition(Self.sidebarDefaultWidth, ofDividerAt: 0)
        splitView.setPosition(Self.sidebarDefaultWidth + divider + paneWidth, ofDividerAt: 1)
        splitView.setPosition(total - Self.inspectorDefaultWidth - divider, ofDividerAt: 2)
    }

    /// 사이드바에 포커스가 있어도 메뉴·툴바 명령이 활성 페인(또는 창)으로 가도록 한다.
    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let pane = router?.activePane, pane.responds(to: action) {
            return pane
        }
        if let router, router.responds(to: action) {
            return router
        }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}

/// 툴바의 작업 진행 표시: 작업 수 + 전체 진행 막대. 누르면 작업 창을 연다.
@MainActor
final class TransferIndicatorView: NSView {
    weak var target: AnyObject?
    var action: Selector?

    private let bar = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 1
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        label.textColor = .secondaryLabelColor
        for v in [bar, label] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 120),
            heightAnchor.constraint(equalToConstant: 24),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("작업 진행"))
        update((0, nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ summary: (count: Int, fraction: Double?)) {
        let active = summary.count > 0
        bar.isHidden = !active
        label.isHidden = !active
        guard active else {
            bar.stopAnimation(nil)
            toolTip = nil
            return
        }
        label.stringValue = LF("%@개", "\(summary.count)")
        if let fraction = summary.fraction {
            bar.isIndeterminate = false
            bar.stopAnimation(nil)
            bar.doubleValue = fraction
            toolTip = LF("작업 %@개 · %@%% (누르면 작업 창)", "\(summary.count)", "\(Int(fraction * 100))")
        } else {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            toolTip = LF("작업 %@개 준비 중 (누르면 작업 창)", "\(summary.count)")
        }
        setAccessibilityValue(toolTip)
    }

    override func mouseDown(with event: NSEvent) {
        guard !bar.isHidden, let action else { return }
        NSApp.sendAction(action, to: target, from: self)
    }
}
