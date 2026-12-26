import AppKit

// MARK: - 압축·풀기 (FN-65에서 MVP로 옮김)

enum ArchiveError: Error {
    case empty
    case tool(String)
}

/// 압축은 zip만 만든다 (/usr/bin/ditto, Finder의 "압축"과 같은 형식. 한글 이름도 UTF-8로 저장).
/// 풀기는 zip은 ditto로, 나머지(tar, tar.gz, tar.bz2, tar.xz, 7z, rar 등)는 macOS 기본 tar(libarchive)로 한다.
/// 외부 라이브러리 없이 macOS에 들어 있는 도구만 쓴다 (OP-10).
@MainActor
enum ArchiveOperations {
    /// 끝 부분으로 알아보는 형식 (긴 것부터)
    nonisolated private static let suffixes = [
        ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz", ".tar.lzma", ".tar.z",
        ".zip", ".tar", ".tgz", ".tbz", ".tbz2", ".txz", ".7z", ".rar", ".xar", ".cpio", ".iso", ".cab", ".lzh", ".lha",
    ]

    nonisolated static func isExtractable(_ url: URL) -> Bool {
        archiveSuffix(of: url) != nil
    }

    nonisolated private static func archiveSuffix(of url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        return suffixes.first { name.hasSuffix($0) && name.count > $0.count }
    }

    /// "사진.tar.gz" → "사진"
    nonisolated private static func baseName(of url: URL) -> String {
        let name = url.lastPathComponent
        guard let suffix = archiveSuffix(of: url) else { return url.deletingPathExtension().lastPathComponent }
        return String(name.dropLast(suffix.count))
    }

    // MARK: 압축

    /// 고른 항목을 zip 하나로 만든다. 하나면 "이름.zip", 여럿이면 "아카이브.zip". 첫 항목이 있는 폴더에 만든다.
    static func compress(_ urls: [URL], window: NSWindow?, completion: @escaping @MainActor (URL?) -> Void) {
        guard let first = urls.first else { return }
        let folder = first.deletingLastPathComponent()
        let name = urls.count == 1 ? first.lastPathComponent + ".zip" : L("아카이브") + ".zip"
        let destination = FileOperations.uniqueURL(for: folder.appendingPathComponent(name))
        let job = TransferJob(title: L("압축"), itemCount: urls.count)
        job.activityText = LF("%@ 만드는 중…", "\(destination.lastPathComponent)")
        TransferCenter.shared.enqueue(job, near: window)
        AppLog.write(LF("압축 시작: %@개 → %@", "\(urls.count)", "\(destination.path)"))

        Task.detached(priority: .userInitiated) {
            await TransferCenter.acquireSlot(for: job)
            let counter = job.counter
            let mark = TransferJournal.begin(destination)
            var staging: URL?
            var failure: Error?
            do {
                if urls.count == 1 {
                    try runTool("/usr/bin/ditto",
                                ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, destination.path],
                                counter: counter)
                } else {
                    // ditto는 원본을 하나만 받으므로, 같은 볼륨 임시 폴더에 복제(APFS에서는 즉시)해 그 내용을 묶는다
                    let temp = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                           appropriateFor: folder, create: true)
                    staging = temp
                    for url in urls {
                        if counter.isCancelled { throw CancellationError() }
                        let target = FileOperations.uniqueURL(for: temp.appendingPathComponent(url.lastPathComponent))
                        try FileManager.default.copyItem(at: url, to: target)
                    }
                    try runTool("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", temp.path, destination.path],
                                counter: counter)
                }
            } catch {
                failure = error
                try? FileManager.default.removeItem(at: destination)   // 만들다 만 zip은 지운다
            }
            if let staging { try? FileManager.default.removeItem(at: staging) }
            TransferJournal.end(mark)
            let result = failure
            await MainActor.run {
                TransferCenter.shared.finish(job)
                finishArchiveJob(L("압축"), created: destination, error: result, window: window, completion: completion)
            }
        }
    }

    // MARK: 풀기

    /// 압축 파일을 destination 폴더에 푼다. 안에 항목이 하나면 그대로 꺼내고,
    /// 여럿이면 압축 파일 이름의 폴더를 만들어 그 안에 넣는다 (Finder의 압축 해제 유틸리티와 같은 방식).
    static func extract(_ archives: [URL], to destination: URL, window: NSWindow?,
                        completion: @escaping @MainActor (URL?) -> Void) {
        for archive in archives where isExtractable(archive) {
            extractOne(archive, to: destination, window: window, completion: completion)
        }
    }

    private static func extractOne(_ archive: URL, to destination: URL, window: NSWindow?,
                                   completion: @escaping @MainActor (URL?) -> Void) {
        let job = TransferJob(title: L("풀기"), itemCount: 1)
        job.activityText = LF("%@ 푸는 중…", "\(archive.lastPathComponent)")
        TransferCenter.shared.enqueue(job, near: window)
        AppLog.write(LF("풀기 시작: %@ → %@", "\(archive.path)", "\(destination.path)"))
        let isZip = archive.pathExtension.lowercased() == "zip"
        let base = baseName(of: archive)

        Task.detached(priority: .userInitiated) {
            await TransferCenter.acquireSlot(for: job)
            let counter = job.counter
            let fm = FileManager.default
            var created: URL?
            var failure: Error?
            var temp: URL?
            do {
                // 대상과 같은 볼륨의 임시 폴더에 풀고, 다 풀린 뒤에 옮긴다 (중간에 멈춰도 대상 폴더는 깨끗하다)
                let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: destination, create: true)
                temp = work
                if isZip {
                    try runTool("/usr/bin/ditto", ["-x", "-k", archive.path, work.path], counter: counter)
                } else {
                    try runTool("/usr/bin/tar", ["-xf", archive.path, "-C", work.path], counter: counter)
                }
                // macOS가 zip에 넣는 부가 정보 폴더는 버린다
                for junk in ["__MACOSX", ".DS_Store"] {
                    try? fm.removeItem(at: work.appendingPathComponent(junk))
                }
                let contents = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                if contents.isEmpty {
                    throw ArchiveError.empty
                } else if contents.count == 1 {
                    let target = FileOperations.uniqueURL(for: destination.appendingPathComponent(contents[0].lastPathComponent))
                    try fm.moveItem(at: contents[0], to: target)
                    created = target
                } else {
                    let target = FileOperations.uniqueURL(for: destination.appendingPathComponent(base))
                    try fm.moveItem(at: work, to: target)
                    temp = nil
                    created = target
                }
            } catch {
                failure = error
            }
            if let temp { try? fm.removeItem(at: temp) }
            let result = failure
            let made = created
            await MainActor.run {
                TransferCenter.shared.finish(job)
                finishArchiveJob(L("풀기"), created: made, error: result, window: window, completion: completion)
            }
        }
    }

    // MARK: 공통

    private static func finishArchiveJob(_ title: String, created: URL?, error: Error?, window: NSWindow?,
                                         completion: @escaping @MainActor (URL?) -> Void) {
        if let error {
            if error is CancellationError {
                AppLog.write(LF("%@ 취소", "\(title)"))
            } else {
                let message = describe(error)
                AppLog.write(LF("%@ 실패: %@", "\(title)", "\(message)"))
                let head = title == L("압축") ? L("압축하지 못했습니다") : L("풀지 못했습니다")
                FileOperations.showError(head + ": " + message, window: window)
            }
            completion(nil)
            return
        }
        if let created {
            FileUndo.shared.registerCreate([created], name: title)   // ⌘Z로 만든 것을 휴지통으로
            AppLog.write(LF("%@ 끝: %@", "\(title)", "\(created.path)"))
        }
        completion(created)
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case ArchiveError.empty:
            return L("압축 파일 안에 항목이 없습니다.")
        case ArchiveError.tool(let output):
            let lower = output.lowercased()
            if lower.contains("password") || lower.contains("passphrase") || lower.contains("encrypt") {
                return L("암호가 걸린 압축 파일은 풀 수 없습니다. Finder나 다른 앱으로 푸세요.")
            }
            if lower.contains("unrecognized archive") || lower.contains("not recognized") || lower.contains("unsupported") {
                return L("macOS 기본 도구가 읽을 수 없는 형식입니다.")
            }
            return output.isEmpty ? L("알 수 없는 이유") : output
        default:
            return FileErrorAdvice.describe(error)
        }
    }

    /// 도구를 실행하고 끝날 때까지 기다린다. 일시정지는 프로세스를 멈췄다 이어 가고, 취소는 끝낸다.
    /// 오류 출력은 파이프 대신 임시 파일로 받는다 (파이프가 가득 차 멈추는 일이 없도록).
    nonisolated private static func runTool(_ path: String, _ arguments: [String], counter: ProgressCounter) throws {
        if counter.isCancelled { throw CancellationError() }
        let fm = FileManager.default
        let log = fm.temporaryDirectory.appendingPathComponent("myM-\(UUID().uuidString).log")
        fm.createFile(atPath: log.path, contents: nil)
        defer { try? fm.removeItem(at: log) }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        try process.run()

        var stopped = false
        while process.isRunning {
            if counter.isCancelled {
                if stopped { kill(process.processIdentifier, SIGCONT) }
                process.terminate()
                process.waitUntilExit()
                throw CancellationError()
            }
            let pause = counter.isPaused
            if pause != stopped {
                kill(process.processIdentifier, pause ? SIGSTOP : SIGCONT)
                stopped = pause
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if counter.isCancelled { throw CancellationError() }
        guard process.terminationStatus == 0 else {
            let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            let lines = output.split(separator: "\n").suffix(3).joined(separator: "\n")
            throw ArchiveError.tool(lines.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
