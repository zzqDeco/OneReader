import SwiftUI

struct NotesEntryRow: View {
    let entry: NotesEntry
    @Binding var isSelected: Bool
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.sm) {
            Toggle("选择这条\(entry.annotation.kind.notesTitle)", isOn: $isSelected)
                .labelsHidden()
                .toggleStyle(.checkboxIfAvailable)
                .accessibilityLabel("选择 \(entry.sourceTitle) 的\(entry.annotation.kind.notesTitle)")
            VStack(alignment: .leading, spacing: 7) {
                ReaderAdaptiveActions {
                    Label(entry.annotation.kind.notesTitle, systemImage: entry.annotation.kind.notesSymbol)
                        .font(DS.Typography.Chrome.caption.weight(.semibold))
                        .foregroundStyle(DS.Color.Chrome.brand)
                    ReaderAnnotationStatusLabel(status: entry.presentationStatus)
                }
                Text(entry.preview)
                    .font(DS.Typography.Chrome.body)
                    .lineLimit(5)
                    .textSelection(.enabled)
                if entry.annotation.selectedText != nil, let note = entry.annotation.note {
                    Text(note)
                        .font(DS.Typography.Chrome.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Label(entry.sourceTitle, systemImage: "doc.text")
                    Text("\(entry.location) · \(entry.spaceTitle)")
                }
                .font(DS.Typography.Chrome.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                if !entry.tags.isEmpty {
                    Text(entry.tags.map { "#\($0.name)" }.joined(separator: "  "))
                        .font(DS.Typography.Chrome.caption)
                        .foregroundStyle(DS.Color.Chrome.brand)
                        .textSelection(.enabled)
                }
                NotesEntryActions(entryID: entry.id, onOpen: onOpen, onEdit: onEdit, onDelete: onDelete)
                Text(entry.annotation.createdAt, style: .date)
                    .font(DS.Typography.Chrome.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .readerCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notes-entry-\(entry.id)")
    }
}

/// No combined row action: opening, editing and deletion stay separate controls.
struct NotesEntryActions: View {
    let entryID: String
    let onOpen: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        ReaderAdaptiveActions {
            Button(action: onOpen) {
                ReaderActionLabel(title: "回到原文", systemImage: "arrow.up.forward.app")
            }
            .accessibilityIdentifier("notes-open-\(entryID)")
            Button(action: onEdit) {
                ReaderActionLabel(title: "编辑", systemImage: "pencil")
            }
            .accessibilityIdentifier("notes-edit-\(entryID)")
            Menu {
                Button("删除标注…", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(minWidth: DS.Metrics.actionHeight, minHeight: DS.Metrics.actionHeight)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("更多标注操作")
            .accessibilityIdentifier("notes-more-\(entryID)")
        }
        .buttonStyle(.borderless)
        .font(DS.Typography.Chrome.callout)
    }
}

private struct NotesSelectionToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(configuration.isOn ? DS.Color.Chrome.brand : .secondary)
                .frame(minWidth: DS.Metrics.actionHeight, minHeight: DS.Metrics.actionHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选择标注")
        .accessibilityValue(configuration.isOn ? "已选择" : "未选择")
    }
}

private extension ToggleStyle where Self == NotesSelectionToggleStyle {
    static var checkboxIfAvailable: Self { NotesSelectionToggleStyle() }
}

struct NotesAnnotationEditor: View {
    @Environment(\.dismiss) private var dismiss
    let entry: NotesEntry
    @ObservedObject var model: NotesCenterModel
    @State private var note: String
    @State private var tagIDs: Set<String>
    @State private var newTag = ""
    @State private var error: String?
    @State private var isSaving = false

    init(entry: NotesEntry, model: NotesCenterModel) {
        self.entry = entry
        self.model = model
        _note = State(initialValue: entry.annotation.note ?? "")
        _tagIDs = State(initialValue: Set(entry.tags.map(\.id)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("原文与位置") {
                    Text(entry.sourceTitle).textSelection(.enabled)
                    Text(entry.location).font(DS.Typography.Chrome.caption).textSelection(.enabled)
                    ReaderAnnotationStatusLabel(status: entry.presentationStatus)
                    if let text = entry.annotation.selectedText { Text(text).textSelection(.enabled) }
                    Button(entry.isLatestSnapshot ? "在原文中查看" : "查看当时版本") { Task { await model.open(entry) } }
                    DisclosureGroup("技术详情") {
                        LabeledContent("定位状态", value: entry.annotation.anchorState.rawValue)
                        Text("快照：\(entry.annotation.snapshotID)")
                            .font(DS.Typography.Chrome.monoCaption)
                            .textSelection(.enabled)
                        Text("适配器：\(entry.annotation.locator.adapterID)")
                            .font(DS.Typography.Chrome.monoCaption)
                            .textSelection(.enabled)
                        Text(entry.annotation.locator.conciseDescription)
                            .font(DS.Typography.Chrome.caption)
                            .textSelection(.enabled)
                    }
                }
                Section("用户笔记") {
                    TextEditor(text: $note).frame(minHeight: 130).accessibilityLabel("编辑用户笔记")
                }
                Section("标签") {
                    ForEach(model.tags) { tag in
                        Toggle(tag.name, isOn: Binding(get: { tagIDs.contains(tag.id) }, set: {
                            if $0 { tagIDs.insert(tag.id) } else { tagIDs.remove(tag.id) }
                        }))
                    }
                    HStack {
                        TextField("新标签", text: $newTag)
                        Button("添加") {
                            Task {
                                do {
                                    let id = try await model.database.createNotesTag(name: newTag)
                                    try await model.refreshTags()
                                    tagIDs.insert(id)
                                    newTag = ""
                                } catch { self.error = error.localizedDescription }
                            }
                        }.disabled(newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if let message = error ?? model.errorMessage {
                    Text(message).foregroundStyle(DS.Color.Chrome.destructive).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("编辑\(entry.annotation.kind.notesTitle)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        isSaving = true
                        Task {
                            do { try await model.save(entry, note: note, tagIDs: tagIDs); dismiss() }
                            catch { self.error = error.localizedDescription }
                            isSaving = false
                        }
                    }.disabled(isSaving).keyboardShortcut("s", modifiers: .command)
                }
            }
            .task { do { try await model.refreshTags() } catch { self.error = error.localizedDescription } }
            .onChange(of: model.tags) { _, tags in tagIDs.formIntersection(Set(tags.map(\.id))) }
        }
#if os(macOS)
        .frame(minWidth: 480, idealWidth: 580, minHeight: 480, idealHeight: 680)
#endif
    }
}
