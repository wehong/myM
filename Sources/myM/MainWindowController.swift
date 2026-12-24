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
}

enum PaneSide: String {
    case left, right
    var defaultsKey: String { "pane.\(rawValue).path" }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, PaneHost {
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
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
        window?.makeFirstResponder(activePane.tableView)
    }

    private func updateWindowTitle() {
        window?.title = FileManager.default.displayName(atPath: activePane.currentURL.path)
        window?.subtitle = activePane.currentURL.path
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

    /// 파일 > 즐겨찾기 추가: 활성 페인의 현재 폴더를 사이드바 즐겨찾기에 넣는다.
    @objc func addToFavorites(_ sender: Any?) {
        let url = activePane.currentURL
        if sidebar.isFavorite(url) {
            FileOperations.showError("\"\(FileManager.default.displayName(atPath: url.path))\" 폴더는 이미 즐겨찾기에 있습니다.", window: window)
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
    }

    func pane(_ pane: FilePaneViewController, selectionChanged urls: [URL]) {
        if pane === activePane {
            inspector.show(urls)
        }
    }

    func paneDidNavigate(_ pane: FilePaneViewController) {
        if pane === activePane { updateWindowTitle() }
    }

    func otherPane(of pane: FilePaneViewController) -> FilePaneViewController {
        pane === leftPane ? rightPane : leftPane
    }

    func switchActivePane(from pane: FilePaneViewController) {
        window?.makeFirstResponder(otherPane(of: pane).tableView)
    }

    func refreshAllPanes() {
        leftPane.reload(preserveSelection: true)
        rightPane.reload(preserveSelection: true)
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
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, ToolbarID.back, ToolbarID.forward, .flexibleSpace,
         ToolbarID.newFolder, ToolbarID.copy, ToolbarID.move, ToolbarID.trash, ToolbarID.hidden,
         .flexibleSpace, .toggleInspector]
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
        case ToolbarID.back:
            return make("뒤로", "chevron.left", #selector(FilePaneViewController.goBack(_:)))
        case ToolbarID.forward:
            return make("앞으로", "chevron.right", #selector(FilePaneViewController.goForward(_:)))
        case ToolbarID.newFolder:
            return make("새 폴더", "folder.badge.plus", #selector(FilePaneViewController.newFolder(_:)))
        case ToolbarID.copy:
            return make("다른 페인으로 복사 (F5)", "doc.on.doc", #selector(FilePaneViewController.copyToOtherPane(_:)))
        case ToolbarID.move:
            return make("다른 페인으로 이동 (F6)", "arrow.right.doc.on.clipboard", #selector(FilePaneViewController.moveToOtherPane(_:)))
        case ToolbarID.trash:
            return make("휴지통으로 이동", "trash", #selector(FilePaneViewController.moveToTrash(_:)))
        case ToolbarID.hidden:
            return make("숨김 파일 표시", "eye", #selector(FilePaneViewController.toggleHiddenFiles(_:)))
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
