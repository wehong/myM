import AppKit
import Quartz
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import CoreMedia

/// 4열: Quick Look 미리보기 + 속성. UI-30 ~ UI-32, FN-50 ~ FN-55
final class InspectorViewController: NSViewController, NSTextFieldDelegate {
    /// 인스펙터에서 이름을 바꿀 때 (성공하면 true). 실행 취소 등록은 페인이 한다.
    var onRename: ((URL, String) -> Bool)?
    /// 태그처럼 목록에는 안 보이는 속성을 바꾼 뒤 알린다
    var onChanged: (() -> Void)?

    private var previewView: QLPreviewView!
    /// Quick Look이 텍스트로 보여 주지 않는 파일(.bat 등)의 내용을 직접 보여 주는 창
    private var textScroll: NSScrollView!
    private var textView: NSTextView!
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let propertiesContainer = NSStackView()
    private var shownURL: URL?
    /// 글자 크기를 바꾸면 지금 보이는 항목을 다시 그린다
    private var shownURLs: [URL] = []
    private var observingSettings = false
    private var folderSizeTask: Task<Void, Never>?
    private weak var folderSizeField: NSTextField?
    private weak var tagsField: NSTextField?
    private var mediaTask: Task<Void, Never>?

    override func loadView() {
        let root = NSView()

        previewView = QLPreviewView(frame: .zero, style: .normal)
        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.autostarts = false   // 소리·동영상은 사용자가 재생 버튼을 눌렀을 때만 재생
        previewView.shouldCloseWithWindow = true

        titleLabel.font = .systemFont(ofSize: AppSettings.rowSize.titleFontSize, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.maximumNumberOfLines = 3
        titleLabel.isSelectable = true
        titleLabel.delegate = self
        titleLabel.setAccessibilityLabel(L("이름"))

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
        shownURLs = urls
        if !observingSettings {
            observingSettings = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewSettingsChanged(_:)),
                                                   name: AppSettings.viewSettingsChanged, object: nil)
        }
        titleLabel.font = .systemFont(ofSize: AppSettings.rowSize.titleFontSize, weight: .semibold)
        folderSizeTask?.cancel()
        folderSizeTask = nil
        mediaTask?.cancel()
        mediaTask = nil
        setTitleEditable(false)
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
            titleLabel.stringValue = LF("%@개 항목 선택", "\(urls.count)")
            var total: Int64 = 0
            var folders = 0
            for url in urls {
                let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if v?.isDirectory == true { folders += 1 } else { total += Int64(v?.fileSize ?? 0) }
            }
            addRow(L("파일 크기 합계"), Formatters.fileSize(total))
            if folders > 0 {
                addRow(L("폴더"), LF("%@개 (크기 합계에서 제외)", "\(folders)"))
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
        // UI-32: 이름은 여기서 바로 바꿀 수 있다. 시스템이 현지화한 폴더 이름(데스크탑 등)은 바꾸지 않는다.
        let localized = v?.localizedName ?? url.lastPathComponent
        let systemLocalized = v?.isDirectory == true && localized != url.lastPathComponent
        if systemLocalized {
            titleLabel.stringValue = localized
        } else {
            titleLabel.stringValue = url.lastPathComponent
            setTitleEditable(onRename != nil)
        }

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

        addRow(L("종류"), v?.localizedTypeDescription ?? "--")
        if let textPreview {
            addRow(L("미리보기"), LF("텍스트 (%@)", "\(textPreview.encodingName)")
                   + (textPreview.truncated ? LF(", 앞부분 %@KB만 표시", "\(TextPreview.maxBytes / 1024)") : ""))
        }

        // FN-52 크기. 폴더는 백그라운드에서 계산 (FN-54)
        if v?.isDirectory == true {
            // OP-04: 전에 계산해 둔 값이 있으면 먼저 보여 준다
            let cached = FolderSizeCache.shared.entry(for: url)
            if AppSettings.autoFolderSize {
                let field = addRow(L("크기"), cached.map {
                    LF("%@ (지난 계산, 다시 계산 중…)", Self.folderSizeText($0.bytes, $0.files))
                } ?? L("계산 중…"))
                folderSizeField = field
                startFolderSize(url)
            } else {
                // 설정에서 자동 계산을 끄면 버튼을 눌렀을 때만 계산한다
                let field = addRow(L("크기"), cached.map {
                    LF("%@ (%@ 계산)", Self.folderSizeText($0.bytes, $0.files), Formatters.dateString($0.measured))
                } ?? "--")
                folderSizeField = field
                let button = NSButton(title: L("크기 계산"), target: self, action: #selector(calculateFolderSize(_:)))
                button.controlSize = .small
                button.bezelStyle = .rounded
                propertiesContainer.addArrangedSubview(button)
            }
        } else {
            addRow(L("크기"), Formatters.bytesDetailed(Int64(v?.fileSize ?? 0)))
        }

        addRow(L("#인스펙터:위치"), url.deletingLastPathComponent().path)
        addRow(L("생성일"), Formatters.dateString(v?.creationDate))
        addRow(L("수정일"), Formatters.dateString(v?.contentModificationDate))
        addRow(L("마지막으로 연 날짜"), Formatters.dateString(v?.contentAccessDate))

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
            let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let owner = attrs[.ownerAccountName] as? String ?? "?"
            let group = attrs[.groupOwnerAccountName] as? String ?? "?"
            addRow(L("권한"), "\(Formatters.permissions(mode))  \(owner):\(group)")
        }

        if let v {
            let cloud = CloudState.read(v)
            if cloud.isCloud {
                addRow("iCloud", cloud.state?.label ?? L("이 Mac에 다운로드됨"))
            }
        }

        // 태그: 쉼표로 구분해 입력하고 Return
        let tags = addRow(L("태그"), (v?.tagNames ?? []).joined(separator: ", "))
        tags.isEditable = true
        tags.isBezeled = true
        tags.bezelStyle = .roundedBezel
        tags.drawsBackground = true
        tags.placeholderString = L("쉼표로 구분 (예: 업무, 중요)")
        tags.delegate = self
        tags.setAccessibilityLabel(L("태그"))
        tagsField = tags

        // FN-53 형식별 추가 속성 (최초본: 심볼릭 링크 원본, 이미지 해상도)
        if v?.isSymbolicLink == true,
           let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
            addRow(L("원본"), dest)
        } else if (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true, !cloudOnly {
            // Finder 별칭: 가리키는 곳 (원본이 없어졌으면 그렇다고 표시)
            if let target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) {
                addRow(L("원본"), target.path)
            } else {
                addRow(L("원본"), L("찾을 수 없음"))
            }
        }
        if let type = v?.contentType, type.conforms(to: .image), !cloudOnly, let info = Self.imageInfo(url) {
            addRow(L("해상도"), LF("%@ × %@ 픽셀", "\(info.width)", "\(info.height)"))
            if let space = info.colorSpace { addRow(L("색 공간"), space) }
        }
        // 앱: 버전 (빌드 번호)
        if v?.isPackage == true, url.pathExtension.lowercased() == "app",
           let info = Bundle(url: url)?.infoDictionary {
            let short = info["CFBundleShortVersionString"] as? String
            let build = info["CFBundleVersion"] as? String
            switch (short, build) {
            case let (s?, b?) where s != b: addRow(L("버전"), "\(s) (\(b))")
            case let (s?, _): addRow(L("버전"), s)
            case (nil, let b?): addRow(L("버전"), b)
            default: break
            }
        }
        // FN-53: 소리·동영상의 길이와 화면 크기 (iCloud에만 있는 파일은 건너뛴다)
        if let type = v?.contentType, !cloudOnly, type.conforms(to: .audiovisualContent) {
            let field = addRow(L("재생 시간"), L("읽는 중…"))
            startMediaInfo(url, field: field)
        }
    }

    private func startMediaInfo(_ url: URL, field: NSTextField) {
        mediaTask = Task { [weak self, weak field] in
            let asset = AVURLAsset(url: url)
            guard let duration = try? await asset.load(.duration) else {
                if self?.shownURL == url { field?.stringValue = "--" }
                return
            }
            // 코덱: 트랙마다 형식 설명의 FourCC를 읽는다 (영상 먼저, 그다음 소리)
            var codecs: [String] = []
            for mediaType in [AVMediaType.video, .audio] {
                for track in (try? await asset.loadTracks(withMediaType: mediaType)) ?? [] {
                    for description in (try? await track.load(.formatDescriptions)) ?? [] {
                        let name = Self.codecName(CMFormatDescriptionGetMediaSubType(description))
                        if !codecs.contains(name) { codecs.append(name) }
                    }
                }
            }
            var dimensions: CGSize?
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let loaded = try? await track.load(.naturalSize, .preferredTransform) {
                let r = CGRect(origin: .zero, size: loaded.0).applying(loaded.1)
                dimensions = CGSize(width: abs(r.width), height: abs(r.height))
            }
            guard let self, !Task.isCancelled, self.shownURL == url else { return }
            field?.stringValue = Formatters.duration(duration.seconds)
            if let d = dimensions {
                self.addRow(L("화면 크기"), LF("%@ × %@ 픽셀", "\(Int(d.width))", "\(Int(d.height))"))
            }
            if !codecs.isEmpty {
                self.addRow(L("코덱"), codecs.joined(separator: ", "))
            }
        }
    }

    /// FourCC를 사람이 읽는 코덱 이름으로. 모르는 것은 FourCC 그대로.
    private static func codecName(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        let fourCC = String(bytes: bytes, encoding: .macOSRoman)?.trimmingCharacters(in: .whitespaces) ?? "\(code)"
        let known: [String: String] = [
            "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "dvh1": "HEVC (Dolby Vision)",
            "av01": "AV1", "vp09": "VP9", "mp4v": "MPEG-4", "jpeg": "Motion JPEG",
            "apcn": "ProRes 422", "apcs": "ProRes 422 LT", "apco": "ProRes 422 Proxy", "apch": "ProRes 422 HQ",
            "ap4h": "ProRes 4444", "ap4x": "ProRes 4444 XQ",
            "aac": "AAC", "mp4a": "AAC", ".mp3": "MP3", "alac": "Apple Lossless", "lpcm": "PCM",
            "ac-3": "AC-3", "ec-3": "E-AC-3", "opus": "Opus", "fLaC": "FLAC", "ima4": "IMA ADPCM",
        ]
        return known[fourCC] ?? fourCC
    }

    @objc private func calculateFolderSize(_ sender: NSButton) {
        guard let url = shownURL else { return }
        sender.isHidden = true
        folderSizeField?.stringValue = L("계산 중…")
        startFolderSize(url)
    }

    // MARK: - 이름·태그 편집

    private func setTitleEditable(_ editable: Bool) {
        titleLabel.isEditable = editable
        titleLabel.toolTip = editable ? L("클릭해서 이름 변경") : nil
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let url = shownURL else { return }
        if field === titleLabel {
            let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard newName != url.lastPathComponent else { return }
            if onRename?(url, newName) != true {
                field.stringValue = url.lastPathComponent   // 실패하면 원래 이름으로
            }
            // 성공하면 페인이 새 항목을 선택하고, 그 선택이 다시 인스펙터로 온다
        } else if field === tagsField {
            let tags = field.stringValue.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let current = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
            guard tags != current else { return }
            do {
                try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
                AppLog.write(LF("태그 변경: %@ → %@", "\(url.path)", "\(tags.joined(separator: ", "))"))
                onChanged?()
            } catch {
                field.stringValue = current.joined(separator: ", ")
                FileOperations.showError(LF("태그를 바꿀 수 없습니다: %@", "\(FileErrorAdvice.describe(error))"), window: view.window)
            }
        }
    }

    /// 이미지의 픽셀 크기와 색 공간 ("RGB · Display P3"처럼 색 모델과 ICC 프로파일 이름)
    private static func imageInfo(_ url: URL) -> (width: Int, height: Int, colorSpace: String?)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let model = props[kCGImagePropertyColorModel] as? String
        let profile = props[kCGImagePropertyProfileName] as? String
        let space = [model, profile].compactMap { $0 }.joined(separator: " · ")
        return (w, h, space.isEmpty ? nil : space)
    }

    private func startFolderSize(_ url: URL) {
        folderSizeTask = Task.detached(priority: .utility) { [weak self] in
            guard let result = Self.measureFolder(url) else { return }   // nil = 취소됨
            FolderSizeCache.shared.store(bytes: result.bytes, files: result.files, for: url)
            await self?.showFolderSize(result, for: url)
        }
    }

    /// 백그라운드에서 계산한 폴더 크기를 화면에 반영한다 (그 사이 선택이 바뀌었으면 버린다).
    private func showFolderSize(_ result: (bytes: Int64, files: Int), for url: URL) {
        guard shownURL == url else { return }
        folderSizeField?.stringValue = Self.folderSizeText(result.bytes, result.files)
    }

    private static func folderSizeText(_ bytes: Int64, _ files: Int) -> String {
        LF("%@, 파일 %@개", "\(Formatters.bytesDetailed(bytes))", "\(files)")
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

    /// 정보 보기로 불렸을 때 테두리를 잠깐 강조색으로 칠했다가 지운다
    func flash() {
        guard isViewLoaded else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        layer.borderColor = NSColor.controlAccentColor.cgColor
        let animation = CABasicAnimation(keyPath: "borderWidth")
        animation.fromValue = 3
        animation.toValue = 0
        animation.duration = 0.9
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.borderWidth = 0
        layer.add(animation, forKey: "flash")
    }

    @objc private func viewSettingsChanged(_ note: Notification) {
        show(shownURLs)
    }

    private func clearProperties() {
        for view in propertiesContainer.arrangedSubviews {
            propertiesContainer.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        folderSizeField = nil
        tagsField = nil
    }

    @discardableResult
    private func addRow(_ label: String, _ value: String) -> NSTextField {
        let name = NSTextField(labelWithString: label)
        name.font = .systemFont(ofSize: AppSettings.rowSize.smallFontSize)
        name.textColor = .secondaryLabelColor

        let valueField = NSTextField(wrappingLabelWithString: value)
        valueField.font = .systemFont(ofSize: AppSettings.rowSize.smallFontSize)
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
        if data.isEmpty { return knownText ? Result(text: "", encodingName: L("빈 파일"), truncated: false) : nil }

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
