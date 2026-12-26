import AppKit

// MARK: - 완성되지 않은 파일 기록 (NF-10)

/// 복사가 진행 중인 대상 경로를 디스크에 적어 둔다. 복사가 끝나면(성공·실패·취소 모두) 지운다.
/// 앱이 강제 종료되면 기록이 남으므로, 다음 실행 때 그 경로를 사용자에게 알린다.
/// 기록 위치: ~/Library/Application Support/myM/Journal/<UUID>.txt (한 줄에 대상 경로 하나)
enum TransferJournal {
    static let folderURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("myM/Journal", isDirectory: true)
    }()

    /// 복사를 시작하기 직전에 부른다. 돌려받은 표식을 `end`에 넘긴다.
    static func begin(_ target: URL) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let mark = folderURL.appendingPathComponent(UUID().uuidString + ".txt")
        do {
            try Data(target.path.utf8).write(to: mark, options: .atomic)
            return mark
        } catch {
            return nil   // 기록을 못 해도 복사는 계속한다
        }
    }

    static func end(_ mark: URL?) {
        guard let mark else { return }
        try? FileManager.default.removeItem(at: mark)
    }

    /// 지난번에 끝나지 않은 복사의 대상 중 아직 남아 있는 것. 기록은 읽은 뒤 지운다.
    static func takeLeftovers() -> [URL] {
        let fm = FileManager.default
        guard let marks = try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil) else { return [] }
        var result: [URL] = []
        for mark in marks where mark.pathExtension == "txt" {
            if let path = try? String(contentsOf: mark, encoding: .utf8), !path.isEmpty,
               fm.fileExists(atPath: path) || FileOperations.isBrokenSymlink(URL(fileURLWithPath: path)) {
                let url = URL(fileURLWithPath: path)
                if !result.contains(url) { result.append(url) }
            }
            try? fm.removeItem(at: mark)
        }
        return result
    }

    /// 앱을 시작할 때: 남은 항목이 있으면 알리고 처리 방법을 고르게 한다.
    @MainActor
    static func reportLeftovers() {
        let urls = takeLeftovers()
        guard !urls.isEmpty else { return }
        AppLog.write(LF("지난번에 끝나지 않은 복사: %@", "\(urls.map(\.path).joined(separator: ", "))"))
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("지난번에 끝나지 않은 복사가 있습니다")
        let list = urls.prefix(8).map { "• " + $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
            .joined(separator: "\n")
        alert.informativeText = LF("myM이 복사 도중 종료되어 아래 항목이 완성되지 않았을 수 있습니다. 원본은 그대로 있습니다.\n\n%@", list)
            + (urls.count > 8 ? LF("\n외 %@개", "\(urls.count - 8)") : "")
        alert.addButton(withTitle: L("휴지통으로 이동"))
        alert.addButton(withTitle: L("Finder에서 보기"))
        alert.addButton(withTitle: L("그대로 두기"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            var failed: [String] = []
            for url in urls {
                do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                catch { failed.append("\(url.lastPathComponent): \(FileErrorAdvice.describe(error))") }
            }
            AppLog.write(LF("완성되지 않은 항목을 휴지통으로 이동: %@개", "\(urls.count - failed.count)"))
            if !failed.isEmpty {
                FileOperations.showErrors(title: L("휴지통으로 옮기지 못한 항목이 있습니다"), failed, window: nil)
            }
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        default:
            break
        }
    }
}

// MARK: - 오류 원인과 대처 방법 (NF-20, NF-21)

/// 파일 작업 오류를 종류별로 나눠 "무엇이 문제인지 + 어떻게 하면 되는지"를 한두 문장으로 만든다.
enum FileErrorAdvice {
    enum Kind {
        case permission, noSpace, inUse, volumeGone, nameTooLong, invalidName, readOnly, notFound, tooLarge, exists, other
    }

    /// 권한 오류가 전체 디스크 접근 권한 때문일 수 있을 때 붙는 문장. 오류 창은 이 문장이 있으면
    /// "시스템 설정 열기" 버튼을 함께 보여 준다.
    static var fullDiskAccessHint: String {
        L("보호된 위치라면 설정 > 권한에서 전체 디스크 접근 권한을 켜고 myM을 다시 실행하세요.")
    }

    static func kind(of error: Error) -> Kind {
        let ns = error as NSError
        var posix: Int?
        if ns.domain == NSPOSIXErrorDomain { posix = ns.code }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            posix = posix ?? underlying.code
        }
        if let code = posix {
            switch Int32(code) {
            case EACCES, EPERM: return .permission
            case ENOSPC, EDQUOT: return .noSpace
            case EBUSY, ETXTBSY: return .inUse
            case ENXIO, ENODEV, EIO, ENOTCONN, ESTALE, ETIMEDOUT, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH:
                return .volumeGone
            case ENAMETOOLONG: return .nameTooLong
            case EILSEQ: return .invalidName
            case EROFS: return .readOnly
            case ENOENT: return .notFound
            case EFBIG: return .tooLarge
            case EEXIST, ENOTEMPTY: return .exists
            default: break
            }
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return .permission
            case NSFileWriteOutOfSpaceError: return .noSpace
            case NSFileLockingError: return .inUse
            case NSFileWriteVolumeReadOnlyError: return .readOnly
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .notFound
            case NSFileWriteInvalidFileNameError, NSFileReadInvalidFileNameError: return .invalidName
            case NSFileWriteFileExistsError: return .exists
            default: break
            }
        }
        return .other
    }

    /// 사람이 읽는 설명. 모르는 오류는 macOS의 설명을 그대로 쓴다.
    static func describe(_ error: Error) -> String {
        switch kind(of: error) {
        case .permission:
            let base = L("권한이 없습니다.")
            if Permissions.hasFullDiskAccess() != true {
                return base + " " + fullDiskAccessHint
            }
            return base + " " + L("인스펙터에서 이 항목의 권한을 확인하거나, 쓸 수 있는 다른 위치를 고르세요.")
        case .noSpace:
            return L("디스크 공간이 부족합니다. 대상 볼륨의 파일을 정리하거나 다른 볼륨을 고르세요.")
        case .inUse:
            return L("다른 앱이 이 파일을 사용하고 있습니다. 그 앱에서 파일을 닫은 뒤 다시 시도하세요.")
        case .volumeGone:
            return L("볼륨이 분리되었거나 연결이 끊겼습니다. 디스크나 네트워크 연결을 확인하고 다시 연결하세요.")
        case .nameTooLong:
            return L("이름이 너무 깁니다 (보통 255바이트까지, 한글은 한 글자에 3바이트). 이름을 줄인 뒤 다시 시도하세요.")
        case .invalidName:
            return L("대상 볼륨에서 쓸 수 없는 이름입니다. FAT32·exFAT에서는 : * ? \" < > | 같은 문자를 쓸 수 없습니다.")
        case .readOnly:
            return L("읽기 전용 볼륨입니다. 쓸 수 있는 다른 위치를 고르세요.")
        case .notFound:
            return L("항목을 찾을 수 없습니다. 다른 곳에서 옮기거나 지웠을 수 있으니 목록을 새로 고치세요.")
        case .tooLarge:
            return L("대상 볼륨이 이만큼 큰 파일을 저장할 수 없습니다 (FAT32는 4GB 미만). exFAT·APFS 볼륨을 쓰세요.")
        case .exists:
            return L("같은 이름의 항목이 이미 있습니다. 이름을 바꾸거나 다른 위치를 고르세요.")
        case .other:
            return error.localizedDescription
        }
    }
}
