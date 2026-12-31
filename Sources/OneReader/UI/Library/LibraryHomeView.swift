import SwiftUI

struct LibraryHomeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isSelectingSpaces = false
    @State private var selectedSpaceIDs: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.xl) {
                libraryHeader

                if !model.visibleCaptureJobs.isEmpty || model.isReceivingCaptures > 0 {
                    CaptureInboxSection()
                }

                if !model.pendingImports.isEmpty {
                    pendingSection
                }

                if model.spaces.isEmpty && model.pendingImports.isEmpty && model.captureJobs.isEmpty {
                    emptyLibrary
                } else if model.hasActiveLibrarySearch {
                    LibraryUnifiedSearchSection(
                        compactLayout: compactLayout,
                        isSelectingSpaces: $isSelectingSpaces,
                        selectedSpaceIDs: $selectedSpaceIDs
                    )
                } else if model.visibleSpaces.isEmpty {
                    ContentUnavailableView(
                        "这里还没有内容",
                        systemImage: model.selectedCollection.systemImage,
                        description: Text("切换资料库分类，或添加新的阅读材料。")
                    )
                    .frame(maxWidth: .infinity, minHeight: 360)
                } else {
                    if let recentSpace {
                        continueReading(space: recentSpace)
                    }
                    LibraryShelfSection(
                        compactLayout: compactLayout,
                        isSelectingSpaces: $isSelectingSpaces,
                        selectedSpaceIDs: $selectedSpaceIDs
                    )
                }
            }
            .frame(maxWidth: DS.Metrics.libraryMaxWidth, alignment: .leading)
            .padding(.horizontal, compactLayout ? DS.Space.md : DS.Space.xxl)
            .padding(.top, compactLayout ? DS.Space.md : DS.Space.xl)
            .padding(.bottom, DS.Space.pageBottom)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("library-scroll-view")
        .background(DS.Color.Chrome.grouped)
        .navigationTitle(model.selectedCollection.title)
        .searchable(text: $model.librarySearchText, prompt: "搜索空间或收集任务")
        .onChange(of: model.librarySearchText) { _, _ in
            model.performUnifiedLibrarySearch()
        }
    }

    private var libraryHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: compactLayout ? DS.Space.sm : DS.Space.xl) {
                headerCopy
                Spacer()
                libraryActions
            }
            VStack(alignment: .leading, spacing: DS.Space.sm) {
                headerCopy
                libraryActions
            }
        }
    }

    private var headerCopy: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !compactLayout {
                Text(model.selectedCollection.title)
                    .font(DS.Typography.Chrome.pageTitle)
            }
            Text(libraryDescription)
                .font(DS.Typography.Chrome.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var libraryActions: some View {
        ReaderAdaptiveActions {
            Button(action: model.openNotesCenter) {
                ReaderActionLabel(title: "笔记中心", systemImage: "note.text")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("library-open-notes-center")
            if !compactLayout { addMaterialButton }
        }
    }

    private var addMaterialButton: some View {
        Button {
            model.isImportSheetPresented = true
        } label: {
            ReaderActionLabel(title: "添加材料", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("library-add-materials")
    }

    private var libraryDescription: String {
        if model.selectedCollection == .archived { return "归档只隐藏阅读空间，不删除托管副本、标注、历史或阅读进度。" }
        if model.selectedCollection == .read { return "已读是整理标记，不会把阅读位置改到最后一页。" }
        if model.selectedCollection == .inbox { return "随手保存材料，在这里查看接收状态并整理到阅读空间。" }
        if model.spaces.isEmpty { return "你的材料与阅读记录，保存在本机。" }
        return "\(model.visibleSpaces.count) 个阅读空间 · 从上次停下的位置继续"
    }

    private var pendingSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
            ReaderSectionHeading(
                title: "正在整理",
                systemImage: "arrow.triangle.2.circlepath",
                count: model.pendingImports.count
            )
            ForEach(model.pendingImports) { item in
                HStack(spacing: DS.Space.sm) {
                    if item.state.isActive {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(DS.Color.Chrome.destructive)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName)
                            .font(DS.Typography.Chrome.cardTitle)
                        Text(label(for: item.state))
                            .font(DS.Typography.Chrome.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !item.state.isActive {
                        Button("移除") { model.dismissPendingImport(item.id) }
                            .buttonStyle(.borderless)
                    }
                }
                .readerCard()
            }
        }
    }

    private func continueReading(space: ReadingSpace) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
            ReaderSectionHeading(title: "继续阅读", systemImage: "bookmark")
            Button {
                model.openSpace(space.id)
            } label: {
                LibraryContinuationLabel(
                    title: space.title,
                    resume: model.resumeDescription(for: space.id),
                    symbol: leadingSymbol(for: space),
                    color: DS.Color.BookSpine.color(for: space.id),
                    fraction: model.progressFraction(for: space.id),
                    compact: compactLayout
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: compactLayout ? .infinity : DS.Metrics.continuationMaxWidth, alignment: .leading)
            .accessibilityLabel("继续阅读 \(space.title)，进度 \(Int(model.progressFraction(for: space.id) * 100))%")
            .accessibilityIdentifier("library-continue-reading")
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: DS.Space.lg + 2) {
            Image(systemName: "books.vertical")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(DS.Color.Chrome.brand)
            VStack(spacing: DS.Space.xs) {
                Text("建立你的阅读资料库")
                    .font(DS.Typography.Chrome.pageTitle)
                Text(emptyLibraryDescription)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 500)
            }
            ViewThatFits {
                HStack(spacing: DS.Space.sm) { emptyActions }
                VStack(spacing: DS.Space.xs + 2) { emptyActions }
            }
            Text("支持 PDF、EPUB、Markdown、文本、HTML、代码、网页、目录和公开 GitHub 仓库")
                .font(DS.Typography.Chrome.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: compactLayout ? 430 : 520)
        .padding(compactLayout ? DS.Space.md : DS.Space.xl)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var emptyActions: some View {
        Button {
            model.presentLocalSourceImporter()
        } label: {
            ReaderActionLabel(title: "选择文件或目录", systemImage: "folder")
        }
        .buttonStyle(.borderedProminent)

        Button {
            model.isImportSheetPresented = true
        } label: {
            ReaderActionLabel(title: "粘贴 URL", systemImage: "link")
        }
        .buttonStyle(.bordered)
    }

    private var recentSpace: ReadingSpace? {
        guard model.selectedCollection == .allSpaces || model.selectedCollection == .recent else {
            return nil
        }
        return model.visibleSpaces
            .filter { $0.lastOpenedAt != nil }
            .max { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) }
    }

    private var compactLayout: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    private func leadingSymbol(for space: ReadingSpace) -> String {
        let sources = model.sourceIDs(in: space.id).compactMap(model.source(id:))
        if sources.contains(where: { $0.originKind == .githubRepository }) {
            return "chevron.left.forwardslash.chevron.right"
        }
        return sources.count > 1 ? "books.vertical.fill" : "book.closed.fill"
    }

    private var emptyLibraryDescription: String {
#if os(macOS)
        "拖入材料、按 ⌘O，或粘贴网页和公开 GitHub URL。内容会先变得可读，再在后台完成索引。"
#else
        "选择材料、从其他 App 打开文件，或粘贴网页和公开 GitHub URL。内容会先变得可读，再在后台完成索引。"
#endif
    }

    private func label(for state: PendingImport.State) -> String {
        switch state {
        case .queued: "等待导入"
        case .copying: "正在保存副本"
        case .adapting: "正在准备阅读视图"
        case .indexing: "已可阅读，正在建立索引"
        case .failed(let message): "失败：\(message)"
        }
    }
}
