#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

enum TextPresentationSupport {
    static func anchorSignature(for locator: Locator) -> String {
        [
            locator.stableID,
            locator.textQuote?.prefix ?? "",
            locator.textQuote?.exact ?? "",
            locator.textQuote?.suffix ?? "",
            locator.fingerprint ?? "",
        ].joined(separator: ":")
    }

    static func range(of quote: TextQuote, in value: NSString) -> NSRange? {
        guard !quote.exact.isEmpty else { return nil }
        var searchRange = NSRange(location: 0, length: value.length)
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

    static func targetRange(
        for locator: Locator,
        kind: NativeTextPresentationKind,
        renderedValue: NSString,
        attributedText: NSAttributedString?
    ) -> NSRange {
        if kind == .markdown,
           let start = locator.payload["startUTF16"].flatMap(Int.init),
           let end = locator.payload["endUTF16"].flatMap(Int.init),
           let attributedText,
           let mapped = MarkdownSourceMap.renderedRange(
               forSourceRange: NSRange(location: start, length: max(0, end - start)),
               in: attributedText
           ) {
            return mapped
        }
        if let quote = locator.textQuote,
           let quoteRange = range(of: quote, in: renderedValue) {
            return quoteRange
        }
        if let rawStart = locator.payload[
            kind == .markdown ? "renderedStartUTF16" : "startUTF16"
        ],
           let start = Int(rawStart),
           start >= 0,
           start <= renderedValue.length {
            let end = kind == .markdown
                ? start
                : min(
                    max(start, Int(locator.payload["endUTF16"] ?? "") ?? start),
                    renderedValue.length
                )
            return NSRange(location: start, length: end - start)
        }
        return NSRange(location: 0, length: 0)
    }

    static func lineNumber(at utf16Offset: Int, in value: NSString) -> Int {
        let bounded = min(max(0, utf16Offset), value.length)
        return value.substring(to: bounded).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    static func quoteContext(in value: NSString, location: Int, length: Int) -> String {
        guard length > 0, location >= 0, location < value.length else { return "" }
        let boundedLength = min(length, value.length - location)
        guard boundedLength > 0 else { return "" }
        let composed = value.rangeOfComposedCharacterSequences(
            for: NSRange(location: location, length: boundedLength)
        )
        return value.substring(with: composed)
    }

    static func makeSelection(
        renderedRange: NSRange,
        renderedValue: NSString,
        baseLocator: Locator,
        kind: NativeTextPresentationKind,
        sourceContent: String,
        attributedText: NSAttributedString?
    ) -> ReaderSelection? {
        guard renderedRange.length > 0, NSMaxRange(renderedRange) <= renderedValue.length else {
            return nil
        }
        let selected = renderedValue.substring(with: renderedRange)
        var payload = baseLocator.payload
        for key in [
            "startUTF16", "endUTF16", "startLine", "endLine",
            "renderedStartUTF16", "positionKind", "textViewportOffsetY", "textViewportX",
        ] {
            payload[key] = nil
        }
        let sourceRange: NSRange
        if kind == .markdown {
            guard let attributedText,
                  let mapped = MarkdownSourceMap.sourceRange(
                      forRenderedRange: renderedRange,
                      in: attributedText
                  ) else {
                return nil
            }
            sourceRange = mapped
            payload["renderedStartUTF16"] = String(renderedRange.location)
        } else {
            sourceRange = renderedRange
        }
        let sourceValue = sourceContent as NSString
        guard sourceRange.location != NSNotFound,
              NSMaxRange(sourceRange) <= sourceValue.length else {
            return nil
        }
        let sourceExact = sourceValue.substring(with: sourceRange)
        let startLine = lineNumber(at: sourceRange.location, in: sourceValue)
        let lineCount = sourceExact.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        payload["startUTF16"] = String(sourceRange.location)
        payload["endUTF16"] = String(NSMaxRange(sourceRange))
        payload["startLine"] = String(startLine)
        payload["endLine"] = String(startLine + lineCount)
        let prefix = quoteContext(
            in: sourceValue,
            location: max(0, sourceRange.location - 48),
            length: min(48, sourceRange.location)
        )
        let suffixStart = NSMaxRange(sourceRange)
        let suffix = quoteContext(
            in: sourceValue,
            location: suffixStart,
            length: min(48, sourceValue.length - suffixStart)
        )
        let locator = Locator(
            sourceID: baseLocator.sourceID,
            snapshotID: baseLocator.snapshotID,
            adapterID: baseLocator.adapterID,
            payload: payload,
            structuralPath: baseLocator.structuralPath,
            textQuote: TextQuote(
                prefix: prefix.isEmpty ? nil : prefix,
                exact: sourceExact,
                suffix: suffix.isEmpty ? nil : suffix
            ),
            fingerprint: AdapterUtilities.sha256(sourceExact)
        )
        return ReaderSelection(text: selected, locator: locator)
    }
}

#if os(macOS)
struct NativeSelectableTextPresentation: NSViewRepresentable {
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
                textView.isApplyingContent = true
                textView.setSelectedRange(NSRange(location: range.location, length: 0))
                textView.isApplyingContent = false
            }
        }
        apply(to: textView)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        if let textView = scrollView.documentView as? ReaderTextView {
            textView.pendingAnchor = nil
            coordinator.publishPositionForDismantle(from: textView)
        }
        coordinator.stopObserving()
    }

    private func apply(to textView: ReaderTextView) {
        textView.isApplyingContent = true
        defer { textView.isApplyingContent = false }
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
        let anchorSignature = TextPresentationSupport.anchorSignature(for: locator)
        guard textView.anchorSignature != anchorSignature else { return }
        textView.anchorSignature = anchorSignature

        let value = textView.string as NSString
        let targetRange = TextPresentationSupport.targetRange(
            for: locator,
            kind: kind,
            renderedValue: value,
            attributedText: textView.textStorage
        )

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

        fileprivate func observe(_ textView: ReaderTextView, scrollView: ReaderTextScrollView) {
            observedTextView = textView
            scrollView.contentWidthDidChange = { [weak self, weak textView] width in
                guard let self, let textView else { return }
                parent.resizeMarkdownImages(in: textView, availableWidth: width)
            }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(selectionDidChange(_:)),
                name: NSTextView.didChangeSelectionNotification,
                object: textView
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
                  !textView.isApplyingAnchor,
                  !textView.isApplyingContent else { return }
            publishSelection(from: textView)
        }

        @objc private func visibleBoundsDidChange(_ notification: Notification) {
            guard let textView = observedTextView,
                  !textView.isApplyingAnchor,
                  !textView.isApplyingContent else { return }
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

        fileprivate func publishPositionImmediately(from textView: ReaderTextView) {
            positionPublishTask?.cancel()
            positionPublishTask = nil
            guard !textView.isApplyingAnchor else { return }
            publishPosition(from: textView)
        }

        fileprivate func publishPositionForDismantle(from textView: ReaderTextView) {
            positionPublishTask?.cancel()
            positionPublishTask = nil
            guard !textView.isApplyingAnchor,
                  let update = computePositionUpdate(from: textView) else { return }
            let onPositionChange = parent.onPositionChange
            Task { @MainActor in
                onPositionChange(update)
            }
        }

        private func publishSelection(from textView: NSTextView) {
            let selection = TextPresentationSupport.makeSelection(
                renderedRange: textView.selectedRange(),
                renderedValue: textView.string as NSString,
                baseLocator: parent.locator,
                kind: parent.kind,
                sourceContent: parent.content,
                attributedText: textView.textStorage
            )
            parent.onSelectionChange(selection)
        }

        private func publishPosition(from textView: ReaderTextView) {
            guard let update = computePositionUpdate(from: textView) else { return }
            parent.onPositionChange(update)
        }

        private func computePositionUpdate(from textView: ReaderTextView) -> ReadingPositionUpdate? {
            let value = textView.string as NSString
            guard value.length > 0 else { return nil }
            let visible: NSRect = {
                if textView.window != nil {
                    return textView.visibleRect
                }
                if let clipBounds = textView.enclosingScrollView?.contentView.bounds,
                   clipBounds.width > 0, clipBounds.height > 0 {
                    return clipBounds
                }
                return textView.visibleRect
            }()
            let point = NSPoint(
                x: textView.textContainerOrigin.x + 2,
                y: max(textView.textContainerOrigin.y, visible.minY + 2)
            )
            let start = min(max(0, textView.characterIndexForInsertion(at: point)), value.length)
            let exactLength = min(96, value.length - start)
            let rawRange = NSRange(location: start, length: exactLength)
            let exactRange = value.rangeOfComposedCharacterSequences(for: rawRange)
            let exact = value.substring(with: exactRange)
            guard !exact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let prefix = TextPresentationSupport.quoteContext(
                in: value,
                location: max(0, exactRange.location - 48),
                length: min(48, exactRange.location)
            )
            let suffixStart = NSMaxRange(exactRange)
            let suffix = TextPresentationSupport.quoteContext(
                in: value,
                location: suffixStart,
                length: min(48, value.length - suffixStart)
            )
            var payload = parent.locator.payload
            let locatorQuote: TextQuote
            let locatorFingerprint: String
            if parent.kind == .markdown {
                guard let storage = textView.textStorage,
                      let anchor = MarkdownSourceMap.positionAnchor(
                          forRenderedRange: exactRange,
                          in: storage
                      ) else { return nil }
                let sourceRange = anchor.sourceRange
                let source = parent.content as NSString
                guard NSMaxRange(sourceRange) <= source.length else { return nil }
                let sourceExact = source.substring(with: sourceRange)
                let sourcePrefix = TextPresentationSupport.quoteContext(
                    in: source,
                    location: max(0, sourceRange.location - 48),
                    length: min(48, sourceRange.location)
                )
                let sourceSuffixStart = NSMaxRange(sourceRange)
                let sourceSuffix = TextPresentationSupport.quoteContext(
                    in: source,
                    location: sourceSuffixStart,
                    length: min(48, source.length - sourceSuffixStart)
                )
                payload["renderedStartUTF16"] = String(anchor.renderedLocation)
                payload["startUTF16"] = String(sourceRange.location)
                payload["endUTF16"] = String(NSMaxRange(sourceRange))
                let startLine = TextPresentationSupport.lineNumber(at: sourceRange.location, in: source)
                let endLine = sourceExact.reduce(startLine) { $1 == "\n" ? $0 + 1 : $0 }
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
                let startLine = TextPresentationSupport.lineNumber(at: exactRange.location, in: value)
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
                structuralPath: parent.locator.relativePath ?? parent.locator.structuralPath,
                textQuote: locatorQuote,
                fingerprint: locatorFingerprint
            )
            let signature = AdapterUtilities.sha256("\(locator.payload)|\(exact)|\(prefix)|\(suffix)")
            guard signature != lastPositionSignature else { return nil }
            lastPositionSignature = signature
            let sourceLength = max(1, (parent.content as NSString).length)
            let sourceOffset = Int(payload["startUTF16"] ?? "") ?? 0
            let fraction = Double(sourceOffset) / Double(sourceLength)
            let line = Int(payload["startLine"] ?? "") ?? 1
            return ReadingPositionUpdate(
                locator: locator,
                progressFraction: fraction,
                granularity: .text,
                displayLabel: ReadingPositionUpdate.label(
                    for: locator,
                    detail: "第 \(line) 行 · \(Int(fraction * 100))%"
                )
            )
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
    var isApplyingContent = false
    var pendingAnchor: ((ReaderTextView) -> Void)?
    private var anchorScheduled = false

    override func layout() {
        super.layout()
        schedulePendingAnchor()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        schedulePendingAnchor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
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
        (documentView as? ReaderTextView)?.schedulePendingAnchor()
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
#else
struct NativeSelectableTextPresentation: UIViewRepresentable {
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

    func makeUIView(context: Context) -> ReaderTextView {
        let textView = ReaderTextView()
        textView.displaysCode = isCode
        textView.delegate = context.coordinator
        textView.isEditable = false
        textView.isSelectable = true
        textView.isUserInteractionEnabled = true
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.alwaysBounceHorizontal = isCode
        textView.transfersVerticalScrollingToParent = false
        textView.transfersHorizontalScrollingToParent = !isCode
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(
            top: 26,
            left: ReaderTheme.compactInset,
            bottom: 42,
            right: ReaderTheme.compactInset
        )
        textView.textContainer.widthTracksTextView = !isCode
        textView.textContainer.heightTracksTextView = false
        textView.textContainer.lineBreakMode = isCode ? .byClipping : .byWordWrapping
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        textView.adjustsFontForContentSizeCategory = true
        textView.accessibilityLabel = isCode ? "代码阅读内容" : "文本阅读内容"
        textView.accessibilityIdentifier = isCode ? "reader-code-view" : "reader-text-view"
        textView.onHighlightTap = onHighlightTap
        textView.installHighlightTapIfNeeded()
        context.coordinator.appliedClearSelectionToken = clearSelectionToken
        context.coordinator.observeCaptureRequests(for: textView)
        apply(to: textView, coordinator: context.coordinator)
        return textView
    }

    func updateUIView(_ textView: ReaderTextView, context: Context) {
        context.coordinator.parent = self
        textView.displaysCode = isCode
        textView.onHighlightTap = onHighlightTap
        if context.coordinator.appliedClearSelectionToken != clearSelectionToken {
            context.coordinator.appliedClearSelectionToken = clearSelectionToken
            if textView.selectedRange.length > 0 {
                textView.selectedTextRange = nil
            }
        }
        apply(to: textView, coordinator: context.coordinator)
        textView.setNeedsLayout()
    }

    static func dismantleUIView(_ textView: ReaderTextView, coordinator: Coordinator) {
        textView.pendingAnchor = nil
        coordinator.publishPositionForDismantle(from: textView)
        coordinator.stopObservingCaptureRequests()
    }

    private func apply(to textView: ReaderTextView, coordinator: Coordinator) {
        let measuredWidth = textView.bounds.width
            - textView.textContainerInset.left
            - textView.textContainerInset.right
        let fallbackWidth = (textView.window?.windowScene?.screen.bounds.width ?? 430) - 44
        let maximumImageWidth = min(
            ReaderTheme.proseMaxWidth,
            max(220, measuredWidth > 0 ? measuredWidth : fallbackWidth)
        )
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
            String(Int(maximumImageWidth.rounded())),
        ].joined(separator: ":")
        if coordinator.renderSignature != signature {
            coordinator.isApplyingContent = true
            defer { coordinator.isApplyingContent = false }
            coordinator.renderSignature = signature
            let baseFont = isCode
                ? UIFont.monospacedSystemFont(
                    ofSize: max(10, preferences.fontSize - 2),
                    weight: .regular
                )
                : readerProseFont(ofSize: preferences.fontSize)
            let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: baseFont)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = preferences.lineSpacing
            paragraph.maximumLineHeight = font.pointSize + preferences.lineSpacing + 4
            if kind == .markdown {
                var renderer = NativeMarkdownRenderer(
                    fontSize: font.pointSize,
                    lineSpacing: preferences.lineSpacing,
                    fontFamily: preferences.fontFamily,
                    resourceRootURL: resourceRootURL,
                    documentBaseURL: documentBaseURL,
                    maximumImageWidth: maximumImageWidth
                )
                textView.attributedText = renderer.render(content)
            } else {
                textView.attributedText = NSAttributedString(
                    string: content,
                    attributes: [
                        .font: font,
                        .paragraphStyle: paragraph,
                        .foregroundColor: UIColor.label,
                    ]
                )
            }
            coordinator.baseRenderedString = NSAttributedString(attributedString: textView.attributedText)
            coordinator.highlightsSignature = nil
            coordinator.appliedHighlightRanges = []
            coordinator.anchorSignature = nil
            let narrowGlyphAdvance = ceil(
                ("i" as NSString).size(withAttributes: [.font: font]).width
            )
            coordinator.measureMinimumContentHeight(
                content: textView.attributedText.string,
                signature: signature,
                availableWidth: max(1, maximumImageWidth),
                glyphAdvance: max(1, narrowGlyphAdvance),
                lineHeight: max(1, font.lineHeight + preferences.lineSpacing),
                verticalInsets: textView.textContainerInset.top
                    + textView.textContainerInset.bottom,
                wrapsLines: !isCode,
                in: textView
            )
            if isCode {
                let glyphAdvance = ceil(
                    ("M" as NSString).size(withAttributes: [.font: font]).width
                )
                coordinator.measureCodeWidth(
                    content: content,
                    signature: signature,
                    glyphAdvance: max(1, glyphAdvance),
                    lineFragmentPadding: textView.textContainer.lineFragmentPadding,
                    in: textView
                )
            } else {
                coordinator.cancelCodeWidthMeasurement(in: textView)
            }
        }
        applyHighlights(to: textView, coordinator: coordinator)
        applyAnchor(to: textView, coordinator: coordinator)
        coordinator.scheduleUITestMetricsRefresh(from: textView)
    }

    private func applyHighlights(to textView: ReaderTextView, coordinator: Coordinator) {
        let signature = InlineHighlightSupport.highlightsSignature(
            for: highlights,
            documentLocator: locator
        )
        guard coordinator.highlightsSignature != signature else { return }
        coordinator.isApplyingContent = true
        defer { coordinator.isApplyingContent = false }
        let base = coordinator.baseRenderedString
            ?? NSAttributedString(attributedString: textView.attributedText)
        coordinator.baseRenderedString = base
        coordinator.highlightsSignature = signature
        coordinator.appliedHighlightRanges = InlineHighlightSupport.applyNativeHighlights(
            for: highlights,
            documentLocator: locator,
            isMarkdown: kind == .markdown,
            baseAttributedString: base,
            to: textView.textStorage,
            previousRanges: coordinator.appliedHighlightRanges
        )
    }

    private func readerProseFont(ofSize size: CGFloat) -> UIFont {
        switch preferences.fontFamily {
        case .monospaced:
            return UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case .sansSerif:
            return UIFont.systemFont(ofSize: size)
        case .serif:
            let system = UIFont.systemFont(ofSize: size)
            guard let descriptor = system.fontDescriptor.withDesign(.serif) else { return system }
            return UIFont(descriptor: descriptor, size: size)
        }
    }

    private func applyAnchor(to textView: ReaderTextView, coordinator: Coordinator) {
        let signature = TextPresentationSupport.anchorSignature(for: locator)
        guard coordinator.anchorSignature != signature else { return }
        coordinator.anchorSignature = signature
        let value = textView.attributedText.string as NSString
        let targetRange = TextPresentationSupport.targetRange(
            for: locator,
            kind: kind,
            renderedValue: value,
            attributedText: textView.attributedText
        )
        coordinator.isApplyingAnchor = true
        textView.pendingAnchor = { [weak coordinator] textView in
            guard let coordinator, coordinator.anchorSignature == signature else { return }
            if locator.payload["positionKind"] == "textViewport",
               let offset = Double(locator.payload["textViewportOffsetY"] ?? ""), offset.isFinite,
               abs(offset) < 1_000_000, targetRange.location < textView.attributedText.length {
                let anchor = NSRange(location: targetRange.location, length: 1)
                textView.layoutManager.ensureLayout(forCharacterRange: anchor)
                let glyph = textView.layoutManager.glyphIndexForCharacter(at: targetRange.location)
                let rect = textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let minimum = -textView.adjustedContentInset.top
                let maximum = max(minimum, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
                let y = min(max(rect.minY + textView.textContainerInset.top + offset, minimum), maximum)
                let rawX = Double(locator.payload["textViewportX"] ?? "") ?? 0
                let x = rawX.isFinite ? min(max(rawX, 0), max(0, textView.contentSize.width - textView.bounds.width)) : 0
                textView.selectedRange = NSRange(location: targetRange.location, length: 0)
                textView.setContentOffset(CGPoint(x: x, y: y), animated: false)
            } else {
                textView.selectedRange = targetRange
                if targetRange.location > 0 || targetRange.length > 0 {
                    textView.scrollRangeToVisible(targetRange)
                }
            }
            DispatchQueue.main.async {
                guard coordinator.anchorSignature == signature else { return }
                coordinator.isApplyingAnchor = false
                coordinator.publishPositionImmediately(from: textView)
                coordinator.scheduleUITestMetricsRefresh(from: textView)
            }
        }
        textView.schedulePendingAnchor()
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NativeSelectableTextPresentation
        var renderSignature: String?
        var anchorSignature: String?
        var baseRenderedString: NSAttributedString?
        var highlightsSignature: String?
        var appliedHighlightRanges: [NSRange] = []
        var appliedClearSelectionToken: UUID?
        var isApplyingAnchor = false
        var isApplyingContent = false
        private var lastPositionSignature: String?
        private var positionPublishTask: Task<Void, Never>?
        private var codeWidthTask: Task<Void, Never>?
        private var codeWidthWorker: Task<CGFloat, Error>?
        private var codeWidthMeasurementID: UUID?
        private var codeWidthSignature: String?
        private var contentHeightTask: Task<Void, Never>?
        private var contentHeightWorker: Task<CGFloat, Error>?
        private var contentHeightMeasurementID: UUID?
        private var contentHeightSignature: String?
        private var lastPositionChange = Date.distantPast
        private weak var observedTextView: UITextView?

        deinit {
            positionPublishTask?.cancel()
            codeWidthTask?.cancel()
            codeWidthWorker?.cancel()
            contentHeightTask?.cancel()
            contentHeightWorker?.cancel()
            NotificationCenter.default.removeObserver(self)
        }

        init(parent: NativeSelectableTextPresentation) {
            self.parent = parent
        }

        func observeCaptureRequests(for textView: UITextView) {
            observedTextView = textView
            publishUITestScrollOffset(from: textView)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(positionCaptureRequested(_:)),
                name: ReadingPositionCaptureSignal.requested,
                object: nil
            )
        }

        func stopObservingCaptureRequests() {
            positionPublishTask?.cancel()
            positionPublishTask = nil
            codeWidthTask?.cancel()
            codeWidthTask = nil
            codeWidthWorker?.cancel()
            codeWidthWorker = nil
            codeWidthMeasurementID = nil
            contentHeightTask?.cancel()
            contentHeightTask = nil
            contentHeightWorker?.cancel()
            contentHeightWorker = nil
            contentHeightMeasurementID = nil
            observedTextView = nil
            NotificationCenter.default.removeObserver(self)
        }

        func measureCodeWidth(
            content: String,
            signature: String,
            glyphAdvance: CGFloat,
            lineFragmentPadding: CGFloat,
            in textView: ReaderTextView
        ) {
            guard codeWidthSignature != signature else { return }
            codeWidthTask?.cancel()
            codeWidthWorker?.cancel()
            codeWidthSignature = signature
            textView.applyCodeContentWidth(nil)
            let measurementID = UUID()
            codeWidthMeasurementID = measurementID
            let worker = Task.detached(priority: .utility) {
                try ReaderTextLayoutMetrics.codeContentWidth(
                    for: content,
                    glyphAdvance: glyphAdvance,
                    lineFragmentPadding: lineFragmentPadding
                )
            }
            codeWidthWorker = worker
            codeWidthTask = Task { @MainActor [weak self, weak textView] in
                do {
                    let measuredWidth = try await worker.value
                    guard !Task.isCancelled,
                          let self,
                          self.codeWidthMeasurementID == measurementID,
                          self.codeWidthSignature == signature else { return }
                    textView?.applyCodeContentWidth(measuredWidth)
                    self.codeWidthWorker = nil
                    self.codeWidthTask = nil
                } catch {
                    guard let self,
                          self.codeWidthMeasurementID == measurementID else { return }
                    self.codeWidthWorker = nil
                    self.codeWidthTask = nil
                }
            }
        }

        func cancelCodeWidthMeasurement(in textView: ReaderTextView) {
            codeWidthTask?.cancel()
            codeWidthTask = nil
            codeWidthWorker?.cancel()
            codeWidthWorker = nil
            codeWidthMeasurementID = nil
            codeWidthSignature = nil
            textView.applyCodeContentWidth(nil)
        }

        func measureMinimumContentHeight(
            content: String,
            signature: String,
            availableWidth: CGFloat,
            glyphAdvance: CGFloat,
            lineHeight: CGFloat,
            verticalInsets: CGFloat,
            wrapsLines: Bool,
            in textView: ReaderTextView
        ) {
            guard contentHeightSignature != signature else { return }
            contentHeightTask?.cancel()
            contentHeightWorker?.cancel()
            contentHeightSignature = signature
            textView.applyMinimumScrollableContentHeight(nil)
            let measurementID = UUID()
            contentHeightMeasurementID = measurementID
            let worker = Task.detached(priority: .utility) {
                try ReaderTextLayoutMetrics.minimumContentHeight(
                    for: content,
                    availableWidth: availableWidth,
                    glyphAdvance: glyphAdvance,
                    lineHeight: lineHeight,
                    verticalInsets: verticalInsets,
                    wrapsLines: wrapsLines
                )
            }
            contentHeightWorker = worker
            contentHeightTask = Task { @MainActor [weak self, weak textView] in
                do {
                    let minimumHeight = try await worker.value
                    guard !Task.isCancelled,
                          let self,
                          self.contentHeightMeasurementID == measurementID,
                          self.contentHeightSignature == signature else { return }
                    textView?.applyMinimumScrollableContentHeight(minimumHeight)
                    self.contentHeightWorker = nil
                    self.contentHeightTask = nil
                } catch {
                    guard let self,
                          self.contentHeightMeasurementID == measurementID else { return }
                    self.contentHeightWorker = nil
                    self.contentHeightTask = nil
                }
            }
        }

        @objc private func positionCaptureRequested(_ notification: Notification) {
            guard let textView = observedTextView, !isApplyingAnchor else { return }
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

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingAnchor, !isApplyingContent else { return }
            publishSelection(from: textView)
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            if case .link(let url) = textItem.content {
                let scheme = url.scheme?.lowercased()
                if scheme == "onereader-link" {
                    return UIAction { [weak self] _ in
                        self?.parent.onOpenLink?(url)
                    }
                }
                if scheme == "https" || scheme == "http" {
                    return defaultAction
                }
                return UIAction { _ in }
            }
            return defaultAction
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isApplyingAnchor,
                  !isApplyingContent,
                  let textView = scrollView as? UITextView else { return }
            publishUITestScrollOffset(from: textView)
            schedulePositionPublish(from: textView)
        }

        func scrollViewDidEndDragging(
            _ scrollView: UIScrollView,
            willDecelerate decelerate: Bool
        ) {
            guard !decelerate, let textView = scrollView as? UITextView else { return }
            publishPositionImmediately(from: textView)
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            guard let textView = scrollView as? UITextView else { return }
            publishUITestScrollOffset(from: textView)
            publishPositionImmediately(from: textView)
        }

        func scheduleUITestMetricsRefresh(from textView: UITextView) {
#if DEBUG
            guard shouldPublishUITestMetrics else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.publishUITestScrollOffset(from: textView)
            }
#endif
        }

        private func publishUITestScrollOffset(from textView: UITextView) {
#if DEBUG
            guard shouldPublishUITestMetrics else { return }
            let x = Int(max(0, textView.contentOffset.x).rounded())
            let y = Int(max(0, textView.contentOffset.y).rounded())
            let contentWidth = Int(textView.contentSize.width.rounded())
            let contentHeight = Int(textView.contentSize.height.rounded())
            let boundsWidth = Int(textView.bounds.width.rounded())
            let boundsHeight = Int(textView.bounds.height.rounded())
            let textLength = textView.attributedText.length
            let textContainerWidth = Int(textView.textContainer.size.width.rounded())
            let sourceAnchor = parent.locator.payload["startUTF16"] ?? "-1"
            let visible = visibleTextMetrics(from: textView)
            textView.accessibilityValue = [
                "x:\(x)",
                "y:\(y)",
                "cw:\(contentWidth)",
                "ch:\(contentHeight)",
                "bw:\(boundsWidth)",
                "bh:\(boundsHeight)",
                "len:\(textLength)",
                "tcw:\(textContainerWidth)",
                "anchor:\(sourceAnchor)",
                "visible:\(visible.sourceAnchor)",
                "lineY:\(visible.lineY)",
            ].joined(separator: ";")
#endif
        }

#if DEBUG
        private func visibleTextMetrics(from textView: UITextView) -> (sourceAnchor: Int, lineY: Double) {
            let renderedValue = textView.attributedText.string as NSString
            guard renderedValue.length > 0 else { return (-1, .nan) }
            let point = CGPoint(
                x: max(2, textView.contentOffset.x + 2),
                y: max(0, textView.contentOffset.y - textView.textContainerInset.top + 2)
            )
            let glyph = textView.layoutManager.glyphIndex(
                for: point,
                in: textView.textContainer,
                fractionOfDistanceThroughGlyph: nil
            )
            let location = min(
                max(0, textView.layoutManager.characterIndexForGlyph(at: glyph)),
                renderedValue.length - 1
            )
            let renderedRange = renderedValue.rangeOfComposedCharacterSequences(
                for: NSRange(location: location, length: 1)
            )
            let sourceAnchor = parent.kind == .markdown
                ? MarkdownSourceMap.positionAnchor(
                    forRenderedRange: renderedRange,
                    in: textView.attributedText
                )?.sourceRange.location ?? -1
                : renderedRange.location
            let rect = textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let lineY = Double(rect.minY + textView.textContainerInset.top - textView.contentOffset.y)
            return (sourceAnchor, lineY)
        }

        private var shouldPublishUITestMetrics: Bool {
            ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_FIXTURE"] != nil
                || ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_RECOVERY_ID"] != nil
                || ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_METRICS"] == "1"
        }
#endif

        private func schedulePositionPublish(from textView: UITextView) {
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
                    guard let textView, !isApplyingAnchor else {
                        positionPublishTask = nil
                        return
                    }
                    positionPublishTask = nil
                    publishPosition(from: textView)
                    return
                }
            }
        }

        func publishPositionImmediately(from textView: UITextView) {
            positionPublishTask?.cancel()
            positionPublishTask = nil
            guard !isApplyingAnchor else { return }
            publishPosition(from: textView)
        }

        func publishPositionForDismantle(from textView: UITextView) {
            positionPublishTask?.cancel()
            positionPublishTask = nil
            guard !isApplyingAnchor,
                  let update = computePositionUpdate(from: textView) else { return }
            let onPositionChange = parent.onPositionChange
            Task { @MainActor in
                onPositionChange(update)
            }
        }

        private func publishSelection(from textView: UITextView) {
            let selection = TextPresentationSupport.makeSelection(
                renderedRange: textView.selectedRange,
                renderedValue: textView.attributedText.string as NSString,
                baseLocator: parent.locator,
                kind: parent.kind,
                sourceContent: parent.content,
                attributedText: textView.attributedText
            )
            parent.onSelectionChange(selection)
        }

        private func publishPosition(from textView: UITextView) {
            guard let update = computePositionUpdate(from: textView) else { return }
            parent.onPositionChange(update)
        }

        private func computePositionUpdate(from textView: UITextView) -> ReadingPositionUpdate? {
            let renderedValue = textView.attributedText.string as NSString
            guard renderedValue.length > 0 else { return nil }
            let point = CGPoint(
                x: max(2, textView.contentOffset.x + 2),
                y: max(0, textView.contentOffset.y - textView.textContainerInset.top + 2)
            )
            let glyph = textView.layoutManager.glyphIndex(
                for: point,
                in: textView.textContainer,
                fractionOfDistanceThroughGlyph: nil
            )
            let start = min(
                max(0, textView.layoutManager.characterIndexForGlyph(at: glyph)),
                renderedValue.length
            )
            let raw = NSRange(location: start, length: min(96, renderedValue.length - start))
            let renderedRange = renderedValue.rangeOfComposedCharacterSequences(for: raw)
            guard renderedRange.length > 0 else { return nil }
            var payload = parent.locator.payload
            let sourceValue = parent.content as NSString
            let sourceRange: NSRange
            if parent.kind == .markdown {
                guard let anchor = MarkdownSourceMap.positionAnchor(
                    forRenderedRange: renderedRange,
                    in: textView.attributedText
                ) else { return nil }
                sourceRange = anchor.sourceRange
                payload["renderedStartUTF16"] = String(anchor.renderedLocation)
            } else {
                sourceRange = renderedRange
            }
            let renderedLocation = Int(payload["renderedStartUTF16"] ?? "") ?? renderedRange.location
            let anchorGlyph = textView.layoutManager.glyphIndexForCharacter(at: min(renderedLocation, renderedValue.length - 1))
            let lineRect = textView.layoutManager.lineFragmentRect(forGlyphAt: anchorGlyph, effectiveRange: nil)
            payload["positionKind"] = "textViewport"
            payload["textViewportOffsetY"] = String(Double(textView.contentOffset.y - lineRect.minY - textView.textContainerInset.top))
            payload["textViewportX"] = String(Double(textView.contentOffset.x))
            guard NSMaxRange(sourceRange) <= sourceValue.length else { return nil }
            let exact = sourceValue.substring(with: sourceRange)
            guard !exact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            payload["startUTF16"] = String(sourceRange.location)
            payload["endUTF16"] = String(NSMaxRange(sourceRange))
            let startLine = TextPresentationSupport.lineNumber(at: sourceRange.location, in: sourceValue)
            let endLine = exact.reduce(startLine) { $1 == "\n" ? $0 + 1 : $0 }
            payload["startLine"] = String(startLine)
            payload["endLine"] = String(endLine)
            let prefix = TextPresentationSupport.quoteContext(
                in: sourceValue,
                location: max(0, sourceRange.location - 48),
                length: min(48, sourceRange.location)
            )
            let suffixStart = NSMaxRange(sourceRange)
            let suffix = TextPresentationSupport.quoteContext(
                in: sourceValue,
                location: suffixStart,
                length: min(48, sourceValue.length - suffixStart)
            )
            let locator = Locator(
                sourceID: parent.locator.sourceID,
                snapshotID: parent.locator.snapshotID,
                adapterID: parent.locator.adapterID,
                payload: payload,
                structuralPath: parent.locator.relativePath ?? parent.locator.structuralPath,
                textQuote: TextQuote(
                    prefix: prefix.isEmpty ? nil : prefix,
                    exact: exact,
                    suffix: suffix.isEmpty ? nil : suffix
                ),
                fingerprint: AdapterUtilities.sha256(exact)
            )
            let signature = AdapterUtilities.sha256("\(payload)|\(exact)|\(prefix)|\(suffix)")
            guard signature != lastPositionSignature else { return nil }
            lastPositionSignature = signature
            let sourceLength = max(1, sourceValue.length)
            let fraction = Double(sourceRange.location) / Double(sourceLength)
            let line = Int(payload["startLine"] ?? "") ?? 1
            return ReadingPositionUpdate(
                locator: locator,
                progressFraction: fraction,
                granularity: .text,
                displayLabel: ReadingPositionUpdate.label(
                    for: locator,
                    detail: "第 \(line) 行 · \(Int(fraction * 100))%"
                )
            )
        }
    }
}

final class ReaderTextView: UITextView {
    private final class SimultaneousTapDelegate: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }
    }

    var pendingAnchor: ((ReaderTextView) -> Void)?
    var onHighlightTap: ((String) -> Void)?
    private let highlightTapDelegate = SimultaneousTapDelegate()
    private var highlightTapInstalled = false
    private var anchorScheduled = false

    func installHighlightTapIfNeeded() {
        guard !highlightTapInstalled else { return }
        highlightTapInstalled = true
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleHighlightTap(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = highlightTapDelegate
        addGestureRecognizer(recognizer)
    }

    @objc private func handleHighlightTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended,
              selectedRange.length == 0,
              textStorage.length > 0 else { return }
        var point = recognizer.location(in: self)
        point.x -= textContainerInset.left
        point.y -= textContainerInset.top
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
        guard charIndex < textStorage.length,
              let id = textStorage.attribute(.oneReaderHighlightAnnotationID, at: charIndex, effectiveRange: nil) as? String,
              !id.isEmpty else { return }
        onHighlightTap?(id)
    }

    func schedulePendingAnchor() {
        guard pendingAnchor != nil, !anchorScheduled, bounds.width > 0, bounds.height > 0 else { return }
        anchorScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            anchorScheduled = false
            guard bounds.width > 0, bounds.height > 0, let apply = pendingAnchor else { return }
            pendingAnchor = nil
            layoutIfNeeded()
            apply(self)
        }
    }

    private var codeContentWidth: CGFloat?
    var displaysCode = false {
        didSet {
            guard displaysCode != oldValue else { return }
            if !displaysCode { codeContentWidth = nil }
            updateTextContainerWidth()
        }
    }
    private var minimumScrollableContentWidth: CGFloat?
    private var minimumScrollableContentHeight: CGFloat?

    override var contentSize: CGSize {
        get { super.contentSize }
        set {
            var adjustedSize = newValue
            if let minimumScrollableContentWidth {
                adjustedSize.width = max(adjustedSize.width, minimumScrollableContentWidth)
            }
            if let minimumScrollableContentHeight {
                adjustedSize.height = max(adjustedSize.height, minimumScrollableContentHeight)
            }
            super.contentSize = adjustedSize
        }
    }

    func applyCodeContentWidth(_ width: CGFloat?) {
        codeContentWidth = width
        setNeedsLayout()
    }

    func applyMinimumScrollableContentHeight(_ height: CGFloat?) {
        let previousHeight = minimumScrollableContentHeight
        minimumScrollableContentHeight = height
        if let previousHeight,
           height == nil || (height ?? previousHeight) < previousHeight - 0.5 {
            var resetSize = super.contentSize
            resetSize.height = max(bounds.height, height ?? bounds.height)
            super.contentSize = resetSize
        }
        enforceScrollableContentSize()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateTextContainerWidth()
        enforceScrollableContentSize()
        schedulePendingAnchor()
    }

    private func updateTextContainerWidth() {
        guard bounds.width > 0 else { return }
        textContainer.widthTracksTextView = !displaysCode
        guard displaysCode else {
            if minimumScrollableContentWidth != nil {
                var resetSize = super.contentSize
                resetSize.width = bounds.width
                super.contentSize = resetSize
            }
            minimumScrollableContentWidth = nil
            return
        }
        let viewportWidth = max(
            1,
            bounds.width
                - textContainerInset.left
                - textContainerInset.right
        )
        let targetWidth = max(viewportWidth, codeContentWidth ?? viewportWidth)
        if abs(textContainer.size.width - targetWidth) > 0.5 {
            textContainer.size = CGSize(
                width: targetWidth,
                height: CGFloat.greatestFiniteMagnitude
            )
        }
        let nextMinimumWidth = ceil(
            targetWidth
                + textContainerInset.left
                + textContainerInset.right
        )
        if let previousWidth = minimumScrollableContentWidth,
           nextMinimumWidth < previousWidth - 0.5 {
            var resetSize = super.contentSize
            resetSize.width = max(bounds.width, nextMinimumWidth)
            super.contentSize = resetSize
        }
        minimumScrollableContentWidth = nextMinimumWidth
        enforceScrollableContentSize()
    }

    private func enforceScrollableContentSize() {
        var requiredSize = super.contentSize
        if let minimumScrollableContentWidth,
           minimumScrollableContentWidth.isFinite,
           minimumScrollableContentWidth > bounds.width {
            requiredSize.width = max(requiredSize.width, minimumScrollableContentWidth)
        }
        if let minimumScrollableContentHeight,
           minimumScrollableContentHeight.isFinite,
           minimumScrollableContentHeight > bounds.height {
            requiredSize.height = max(requiredSize.height, minimumScrollableContentHeight)
        }
        guard abs(requiredSize.width - super.contentSize.width) > 0.5
            || abs(requiredSize.height - super.contentSize.height) > 0.5 else { return }
        super.contentSize = requiredSize
    }
}

enum ReaderTextLayoutMetrics {
    static let maximumCodeColumns = 4_096
    static let maximumEstimatedLines = 500_000

    static func codeContentWidth(
        for content: String,
        glyphAdvance: CGFloat,
        lineFragmentPadding: CGFloat
    ) throws -> CGFloat {
        let columns = try maximumVisualColumns(in: content, limit: maximumCodeColumns)
        return ceil((CGFloat(columns) * max(1, glyphAdvance)) + (lineFragmentPadding * 2))
    }

    static func maximumVisualColumns(in content: String, limit: Int) throws -> Int {
        try Task.checkCancellation()
        guard limit > 0 else { return 0 }
        var lineColumns = 0
        var maximum = 0
        var scannedBytes = 0
        for byte in content.utf8 {
            scannedBytes += 1
            if scannedBytes % 4_096 == 0 {
                try Task.checkCancellation()
            }
            switch byte {
            case 0x0A:
                maximum = max(maximum, lineColumns)
                lineColumns = 0
            case 0x0D:
                continue
            case 0x09:
                lineColumns = min(limit, ((lineColumns / 4) + 1) * 4)
            case 0x00...0x7F:
                lineColumns = min(limit, lineColumns + 1)
            case 0xC0...0xFF:
                // Treat each non-ASCII scalar conservatively as two monospace
                // columns; continuation bytes add no extra width.
                lineColumns = min(limit, lineColumns + 2)
            default:
                continue
            }
            if lineColumns == limit { return limit }
        }
        try Task.checkCancellation()
        return max(maximum, lineColumns)
    }

    static func minimumContentHeight(
        for content: String,
        availableWidth: CGFloat,
        glyphAdvance: CGFloat,
        lineHeight: CGFloat,
        verticalInsets: CGFloat,
        wrapsLines: Bool
    ) throws -> CGFloat {
        try Task.checkCancellation()
        let columnsPerLine = max(
            1,
            Int(floor(max(1, availableWidth) / max(1, glyphAdvance)))
        )
        var visualLines = 1
        var lineColumns = 0
        var scannedBytes = 0

        for byte in content.utf8 {
            scannedBytes += 1
            if scannedBytes % 4_096 == 0 {
                try Task.checkCancellation()
            }
            if byte == 0x0A {
                visualLines = min(maximumEstimatedLines, visualLines + 1)
                lineColumns = 0
                if visualLines == maximumEstimatedLines { break }
                continue
            }
            if byte == 0x0D { continue }

            let additionalColumns: Int
            switch byte {
            case 0x09:
                additionalColumns = max(1, 4 - (lineColumns % 4))
            case 0x00...0x7F:
                additionalColumns = 1
            case 0xC0...0xFF:
                additionalColumns = 2
            default:
                additionalColumns = 0
            }
            guard wrapsLines, additionalColumns > 0 else { continue }
            if lineColumns + additionalColumns > columnsPerLine {
                visualLines = min(maximumEstimatedLines, visualLines + 1)
                lineColumns = 0
                if visualLines == maximumEstimatedLines { break }
            }
            lineColumns += additionalColumns
        }

        try Task.checkCancellation()
        return ceil(
            (CGFloat(visualLines) * max(1, lineHeight))
                + max(0, verticalInsets)
        )
    }
}
#endif
