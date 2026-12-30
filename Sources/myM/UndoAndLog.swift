import AppKit

// MARK: - 실행 취소 (FN-33)

/// 파일 작업의 실행 취소·다시 실행. 메인 윈도우의 실행 취소 관리자로 쓰인다 (편집 > 실행 취소, ⌘Z).
/// 되돌리는 방법:
/// - 이름 변경 → 원래 이름으로
/// - 휴지통으로 이동 → 휴지통에서 원래 자리로
/// - 이동 → 원래 자리로 다시 이동
/// - 복사·복제·새 폴더·별칭·링크 → 만든 항목을 휴지통으로
/// 대치·병합·영구 삭제는 원래 상태를 남겨 두지 않으므로 되돌릴 수 없다.
@MainActor
final class FileUndo: NSObject {
    static let shared = FileUndo()

    let manager: UndoManager = {
        let m = UndoManager()
        m.levelsOfUndo = 50
        return m
    }()

    /// 실행 취소로 파일이 바뀐 뒤 목록을 새로 읽게 한다
    var onChange: (() -> Void)?
    /// 이름 변경을 되돌리거나 다시 실행했을 때, 그 폴더를 보던 페인이 새 경로를 따라가게 한다
    var onRename: ((_ old: URL, _ new: URL) -> Void)?

    private override init() {}

    // MARK: 등록

    func registerRename(from old: URL, to new: URL) {
        manager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.performMove([(new, old)], name: L("이름 변경")) }
        }
        manager.setActionName(L("이름 변경"))
    }

    func registerTrash(_ pairs: [(original: URL, trashed: URL)], name: String = L("휴지통으로 이동")) {
        manager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restoreFromTrash(pairs, name: name) }
        }
        manager.setActionName(name)
    }

    /// 새로 만든 항목: 실행 취소하면 휴지통으로 보낸다
    func registerCreate(_ urls: [URL], name: String) {
        manager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.trashAgain(urls, name: name) }
        }
        manager.setActionName(name)
    }

    func registerTransfer(_ pairs: [(source: URL, destination: URL)], mode: TransferMode, name: String) {
        switch mode {
        case .copy:
            registerCreate(pairs.map(\.destination), name: name)
        case .move:
            let back = pairs.map { (from: $0.destination, to: $0.source) }
            manager.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated { target.performMove(back, name: name) }
            }
            manager.setActionName(name)
        }
    }

    // MARK: 실행

    /// from → to 로 옮기고, 반대 방향을 다시 등록한다 (다시 실행용)
    private func performMove(_ moves: [(from: URL, to: URL)], name: String) {
        var done: [(from: URL, to: URL)] = []
        var errors: [String] = []
        for move in moves {
            do {
                if FileManager.default.fileExists(atPath: move.to.path) {
                    throw CocoaError(.fileWriteFileExists)
                }
                try FileManager.default.moveItem(at: move.from, to: move.to)
                done.append(move)
                // 같은 폴더 안에서 옮긴 것은 이름만 바뀐 것이다
                if move.from.deletingLastPathComponent().standardizedFileURL.path
                    == move.to.deletingLastPathComponent().standardizedFileURL.path {
                    onRename?(move.from, move.to)
                }
            } catch {
                errors.append("\(move.from.lastPathComponent): \(FileErrorAdvice.describe(error))")
            }
        }
        let inverse = done.map { (from: $0.to, to: $0.from) }
        manager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.performMove(inverse, name: name) }
        }
        manager.setActionName(name)
        finish(name, count: done.count, errors: errors)
    }

    private func restoreFromTrash(_ pairs: [(original: URL, trashed: URL)], name: String) {
        var restored: [URL] = []
        var errors: [String] = []
        for pair in pairs {
            do {
                if FileManager.default.fileExists(atPath: pair.original.path) {
                    throw CocoaError(.fileWriteFileExists)
                }
                try FileManager.default.moveItem(at: pair.trashed, to: pair.original)
                restored.append(pair.original)
            } catch {
                errors.append("\(pair.original.lastPathComponent): \(FileErrorAdvice.describe(error))")
            }
        }
        manager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.trashAgain(restored, name: name) }
        }
        manager.setActionName(name)
        finish(name, count: restored.count, errors: errors)
    }

    private func trashAgain(_ urls: [URL], name: String) {
        var pairs: [(original: URL, trashed: URL)] = []
        var errors: [String] = []
        for url in urls {
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                if let trashed = resulting as URL? { pairs.append((url, trashed)) }
            } catch {
                errors.append("\(url.lastPathComponent): \(FileErrorAdvice.describe(error))")
            }
        }
        manager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restoreFromTrash(pairs, name: name) }
        }
        manager.setActionName(name)
        finish(name, count: pairs.count, errors: errors)
    }

    private func finish(_ name: String, count: Int, errors: [String]) {
        let verb = manager.isUndoing ? L("실행 취소") : L("다시 실행")
        AppLog.write(LF("%@: %@ %@개", "\(verb)", "\(name)", "\(count)") + (errors.isEmpty ? "" : L(" — 실패: ") + errors.joined(separator: " / ")))
        onChange?()
        if !errors.isEmpty {
            FileOperations.showErrors(title: LF("%@하지 못한 항목이 있습니다", "\(verb)"), errors, window: NSApp.mainWindow)
        }
    }
}

// MARK: - 작업 로그 (NF-22)

/// 파일 작업과 오류를 ~/Library/Logs/myM/myM-날짜.log 에 남긴다. 30일이 지난 로그는 지운다.
enum AppLog {
    private static let queue = DispatchQueue(label: "io.github.wehong.myM.log")

    static var folderURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/myM", isDirectory: true)
    }

    static func write(_ message: String) {
        let now = Date()
        let folder = folderURL
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let day = DateFormatter()
            day.locale = Locale(identifier: "en_US_POSIX")
            day.dateFormat = "yyyy-MM-dd"
            let time = DateFormatter()
            time.locale = Locale(identifier: "en_US_POSIX")
            time.dateFormat = "HH:mm:ss"
            let file = folder.appendingPathComponent("myM-\(day.string(from: now)).log")
            guard let data = "\(time.string(from: now)) \(message)\n".data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: file)
            }
        }
    }

    /// 앱을 시작할 때 30일이 지난 로그 파일을 지운다
    static func pruneOldLogs(keepingDays days: Int = 30) {
        let folder = folderURL
        queue.async {
            let fm = FileManager.default
            let limit = Date().addingTimeInterval(-Double(days) * 24 * 3600)
            guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
            for file in files where file.pathExtension == "log" {
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if date < limit { try? fm.removeItem(at: file) }
            }
        }
    }
}
