import AppKit
import Darwin

// MARK: - 진행 상황 카운터 (백그라운드 복사 ↔ 화면)

/// 복사 스레드가 쓰고 화면 타이머가 읽는 진행 상황. 잠금으로 보호한다.
final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var completedBytes: Int64 = 0
    private var currentFileBytes: Int64 = 0
    private var totalBytes: Int64 = 0
    private var cancelled = false
    private var preparing = true
    private var itemIndex = 0
    private var itemName = ""

    struct Snapshot {
        let done: Int64
        let total: Int64
        let preparing: Bool
        let cancelled: Bool
        let itemIndex: Int
        let itemName: String
    }

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(done: min(completedBytes + currentFileBytes, max(totalBytes, completedBytes + currentFileBytes)),
                        total: totalBytes, preparing: preparing, cancelled: cancelled,
                        itemIndex: itemIndex, itemName: itemName)
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    func setTotal(_ bytes: Int64) {
        lock.lock(); totalBytes = bytes; preparing = false; lock.unlock()
    }

    func beginItem(index: Int, name: String) {
        lock.lock(); itemIndex = index; itemName = name; currentFileBytes = 0; lock.unlock()
    }

    /// 지금 복사 중인 파일에서 복사된 바이트 수
    func setCurrentFileBytes(_ bytes: Int64) {
        lock.lock(); currentFileBytes = bytes; lock.unlock()
    }

    /// 파일 하나가 끝남
    func finishFile(_ bytes: Int64) {
        lock.lock(); completedBytes += bytes; currentFileBytes = 0; lock.unlock()
    }

    /// 항목 하나가 끝났을 때 누적값을 바로잡는다 (복제·이동처럼 콜백이 없는 경우 포함)
    func finishItem(baseline: Int64, itemBytes: Int64) {
        lock.lock(); completedBytes = baseline + itemBytes; currentFileBytes = 0; lock.unlock()
    }

    var completed: Int64 {
        lock.lock(); defer { lock.unlock() }
        return completedBytes
    }
}

// MARK: - copyfile 기반 복사

/// copyfile(3) 콜백. C 함수 포인터라 아무것도 캡처하지 않는다.
private let copyProgressCallback: copyfile_callback_t = { what, stage, state, source, _, context in
    guard let context else { return COPYFILE_CONTINUE }
    let counter = Unmanaged<ProgressCounter>.fromOpaque(context).takeUnretainedValue()
    if counter.isCancelled { return COPYFILE_QUIT }
    if stage == COPYFILE_ERR { return COPYFILE_QUIT }

    if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
        var copied: off_t = 0
        copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
        counter.setCurrentFileBytes(Int64(copied))
    } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH, let source {
        var info = stat()
        let size: Int64 = lstat(source, &info) == 0 ? Int64(info.st_size) : 0
        counter.finishFile(size)
    }
    return COPYFILE_CONTINUE
}

enum CopyEngine {
    /// 파일이나 폴더를 통째로 복사한다. APFS에서는 가능하면 복제(clone)로 즉시 끝낸다.
    /// 메타데이터·확장 속성을 보존하고, 심볼릭 링크는 따라가지 않고 링크 자체를 복사한다 (FN-15).
    static func copy(from source: URL, to destination: URL, counter: ProgressCounter) throws {
        guard let state = copyfile_state_alloc() else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { copyfile_state_free(state) }

        let context = Unmanaged.passUnretained(counter).toOpaque()
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyProgressCallback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context)

        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_NOFOLLOW_SRC)
        let result = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in
                copyfile(src, dst, state, flags)
            }
        }
        withExtendedLifetime(counter) {}

        if result != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: destination)   // 반쯤 복사된 것은 지운다
            if counter.isCancelled {
                throw CocoaError(.userCancelled)
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    /// 항목 크기 (폴더는 안의 파일 크기 합).
    static func size(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
        if v.isDirectory != true || v.isSymbolicLink == true {
            return Int64(v.fileSize ?? 0)
        }
        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return 0 }
        while let next = enumerator.nextObject() {
            guard let fileURL = next as? URL,
                  let fv = try? fileURL.resourceValues(forKeys: Set(keys)),
                  fv.isRegularFile == true else { continue }
            total += Int64(fv.fileSize ?? 0)
        }
        return total
    }
}

// MARK: - 작업 창 (UI-42, FN-21)

/// 진행 중인 복사·이동 작업 하나.
@MainActor
final class TransferJob {
    let title: String
    let itemCount: Int
    let counter = ProgressCounter()
    let startDate = Date()

    init(title: String, itemCount: Int) {
        self.title = title
        self.itemCount = itemCount
    }
}

/// 작업 목록을 띄우는 작은 창. 작업이 0.4초 넘게 걸릴 때만 나타나고, 모두 끝나면 사라진다.
@MainActor
final class TransferCenter {
    static let shared = TransferCenter()

    private var jobs: [ObjectIdentifier: (job: TransferJob, row: TransferRowView)] = [:]
    private var order: [ObjectIdentifier] = []
    private var timer: Timer?
    private lazy var panel: NSPanel = makePanel()
    private let stack = NSStackView()

    private init() {}

    func start(_ job: TransferJob, near window: NSWindow?) {
        let id = ObjectIdentifier(job)
        let row = TransferRowView(job: job)
        jobs[id] = (job, row)
        order.append(id)
        stack.addArrangedSubview(row)
        startTimerIfNeeded()

        // 짧은 작업에는 창을 띄우지 않는다
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, self.jobs[id] != nil else { return }
            self.showPanel(near: window)
        }
    }

    func finish(_ job: TransferJob) {
        let id = ObjectIdentifier(job)
        guard let entry = jobs.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        stack.removeArrangedSubview(entry.row)
        entry.row.removeFromSuperview()
        if jobs.isEmpty {
            timer?.invalidate()
            timer = nil
            panel.orderOut(nil)
        } else {
            resizePanel()
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated {
                TransferCenter.shared.refresh()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func refresh() {
        for id in order {
            jobs[id]?.row.update()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 80),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "작업"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 420),
        ])
        panel.contentView = content
        return panel
    }

    private func showPanel(near window: NSWindow?) {
        resizePanel()
        if !panel.isVisible, let frame = window?.frame {
            // 메인 윈도우 오른쪽 아래에 띄운다
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 24, y: frame.minY + 24))
        }
        panel.orderFront(nil)
    }

    private func resizePanel() {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let height = max(60, stack.fittingSize.height)
        panel.setContentSize(NSSize(width: 420, height: height))
    }
}

/// 작업 창의 한 줄: 제목, 진행 막대, 용량·남은 시간, 취소 버튼.
@MainActor
final class TransferRowView: NSView {
    private let job: TransferJob
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private var cancelButton: NSButton!

    init(job: TransferJob) {
        self.job = job
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail

        bar.style = .bar
        bar.isIndeterminate = true
        bar.minValue = 0
        bar.maxValue = 1
        bar.startAnimation(nil)

        let image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "취소") ?? NSImage()
        cancelButton = NSButton(image: image, target: self, action: #selector(cancelClicked(_:)))
        cancelButton.isBordered = false
        cancelButton.toolTip = "취소"

        for v in [titleLabel, detailLabel, bar, cancelButton!] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 388),
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -8),
            bar.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -8),
            cancelButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -8),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func cancelClicked(_ sender: Any?) {
        job.counter.cancel()
        cancelButton.isEnabled = false
        detailLabel.stringValue = "취소하는 중…"
    }

    func update() {
        let s = job.counter.snapshot
        let position = job.itemCount > 1 ? " (\(min(s.itemIndex + 1, job.itemCount))/\(job.itemCount))" : ""
        titleLabel.stringValue = s.itemName.isEmpty ? job.title : "\(job.title): \(s.itemName)\(position)"

        if s.cancelled {
            detailLabel.stringValue = "취소하는 중…"
            return
        }
        if s.preparing {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            detailLabel.stringValue = "크기를 계산하는 중…"
            return
        }
        bar.stopAnimation(nil)
        bar.isIndeterminate = false
        let fraction = s.total > 0 ? Double(s.done) / Double(s.total) : 0
        bar.doubleValue = min(1, fraction)

        var text = "\(Formatters.bytes(s.done)) / \(Formatters.bytes(s.total))"
        let elapsed = Date().timeIntervalSince(job.startDate)
        if elapsed > 1.5, s.done > 0, s.total > s.done {
            let speed = Double(s.done) / elapsed
            let remaining = Double(s.total - s.done) / speed
            text += " · \(Formatters.bytes(Int64(speed)))/초 · 남은 시간 \(Self.durationText(remaining))"
        }
        detailLabel.stringValue = text
    }

    private static func durationText(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "약 \(max(1, s))초" }
        if s < 3600 { return "약 \(s / 60)분 \(s % 60)초" }
        return "약 \(s / 3600)시간 \((s % 3600) / 60)분"
    }
}
