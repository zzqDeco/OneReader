import SwiftUI

struct PresentationSurfaceDescriptor: Identifiable, Hashable, Sendable {
    let id: PresentationSurface
    let supportsTextSelection: Bool
    let supportsStructuredHighlight: Bool
    let supportsFind: Bool
    let limitation: String?
}

struct PresentationRegistry: Sendable {
    static let standard = PresentationRegistry(descriptors: [
        PresentationSurfaceDescriptor(
            id: .nativeImage,
            supportsTextSelection: true,
            supportsStructuredHighlight: true,
            supportsFind: true,
            limitation: "文字选择和搜索需先在本机识别"
        ),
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
                OCRImagePresentation(
                    document: document,
                    revision: ocrRevision,
                    selectable: ocrTextSelectionEnabled,
                    onSelection: onSelectionChange,
                    onPosition: onPositionChange,
                    captureTargetID: captureTargetID
                )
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
