import AppKit
import UniformTypeIdentifiers

enum TransferMode: Sendable {
    case copy, move
}

enum ConflictChoice: Sendable {
    case replace, skip, keepBoth
}

/// 복사·이동·삭제. 충돌 여부는 메인 스레드에서 먼저 묻고, 실제 파일 작업은 백그라운드에서 한다 (FN-20).
@MainActor
enum FileOperations {
    private struct Step: Sendable {
        let source: URL
        let destination: URL
        let choice: ConflictChoice?
    }

    // MARK: - 복사 / 이동 (FN-10 ~ FN-17)

    static func transfer(_ sources: [URL],
                         to destinationDir: URL,
                         mode: TransferMode,
                         window: NSWindow?,
                         completion: @escaping @MainActor () -> Void) {
        let fm = FileManager.default
        let destDir = destinationDir.standardizedFileURL
        var steps: [Step] = []
        var applyToAll: ConflictChoice?

        for rawSource in sources {
            let source = rawSource.standardizedFileURL

            // FN-17: 자기 자신이나 하위 폴더로는 보낼 수 없다
            if destDir.path == source.path || destDir.path.hasPrefix(source.path + "/") {
                showError("\"\(source.lastPathComponent)\"을(를) 자기 자신이나 그 하위 폴더로 \(mode == .copy ? "복사" : "이동")할 수 없습니다.", window: window)
                continue
            }

            let sameFolder = source.deletingLastPathComponent().standardizedFileURL.path == destDir.path
            if mode == .move && sameFolder { continue }   // 같은 자리로 이동 = 할 일 없음

            let destination = destDir.appendingPathComponent(source.lastPathComponent)
            var choice: ConflictChoice?
            if fm.fileExists(atPath: destination.path) || isBrokenSymlink(destination) {
                if sameFolder {
                    choice = .keepBoth    // 같은 폴더에 복사 = 사본 만들기
                } else if let all = applyToAll {
                    choice = all
                } else {
                    guard let answer = askConflict(name: source.lastPathComponent,
                                                   isFolder: isDirectory(destination),
                                                   moreToCome: sources.count > 1) else {
                        return   // 취소: 작업 전체를 중단
                    }
                    choice = answer.choice
                    if answer.applyToAll { applyToAll = answer.choice }
                }
            }
            if choice == .skip { continue }
            steps.append(Step(source: source, destination: destination, choice: choice))
        }

        guard !steps.isEmpty else { return }

        // FN-21: 작업 창에 진행 상황을 보여 준다
        let job = TransferJob(title: mode == .copy ? "복사" : "이동", itemCount: steps.count)
        let counter = job.counter
        TransferCenter.shared.start(job, near: window)

        Task.detached(priority: .userInitiated) {
            // 전체 크기를 먼저 계산 (같은 볼륨 안의 이동은 즉시 끝나므로 계산하지 않는다)
            var sizes: [Int64] = []
            for step in steps {
                let instant = mode == .move && step.source.isOnSameVolume(as: step.destination.deletingLastPathComponent())
                sizes.append(instant ? 0 : CopyEngine.size(of: step.source))
                if counter.isCancelled { break }
            }
            counter.setTotal(sizes.reduce(0, +))

            var errors: [String] = []
            var cancelled = false
            for (index, step) in steps.enumerated() {
                if counter.isCancelled { cancelled = true; break }
                counter.beginItem(index: index, name: step.source.lastPathComponent)
                let baseline = counter.completed
                do {
                    try perform(step, mode: mode, counter: counter)
                    counter.finishItem(baseline: baseline, itemBytes: index < sizes.count ? sizes[index] : 0)
                } catch let error as CocoaError where error.code == .userCancelled {
                    cancelled = true
                    break
                } catch {
                    errors.append("\(step.source.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let failures = errors
            let wasCancelled = cancelled
            await MainActor.run {
                TransferCenter.shared.finish(job)
                completion()
                if !failures.isEmpty {
                    showErrors(title: "일부 항목을 처리하지 못했습니다", failures, window: window)
                } else if wasCancelled {
                    showError("\(mode == .copy ? "복사를" : "이동을") 취소했습니다. 끝나지 않은 항목은 원래 자리에 그대로 있습니다.", window: window)
                }
            }
        }
    }

    nonisolated private static func perform(_ step: Step, mode: TransferMode, counter: ProgressCounter) throws {
        let fm = FileManager.default
        let target: URL
        switch step.choice {
        case .skip:
            return
        case .keepBoth:
            target = uniqueURL(for: step.destination)
        case .replace:
            // NF-11: 임시 이름으로 완성한 뒤 교체
            let temp = step.destination.deletingLastPathComponent()
                .appendingPathComponent(".\(step.destination.lastPathComponent).mym-\(UUID().uuidString)")
            try transferItem(step.source, to: temp, mode: mode, counter: counter)
            do {
                _ = try fm.replaceItemAt(step.destination, withItemAt: temp)
            } catch {
                if mode == .copy { try? fm.removeItem(at: temp) }
                throw error
            }
            return
        case nil:
            target = step.destination
        }
        try transferItem(step.source, to: target, mode: mode, counter: counter)
    }

    /// 복사는 copyfile로 진행률을 보고한다. 이동은 같은 볼륨이면 이름만 바꾸고(즉시),
    /// 다른 볼륨이면 복사가 끝까지 성공한 뒤에 원본을 지운다 (FN-14).
    nonisolated private static func transferItem(_ source: URL, to target: URL, mode: TransferMode,
                                                 counter: ProgressCounter) throws {
        switch mode {
        case .copy:
            try CopyEngine.copy(from: source, to: target, counter: counter)
        case .move:
            if source.isOnSameVolume(as: target.deletingLastPathComponent()) {
                try FileManager.default.moveItem(at: source, to: target)
            } else {
                try CopyEngine.copy(from: source, to: target, counter: counter)
                try FileManager.default.removeItem(at: source)
            }
        }
    }

    /// "이름 2.확장자" 형식으로 겹치지 않는 이름을 만든다.
    nonisolated static func uniqueURL(for url: URL) -> URL {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        var candidate = url
        while fm.fileExists(atPath: candidate.path) || isBrokenSymlink(candidate) {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            candidate = dir.appendingPathComponent(name)
            n += 1
        }
        return candidate
    }

    nonisolated private static func isBrokenSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
            && !FileManager.default.fileExists(atPath: url.path)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    // FN-13: 이름 충돌 시 선택지
    private static func askConflict(name: String, isFolder: Bool, moreToCome: Bool) -> (choice: ConflictChoice, applyToAll: Bool)? {
        let alert = NSAlert()
        alert.messageText = "\"\(name)\" 항목이 이미 있습니다"
        alert.informativeText = isFolder
            ? "대치하면 기존 폴더와 그 안의 내용이 모두 바뀝니다. (폴더 병합은 다음 버전에서 지원)"
            : "대치하면 기존 파일을 덮어씁니다."
        alert.addButton(withTitle: "대치")
        alert.addButton(withTitle: "둘 다 유지")
        alert.addButton(withTitle: "건너뛰기")
        alert.addButton(withTitle: "모두 취소")
        if moreToCome {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "나머지 항목에 모두 적용"
        }
        let response = alert.runModal()
        let all = alert.suppressionButton?.state == .on
        switch response {
        case .alertFirstButtonReturn: return (.replace, all)
        case .alertSecondButtonReturn: return (.keepBoth, all)
        case .alertThirdButtonReturn: return (.skip, all)
        default: return nil
        }
    }

    // MARK: - 삭제 (FN-30 ~ FN-32)

    static func trash(_ urls: [URL], window: NSWindow?, completion: @escaping @MainActor () -> Void) {
        var notTrashed: [URL] = []
        var firstReason: String?
        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                notTrashed.append(url)
                if firstReason == nil { firstReason = error.localizedDescription }
            }
        }
        completion()
        if !notTrashed.isEmpty {
            // FN-32: 휴지통을 쓸 수 없는 위치(일부 네트워크·외장 볼륨 등)는 영구 삭제 여부를 묻는다
            confirmPermanentDelete(notTrashed,
                                   reason: "휴지통으로 옮길 수 없습니다. (\(firstReason ?? "알 수 없는 이유"))",
                                   window: window,
                                   completion: completion)
        }
    }

    static func deletePermanently(_ urls: [URL], window: NSWindow?, completion: @escaping @MainActor () -> Void) {
        confirmPermanentDelete(urls, reason: nil, window: window, completion: completion)
    }

    // FN-31: 영구 삭제는 반드시 확인
    private static func confirmPermanentDelete(_ urls: [URL], reason: String?, window: NSWindow?,
                                               completion: @escaping @MainActor () -> Void) {
        guard !urls.isEmpty else { return }
        let names = urls.prefix(5).map { "• \($0.lastPathComponent)" }.joined(separator: "\n")
        let more = urls.count > 5 ? "\n외 \(urls.count - 5)개" : ""
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "\(urls.count)개 항목을 영구 삭제할까요?"
        alert.informativeText = [reason, "이 작업은 되돌릴 수 없습니다.", names + more]
            .compactMap { $0 }
            .joined(separator: "\n\n")
        alert.addButton(withTitle: "영구 삭제")
        alert.addButton(withTitle: "취소")
        alert.buttons.first?.hasDestructiveAction = true

        let run = {
            var errors: [String] = []
            for url in urls {
                do { try FileManager.default.removeItem(at: url) }
                catch { errors.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
            completion()
            if !errors.isEmpty {
                showErrors(title: "삭제하지 못한 항목이 있습니다", errors, window: window)
            }
        }

        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { run() }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            run()
        }
    }

    // MARK: - 오류 표시 (NF-20)

    static func showError(_ message: String, window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = message
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    static func showErrors(title: String, _ lines: [String], window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = lines.prefix(10).joined(separator: "\n")
            + (lines.count > 10 ? "\n외 \(lines.count - 10)건" : "")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

/// 연결 앱 (FN-40 ~ FN-43)
@MainActor
enum OpenWith {
    struct Candidates {
        let defaultApp: URL?
        let apps: [URL]   // 기본 앱 제외, 이름순
    }

    static func candidates(for urls: [URL]) -> Candidates {
        let ws = NSWorkspace.shared
        guard let first = urls.first else { return Candidates(defaultApp: nil, apps: []) }

        // FN-43: 여러 파일이면 모두 열 수 있는 앱만
        var common = ws.urlsForApplications(toOpen: first).map(\.standardizedFileURL)
        for url in urls.dropFirst() {
            let set = Set(ws.urlsForApplications(toOpen: url).map(\.standardizedFileURL))
            common = common.filter { set.contains($0) }
        }

        let defaults = Set(urls.compactMap { ws.urlForApplication(toOpen: $0)?.standardizedFileURL })
        let defaultApp = defaults.count == 1 ? defaults.first : nil

        var seen = Set<URL>()
        let others = common
            .filter { $0 != defaultApp && seen.insert($0).inserted }
            .sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
        return Candidates(defaultApp: defaultApp, apps: others)
    }

    static func displayName(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path)
    }

    static func icon(_ app: URL) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: app.path)
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    static func open(_ urls: [URL], with app: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            let message = error.localizedDescription
            Task { @MainActor in
                FileOperations.showError("앱으로 열 수 없습니다: \(message)", window: NSApp.keyWindow)
            }
        }
    }

    /// FN-42: "기타…" — 응용 프로그램 폴더에서 직접 고른다.
    static func chooseOther(for urls: [URL], window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.prompt = "열기"
        panel.message = "파일을 열 앱을 선택하세요."
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let app = panel.url {
                open(urls, with: app)
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }
}
