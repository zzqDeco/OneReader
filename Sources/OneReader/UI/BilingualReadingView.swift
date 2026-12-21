import SwiftUI

struct BilingualReadingView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var controller: BilingualReadingModel
#if os(macOS)
    @Environment(\.openSettings) private var openSettings
#else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    @State private var annotationCandidate: TranslationSegment?
    @State private var isUserScrolling = false

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            bilingualContent
            Divider()
            footer
        }
        .accessibilityIdentifier("bilingual-reading-view")
        .alert("先定位并确认原文", isPresented: Binding(
            get: { annotationCandidate != nil },
            set: { if !$0 { annotationCandidate = nil } }
        )) {
            Button("定位原文并打开标注") {
                if let segment = annotationCandidate {
                    model.returnToBilingualOriginal(segment, prepareAnnotation: true)
                }
                annotationCandidate = nil
            }
            Button("取消", role: .cancel) { annotationCandidate = nil }
        } message: {
            Text("标注只能绑定原文。确认后请检查原文选区，再选择高亮或保存笔记；译文偏移不会被写入原文位置。")
        }
    }

    @ViewBuilder
    private var bilingualContent: some View {
        let scroll = ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if controller.rows.isEmpty {
                        emptyStateView
                    }
                    ForEach(controller.rows) { row in
                        segmentRow(row)
                            .id(row.id)
                            .background(GeometryReader { geometry in
                                Color.clear.preference(
                                    key: BilingualPositionKey.self,
                                    value: [row.id: geometry.frame(in: .named("bilingual-scroll")).minY]
                                )
                            })
                    }
                }
                .padding(14)
            }
            .coordinateSpace(name: "bilingual-scroll")
            .onScrollPhaseChange { _, phase in
                isUserScrolling = phase == .interacting || phase == .decelerating
            }
            .onPreferenceChange(BilingualPositionKey.self) { positions in
                guard isUserScrolling,
                      let id = positions.min(by: { abs($0.value) < abs($1.value) })?.key,
                      let row = controller.rows.first(where: { $0.id == id }) else { return }
                // Only real user scrolling saves a source anchor, never a translated offset.
                model.updateBilingualReadingPosition(row.segment.locator)
            }
            .onChange(of: controller.rows.map(\.id)) { _, _ in
                guard let locator = model.currentPositionLocator,
                      let id = BilingualAnchorResolver.segmentID(
                          for: locator,
                          among: controller.rows.map(\.segment)
                      ) else { return }
                proxy.scrollTo(id, anchor: .top)
            }
            .onChange(of: model.currentPositionLocator?.stableID) { _, _ in
                guard controller.followsSource, !isUserScrolling,
                      let locator = model.currentPositionLocator,
                      let id = BilingualAnchorResolver.segmentID(
                          for: locator,
                          among: controller.rows.map(\.segment)
                      ) else { return }
                proxy.scrollTo(id, anchor: .top)
            }
        }
        .background(contentBackgroundColor)

        if let forcedColorScheme {
            scroll.environment(\.colorScheme, forcedColorScheme)
        } else {
            scroll
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if model.presentationDocument?.surface == .nativeCode {
            ContentUnavailableView(
                "代码视图不启用自然语言双语翻译",
                systemImage: "chevron.left.forwardslash.chevron.right",
                description: Text("代码文件保持原始语法与行号证据；可切换至文档、网页、EPUB 或 PDF 章节使用双语对照。")
            )
        } else if model.presentationDocument?.surface == .quickLook {
            ContentUnavailableView(
                "预览视图无结构化正文",
                systemImage: "eye",
                description: Text("当前格式通过系统快速预览展示，暂不支持段落级原文锚定翻译。")
            )
        } else {
            ContentUnavailableView {
                Label("双语对照", systemImage: "character.book.closed")
            } description: {
                Text("按需加载当前选区或章节进行段落级对照；不会自动翻译整本书。扫描件需先完成本地 OCR。")
            } actions: {
                HStack(spacing: 10) {
                    Button("加载当前章节 / 页") {
                        model.prepareBilingualReading(useSelection: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canTranslateCurrentPresentation || controller.isBusy)

                    if model.currentSelection != nil {
                        Button("加载当前选区") {
                            model.prepareBilingualReading(useSelection: true)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!model.canTranslateCurrentPresentation || controller.isBusy)
                    }
                }
                if needsProviderConfiguration {
                    Button("配置翻译模型…") {
                        openProviderSettings()
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                    .accessibilityIdentifier("bilingual-configure-provider-button")
                }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button("当前章节 / 页") { model.prepareBilingualReading(useSelection: false) }
                    .disabled(!model.canTranslateCurrentPresentation || controller.isBusy)
                    .accessibilityLabel("加载当前章节或页面进行双语对照")
                    .accessibilityIdentifier("bilingual-load-chapter-button")
                Button("选中片段") { model.prepareBilingualReading(useSelection: true) }
                    .disabled(!model.canTranslateCurrentPresentation || model.currentSelection == nil || controller.isBusy)
                    .accessibilityLabel("加载当前选中片段进行双语对照")
                    .accessibilityIdentifier("bilingual-load-selection-button")
            }
            ViewThatFits(in: .horizontal) {
                HStack { sourcePicker; targetPicker }
                VStack(alignment: .leading) { sourcePicker; targetPicker }
            }
            if let suggestion = controller.sourceLanguageSuggestion {
                Text(suggestion).font(.caption2).foregroundStyle(.secondary)
            }
            Picker("对照显示方式", selection: $controller.layout) {
                ForEach(BilingualLayout.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("跟随原文位置（不自动生成）", isOn: $controller.followsSource)
                .font(.caption)
        }
        .controlSize(.small)
        .padding(12)
    }

    private var sourcePicker: some View {
        Picker("原文", selection: $controller.sourceLanguage) {
            ForEach(TranslationLanguage.allCases) { Text($0.title).tag($0) }
        }
    }

    private var targetPicker: some View {
        Picker("译为", selection: $controller.targetLanguage) {
            ForEach(TranslationLanguage.allCases.filter { $0 != .automatic }) { Text($0.title).tag($0) }
        }
    }

    private func segmentRow(_ row: BilingualRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("第 \(row.segment.order + 1) 段 · \(row.state.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button { model.returnToBilingualOriginal(row.segment) } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.plain)
                .help("返回原文对应段落")
                .accessibilityLabel("返回第 \(row.segment.order + 1) 段原文")
            }

            switch controller.layout {
            case .original:
                originalColumn(row)
            case .translation:
                translationColumn(row, showsVerbatimFallback: true)
            case .interleaved:
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        originalColumn(row)
                            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
                        Divider()
                        translationColumn(row, showsVerbatimFallback: false)
                            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        originalColumn(row)
                        Divider()
                        translationColumn(row, showsVerbatimFallback: false)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.separator.opacity(0.32), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func originalColumn(_ row: BilingualRow) -> some View {
        Text(row.segment.originalText)
            .font(proseFont)
            .lineSpacing(model.preferences.lineSpacing)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func translationColumn(_ row: BilingualRow, showsVerbatimFallback: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if row.segment.isVerbatim {
                if showsVerbatimFallback {
                    Text(row.segment.originalText)
                        .font(.system(size: max(12, model.preferences.fontSize - 1), design: .monospaced))
                        .lineSpacing(model.preferences.lineSpacing)
                        .textSelection(.enabled)
                } else {
                    Text("代码或公式片段已按原文保留")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let cached = row.cached {
                Text(cached.translatedText)
                    .font(proseFont)
                    .lineSpacing(model.preferences.lineSpacing)
                    .textSelection(.enabled)
                Text("机器生成 · \(cached.settings.providerName) / \(cached.settings.modelID) · \(cached.generatedAt.formatted(date: .abbreviated, time: .shortened)) · v\(cached.promptVersion)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("在对应原文上标注…") { annotationCandidate = row.segment }
                    .font(.caption)
                    .accessibilityLabel("在第 \(row.segment.order + 1) 段原文上创建标注")
            } else if row.state == .working {
                ProgressView("正在生成")
                    .font(.caption)
            } else {
                Text(row.state.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(controller.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if !controller.rows.isEmpty {
                ProgressView(value: Double(controller.completedCount), total: Double(controller.rows.count))
                    .accessibilityLabel("已完成 \(controller.completedCount)，共 \(controller.rows.count) 段")
                Text("预计发送：\(controller.remainingCount) 段 / \(controller.sendCharacterCount) 字符 · \(controller.settings?.providerName ?? "未配置模型")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if controller.pendingDisclosureRunID != nil {
                    Text("仅用于翻译所列原文；不包含笔记、其他来源或历史问答。")
                        .font(.caption)
                    HStack(spacing: 8) {
                        Button("确认外发并翻译") { controller.confirmRemoteDisclosure() }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("bilingual-confirm-disclosure-button")
                        Button("拒绝外发") { controller.cancel() }
                    }
                } else {
                    HStack(spacing: 8) {
                        Button(controller.completedCount > 0 ? "翻译缺失段落" : "翻译") { controller.translate() }
                            .buttonStyle(.borderedProminent)
                            .disabled(controller.isBusy || controller.settings == nil || controller.remainingCount == 0)
                            .accessibilityIdentifier("bilingual-translate-button")
                        if needsProviderConfiguration {
                            Button("配置模型…") { openProviderSettings() }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("bilingual-configure-provider-button")
                        }
                        Button("取消") { controller.cancel() }
                            .disabled(!controller.isBusy)
                        Menu {
                            Button("删除当前译文缓存", role: .destructive) { controller.deleteCurrentCache() }
                            Button("重新翻译") { controller.deleteCurrentCache(retranslate: true) }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("译文缓存操作")
                        .disabled(controller.isBusy || controller.settings == nil)
                    }
                }
                Text("机器译文不是原文证据；请核对术语、数字和否定。离线无缓存时原文仍可阅读。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private var needsProviderConfiguration: Bool {
        model.activeProvider == nil && model.canTranslateCurrentPresentation
    }

    private var proseFont: Font {
        let design: Font.Design
        switch model.preferences.fontFamily {
        case .serif: design = .serif
        case .sansSerif: design = .default
        case .monospaced: design = .monospaced
        }
        return .system(size: model.preferences.fontSize, design: design)
    }

    private var forcedColorScheme: ColorScheme? {
        switch model.preferences.theme {
        case .system: nil
        case .paper, .sepia: .light
        case .dark: .dark
        }
    }

    private var contentBackgroundColor: Color {
        switch model.preferences.theme {
        case .system: ReaderTheme.paper
        case .paper: Color(red: 0.985, green: 0.976, blue: 0.940)
        case .sepia: ReaderTheme.sepiaPaper
        case .dark: Color(red: 0.086, green: 0.090, blue: 0.094)
        }
    }

    private var cardBackgroundColor: Color {
        switch model.preferences.theme {
        case .system: ReaderTheme.raised
        case .paper: Color.white.opacity(0.78)
        case .sepia: Color(red: 0.985, green: 0.968, blue: 0.922)
        case .dark: Color(red: 0.132, green: 0.137, blue: 0.145)
        }
    }

    private func openProviderSettings() {
#if os(macOS)
        model.openProviderSettings(dismissingCompactInspector: false)
        openSettings()
#else
        model.openProviderSettings(dismissingCompactInspector: horizontalSizeClass == .compact)
#endif
    }
}

private struct BilingualPositionKey: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
