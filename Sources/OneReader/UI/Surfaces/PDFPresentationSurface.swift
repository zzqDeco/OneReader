import PDFKit
import SwiftUI

struct ManagedPDFPresentation {
    typealias Coordinator = PDFPresentationCoordinator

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

    @MainActor
    func makeCoordinator() -> PDFPresentationCoordinator {
        PDFPresentationCoordinator(parent: self)
    }
}

#if os(macOS)
extension ManagedPDFPresentation: NSViewRepresentable {
    func makeNSView(context: Context) -> ReadingPDFView {
        context.coordinator.makePDFView()
    }

    func updateNSView(_ view: ReadingPDFView, context: Context) {
        context.coordinator.updatePDFView(view, with: self)
    }

    static func dismantleNSView(_ view: ReadingPDFView, coordinator: PDFPresentationCoordinator) {
        coordinator.dismantle(view)
    }
}
#else
extension ManagedPDFPresentation: UIViewRepresentable {
    func makeUIView(context: Context) -> ReadingPDFView {
        context.coordinator.makePDFView()
    }

    func updateUIView(_ view: ReadingPDFView, context: Context) {
        context.coordinator.updatePDFView(view, with: self)
    }

    static func dismantleUIView(_ view: ReadingPDFView, coordinator: PDFPresentationCoordinator) {
        coordinator.dismantle(view)
    }
}
#endif

@MainActor
final class PDFPresentationCoordinator: NSObject {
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

    func makePDFView() -> ReadingPDFView {
#if os(macOS)
        let view = ReadingPDFView()
#else
        let view = RecoveryObservablePDFView()
#endif
        view.autoScales = false
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.onHighlightTap = parent.onHighlightTap
#if os(iOS)
        view.installHighlightTapIfNeeded()
#endif
        view.onViewportLayout = { [weak self] view in
            self?.updateZoom(in: view)
        }
        appliedClearSelectionToken = parent.clearSelectionToken
        observe(view)
        return view
    }

    func updatePDFView(_ view: ReadingPDFView, with presentation: ManagedPDFPresentation) {
        parent = presentation
        view.onHighlightTap = presentation.onHighlightTap
        if appliedClearSelectionToken != presentation.clearSelectionToken {
            appliedClearSelectionToken = presentation.clearSelectionToken
            view.clearSelection()
        }
        ocrOverlay.install(
            in: view,
            revision: presentation.ocrRevision,
            selectable: presentation.ocrTextSelectionEnabled,
            locator: presentation.documentLocator,
            onSelection: presentation.onSelectionChange
        )
        if loadedURL != presentation.url {
            view.document = PDFDocument(url: presentation.url)
            loadedURL = presentation.url
            appliedAnchorSignature = nil
            appliedHighlightsSignature = nil
            zoomController.reset()
        }
        let highlightsSignature = InlineHighlightSupport.highlightsSignature(
            for: presentation.highlights,
            documentLocator: presentation.documentLocator
        )
        if appliedHighlightsSignature != highlightsSignature,
           let document = view.document {
            appliedHighlightsSignature = highlightsSignature
            InlineHighlightSupport.applyPDFHighlights(
                presentation.highlights,
                to: document,
                documentLocator: presentation.documentLocator
            )
        }
        updateZoom(in: view)
        positionObserver.refreshScrollObservation()
        let anchorSignature = [
            presentation.documentLocator.stableID,
            presentation.documentLocator.textQuote?.exact ?? "",
            presentation.documentLocator.payload["rect"] ?? "",
        ].joined(separator: ":")
        if appliedAnchorSignature != anchorSignature,
           let page = view.document?.page(at: presentation.pageIndex) {
            isApplyingAnchor = true
            appliedAnchorSignature = anchorSignature
            let documentLocator = presentation.documentLocator
            view.pendingAnchor = { [weak self] view in
                guard let self, self.appliedAnchorSignature == anchorSignature else { return }
                self.applyAnchor(documentLocator, on: page, in: view, signature: anchorSignature)
            }
            view.schedulePendingAnchor()
        }
    }

    private func applyAnchor(
        _ documentLocator: Locator,
        on page: PDFPage,
        in view: PDFView,
        signature: String
    ) {
#if os(macOS)
        var restoredViewport = false
        if PDFViewportAnchor.restore(in: view, page: page, locator: documentLocator) {
            restoredViewport = true
        } else if let anchor = PDFPageRectAnchor.parse(documentLocator.payload["rect"]),
                  let rect = anchor.clipped(to: page.bounds(for: .mediaBox)) {
            selectMatchedRect(rect, on: page, in: view, expectedQuote: documentLocator.textQuote?.exact)
            view.go(to: rect, on: page)
        } else if let exact = documentLocator.textQuote?.exact,
                  let pageText = page.string,
                  let range = pageText.range(of: exact),
                  let selection = page.selection(for: NSRange(range, in: pageText)) {
            view.setCurrentSelection(selection, animate: false)
            view.go(to: selection)
        } else {
            view.go(to: page)
        }
        if !restoredViewport {
            zoomController.refitAfterNavigation(to: page, in: view)
        }
#else
        var pageStart = false
        var restoringViewport = false
        if let point = PDFViewportAnchor.point(
            in: documentLocator,
            pageBounds: page.bounds(for: view.displayBox)
        ) {
            view.go(to: PDFDestination(page: page, at: point))
            restoringViewport = true
        } else if let anchor = PDFPageRectAnchor.parse(documentLocator.payload["rect"]),
                  let rect = anchor.clipped(to: page.bounds(for: .mediaBox)) {
            selectMatchedRect(rect, on: page, in: view, expectedQuote: documentLocator.textQuote?.exact)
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
        zoomController.refitAfterNavigation(to: page, in: view)
        if pageStart || restoringViewport {
            view.layoutDocumentView()
            zoomController.alignHorizontally(page, in: view, onlyIfFitting: !pageStart)
        }
#endif
        updateZoom(in: view)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.appliedAnchorSignature == signature else { return }
            self.isApplyingAnchor = false
            self.positionObserver.refreshScrollObservation()
            self.positionObserver.captureImmediately()
        }
    }

    private func selectMatchedRect(
        _ rect: CGRect,
        on page: PDFPage,
        in view: PDFView,
        expectedQuote: String?
    ) {
        guard let selection = page.selection(for: rect) else { return }
        if let expectedQuote {
            if selection.string?.contains(expectedQuote) == true {
                view.setCurrentSelection(selection, animate: false)
            }
        } else {
            view.setCurrentSelection(selection, animate: false)
        }
    }

    func dismantle(_ view: ReadingPDFView) {
        view.pendingAnchor = nil
        view.onViewportLayout = nil
        stopZoomPublication()
        positionObserver.captureForDismantle()
        positionObserver.stop()
    }

    func updateZoom(in view: PDFView) {
        zoomController.update(
            view,
            defaultScale: parent.scale,
            request: parent.zoomRequest,
            pageIndex: parent.pageIndex
        )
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
        let pageIndex = document.index(for: page)
        let rect = selection.bounds(for: page)
        parent.onSelectionChange(
            NativePDFSelectionAnchor.selection(
                base: parent.documentLocator,
                pageIndex: pageIndex,
                rectangle: rect,
                text: selected
            )
        )
    }
}
