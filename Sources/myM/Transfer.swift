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
    private var paused = false
    private var preparing = true
    private var itemIndex = 0
    private var itemName = ""

    struct Snapshot {
        let done: Int64
        let total: Int64
        let preparing: Bool
        let cancelled: Bool
        let paused: Bool
        let itemIndex: Int
        let itemName: String
    }

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        let done = completedBytes + currentFileBytes
        return Snapshot(done: min(done, max(totalBytes, done)),
                        total: totalBytes, preparing: preparing, cancelled: cancelled, paused: paused,
                        itemIndex: itemIndex, itemName: itemName)
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    var isPaused: Bool {
        lock.lock(); defer { lock.unlock() }
        return paused
    }

    func cancel() {
        lock.lock(); cancelled = true; paused = false; lock.unlock()
    }

    func setPaused(_ value: Bool) {
        lock.lock(); paused = value; lock.unlock()
    }

    /// FN-21: 일시정지 중이면 풀리거나 취소될 때까지 복사 스레드를 멈춘다.
    func waitIfPaused() {
        while isPaused && !isCancelled {
            Thread.sleep(forTimeInterval: 0.1)
        }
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
    counter.waitIfPaused()   // 일시정지: 복사 중인 파일도 그 자리에서 멈춘다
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

    /// 항목 크기 (폴더는 안의 파일 크기 합)와 그 안에서 가장 큰 파일의 크기.
    static func measure(_ url: URL) -> (total: Int64, largest: Int64) {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return (0, 0) }
        if v.isDirectory != true || v.isSymbolicLink == true {
            let size = Int64(v.fileSize ?? 0)
            return (size, size)
        }
        var total: Int64 = 0
        var largest: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return (0, 0) }
        while let next = enumerator.nextObject() {
            guard let fileURL = next as? URL,
                  let fv = try? fileURL.resourceValues(forKeys: Set(keys)),
                  fv.isRegularFile == true else { continue }
            let size = Int64(fv.fileSize ?? 0)
            total += size
            largest = max(largest, size)
        }
        return (total, largest)
    }
}

// MARK: - 작업 (UI-42, FN-21 ~ FN-24)

/// 진행 중이거나 차례를 기다리는 복사·이동 작업 하나.
@MainActor
final class TransferJob {
    let title: String
    let itemCount: Int
    let counter = ProgressCounter()
    /// 동시 작업 수 제한 때문에 차례를 기다리는 중 (FN-22)
    fileprivate(set) var isWaiting = true
    fileprivate var hasSlot = false
    /// 진행률을 알 수 없는 작업(압축·풀기)이 보여 줄 문구. 있으면 막대가 계속 움직인다.
    var activityText: String?

    init(title: String, itemCount: Int) {
        self.title = title
        self.itemCount = itemCount
    }
}

/// 작업 목록 창과 동시 실행 관리. 작업이 0.4초 넘게 걸릴 때만 창이 나타나고, 모두 끝나면 사라진다.
@MainActor
final class TransferCenter {
    static let shared = TransferCenter()

    /// 작업이 생기거나 끝나거나 진행될 때 (툴바 진행 표시용)
    var onChange: (() -> Void)?

    private var jobs: [ObjectIdentifier: (job: TransferJob, row: TransferRowView)] = [:]
    private var order: [ObjectIdentifier] = []
    private var runningCount = 0
    private var waitingQueue: [(job: TransferJob, resume: CheckedContinuation<Void, Never>)] = []
    private var timer: Timer?
    private lazy var panel: NSPanel = makePanel()
    private let stack = NSStackView()
    private var whenAllFinished: (() -> Void)?

    private init() {}

    var hasActiveJobs: Bool { !jobs.isEmpty }

    /// 툴바용 요약: 작업 수와 전체 진행률 (계산 전이면 nil)
    var summary: (count: Int, fraction: Double?) {
        var done: Int64 = 0
        var total: Int64 = 0
        var known = true
        for id in order {
            guard let job = jobs[id]?.job else { continue }
            let s = job.counter.snapshot
            if s.preparing { known = false }
            done += s.done
            total += s.total
        }
        let fraction: Double? = (known && total > 0) ? min(1, Double(done) / Double(total)) : nil
        return (jobs.count, fraction)
    }

    func enqueue(_ job: TransferJob, near window: NSWindow?) {
        let id = ObjectIdentifier(job)
        let row = TransferRowView(job: job)
        jobs[id] = (job, row)
        order.append(id)
        stack.addArrangedSubview(row)
        startTimerIfNeeded()
        onChange?()

        // 짧은 작업에는 창을 띄우지 않는다
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, self.jobs[id] != nil else { return }
            self.showPanel(near: window)
        }
    }

    /// FN-22: 동시에 실행할 작업 수를 넘으면 앞의 작업이 끝날 때까지 기다린다.
    static func acquireSlot(for job: TransferJob) async {
        await shared.acquire(job)
    }

    private func acquire(_ job: TransferJob) async {
        if runningCount < AppSettings.maxConcurrentTransfers {
            runningCount += 1
            job.hasSlot = true
            job.isWaiting = false
            return
        }
        await withCheckedContinuation { continuation in
            waitingQueue.append((job, continuation))
        }
        // 차례가 오면 finish()에서 runningCount를 이미 올려 두었다
        job.hasSlot = true
        job.isWaiting = false
    }

    func finish(_ job: TransferJob) {
        let id = ObjectIdentifier(job)
        guard let entry = jobs.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        stack.removeArrangedSubview(entry.row)
        entry.row.removeFromSuperview()

        if job.hasSlot {
            runningCount -= 1
            job.hasSlot = false
        }
        startNextWaiting()

        if jobs.isEmpty {
            timer?.invalidate()
            timer = nil
            panel.orderOut(nil)
            let done = whenAllFinished
            whenAllFinished = nil
            done?()
        } else {
            resizePanel()
        }
        onChange?()
    }

    private func startNextWaiting() {
        while runningCount < AppSettings.maxConcurrentTransfers, !waitingQueue.isEmpty {
            let next = waitingQueue.removeFirst()
            runningCount += 1
            next.resume.resume()
        }
    }

    /// FN-24: 앱을 끝낼 때 모든 작업을 취소하고, 다 정리되면 알려 준다.
    func cancelAll(then completion: @escaping () -> Void) {
        guard !jobs.isEmpty else { completion(); return }
        whenAllFinished = completion
        for id in order {
            jobs[id]?.job.counter.cancel()
        }
        // 차례를 기다리던 작업도 바로 시작시켜 취소된 상태로 끝나게 한다
        while !waitingQueue.isEmpty {
            let next = waitingQueue.removeFirst()
            runningCount += 1
            next.resume.resume()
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
        onChange?()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 80),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = L("작업")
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
            content.widthAnchor.constraint(equalToConstant: 440),
        ])
        panel.contentView = content
        return panel
    }

    /// 작업 창을 띄운다 (툴바의 진행 표시를 눌렀을 때도).
    func showPanel(near window: NSWindow?) {
        guard !jobs.isEmpty else { return }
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
        panel.setContentSize(NSSize(width: 440, height: height))
    }
}

/// 작업 창의 한 줄: 제목, 진행 막대, 용량·남은 시간, 일시정지·취소 버튼.
@MainActor
final class TransferRowView: NSView {
    private let job: TransferJob
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private var pauseButton: NSButton!
    private var cancelButton: NSButton!

    // 속도 계산 (일시정지한 시간은 빼고, 최근 속도에 무게를 둔다)
    private var lastDone: Int64 = 0
    private var lastTime = Date()
    private var speed: Double = 0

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

        pauseButton = Self.symbolButton("pause.circle.fill", L("일시정지"), target: self, action: #selector(pauseClicked(_:)))
        cancelButton = Self.symbolButton("xmark.circle.fill", L("취소"), target: self, action: #selector(cancelClicked(_:)))

        let buttons = NSStackView(views: [pauseButton, cancelButton])
        buttons.orientation = .horizontal
        buttons.spacing = 4

        for v in [titleLabel, detailLabel, bar, buttons] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 408),
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -8),
            bar.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -8),
            buttons.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: buttons.leadingAnchor, constant: -8),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func symbolButton(_ symbol: String, _ label: String, target: AnyObject, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: target, action: action)
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    @objc private func pauseClicked(_ sender: Any?) {
        let paused = !job.counter.isPaused
        job.counter.setPaused(paused)
        let symbol = paused ? "play.circle.fill" : "pause.circle.fill"
        let label = paused ? L("계속") : L("일시정지")
        pauseButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        pauseButton.toolTip = label
        pauseButton.setAccessibilityLabel(label)
        lastTime = Date()   // 멈춘 시간은 속도 계산에서 뺀다
        update()
    }

    @objc private func cancelClicked(_ sender: Any?) {
        job.counter.cancel()
        cancelButton.isEnabled = false
        pauseButton.isEnabled = false
        detailLabel.stringValue = L("취소하는 중…")
    }

    func update() {
        let s = job.counter.snapshot
        let position = job.itemCount > 1 ? " (\(min(s.itemIndex + 1, job.itemCount))/\(job.itemCount))" : ""
        titleLabel.stringValue = s.itemName.isEmpty ? job.title : "\(job.title): \(s.itemName)\(position)"

        if s.cancelled {
            detailLabel.stringValue = L("취소하는 중…")
            return
        }
        if job.isWaiting {
            bar.isIndeterminate = true
            bar.stopAnimation(nil)
            detailLabel.stringValue = L("대기 중 (앞의 작업이 끝나면 시작합니다)")
            return
        }
        if s.preparing {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            detailLabel.stringValue = L("크기를 계산하는 중…")
            return
        }
        if let activity = job.activityText {
            bar.isIndeterminate = true
            if s.paused {
                bar.stopAnimation(nil)
                detailLabel.stringValue = activity + L(" · 일시정지됨")
            } else {
                bar.startAnimation(nil)
                detailLabel.stringValue = activity
            }
            return
        }
        bar.stopAnimation(nil)
        bar.isIndeterminate = false
        let fraction = s.total > 0 ? Double(s.done) / Double(s.total) : 0
        bar.doubleValue = min(1, fraction)

        var text = "\(Formatters.bytes(s.done)) / \(Formatters.bytes(s.total))"
        if s.paused {
            text += L(" · 일시정지됨")
            detailLabel.stringValue = text
            return
        }

        let now = Date()
        let dt = now.timeIntervalSince(lastTime)
        if dt >= 0.2 {
            let instant = Double(max(0, s.done - lastDone)) / dt
            speed = speed == 0 ? instant : speed * 0.8 + instant * 0.2
            lastDone = s.done
            lastTime = now
        }
        if speed > 0, s.total > s.done {
            let remaining = Double(s.total - s.done) / speed
            text += LF(" · %@/초 · 남은 시간 %@", "\(Formatters.bytes(Int64(speed)))", "\(Self.durationText(remaining))")
        }
        detailLabel.stringValue = text
    }

    private static func durationText(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return LF("약 %@초", "\(max(1, s))") }
        if s < 3600 { return LF("약 %@분 %@초", "\(s / 60)", "\(s % 60)") }
        return LF("약 %@시간 %@분", "\(s / 3600)", "\((s % 3600) / 60)")
    }
}
