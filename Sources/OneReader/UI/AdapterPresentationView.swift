#if os(macOS)
import AppKit
import QuickLookUI
#else
import UIKit
#endif
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct PresentationSurfaceDescriptor: Identifiable, Hashable, Sendable {
    let id: PresentationSurface
    let supportsTextSelection: Bool
    let supportsStructuredHighlight: Bool
    let supportsFind: Bool
    let limitation: String?
}

struct PresentationRegistry: Sendable {
    static let standard = PresentationRegistry(descriptors: [
        PresentationSurfaceDescriptor(id: .nativeImage, supportsTextSelection: true,
            supportsStructuredHighlight: true, supportsFind: true, limitation: "文字选择和搜索需先在本机识别"),
        PresentationSurfaceDescriptor(
            id: .pdfKit,
            supportsTextSelection: true,
            supportsStructuredHighlight: true,
            supportsFind: true,
            limitation: nil
        ),
        PresentationSurfaceDescriptor(
            id: .nativeMarkdown,
            supportsTextSelection: true,
            supportsStructuredHighlight: true,
            supportsFind: true,
            limitation: nil
        ),
        PresentationSurfaceDescriptor(
            id: .nativeText,
            supportsTextSelection: true,
            supportsStructuredHighlight: true,
            supportsFind: true,
            limitation: nil
        ),
        PresentationSurfaceDescriptor(
            id: .nativeCode,
            supportsTextSelection: true,
            supportsStructuredHighlight: true,
            supportsFind: true,
            limitation: nil
        ),
        PresentationSurfaceDescriptor(
            id: .sanitizedWeb,
            supportsTextSelection: true,
            supportsStructuredHighlight: true,
            supportsFind: true,
            limitation: "来源脚本、自动外链与跨来源资源读取已禁用"
        ),
        PresentationSurfaceDescriptor(
            id: .quickLook,
            supportsTextSelection: false,
            supportsStructuredHighlight: false,
            supportsFind: false,
            limitation: "仅支持来源级书签和笔记"
        ),
    ])

    private let descriptors: [PresentationSurface: PresentationSurfaceDescriptor]

    init(descriptors: [PresentationSurfaceDescriptor]) {
        self.descriptors = Dictionary(uniqueKeysWithValues: descriptors.map { ($0.id, $0) })
    }

    func descriptor(for surface: PresentationSurface) -> PresentationSurfaceDescriptor? {
        descriptors[surface]
    }
}

struct AdapterPresentationView: View {
    @Environment(\.colorScheme) private var colorScheme

    let document: PresentationDocument
    let captureTargetID: UUID
    let preferences: ReaderPreferences
    let onSelectionChange: (ReaderSelection?) -> Void
    let onPositionChange: (ReadingPositionUpdate) -> Void
    var pdfZoomRequest: PDFZoomRequest? = nil
    var onPDFZoomChange: ((Double) -> Void)? = nil
    var ocrRevision: OCRRevision? = nil
    var ocrTextSelectionEnabled = false
    var highlights: [Annotation] = []
    var clearSelectionToken = UUID()
    var onHighlightTap: ((String) -> Void)? = nil
    var onOpenLink: ((URL) -> Void)? = nil

    var body: some View {
        Group {
            switch document.surface {
            case .pdfKit:
                if let url = document.contentURL {
                    ManagedPDFPresentation(
                        url: url,
                        documentLocator: document.locator,
                        captureTargetID: captureTargetID,
                        pageIndex: document.locator.pdfPageIndex ?? 0,
                        scale: preferences.pdfScale,
                        onSelectionChange: onSelectionChange,
                        onPositionChange: onPositionChange,
                        zoomRequest: pdfZoomRequest,
                        onZoomChange: onPDFZoomChange,
                        ocrRevision: ocrRevision,
                        ocrTextSelectionEnabled: ocrTextSelectionEnabled,
                        highlights: highlights,
                        clearSelectionToken: clearSelectionToken,
                        onHighlightTap: onHighlightTap
                    )
                } else {
                    unavailable("PDF 内容不可用")
                }
            case .nativeMarkdown:
                nativePresentation(kind: .markdown)
            case .nativeImage:
                OCRImagePresentation(document: document, revision: ocrRevision, selectable: ocrTextSelectionEnabled,
                    onSelection: onSelectionChange, onPosition: onPositionChange, captureTargetID: captureTargetID)
            case .nativeText:
                nativePresentation(kind: .text)
            case .nativeCode:
                nativePresentation(kind: .code)
            case .sanitizedWeb:
                ControlledWebPresentation(
                    document: document,
                    captureTargetID: captureTargetID,
                    preferences: preferences,
                    colorScheme: resolvedColorScheme,
                    onSelectionChange: onSelectionChange,
                    onPositionChange: onPositionChange,
                    highlights: highlights,
                    clearSelectionToken: clearSelectionToken,
                    onHighlightTap: onHighlightTap,
                    onOpenLink: onOpenLink
                )
            case .quickLook:
                if let url = document.contentURL {
                    ManagedQuickLookPresentation(url: url)
                        .onAppear {
                            onSelectionChange(nil)
                            onPositionChange(
                                ReadingPositionUpdate(
                                    locator: document.locator,
                                    granularity: .document,
                                    displayLabel: ReadingPositionUpdate.label(
                                        for: document.locator,
                                        detail: "已打开（系统预览仅支持来源级位置）"
                                    )
                                )
                            )
                        }
                } else {
                    unavailable("系统预览内容不可用")
                }
            }
        }
        .background(backgroundColor)
        .preferredColorScheme(preferredColorScheme)
    }

    private var preferredColorScheme: ColorScheme? {
        switch preferences.theme {
        case .system: nil
        case .paper, .sepia: .light
        case .dark: .dark
        }
    }

    private var resolvedColorScheme: ColorScheme {
        preferredColorScheme ?? colorScheme
    }

    private var backgroundColor: Color {
        switch preferences.theme {
        case .system: ReaderTheme.paper
        case .paper: Color(red: 0.985, green: 0.976, blue: 0.940)
        case .sepia: ReaderTheme.sepiaPaper
        case .dark: Color(red: 0.086, green: 0.090, blue: 0.094)
        }
    }

    private func unavailable(_ message: String) -> some View {
        ContentUnavailableView(
            "无法呈现",
            systemImage: "doc.questionmark",
            description: Text(message)
        )
    }

    @ViewBuilder
    private func nativePresentation(kind: NativeTextPresentationKind) -> some View {
        let presentation = NativeSelectableTextPresentation(
            content: document.content ?? "",
            contentIdentity: document.id,
            locator: document.locator,
            kind: kind,
            resourceRootURL: document.baseURL,
            documentBaseURL: document.contentURL?.deletingLastPathComponent(),
            captureTargetID: captureTargetID,
            preferences: preferences,
            onSelectionChange: onSelectionChange,
            onPositionChange: onPositionChange,
            highlights: highlights,
            clearSelectionToken: clearSelectionToken,
            onHighlightTap: onHighlightTap,
            onOpenLink: onOpenLink
        )
#if os(iOS)
        GeometryReader { geometry in
            let viewportSize = ReaderViewportSizing.finiteSize(
                width: geometry.size.width,
                height: geometry.size.height
            ) ?? geometry.size
            let maximumProseWidth = min(
                preferences.lineWidth,
                ReaderTheme.proseMaxWidth
            ) + 48
            let presentationWidth = kind == .code
                ? viewportSize.width
                : min(viewportSize.width, maximumProseWidth)
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                presentation
                    .frame(
                        width: presentationWidth,
                        height: viewportSize.height
                    )
                Spacer(minLength: 0)
            }
            .frame(
                width: viewportSize.width,
                height: viewportSize.height
            )
        }
#else
        if kind == .code {
            presentation
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                presentation
                    .frame(
                        maxWidth: min(preferences.lineWidth, ReaderTheme.proseMaxWidth) + 48,
                        maxHeight: .infinity
                    )
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
#endif
    }
}

enum NativeTextPresentationKind: String {
    case markdown
    case text
    case code
}

enum ReaderViewportSizing {
    static func finiteSize(width: CGFloat?, height: CGFloat?) -> CGSize? {
        guard let width,
              let height,
              width.isFinite,
              height.isFinite,
              width > 0,
              height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}

struct PDFPageRectAnchor: Equatable, Sendable {
    let rect: CGRect

    static func parse(_ rawValue: String?) -> PDFPageRectAnchor? {
        guard let rawValue else { return nil }
        let values = rawValue.split(separator: ",", omittingEmptySubsequences: false)
            .map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard values.count == 4,
              values.allSatisfy({ $0?.isFinite == true }),
              let x = values[0],
              let y = values[1],
              let width = values[2],
              let height = values[3],
              width > 0,
              height > 0 else { return nil }
        return PDFPageRectAnchor(
            rect: CGRect(x: x, y: y, width: width, height: height)
        )
    }

    func clipped(to pageBounds: CGRect) -> CGRect? {
        let clipped = rect.intersection(pageBounds)
        guard !clipped.isNull,
              !clipped.isEmpty,
              clipped.width.isFinite,
              clipped.height.isFinite else { return nil }
        return clipped
    }
}

#if os(macOS)
private struct NativeSelectableTextPresentation: NSViewRepresentable {
    let content: String
    let contentIdentity: String
    let locator: Locator
    let kind: NativeTextPresentationKind
    let resourceRootURL: URL?
    let documentBaseURL: URL?
    let captureTargetID: UUID
    let preferences: ReaderPreferences
    let onSelectionChange: (ReaderSelection?) -> Void
    let onPositionChange: (ReadingPositionUpdate) -> Void
    var highlights: [Annotation] = []
    var clearSelectionToken = UUID()
    var onHighlightTap: ((String) -> Void)? = nil
    var onOpenLink: ((URL) -> Void)? = nil

    private var isCode: Bool { kind == .code }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = ReaderTextScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = isCode
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let initialWidth = isCode
            ? 900
            : min(preferences.lineWidth, ReaderTheme.proseMaxWidth) + 48
        let textView = ReaderTextView(
            frame: NSRect(x: 0, y: 0, width: initialWidth, height: 1)
        )
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = kind == .markdown
        textView.importsGraphics = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 24, height: 28)
        textView.textContainer?.widthTracksTextView = !isCode
        textView.textContainer?.heightTracksTextView = false
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.isHorizontallyResizable = isCode
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.autoresizingMask = [.width]
        textView.setAccessibilityLabel(isCode ? "代码阅读内容" : "文本阅读内容")
        textView.delegate = context.coordinator
        textView.onHighlightTap = onHighlightTap
        textView.appliedClearSelectionToken = clearSelectionToken
        scrollView.documentView = textView
        context.coordinator.observe(textView, scrollView: scrollView)
        apply(to: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ReaderTextView else { return }
        textView.onHighlightTap = onHighlightTap
        if textView.appliedClearSelectionToken != clearSelectionToken {
            textView.appliedClearSelectionToken = clearSelectionToken
            let range = textView.selectedRange()
            if range.length > 0 {
                textView.setSelectedRange(NSRange(location: range.location, length: 0))
            }
        }
        apply(to: textView)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        if let textView = scrollView.documentView as? ReaderTextView {
            textView.pendingAnchor = nil
            coordinator.publishPositionImmediately(from: textView)
        }
        coordinator.stopObserving()
    }

    private func apply(to textView: ReaderTextView) {
        let signature = [
            kind.rawValue,
            contentIdentity,
            String(preferences.fontSize),
            String(preferences.lineSpacing),
            String(Int(preferences.lineWidth.rounded())),
            preferences.fontFamily.rawValue,
            preferences.theme.rawValue,
            resourceRootURL?.standardizedFileURL.path ?? "",
            documentBaseURL?.standardizedFileURL.path ?? "",
        ].joined(separator: ":")
        if textView.renderSignature != signature {
            textView.renderSignature = signature

            let font = isCode
                ? NSFont.monospacedSystemFont(ofSize: preferences.fontSize - 2, weight: .regular)
                : readerProseFont(ofSize: preferences.fontSize)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = preferences.lineSpacing
            paragraph.maximumLineHeight = font.pointSize + preferences.lineSpacing + 4
            let rendered: NSAttributedString
            if kind == .markdown {
                var renderer = NativeMarkdownRenderer(
                    fontSize: preferences.fontSize,
                    lineSpacing: preferences.lineSpacing,
                    fontFamily: preferences.fontFamily,
                    resourceRootURL: resourceRootURL,
                    documentBaseURL: documentBaseURL,
                    maximumImageWidth: min(preferences.lineWidth, ReaderTheme.proseMaxWidth)
                )
                rendered = renderer.render(content)
            } else {
                rendered = NSAttributedString(
                    string: content,
                    attributes: [
                        .font: font,
                        .paragraphStyle: paragraph,
                        .foregroundColor: NSColor.labelColor,
                    ]
                )
            }
            textView.baseRenderedString = NSAttributedString(attributedString: rendered)
            textView.highlightsSignature = nil
            textView.appliedHighlightRanges = []
            textView.textStorage?.setAttributedString(rendered)
            if kind != .markdown {
                textView.font = font
                textView.defaultParagraphStyle = paragraph
                textView.textColor = .labelColor
            }
            textView.backgroundColor = .clear
            textView.anchorSignature = nil
        }
        resizeMarkdownImages(in: textView)
        applyHighlights(to: textView)
        applyAnchor(to: textView)
    }

    private func applyHighlights(to textView: ReaderTextView) {
        let signature = InlineHighlightSupport.highlightsSignature(
            for: highlights,
            documentLocator: locator
        )
        guard textView.highlightsSignature != signature,
              let storage = textView.textStorage else { return }
        let base = textView.baseRenderedString ?? NSAttributedString(attributedString: storage)
        textView.baseRenderedString = base
        textView.highlightsSignature = signature
        textView.appliedHighlightRanges = InlineHighlightSupport.applyNativeHighlights(
            for: highlights,
            documentLocator: locator,
            isMarkdown: kind == .markdown,
            baseAttributedString: base,
            to: storage,
            previousRanges: textView.appliedHighlightRanges
        )
    }

    private func resizeMarkdownImages(
        in textView: ReaderTextView,
        availableWidth: CGFloat? = nil
    ) {
        guard kind == .markdown, let storage = textView.textStorage else { return }
        let preferredWidth = CGFloat(min(preferences.lineWidth, ReaderTheme.proseMaxWidth))
        let viewportWidth = availableWidth
            ?? textView.enclosingScrollView?.contentSize.width
            ?? 0
        let measuredWidth = viewportWidth
            - textView.textContainerInset.width * 2
            - (textView.textContainer?.lineFragmentPadding ?? 0) * 2
        let maximumWidth = measuredWidth > 0
            ? min(preferredWidth, measuredWidth)
            : preferredWidth
        NativeMarkdownRenderer.resizeImageAttachments(
            in: storage,
            maximumImageWidth: max(1, maximumWidth)
        )
    }

    private func readerProseFont(ofSize size: CGFloat) -> NSFont {
        switch preferences.fontFamily {
        case .monospaced:
            return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case .sansSerif:
            return NSFont.systemFont(ofSize: size)
        case .serif:
            let system = NSFont.systemFont(ofSize: size)
            guard let descriptor = system.fontDescriptor.withDesign(.serif) else { return system }
            return NSFont(descriptor: descriptor, size: size) ?? system
        }
    }

    private func applyAnchor(to textView: ReaderTextView) {
        let anchorSignature = [
            locator.stableID,
            locator.textQuote?.prefix ?? "",
            locator.textQuote?.exact ?? "",
            locator.textQuote?.suffix ?? "",
            locator.fingerprint ?? "",
        ].joined(separator: ":")
        guard textView.anchorSignature != anchorSignature else { return }
        textView.anchorSignature = anchorSignature

        let value = textView.string as NSString
        let targetRange: NSRange
        if kind == .markdown,
           let start = locator.payload["startUTF16"].flatMap(Int.init),
           let end = locator.payload["endUTF16"].flatMap(Int.init),
           let storage = textView.textStorage,
           let mapped = MarkdownSourceMap.renderedRange(
               forSourceRange: NSRange(location: start, length: max(0, end - start)),
               in: storage
           ) {
            targetRange = mapped
        } else if let quote = locator.textQuote,
           let quoteRange = Self.range(of: quote, in: value) {
            targetRange = quoteRange
        } else if let startValue = locator.payload[
            kind == .markdown ? "renderedStartUTF16" : "startUTF16"
        ],
                  let start = Int(startValue),
                  start >= 0,
                  start <= value.length {
            let end = kind == .markdown
                ? start
                : min(
                    max(start, Int(locator.payload["endUTF16"] ?? "") ?? start),
                    value.length
                )
            targetRange = NSRange(location: start, length: end - start)
        } else {
            targetRange = NSRange(location: 0, length: 0)
        }

        textView.isApplyingAnchor = true
        textView.pendingAnchor = { textView in
            guard textView.anchorSignature == anchorSignature else { return }
            if locator.payload["positionKind"] == "textViewport",
               let offset = Double(locator.payload["textViewportOffsetY"] ?? ""), offset.isFinite,
               abs(offset) < 1_000_000, targetRange.location < value.length,
               let manager = textView.layoutManager,
               let scrollView = textView.enclosingScrollView {
                manager.ensureLayout(forCharacterRange: NSRange(location: targetRange.location, length: 1))
                let glyph = manager.glyphIndexForCharacter(at: targetRange.location)
                let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let maximum = max(0, textView.bounds.height - scrollView.contentSize.height)
                let y = min(max(rect.minY + textView.textContainerOrigin.y + offset, 0), maximum)
                let rawX = Double(locator.payload["textViewportX"] ?? "") ?? 0
                let x = rawX.isFinite ? min(max(rawX, 0), max(0, textView.bounds.width - scrollView.contentSize.width)) : 0
                textView.setSelectedRange(NSRange(location: targetRange.location, length: 0))
                scrollView.contentView.scroll(to: NSPoint(x: x, y: y))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            } else {
                textView.setSelectedRange(targetRange)
                if targetRange.location > 0 || targetRange.length > 0 { textView.scrollRangeToVisible(targetRange) }
            }
            DispatchQueue.main.async {
                guard textView.anchorSignature == anchorSignature else { return }
                textView.isApplyingAnchor = false
            }
        }
        textView.schedulePendingAnchor()
    }

    private static func range(of quote: TextQuote, in value: NSString) -> NSRange? {
        guard !quote.exact.isEmpty else { return nil }
        let whole = NSRange(location: 0, length: value.length)
        var searchRange = whole
        while searchRange.length > 0 {
            let match = value.range(of: quote.exact, options: [], range: searchRange)
            guard match.location != NSNotFound else { break }

            let prefixMatches = quote.prefix.map { prefix in
                let length = min((prefix as NSString).length, match.location)
                let candidate = value.substring(
                    with: NSRange(location: match.location - length, length: length)
                )
                return candidate.hasSuffix(prefix)
            } ?? true
            let suffixMatches = quote.suffix.map { suffix in
                let suffixStart = NSMaxRange(match)
                let length = min((suffix as NSString).length, value.length - suffixStart)
                let candidate = value.substring(
                    with: NSRange(location: suffixStart, length: length)
                )
                return candidate.hasPrefix(suffix)
            } ?? true
            if prefixMatches && suffixMatches { return match }

            let next = NSMaxRange(match)
            guard next < value.length else { break }
            searchRange = NSRange(location: next, length: value.length - next)
        }
        return nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeSelectableTextPresentation
        private weak var observedTextView: ReaderTextView?
        private var lastPositionSignature: String?
        private var positionPublishTask: Task<Void, Never>?
        private var lastPositionChange = Date.distantPast

        init(parent: NativeSelectableTextPresentation) {
            self.parent = parent
        }

        func textView(
            _ textView: NSTextView,
            clickedOnLink link: Any,
            at charIndex: Int
        ) -> Bool {
            let url: URL?
            if let direct = link as? URL {
                url = direct
            } else if let raw = link as? String {
                url = URL(string: raw)
            } else {
                url = nil
            }
            guard let url else { return true }
            let scheme = url.scheme?.lowercased()
            if scheme == "onereader-link" {
                parent.onOpenLink?(url)
                return true
            }
            if scheme == "https" || scheme == "http" {
                NSWorkspace.shared.open(url)
                return true
            }
            return true
        }

        deinit {
            positionPublishTask?.cancel()
            NotificationCenter.default.removeObserver(self)
        }

        func observe(_ textView: ReaderTextView, scrollView: ReaderTextScrollView) {
            observedTextView = textView
            scrollView.contentWidthDidChange = { [weak self, weak textView] width in
                guard let self, let textView else { return }
                parent.resizeMarkdownImages(in: textView, availableWidth: width)
            }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(selectionDidChange(_:)),
                name: NSTextView.didChangeSelectionNotification,
                object: textView,
            )
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(visibleBoundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: scrollView.contentView
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(liveScrollDidEnd(_:)),
                name: NSScrollView.didEndLiveScrollNotification,
                object: scrollView
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(positionCaptureRequested(_:)),
                name: ReadingPositionCaptureSignal.requested,
                object: nil
            )
        }

        func stopObserving() {
            positionPublishTask?.cancel()
            positionPublishTask = nil
            (observedTextView?.enclosingScrollView as? ReaderTextScrollView)?
                .contentWidthDidChange = nil
            observedTextView = nil
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func selectionDidChange(_ notification: Notification) {
            guard let textView = notification.object as? ReaderTextView,
                  !textView.isApplyingAnchor else { return }
            publishSelection(from: textView)
        }

        @objc private func visibleBoundsDidChange(_ notification: Notification) {
            guard let textView = observedTextView,
                  !textView.isApplyingAnchor else { return }
            schedulePositionPublish(from: textView)
        }

        @objc private func liveScrollDidEnd(_ notification: Notification) {
            guard let textView = observedTextView,
                  !textView.isApplyingAnchor else { return }
            publishPositionImmediately(from: textView)
        }

        @objc private func positionCaptureRequested(_ notification: Notification) {
            guard let textView = observedTextView,
                  !textView.isApplyingAnchor else { return }
            if let request = notification.object as? ReadingPositionCaptureRequest {
                let targetID = parent.captureTargetID
                guard request.claim(targetID: targetID, locator: parent.locator) else {
                    return
                }
                publishPositionImmediately(from: textView)
                request.finish(with: nil, targetID: targetID)
                return
            }
            publishPositionImmediately(from: textView)
        }

        private func schedulePositionPublish(from textView: ReaderTextView) {
            lastPositionChange = .now
            guard positionPublishTask == nil else { return }
            positionPublishTask = Task { @MainActor [weak self, weak textView] in
                while let self, !Task.isCancelled {
                    let elapsed = Date.now.timeIntervalSince(lastPositionChange)
                    if elapsed < 0.15 {
                        let remaining = max(1, Int(ceil((0.15 - elapsed) * 1_000)))
                        do {
                            try await Task.sleep(for: .milliseconds(remaining))
                        } catch {
                            return
                        }
                        continue
                    }
                    guard let textView, !textView.isApplyingAnchor else {
                        positionPublishTask = nil
                        return
                    }
                    positionPublishTask = nil
                    publishPosition(from: textView)
                    return
                }
            }
        }

        func publishPositionImmediately(from textView: ReaderTextView) {
            positionPublishTask?.cancel()
            positionPublishTask = nil
            guard !textView.isApplyingAnchor else { return }
            publishPosition(from: textView)
        }

        private func publishSelection(from textView: NSTextView) {
            let range = textView.selectedRange()
            let value = textView.string as NSString
            guard range.length > 0, NSMaxRange(range) <= value.length else {
                parent.onSelectionChange(nil)
                return
            }
            let selected = value.substring(with: range)
            var payload = parent.locator.payload
            for key in [
                "startUTF16", "endUTF16", "startLine", "endLine",
                "renderedStartUTF16", "positionKind", "textViewportOffsetY", "textViewportX",
            ] {
                payload[key] = nil
            }
            let sourceValue = parent.content as NSString
            let sourceRange: NSRange
            if parent.kind == .markdown {
                guard let storage = textView.textStorage,
                      let mapped = MarkdownSourceMap.sourceRange(
                          forRenderedRange: range,
                          in: storage
                      ) else {
                    parent.onSelectionChange(nil)
                    return
                }
                sourceRange = mapped
                payload["renderedStartUTF16"] = String(range.location)
            } else {
                sourceRange = range
            }
            let locatorQuote: TextQuote
            let locatorFingerprint: String
            if sourceRange.location != NSNotFound,
               NSMaxRange(sourceRange) <= sourceValue.length {
                let sourcePrefix = sourceValue.substring(to: sourceRange.location)
                let sourceExact = sourceValue.substring(with: sourceRange)
                let startLine = sourcePrefix.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                let lineCount = sourceExact.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
                payload["startUTF16"] = String(sourceRange.location)
                payload["endUTF16"] = String(NSMaxRange(sourceRange))
                payload["startLine"] = String(startLine)
                payload["endLine"] = String(startLine + lineCount)
                let sourcePrefixRange = NSRange(
                    location: max(0, sourceRange.location - 48),
                    length: min(48, sourceRange.location)
                )
                let sourceRemaining = sourceValue.length - NSMaxRange(sourceRange)
                let sourceSuffixRange = NSRange(
                    location: NSMaxRange(sourceRange),
                    length: min(48, sourceRemaining)
                )
                let prefix = quoteContext(in: sourceValue, range: sourcePrefixRange)
                let suffix = quoteContext(in: sourceValue, range: sourceSuffixRange)
                locatorQuote = TextQuote(
                    prefix: prefix.isEmpty ? nil : prefix,
                    exact: sourceExact,
                    suffix: suffix.isEmpty ? nil : suffix
                )
                locatorFingerprint = AdapterUtilities.sha256(sourceExact)
            } else {
                parent.onSelectionChange(nil)
                return
            }
            let locator = Locator(
                sourceID: parent.locator.sourceID,
                snapshotID: parent.locator.snapshotID,
                adapterID: parent.locator.adapterID,
                payload: payload,
                structuralPath: parent.locator.structuralPath,
                textQuote: locatorQuote,
                fingerprint: locatorFingerprint
            )
            parent.onSelectionChange(ReaderSelection(text: selected, locator: locator))
        }

        private func publishPosition(from textView: ReaderTextView) {
            let value = textView.string as NSString
            guard value.length > 0 else { return }
            let visible = textView.visibleRect
            let point = NSPoint(
                x: textView.textContainerOrigin.x + 2,
                y: max(textView.textContainerOrigin.y, visible.minY + 2)
            )
            let start = min(max(0, textView.characterIndexForInsertion(at: point)), value.length)
            let exactLength = min(96, value.length - start)
            let rawRange = NSRange(location: start, length: exactLength)
            let exactRange = value.rangeOfComposedCharacterSequences(for: rawRange)
            let exact = value.substring(with: exactRange)
            guard !exact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let prefixLength = min(48, exactRange.location)
            let suffixStart = NSMaxRange(exactRange)
            let suffixLength = min(48, value.length - suffixStart)
            let prefix = quoteContext(
                in: value,
                range: NSRange(location: exactRange.location - prefixLength, length: prefixLength)
            )
            let suffix = quoteContext(
                in: value,
                range: NSRange(location: suffixStart, length: suffixLength)
            )
            var payload = parent.locator.payload
            let locatorQuote: TextQuote
            let locatorFingerprint: String
            if parent.kind == .markdown {
                guard let storage = textView.textStorage,
                      let anchor = MarkdownSourceMap.positionAnchor(
                          forRenderedRange: exactRange,
                          in: storage
                      ) else { return }
                let sourceRange = anchor.sourceRange
                let source = parent.content as NSString
                guard NSMaxRange(sourceRange) <= source.length else { return }
                let sourceExact = source.substring(with: sourceRange)
                let sourcePrefixLength = min(48, sourceRange.location)
                let sourceSuffixStart = NSMaxRange(sourceRange)
                let sourceSuffixLength = min(48, source.length - sourceSuffixStart)
                let sourcePrefix = quoteContext(
                    in: source,
                    range: NSRange(
                        location: sourceRange.location - sourcePrefixLength,
                        length: sourcePrefixLength
                    )
                )
                let sourceSuffix = quoteContext(
                    in: source,
                    range: NSRange(location: sourceSuffixStart, length: sourceSuffixLength)
                )
                payload["renderedStartUTF16"] = String(anchor.renderedLocation)
                payload["startUTF16"] = String(sourceRange.location)
                payload["endUTF16"] = String(NSMaxRange(sourceRange))
                let textBefore = source.substring(to: sourceRange.location)
                let startLine = textBefore.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                let endLine = sourceExact.reduce(startLine) {
                    $1 == "\n" ? $0 + 1 : $0
                }
                payload["startLine"] = String(startLine)
                payload["endLine"] = String(endLine)
                locatorQuote = TextQuote(
                    prefix: sourcePrefix.isEmpty ? nil : sourcePrefix,
                    exact: sourceExact,
                    suffix: sourceSuffix.isEmpty ? nil : sourceSuffix
                )
                locatorFingerprint = AdapterUtilities.sha256(sourceExact)
            } else {
                payload["startUTF16"] = String(exactRange.location)
                payload["endUTF16"] = String(NSMaxRange(exactRange))
                let textBefore = value.substring(to: exactRange.location)
                let startLine = textBefore.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
                payload["startLine"] = String(startLine)
                locatorQuote = TextQuote(
                    prefix: prefix.isEmpty ? nil : prefix,
                    exact: exact,
                    suffix: suffix.isEmpty ? nil : suffix
                )
                locatorFingerprint = AdapterUtilities.sha256(exact)
            }
            let renderedLocation = Int(payload["renderedStartUTF16"] ?? "") ?? exactRange.location
            if let manager = textView.layoutManager, renderedLocation < value.length {
                let glyph = manager.glyphIndexForCharacter(at: renderedLocation)
                let lineRect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                payload["positionKind"] = "textViewport"
                payload["textViewportOffsetY"] = String(Double(visible.minY - lineRect.minY - textView.textContainerOrigin.y))
                payload["textViewportX"] = String(Double(visible.minX))
            }
            let locator = Locator(
                sourceID: parent.locator.sourceID,
                snapshotID: parent.locator.snapshotID,
                adapterID: parent.locator.adapterID,
                payload: payload,
                structuralPath: parent.locator.relativePath
                    ?? parent.locator.structuralPath,
                textQuote: locatorQuote,
                fingerprint: locatorFingerprint
            )
            let signature = AdapterUtilities.sha256(
                "\(locator.payload)|\(exact)|\(prefix)|\(suffix)"
            )
            guard signature != lastPositionSignature else { return }
            lastPositionSignature = signature
            let sourceLength = max(1, (parent.content as NSString).length)
            let sourceOffset = Int(payload["startUTF16"] ?? "") ?? 0
            let fraction = Double(sourceOffset) / Double(sourceLength)
            let line = Int(payload["startLine"] ?? "") ?? 1
            parent.onPositionChange(
                ReadingPositionUpdate(
                    locator: locator,
                    progressFraction: fraction,
                    granularity: .text,
                    displayLabel: ReadingPositionUpdate.label(
                        for: locator,
                        detail: "第 \(line) 行 · \(Int(fraction * 100))%"
                    )
                )
            )
        }

        private func quoteContext(in value: NSString, range: NSRange) -> String {
            guard range.length > 0 else { return "" }
            let composed = value.rangeOfComposedCharacterSequences(for: range)
            return value.substring(with: composed)
        }
    }
}

private final class ReaderTextView: NSTextView {
    var renderSignature: String?
    var anchorSignature: String?
    var baseRenderedString: NSAttributedString?
    var highlightsSignature: String?
    var appliedHighlightRanges: [NSRange] = []
    var appliedClearSelectionToken: UUID?
    var onHighlightTap: ((String) -> Void)?
    var isApplyingAnchor = false
    var pendingAnchor: ((ReaderTextView) -> Void)?
    private var anchorScheduled = false

    override func layout() {
        super.layout()
        schedulePendingAnchor()
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        guard selectedRange().length == 0,
              let layoutManager,
              let textContainer,
              let storage = textStorage,
              storage.length > 0 else { return }
        var point = convert(event.locationInWindow, from: nil)
        point.x -= textContainerOrigin.x
        point.y -= textContainerOrigin.y
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: point,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: textContainer
        )
        guard glyphRect.contains(point) else { return }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard charIndex < storage.length,
              let id = storage.attribute(.oneReaderHighlightAnnotationID, at: charIndex, effectiveRange: nil) as? String,
              !id.isEmpty else { return }
        onHighlightTap?(id)
    }

    func schedulePendingAnchor() {
        guard pendingAnchor != nil, !anchorScheduled,
              let size = enclosingScrollView?.contentSize, size.width > 0, size.height > 0 else { return }
        anchorScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            anchorScheduled = false
            guard let apply = pendingAnchor else { return }
            pendingAnchor = nil
            layoutSubtreeIfNeeded()
            apply(self)
        }
    }
}

private final class ReaderTextScrollView: NSScrollView {
    var contentWidthDidChange: ((CGFloat) -> Void)?
    private var lastReportedContentWidth: CGFloat = 0
    private var pendingContentWidth: CGFloat?
    private var isWidthReportScheduled = false

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func layout() {
        super.layout()
        let width = contentSize.width
        guard width > 0,
              abs(width - lastReportedContentWidth) >= 1 else { return }
        lastReportedContentWidth = width
        pendingContentWidth = width
        guard !isWidthReportScheduled else { return }
        isWidthReportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isWidthReportScheduled = false
            guard let width = pendingContentWidth else { return }
            pendingContentWidth = nil
            contentWidthDidChange?(width)
        }
    }
}

private struct ManagedPDFPresentation: NSViewRepresentable {
    let url: URL
    let documentLocator: Locator
    let captureTargetID: UUID
    let pageIndex: Int
    let scale: Double
    let onSelectionChange: (ReaderSelection?) -> Void
    let onPositionChange: (ReadingPositionUpdate) -> Void
    var zoomRequest: PDFZoomRequest? = nil
    var onZoomChange: ((Double) -> Void)? = nil
    var ocrRevision: OCRRevision? = nil
    var ocrTextSelectionEnabled = false
    var highlights: [Annotation] = []
    var clearSelectionToken = UUID()
    var onHighlightTap: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> ReadingPDFView {
        let view = ReadingPDFView()
        view.autoScales = false
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.onHighlightTap = onHighlightTap
        view.onViewportLayout = { [weak coordinator = context.coordinator] view in
            coordinator?.updateZoom(in: view)
        }
        context.coordinator.appliedClearSelectionToken = clearSelectionToken
        context.coordinator.observe(view)
        return view
    }

    func updateNSView(_ view: ReadingPDFView, context: Context) {
        context.coordinator.parent = self
        view.onHighlightTap = onHighlightTap
        if context.coordinator.appliedClearSelectionToken != clearSelectionToken {
            context.coordinator.appliedClearSelectionToken = clearSelectionToken
            view.clearSelection()
        }
        context.coordinator.ocrOverlay.install(in: view, revision: ocrRevision,
            selectable: ocrTextSelectionEnabled, locator: documentLocator, onSelection: onSelectionChange)
        if context.coordinator.loadedURL != url {
            view.document = PDFDocument(url: url)
            context.coordinator.loadedURL = url
            context.coordinator.appliedAnchorSignature = nil
            context.coordinator.appliedHighlightsSignature = nil
            context.coordinator.zoomController.reset()
        }
        let highlightsSignature = InlineHighlightSupport.highlightsSignature(
            for: highlights,
            documentLocator: documentLocator
        )
        if context.coordinator.appliedHighlightsSignature != highlightsSignature,
           let document = view.document {
            context.coordinator.appliedHighlightsSignature = highlightsSignature
            InlineHighlightSupport.applyPDFHighlights(
                highlights,
                to: document,
                documentLocator: documentLocator
            )
        }
        context.coordinator.updateZoom(in: view)
        context.coordinator.positionObserver.refreshScrollObservation()
        let anchorSignature = [
            documentLocator.stableID,
            documentLocator.textQuote?.exact ?? "",
            documentLocator.payload["rect"] ?? "",
        ].joined(separator: ":")
        if context.coordinator.appliedAnchorSignature != anchorSignature,
           let page = view.document?.page(at: pageIndex) {
            context.coordinator.isApplyingAnchor = true
            context.coordinator.appliedAnchorSignature = anchorSignature
            view.pendingAnchor = { [weak coordinator = context.coordinator] view in
                guard let coordinator, coordinator.appliedAnchorSignature == anchorSignature else { return }
                var restoredViewport = false
                if PDFViewportAnchor.restore(in: view, page: page, locator: documentLocator) {
                    restoredViewport = true
                } else if let anchor = PDFPageRectAnchor.parse(documentLocator.payload["rect"]),
                   let rect = anchor.clipped(to: page.bounds(for: .mediaBox)) {
                    if let selection = page.selection(for: rect) {
                        if let exact = documentLocator.textQuote?.exact {
                            if selection.string?.contains(exact) == true {
                                view.setCurrentSelection(selection, animate: false)
                            }
                        } else {
                            view.setCurrentSelection(selection, animate: false)
                        }
                    }
                    view.go(to: rect, on: page)
                } else if let exact = documentLocator.textQuote?.exact,
                   let pageText = page.string,
                   let range = pageText.range(of: exact),
                   let selection = page.selection(
                       for: NSRange(range, in: pageText)
                   ) {
                    view.setCurrentSelection(selection, animate: false)
                    view.go(to: selection)
                } else {
                    view.go(to: page)
                }
                if !restoredViewport {
                    coordinator.zoomController.refitAfterNavigation(to: page, in: view)
                }
                coordinator.updateZoom(in: view)
                DispatchQueue.main.async {
                    guard coordinator.appliedAnchorSignature == anchorSignature else { return }
                    coordinator.isApplyingAnchor = false
                    coordinator.positionObserver.refreshScrollObservation()
                    coordinator.positionObserver.captureImmediately()
                }
            }
            view.schedulePendingAnchor()
        }
    }

    static func dismantleNSView(_ view: ReadingPDFView, coordinator: Coordinator) {
        view.pendingAnchor = nil
        view.onViewportLayout = nil
        coordinator.stopZoomPublication()
        coordinator.positionObserver.captureImmediately()
        coordinator.positionObserver.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ManagedPDFPresentation
        let ocrOverlay = OCRPDFOverlayProvider()
        var loadedURL: URL?
        var appliedAnchorSignature: String?
        var appliedHighlightsSignature: String?
        var appliedClearSelectionToken: UUID?
        var isApplyingAnchor = false
        let zoomController = PDFZoomController()
        private var zoomPublishTask: Task<Void, Never>?
        private var publishedZoom: Double?
        lazy var positionObserver = PDFReadingPositionObserver(
            base: { [weak self] in self?.parent.documentLocator },
            targetID: { [weak self] in self?.parent.captureTargetID },
            isApplyingAnchor: { [weak self] in self?.isApplyingAnchor ?? true },
            publish: { [weak self] in self?.parent.onPositionChange($0) }
        )

        init(parent: ManagedPDFPresentation) {
            self.parent = parent
        }

        deinit {
            zoomPublishTask?.cancel()
            NotificationCenter.default.removeObserver(self)
        }

        func updateZoom(in view: PDFView) {
            zoomController.update(view, defaultScale: parent.scale, request: parent.zoomRequest, pageIndex: parent.pageIndex)
            publishZoom(from: view)
        }

        func stopZoomPublication() {
            zoomPublishTask?.cancel()
            zoomPublishTask = nil
        }

        private func publishZoom(from view: PDFView) {
            guard let relative = zoomController.relativeScale(in: view),
                  publishedZoom.map({ abs($0 - relative) > 0.001 }) ?? true else { return }
            publishedZoom = relative
            zoomPublishTask?.cancel()
            zoomPublishTask = Task { @MainActor [weak self, weak view] in
                await Task.yield()
                guard !Task.isCancelled, let self, let view,
                      let current = zoomController.relativeScale(in: view) else { return }
                parent.onZoomChange?(current)
            }
        }

        @objc private func scaleDidChange(_ notification: Notification) {
            guard !zoomController.isUpdating, let view = notification.object as? PDFView else { return }
            publishZoom(from: view)
        }

        func observe(_ view: PDFView) {
            positionObserver.observe(view)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scaleDidChange(_:)),
                name: .PDFViewScaleChanged,
                object: view
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(selectionDidChange(_:)),
                name: .PDFViewSelectionChanged,
                object: view,
            )
        }

        @objc private func selectionDidChange(_ notification: Notification) {
            guard let view = notification.object as? PDFView else { return }
            publishSelection(from: view)
        }

        private func publishSelection(from view: PDFView) {
            guard let selection = view.currentSelection,
                  let selected = selection.string,
                  !selected.isEmpty,
                  let page = selection.pages.first,
                  let document = view.document else {
                parent.onSelectionChange(nil)
                return
            }
            let pageIndex = document.index(for: page)
            let rect = selection.bounds(for: page)
            parent.onSelectionChange(NativePDFSelectionAnchor.selection(base: parent.documentLocator,
                pageIndex: pageIndex, rectangle: rect, text: selected))
        }
    }
}

private struct ManagedQuickLookPresentation: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        if let view = QLPreviewView(frame: .zero, style: .normal) {
            view.autostarts = true
            return view
        }
        if let view = QLPreviewView(frame: .zero, style: .compact) {
            view.autostarts = true
            return view
        }
        return NSView(frame: .zero)
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? QLPreviewView)?.previewItem = url as NSURL
    }
}

struct ControlledWebPresentation: NSViewRepresentable {
    let document: PresentationDocument
    let captureTargetID: UUID
    let preferences: ReaderPreferences
    let colorScheme: ColorScheme
    let onSelectionChange: (ReaderSelection?) -> Void
    let onPositionChange: (ReadingPositionUpdate) -> Void
    var highlights: [Annotation] = []
    var clearSelectionToken = UUID()
    var onHighlightTap: ((String) -> Void)? = nil
    var onOpenLink: ((URL) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.add(
            context.coordinator,
            name: Coordinator.selectionHandlerName
        )
        configuration.userContentController.add(
            context.coordinator,
            name: Coordinator.positionHandlerName
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Coordinator.initialAnchorSuppressionScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Coordinator.selectionBridge,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Coordinator.positionBridge,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        let schemeHandler = ReadOnlyContentSchemeHandler(rootURL: document.baseURL)
        context.coordinator.schemeHandler = schemeHandler
        configuration.setURLSchemeHandler(
            schemeHandler,
            forURLScheme: "onereader-content"
        )
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = .clear
        context.coordinator.appliedClearSelectionToken = clearSelectionToken
        context.coordinator.observeCaptureRequests(for: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.appliedClearSelectionToken != clearSelectionToken {
            context.coordinator.appliedClearSelectionToken = clearSelectionToken
            view.evaluateJavaScript("window.getSelection()?.removeAllRanges();")
        }
        context.coordinator.schemeHandler?.updateRootURL(document.baseURL)
        let renderID = [
            document.id,
            String(preferences.fontSize),
            String(Int(preferences.lineWidth.rounded())),
            String(preferences.lineSpacing),
            preferences.theme.rawValue,
            preferences.fontFamily.rawValue,
            colorScheme == .dark ? "dark" : "light",
            document.baseURL?.standardizedFileURL.path ?? "",
        ].joined(separator: ":")
        let anchorID = Self.anchorSignature(document.locator)
        guard context.coordinator.loadedDocumentID != renderID else {
            context.coordinator.applyHighlights(in: view)
            context.coordinator.applyAnchor(anchorID, in: view)
            return
        }
        context.coordinator.loadedDocumentID = renderID
        context.coordinator.pendingAnchorID = anchorID
        context.coordinator.appliedAnchorID = nil
        context.coordinator.appliedHighlightsSignature = nil
        context.coordinator.resetCapturedPosition()
        let baseURL = URL(string: "onereader-content://\(document.locator.snapshotID)/")
        view.loadHTMLString(styledHTML, baseURL: baseURL)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stopObservingCaptureRequests()
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.selectionHandlerName
        )
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.positionHandlerName
        )
    }

    private var styledHTML: String {
        let isDark = colorScheme == .dark
        let isSepia = !isDark && preferences.theme == .sepia
        let foreground = isDark ? "#E8E6E1" : (isSepia ? "#2F271E" : "#22211E")
        let secondary = isDark ? "#AAA7A0" : (isSepia ? "#6B5E4E" : "#66625B")
        let border = isDark ? "#3A3B3C" : (isSepia ? "#D5C7A9" : "#D8D2C7")
        let muted = isDark ? "#202224" : (isSepia ? "#EAE0C8" : "#F1EEE6")
        let background = isDark ? "#161719" : (isSepia ? "#F4EDDC" : "#FBFAF6")
        let fontStack = preferences.fontFamily.cssFontStack
        let style = """
            <style id="onereader-reader-theme">
            :root { color-scheme: \(isDark ? "dark" : "light"); }
            * { box-sizing: border-box; }
            body { color: \(foreground); background: \(background); font: \(preferences.fontSize)px/\(1.52 + preferences.lineSpacing / 32) \(fontStack); max-width: \(min(preferences.lineWidth, ReaderTheme.proseMaxWidth))px; margin: 0 auto; padding: 42px 40px 96px; overflow-wrap: anywhere; }
            h1, h2, h3 { line-height: 1.22; letter-spacing: -0.015em; margin: 1.55em 0 .55em; }
            h1:first-child, h2:first-child { margin-top: 0; }
            p, ul, ol { margin: 0 0 1em; }
            img, svg, video { display: block; max-width: 100%; height: auto; margin: 1.5em auto; border-radius: 8px; }
            pre { overflow-x: auto; padding: 16px; border: 1px solid \(border); border-radius: 8px; background: \(muted); }
            pre, code { font-family: ui-monospace, SFMono-Regular, monospace; }
            code { font-size: .9em; }
            blockquote { color: \(secondary); margin: 1.35em 0; padding: .1em 0 .1em 1.1em; border-left: 3px solid #0F766E; }
            table { width: 100%; border-collapse: collapse; margin: 1.4em 0; font-size: .92em; }
            th, td { padding: .65em .75em; border-bottom: 1px solid \(border); text-align: left; }
            th { background: \(muted); font-weight: 600; }
            hr { border: 0; border-top: 1px solid \(border); margin: 2em 0; }
            a { color: #0F766E; text-underline-offset: .16em; }
            ::selection { background: rgba(177, 125, 56, .30); }
            </style>
            """
        let html = document.content ?? ""
        if let range = html.range(of: "</head>", options: .caseInsensitive) {
            return html.replacingCharacters(in: range, with: style + "</head>")
        }
        return style + html
    }

    private static func anchorSignature(_ locator: Locator) -> String {
        AdapterUtilities.sha256([
            locator.stableID,
            locator.structuralPath ?? "",
            locator.payload["fragment"] ?? "",
            locator.textQuote?.prefix ?? "",
            locator.textQuote?.exact ?? "",
            locator.textQuote?.suffix ?? "",
            locator.fingerprint ?? "",
        ].joined(separator: ":"))
    }

    static func anchorScript(for locator: Locator) -> String {
        let selector = locator.payload["domPath"].flatMap { $0.isEmpty ? nil : $0 }
            ?? locator.structuralPath.flatMap { $0.hasPrefix("body") ? $0 : nil }
        let fragment = locator.payload["fragment"].flatMap { $0.isEmpty ? nil : $0 }
        let quote = locator.textQuote?.exact
        let quotePrefix = locator.textQuote?.prefix
        let quoteSuffix = locator.textQuote?.suffix
        let scrollFraction = locator.payload["scrollFraction"]
        return """
            (() => {
              const selector = \(javaScriptLiteral(selector));
              const fragment = \(javaScriptLiteral(fragment));
              const quote = \(javaScriptLiteral(quote));
              const quotePrefix = \(javaScriptLiteral(quotePrefix));
              const quoteSuffix = \(javaScriptLiteral(quoteSuffix));
              const rawFraction = \(javaScriptLiteral(scrollFraction));
              const fraction = rawFraction === null ? null : Number(rawFraction);
              const selection = window.getSelection();
              const wasInitialPending = window.__oneReaderInitialAnchorPending === true;
              const nextDepth = (typeof window.__oneReaderAnchorDepth === 'number' ? window.__oneReaderAnchorDepth : 0) + 1;
              window.__oneReaderAnchorDepth = nextDepth;
              window.__oneReaderApplyingAnchor = true;
              try {
                function restoreFraction() {
                  if (!Number.isFinite(fraction)) return false;
                  const root = document.scrollingElement || document.documentElement;
                  const maximum = Math.max(0, root.scrollHeight - window.innerHeight);
                  if (selection) selection.removeAllRanges();
                  window.scrollTo({ top: Math.min(1, Math.max(0, fraction)) * maximum, behavior: 'auto' });
                  return true;
                }
                if (!selector && !fragment && !quote) {
                  if (restoreFraction()) return true;
                  if (selection) selection.removeAllRanges();
                  window.scrollTo({ top: 0, behavior: 'auto' });
                  return true;
                }
                let target = null;
                if (selector) {
                  try { target = document.querySelector(selector); } catch (_) {}
                }
                if (!target && fragment) {
                  target = document.getElementById(fragment) || (document.getElementsByName(fragment)[0] || null);
                }
                function findTextMatch(root, needle, prefix, suffix) {
                  if (!root || !needle) return null;
                  const inlineTags = new Set(['A','ABBR','B','BDI','BDO','CITE','CODE','DATA','DEL','DFN','EM','FONT','I','INS','KBD','MARK','Q','RP','RT','RUBY','S','SAMP','SMALL','SPAN','STRONG','SUB','SUP','TIME','U','VAR','WBR']);
                  function closestBlock(el) {
                    let cur = el;
                    while (cur && cur !== document.body && inlineTags.has(cur.tagName)) cur = cur.parentElement;
                    return cur || document.body;
                  }
                  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
                  const normChars = [];
                  const charMap = [];
                  let prevBlock = null;
                  let prevWasSpace = true;
                  let node;
                  while ((node = walker.nextNode())) {
                    if (node.nodeType === Node.ELEMENT_NODE) {
                      if (node.tagName === 'BR' && !prevWasSpace) {
                        normChars.push(' ');
                        charMap.push(null);
                        prevWasSpace = true;
                      }
                      continue;
                    }
                    const value = node.nodeValue || '';
                    if (!value) continue;
                    const block = closestBlock(node.parentElement);
                    if (prevBlock && block !== prevBlock && !prevWasSpace && !/^\\s/.test(value)) {
                      normChars.push(' ');
                      charMap.push(null);
                      prevWasSpace = true;
                    }
                    prevBlock = block;
                    for (let i = 0; i < value.length; i++) {
                      const ch = value[i];
                      if (/\\s/.test(ch)) {
                        if (!prevWasSpace) {
                          normChars.push(' ');
                          charMap.push({ node, offset: i });
                          prevWasSpace = true;
                        }
                      } else {
                        normChars.push(ch);
                        charMap.push({ node, offset: i });
                        prevWasSpace = false;
                      }
                    }
                  }
                  const normalizedText = normChars.join('');
                  const norm = (s) => (s || '').replace(/\\s+/g, ' ');
                  const normNeedle = norm(needle).trim();
                  if (!normalizedText || !normNeedle) return null;
                  const normPrefix = prefix ? norm(prefix).trimStart() : '';
                  const normSuffix = suffix ? norm(suffix).trimEnd() : '';
                  let fallbackPos = -1;
                  let chosenPos = -1;
                  let searchFrom = 0;
                  while (searchFrom <= normalizedText.length - normNeedle.length) {
                    const pos = normalizedText.indexOf(normNeedle, searchFrom);
                    if (pos < 0) break;
                    if (fallbackPos < 0) fallbackPos = pos;
                    const before = normalizedText.slice(Math.max(0, pos - 64), pos);
                    const after = normalizedText.slice(pos + normNeedle.length, pos + normNeedle.length + 64);
                    const prefixOK = !normPrefix || before.endsWith(normPrefix);
                    const suffixOK = !normSuffix || after.startsWith(normSuffix);
                    if (prefixOK && suffixOK) {
                      chosenPos = pos;
                      break;
                    }
                    searchFrom = pos + 1;
                  }
                  const matchPos = chosenPos >= 0 ? chosenPos : fallbackPos;
                  if (matchPos < 0) return null;
                  let startIdx = matchPos;
                  let endIdx = matchPos + normNeedle.length - 1;
                  while (startIdx <= endIdx && !charMap[startIdx]) startIdx++;
                  while (endIdx >= startIdx && !charMap[endIdx]) endIdx--;
                  if (startIdx > endIdx) return null;
                  const startEntry = charMap[startIdx];
                  const endEntry = charMap[endIdx];
                  return {
                    startNode: startEntry.node,
                    startOffset: startEntry.offset,
                    endNode: endEntry.node,
                    endOffset: endEntry.offset + 1
                  };
                }
                let textMatch = findTextMatch(target || document.body, quote, quotePrefix, quoteSuffix);
                if (!textMatch && target) textMatch = findTextMatch(document.body, quote, quotePrefix, quoteSuffix);
                if (textMatch) target = textMatch.startNode.parentElement;
                if (!target) return restoreFraction();
                if (selection) selection.removeAllRanges();
                if (selection && textMatch) {
                  try {
                    const range = document.createRange();
                    range.setStart(textMatch.startNode, textMatch.startOffset);
                    range.setEnd(textMatch.endNode, textMatch.endOffset);
                    selection.addRange(range);
                  } catch (_) {}
                }
                if (Number.isFinite(fraction)) {
                  const root = document.scrollingElement || document.documentElement;
                  const maximum = Math.max(0, root.scrollHeight - window.innerHeight);
                  window.scrollTo({ top: Math.min(1, Math.max(0, fraction)) * maximum, behavior: 'auto' });
                } else {
                  target.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'auto' });
                }
                return true;
              } finally {
                requestAnimationFrame(() => {
                  const remaining = Math.max(0, (typeof window.__oneReaderAnchorDepth === 'number' ? window.__oneReaderAnchorDepth : 1) - 1);
                  window.__oneReaderAnchorDepth = remaining;
                  window.__oneReaderApplyingAnchor = remaining > 0;
                  if (wasInitialPending) {
                    window.__oneReaderInitialAnchorPending = false;
                    if (remaining === 0 && typeof window.__oneReaderPublishPosition === 'function' && window.innerWidth > 0 && window.innerHeight > 0) {
                      window.__oneReaderPublishPosition();
                    }
                  }
                });
              }
            })();
            """
    }

    private static func javaScriptLiteral(_ value: String?) -> String {
        guard let value,
              let data = try? JSONEncoder().encode(value),
              let literal = String(data: data, encoding: .utf8) else { return "null" }
        return literal
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let selectionHandlerName = "oneReaderSelection"
        static let positionHandlerName = "oneReaderPosition"
        static let initialAnchorSuppressionScript = "window.__oneReaderInitialAnchorPending = true;"
        // This host-owned bridge observes selection only. Source JavaScript stays disabled.
        static let selectionBridge = """
            (() => {
              function pathFor(node) {
                const parts = [];
                let element = node && (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement);
                while (element && element !== document.body) {
                  let index = 1;
                  let sibling = element.previousElementSibling;
                  while (sibling) { if (sibling.tagName === element.tagName) index++; sibling = sibling.previousElementSibling; }
                  parts.unshift(element.tagName.toLowerCase() + ':nth-of-type(' + index + ')');
                  element = element.parentElement;
                }
                return parts.length ? 'body > ' + parts.join(' > ') : 'body';
              }
              document.addEventListener('selectionchange', () => {
                if ((typeof window.__oneReaderAnchorDepth === 'number' && window.__oneReaderAnchorDepth > 0) || window.__oneReaderApplyingAnchor === true) return;
                const selection = window.getSelection();
                const text = selection ? selection.toString() : '';
                let path = '';
                let prefix = '';
                let suffix = '';
                if (selection && selection.rangeCount && text.trim().length > 0) {
                  const range = selection.getRangeAt(0);
                  path = pathFor(range.startContainer);
                  try {
                    if (document.body) {
                      const before = document.createRange();
                      before.selectNodeContents(document.body);
                      before.setEnd(range.startContainer, range.startOffset);
                      prefix = before.toString().slice(-32);
                      const after = document.createRange();
                      after.selectNodeContents(document.body);
                      after.setStart(range.endContainer, range.endOffset);
                      suffix = after.toString().slice(0, 32);
                    }
                  } catch (_) {}
                }
                window.webkit.messageHandlers.oneReaderSelection.postMessage({ text, path, prefix, suffix });
              }, { passive: true });
              document.addEventListener('click', (event) => {
                const selection = window.getSelection();
                if (selection && selection.toString().trim().length > 0) return;
                const target = event.target && event.target.closest ? event.target.closest('mark[data-onereader-highlight-id]') : null;
                if (!target) return;
                const rawIDs = (target.getAttribute('data-onereader-highlight-id') || '').trim();
                const firstID = rawIDs.split(/\\s+/)[0] || '';
                if (firstID) {
                  window.webkit.messageHandlers.oneReaderSelection.postMessage({ highlightID: firstID });
                }
              }, { passive: true });
            })();
            """
        static let positionBridge = """
            (() => {
              function pathFor(node) {
                const parts = [];
                let element = node && (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement);
                while (element && element !== document.body) {
                  let index = 1;
                  let sibling = element.previousElementSibling;
                  while (sibling) { if (sibling.tagName === element.tagName) index++; sibling = sibling.previousElementSibling; }
                  parts.unshift(element.tagName.toLowerCase() + ':nth-of-type(' + index + ')');
                  element = element.parentElement;
                }
                return parts.length ? 'body > ' + parts.join(' > ') : 'body';
              }
              function firstText(root) {
                if (!root) return '';
                const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
                let node;
                while ((node = walker.nextNode())) {
                  const value = (node.nodeValue || '').replace(/\\s+/g, ' ').trim();
                  if (value) return value.slice(0, 96);
                }
                return '';
              }
              function capturePosition() {
                const referenceY = Math.min(96, Math.max(1, window.innerHeight / 4));
                const element = document.elementFromPoint(Math.max(1, window.innerWidth / 2), referenceY) || document.body;
                let anchor = null;
                for (const heading of document.querySelectorAll('h1, h2, h3, h4, h5, h6')) {
                  if (heading.getBoundingClientRect().top <= referenceY) anchor = heading;
                  else break;
                }
                const root = document.scrollingElement || document.documentElement;
                const maximum = Math.max(0, root.scrollHeight - window.innerHeight);
                const fraction = maximum > 0 ? root.scrollTop / maximum : 1;
                return {
                  path: pathFor(element),
                  outlinePath: anchor ? pathFor(anchor) : '',
                  quote: firstText(element),
                  fraction
                };
              }
              window.__oneReaderCapturePosition = capturePosition;
              function isApplyingAnchor() {
                return (typeof window.__oneReaderAnchorDepth === 'number' && window.__oneReaderAnchorDepth > 0)
                  || window.__oneReaderApplyingAnchor === true;
              }
              function publish() {
                if (isApplyingAnchor() || window.__oneReaderInitialAnchorPending === true) return;
                window.webkit.messageHandlers.oneReaderPosition.postMessage(capturePosition());
              }
              window.__oneReaderPublishPosition = publish;
              let timer = 0;
              document.addEventListener('scroll', () => {
                if (isApplyingAnchor() || window.__oneReaderInitialAnchorPending === true) return;
                clearTimeout(timer);
                timer = setTimeout(publish, 180);
              }, { passive: true, capture: true });
              setTimeout(publish, 0);
            })();
            """

        var parent: ControlledWebPresentation
        var schemeHandler: ReadOnlyContentSchemeHandler?
        var loadedDocumentID: String?
        var pendingAnchorID: String?
        var appliedAnchorID: String?
        var appliedHighlightsSignature: String?
        var appliedClearSelectionToken: UUID?
        private weak var observedWebView: WKWebView?
        private var lastPath: String?
        private var lastOutlinePath: String?
        private var lastQuote: String?
        private var lastFraction: Double?

        init(parent: ControlledWebPresentation) {
            self.parent = parent
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @MainActor
        func observeCaptureRequests(for webView: WKWebView) {
            observedWebView = webView
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(positionCaptureRequested(_:)),
                name: ReadingPositionCaptureSignal.requested,
                object: nil
            )
        }

        @MainActor
        func stopObservingCaptureRequests() {
            observedWebView = nil
            NotificationCenter.default.removeObserver(
                self,
                name: ReadingPositionCaptureSignal.requested,
                object: nil
            )
        }

        func resetCapturedPosition() {
            lastPath = nil
            lastOutlinePath = nil
            lastQuote = nil
            lastFraction = nil
        }

        @objc @MainActor
        private func positionCaptureRequested(_ notification: Notification) {
            guard let observedWebView else { return }
            if let request = notification.object as? ReadingPositionCaptureRequest {
                let targetID = parent.captureTargetID
                guard request.claim(
                    targetID: targetID,
                    locator: parent.document.locator
                ) else { return }
                captureCurrentPosition(from: observedWebView) { update in
                    request.finish(with: update, targetID: targetID)
                }
                return
            }
            publishPositionImmediately(from: observedWebView)
        }

        @MainActor
        func publishPositionImmediately(from webView: WKWebView) {
            captureCurrentPosition(from: webView) { [weak self] update in
                self?.parent.onPositionChange(update)
            }
        }

        @MainActor
        private func captureCurrentPosition(
            from webView: WKWebView,
            completion: @escaping @MainActor (ReadingPositionUpdate) -> Void
        ) {
            let base = parent.document.locator
            let fallbackFraction = lastFraction
            guard !webView.isLoading else {
                completion(
                    WebReadingPositionCapture.fractionOnlyUpdate(
                        for: base,
                        fraction: fallbackFraction
                    )
                )
                return
            }
            Task { @MainActor [weak self, weak webView] in
                guard let webView else {
                    completion(
                        WebReadingPositionCapture.fractionOnlyUpdate(
                            for: base,
                            fraction: fallbackFraction
                        )
                    )
                    return
                }
                let result = try? await webView.evaluateJavaScript(
                    WebReadingPositionCapture.currentPositionJavaScript
                )
                guard let body = result as? [String: Any],
                      let number = body["fraction"] as? NSNumber,
                      number.doubleValue.isFinite else {
                    completion(
                        WebReadingPositionCapture.fractionOnlyUpdate(
                            for: base,
                            fraction: fallbackFraction
                        )
                    )
                    return
                }
                let path = (body["path"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let outlinePath = (body["outlinePath"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let quote = (body["quote"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let fraction = min(max(number.doubleValue, 0), 1)
                if let path, !path.isEmpty { self?.lastPath = path }
                if let outlinePath, !outlinePath.isEmpty {
                    self?.lastOutlinePath = outlinePath
                }
                if let quote, !quote.isEmpty { self?.lastQuote = quote }
                self?.lastFraction = fraction
                completion(
                    WebReadingPositionCapture.capturedUpdate(
                        for: base,
                        path: path,
                        outlinePath: outlinePath,
                        quote: quote,
                        fraction: fraction
                    )
                )
            }
        }

        @MainActor
        func applyHighlights(in webView: WKWebView) {
            guard !webView.isLoading else { return }
            let signature = InlineHighlightSupport.highlightsSignature(
                for: parent.highlights,
                documentLocator: parent.document.locator
            )
            guard appliedHighlightsSignature != signature else { return }
            appliedHighlightsSignature = signature
            webView.evaluateJavaScript(
                InlineHighlightSupport.webHighlightJavaScript(
                    for: parent.highlights,
                    documentLocator: parent.document.locator
                )
            )
        }

        @MainActor
        func applyAnchor(_ anchorID: String, in webView: WKWebView) {
            guard appliedAnchorID != anchorID else { return }
            pendingAnchorID = anchorID
            guard !webView.isLoading else { return }
            appliedAnchorID = anchorID
            let renderID = loadedDocumentID
            let script = ControlledWebPresentation.anchorScript(for: parent.document.locator)
            Task { @MainActor [weak self, weak webView] in
                guard let webView else { return }
                _ = try? await webView.evaluateJavaScript(script)
                guard let self,
                      self.loadedDocumentID == renderID,
                      self.pendingAnchorID == anchorID else { return }
                self.pendingAnchorID = nil
            }
        }

        @MainActor
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            applyHighlights(in: webView)
            let anchorID = pendingAnchorID
                ?? ControlledWebPresentation.anchorSignature(parent.document.locator)
            applyAnchor(anchorID, in: webView)
        }

        @MainActor
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .linkActivated {
                let scheme = url.scheme?.lowercased()
                if scheme == "https" || scheme == "http" {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
                if ControlledWebNavigationPolicy.isSameDocumentFragmentLink(
                    url,
                    currentURL: webView.url,
                    snapshotID: parent.document.locator.snapshotID
                ) {
                    decisionHandler(.allow)
                    return
                }
                if ControlledWebNavigationPolicy.internalSnapshotPath(
                    for: url,
                    snapshotID: parent.document.locator.snapshotID
                ) != nil {
                    parent.onOpenLink?(url)
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(.cancel)
                return
            }
            let allowed = navigationAction.navigationType == .other
                && (url.scheme == "about" || url.scheme == "onereader-content")
            decisionHandler(allowed ? .allow : .cancel)
        }

        @MainActor
        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let body = message.body as? [String: Any] else { return }
            if message.name == Self.positionHandlerName {
                guard pendingAnchorID == nil, appliedAnchorID != nil else { return }
                let path = body["path"] as? String
                let outlinePath = body["outlinePath"] as? String
                let quote = (body["quote"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let fraction = (body["fraction"] as? NSNumber)?.doubleValue
                if let path, !path.isEmpty { lastPath = path }
                if let outlinePath, !outlinePath.isEmpty {
                    lastOutlinePath = outlinePath
                }
                if let quote, !quote.isEmpty { lastQuote = quote }
                if let fraction, fraction.isFinite {
                    lastFraction = min(max(fraction, 0), 1)
                }
                parent.onPositionChange(
                    WebReadingPositionCapture.update(
                        for: parent.document.locator,
                        path: lastPath,
                        outlinePath: lastOutlinePath,
                        quote: lastQuote,
                        fraction: lastFraction
                    )
                )
                return
            }
            guard message.name == Self.selectionHandlerName else { return }
            if let highlightID = body["highlightID"] as? String, !highlightID.isEmpty {
                parent.onHighlightTap?(highlightID)
                return
            }
            guard let text = body["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                parent.onSelectionChange(nil)
                return
            }
            let path = body["path"] as? String
            let prefix = (body["prefix"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let suffix = (body["suffix"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            var payload = parent.document.locator.payload
            if let path, !path.isEmpty { payload["domPath"] = path }
            let locator = Locator(
                sourceID: parent.document.locator.sourceID,
                snapshotID: parent.document.locator.snapshotID,
                adapterID: parent.document.locator.adapterID,
                payload: payload,
                structuralPath: path ?? parent.document.locator.structuralPath,
                textQuote: TextQuote(prefix: prefix, exact: text, suffix: suffix),
                fingerprint: AdapterUtilities.sha256(text)
            )
            parent.onSelectionChange(ReaderSelection(text: text, locator: locator))
        }

    }
}

#endif

enum ControlledWebNavigationPolicy {
    static func isSameDocumentFragmentLink(
        _ url: URL,
        currentURL: URL?,
        snapshotID: String
    ) -> Bool {
        guard url.scheme?.lowercased() == "onereader-content",
              let expectedHost = URL(string: "onereader-content://\(snapshotID)/")?.host?.lowercased(),
              !expectedHost.isEmpty,
              url.host?.lowercased() == expectedHost,
              url.fragment != nil else {
            return false
        }
        if let currentURL,
           currentURL.scheme?.lowercased() == "onereader-content",
           currentURL.host?.lowercased() != expectedHost {
            return false
        }
        let targetPath = url.path.isEmpty ? "/" : url.path
        let activePath = (currentURL?.path.isEmpty ?? true) ? "/" : (currentURL?.path ?? "/")
        return targetPath == activePath && url.query == currentURL?.query
    }

    static func internalSnapshotPath(
        for url: URL,
        snapshotID: String
    ) -> (path: String, fragment: String?)? {
        guard url.scheme?.lowercased() == "onereader-content" else { return nil }
        if let host = url.host, !host.isEmpty {
            let expectedHost = URL(string: "onereader-content://\(snapshotID)/")?.host?.lowercased()
            guard host.lowercased() == expectedHost else { return nil }
        }
        let decodedPath = (url.path.removingPercentEncoding ?? url.path)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let components = decodedPath.split(separator: "/").map(String.init)
        guard !components.isEmpty,
              !components.contains("."),
              !components.contains("..") else { return nil }
        let fragment = url.fragment.flatMap { raw -> String? in
            let decoded = (raw.removingPercentEncoding ?? raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return decoded.isEmpty ? nil : decoded
        }
        return (components.joined(separator: "/"), fragment)
    }
}

enum ReadOnlyContentResourceError: Error, Equatable {
    case invalidPath
    case missingFile
    case symbolicLink
    case unsupportedMediaType
    case resourceTooLarge
    case cancelled
}

struct ReadOnlyContentResource: Equatable, Sendable {
    let fileURL: URL
    let mediaType: String
    let byteCount: Int64
}

struct ReadOnlyContentResourceLoader: Sendable {
    static let maximumResourceBytes: Int64 = 32 * 1_024 * 1_024
    static let defaultChunkBytes = 256 * 1_024

    let rootURL: URL
    let maximumResourceBytes: Int64

    init(
        rootURL: URL,
        maximumResourceBytes: Int64 = Self.maximumResourceBytes
    ) {
        self.rootURL = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        self.maximumResourceBytes = maximumResourceBytes
    }

    func resolve(requestURL: URL) throws -> ReadOnlyContentResource {
        let rawPath = requestURL.path.removingPercentEncoding ?? requestURL.path
        let components = rawPath.split(separator: "/").map(String.init)
        guard !components.isEmpty,
              !components.contains(".."),
              !components.contains(".") else {
            throw ReadOnlyContentResourceError.invalidPath
        }
        let requested = components.reduce(rootURL) { partial, component in
            partial.appendingPathComponent(component, isDirectory: false)
        }.standardizedFileURL
        guard requested.pathComponents.starts(with: rootURL.pathComponents) else {
            throw ReadOnlyContentResourceError.invalidPath
        }
        let resolved = requested.resolvingSymlinksInPath()
        guard resolved == requested else {
            throw ReadOnlyContentResourceError.symbolicLink
        }
        guard resolved.pathComponents.starts(with: rootURL.pathComponents),
              let values = try? resolved.resourceValues(
                  forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
              ),
              values.isRegularFile == true else {
            throw ReadOnlyContentResourceError.missingFile
        }
        guard values.isSymbolicLink != true else {
            throw ReadOnlyContentResourceError.symbolicLink
        }
        let byteCount = Int64(values.fileSize ?? 0)
        guard byteCount <= maximumResourceBytes else {
            throw ReadOnlyContentResourceError.resourceTooLarge
        }
        guard let mediaType = Self.allowedMediaType(for: resolved) else {
            throw ReadOnlyContentResourceError.unsupportedMediaType
        }
        return ReadOnlyContentResource(
            fileURL: resolved,
            mediaType: mediaType,
            byteCount: byteCount
        )
    }

    func stream(
        _ resource: ReadOnlyContentResource,
        chunkBytes: Int = Self.defaultChunkBytes,
        isCancelled: () -> Bool,
        receive: (Data) throws -> Void
    ) throws {
        guard chunkBytes > 0 else { throw ReadOnlyContentResourceError.invalidPath }
        let handle = try FileHandle(forReadingFrom: resource.fileURL)
        defer { try? handle.close() }
        var delivered: Int64 = 0
        while delivered < resource.byteCount {
            guard !isCancelled() else { throw ReadOnlyContentResourceError.cancelled }
            let remaining = resource.byteCount - delivered
            let count = min(chunkBytes, Int(remaining))
            guard let data = try handle.read(upToCount: count), !data.isEmpty else { break }
            delivered += Int64(data.count)
            guard delivered <= maximumResourceBytes else {
                throw ReadOnlyContentResourceError.resourceTooLarge
            }
            try receive(data)
        }
        guard !isCancelled() else { throw ReadOnlyContentResourceError.cancelled }
    }

    private static func allowedMediaType(for url: URL) -> String? {
        guard let type = UTType(filenameExtension: url.pathExtension),
              let mediaType = type.preferredMIMEType else { return nil }
        let exact: Set<String> = [
            "text/css", "text/html", "application/xhtml+xml",
            "image/png", "image/jpeg", "image/gif", "image/webp", "image/svg+xml",
            "image/avif", "image/bmp", "image/x-icon",
            "font/woff", "font/woff2", "font/ttf", "font/otf",
            "application/font-woff", "application/vnd.ms-fontobject",
            "audio/mpeg", "audio/mp4", "audio/ogg", "audio/wav",
            "video/mp4", "video/webm", "video/ogg",
        ]
        return exact.contains(mediaType) ? mediaType : nil
    }
}

final class ReadOnlySchemeTaskLifecycle: @unchecked Sendable {
    private enum State { case active, stopped, terminal }

    private let condition = NSCondition()
    private var state = State.active
    private var activeCallbacks = 0

    var isStopped: Bool {
        condition.withLock { state != .active }
    }

    @discardableResult
    func performIfActive(_ callback: () -> Void) -> Bool {
        condition.lock()
        guard state == .active else {
            condition.unlock()
            return false
        }
        activeCallbacks += 1
        condition.unlock()
        callback()
        condition.lock()
        activeCallbacks -= 1
        if activeCallbacks == 0 { condition.broadcast() }
        condition.unlock()
        return true
    }

    @discardableResult
    func finishIfActive(_ callback: () -> Void) -> Bool {
        condition.lock()
        guard state == .active else {
            condition.unlock()
            return false
        }
        state = .terminal
        activeCallbacks += 1
        condition.unlock()
        callback()
        condition.lock()
        activeCallbacks -= 1
        if activeCallbacks == 0 { condition.broadcast() }
        condition.unlock()
        return true
    }

    func stop() {
        condition.lock()
        if state == .active { state = .stopped }
        while activeCallbacks > 0 { condition.wait() }
        condition.unlock()
    }
}

final class ReadOnlyContentSchemeHandler: NSObject, WKURLSchemeHandler,
    @unchecked Sendable
{

    private final class SchemeTaskBox: @unchecked Sendable {
        let task: WKURLSchemeTask
        init(_ task: WKURLSchemeTask) { self.task = task }
    }

    private final class TokenStore: @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: [ObjectIdentifier: ReadOnlySchemeTaskLifecycle] = [:]

        func insert(_ token: ReadOnlySchemeTaskLifecycle, for key: ObjectIdentifier) {
            lock.withLock { tokens[key] = token }
        }

        func remove(for key: ObjectIdentifier) -> ReadOnlySchemeTaskLifecycle? {
            lock.withLock { tokens.removeValue(forKey: key) }
        }
    }

    private final class LoaderStore: @unchecked Sendable {
        private let lock = NSLock()
        private var loader: ReadOnlyContentResourceLoader?

        init(rootURL: URL?) {
            loader = rootURL.map { ReadOnlyContentResourceLoader(rootURL: $0) }
        }

        var current: ReadOnlyContentResourceLoader? {
            lock.withLock { loader }
        }

        func update(rootURL: URL?) {
            let normalized = rootURL?.standardizedFileURL.resolvingSymlinksInPath()
            lock.withLock {
                if loader?.rootURL == normalized { return }
                loader = normalized.map { ReadOnlyContentResourceLoader(rootURL: $0) }
            }
        }
    }

    private let loaderStore: LoaderStore
    private let queue = DispatchQueue(
        label: "com.onereader.read-only-content",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let tokenStore = TokenStore()

    init(rootURL: URL?) {
        loaderStore = LoaderStore(rootURL: rootURL)
    }

    func updateRootURL(_ rootURL: URL?) {
        loaderStore.update(rootURL: rootURL)
    }

    var currentRootURL: URL? {
        loaderStore.current?.rootURL
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let requestURL = urlSchemeTask.request.url else {
            Self.fail(urlSchemeTask, code: 400)
            return
        }
        guard let loader = loaderStore.current else {
            Self.fail(urlSchemeTask, code: 404)
            return
        }
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        let lifecycle = ReadOnlySchemeTaskLifecycle()
        tokenStore.insert(lifecycle, for: key)
        let taskBox = SchemeTaskBox(urlSchemeTask)
        queue.async { [loader, tokenStore] in
            defer { _ = tokenStore.remove(for: key) }
            do {
                let resource = try loader.resolve(requestURL: requestURL)
                let response = URLResponse(
                    url: requestURL,
                    mimeType: resource.mediaType,
                    expectedContentLength: Int(resource.byteCount),
                    textEncodingName: resource.mediaType.hasPrefix("text/") ? "utf-8" : nil
                )
                guard lifecycle.performIfActive({ taskBox.task.didReceive(response) }) else {
                    return
                }
                try loader.stream(
                    resource,
                    isCancelled: { lifecycle.isStopped },
                    receive: { data in
                        guard lifecycle.performIfActive({ taskBox.task.didReceive(data) }) else {
                            throw ReadOnlyContentResourceError.cancelled
                        }
                    }
                )
                _ = lifecycle.finishIfActive { taskBox.task.didFinish() }
            } catch ReadOnlyContentResourceError.cancelled {
                return
            } catch let error as ReadOnlyContentResourceError {
                _ = lifecycle.finishIfActive {
                    Self.fail(taskBox.task, code: Self.statusCode(for: error))
                }
            } catch {
                _ = lifecycle.finishIfActive { Self.fail(taskBox.task, code: 500) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        tokenStore.remove(for: key)?.stop()
    }

    nonisolated private static func statusCode(
        for error: ReadOnlyContentResourceError
    ) -> Int {
        switch error {
        case .invalidPath, .symbolicLink: 403
        case .missingFile: 404
        case .unsupportedMediaType: 415
        case .resourceTooLarge: 413
        case .cancelled: 499
        }
    }

    nonisolated private static func fail(_ task: WKURLSchemeTask, code: Int) {
        task.didFailWithError(
            NSError(domain: "OneReader.ReadOnlyContent", code: code)
        )
    }
}
