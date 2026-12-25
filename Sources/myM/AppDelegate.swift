import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var settingsWindowController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.registerDefaults()
        AppSettings.applyAppearance()   // 창을 만들기 전에 화면 모드부터 적용
        NSApp.mainMenu = MainMenu.build(appDelegate: self)

        let wc = MainWindowController()
        mainWindowController = wc
        wc.showWindow(nil)
        wc.focusActivePane()
        NSApp.activate()

        showFullDiskAccessNoticeIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindowController == nil {
            let swc = SettingsWindowController()
            swc.onResetLayout = { [weak self] in
                self?.mainWindowController?.resetLayout()
            }
            settingsWindowController = swc
        }
        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    // OP-07: 전체 디스크 접근 권한이 꺼져 있으면 시작할 때마다 경고한다.
    // "다시 보지 않기"를 고르면 더 이상 띄우지 않는다 (설정 > 권한에서는 계속 확인 가능).
    private func showFullDiskAccessNoticeIfNeeded() {
        guard Permissions.hasFullDiskAccess() == false,
              !UserDefaults.standard.bool(forKey: AppSettings.Key.fdaNoticeSuppressed),
              let window = mainWindowController?.window else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "전체 디스크 접근 권한이 꺼져 있습니다"
        alert.informativeText = """
            이 권한이 없으면 일부 폴더(메일, Safari, 다른 앱의 데이터 등)를 열 수 없습니다.

            1. 아래 "시스템 설정 열기"를 누릅니다.
            2. 전체 디스크 접근 권한 목록에서 myM을 켭니다. 없으면 '+'로 myM을 추가합니다.
            3. myM을 종료했다가 다시 실행합니다.
            """
        alert.addButton(withTitle: "시스템 설정 열기")
        alert.addButton(withTitle: "나중에")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "다시 보지 않기"
        alert.beginSheetModal(for: window) { response in
            if alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(true, forKey: AppSettings.Key.fdaNoticeSuppressed)
            }
            if response == .alertFirstButtonReturn {
                Permissions.openFullDiskAccessSettings()
            }
        }
    }
}
