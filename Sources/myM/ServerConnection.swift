import AppKit
import NetFS

// MARK: - 최근 연결한 서버 목록 (암호는 저장하지 않는다)

struct SavedServer: Codable, Equatable {
    var address: String        // smb://서버/공유폴더
    var user: String?          // 등록된 사용자로 연결했을 때의 이름
    var guest: Bool
}

enum ServerStore {
    private static let key = "savedServers"
    private static let limit = 10

    static var servers: [SavedServer] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let list = try? JSONDecoder().decode([SavedServer].self, from: data) else { return [] }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(Array(newValue.prefix(limit))) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    /// 연결에 성공한 서버를 목록 맨 앞에 둔다.
    static func remember(_ server: SavedServer) {
        var list = servers.filter { $0.address.lowercased() != server.address.lowercased() }
        list.insert(server, at: 0)
        servers = list
    }

    static func forget(address: String) {
        servers = servers.filter { $0.address.lowercased() != address.lowercased() }
    }
}

// MARK: - SMB 마운트 (NetFS)

enum SMBConnector {
    enum AddressError: LocalizedError {
        case empty, notSMB, noShare
        var errorDescription: String? {
            switch self {
            case .empty: return L("서버 주소를 입력하세요.")
            case .notSMB: return L("SMB 서버만 연결할 수 있습니다. 주소는 smb://로 시작해야 합니다.")
            case .noShare: return L("공유 폴더 이름까지 입력하세요. 예: smb://192.168.0.10/share")
            }
        }
    }

    /// "server/share", "smb://server/share" 등을 smb:// URL로 정리한다.
    static func normalizedURL(from text: String) throws -> URL {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw AddressError.empty }
        if s.hasPrefix("\\\\") {   // \\server\share (Windows 표기)
            s = "smb://" + s.dropFirst(2).replacingOccurrences(of: "\\", with: "/")
        }
        if !s.contains("://") { s = "smb://" + s }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased() else { throw AddressError.empty }
        guard scheme == "smb" || scheme == "cifs" else { throw AddressError.notSMB }
        guard url.host?.isEmpty == false else { throw AddressError.empty }
        let share = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !share.isEmpty else { throw AddressError.noShare }
        return url
    }

    /// 마운트를 시작한다. 결과는 메인 스레드에서 completion으로 받는다 (마운트 위치 또는 오류 문구).
    /// macOS 로그인 창을 띄우지 않으므로 키체인에도 아무것도 저장되지 않는다.
    @discardableResult
    static func mount(_ url: URL, user: String?, password: String?, guest: Bool,
                      completion: @escaping @MainActor (Result<URL, SMBError>) -> Void) -> AsyncRequestID? {
        let openOptions = NSMutableDictionary()
        openOptions["UIOption"] = "NoUI"          // kNAUIOptionKey = kNAUIOptionNoUI
        if guest { openOptions["Guest"] = true }   // kNetFSUseGuestKey

        var requestID: AsyncRequestID?
        let status = NetFSMountURLAsync(
            url as CFURL,
            nil,                                   // 마운트 위치: 기본(/Volumes)
            guest ? nil : user.map { $0 as CFString },
            guest ? nil : password.map { $0 as CFString },
            openOptions as CFMutableDictionary,
            nil,
            &requestID,
            DispatchQueue.main
        ) { result, _, mountpoints in
            var paths: [String] = []
            if let mountpoints {
                paths = (mountpoints as NSArray).compactMap { $0 as? String }
            }
            MainActor.assumeIsolated {
                if result == 0, let first = paths.first {
                    completion(.success(URL(fileURLWithPath: first, isDirectory: true)))
                } else {
                    completion(.failure(SMBError(code: result, url: url)))
                }
            }
        }
        if status != 0 {
            Task { @MainActor in completion(.failure(SMBError(code: status, url: url))) }
            return nil
        }
        return requestID
    }

    static func cancel(_ requestID: AsyncRequestID?) {
        guard let requestID else { return }
        NetFSMountURLCancel(requestID)
    }
}

struct SMBError: Error {
    let code: Int32
    let url: URL

    var isAlreadyMounted: Bool { code == EEXIST }
    var isCancelled: Bool { code == ECANCELED || code == -128 }

    var message: String {
        switch code {
        case EAUTH, EACCES, EPERM:
            return L("사용자 이름이나 암호가 맞지 않거나, 이 공유 폴더에 접근할 권한이 없습니다.")
        case ENOENT:
            return L("공유 폴더를 찾을 수 없습니다. 공유 폴더 이름을 확인하세요.")
        case EHOSTUNREACH, ENETUNREACH, ETIMEDOUT, ECONNREFUSED, EHOSTDOWN:
            return L("서버에 연결할 수 없습니다. 주소와 네트워크 연결, 서버의 파일 공유 설정을 확인하세요.")
        case EEXIST:
            return L("이미 연결되어 있는 공유 폴더입니다.")
        default:
            let posix = String(cString: strerror(code))
            return LF("연결하지 못했습니다. (%@: %@)", "\(code)", "\(posix)")
        }
    }
}

// MARK: - "서버에 연결" 창

/// 서버 주소·계정을 입력받아 SMB 공유 폴더를 마운트하는 시트.
@MainActor
final class ConnectServerController: NSWindowController, NSComboBoxDelegate {
    var onConnected: ((URL) -> Void)?

    private let addressBox = NSComboBox()
    private let userRadio = NSButton(radioButtonWithTitle: L("등록된 사용자"), target: nil, action: nil)
    private let guestRadio = NSButton(radioButtonWithTitle: L("게스트"), target: nil, action: nil)
    private let userField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private var connectButton: NSButton!
    private var cancelButton: NSButton!
    private var forgetButton: NSButton!
    private var requestID: AsyncRequestID?
    private var isConnecting = false

    init() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = L("서버에 연결")
        super.init(window: panel)
        buildUI()
        reloadServerList()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window else { return }

        addressBox.placeholderString = L("smb://서버주소/공유폴더")
        addressBox.completes = true
        addressBox.delegate = self
        addressBox.numberOfVisibleItems = 10

        userRadio.target = self
        userRadio.action = #selector(modeChanged(_:))
        guestRadio.target = self
        guestRadio.action = #selector(modeChanged(_:))
        userRadio.state = .on

        userField.placeholderString = L("사용자 이름")
        passwordField.placeholderString = L("암호")

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = L("암호는 저장하지 않습니다. 연결할 때마다 입력하세요.")

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        connectButton = NSButton(title: L("연결"), target: self, action: #selector(connectClicked(_:)))
        connectButton.keyEquivalent = "\r"
        cancelButton = NSButton(title: L("취소"), target: self, action: #selector(cancelClicked(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        forgetButton = NSButton(title: L("목록에서 지우기"), target: self, action: #selector(forgetClicked(_:)))
        forgetButton.controlSize = .small

        let grid = NSGridView(views: [
            [label(L("서버 주소:")), addressBox],
            [NSGridCell.emptyContentView, forgetButton],
            [label(L("연결 방식:")), NSStackView(views: [userRadio, guestRadio])],
            [label(L("이름:")), userField],
            [label(L("암호:")), passwordField],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 1).width = 300

        let buttons = NSStackView(views: [spinner, NSView(), cancelButton, connectButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [grid, statusLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 440),
            statusLabel.widthAnchor.constraint(equalToConstant: 400),
            buttons.widthAnchor.constraint(equalToConstant: 400),
        ])
        window.contentView = content
        window.initialFirstResponder = addressBox
    }

    private func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    private func reloadServerList() {
        addressBox.removeAllItems()
        addressBox.addItems(withObjectValues: ServerStore.servers.map(\.address))
        if let first = ServerStore.servers.first, addressBox.stringValue.isEmpty {
            addressBox.stringValue = first.address
            apply(first)
        }
        forgetButton.isEnabled = !ServerStore.servers.isEmpty
    }

    /// 목록에서 서버를 고르면 저장해 둔 사용자 이름·연결 방식을 채운다 (암호는 비워 둔다).
    func comboBoxSelectionDidChange(_ notification: Notification) {
        let index = addressBox.indexOfSelectedItem
        let list = ServerStore.servers
        guard index >= 0, index < list.count else { return }
        apply(list[index])
    }

    private func apply(_ server: SavedServer) {
        userRadio.state = server.guest ? .off : .on
        guestRadio.state = server.guest ? .on : .off
        userField.stringValue = server.user ?? ""
        passwordField.stringValue = ""
        updateFieldsEnabled()
    }

    @objc private func modeChanged(_ sender: NSButton) {
        userRadio.state = sender === userRadio ? .on : .off
        guestRadio.state = sender === guestRadio ? .on : .off
        updateFieldsEnabled()
    }

    private func updateFieldsEnabled() {
        let asUser = userRadio.state == .on
        userField.isEnabled = asUser && !isConnecting
        passwordField.isEnabled = asUser && !isConnecting
    }

    private func setConnecting(_ connecting: Bool) {
        isConnecting = connecting
        addressBox.isEnabled = !connecting
        userRadio.isEnabled = !connecting
        guestRadio.isEnabled = !connecting
        forgetButton.isEnabled = !connecting && !ServerStore.servers.isEmpty
        connectButton.isEnabled = !connecting
        updateFieldsEnabled()
        if connecting { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    private func showStatus(_ text: String, isError: Bool) {
        statusLabel.stringValue = text
        statusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    // MARK: - 버튼

    @objc private func forgetClicked(_ sender: Any?) {
        let address = addressBox.stringValue
        ServerStore.forget(address: address)
        addressBox.stringValue = ""
        userField.stringValue = ""
        passwordField.stringValue = ""
        reloadServerList()
    }

    @objc private func cancelClicked(_ sender: Any?) {
        if isConnecting {
            SMBConnector.cancel(requestID)
            requestID = nil
            setConnecting(false)
        }
        close(withPasswordCleared: true)
    }

    @objc private func connectClicked(_ sender: Any?) {
        let url: URL
        do {
            url = try SMBConnector.normalizedURL(from: addressBox.stringValue)
        } catch {
            showStatus(error.localizedDescription, isError: true)
            return
        }
        let guest = guestRadio.state == .on
        let user = userField.stringValue.trimmingCharacters(in: .whitespaces)
        if !guest && user.isEmpty && url.user == nil {
            showStatus(L("사용자 이름을 입력하거나 게스트로 연결하세요."), isError: true)
            return
        }

        setConnecting(true)
        showStatus(LF("%@에 연결하는 중…", "\(url.host ?? L("서버"))"), isError: false)
        let password = passwordField.stringValue
        requestID = SMBConnector.mount(url, user: user.isEmpty ? nil : user, password: password,
                                       guest: guest) { [weak self] result in
            guard let self else { return }
            self.requestID = nil
            self.setConnecting(false)
            switch result {
            case .success(let mountURL):
                ServerStore.remember(SavedServer(address: url.absoluteString,
                                                 user: guest || user.isEmpty ? nil : user,
                                                 guest: guest))
                self.close(withPasswordCleared: true)
                self.onConnected?(mountURL)
            case .failure(let error) where error.isAlreadyMounted:
                // 이미 연결된 공유 폴더면 그 위치로 이동한다
                ServerStore.remember(SavedServer(address: url.absoluteString,
                                                 user: guest || user.isEmpty ? nil : user,
                                                 guest: guest))
                let share = url.lastPathComponent
                let guess = URL(fileURLWithPath: "/Volumes", isDirectory: true).appendingPathComponent(share)
                self.close(withPasswordCleared: true)
                if FileManager.default.fileExists(atPath: guess.path) {
                    self.onConnected?(guess)
                }
            case .failure(let error) where error.isCancelled:
                self.showStatus(L("연결을 취소했습니다."), isError: false)
            case .failure(let error):
                self.passwordField.stringValue = ""
                self.showStatus(error.message, isError: true)
            }
        }
    }

    private func close(withPasswordCleared clear: Bool) {
        if clear { passwordField.stringValue = "" }
        guard let sheet = window else { return }
        if let parent = sheet.sheetParent {
            parent.endSheet(sheet)
        } else {
            sheet.orderOut(nil)
        }
    }

    /// 메인 윈도우 위에 시트로 띄운다.
    func present(over parent: NSWindow) {
        reloadServerList()
        showStatus(L("암호는 저장하지 않습니다. 연결할 때마다 입력하세요."), isError: false)
        setConnecting(false)
        guard let sheet = window else { return }
        parent.beginSheet(sheet)
        sheet.makeFirstResponder(addressBox.stringValue.isEmpty ? addressBox : (userRadio.state == .on ? passwordField : addressBox))
    }
}
