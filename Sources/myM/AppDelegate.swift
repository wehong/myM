import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    private var settingsWindowController: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.registerDefaults()
        AppSettings.applyAppearance()   // 창을 만들기 전에 화면 모드부터 적용
        AppLog.pruneOldLogs()            // NF-22: 30일 지난 로그 정리
        AppLog.write(LF("myM %@ 시작", "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")"))
        NSApp.mainMenu = MainMenu.build(appDelegate: self)

        let wc = MainWindowController()
        mainWindowController = wc
        wc.showWindow(nil)
        wc.focusActivePane()
        NSApp.activate()

        showFullDiskAccessNoticeIfNeeded()
        // 4.8 서비스 ▸: 목록에서 고른 파일을 서비스에 넘길 수 있다고 알린다
        NSApp.registerServicesMenuSendTypes([.fileURL, .URL, .string], returnTypes: [])
        // NF-10: 지난번에 복사 도중 강제 종료됐으면 완성되지 않은 항목을 알린다
        Task { @MainActor in TransferJournal.reportLeftovers() }
    }

    /// OP-11: 앱 정보 창에 라이선스를 표시한다. 전체 문구는 앱 번들의 Contents/Resources/LICENSE에도 있다.
    @objc func showAboutPanel(_ sender: Any?) {
        let text = L("MIT 라이선스 · Copyright © 2026 wehong") + "\n\n"
            + L("외부 라이브러리를 쓰지 않습니다. Apple 시스템 프레임워크(AppKit, Quartz, AVFoundation, NetFS)만 사용합니다.") + "\n\n"
            + L("라이선스 전문은 앱 번들 안의 Contents/Resources/LICENSE 파일에 있습니다.")
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let credits = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// FN-24: 작업 중에 끝내려 하면 경고한다. 끝내기로 하면 작업을 모두 취소하고,
    /// 반쯤 복사된 파일이 정리된 뒤에 종료한다.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard TransferCenter.shared.hasActiveJobs else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("진행 중인 작업이 있습니다")
        alert.informativeText = L("지금 종료하면 진행 중인 작업을 취소합니다. 복사·이동이 끝나지 않은 항목은 원래 자리에 그대로 남고, 이미 영구 삭제한 항목은 되돌릴 수 없습니다.")
        alert.addButton(withTitle: L("작업 계속"))
        alert.addButton(withTitle: L("취소하고 종료"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        AppLog.write(L("종료: 진행 중인 작업 취소"))
        TransferCenter.shared.cancelAll {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        IconFolderStore.shared.saveIfNeeded()
        AppLog.write(L("myM 종료"))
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
        alert.messageText = L("전체 디스크 접근 권한이 꺼져 있습니다")
        alert.informativeText = L("""
            이 권한이 없으면 일부 폴더(메일, Safari, 다른 앱의 데이터 등)를 열 수 없습니다.

            1. 아래 "시스템 설정 열기"를 누릅니다.
            2. 전체 디스크 접근 권한 목록에서 myM을 켭니다. 없으면 '+'로 myM을 추가합니다.
            3. myM을 종료했다가 다시 실행합니다.
            """)
        alert.addButton(withTitle: L("시스템 설정 열기"))
        alert.addButton(withTitle: L("나중에"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L("다시 보지 않기")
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
