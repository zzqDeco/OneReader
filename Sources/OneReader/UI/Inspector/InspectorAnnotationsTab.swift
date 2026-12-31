import SwiftUI

struct InspectorAnnotationsTab: View {
    @EnvironmentObject private var model: AppModel
    @Binding var notesEditing: NotesEntry?
    @Binding var pendingNoteDeletion: Annotation?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Space.xs + 1) {
                if let selection = model.currentSelection {
                    Text("“\(selection.text)”")
                        .font(DS.Typography.Chrome.callout)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .readerCard(
                            tone: .warningSubtle,
                            radius: DS.Radius.compact,
                            padding: DS.Space.xs + 1,
                            borderOpacity: nil
                        )
                }
                TextEditor(text: $model.inspectorNoteDraft)
                    .font(DS.Typography.Chrome.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 72, maxHeight: 110)
                    .padding(DS.Space.xxs)
                    .background(DS.Color.Chrome.raised, in: DS.Radius.shape(DS.Radius.compact))
                    .overlay {
                        DS.Radius.shape(DS.Radius.compact)
                            .strokeBorder(.separator)
                    }
                    .accessibilityLabel("新笔记正文")
                ReaderAdaptiveActions {
                    Button { model.addBookmark() } label: {
                        ReaderActionLabel(title: "书签", systemImage: "bookmark")
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.presentationDocument == nil)
                    .accessibilityLabel("添加书签")

                    Button { model.addHighlight() } label: {
                        ReaderActionLabel(title: "高亮", systemImage: "highlighter")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.canCreateHighlight)

                    Button {
                        model.addNote(model.inspectorNoteDraft)
                        model.inspectorNoteDraft = ""
                    } label: {
                        ReaderActionLabel(title: "保存笔记", systemImage: "checkmark")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.inspectorNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(DS.Space.sm)
            Divider()

            Button(action: model.openNotesCenter) {
                ReaderActionLabel(title: "打开笔记中心", systemImage: "note.text")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("打开全局笔记中心")
            .padding(.horizontal, DS.Space.sm)

            if model.annotations.isEmpty {
                ContentUnavailableView(
                    "还没有标注",
                    systemImage: "highlighter",
                    description: Text("书签、带原文位置的高亮和笔记会保存在阅读空间中。")
                )
            } else {
                List(model.annotations) { annotation in
                    Button {
                        model.openInspectorAnnotation(annotation)
                    } label: {
                        AnnotationRow(annotation: annotation, status: annotationStatus(annotation))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("编辑笔记与标签", systemImage: "pencil") {
                            Task {
                                do { notesEditing = try await model.notesEntry(for: annotation) }
                                catch { model.notice = AppNotice(title: "无法读取标注", message: error.localizedDescription) }
                            }
                        }
                        Button("删除", role: .destructive) {
                            pendingNoteDeletion = annotation
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func annotationStatus(_ annotation: Annotation) -> ReaderAnnotationStatus {
        let source = model.source(id: annotation.sourceID)
        return ReaderAnnotationStatus(
            anchorState: annotation.anchorState,
            sourceAvailable: source != nil,
            isLatestSnapshot: source?.latestSnapshotID == annotation.snapshotID
        )
    }
}

struct InspectorEvidenceTab: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.md) {
                if let observation = model.currentObservation {
                    InspectorSection(title: "当前位置", systemImage: "doc.text.magnifyingglass") {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(observation.locator.conciseDescription)
                                .font(DS.Typography.Chrome.cardTitle)
                            if observation.truncated {
                                Label("引用只显示了节选，完整内容仍保留在来源中", systemImage: "scissors")
                            }
                            DisclosureGroup("引用详情") {
                                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                                    Text("版本 \(String(observation.snapshotID.prefix(9)))")
                                    Text("内容指纹 \(String(observation.contentDigest.prefix(12)))")
                                    Text(observation.mediaType)
                                }
                                .padding(.top, DS.Space.xxs)
                            }
                        }
                        .font(DS.Typography.Chrome.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if let graph = model.currentGraph {
                    InspectorSection(title: "阅读脉络", systemImage: "point.3.filled.connected.trianglepath.dotted") {
                        VStack(alignment: .leading, spacing: DS.Space.xs) {
                            Text("\(graph.units.count) 个有原文依据的阅读单元")
                            ForEach(graph.units.prefix(8)) { unit in
                                Button {
                                    model.selectReadingUnit(unit.id)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(unit.title)
                                            .foregroundStyle(.primary)
                                        Text("\(unit.fragments.count) 条证据 · \(Int(unit.confidence * 100))%")
                                            .font(DS.Typography.Chrome.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "尚未生成阅读脉络",
                        systemImage: "link",
                        description: Text("现有目录仍可使用；智能整理的每条结论都必须回到原文。")
                    )
                    .frame(minHeight: 250)
                }
            }
            .padding(DS.Space.sm + 1)
        }
    }
}

struct AnnotationRow: View {
    let annotation: Annotation
    let status: ReaderAnnotationStatus

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.xs + 1) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(DS.Typography.Chrome.cardTitle)
                    .lineLimit(3)
                if annotation.selectedText != nil, let note = annotation.note {
                    Text(note)
                        .font(DS.Typography.Chrome.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                HStack {
                    Text(annotation.locator.conciseDescription)
                    Spacer()
                    ReaderAnnotationStatusLabel(status: status)
                }
                .font(DS.Typography.Chrome.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        annotation.selectedText ?? annotation.note ?? kindTitle
    }

    private var kindTitle: String {
        switch annotation.kind {
        case .bookmark: "书签"
        case .highlight: "高亮"
        case .note: "笔记"
        }
    }

    private var symbol: String {
        switch annotation.kind {
        case .bookmark: "bookmark.fill"
        case .highlight: "highlighter"
        case .note: "note.text"
        }
    }

    private var color: Color {
        annotation.kind == .highlight
            ? DS.Color.Highlight.swatch(for: HighlightColor.resolved(from: annotation.color))
            : DS.Color.Chrome.brand
    }
}

struct InspectorSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        ReaderCard {
            VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
                Label(title, systemImage: systemImage)
                    .font(DS.Typography.Chrome.sectionTitle)
                content
            }
        }
    }
}
