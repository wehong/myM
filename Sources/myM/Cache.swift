import Foundation

// MARK: - 폴더 크기 캐시 (OP-04)

/// 한 번 계산한 폴더 크기를 기억해 두었다가, 다음에 그 폴더를 고르면 바로 보여 준다.
/// 기억한 값은 "지난 계산"으로 먼저 보이고, 자동 계산이 켜져 있으면 다시 계산해 바꾼다.
/// 저장 위치: ~/Library/Caches/myM/folder-sizes.json. 상한은 설정 > 고급에서 정하고 비울 수 있다.
/// (미리보기 썸네일은 macOS의 Quick Look이 따로 캐시하므로 myM이 만들지 않는다.)
final class FolderSizeCache: @unchecked Sendable {
    static let shared = FolderSizeCache()

    struct Entry: Codable {
        var bytes: Int64
        var files: Int
        var measured: Date
    }

    static let folderURL: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("myM", isDirectory: true)
    }()
    static var fileURL: URL { folderURL.appendingPathComponent("folder-sizes.json") }

    /// 한 항목이 차지하는 대략의 크기 (경로 + 숫자 + 날짜, JSON 기준)
    private static func cost(_ path: String) -> Int { path.utf8.count + 80 }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var saveScheduled = false

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
    }

    func entry(for url: URL) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        return entries[url.standardizedFileURL.path]
    }

    func store(bytes: Int64, files: Int, for url: URL) {
        lock.lock()
        entries[url.standardizedFileURL.path] = Entry(bytes: bytes, files: files, measured: Date())
        pruneLocked()
        lock.unlock()
        scheduleSave()
    }

    /// 기억한 폴더 수와 대략의 크기 (설정 창 표시용)
    var usage: (count: Int, bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        return (entries.count, Int64(entries.keys.reduce(0) { $0 + Self.cost($1) }))
    }

    /// 설정의 상한이 바뀌면 바로 줄인다
    func applyLimit() {
        lock.lock()
        pruneLocked()
        lock.unlock()
        scheduleSave()
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: Self.fileURL)
    }

    /// 상한을 넘으면 오래전에 계산한 것부터 지운다
    private func pruneLocked() {
        let limit = AppSettings.cacheLimitMB * 1_000_000
        var total = entries.keys.reduce(0) { $0 + Self.cost($1) }
        guard total > limit else { return }
        for (path, _) in entries.sorted(by: { $0.value.measured < $1.value.measured }) {
            entries[path] = nil
            total -= Self.cost(path)
            if total <= limit * 9 / 10 { break }   // 조금 여유를 두어 매번 지우지 않게
        }
    }

    /// 변경이 몰려도 2초에 한 번만 파일에 쓴다
    private func scheduleSave() {
        lock.lock()
        guard !saveScheduled else { lock.unlock(); return }
        saveScheduled = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [self] in
            lock.lock()
            saveScheduled = false
            let snapshot = entries
            lock.unlock()
            guard !snapshot.isEmpty else { return }
            try? FileManager.default.createDirectory(at: Self.folderURL, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: Self.fileURL, options: .atomic)
            }
        }
    }
}
