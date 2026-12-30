import AppKit

/// 설정 창 (3.6). 일반 · 보기 · 파일 작업 · 권한 · 고급 탭.
final class SettingsWindowController: NSWindowController {
    var onResetLayout: (() -> Void)?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 460),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = L("설정")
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

    private let startFixedRadio = NSButton(radioButtonWithTitle: L("지정한 폴더에서 시작"), target: nil, action: nil)
    private let startLastRadio = NSButton(radioButtonWithTitle: L("마지막으로 작업한 폴더에서 시작"), target: nil, action: nil)
    private let startFolderLabel = NSPathControl()
    private var chooseFolderButton: NSButton!
    private var homeFolderButton: NSButton!
    private let showHiddenCheckbox = NSButton(checkboxWithTitle: L("숨김 파일 표시"), target: nil, action: nil)
    private let foldersFirstCheckbox = NSButton(checkboxWithTitle: L("폴더를 항상 위에 정렬"), target: nil, action: nil)
    private let permissionLabel = NSTextField(wrappingLabelWithString: "")
    private let fdaWarningCheckbox = NSButton(checkboxWithTitle: L("권한이 꺼져 있으면 앱을 시작할 때 경고"), target: nil, action: nil)
    private let terminalPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let appearancePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let terminalNote = NSTextField(wrappingLabelWithString: "")
    private let datePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rowSizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let autoFolderSizeCheckbox = NSButton(checkboxWithTitle: L("인스펙터에서 폴더 크기를 자동으로 계산"), target: nil, action: nil)
    private let confirmTransfersCheckbox = NSButton(checkboxWithTitle: L("복사(F5)·이동(F6) 전에 확인"), target: nil, action: nil)
    private let concurrencyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var clearRecentsButton: NSButton!
    private let cacheLimitPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let cacheUsageLabel = NSTextField(labelWithString: "")
    private let iconInfoCheckbox = NSButton(checkboxWithTitle: L("아이콘 보기에서 항목 정보 보기"), target: nil, action: nil)
    private let viewModeUsageLabel = NSTextField(labelWithString: "")
    private let recordRecentsCheckbox = NSButton(checkboxWithTitle: L("최근 위치 기록"), target: nil, action: nil)
    private let sizeStylePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let conflictPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let deleteMethodPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let confirmTrashCheckbox = NSButton(checkboxWithTitle: L("휴지통으로 옮기기 전에 확인"), target: nil, action: nil)
    private static let noteWidth: CGFloat = 430

    override func loadView() {
        startFixedRadio.target = self
        startFixedRadio.action = #selector(startLocationChanged(_:))
        startLastRadio.target = self
        startLastRadio.action = #selector(startLocationChanged(_:))
        startFolderLabel.pathStyle = .standard
        startFolderLabel.controlSize = .small
        startFolderLabel.isEditable = false
        chooseFolderButton = NSButton(title: L("변경…"), target: self, action: #selector(chooseStartFolder(_:)))
        chooseFolderButton.controlSize = .small
        homeFolderButton = NSButton(title: L("홈 폴더로"), target: self, action: #selector(resetStartFolderToHome(_:)))
        homeFolderButton.controlSize = .small
        let folderRow = NSStackView(views: [startFolderLabel, chooseFolderButton, homeFolderButton])
        folderRow.orientation = .horizontal
        folderRow.spacing = 6
        folderRow.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        let startNote = note(L("두 페인 모두 이 설정에 따라 시작합니다. 마지막 폴더가 없어졌으면 지정한 폴더에서 시작합니다."))
        let hiddenNote = note(L("점(.)으로 시작하는 파일 등 숨김 파일을 두 페인에 함께 표시합니다. ⇧⌘.로도 전환할 수 있습니다."))

        showHiddenCheckbox.target = self
        showHiddenCheckbox.action = #selector(showHiddenChanged(_:))
        foldersFirstCheckbox.target = self
        foldersFirstCheckbox.action = #selector(foldersFirstChanged(_:))

        let resetButton = NSButton(title: L("윈도우 위치·크기, 열 폭, 아이콘 크기 초기화…"), target: self, action: #selector(resetLayoutClicked(_:)))
        let resetNote = note(L("윈도우를 기본 크기(1280×780)로 화면 가운데에 두고, 사이드바 180pt · 인스펙터 280pt · 두 페인은 남은 폭을 반씩 나눕니다. 아이콘 보기의 아이콘은 64pt로 돌아갑니다."))

        let openSettingsButton = NSButton(title: L("시스템 설정 열기"), target: self, action: #selector(openPermissionSettings(_:)))
        fdaWarningCheckbox.target = self
        fdaWarningCheckbox.action = #selector(fdaWarningChanged(_:))

        // 화면 모드: 시스템 설정 따름 / 라이트 / 다크
        appearancePopup.addItems(withTitles: AppearanceMode.allCases.map(\.title))
        appearancePopup.target = self
        appearancePopup.action = #selector(appearanceChanged(_:))
        let appearanceLabel = NSTextField(labelWithString: L("화면 모드:"))
        let appearanceRow = NSStackView(views: [appearanceLabel, appearancePopup])
        appearanceRow.orientation = .horizontal
        appearanceRow.spacing = 8
        let appearanceNote = note(L("\"시스템 설정 따름\"을 고르면 macOS의 라이트·다크 설정(자동 포함)을 그대로 따릅니다."))

        // FN-63: 터미널에서 열기에 쓸 앱
        terminalPopup.autoenablesItems = false
        terminalPopup.addItems(withTitles: [L("터미널"), "iTerm"])
        terminalPopup.target = self
        terminalPopup.action = #selector(terminalChanged(_:))
        terminalNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        terminalNote.textColor = .secondaryLabelColor
        let terminalLabel = NSTextField(labelWithString: L("\"터미널에서 열기\"에 쓸 앱:"))
        let terminalRow = NSStackView(views: [terminalLabel, terminalPopup])
        terminalRow.orientation = .horizontal
        terminalRow.spacing = 8

        // 보기: 날짜 형식, 행 높이, 폴더 크기
        datePopup.addItems(withTitles: DateDisplayStyle.allCases.map(\.title))
        datePopup.target = self
        datePopup.action = #selector(dateStyleChanged(_:))
        sizeStylePopup.addItems(withTitles: SizeDisplayStyle.allCases.map(\.title))
        sizeStylePopup.target = self
        sizeStylePopup.action = #selector(sizeStyleChanged(_:))
        rowSizePopup.addItems(withTitles: RowSize.allCases.map(\.title))
        rowSizePopup.target = self
        rowSizePopup.action = #selector(rowSizeChanged(_:))
        autoFolderSizeCheckbox.target = self
        autoFolderSizeCheckbox.action = #selector(autoFolderSizeChanged(_:))
        let textSizeNote = note(L("목록과 인스펙터의 글자, 아이콘, 행 높이가 함께 바뀝니다. 사이드바는 시스템 설정 > 화면 모드 > 사이드바 아이콘 크기를 따릅니다."))
        let folderSizeNote = note(L("끄면 폴더를 골랐을 때 \"크기 계산\" 버튼을 눌러야 계산합니다. 큰 폴더나 네트워크 드라이브에서 유용합니다."))

        // 파일 작업: 확인 시트, 동시 작업 수
        confirmTransfersCheckbox.target = self
        confirmTransfersCheckbox.action = #selector(confirmTransfersChanged(_:))
        let confirmNote = note(L("켜면 대상 폴더와 항목 수를 보여 주고 확인한 뒤 실행합니다. 끄면 바로 실행하고, ⌘Z로 되돌릴 수 있습니다."))
        conflictPopup.addItems(withTitles: ConflictDefault.allCases.map(\.title))
        conflictPopup.target = self
        conflictPopup.action = #selector(conflictDefaultChanged(_:))
        let conflictNote = note(L("복사·이동할 곳에 같은 이름이 있을 때 묻지 않고 처리하는 방법입니다. 대치한 파일은 되돌릴 수 없습니다. 폴더를 대치하면 안의 내용이 모두 사라지므로, 대치를 골라도 폴더는 묻습니다."))
        deleteMethodPopup.addItems(withTitles: DeleteMethod.allCases.map(\.title))
        deleteMethodPopup.target = self
        deleteMethodPopup.action = #selector(deleteMethodChanged(_:))
        confirmTrashCheckbox.target = self
        confirmTrashCheckbox.action = #selector(confirmTrashChanged(_:))
        let deleteNote = note(L("⌘⌫, 툴바의 삭제 단추, 오른쪽 클릭 메뉴에 함께 적용됩니다. 영구 삭제는 되돌릴 수 없어 항상 확인합니다."))
        concurrencyPopup.addItems(withTitles: (1...4).map { LF("%@개", "\($0)") })
        concurrencyPopup.target = self
        concurrencyPopup.action = #selector(concurrencyChanged(_:))
        let concurrencyNote = note(L("이보다 많은 작업은 \"대기 중\"으로 줄을 섰다가 앞 작업이 끝나면 시작합니다. 같은 디스크끼리는 1~2개가 빠릅니다."))

        // 고급: 로그
        let openLogButton = NSButton(title: L("로그 폴더 열기"), target: self, action: #selector(openLogFolder(_:)))
        let logNote = note(LF("파일 작업 기록은 %@에 날짜별로 남고, 30일이 지나면 지워집니다.", "\(AppLog.folderURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))"))
        clearRecentsButton = NSButton(title: L("최근 위치 목록 비우기"), target: self, action: #selector(clearRecents(_:)))
        // 보기: 아이콘 보기 (UI-28)
        iconInfoCheckbox.target = self
        iconInfoCheckbox.action = #selector(iconInfoChanged(_:))
        let iconInfoNote = note(L("켜면 아이콘 이름 아래에 폴더의 항목 수, 이미지 해상도, 소리·동영상 재생 시간, 볼륨 용량을 파란 글씨로 보여 줍니다. 아이콘 크기는 아이콘 보기의 상태 표시줄 슬라이더나 ⌘+ / ⌘−로 바꿉니다."))

        // 고급: 폴더별 보기 기록
        viewModeUsageLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        viewModeUsageLabel.textColor = .secondaryLabelColor
        let clearViewModesButton = NSButton(title: L("모두 목록 보기로 되돌리기"), target: self, action: #selector(clearViewModes(_:)))
        let viewModeNote = note(L("아이콘 보기로 바꾼 폴더만 아이콘으로 열고, 그 밖의 폴더는 항상 목록으로 엽니다. 기록은 폴더 안이 아니라 myM 전용 파일에 남습니다. 되돌려도 폴더와 파일은 바뀌지 않습니다."))

        // 고급: 캐시 (OP-04)
        cacheLimitPopup.addItems(withTitles: AppSettings.cacheLimitChoices.map { "\($0) MB" })
        cacheLimitPopup.target = self
        cacheLimitPopup.action = #selector(cacheLimitChanged(_:))
        cacheUsageLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        cacheUsageLabel.textColor = .secondaryLabelColor
        let clearCacheButton = NSButton(title: L("캐시 비우기"), target: self, action: #selector(clearCache(_:)))
        let cacheNote = note(L("인스펙터에서 계산한 폴더 크기를 기억해 두었다가, 다음에 그 폴더를 고르면 바로 보여 줍니다. 비워도 파일에는 영향이 없습니다. 미리보기 썸네일은 macOS의 Quick Look이 따로 관리합니다."))

        recordRecentsCheckbox.target = self
        recordRecentsCheckbox.action = #selector(recordRecentsChanged(_:))
        let recentsNote = note(L("사이드바 맨 아래의 \"최근 위치\"에는 최근에 들어간 폴더 8개가 보입니다. 기록을 끄면 목록을 비우고 사이드바에서 숨깁니다. \"목록 비우기\"는 목록만 비우며, 폴더나 파일은 지우지 않습니다."))

        let general = page([
            header(L("시작 위치")), startFixedRadio, folderRow, startLastRadio, startNote,
            spacer(),
            header(L("화면")), appearanceRow, appearanceNote,
            spacer(),
            header(L("터미널")), terminalRow, terminalNote,
        ])
        let display = page([
            header(L("목록")), showHiddenCheckbox, hiddenNote, foldersFirstCheckbox,
            labeled(L("날짜 형식:"), datePopup),
            labeled(L("크기 표기:"), sizeStylePopup),
            labeled(L("글자 크기:"), rowSizePopup), textSizeNote,
            spacer(),
            header(L("아이콘 보기")), iconInfoCheckbox, iconInfoNote,
            spacer(),
            header(L("인스펙터")), autoFolderSizeCheckbox, folderSizeNote,
            spacer(),
            header(L("레이아웃")), resetButton, resetNote,
        ])
        let fileOps = page([
            header(L("복사·이동")), confirmTransfersCheckbox, confirmNote,
            labeled(L("이름이 겹칠 때:"), conflictPopup), conflictNote,
            spacer(),
            header(L("삭제")), labeled(L("삭제 방식:"), deleteMethodPopup), confirmTrashCheckbox, deleteNote,
            spacer(),
            header(L("작업")),
            labeled(L("동시에 실행할 작업 수:"), concurrencyPopup), concurrencyNote,
        ])
        let permissions = page([
            header(L("전체 디스크 접근 권한")), permissionLabel, openSettingsButton, fdaWarningCheckbox,
        ])
        let advanced = page([
            header(L("작업 로그")), openLogButton, logNote,
            spacer(),
            header(L("최근 위치")), recordRecentsCheckbox, clearRecentsButton, recentsNote,
            spacer(),
            header(L("캐시")), labeled(L("최대 크기:"), cacheLimitPopup), cacheUsageLabel, clearCacheButton, cacheNote,
            spacer(),
            header(L("아이콘 보기로 여는 폴더")), viewModeUsageLabel, clearViewModesButton, viewModeNote,
        ])

        let tabView = NSTabView()
        tabView.translatesAutoresizingMaskIntoConstraints = false
        for (title, content) in [(L("일반"), general), (L("보기"), display), (L("파일 작업"), fileOps),
                                 (L("권한"), permissions), (L("고급"), advanced)] {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            item.view = content
            tabView.addTabViewItem(item)
        }

        let root = NSView()
        root.addSubview(tabView)
        NSLayoutConstraint.activate([
            tabView.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            tabView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            tabView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            tabView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            root.widthAnchor.constraint(equalToConstant: 520),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: 720),
            startFolderLabel.widthAnchor.constraint(equalToConstant: 220),
        ])
        for field in [resetNote, startNote, hiddenNote, terminalNote, appearanceNote, permissionLabel,
                      folderSizeNote, textSizeNote, cacheNote, iconInfoNote, viewModeNote, confirmNote, conflictNote, deleteNote, concurrencyNote, logNote, recentsNote] {
            field.widthAnchor.constraint(equalToConstant: Self.noteWidth).isActive = true
        }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // ⇧⌘.로 바꿔도 체크 상태가 따라오도록
        NotificationCenter.default.addObserver(self, selector: #selector(hiddenSettingChanged(_:)),
                                               name: AppSettings.showHiddenFilesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(recentsChanged(_:)),
                                               name: RecentLocations.changed, object: nil)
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
        panel.prompt = L("선택")
        panel.message = L("앱을 시작할 때 열 폴더를 고르세요.")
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
            ? L("iTerm을 고르면 새 iTerm 창이 해당 폴더에서 열립니다.")
            : L("iTerm이 설치되어 있지 않아 기본 터미널을 씁니다. iTerm을 설치하면 여기서 고를 수 있습니다.")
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
        recentsChanged(nil)
        cacheLimitPopup.selectItem(at: AppSettings.cacheLimitChoices.firstIndex(of: AppSettings.cacheLimitMB) ?? 1)
        updateCacheUsage()
        updateViewModeUsage()
        iconInfoCheckbox.state = AppSettings.showIconItemInfo ? .on : .off
        updateStartLocationControls()
        updateTerminalControls()
        appearancePopup.selectItem(at: AppearanceMode.allCases.firstIndex(of: AppSettings.appearanceMode) ?? 0)
        showHiddenCheckbox.state = AppSettings.showHiddenFiles ? .on : .off
        foldersFirstCheckbox.state = AppSettings.foldersFirst ? .on : .off
        datePopup.selectItem(at: DateDisplayStyle.allCases.firstIndex(of: AppSettings.dateStyle) ?? 1)
        sizeStylePopup.selectItem(at: SizeDisplayStyle.allCases.firstIndex(of: AppSettings.sizeStyle) ?? 0)
        conflictPopup.selectItem(at: ConflictDefault.allCases.firstIndex(of: AppSettings.conflictDefault) ?? 0)
        deleteMethodPopup.selectItem(at: DeleteMethod.allCases.firstIndex(of: AppSettings.deleteMethod) ?? 0)
        updateConfirmTrash()
        rowSizePopup.selectItem(at: RowSize.allCases.firstIndex(of: AppSettings.rowSize) ?? 1)
        autoFolderSizeCheckbox.state = AppSettings.autoFolderSize ? .on : .off
        confirmTransfersCheckbox.state = AppSettings.confirmTransfers ? .on : .off
        concurrencyPopup.selectItem(at: AppSettings.maxConcurrentTransfers - 1)
        fdaWarningCheckbox.state = UserDefaults.standard.bool(forKey: AppSettings.Key.fdaNoticeSuppressed) ? .off : .on
        switch Permissions.hasFullDiskAccess() {
        case .some(true):
            permissionLabel.stringValue = L("전체 디스크 접근 권한: 허용됨")
        case .some(false):
            permissionLabel.stringValue = L("전체 디스크 접근 권한: 꺼져 있음. 시스템 설정에서 myM을 켠 뒤 앱을 다시 실행하세요.")
        case .none:
            permissionLabel.stringValue = L("전체 디스크 접근 권한: 확인할 수 없음")
        }
    }

    @objc private func dateStyleChanged(_ sender: NSPopUpButton) {
        let styles = DateDisplayStyle.allCases
        guard sender.indexOfSelectedItem >= 0, sender.indexOfSelectedItem < styles.count else { return }
        AppSettings.dateStyle = styles[sender.indexOfSelectedItem]
    }

    @objc private func sizeStyleChanged(_ sender: NSPopUpButton) {
        let styles = SizeDisplayStyle.allCases
        guard styles.indices.contains(sender.indexOfSelectedItem) else { return }
        AppSettings.sizeStyle = styles[sender.indexOfSelectedItem]
        updateCacheUsage()
    }

    @objc private func conflictDefaultChanged(_ sender: NSPopUpButton) {
        let choices = ConflictDefault.allCases
        guard choices.indices.contains(sender.indexOfSelectedItem) else { return }
        AppSettings.conflictDefault = choices[sender.indexOfSelectedItem]
    }

    @objc private func deleteMethodChanged(_ sender: NSPopUpButton) {
        let methods = DeleteMethod.allCases
        guard methods.indices.contains(sender.indexOfSelectedItem) else { return }
        AppSettings.deleteMethod = methods[sender.indexOfSelectedItem]
        updateConfirmTrash()
    }

    @objc private func confirmTrashChanged(_ sender: NSButton) {
        AppSettings.confirmTrash = sender.state == .on
    }

    /// 영구 삭제는 항상 확인하므로, 그때는 켜진 채로 바꿀 수 없게 보인다
    private func updateConfirmTrash() {
        let permanent = AppSettings.deleteMethod == .permanent
        confirmTrashCheckbox.state = permanent || AppSettings.confirmTrash ? .on : .off
        confirmTrashCheckbox.isEnabled = !permanent
    }

    @objc private func rowSizeChanged(_ sender: NSPopUpButton) {
        let sizes = RowSize.allCases
        guard sender.indexOfSelectedItem >= 0, sender.indexOfSelectedItem < sizes.count else { return }
        AppSettings.rowSize = sizes[sender.indexOfSelectedItem]
    }

    @objc private func autoFolderSizeChanged(_ sender: NSButton) {
        AppSettings.autoFolderSize = sender.state == .on
    }

    @objc private func confirmTransfersChanged(_ sender: NSButton) {
        AppSettings.confirmTransfers = sender.state == .on
    }

    @objc private func concurrencyChanged(_ sender: NSPopUpButton) {
        AppSettings.maxConcurrentTransfers = sender.indexOfSelectedItem + 1
    }

    @objc private func openLogFolder(_ sender: Any?) {
        let folder = AppLog.folderURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    @objc private func cacheLimitChanged(_ sender: NSPopUpButton) {
        let choices = AppSettings.cacheLimitChoices
        guard sender.indexOfSelectedItem >= 0, sender.indexOfSelectedItem < choices.count else { return }
        AppSettings.cacheLimitMB = choices[sender.indexOfSelectedItem]
        updateCacheUsage()
    }

    @objc private func iconInfoChanged(_ sender: NSButton) {
        AppSettings.showIconItemInfo = sender.state == .on
    }

    @objc private func clearViewModes(_ sender: Any?) {
        IconFolderStore.shared.clear()
        AppLog.write(L("모든 폴더를 목록 보기로 되돌림"))
        updateViewModeUsage()
    }

    private func updateViewModeUsage() {
        viewModeUsageLabel.stringValue = LF("기억한 폴더 %@개", Formatters.count(IconFolderStore.shared.count))
    }

    @objc private func clearCache(_ sender: Any?) {
        FolderSizeCache.shared.clear()
        AppLog.write(L("캐시 비움"))
        updateCacheUsage()
    }

    private func updateCacheUsage() {
        let usage = FolderSizeCache.shared.usage
        cacheUsageLabel.stringValue = LF("지금 %@ · 폴더 %@개", "\(Formatters.bytes(usage.bytes))", "\(usage.count)")
    }

    @objc private func recordRecentsChanged(_ sender: NSButton) {
        AppSettings.recordRecentLocations = sender.state == .on
        recentsChanged(nil)
    }

    @objc private func clearRecents(_ sender: Any?) {
        RecentLocations.clear()
    }

    /// 비울 목록이 없으면 버튼을 흐리게
    @objc private func recentsChanged(_ note: Notification?) {
        recordRecentsCheckbox.state = AppSettings.recordRecentLocations ? .on : .off
        clearRecentsButton.isEnabled = AppSettings.recordRecentLocations && !RecentLocations.paths.isEmpty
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
        alert.messageText = L("레이아웃을 초기화할까요?")
        alert.informativeText = L("메인 윈도우의 위치·크기와 열 폭, 아이콘 보기의 아이콘 크기가 기본값으로 돌아갑니다. 숨긴 사이드바와 인스펙터도 다시 표시됩니다.")
        alert.addButton(withTitle: L("초기화"))
        alert.addButton(withTitle: L("취소"))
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

    /// 탭 한 쪽: 위에서부터 쌓는 세로 스택
    private func page(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -16),
        ])
        return container
    }

    private func labeled(_ text: String, _ control: NSView) -> NSView {
        let row = NSStackView(views: [NSTextField(labelWithString: text), control])
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    private func spacer() -> NSView {
        let v = NSView()
        v.heightAnchor.constraint(equalToConstant: 4).isActive = true
        return v
    }
}
