import AppKit

/// 설정 창 (UI 3.6). 최초본은 일반·레이아웃·권한 항목만 둔다.
final class SettingsWindowController: NSWindowController {
    var onResetLayout: (() -> Void)?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 700),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "설정"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let vc = SettingsViewController()
        vc.onResetLayout = { [weak self] in self?.onResetLayout?() }
        window.contentViewController = vc
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

final class SettingsViewController: NSViewController {
    var onResetLayout: (() -> Void)?

    private let startFixedRadio = NSButton(radioButtonWithTitle: "지정한 폴더에서 시작", target: nil, action: nil)
    private let startLastRadio = NSButton(radioButtonWithTitle: "마지막으로 작업한 폴더에서 시작", target: nil, action: nil)
    private let startFolderLabel = NSPathControl()
    private var chooseFolderButton: NSButton!
    private var homeFolderButton: NSButton!
    private let showHiddenCheckbox = NSButton(checkboxWithTitle: "숨김 파일 표시", target: nil, action: nil)
    private let foldersFirstCheckbox = NSButton(checkboxWithTitle: "폴더를 항상 위에 정렬", target: nil, action: nil)
    private let permissionLabel = NSTextField(wrappingLabelWithString: "")
    private let fdaWarningCheckbox = NSButton(checkboxWithTitle: "권한이 꺼져 있으면 앱을 시작할 때 경고", target: nil, action: nil)
    private let terminalPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let appearancePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let terminalNote = NSTextField(wrappingLabelWithString: "")

    override func loadView() {
        startFixedRadio.target = self
        startFixedRadio.action = #selector(startLocationChanged(_:))
        startLastRadio.target = self
        startLastRadio.action = #selector(startLocationChanged(_:))
        startFolderLabel.pathStyle = .standard
        startFolderLabel.controlSize = .small
        startFolderLabel.isEditable = false
        chooseFolderButton = NSButton(title: "변경…", target: self, action: #selector(chooseStartFolder(_:)))
        chooseFolderButton.controlSize = .small
        homeFolderButton = NSButton(title: "홈 폴더로", target: self, action: #selector(resetStartFolderToHome(_:)))
        homeFolderButton.controlSize = .small
        let folderRow = NSStackView(views: [startFolderLabel, chooseFolderButton, homeFolderButton])
        folderRow.orientation = .horizontal
        folderRow.spacing = 6
        folderRow.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        let startNote = note("두 페인 모두 이 설정에 따라 시작합니다. 마지막 폴더가 없어졌으면 지정한 폴더에서 시작합니다.")
        let hiddenNote = note("점(.)으로 시작하는 파일 등 숨김 파일을 두 페인에 함께 표시합니다. ⇧⌘.로도 전환할 수 있습니다.")

        showHiddenCheckbox.target = self
        showHiddenCheckbox.action = #selector(showHiddenChanged(_:))
        foldersFirstCheckbox.target = self
        foldersFirstCheckbox.action = #selector(foldersFirstChanged(_:))

        let resetButton = NSButton(title: "윈도우 위치·크기와 열 폭 초기화…", target: self, action: #selector(resetLayoutClicked(_:)))
        let resetNote = note("윈도우를 기본 크기(1280×780)로 화면 가운데에 두고, 사이드바 180pt · 인스펙터 280pt · 두 페인은 남은 폭을 반씩 나눕니다.")

        let openSettingsButton = NSButton(title: "시스템 설정 열기", target: self, action: #selector(openPermissionSettings(_:)))
        fdaWarningCheckbox.target = self
        fdaWarningCheckbox.action = #selector(fdaWarningChanged(_:))

        // 화면 모드: 시스템 설정 따름 / 라이트 / 다크
        appearancePopup.addItems(withTitles: AppearanceMode.allCases.map(\.title))
        appearancePopup.target = self
        appearancePopup.action = #selector(appearanceChanged(_:))
        let appearanceLabel = NSTextField(labelWithString: "화면 모드:")
        let appearanceRow = NSStackView(views: [appearanceLabel, appearancePopup])
        appearanceRow.orientation = .horizontal
        appearanceRow.spacing = 8
        let appearanceNote = note("\"시스템 설정 따름\"을 고르면 macOS의 라이트·다크 설정(자동 포함)을 그대로 따릅니다.")

        // FN-63: 터미널에서 열기에 쓸 앱
        terminalPopup.autoenablesItems = false
        terminalPopup.addItems(withTitles: ["터미널", "iTerm"])
        terminalPopup.target = self
        terminalPopup.action = #selector(terminalChanged(_:))
        terminalNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        terminalNote.textColor = .secondaryLabelColor
        let terminalLabel = NSTextField(labelWithString: "\"터미널에서 열기\"에 쓸 앱:")
        let terminalRow = NSStackView(views: [terminalLabel, terminalPopup])
        terminalRow.orientation = .horizontal
        terminalRow.spacing = 8

        let stack = NSStackView(views: [
            header("시작 위치"),
            startFixedRadio,
            folderRow,
            startLastRadio,
            startNote,
            spacer(),
            header("화면"),
            appearanceRow,
            appearanceNote,
            spacer(),
            header("목록"),
            showHiddenCheckbox,
            hiddenNote,
            foldersFirstCheckbox,
            spacer(),
            header("레이아웃"),
            resetButton,
            resetNote,
            spacer(),
            header("터미널"),
            terminalRow,
            terminalNote,
            spacer(),
            header("권한"),
            permissionLabel,
            openSettingsButton,
            fdaWarningCheckbox,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 460),
            resetNote.widthAnchor.constraint(equalToConstant: 400),
            startNote.widthAnchor.constraint(equalToConstant: 400),
            hiddenNote.widthAnchor.constraint(equalToConstant: 400),
            terminalNote.widthAnchor.constraint(equalToConstant: 400),
            appearanceNote.widthAnchor.constraint(equalToConstant: 400),
            startFolderLabel.widthAnchor.constraint(equalToConstant: 220),
            permissionLabel.widthAnchor.constraint(equalToConstant: 400),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // ⇧⌘.로 바꿔도 체크 상태가 따라오도록
        NotificationCenter.default.addObserver(self, selector: #selector(hiddenSettingChanged(_:)),
                                               name: AppSettings.showHiddenFilesChanged, object: nil)
    }

    @objc private func hiddenSettingChanged(_ note: Notification) {
        showHiddenCheckbox.state = AppSettings.showHiddenFiles ? .on : .off
        fdaWarningCheckbox.state = UserDefaults.standard.bool(forKey: AppSettings.Key.fdaNoticeSuppressed) ? .off : .on
    }

    private func updateStartLocationControls() {
        let fixed = AppSettings.startLocation == .fixedFolder
        startFixedRadio.state = fixed ? .on : .off
        startLastRadio.state = fixed ? .off : .on
        startFolderLabel.url = AppSettings.startFolder
        startFolderLabel.isEnabled = fixed
        chooseFolderButton.isEnabled = fixed
        homeFolderButton.isEnabled = fixed
    }

    @objc private func startLocationChanged(_ sender: NSButton) {
        AppSettings.startLocation = (sender === startLastRadio) ? .lastUsed : .fixedFolder
        updateStartLocationControls()
    }

    @objc private func chooseStartFolder(_ sender: Any?) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = AppSettings.startFolder
        panel.prompt = "선택"
        panel.message = "앱을 시작할 때 열 폴더를 고르세요."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            AppSettings.startFolder = url
            self?.updateStartLocationControls()
        }
    }

    @objc private func resetStartFolderToHome(_ sender: Any?) {
        UserDefaults.standard.removeObject(forKey: AppSettings.Key.startFolderPath)
        updateStartLocationControls()
    }

    private func updateTerminalControls() {
        let installed = TerminalApp.isITermInstalled
        terminalPopup.item(at: 1)?.isEnabled = installed
        let useITerm = installed && AppSettings.terminalApp == .iTerm
        terminalPopup.selectItem(at: useITerm ? 1 : 0)
        terminalNote.stringValue = installed
            ? "iTerm을 고르면 새 iTerm 창이 해당 폴더에서 열립니다."
            : "iTerm이 설치되어 있지 않아 기본 터미널을 씁니다. iTerm을 설치하면 여기서 고를 수 있습니다."
    }

    @objc private func appearanceChanged(_ sender: NSPopUpButton) {
        let modes = AppearanceMode.allCases
        let index = sender.indexOfSelectedItem
        guard index >= 0, index < modes.count else { return }
        AppSettings.appearanceMode = modes[index]   // 고르는 즉시 모든 창에 적용
    }

    @objc private func terminalChanged(_ sender: NSPopUpButton) {
        AppSettings.terminalApp = sender.indexOfSelectedItem == 1 ? .iTerm : .terminal
        updateTerminalControls()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        updateStartLocationControls()
        updateTerminalControls()
        appearancePopup.selectItem(at: AppearanceMode.allCases.firstIndex(of: AppSettings.appearanceMode) ?? 0)
        showHiddenCheckbox.state = AppSettings.showHiddenFiles ? .on : .off
        foldersFirstCheckbox.state = AppSettings.foldersFirst ? .on : .off
        switch Permissions.hasFullDiskAccess() {
        case .some(true):
            permissionLabel.stringValue = "전체 디스크 접근 권한: 허용됨"
        case .some(false):
            permissionLabel.stringValue = "전체 디스크 접근 권한: 꺼져 있음. 시스템 설정에서 myM을 켠 뒤 앱을 다시 실행하세요."
        case .none:
            permissionLabel.stringValue = "전체 디스크 접근 권한: 확인할 수 없음"
        }
    }

    @objc private func showHiddenChanged(_ sender: NSButton) {
        AppSettings.showHiddenFiles = sender.state == .on
    }

    @objc private func foldersFirstChanged(_ sender: NSButton) {
        AppSettings.foldersFirst = sender.state == .on
    }

    @objc private func resetLayoutClicked(_ sender: Any?) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "레이아웃을 초기화할까요?"
        alert.informativeText = "메인 윈도우의 위치·크기와 열 폭이 기본값으로 돌아갑니다. 숨긴 사이드바와 인스펙터도 다시 표시됩니다."
        alert.addButton(withTitle: "초기화")
        alert.addButton(withTitle: "취소")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn {
                self?.onResetLayout?()
            }
        }
    }

    @objc private func fdaWarningChanged(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .off, forKey: AppSettings.Key.fdaNoticeSuppressed)
    }

    @objc private func openPermissionSettings(_ sender: Any?) {
        Permissions.openFullDiskAccessSettings()
    }

    private func header(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func spacer() -> NSView {
        let v = NSView()
        v.heightAnchor.constraint(equalToConstant: 4).isActive = true
        return v
    }
}
