import SwiftUI
#if os(macOS)
import AppKit
#endif

struct NotesCenterView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: NotesCenterModel
    @State private var editing: NotesEntry?
    @State private var pendingDeletion: NotesDeletion?
    @State private var showsTags = false
    @State private var showsExport = false
    @State private var actionError: String?
    @State private var isRebuilding = false
    @State private var showsMoreFilters = false

    var body: some View {
        let requestedKey = refreshKey
        NavigationStack {
            VStack(spacing: 0) {
                filters
                Divider()
                if let error = currentLoadError ?? currentOperationError ?? actionError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(DS.Typography.Chrome.callout)
                        .foregroundStyle(DS.Color.Chrome.destructive)
                        .textSelection(.enabled)
                        .padding()
                }
                if resultsPhase == .results {
                    List {
                        ForEach(model.entries) { entry in
                            NotesEntryRow(
                                entry: entry,
                                isSelected: selection(entry.id),
                                onOpen: { Task { await model.open(entry) } },
                                onEdit: { editing = entry },
                                onDelete: { pendingDeletion = NotesDeletion(entries: [entry]) }
                            )
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: DS.Space.md, bottom: 6, trailing: DS.Space.md))
                        }
                        if model.nextCursor != nil {
                            Button("载入更多") { Task { await model.loadMore() } }
                                .disabled(model.isLoading)
                                .frame(maxWidth: .infinity)
                                .accessibilityIdentifier("notes-load-more")
                        }
                    }
                    .listStyle(.plain)
                } else {
                    NotesResultsPlaceholder(phase: resultsPhase, onRetry: model.invalidate)
                }
                if isRebuilding || (model.isLoading && resultsPhase == .results) {
                    ProgressView(isRebuilding ? "正在重建笔记搜索…" : "正在载入更多笔记…").padding(DS.Space.xs)
                }
                NotesCenterFooter(
                    totalCount: currentTotalCount,
                    selectedCount: model.selectedIDs.count,
                    isUpdating: isUpdatingResults,
                    isUnavailable: resultsPhase == .failed || resultsPhase == .interrupted,
                    onExport: { showsExport = true },
                    onDelete: {
                        pendingDeletion = NotesDeletion(
                            entries: model.entries.filter { model.selectedIDs.contains($0.id) }
                        )
                    }
                )
            }
            .background(DS.Color.Chrome.grouped)
            .navigationTitle("笔记中心")
            .searchable(text: $model.query.search, prompt: "搜索摘录与用户笔记")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("管理标签", systemImage: "tag") { showsTags = true }
                        Button("重建笔记搜索索引", systemImage: "arrow.clockwise") {
                            isRebuilding = true
                            Task {
                                do { try await model.database.rebuildNotesSearch(); model.invalidate() }
                                catch { actionError = error.localizedDescription }
                                isRebuilding = false
                            }
                        }.disabled(isRebuilding)
                    } label: { Label("笔记选项", systemImage: "tag") }
                }
#if !os(macOS)
                ToolbarItem(placement: .primaryAction) {
                    Button { showsExport = true } label: { Label("导出", systemImage: "square.and.arrow.up") }
                        .disabled(currentTotalCount == 0 || isUpdatingResults)
                        .accessibilityIdentifier("notes-export")
                }
#endif
            }
            .task(id: requestedKey) {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                await model.reload()
            }
            .onDisappear { model.cancelOpening() }
            .sheet(item: $editing) { entry in NotesAnnotationEditor(entry: entry, model: model) }
            .sheet(isPresented: $showsTags) { NotesTagManager(model: model) }
            .sheet(isPresented: $showsExport) {
                NotesExportView(model: model, spaces: app.spaces)
            }
            .alert(item: $pendingDeletion) { request in
                Alert(
                    title: Text("删除 \(request.entries.count) 条原始标注？"),
                    message: Text(request.summary + "\n此操作直接删除资料库中的标注及标签关系，不删除来源文件。"),
                    primaryButton: .destructive(Text("确认删除")) {
                        Task {
                            do { try await model.delete(request.entries) }
                            catch { actionError = error.localizedDescription }
                        }
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
        }
#if os(macOS)
        .frame(minWidth: 660, idealWidth: 900, minHeight: 500, idealHeight: 720)
#endif
    }

    private var refreshKey: NotesRefreshKey {
        NotesRefreshKey(query: model.query, revision: model.revision)
    }

    private var refreshPresentation: NotesRefreshPresentation {
        NotesRefreshPresentation(receipt: model.lastReloadReceipt, current: refreshKey)
    }

    private var currentLoadError: String? {
        refreshPresentation.loadError(current: refreshKey)
    }

    private var currentOperationError: String? {
        refreshPresentation.settledKey == refreshKey ? model.errorMessage : nil
    }

    private var currentTotalCount: Int {
        refreshPresentation.visibleTotalCount(current: refreshKey, totalCount: model.totalCount)
    }

    private var resultsPhase: NotesResultsPhase {
        refreshPresentation.phase(
            current: refreshKey,
            isLoading: model.isLoading,
            entryCount: model.entries.count
        )
    }

    private var isUpdatingResults: Bool {
        isRebuilding || refreshPresentation.isUpdating(current: refreshKey, isLoading: model.isLoading)
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            ReaderAdaptiveActions {
                spacePicker
                kindPicker
            }
            DisclosureGroup(isExpanded: $showsMoreFilters) {
                VStack(alignment: .leading, spacing: DS.Space.sm) {
                    ReaderAdaptiveActions {
                        sourcePicker
                        sortPicker
                    }
                    ReaderAdaptiveActions {
                        tagMenu
                        dateMenu
                        Button("重置筛选") { model.query = NotesQuery() }
                    }
                    Text("多标签同时匹配；按创建时间与稳定 ID 排序，编辑不会让条目跳页。")
                        .font(DS.Typography.Chrome.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, DS.Space.xs)
            } label: {
                Label(
                    extraFilterCount == 0 ? "更多筛选" : "更多筛选 · \(extraFilterCount) 项已启用",
                    systemImage: "line.3.horizontal.decrease"
                )
                .font(DS.Typography.Chrome.callout)
            }
        }
        .pickerStyle(.menu)
        .buttonStyle(.borderless)
        .padding(DS.Space.md)
        .background(DS.Color.Chrome.raised)
    }

    private var spacePicker: some View {
        Picker("空间", selection: $model.query.spaceID) {
            Text("全部空间").tag(nil as String?)
            ForEach(app.spaces) { Text($0.title).tag(Optional($0.id)) }
        }
    }

    private var sourcePicker: some View {
        Picker("来源", selection: $model.query.sourceID) {
            Text("全部来源").tag(nil as String?)
            ForEach(app.sources) { Text($0.displayName).tag(Optional($0.id)) }
        }
    }

    private var kindPicker: some View {
        Picker("类型", selection: $model.query.kind) {
            Text("全部类型").tag(nil as AnnotationKind?)
            ForEach(AnnotationKind.allCases, id: \.self) { Text($0.notesTitle).tag(Optional($0)) }
        }
    }

    private var sortPicker: some View {
        Picker("排序", selection: $model.query.sort) {
            ForEach(NotesSort.allCases) { Text($0.title).tag($0) }
        }
    }

    private var tagMenu: some View {
        Menu {
            if model.tags.isEmpty { Text("暂无标签") }
            ForEach(model.tags) { tag in
                Toggle(tag.name, isOn: Binding(get: { model.query.tagIDs.contains(tag.id) }, set: { selected in
                    if selected { model.query.tagIDs.insert(tag.id) } else { model.query.tagIDs.remove(tag.id) }
                }))
            }
        } label: {
            ReaderActionLabel(
                title: model.query.tagIDs.isEmpty ? "全部标签" : "同时包含 \(model.query.tagIDs.count) 个标签",
                systemImage: "tag"
            )
        }
    }

    private var dateMenu: some View {
        Menu {
            Button("全部时间") { model.query.createdAfter = nil; model.query.createdBefore = nil }
            Button("最近 7 天") {
                model.query.createdAfter = Calendar.current.date(byAdding: .day, value: -7, to: .now)
                model.query.createdBefore = nil
            }
            Button("最近 30 天") {
                model.query.createdAfter = Calendar.current.date(byAdding: .day, value: -30, to: .now)
                model.query.createdBefore = nil
            }
            DatePicker(
                "起始日期",
                selection: Binding(
                    get: { model.query.createdAfter ?? .now },
                    set: { model.query.createdAfter = Calendar.current.startOfDay(for: $0) }
                ),
                displayedComponents: .date
            )
            DatePicker(
                "结束日期（含当天）",
                selection: Binding(
                    get: { (model.query.createdBefore ?? .now).addingTimeInterval(-1) },
                    set: {
                        model.query.createdBefore = Calendar.current.date(
                            byAdding: .day,
                            value: 1,
                            to: Calendar.current.startOfDay(for: $0)
                        )
                    }
                ),
                displayedComponents: .date
            )
        } label: {
            ReaderActionLabel(
                title: model.query.createdAfter == nil && model.query.createdBefore == nil ? "全部时间" : "已筛选时间",
                systemImage: "calendar"
            )
        }
    }

    private var extraFilterCount: Int {
        (model.query.sourceID == nil ? 0 : 1) + model.query.tagIDs.count
            + (model.query.createdAfter == nil && model.query.createdBefore == nil ? 0 : 1)
            + (model.query.sort == .newest ? 0 : 1)
    }

    private func selection(_ id: String) -> Binding<Bool> {
        Binding(get: { model.selectedIDs.contains(id) }, set: { selected in
            if selected { model.selectedIDs.insert(id) } else { model.selectedIDs.remove(id) }
        })
    }
}

/// Keep the macOS export action in the content hierarchy. A sheet toolbar can
/// compact or omit grouped items; that must not make the main workflow disappear.
struct NotesCenterFooter: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let totalCount: Int
    let selectedCount: Int
    var isUpdating = false
    var isUnavailable = false
    let onExport: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Divider()
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xs))
                : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.md))
            layout {
                countLabel
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                actions
            }
        }
        .padding(.horizontal, DS.Space.md)
        .padding(.bottom, DS.Space.sm)
        .background(DS.Color.Chrome.raised)
        .accessibilityElement(children: .contain)
    }

    private var countLabel: some View {
        Text(
            isUpdating ? "正在更新结果…" : isUnavailable ? "结果暂不可用"
                : "共 \(totalCount) 条 · 已选 \(selectedCount) 条"
        )
        .font(DS.Typography.Chrome.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.xs))
            : AnyLayout(HStackLayout(alignment: .center, spacing: DS.Space.xs))
        return layout {
#if os(macOS)
            NativeNotesExportButton(enabled: totalCount > 0 && !isUpdating && !isUnavailable, action: onExport)
                .disabled(totalCount == 0 || isUpdating || isUnavailable)
                .fixedSize()
#endif
            Button(role: .destructive, action: onDelete) {
                ReaderActionLabel(title: "删除所选", systemImage: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(selectedCount == 0 || isUpdating || isUnavailable)
            .accessibilityIdentifier("notes-delete-selected")
        }
        .accessibilityElement(children: .contain)
    }
}

#if os(macOS)
/// A real AppKit action stays visible and accessible independently of sheet
/// toolbar compaction. Its keyboard equivalent belongs to this testable control.
private struct NativeNotesExportButton: NSViewRepresentable {
    let enabled: Bool
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action, enabled: enabled) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "导出 Markdown", target: context.coordinator, action: #selector(Coordinator.export))
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.keyEquivalent = "e"; button.keyEquivalentModifierMask = [.command, .shift]
        context.coordinator.enabled = enabled && context.environment.isEnabled
        button.isEnabled = context.coordinator.enabled
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityLabel("导出 Markdown")
        button.setAccessibilityIdentifier("notes-export")
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        context.coordinator.enabled = enabled && context.environment.isEnabled
        button.isEnabled = context.coordinator.enabled
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? { nsView.intrinsicContentSize }

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        var enabled: Bool
        init(action: @escaping () -> Void, enabled: Bool) { self.action = action; self.enabled = enabled }
        @objc func export() { if enabled { action() } }
    }
}
#endif

struct NotesDeletion: Identifiable {
    let id = UUID()
    let entries: [NotesEntry]
    var summary: String { entries.prefix(3).map { "\($0.sourceTitle) · \($0.location)" }.joined(separator: "\n") }
}
