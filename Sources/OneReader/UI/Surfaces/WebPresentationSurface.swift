#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct ControlledWebPresentation {
    typealias Coordinator = WebPresentationCoordinator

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

    @MainActor
    func makeCoordinator() -> WebPresentationCoordinator {
        WebPresentationCoordinator(parent: self)
    }

    static func anchorScript(for locator: Locator) -> String {
        ControlledWebPresentationSupport.anchorScript(for: locator)
    }
}

#if os(macOS)
extension ControlledWebPresentation: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.updateWebView(view, with: self, compactMetrics: false)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: WebPresentationCoordinator) {
        coordinator.dismantle(view)
    }
}
#else
extension ControlledWebPresentation: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.updateWebView(view, with: self, compactMetrics: true)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: WebPresentationCoordinator) {
        coordinator.dismantle(view)
    }
}
#endif

enum ControlledWebPresentationSupport {
    static func styledHTML(
        _ html: String,
        preferences: ReaderPreferences,
        colorScheme: ColorScheme,
        compactMetrics: Bool
    ) -> String {
        let palette = DS.Color.CanvasPalette.resolve(
            theme: preferences.theme,
            effectiveColorScheme: colorScheme
        )
        let isDark = palette == DS.Color.CanvasPalette.dark
        let foreground = palette.primaryInk.cssHex
        let secondary = palette.secondaryInk.cssHex
        let border = palette.border.cssHex
        let muted = palette.codeBackground.cssHex
        let background = palette.background.cssHex
        let blockquoteRule = palette.blockquoteRule.cssHex
        let linkColor = palette.link.cssHex
        let selectionFill = palette.selectionFill.cssRGBA
        let lineHeight = DS.Typography.Prose.webLineHeight(lineSpacing: preferences.lineSpacing)
        let fontStack = preferences.fontFamily.cssFontStack
        let bodyPadding = compactMetrics ? "28px 22px 80px" : "42px 40px 96px"
        let headingTopMargin = compactMetrics ? "1.45em" : "1.55em"
        let mediaMargin = compactMetrics ? "1.4em auto" : "1.5em auto"
        let prePadding = compactMetrics ? "14px" : "16px"
        let quoteMargin = compactMetrics ? "1.25em 0" : "1.35em 0"
        let quoteLeftPadding = compactMetrics ? "1em" : "1.1em"
        let tableRule = compactMetrics
            ? "display: block; max-width: 100%; overflow-x: auto; border-collapse: collapse; margin: 1.3em 0; font-size: .92em;"
            : "width: 100%; border-collapse: collapse; margin: 1.4em 0; font-size: .92em;"
        let cellRule = compactMetrics
            ? "padding: .62em .72em; border-bottom: 1px solid \(border); text-align: left; white-space: nowrap;"
            : "padding: .65em .75em; border-bottom: 1px solid \(border); text-align: left;"
        let hrMargin = compactMetrics ? "1.8em 0" : "2em 0"
        let style = """
            <style id="onereader-reader-theme">
            :root { color-scheme: \(isDark ? "dark" : "light"); }
            * { box-sizing: border-box; }
            body { color: \(foreground); background: \(background); font: \(preferences.fontSize)px/\(lineHeight) \(fontStack); max-width: \(min(preferences.lineWidth, DS.Metrics.proseMaxWidth))px; margin: 0 auto; padding: \(bodyPadding); overflow-wrap: anywhere; }
            h1, h2, h3 { line-height: 1.22; letter-spacing: -0.015em; margin: \(headingTopMargin) 0 .55em; }
            h1:first-child, h2:first-child { margin-top: 0; }
            p, ul, ol { margin: 0 0 1em; }
            img, svg, video { display: block; max-width: 100%; height: auto; margin: \(mediaMargin); border-radius: 8px; }
            pre { overflow-x: auto; padding: \(prePadding); border: 1px solid \(border); border-radius: 8px; background: \(muted); }
            pre, code { font-family: ui-monospace, SFMono-Regular, monospace; }
            code { font-size: .9em; }
            blockquote { color: \(secondary); margin: \(quoteMargin); padding: .1em 0 .1em \(quoteLeftPadding); border-left: 3px solid \(blockquoteRule); }
            table { \(tableRule) }
            th, td { \(cellRule) }
            th { background: \(muted); font-weight: 600; }
            hr { border: 0; border-top: 1px solid \(border); margin: \(hrMargin); }
            a { color: \(linkColor); text-underline-offset: .16em; }
            ::selection { background: \(selectionFill); }
            </style>
            """
        if let range = html.range(of: "</head>", options: .caseInsensitive) {
            return html.replacingCharacters(in: range, with: style + "</head>")
        }
        return style + html
    }

    static func anchorSignature(_ locator: Locator) -> String {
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

    static func javaScriptLiteral(_ value: String?) -> String {
        guard let value,
              let data = try? JSONEncoder().encode(value),
              var literal = String(data: data, encoding: .utf8) else { return "null" }
        literal = literal
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
        return literal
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
}

@MainActor
final class WebPresentationCoordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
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

    func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.add(self, name: Self.selectionHandlerName)
        configuration.userContentController.add(self, name: Self.positionHandlerName)
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Self.initialAnchorSuppressionScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Self.selectionBridge,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Self.positionBridge,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        let schemeHandler = ReadOnlyContentSchemeHandler(rootURL: parent.document.baseURL)
        self.schemeHandler = schemeHandler
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: "onereader-content")
#if os(macOS)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.underPageBackgroundColor = .clear
#else
        let view = RecoveryObservableWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
#endif
        appliedClearSelectionToken = parent.clearSelectionToken
        observeCaptureRequests(for: view)
        return view
    }

    func updateWebView(
        _ view: WKWebView,
        with presentation: ControlledWebPresentation,
        compactMetrics: Bool
    ) {
        parent = presentation
        if appliedClearSelectionToken != presentation.clearSelectionToken {
            appliedClearSelectionToken = presentation.clearSelectionToken
            view.evaluateJavaScript("window.getSelection()?.removeAllRanges();")
        }
        schemeHandler?.updateRootURL(presentation.document.baseURL)
        let renderID = [
            presentation.document.id,
            String(presentation.preferences.fontSize),
            String(Int(presentation.preferences.lineWidth.rounded())),
            String(presentation.preferences.lineSpacing),
            presentation.preferences.theme.rawValue,
            presentation.preferences.fontFamily.rawValue,
            presentation.colorScheme == .dark ? "dark" : "light",
            presentation.document.baseURL?.standardizedFileURL.path ?? "",
        ].joined(separator: ":")
        let anchorID = ControlledWebPresentationSupport.anchorSignature(
            presentation.document.locator
        )
        guard loadedDocumentID != renderID else {
            applyHighlights(in: view)
            applyAnchor(anchorID, in: view)
            return
        }
        loadedDocumentID = renderID
        pendingAnchorID = anchorID
        appliedAnchorID = nil
        appliedHighlightsSignature = nil
        resetCapturedPosition()
        let baseURL = URL(string: "onereader-content://\(presentation.document.locator.snapshotID)/")
        let html = ControlledWebPresentationSupport.styledHTML(
            presentation.document.content ?? "",
            preferences: presentation.preferences,
            colorScheme: presentation.colorScheme,
            compactMetrics: compactMetrics
        )
        view.loadHTMLString(html, baseURL: baseURL)
    }

    func dismantle(_ view: WKWebView) {
        stopObservingCaptureRequests()
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.selectionHandlerName
        )
        view.configuration.userContentController.removeScriptMessageHandler(
            forName: Self.positionHandlerName
        )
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
            if let outlinePath, !outlinePath.isEmpty { self?.lastOutlinePath = outlinePath }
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
        let script = ControlledWebPresentationSupport.anchorScript(for: parent.document.locator)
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
#if os(iOS) && DEBUG
        (webView as? RecoveryObservableWebView)?.refreshDocumentObservation()
#endif
        applyHighlights(in: webView)
        let anchorID = pendingAnchorID
            ?? ControlledWebPresentationSupport.anchorSignature(parent.document.locator)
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
#if os(macOS)
                NSWorkspace.shared.open(url)
#else
                UIApplication.shared.open(url)
#endif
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
            if let outlinePath, !outlinePath.isEmpty { lastOutlinePath = outlinePath }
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

final class ReadOnlyContentSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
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

    nonisolated private static func statusCode(for error: ReadOnlyContentResourceError) -> Int {
        switch error {
        case .invalidPath, .symbolicLink: 403
        case .missingFile: 404
        case .unsupportedMediaType: 415
        case .resourceTooLarge: 413
        case .cancelled: 499
        }
    }

    nonisolated private static func fail(_ task: WKURLSchemeTask, code: Int) {
        task.didFailWithError(NSError(domain: "OneReader.ReadOnlyContent", code: code))
    }
}
