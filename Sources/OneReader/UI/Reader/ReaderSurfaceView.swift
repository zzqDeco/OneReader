#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

struct ReaderSurfaceView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.readingPositionCaptureTargetID) private var captureTargetID
    @State private var pdfZoomRequest: PDFZoomRequest?
    @State private var pdfZoomRequestToken: UUID?
    @State private var pdfZoomFactor = 1.0
    @State private var isAppearancePresented = false
    @State private var pendingBilingualAfterAppearanceDismiss = false

    let onShowNavigation: (() -> Void)?
    let onShowAssistance: (() -> Void)?

    init(
        onShowNavigation: (() -> Void)? = nil,
        onShowAssistance: (() -> Void)? = nil
    ) {
        self.onShowNavigation = onShowNavigation
        self.onShowAssistance = onShowAssistance
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.isAnnotationPreview {
                ReaderNoticeBanner(
                    tone: .brand,
                    title: "正在查看旧版原文 · 不会覆盖当前阅读进度",
                    systemImage: "clock.arrow.circlepath"
                ) {
                    Button(action: model.exitHistoricalPreview) {
                        ReaderActionLabel(title: "切回最新版继续读", systemImage: "arrow.clockwise")
                    }
                    .font(DS.Typography.Chrome.caption)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    if model.historicalPreviewOrigin == .notesCenter {
                        Button(action: model.openNotesCenter) {
                            ReaderActionLabel(title: "返回笔记中心", systemImage: "arrow.uturn.backward")
                        }
                        .font(DS.Typography.Chrome.caption)
                    }
                }
            } else if model.syncPinnedSnapshotID != nil {
                ReaderNoticeBanner(
                    tone: .neutral,
                    title: "新版本内容正在后台同步，下载完成后将自动切换",
                    systemImage: "icloud.and.arrow.down"
                )
            }
            if !usesCompactLayout {
                ReaderSurfaceHeaderView(
                    pdfZoomFactor: pdfZoomFactor,
                    supportsProseTypography: supportsProseTypography,
                    usesCompactLayout: usesCompactLayout,
                    isAppearancePresented: $isAppearancePresented,
                    onRequestPDFZoom: requestPDFZoom
                )
                Divider()
            }
            if model.isReaderFindPresented {
                ReaderFindBar()
            }
            presentation
#if DEBUG && os(iOS)
            if ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_RECOVERY_ID"] != nil {
                ReadingPositionPersistenceReceipt(state: model.readingPositionDisplayState)
            }
#endif
            if !usesCompactLayout {
                Divider()
                ReaderSurfaceFooterView(highlightHelp: highlightHelp)
            }
        }
        .background(DS.Color.Chrome.paper)
        .navigationTitle(model.presentationDocument?.title ?? model.selectedSpace?.title ?? "OneReader")
        .sheet(isPresented: $model.isOCRPanelPresented) {
            OCRReaderPanel(controller: model.ocrController).environmentObject(model)
        }
        .sheet(item: $model.editingAnnotationEntry) { entry in
            if let notesCenter = model.notesCenter {
                NotesAnnotationEditor(entry: entry, model: notesCenter)
            }
        }
#if os(iOS)
        .sheet(
            isPresented: Binding(
                get: { usesCompactLayout && isAppearancePresented },
                set: { isAppearancePresented = $0 }
            ),
            onDismiss: {
                if pendingBilingualAfterAppearanceDismiss {
                    pendingBilingualAfterAppearanceDismiss = false
                    model.openBilingualReading(useSelection: false)
                }
            }
        ) {
            NavigationStack {
                ReaderAppearancePanel(
                    showsLineWidth: false,
                    showsTypography: supportsProseTypography,
                    onOpenBilingualReading: {
                        pendingBilingualAfterAppearanceDismiss = true
                        isAppearancePresented = false
                    }
                )
                .environmentObject(model)
                .navigationTitle("阅读外观")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { isAppearancePresented = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if usesCompactLayout {
                VStack(spacing: 0) {
                    if model.presentationDocument?.surface == .pdfKit {
                        ReaderSurfacePDFZoomControls(
                            zoomFactor: pdfZoomFactor,
                            onAction: requestPDFZoom
                        )
                        .padding(.horizontal, DS.Space.sm)
                        .padding(.vertical, DS.Space.xxs)
                        .background(.bar)
                        .overlay(alignment: .top) { Divider() }
                    }
                    ReaderSurfaceCompactFooterBar(
                        onShowNavigation: onShowNavigation,
                        onShowAssistance: onShowAssistance,
                        onShowAppearance: { isAppearancePresented = true }
                    )
                }
            }
        }
#endif
        .onChange(of: model.currentPresentationToken) { _, _ in
            pdfZoomRequest = nil
            pdfZoomRequestToken = nil
            pdfZoomFactor = 1
        }
        .onChange(of: model.externalPDFZoomRequest?.id) { _, _ in
            guard let request = model.externalPDFZoomRequest,
                  model.presentationDocument?.surface == .pdfKit else { return }
            requestPDFZoom(request.action)
        }
    }

    @ViewBuilder
    private var presentation: some View {
        switch model.presentationState {
        case .empty:
            ThemedCanvasPlaceholder(theme: model.preferences.theme) {
                ReaderStatePlaceholder(
                    mode: .empty(
                        title: "选择可阅读内容",
                        systemImage: "book.pages",
                        detail: "从左侧目录或来源列表选择内容。"
                    )
                )
            }
        case .loading:
            ThemedCanvasPlaceholder(theme: model.preferences.theme) {
                ReaderStatePlaceholder(mode: .loading(title: "正在准备基础阅读视图…"))
            }
        case .unavailable(let message):
            ThemedCanvasPlaceholder(theme: model.preferences.theme) {
                ReaderStatePlaceholder(
                    mode: .empty(
                        title: "无法呈现当前内容",
                        systemImage: "doc.questionmark",
                        detail: message
                    )
                )
            }
        case .ready(let document):
            let appModel = model
            let activeCaptureTargetID = captureTargetID
            let presentationToken = appModel.currentPresentationToken
            AdapterPresentationView(
                document: document,
                captureTargetID: activeCaptureTargetID,
                preferences: appModel.preferences,
                onSelectionChange: { selection in
                    guard appModel.currentPresentationToken == presentationToken,
                          appModel.isActiveReadingPositionCaptureTarget(activeCaptureTargetID) else {
                        return
                    }
                    appModel.currentSelection = selection
                },
                onPositionChange: { update in
                    guard appModel.isActiveReadingPositionCaptureTarget(activeCaptureTargetID) else {
                        return
                    }
                    appModel.updateReadingPosition(
                        update,
                        presentationToken: presentationToken
                    )
                },
                pdfZoomRequest: pdfZoomRequestToken == presentationToken ? pdfZoomRequest : nil,
                onPDFZoomChange: { zoom in
                    guard appModel.currentPresentationToken == presentationToken,
                          zoom.isFinite else { return }
                    pdfZoomFactor = zoom
                },
                ocrRevision: appModel.ocrDisplayRevision,
                ocrTextSelectionEnabled: appModel.ocrTextSelectionEnabled,
                highlights: appModel.currentSourceHighlights,
                clearSelectionToken: appModel.clearSelectionRequestID,
                onHighlightTap: { highlightID in
                    guard appModel.currentPresentationToken == presentationToken else { return }
                    appModel.activeHighlightID = highlightID
                },
                onOpenLink: { url in
                    guard appModel.currentPresentationToken == presentationToken else { return }
                    appModel.openPresentationLink(url, from: document.locator)
                }
            )
            .id(presentationToken)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if let selection = model.currentSelection,
                   !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ReaderContextualSelectionBar(
                        selection: selection,
                        highlightHelp: highlightHelp
                    )
                    .padding(.horizontal, DS.Space.md)
                    .padding(.bottom, DS.Space.sm + 2)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let highlight = model.activeHighlightAnnotation {
                    ReaderActiveHighlightBar(highlight: highlight)
                        .padding(.horizontal, DS.Space.md)
                        .padding(.bottom, DS.Space.sm + 2)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }

    private func requestPDFZoom(_ action: PDFZoomAction) {
        pdfZoomRequestToken = model.currentPresentationToken
        pdfZoomRequest = PDFZoomRequest(action: action)
    }

    private var supportsProseTypography: Bool {
        switch model.presentationDocument?.surface {
        case .nativeMarkdown, .nativeText, .nativeCode, .sanitizedWeb, nil: true
        case .pdfKit, .nativeImage, .quickLook: false
        }
    }

    private var highlightHelp: String {
        if model.presentationDocument?.surface == .quickLook {
            return "系统预览只支持来源级书签和笔记"
        }
        if model.currentSelection == nil { return "先在正文中选择文本" }
        return "保存可在版本变化后重新定位的高亮"
    }

    private var usesCompactLayout: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }
}

private struct ThemedCanvasPlaceholder<Content: View>: View {
    @Environment(\.colorScheme) private var environmentColorScheme
    let theme: ReaderThemePreference
    @ViewBuilder let content: Content

    var body: some View {
        let resolvedScheme = DS.Color.CanvasPalette.preferredColorScheme(for: theme)
            ?? environmentColorScheme
        content
            .background(DS.Color.CanvasPalette.surfaceBackground(for: theme))
            .environment(\.colorScheme, resolvedScheme)
    }
}
