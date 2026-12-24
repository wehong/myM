import AppKit
import Quartz
import ImageIO
import UniformTypeIdentifiers

/// 4열: Quick Look 미리보기 + 속성. UI-30 ~ UI-32, FN-50 ~ FN-55
final class InspectorViewController: NSViewController {
    private var previewView: QLPreviewView!
    /// Quick Look이 텍스트로 보여 주지 않는 파일(.bat 등)의 내용을 직접 보여 주는 창
    private var textScroll: NSScrollView!
    private var textView: NSTextView!
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let propertiesContainer = NSStackView()
    private var shownURL: URL?
    private var folderSizeTask: Task<Void, Never>?
    private weak var folderSizeField: NSTextField?

    override func loadView() {
        let root = NSView()

        previewView = QLPreviewView(frame: .zero, style: .normal)
        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.autostarts = false   // 소리·동영상은 사용자가 재생 버튼을 눌렀을 때만 재생
        previewView.shouldCloseWithWindow = true

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.maximumNumberOfLines = 3
        titleLabel.isSelectable = true

        propertiesContainer.orientation = .vertical
        propertiesContainer.alignment = .leading
        propertiesContainer.spacing = 6
        propertiesContainer.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let docView = FlippedView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(titleLabel)
        docView.addSubview(propertiesContainer)
        scroll.documentView = docView

        textScroll = NSTextView.scrollableTextView()
        textScroll.translatesAutoresizingMaskIntoConstraints = false
        textScroll.borderType = .bezelBorder
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.isHidden = true
        textView = textScroll.documentView as? NSTextView
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 4, height: 6)

        root.addSubview(previewView)
        root.addSubview(textScroll)
        root.addSubview(scroll)

        NSLayoutConstraint.activate([
            previewView.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            previewView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            previewView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            previewView.heightAnchor.constraint(equalTo: root.heightAnchor, multiplier: 0.42),

            // 텍스트 미리보기는 Quick Look 미리보기와 같은 자리
            textScroll.topAnchor.constraint(equalTo: previewView.topAnchor),
            textScroll.leadingAnchor.constraint(equalTo: previewView.leadingAnchor),
            textScroll.trailingAnchor.constraint(equalTo: previewView.trailingAnchor),
            textScroll.bottomAnchor.constraint(equalTo: previewView.bottomAnchor),

            scroll.topAnchor.constraint(equalTo: previewView.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            docView.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            docView.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),

            titleLabel.topAnchor.constraint(equalTo: docView.topAnchor, constant: 4),
            titleLabel.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -12),

            propertiesContainer.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            propertiesContainer.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 12),
            propertiesContainer.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -12),
            propertiesContainer.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -12),
        ])

        view = root
        show([])
    }

    /// 선택이 바뀔 때마다 호출된다.
    func show(_ urls: [URL]) {
        guard isViewLoaded else { return }
        folderSizeTask?.cancel()
        folderSizeTask = nil
        clearProperties()
        previewView.isHidden = urls.count != 1   // 빈 미리보기 상자도 보이지 않게
        textScroll.isHidden = true
        textView.string = ""

        switch urls.count {
        case 0:
            shownURL = nil
            previewView.previewItem = nil
            titleLabel.stringValue = ""   // 선택이 없으면 아무것도 표시하지 않는다
        case 1:
            showSingle(urls[0])
        default:
            // UI-31: 여러 개 선택 시 개수와 총 크기
            shownURL = nil
            previewView.previewItem = nil
            titleLabel.stringValue = "\(urls.count)개 항목 선택"
            var total: Int64 = 0
            var folders = 0
            for url in urls {
                let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if v?.isDirectory == true { folders += 1 } else { total += Int64(v?.fileSize ?? 0) }
            }
            addRow("파일 크기 합계", Formatters.bytes(total))
            if folders > 0 {
                addRow("폴더", "\(folders)개 (크기 합계에서 제외)")
            }
        }
    }

    private func showSingle(_ url: URL) {
        shownURL = url

        var keys: Set<URLResourceKey> = [
            .localizedNameKey, .localizedTypeDescriptionKey, .fileSizeKey, .isDirectoryKey, .isPackageKey,
            .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey, .contentAccessDateKey,
            .tagNamesKey, .contentTypeKey,
        ]
        keys.formUnion(CloudState.resourceKeys)
        let v = try? url.resourceValues(forKeys: keys)
        titleLabel.stringValue = v?.localizedName ?? url.lastPathComponent

        // FN-50: .bat 같은 텍스트 파일은 직접 읽어서 보여 준다.
        // iCloud에만 있는 파일은 읽으면 다운로드가 시작되므로 건너뛴다.
        let cloudOnly = v.map { CloudState.read($0).state == .notDownloaded } ?? false
        var textPreview: TextPreview.Result?
        if v?.isDirectory != true, !cloudOnly {
            textPreview = TextPreview.load(url, type: v?.contentType)
        }
        if let textPreview {
            previewView.previewItem = nil
            previewView.isHidden = true
            textView.string = textPreview.text
            textView.scrollToBeginningOfDocument(nil)
            textScroll.isHidden = false
        } else {
            previewView.isHidden = false
            previewView.previewItem = url as NSURL
        }

        addRow("종류", v?.localizedTypeDescription ?? "--")
        if let textPreview {
            addRow("미리보기", "텍스트 (\(textPreview.encodingName))"
                   + (textPreview.truncated ? ", 앞부분 \(TextPreview.maxBytes / 1024)KB만 표시" : ""))
        }

        // FN-52 크기. 폴더는 백그라운드에서 계산 (FN-54)
        if v?.isDirectory == true {
            let field = addRow("크기", "계산 중…")
            folderSizeField = field
            startFolderSize(url)
        } else {
            addRow("크기", Formatters.bytesDetailed(Int64(v?.fileSize ?? 0)))
        }

        addRow("위치", url.deletingLastPathComponent().path)
        addRow("생성일", Formatters.dateString(v?.creationDate))
        addRow("수정일", Formatters.dateString(v?.contentModificationDate))
        addRow("마지막으로 연 날짜", Formatters.dateString(v?.contentAccessDate))

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
            let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let owner = attrs[.ownerAccountName] as? String ?? "?"
            let group = attrs[.groupOwnerAccountName] as? String ?? "?"
            addRow("권한", "\(Formatters.permissions(mode))  \(owner):\(group)")
        }

        if let v {
            let cloud = CloudState.read(v)
            if cloud.isCloud {
                addRow("iCloud", cloud.state?.label ?? "이 Mac에 다운로드됨")
            }
        }

        if let tags = v?.tagNames, !tags.isEmpty {
            addRow("태그", tags.joined(separator: ", "))
        }

        // FN-53 형식별 추가 속성 (최초본: 심볼릭 링크 원본, 이미지 해상도)
        if v?.isSymbolicLink == true,
           let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
            addRow("원본", dest)
        }
        if let type = v?.contentType, type.conforms(to: .image), let size = Self.imagePixelSize(url) {
            addRow("해상도", "\(size.width) × \(size.height) 픽셀")
        }
    }

    private static func imagePixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    private func startFolderSize(_ url: URL) {
        folderSizeTask = Task.detached(priority: .utility) { [weak self] in
            guard let result = Self.measureFolder(url) else { return }   // nil = 취소됨
            await self?.showFolderSize(result, for: url)
        }
    }

    /// 백그라운드에서 계산한 폴더 크기를 화면에 반영한다 (그 사이 선택이 바뀌었으면 버린다).
    private func showFolderSize(_ result: (bytes: Int64, files: Int), for url: URL) {
        guard shownURL == url else { return }
        folderSizeField?.stringValue = "\(Formatters.bytesDetailed(result.bytes)), 파일 \(result.files)개"
    }

    /// 폴더 안 파일 크기 합계. 작업이 취소되면 nil.
    nonisolated private static func measureFolder(_ url: URL) -> (bytes: Int64, files: Int)? {
        var total: Int64 = 0
        var count = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }
        ) else { return (0, 0) }
        while let next = enumerator.nextObject() {
            if Task.isCancelled { return nil }
            guard let fileURL = next as? URL,
                  let v = try? fileURL.resourceValues(forKeys: Set(keys)),
                  v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
            count += 1
        }
        return (total, count)
    }

    // MARK: - 속성 행

    private func clearProperties() {
        for view in propertiesContainer.arrangedSubviews {
            propertiesContainer.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        folderSizeField = nil
    }

    @discardableResult
    private func addRow(_ label: String, _ value: String) -> NSTextField {
        let name = NSTextField(labelWithString: label)
        name.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        name.textColor = .secondaryLabelColor

        let valueField = NSTextField(wrappingLabelWithString: value)
        valueField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        valueField.isSelectable = true

        let stack = NSStackView(views: [name, valueField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        propertiesContainer.addArrangedSubview(stack)
        stack.widthAnchor.constraint(equalTo: propertiesContainer.widthAnchor).isActive = true
        valueField.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return valueField
    }
}

/// 스크롤 내용이 위에서부터 쌓이도록 좌표를 뒤집은 뷰.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Quick Look이 텍스트로 보여 주지 않는 텍스트 파일을 직접 읽는다.
enum TextPreview {
    struct Result {
        let text: String
        let encodingName: String
        let truncated: Bool
    }

    static let maxBytes = 256 * 1024

    /// 내용이 텍스트인 것으로 알려진 확장자 (Windows 스크립트·설정 파일 등)
    static let textExtensions: Set<String> = [
        "bat", "cmd", "ps1", "psm1", "psd1", "vbs", "reg", "inf", "ini", "cfg", "conf", "config",
        "log", "nfo", "diz", "properties", "env", "toml", "yaml", "yml", "sh", "zsh", "bash", "fish",
        "srt", "sub", "smi", "csv", "tsv", "lst", "asm", "s", "bas", "mak", "gitignore", "editorconfig",
    ]

    static func load(_ url: URL, type: UTType?) -> Result? {
        let ext = url.pathExtension.lowercased()
        let knownText = textExtensions.contains(ext)
        // 형식을 모르는 파일(확장자 없음, 낯선 확장자)도 내용이 텍스트면 보여 준다
        let unknownType = type == nil || type == .data || (type?.identifier.hasPrefix("dyn.") ?? false)
        guard knownText || unknownType else { return nil }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes + 1)) ?? Data()
        if data.isEmpty { return knownText ? Result(text: "", encodingName: "빈 파일", truncated: false) : nil }

        let truncated = data.count > maxBytes
        guard let decoded = decode(Data(data.prefix(maxBytes))) else { return nil }
        return Result(text: decoded.text, encodingName: decoded.encoding, truncated: truncated)
    }

    private static func decode(_ data: Data) -> (text: String, encoding: String)? {
        let bytes = [UInt8](data)
        // BOM
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]), let s = String(data: data.dropFirst(3), encoding: .utf8) {
            return (s, "UTF-8")
        }
        if bytes.starts(with: [0xFF, 0xFE]), let s = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) {
            return (s, "UTF-16")
        }
        if bytes.starts(with: [0xFE, 0xFF]), let s = String(data: data.dropFirst(2), encoding: .utf16BigEndian) {
            return (s, "UTF-16")
        }

        // 이진 파일 걸러내기: NUL이 있거나 제어 문자가 많으면 텍스트가 아니다
        if bytes.contains(0) { return nil }
        let control = bytes.reduce(0) { n, b in
            (b < 0x09 || (b > 0x0D && b < 0x20 && b != 0x1B)) ? n + 1 : n
        }
        if control * 100 > bytes.count { return nil }

        // UTF-8 (잘린 끝부분의 반쪽 글자는 1~3바이트 버리고 다시 시도)
        for cut in 0...3 where bytes.count > cut {
            if let s = String(data: data.dropLast(cut), encoding: .utf8) { return (s, "UTF-8") }
        }
        // 한국어 Windows의 기본 인코딩 (CP949 / EUC-KR)
        let cp949 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
        for cut in 0...1 where bytes.count > cut {
            if let s = String(data: data.dropLast(cut), encoding: cp949) { return (s, "CP949") }
        }
        if let s = String(data: data, encoding: .windowsCP1252) { return (s, "Windows-1252") }
        return nil
    }
}
