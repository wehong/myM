import AppKit

/// 메인 메뉴. 단축키는 요구서 5장 표를 따른다.
@MainActor
enum MainMenu {
    static func build(appDelegate: AppDelegate) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu(appDelegate)))
        main.addItem(submenu(fileMenu()))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(goMenu()))
        let windowMenu = windowMenu()
        main.addItem(submenu(windowMenu))
        NSApp.windowsMenu = windowMenu
        return main
    }

    // MARK: - 메뉴별 구성

    private static func appMenu(_ delegate: AppDelegate) -> NSMenu {
        let m = NSMenu(title: "myM")
        m.addItem(item("myM에 관하여", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        m.addItem(.separator())
        let settings = item("설정…", #selector(AppDelegate.showSettings(_:)), ",")
        settings.target = delegate
        m.addItem(settings)
        m.addItem(.separator())
        let services = NSMenuItem(title: "서비스", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "서비스")
        services.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        m.addItem(services)
        m.addItem(.separator())
        m.addItem(item("myM 가리기", #selector(NSApplication.hide(_:)), "h"))
        m.addItem(item("기타 가리기", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        m.addItem(item("모두 보기", #selector(NSApplication.unhideAllApplications(_:))))
        m.addItem(.separator())
        m.addItem(item("myM 종료", #selector(NSApplication.terminate(_:)), "q"))
        return m
    }

    private static func fileMenu() -> NSMenu {
        let m = NSMenu(title: "파일")
        m.addItem(item("새 폴더", #selector(FilePaneViewController.newFolder(_:)), "n", [.command, .shift]))
        m.addItem(item("열기", #selector(FilePaneViewController.openSelection(_:)), fn(NSDownArrowFunctionKey)))
        m.addItem(.separator())
        m.addItem(item("다른 페인으로 복사", #selector(FilePaneViewController.copyToOtherPane(_:)), fn(NSF5FunctionKey), []))
        m.addItem(item("다른 페인으로 이동", #selector(FilePaneViewController.moveToOtherPane(_:)), fn(NSF6FunctionKey), []))
        // F5/F6 대체 단축키 (Fn 없이 쓰기 위함). 메뉴에는 보이지 않는다.
        m.addItem(hidden(item("다른 페인으로 복사", #selector(FilePaneViewController.copyToOtherPane(_:)), "c", [.command, .shift])))
        m.addItem(hidden(item("다른 페인으로 이동", #selector(FilePaneViewController.moveToOtherPane(_:)), "m", [.command, .shift])))
        m.addItem(.separator())
        m.addItem(item("이름 변경", #selector(FilePaneViewController.renameSelection(_:))))
        m.addItem(item("휴지통으로 이동", #selector(FilePaneViewController.moveToTrash(_:)), "\u{8}"))
        m.addItem(item("영구 삭제…", #selector(FilePaneViewController.deletePermanently(_:)), "\u{8}", [.command, .option]))
        m.addItem(.separator())
        m.addItem(item("즐겨찾기 추가", #selector(MainWindowController.addToFavorites(_:)), "t", [.command, .control]))
        m.addItem(.separator())
        m.addItem(item("Finder에서 보기", #selector(FilePaneViewController.revealInFinder(_:))))
        m.addItem(item("터미널에서 열기", #selector(FilePaneViewController.openInTerminal(_:))))
        m.addItem(.separator())
        m.addItem(item("윈도우 닫기", #selector(NSWindow.performClose(_:)), "w"))
        return m
    }

    private static func editMenu() -> NSMenu {
        let m = NSMenu(title: "편집")
        m.addItem(item("실행 취소", Selector(("undo:")), "z"))
        m.addItem(item("실행 복귀", Selector(("redo:")), "z", [.command, .shift]))
        m.addItem(.separator())
        m.addItem(item("잘라내기", #selector(NSText.cut(_:)), "x"))
        m.addItem(item("복사하기", #selector(NSText.copy(_:)), "c"))
        m.addItem(item("붙여넣기", #selector(NSText.paste(_:)), "v"))
        m.addItem(item("이동하여 붙여넣기", #selector(FilePaneViewController.pasteAsMove(_:)), "v", [.command, .option]))
        m.addItem(item("전체 선택", #selector(NSText.selectAll(_:)), "a"))
        m.addItem(.separator())
        m.addItem(item("경로 복사", #selector(FilePaneViewController.copyPathToClipboard(_:)), "c", [.command, .option]))
        return m
    }

    private static func viewMenu() -> NSMenu {
        let m = NSMenu(title: "보기")
        m.addItem(item("숨김 파일 표시", #selector(FilePaneViewController.toggleHiddenFiles(_:)), ".", [.command, .shift]))
        m.addItem(.separator())
        m.addItem(item("사이드바 표시/숨기기", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .option]))
        m.addItem(item("인스펙터 표시/숨기기", #selector(NSSplitViewController.toggleInspector(_:)), "i", [.command, .option]))
        m.addItem(.separator())
        m.addItem(item("새로 고침", #selector(FilePaneViewController.refresh(_:)), "r"))
        m.addItem(.separator())
        m.addItem(item("두 페인 경로 맞바꾸기", #selector(MainWindowController.swapPanes(_:)), "u"))
        m.addItem(item("다른 페인을 같은 경로로", #selector(MainWindowController.syncOtherPane(_:)), "="))
        m.addItem(.separator())
        m.addItem(item("전체 화면", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))
        return m
    }

    private static func goMenu() -> NSMenu {
        let m = NSMenu(title: "이동")
        m.addItem(item("뒤로", #selector(FilePaneViewController.goBack(_:)), "["))
        m.addItem(item("앞으로", #selector(FilePaneViewController.goForward(_:)), "]"))
        m.addItem(item("상위 폴더", #selector(FilePaneViewController.goUp(_:)), fn(NSUpArrowFunctionKey)))
        m.addItem(.separator())
        m.addItem(item("홈", #selector(FilePaneViewController.goHome(_:)), "h", [.command, .shift]))
        m.addItem(item("데스크탑", #selector(FilePaneViewController.goDesktop(_:)), "d", [.command, .shift]))
        m.addItem(item("다운로드", #selector(FilePaneViewController.goDownloads(_:)), "l", [.command, .option]))
        m.addItem(item("응용 프로그램", #selector(FilePaneViewController.goApplications(_:)), "a", [.command, .shift]))
        m.addItem(.separator())
        m.addItem(item("폴더로 이동…", #selector(FilePaneViewController.goToPath(_:)), "g", [.command, .shift]))
        m.addItem(item("서버에 연결…", #selector(MainWindowController.connectToServer(_:)), "k"))
        return m
    }

    private static func windowMenu() -> NSMenu {
        let m = NSMenu(title: "윈도우")
        m.addItem(item("최소화", #selector(NSWindow.performMiniaturize(_:)), "m"))
        m.addItem(item("확대/축소", #selector(NSWindow.performZoom(_:))))
        return m
    }

    // MARK: - 도우미

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String,
                             _ action: Selector?,
                             _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        return item
    }

    private static func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    /// 기능 키(F5, 화살표 등)를 메뉴 단축키 문자열로 바꾼다.
    private static func fn(_ code: Int) -> String {
        guard let scalar = UnicodeScalar(UInt32(code)) else { return "" }
        return String(Character(scalar))
    }
}
