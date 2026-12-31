#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

struct ReaderSurfaceHeaderView: View {
    @EnvironmentObject private var model: AppModel
    let pdfZoomFactor: Double
    let supportsProseTypography: Bool
    let usesCompactLayout: Bool
    @Binding var isAppearancePresented: Bool
    let onRequestPDFZoom: (PDFZoomAction) -> Void

    var body: some View {
        ReaderSurfaceAdaptiveActions(minimumHorizontalWidth: 520, horizontalSpacing: DS.Space.md) {
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(model.presentationDocument?.title ?? model.selectedSource?.displayName ?? "选择一个来源")
                    .font(DS.Typography.Chrome.sectionTitle)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    if let document = model.presentationDocument {
                        Text(document.surface.displayName)
                    }
                    if let limitation = model.presentationDescriptor?.limitation {
                        Label(limitation, systemImage: "info.circle")
                            .help(limitation)
                    }
                }
                .font(DS.Typography.Chrome.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ReaderSurfaceAdaptiveActions(horizontalSpacing: DS.Space.sm) {
                if model.presentationDocument?.surface == .pdfKit {
#if os(macOS)
                    ReaderSurfacePDFZoomControls(
                        zoomFactor: pdfZoomFactor,
                        controlHeight: DS.Metrics.actionHeight,
                        onAction: onRequestPDFZoom
                    )
#else
                    ReaderSurfacePDFZoomControls(
                        zoomFactor: pdfZoomFactor,
                        onAction: onRequestPDFZoom
                    )
#endif
                }
                appearanceActions
            }
        }
        .padding(.horizontal, DS.Space.md)
        .padding(.vertical, DS.Space.sm)
        .tint(DS.Color.Chrome.brand)
        .background(DS.Color.Chrome.raised)
    }

    private var appearanceActions: some View {
        HStack(spacing: DS.Space.xs) {
            if model.canSearchCurrentPresentation {
                Button {
                    if model.isReaderFindPresented {
                        model.dismissReaderFind()
                    } else {
                        model.presentReaderFind()
                    }
                } label: {
                    Label("查找", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: DS.Metrics.actionHeight, minHeight: DS.Metrics.actionHeight)
                        .contentShape(Rectangle())
                }
                .help("在当前材料中查找 (⌘F)")
                .accessibilityLabel("在当前材料中查找")
                .accessibilityIdentifier("reader-find-button")
            }
            if model.canUseLocalOCR {
                Button { model.showLocalOCR() } label: {
                    Label("识别文字", systemImage: "text.viewfinder")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: DS.Metrics.actionHeight, minHeight: DS.Metrics.actionHeight)
                        .contentShape(Rectangle())
                }
                .help("在本机识别文字")
                .accessibilityLabel("在本机识别文字")
                .accessibilityIdentifier("reader-ocr")
            }
            if model.canOpenOriginalSource {
                Button {
                    model.openOriginalSource()
                } label: {
                    Label("打开原始来源", systemImage: "arrow.up.right.square")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: DS.Metrics.actionHeight, minHeight: DS.Metrics.actionHeight)
                        .contentShape(Rectangle())
                }
                .help("明确在外部应用中打开原始来源")
                .accessibilityLabel("打开原始来源")
            }
            Button {
                isAppearancePresented.toggle()
            } label: {
                Label("阅读外观", systemImage: "textformat.size")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: DS.Metrics.actionHeight, minHeight: DS.Metrics.actionHeight)
                    .contentShape(Rectangle())
            }
            .popover(
                isPresented: Binding(
                    get: { !usesCompactLayout && isAppearancePresented },
                    set: { isAppearancePresented = $0 }
                ),
                arrowEdge: .top
            ) {
                ReaderAppearancePanel(
                    showsLineWidth: true,
                    showsTypography: supportsProseTypography,
                    onOpenBilingualReading: {
                        isAppearancePresented = false
                        model.openBilingualReading(useSelection: false)
                    }
                )
                .environmentObject(model)
                .frame(width: 320)
            }
            .accessibilityLabel("阅读外观")
            .help("阅读外观")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .accessibilityElement(children: .contain)
    }
}

struct ReaderSurfaceFooterView: View {
    @EnvironmentObject private var model: AppModel
    let highlightHelp: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            ReaderSurfaceFooterLayout(positionState: model.readingPositionDisplayState, navigation: {
                navigationActions
            }, actions: {
                ReaderSurfaceAdaptiveActions(horizontalSpacing: DS.Space.sm) {
                    if let unitID = model.currentProgress.currentUnitID {
                        Button {
                            model.markReadingUnitComplete(unitID)
                        } label: {
                            ReaderActionLabel(
                                title: model.currentProgress.state(for: unitID) == .completed
                                    ? "当前单元已完成"
                                    : "完成当前单元",
                                systemImage: model.currentProgress.state(for: unitID) == .completed
                                    ? "checkmark.circle.fill"
                                    : "checkmark.circle"
                            )
                        }
                        .disabled(model.currentProgress.state(for: unitID) == .completed)
                        .accessibilityLabel("完成当前阅读单元")
                        .accessibilityIdentifier("reader-complete-unit")
                    }
                    annotationActions
                }
            })
        }
        .padding(.horizontal, DS.Space.md)
        .padding(.vertical, DS.Space.xs)
        .controlSize(.small)
        .tint(DS.Color.Chrome.brand)
        .background(.bar)
        .accessibilityIdentifier("reader-footer")
    }

    private var navigationActions: some View {
        ReaderSurfaceAdaptiveActions(horizontalSpacing: DS.Space.sm) {
            Button {
                model.selectPreviousNode()
            } label: {
                ReaderActionLabel(title: "上一项", systemImage: "chevron.left")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一项")
            .accessibilityIdentifier("reader-previous")
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled(!model.canSelectPreviousNode)

            Button {
                model.selectNextNode()
            } label: {
                ReaderActionLabel(title: "下一项", systemImage: "chevron.right")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下一项")
            .accessibilityIdentifier("reader-next")
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(!model.canSelectNextNode)
        }
    }

    private var annotationActions: some View {
        ReaderSurfaceAdaptiveActions(horizontalSpacing: DS.Space.xs) {
            Button {
                model.addBookmark()
            } label: {
                ReaderActionLabel(title: "书签", systemImage: "bookmark")
            }
            .accessibilityLabel("添加书签")
            .accessibilityIdentifier("reader-bookmark")
            .disabled(model.presentationDocument == nil)

            Button {
                model.addHighlight()
                model.clearActiveSelection()
            } label: {
                ReaderActionLabel(title: "高亮", systemImage: "highlighter")
            }
            .accessibilityLabel("高亮所选文本")
            .accessibilityIdentifier("reader-highlight")
            .disabled(!model.canCreateHighlight)
            .help(highlightHelp)

            Button {
                model.inspectorTab = .annotations
                model.isInspectorPresented = true
            } label: {
                ReaderActionLabel(title: "笔记", systemImage: "note.text.badge.plus")
            }
            .accessibilityLabel("添加笔记")
            .accessibilityIdentifier("reader-add-note")
            .disabled(model.presentationDocument == nil)
            .help("编写带当前位置的笔记")
        }
        .buttonStyle(.bordered)
    }
}

#if os(iOS)
struct ReaderSurfaceCompactFooterBar: View {
    @EnvironmentObject private var model: AppModel
    let onShowNavigation: (() -> Void)?
    let onShowAssistance: (() -> Void)?
    let onShowAppearance: () -> Void

    var body: some View {
        ReaderSurfaceCompactBar {
            ReaderSurfaceCompactAction(title: "目录", systemImage: "list.bullet") {
                onShowNavigation?()
            }
            ReaderSurfaceCompactAction(
                title: "上一项",
                systemImage: "chevron.left",
                isDisabled: !model.canSelectPreviousNode
            ) {
                model.selectPreviousNode()
            }
            ReaderSurfaceCompactAction(
                title: "下一项",
                systemImage: "chevron.right",
                isDisabled: !model.canSelectNextNode
            ) {
                model.selectNextNode()
            }
            ReaderSurfaceCompactAction(title: "外观", systemImage: "textformat.size") {
                onShowAppearance()
            }
            .accessibilityIdentifier("reader-appearance")
            if model.canSearchCurrentPresentation {
                ReaderSurfaceCompactAction(title: "查找", systemImage: "magnifyingglass") {
                    if model.isReaderFindPresented {
                        model.dismissReaderFind()
                    } else {
                        model.presentReaderFind()
                    }
                }
                .accessibilityIdentifier("reader-find-button")
            }
            ReaderSurfaceCompactAction(title: "笔记", systemImage: "note.text") {
                onShowAssistance?()
            }
            if model.canUseLocalOCR {
                ReaderSurfaceCompactAction(title: "识别", systemImage: "text.viewfinder") {
                    model.showLocalOCR()
                }
                .accessibilityIdentifier("reader-ocr")
            }
        }
    }
}
#endif

struct ReaderContextualSelectionBar: View {
    @EnvironmentObject private var model: AppModel
    let selection: ReaderSelection
    let highlightHelp: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            actions
            ScrollView(.horizontal, showsIndicators: false) {
                actions
            }
        }
        .readerFloatingBar()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader-selection-bar")
    }

    private var actions: some View {
        HStack(spacing: DS.Space.xs + 2) {
            if model.canCreateHighlight {
                HighlightSwatchPicker(
                    selectedColor: model.preferences.defaultHighlightColor,
                    size: .compact
                ) { color in
                    model.addHighlight(color: color)
                    model.clearActiveSelection()
                }

                Divider()
                    .frame(height: 14)
            }

            Button {
                model.addHighlight()
                model.clearActiveSelection()
            } label: {
                Label("高亮", systemImage: "highlighter")
                    .font(.callout.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.canCreateHighlight ? DS.Color.Chrome.warning : .secondary)
            .disabled(!model.canCreateHighlight)
            .help(highlightHelp)
            .accessibilityLabel("高亮")
            .accessibilityIdentifier("reader-selection-highlight-button")

            Divider()
                .frame(height: 14)

            Button {
                ReaderPasteboardHelper.copy(selection.text)
                model.clearActiveSelection()
            } label: {
                Label("复制", systemImage: "doc.on.doc")
                    .font(.callout.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .help("复制所选文本")
            .accessibilityLabel("复制所选文本")
            .accessibilityIdentifier("reader-selection-copy-button")

            Divider()
                .frame(height: 14)

            Button {
                model.inspectorTab = .annotations
                model.isInspectorPresented = true
            } label: {
                Label("记笔记", systemImage: "note.text.badge.plus")
                    .font(.callout.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(DS.Color.Chrome.brand)
            .help("编写带当前选区的笔记")
            .accessibilityLabel("记笔记")
            .accessibilityIdentifier("reader-selection-note-button")

            if model.canTranslateCurrentPresentation {
                Divider()
                    .frame(height: 14)

                Button {
                    model.openBilingualReading(useSelection: true)
                } label: {
                    Label("译此段", systemImage: "character.book.closed")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(DS.Color.Chrome.brand)
                .help("在双语面板加载当前选区")
                .accessibilityLabel("译此段")
                .accessibilityIdentifier("reader-selection-translate-button")
            }

            if model.spaceSupportsAgentEvidence {
                Divider()
                    .frame(height: 14)

                Button {
                    model.askAboutCurrentSelection()
                } label: {
                    Label("问此段", systemImage: "text.bubble")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(DS.Color.Chrome.brand)
                .help("围绕当前选区发起带证据的提问")
                .accessibilityLabel("问此段")
                .accessibilityIdentifier("reader-selection-ask-button")
            }

            Divider()
                .frame(height: 14)

            Button {
                model.clearActiveSelection()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("清除选区")
            .accessibilityLabel("清除选区")
            .accessibilityIdentifier("reader-selection-dismiss-button")
        }
    }
}

struct ReaderActiveHighlightBar: View {
    @EnvironmentObject private var model: AppModel
    let highlight: Annotation

    var body: some View {
        let currentColor = HighlightColor.resolved(from: highlight.color)
        let copyText = highlight.selectedText ?? highlight.note ?? ""
        return HStack(spacing: DS.Space.xs + 2) {
            HighlightSwatchPicker(
                selectedColor: currentColor,
                size: .compact
            ) { color in
                model.updateAnnotationColor(highlight.id, color: color)
            }

            Divider()
                .frame(height: 14)

            Button {
                model.beginEditingAnnotation(highlight)
            } label: {
                Label(
                    highlight.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? "改笔记" : "加笔记",
                    systemImage: "note.text"
                )
                .font(.callout.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(DS.Color.Chrome.brand)
            .accessibilityLabel("编辑高亮笔记")

            if !copyText.isEmpty {
                Divider()
                    .frame(height: 14)

                Button {
                    ReaderPasteboardHelper.copy(copyText)
                    model.activeHighlightID = nil
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel("复制高亮摘录")
            }

            Divider()
                .frame(height: 14)

            Button(role: .destructive) {
                model.deleteAnnotation(highlight)
                model.activeHighlightID = nil
            } label: {
                Label("删除", systemImage: "trash")
                    .font(.callout.weight(.medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(DS.Color.Chrome.destructive)
            .accessibilityLabel("删除高亮")

            Divider()
                .frame(height: 14)

            Button {
                model.activeHighlightID = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭高亮操作栏")
        }
        .readerFloatingBar()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader-highlight-bar")
    }
}

/// The source callbacks stay in ReaderSurfaceView; this container owns only
/// chrome layout. Live position remains observed by the small badge alone.
struct ReaderSurfaceFooterLayout<Navigation: View, Actions: View>: View {
    let positionState: ReadingPositionDisplayState
    @ViewBuilder let navigation: Navigation
    @ViewBuilder let actions: Actions

    var body: some View {
        ReaderSurfaceAdaptiveActions(
            flexibleSubviewIndex: 0,
            minimumFlexibleWidth: 160,
            horizontalSpacing: DS.Space.md
        ) {
            ReaderSurfaceAdaptiveActions(flexibleSubviewIndex: 1, horizontalSpacing: DS.Space.sm) {
                navigation
                    .layoutPriority(1)
                ReadingPositionBadge(state: positionState)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
    }
}

/// Keep live position text out of the whole reader's observation boundary.
struct ReadingPositionBadge: View {
    @ObservedObject var state: ReadingPositionDisplayState

    var body: some View {
        if let position = state.positionDescription {
            Label("已记录 · \(position)", systemImage: "bookmark.circle")
                .labelStyle(.titleAndIcon)
                .font(DS.Typography.Chrome.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("阅读位置已记录，\(position)")
        }
    }
}

#if DEBUG && os(iOS)
/// Observe only successful saves, without invalidating the PDF/reader surface.
struct ReadingPositionPersistenceReceipt: View {
    @ObservedObject var state: ReadingPositionDisplayState

    var body: some View {
        Text("Recovery test")
            .font(.system(size: 8))
            .accessibilityIdentifier("reader-persisted-position")
            .accessibilityValue(AppModel.recoveryUITestPersistenceMetrics(for: state.durablePosition))
    }
}
#endif

extension PresentationSurface {
    var displayName: String {
        switch self {
        case .pdfKit: "PDF"
        case .nativeImage: "图像"
        case .nativeMarkdown: "富文本"
        case .nativeText: "纯文本"
        case .nativeCode: "代码"
        case .sanitizedWeb: "网页"
        case .quickLook: "系统预览"
        }
    }
}

private enum ReaderPasteboardHelper {
    static func copy(_ value: String) {
#if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
#else
        UIPasteboard.general.string = value
#endif
    }
}
