#if os(iOS)
import PDFKit
import QuickLook
import SwiftUI
import UIKit
import WebKit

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
        coordinator.publishPositionImmediately(from: textView)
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
        let signature = [
            locator.stableID,
            locator.textQuote?.prefix ?? "",
            locator.textQuote?.exact ?? "",
            locator.textQuote?.suffix ?? "",
            locator.fingerprint ?? "",
        ].joined(separator: ":")
        guard coordinator.anchorSignature != signature else { return }
        coordinator.anchorSignature = signature
        let value = textView.attributedText.string as NSString
        let targetRange: NSRange
        if kind == .markdown,
           let start = locator.payload["startUTF16"].flatMap(Int.init),
           let end = locator.payload["endUTF16"].flatMap(Int.init),
           let mapped = MarkdownSourceMap.renderedRange(
               forSourceRange: NSRange(location: start, length: max(0, end - start)),
               in: textView.attributedText
           ) {
            targetRange = mapped
        } else if let quote = locator.textQuote,
                  let match = Self.range(of: quote, in: value) {
            targetRange = match
        } else if let rawStart = locator.payload[
            kind == .markdown ? "renderedStartUTF16" : "startUTF16"
        ], let start = Int(rawStart), start >= 0, start <= value.length {
            let end = kind == .markdown
                ? start
                : min(max(start, Int(locator.payload["endUTF16"] ?? "") ?? start), value.length)
            targetRange = NSRange(location: start, length: end - start)
        } else {
            targetRange = NSRange(location: 0, length: 0)
        }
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

    private static func range(of quote: TextQuote, in value: NSString) -> NSRange? {
        guard !quote.exact.isEmpty else { return nil }
        var searchRange = NSRange(location: 0, length: value.length)
        while searchRange.length > 0 {
            let match = value.range(of: quote.exact, options: [], range: searchRange)
            guard match.location != NSNotFound else { break }
            let prefixMatches = quote.prefix.map { prefix in
                let length = min((prefix as NSString).length, match.location)
                return value.substring(
                    with: NSRange(location: match.location - length, length: length)
                ).hasSuffix(prefix)
            } ?? true
            let suffixMatches = quote.suffix.map { suffix in
                let start = NSMaxRange(match)
                let length = min((suffix as NSString).length, value.length - start)
                return value.substring(with: NSRange(location: start, length: length))
                    .hasPrefix(suffix)
            } ?? true
            if prefixMatches && suffixMatches { return match }
            let next = NSMaxRange(match)
            guard next < value.length else { break }
            searchRange = NSRange(location: next, length: value.length - next)
        }
        return nil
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
            // Container-space glyph geometry and the current native viewport
            // are independent of saved Locators. Absolute document offsets
            // can change as TextKit lays out a deeply restored document.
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

        private func publishSelection(from textView: UITextView) {
            let range = textView.selectedRange
            let renderedValue = textView.attributedText.string as NSString
            guard range.length > 0, NSMaxRange(range) <= renderedValue.length else {
                parent.onSelectionChange(nil)
                return
            }
            var payload = parent.locator.payload
            ["startUTF16", "endUTF16", "startLine", "endLine", "renderedStartUTF16", "positionKind", "textViewportOffsetY", "textViewportX"]
                .forEach { payload[$0] = nil }
            let sourceRange: NSRange
            if parent.kind == .markdown {
                guard let mapped = MarkdownSourceMap.sourceRange(
                    forRenderedRange: range,
                    in: textView.attributedText
                ) else {
                    parent.onSelectionChange(nil)
                    return
                }
                sourceRange = mapped
                payload["renderedStartUTF16"] = String(range.location)
            } else {
                sourceRange = range
            }
            let sourceValue = parent.content as NSString
            guard sourceRange.location != NSNotFound,
                  NSMaxRange(sourceRange) <= sourceValue.length else {
                parent.onSelectionChange(nil)
                return
            }
            let exact = sourceValue.substring(with: sourceRange)
            let textBefore = sourceValue.substring(to: sourceRange.location)
            let startLine = textBefore.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            let lineCount = exact.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
            payload["startUTF16"] = String(sourceRange.location)
            payload["endUTF16"] = String(NSMaxRange(sourceRange))
            payload["startLine"] = String(startLine)
            payload["endLine"] = String(startLine + lineCount)
            let prefix = context(
                in: sourceValue,
                start: max(0, sourceRange.location - 48),
                length: min(48, sourceRange.location)
            )
            let suffixStart = NSMaxRange(sourceRange)
            let suffix = context(
                in: sourceValue,
                start: suffixStart,
                length: min(48, sourceValue.length - suffixStart)
            )
            let locator = Locator(
                sourceID: parent.locator.sourceID,
                snapshotID: parent.locator.snapshotID,
                adapterID: parent.locator.adapterID,
                payload: payload,
                structuralPath: parent.locator.structuralPath,
                textQuote: TextQuote(
                    prefix: prefix.isEmpty ? nil : prefix,
                    exact: exact,
                    suffix: suffix.isEmpty ? nil : suffix
                ),
                fingerprint: AdapterUtilities.sha256(exact)
            )
            parent.onSelectionChange(
                ReaderSelection(text: renderedValue.substring(with: range), locator: locator)
            )
        }

        private func publishPosition(from textView: UITextView) {
            let renderedValue = textView.attributedText.string as NSString
            guard renderedValue.length > 0 else { return }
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
            guard renderedRange.length > 0 else { return }
            var payload = parent.locator.payload
            let sourceValue = parent.content as NSString
            let sourceRange: NSRange
            if parent.kind == .markdown {
                guard let anchor = MarkdownSourceMap.positionAnchor(
                    forRenderedRange: renderedRange,
                    in: textView.attributedText
                ) else { return }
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
            guard NSMaxRange(sourceRange) <= sourceValue.length else { return }
            let exact = sourceValue.substring(with: sourceRange)
            guard !exact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let textBefore = sourceValue.substring(to: sourceRange.location)
            payload["startUTF16"] = String(sourceRange.location)
            payload["endUTF16"] = String(NSMaxRange(sourceRange))
            let startLine = textBefore.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            let endLine = exact.reduce(startLine) { $1 == "\n" ? $0 + 1 : $0 }
            payload["startLine"] = String(startLine)
            payload["endLine"] = String(endLine)
            let prefix = context(
                in: sourceValue,
                start: max(0, sourceRange.location - 48),
                length: min(48, sourceRange.location)
            )
            let suffixStart = NSMaxRange(sourceRange)
            let suffix = context(
                in: sourceValue,
                start: suffixStart,
                length: min(48, sourceValue.length - suffixStart)
            )
            let locator = Locator(
                sourceID: parent.locator.sourceID,
                snapshotID: parent.locator.snapshotID,
                adapterID: parent.locator.adapterID,
                payload: payload,
                structuralPath: parent.locator.relativePath
                    ?? parent.locator.structuralPath,
                textQuote: TextQuote(
                    prefix: prefix.isEmpty ? nil : prefix,
                    exact: exact,
                    suffix: suffix.isEmpty ? nil : suffix
                ),
                fingerprint: AdapterUtilities.sha256(exact)
            )
            let signature = AdapterUtilities.sha256("\(payload)|\(exact)|\(prefix)|\(suffix)")
            guard signature != lastPositionSignature else { return }
            lastPositionSignature = signature
            let sourceLength = max(1, sourceValue.length)
            let fraction = Double(sourceRange.location) / Double(sourceLength)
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

        private func context(in value: NSString, start: Int, length: Int) -> String {
            guard length > 0 else { return "" }
            let range = value.rangeOfComposedCharacterSequences(
                for: NSRange(location: start, length: length)
            )
            return value.substring(with: range)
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

struct ManagedPDFPresentation: UIViewRepresentable {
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

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> ReadingPDFView {
        let view = RecoveryObservablePDFView()
        view.autoScales = false
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.onHighlightTap = onHighlightTap
        view.installHighlightTapIfNeeded()
        view.onViewportLayout = { [weak coordinator = context.coordinator] view in
            coordinator?.updateZoom(in: view)
        }
        context.coordinator.appliedClearSelectionToken = clearSelectionToken
        context.coordinator.observe(view)
        return view
    }

    func updateUIView(_ view: ReadingPDFView, context: Context) {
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
        let signature = [
            documentLocator.stableID,
            documentLocator.textQuote?.exact ?? "",
            documentLocator.payload["rect"] ?? "",
        ].joined(separator: ":")
        if context.coordinator.appliedAnchorSignature != signature,
           let page = view.document?.page(at: pageIndex) {
            context.coordinator.isApplyingAnchor = true
            context.coordinator.appliedAnchorSignature = signature
            view.pendingAnchor = { [weak coordinator = context.coordinator] view in
                guard let coordinator, coordinator.appliedAnchorSignature == signature else { return }
                var pageStart = false
                var restoringViewport = false
                if let point = PDFViewportAnchor.point(in: documentLocator, pageBounds: page.bounds(for: view.displayBox)) {
                    view.go(to: PDFDestination(page: page, at: point))
                    restoringViewport = true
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
                   let selection = page.selection(for: NSRange(range, in: pageText)) {
                    view.setCurrentSelection(selection, animate: false)
                    view.go(to: selection)
                } else {
                    view.go(to: page)
                    pageStart = true
                }
                coordinator.zoomController.refitAfterNavigation(to: page, in: view)
                if pageStart || restoringViewport {
                    view.layoutDocumentView()
                    coordinator.zoomController.alignHorizontally(page, in: view, onlyIfFitting: !pageStart)
                }
                coordinator.updateZoom(in: view)
                DispatchQueue.main.async {
                    guard coordinator.appliedAnchorSignature == signature else { return }
                    coordinator.isApplyingAnchor = false
                    coordinator.positionObserver.refreshScrollObservation()
                    coordinator.positionObserver.captureImmediately()
                }
            }
            view.schedulePendingAnchor()
        }
    }

    static func dismantleUIView(_ view: ReadingPDFView, coordinator: Coordinator) {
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

        init(parent: ManagedPDFPresentation) { self.parent = parent }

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
            NotificationCenter.default.addObserver(self, selector: #selector(scaleDidChange(_:)), name: .PDFViewScaleChanged, object: view)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(selectionDidChange(_:)),
                name: .PDFViewSelectionChanged,
                object: view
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
            let index = document.index(for: page)
            let rect = selection.bounds(for: page)
            parent.onSelectionChange(NativePDFSelectionAnchor.selection(base: parent.documentLocator,
                pageIndex: index, rectangle: rect, text: selected))
        }
    }
}

struct ManagedQuickLookPresentation: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }

    @MainActor
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(
            _ controller: QLPreviewController,
            previewItemAt index: Int
        ) -> any QLPreviewItem {
            url as NSURL
        }
    }
}

struct ControlledWebPresentation: UIViewRepresentable {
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

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> WKWebView {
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
        let view = RecoveryObservableWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        context.coordinator.appliedClearSelectionToken = clearSelectionToken
        context.coordinator.observeCaptureRequests(for: view)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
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

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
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
            body { color: \(foreground); background: \(background); font: \(preferences.fontSize)px/\(1.52 + preferences.lineSpacing / 32) \(fontStack); max-width: \(min(preferences.lineWidth, ReaderTheme.proseMaxWidth))px; margin: 0 auto; padding: 28px 22px 80px; overflow-wrap: anywhere; }
            h1, h2, h3 { line-height: 1.22; letter-spacing: -0.015em; margin: 1.45em 0 .55em; }
            h1:first-child, h2:first-child { margin-top: 0; }
            p, ul, ol { margin: 0 0 1em; }
            img, svg, video { display: block; max-width: 100%; height: auto; margin: 1.4em auto; border-radius: 8px; }
            pre { overflow-x: auto; padding: 14px; border: 1px solid \(border); border-radius: 8px; background: \(muted); }
            pre, code { font-family: ui-monospace, SFMono-Regular, monospace; }
            code { font-size: .9em; }
            blockquote { color: \(secondary); margin: 1.25em 0; padding: .1em 0 .1em 1em; border-left: 3px solid #0F766E; }
            table { display: block; max-width: 100%; overflow-x: auto; border-collapse: collapse; margin: 1.3em 0; font-size: .92em; }
            th, td { padding: .62em .72em; border-bottom: 1px solid \(border); text-align: left; white-space: nowrap; }
            th { background: \(muted); font-weight: 600; }
            hr { border: 0; border-top: 1px solid \(border); margin: 1.8em 0; }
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

    private static func javaScriptLiteral(_ value: String?) -> String {
        guard let value,
              let data = try? JSONEncoder().encode(value),
              let literal = String(data: data, encoding: .utf8) else { return "null" }
        return literal
    }

    static func anchorScript(for locator: Locator) -> String {
        let selector = locator.payload["domPath"].flatMap { $0.isEmpty ? nil : $0 }
            ?? locator.structuralPath.flatMap { $0.hasPrefix("body") ? $0 : nil }
        let fragment = locator.payload["fragment"].flatMap { $0.isEmpty ? nil : $0 }
        let quotePrefix = locator.textQuote?.prefix
        let quoteSuffix = locator.textQuote?.suffix
        let scrollFraction = locator.payload["scrollFraction"]
        return """
            (() => {
              const selector = \(javaScriptLiteral(selector));
              const fragment = \(javaScriptLiteral(fragment));
              const quote = \(javaScriptLiteral(locator.textQuote?.exact));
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
                if (selector) { try { target = document.querySelector(selector); } catch (_) {} }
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

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let selectionHandlerName = "oneReaderSelection"
        static let positionHandlerName = "oneReaderPosition"
        static let initialAnchorSuppressionScript = "window.__oneReaderInitialAnchorPending = true;"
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

        init(parent: ControlledWebPresentation) { self.parent = parent }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func observeCaptureRequests(for webView: WKWebView) {
            observedWebView = webView
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(positionCaptureRequested(_:)),
                name: ReadingPositionCaptureSignal.requested,
                object: nil
            )
        }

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

        @objc private func positionCaptureRequested(_ notification: Notification) {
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

        func publishPositionImmediately(from webView: WKWebView) {
            captureCurrentPosition(from: webView) { [weak self] update in
                self?.parent.onPositionChange(update)
            }
        }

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

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
#if DEBUG
            (webView as? RecoveryObservableWebView)?.refreshDocumentObservation()
#endif
            applyHighlights(in: webView)
            let anchorID = pendingAnchorID
                ?? ControlledWebPresentation.anchorSignature(parent.document.locator)
            applyAnchor(anchorID, in: webView)
        }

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
                    UIApplication.shared.open(url)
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
