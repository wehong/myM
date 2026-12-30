import AppKit
import UniformTypeIdentifiers

enum TransferMode: Sendable {
    case copy, move
}

enum ConflictChoice: Sendable {
    case replace, skip, keepBoth, merge
}

/// 복사·이동·삭제. 충돌 여부는 메인 스레드에서 먼저 묻고, 실제 파일 작업은 백그라운드에서 한다 (FN-20).
@MainActor
enum FileOperations {
    struct Step: Sendable {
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
        var applyToAllFolders: ConflictChoice?
        var autoSkipped = 0

        for rawSource in sources {
            let source = rawSource.standardizedFileURL

            // FN-17: 자기 자신이나 하위 폴더로는 보낼 수 없다
            if destDir.path == source.path || destDir.path.hasPrefix(source.path + "/") {
                showError(LF("\"%@\"을(를) 자기 자신이나 그 하위 폴더로 %@할 수 없습니다.", "\(source.lastPathComponent)", "\(mode == .copy ? L("복사") : L("이동"))"), window: window)
                continue
            }

            let sameFolder = source.deletingLastPathComponent().standardizedFileURL.path == destDir.path
            if mode == .move && sameFolder { continue }   // 같은 자리로 이동 = 할 일 없음

            let destination = destDir.appendingPathComponent(source.lastPathComponent)
            var choice: ConflictChoice?
            if fm.fileExists(atPath: destination.path) || isBrokenSymlink(destination) {
                let bothFolders = isRealDirectory(source) && isRealDirectory(destination)
                if sameFolder {
                    choice = .keepBoth    // 같은 폴더에 복사 = 사본 만들기
                } else if bothFolders, let all = applyToAllFolders {
                    choice = all
                } else if !bothFolders, let all = applyToAll {
                    choice = all
                } else if let preset = presetChoice(source: source, destination: destination) {
                    choice = preset   // 설정 > 파일 작업 > 이름이 겹칠 때
                    if preset == .skip { autoSkipped += 1 }
                } else {
                    guard let answer = askConflict(name: source.lastPathComponent,
                                                   bothFolders: bothFolders,
                                                   moreToCome: sources.count > 1) else {
                        return   // 취소: 작업 전체를 중단
                    }
                    choice = answer.choice
                    if answer.applyToAll {
                        // 병합은 폴더끼리만 가능하므로 폴더와 파일의 "모두 적용"을 따로 기억한다
                        if bothFolders { applyToAllFolders = answer.choice } else { applyToAll = answer.choice }
                        if answer.choice != .merge {
                            if bothFolders { applyToAll = applyToAll ?? answer.choice } else { applyToAllFolders = applyToAllFolders ?? answer.choice }
                        }
                    }
                }
            }
            if choice == .skip { continue }
            steps.append(Step(source: source, destination: destination, choice: choice))
        }

        // 묻지 않고 건너뛴 항목이 있으면 끝난 뒤에 알린다 (모두 복사된 것으로 알지 않도록)
        let skipped = autoSkipped
        let notifySkipped: @MainActor () -> Void = {
            guard skipped > 0 else { return }
            showError(LF("같은 이름의 항목이 이미 있어 %@개를 건너뛰었습니다. 설정 > 파일 작업에서 바꿀 수 있습니다.",
                         Formatters.count(skipped)), window: window)
        }
        guard !steps.isEmpty else { notifySkipped(); return }
        run(steps, mode: mode, title: mode == .copy ? L("복사") : L("이동"),
            undoName: mode == .copy ? L("복사") : L("이동"), window: window) {
            completion()
            notifySkipped()
        }
    }

    /// 설정에서 정해 둔 이름 충돌 처리. 물어봐야 하면 nil.
    /// "대치"는 파일끼리만 자동으로 한다: 폴더를 대치하면 그 안의 내용이 모두 사라지기 때문이다.
    private static func presetChoice(source: URL, destination: URL) -> ConflictChoice? {
        switch AppSettings.conflictDefault {
        case .ask: return nil
        case .keepBoth: return .keepBoth
        case .skip: return .skip
        case .replace:
            return isRealDirectory(source) || isRealDirectory(destination) ? nil : .replace
        }
    }

    /// FN-62: 같은 폴더에 "이름 사본"으로 복제한다.
    static func duplicate(_ urls: [URL], window: NSWindow?, completion: @escaping @MainActor () -> Void) {
        let steps = urls.map { url -> Step in
            Step(source: url, destination: duplicateURL(for: url), choice: nil)
        }
        guard !steps.isEmpty else { return }
        run(steps, mode: .copy, title: L("복제"), undoName: L("복제"), window: window, completion: completion)
    }

    /// FN-62: Finder 별칭 만들기 ("이름 별칭")
    static func makeAliases(_ urls: [URL], window: NSWindow?) -> [URL] {
        var created: [URL] = []
        var errors: [String] = []
        for url in urls {
            let target = uniqueURL(for: url.deletingLastPathComponent()
                .appendingPathComponent(url.lastPathComponent + L(" 별칭")))
            do {
                let data = try url.bookmarkData(options: .suitableForBookmarkFile,
                                                includingResourceValuesForKeys: nil, relativeTo: nil)
                try URL.writeBookmarkData(data, to: target)
                created.append(target)
            } catch {
                errors.append("\(url.lastPathComponent): \(FileErrorAdvice.describe(error))")
            }
        }
        finishCreate(created, name: L("별칭 만들기"), errors: errors, window: window)
        return created
    }

    /// FN-62: 심볼릭 링크 만들기 ("이름 링크")
    static func makeSymlinks(_ urls: [URL], window: NSWindow?) -> [URL] {
        var created: [URL] = []
        var errors: [String] = []
        for url in urls {
            let target = uniqueURL(for: url.deletingLastPathComponent()
                .appendingPathComponent(url.lastPathComponent + L(" 링크")))
            do {
                try FileManager.default.createSymbolicLink(at: target, withDestinationURL: url)
                created.append(target)
            } catch {
                errors.append("\(url.lastPathComponent): \(FileErrorAdvice.describe(error))")
            }
        }
        finishCreate(created, name: L("심볼릭 링크 만들기"), errors: errors, window: window)
        return created
    }

    private static func finishCreate(_ created: [URL], name: String, errors: [String], window: NSWindow?) {
        if !created.isEmpty {
            FileUndo.shared.registerCreate(created, name: name)
            AppLog.write("\(name): \(created.map(\.path).joined(separator: ", "))")
        }
        if !errors.isEmpty {
            showErrors(title: LF("%@에 실패한 항목이 있습니다", "\(name)"), errors, window: window)
        }
    }

    /// "이름 사본.확장자", 겹치면 "이름 사본 2.확장자"
    nonisolated static func duplicateURL(for url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        let first = dir.appendingPathComponent(ext.isEmpty ? LF("%@ 사본", "\(base)") : LF("%@ 사본.%@", "\(base)", "\(ext)"))
        return uniqueURL(for: first)
    }

    // MARK: - 실행 (백그라운드)

    private static func run(_ steps: [Step], mode: TransferMode, title: String, undoName: String,
                            window: NSWindow?, completion: @escaping @MainActor () -> Void) {
        let job = TransferJob(title: title, itemCount: steps.count)
        let counter = job.counter
        TransferCenter.shared.enqueue(job, near: window)
        let destinationDir = steps[0].destination.deletingLastPathComponent()
        AppLog.write(LF("%@ 시작: %@개 → %@", "\(title)", "\(steps.count)", "\(destinationDir.path)"))

        Task.detached(priority: .userInitiated) {
            // FN-22: 동시 작업 수 제한
            await TransferCenter.acquireSlot(for: job)

            // 전체 크기와 가장 큰 파일 (같은 볼륨 안의 이동은 즉시 끝나므로 계산하지 않는다)
            var sizes: [Int64] = []
            var largest: [Int64] = []
            for step in steps {
                if counter.isCancelled { break }
                let instant = mode == .move && step.source.isOnSameVolume(as: step.destination.deletingLastPathComponent())
                let m = instant ? (total: Int64(0), largest: Int64(0)) : CopyEngine.measure(step.source)
                sizes.append(m.total)
                largest.append(m.largest)
            }
            let totalBytes = sizes.reduce(0, +)
            counter.setTotal(totalBytes)

            // FN-16: 공간이 모자라면 시작하지 않는다
            if !counter.isCancelled, let shortage = spaceShortage(needed: totalBytes, at: destinationDir) {
                AppLog.write(LF("%@ 중단: %@", "\(title)", "\(shortage)"))
                await MainActor.run {
                    TransferCenter.shared.finish(job)
                    showError(shortage, window: window)
                }
                return
            }
            let fileSizeLimit = maxFileSize(at: destinationDir)

            var errors: [String] = []
            var undoPairs: [(source: URL, destination: URL)] = []
            var cancelled = false
            for (index, step) in steps.enumerated() {
                counter.waitIfPaused()
                if counter.isCancelled { cancelled = true; break }
                counter.beginItem(index: index, name: step.source.lastPathComponent)
                let baseline = counter.completed

                // FN-16: FAT32처럼 큰 파일을 담을 수 없는 볼륨
                if let fileSizeLimit, index < largest.count, largest[index] > fileSizeLimit {
                    errors.append(LF("%@: 대상 볼륨은 %@보다 큰 파일을 저장할 수 없습니다 (FAT32 등).", "\(step.source.lastPathComponent)", "\(Formatters.bytes(fileSizeLimit))"))
                    continue
                }
                do {
                    let final = try perform(step, mode: mode, counter: counter)
                    counter.finishItem(baseline: baseline, itemBytes: index < sizes.count ? sizes[index] : 0)
                    // 대치·병합은 원래 상태로 되돌릴 수 없으므로 실행 취소 목록에 넣지 않는다
                    if let final, step.choice != .replace, step.choice != .merge {
                        undoPairs.append((step.source, final))
                    }
                } catch let error as CocoaError where error.code == .userCancelled {
                    cancelled = true
                    break
                } catch {
                    errors.append("\(step.source.lastPathComponent): \(FileErrorAdvice.describe(error))")
                }
            }
            let failures = errors
            let wasCancelled = cancelled
            let pairs = undoPairs
            AppLog.write(LF("%@ 끝: 성공 %@개, 실패 %@개%@", "\(title)", "\(pairs.count)", "\(failures.count)", "\(wasCancelled ? L(", 취소됨") : "")")
                         + (failures.isEmpty ? "" : " — " + failures.joined(separator: " / ")))
            await MainActor.run {
                TransferCenter.shared.finish(job)
                if !pairs.isEmpty {
                    FileUndo.shared.registerTransfer(pairs, mode: mode, name: undoName)
                }
                completion()
                if !failures.isEmpty {
                    showErrors(title: L("일부 항목을 처리하지 못했습니다"), failures, window: window)
                } else if wasCancelled {
                    let object = title == L("이동") ? L("이동을") : LF("%@를", "\(title)")   // 복사를, 복제를, 이동을
                    showError(LF("%@ 취소했습니다. 끝나지 않은 항목은 원래 자리에 그대로 있습니다.", "\(object)"), window: window)
                }
            }
        }
    }

    /// 필요한 공간이 남은 공간보다 크면 안내 문구를 돌려준다.
    nonisolated private static func spaceShortage(needed: Int64, at directory: URL) -> String? {
        guard needed > 0 else { return nil }
        guard let available = VolumeSpace.free(at: directory) else { return nil }
        guard needed > available else { return nil }
        return LF("대상 볼륨에 공간이 부족합니다. 필요한 공간 %@, 남은 공간 %@.", "\(Formatters.bytes(needed))", "\(Formatters.bytes(available))")
    }

    /// 볼륨이 담을 수 있는 파일 하나의 최대 크기 (제한이 없거나 알 수 없으면 nil)
    nonisolated private static func maxFileSize(at directory: URL) -> Int64? {
        guard let max = (try? directory.resourceValues(forKeys: [.volumeMaximumFileSizeKey]))?.volumeMaximumFileSize,
              max > 0, Int64(max) < Int64(1) << 50 else { return nil }
        return Int64(max)
    }

    /// 항목 하나를 처리하고, 결과가 놓인 위치를 돌려준다 (건너뛰면 nil).
    nonisolated private static func perform(_ step: Step, mode: TransferMode, counter: ProgressCounter) throws -> URL? {
        let fm = FileManager.default
        switch step.choice {
        case .skip:
            return nil
        case .keepBoth:
            let target = uniqueURL(for: step.destination)
            try transferItem(step.source, to: target, mode: mode, counter: counter)
            return target
        case .replace:
            // NF-11: 임시 이름으로 완성한 뒤 교체
            let temp = temporaryURL(beside: step.destination)
            try transferItem(step.source, to: temp, mode: mode, counter: counter)
            do {
                _ = try fm.replaceItemAt(step.destination, withItemAt: temp)
            } catch {
                if mode == .copy { try? fm.removeItem(at: temp) }
                throw error
            }
            return step.destination
        case .merge:
            try merge(step.source, into: step.destination, mode: mode, counter: counter)
            return step.destination
        case nil:
            try transferItem(step.source, to: step.destination, mode: mode, counter: counter)
            return step.destination
        }
    }

    /// FN-13: 폴더 병합. 대상에 없는 항목은 그대로 넣고, 같은 이름의 폴더는 안으로 들어가 다시 병합한다.
    /// 같은 이름의 파일은 수정일이 더 최근인 쪽을 남긴다 (Finder의 병합과 같은 규칙).
    nonisolated private static func merge(_ source: URL, into destination: URL, mode: TransferMode,
                                          counter: ProgressCounter) throws {
        let fm = FileManager.default
        let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys:
            [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey], options: [])
        for child in children {
            counter.waitIfPaused()
            if counter.isCancelled { throw CocoaError(.userCancelled) }
            let target = destination.appendingPathComponent(child.lastPathComponent)

            if !fm.fileExists(atPath: target.path) && !isBrokenSymlink(target) {
                try transferItem(child, to: target, mode: mode, counter: counter)
                continue
            }
            if isRealDirectory(child) && isRealDirectory(target) {
                try merge(child, into: target, mode: mode, counter: counter)
                continue
            }
            let sourceDate = modificationDate(child)
            let targetDate = modificationDate(target)
            if sourceDate > targetDate {
                let temp = temporaryURL(beside: target)
                try transferItem(child, to: temp, mode: mode, counter: counter)
                _ = try fm.replaceItemAt(target, withItemAt: temp)
            }
            // 대상 쪽이 더 최근이면 그대로 둔다 (이동이면 원본도 그 자리에 남는다)
        }
        if mode == .move, (try? fm.contentsOfDirectory(atPath: source.path))?.isEmpty == true {
            try? fm.removeItem(at: source)   // 다 옮겨서 빈 폴더만 남았으면 지운다
        }
    }

    nonisolated private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    nonisolated private static func temporaryURL(beside url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).mym-\(UUID().uuidString)")
    }

    /// 복사는 copyfile로 진행률을 보고한다. 이동은 같은 볼륨이면 이름만 바꾸고(즉시),
    /// 다른 볼륨이면 복사가 끝까지 성공한 뒤에 원본을 지운다 (FN-14).
    nonisolated private static func transferItem(_ source: URL, to target: URL, mode: TransferMode,
                                                 counter: ProgressCounter) throws {
        if mode == .move && source.isOnSameVolume(as: target.deletingLastPathComponent()) {
            try FileManager.default.moveItem(at: source, to: target)   // 이름만 바뀌므로 즉시 끝난다
            return
        }
        try copyRecorded(source, to: target, counter: counter)
        if mode == .move {
            try FileManager.default.removeItem(at: source)
        }
    }

    /// NF-10: 복사하는 동안 대상 경로를 기록해 두고, 실패·취소되면 만들다 만 대상을 지운다.
    /// 강제 종료되면 기록이 남아 다음 실행 때 알린다. 원본은 어느 경우에도 건드리지 않는다.
    nonisolated private static func copyRecorded(_ source: URL, to target: URL, counter: ProgressCounter) throws {
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: target.path) || isBrokenSymlink(target)
        let mark = TransferJournal.begin(target)
        defer { TransferJournal.end(mark) }
        do {
            try CopyEngine.copy(from: source, to: target, counter: counter)
        } catch {
            if !existed { try? fm.removeItem(at: target) }
            throw error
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

    nonisolated static func isBrokenSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
            && !FileManager.default.fileExists(atPath: url.path)
    }

    /// 심볼릭 링크가 아닌 진짜 폴더인가
    nonisolated private static func isRealDirectory(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return v?.isDirectory == true && v?.isSymbolicLink != true
    }

    // FN-13: 이름 충돌 시 선택지 (폴더끼리면 "병합"도)
    private static func askConflict(name: String, bothFolders: Bool,
                                    moreToCome: Bool) -> (choice: ConflictChoice, applyToAll: Bool)? {
        let alert = NSAlert()
        alert.messageText = LF("\"%@\" 항목이 이미 있습니다", "\(name)")
        var choices: [ConflictChoice] = []
        if bothFolders {
            alert.informativeText = L("병합하면 두 폴더의 내용을 합칩니다. 이름이 같은 파일은 수정일이 더 최근인 쪽을 남깁니다.\n대치하면 기존 폴더와 그 안의 내용이 모두 바뀝니다.")
            alert.addButton(withTitle: L("병합"))
            choices.append(.merge)
        } else {
            alert.informativeText = L("대치하면 기존 파일을 덮어씁니다.")
        }
        alert.addButton(withTitle: L("대치"))
        alert.addButton(withTitle: L("둘 다 유지"))
        alert.addButton(withTitle: L("건너뛰기"))
        alert.addButton(withTitle: L("모두 취소"))
        choices += [.replace, .keepBoth, .skip]
        if moreToCome {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = bothFolders ? L("나머지 폴더에 모두 적용") : L("나머지 항목에 모두 적용")
        }
        let response = alert.runModal()
        let all = alert.suppressionButton?.state == .on
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard index >= 0, index < choices.count else { return nil }   // 모두 취소
        return (choices[index], all)
    }

    // MARK: - 삭제 (FN-30 ~ FN-32)

    static func trash(_ urls: [URL], window: NSWindow?, completion: @escaping @MainActor () -> Void) {
        guard !urls.isEmpty else { return }
        // FN-20: 백그라운드에서 실행한다. 네트워크 볼륨처럼 오래 걸려도 화면이 멈추지 않는다.
        let job = TransferJob(title: L("휴지통으로 이동"), itemCount: urls.count)
        let counter = job.counter
        job.countsItems = true
        counter.setTotal(Int64(urls.count))
        TransferCenter.shared.enqueue(job, near: window)
        TransferCenter.shared.startWithoutSlot(job)

        Task.detached(priority: .userInitiated) {
            var trashedPairs: [(original: URL, trashed: URL)] = []
            var failed: [URL] = []
            var reason: String?
            for (index, url) in urls.enumerated() {
                counter.waitIfPaused()
                if counter.isCancelled { break }
                counter.beginItem(index: index, name: url.lastPathComponent)
                do {
                    var resulting: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                    if let trashed = resulting as URL? { trashedPairs.append((url, trashed)) }
                } catch {
                    // 이미 없어진 항목(두 번 눌렀을 때 등)은 지나간다
                    if FileErrorAdvice.kind(of: error) != .notFound {
                        failed.append(url)
                        if reason == nil { reason = FileErrorAdvice.describe(error) }
                    }
                }
                counter.finishFile(1)
            }
            let pairs = trashedPairs
            let notTrashed = failed
            let firstReason = reason
            await MainActor.run {
                TransferCenter.shared.finish(job)
                if !pairs.isEmpty {
                    FileUndo.shared.registerTrash(pairs)   // FN-33: ⌘Z로 되돌릴 수 있다
                    AppLog.write(LF("휴지통으로 이동: %@", "\(pairs.map(\.original.path).joined(separator: ", "))"))
                }
                completion()
                if !notTrashed.isEmpty && !counter.isCancelled {
                    // FN-32: 휴지통을 쓸 수 없는 위치(일부 네트워크·외장 볼륨 등)는 영구 삭제 여부를 묻는다
                    confirmPermanentDelete(notTrashed,
                                           reason: LF("휴지통으로 옮길 수 없습니다. (%@)", "\(firstReason ?? L("알 수 없는 이유"))"),
                                           window: window,
                                           completion: completion)
                }
            }
        }
    }

    static func deletePermanently(_ urls: [URL], window: NSWindow?, completion: @escaping @MainActor () -> Void) {
        confirmPermanentDelete(urls, reason: nil, window: window, completion: completion)
    }

    /// 확인을 받은 뒤 백그라운드에서 지운다 (FN-20). 복사·이동과 같은 작업 창에 보이고 동시 작업 수도 함께 센다.
    private static func runPermanentDelete(_ urls: [URL], window: NSWindow?,
                                           completion: @escaping @MainActor () -> Void) {
        let job = TransferJob(title: L("영구 삭제"), itemCount: urls.count)
        let counter = job.counter
        job.countsItems = true
        TransferCenter.shared.enqueue(job, near: window)

        Task.detached(priority: .userInitiated) {
            await TransferCenter.acquireSlot(for: job)
            var total: Int64 = 0
            for url in urls where !counter.isCancelled {
                total += DeleteEngine.count(url, counter: counter)
            }
            counter.setTotal(total)

            var errors: [String] = []
            var removedPaths: [String] = []
            for (index, url) in urls.enumerated() {
                if counter.isCancelled { break }
                counter.beginItem(index: index, name: url.lastPathComponent)
                do {
                    if try DeleteEngine.remove(url, counter: counter) { removedPaths.append(url.path) }
                } catch {
                    errors.append("\(url.lastPathComponent): \(FileErrorAdvice.describe(error))")
                }
            }
            let failures = errors
            let removed = removedPaths
            let deletedCount = counter.completed
            // 모두 끝난 뒤에 누른 취소는 취소로 보지 않는다
            let cancelled = counter.isCancelled && removed.count + failures.count < urls.count
            if !removed.isEmpty { AppLog.write(LF("영구 삭제: %@", "\(removed.joined(separator: ", "))")) }
            if !failures.isEmpty { AppLog.write(L("영구 삭제 실패: ") + failures.joined(separator: " / ")) }
            if cancelled { AppLog.write(LF("영구 삭제 취소: 이미 지운 항목 %@개", Formatters.count(Int(deletedCount)))) }
            await MainActor.run {
                TransferCenter.shared.finish(job)
                completion()
                if !failures.isEmpty {
                    showErrors(title: L("삭제하지 못한 항목이 있습니다"), failures, window: window)
                } else if cancelled {
                    showError(LF("영구 삭제를 취소했습니다. 이미 지운 항목 %@개는 되돌릴 수 없고, 나머지는 그대로 있습니다.",
                                 Formatters.count(Int(deletedCount))), window: window)
                }
            }
        }
    }

    // FN-31: 영구 삭제는 반드시 확인
    private static func confirmPermanentDelete(_ urls: [URL], reason: String?, window: NSWindow?,
                                               completion: @escaping @MainActor () -> Void) {
        guard !urls.isEmpty else { return }
        let names = urls.prefix(5).map { "• \($0.lastPathComponent)" }.joined(separator: "\n")
        let more = urls.count > 5 ? LF("\n외 %@개", "\(urls.count - 5)") : ""
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = LF("%@개 항목을 영구 삭제할까요?", "\(urls.count)")
        alert.informativeText = [reason, L("이 작업은 되돌릴 수 없습니다."), names + more]
            .compactMap { $0 }
            .joined(separator: "\n\n")
        alert.addButton(withTitle: L("영구 삭제"))
        alert.addButton(withTitle: L("취소"))
        alert.buttons.first?.hasDestructiveAction = true

        let run = { runPermanentDelete(urls, window: window, completion: completion) }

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
        present(alert, window: window)
    }

    static func showErrors(title: String, _ lines: [String], window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = lines.prefix(10).joined(separator: "\n")
            + (lines.count > 10 ? LF("\n외 %@건", "\(lines.count - 10)") : "")
        present(alert, window: window)
    }

    /// NF-21: 권한 문제가 전체 디스크 접근 권한 때문일 수 있으면 "시스템 설정 열기" 버튼을 함께 둔다
    private static func present(_ alert: NSAlert, window: NSWindow?) {
        let hint = FileErrorAdvice.fullDiskAccessHint
        let offersSettings = alert.messageText.contains(hint) || alert.informativeText.contains(hint)
        if offersSettings {
            alert.addButton(withTitle: L("확인"))
            alert.addButton(withTitle: L("시스템 설정 열기"))
        }
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            if offersSettings && response == .alertSecondButtonReturn {
                Permissions.openFullDiskAccessSettings()
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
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
            let message = FileErrorAdvice.describe(error)
            Task { @MainActor in
                FileOperations.showError(LF("앱으로 열 수 없습니다: %@", "\(message)"), window: NSApp.keyWindow)
            }
        }
    }

    /// FN-42: "기타…" — 응용 프로그램 폴더에서 직접 고른다.
    static func chooseOther(for urls: [URL], window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.prompt = L("열기")
        panel.message = L("파일을 열 앱을 선택하세요.")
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
