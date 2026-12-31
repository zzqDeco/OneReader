import SwiftUI

struct ReaderInspectorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
#if os(macOS)
    @Environment(\.openSettings) private var openSettings
#else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    @State private var notesEditing: NotesEntry?
    @State private var pendingNoteDeletion: Annotation?

    var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            Divider()
            inspectorContent
        }
        .background(DS.Color.Chrome.window)
        .sheet(item: $notesEditing) { entry in
            if let notes = model.notesCenter { NotesAnnotationEditor(entry: entry, model: notes) }
        }
        .alert(item: $pendingNoteDeletion) { annotation in
            Alert(
                title: Text("删除这条\(annotation.kind.notesTitle)？"),
                message: Text("将删除原始标注及其标签关系。来源文件不会删除。"),
                primaryButton: .destructive(Text("确认删除")) {
                    Task {
                        do {
                            if var entry = try await model.notesEntry(for: annotation) {
                                entry.annotation = annotation
                                try await model.notesCenter?.delete([entry])
                            }
                        } catch {
                            model.notice = AppNotice(title: "无法删除标注", message: error.localizedDescription)
                        }
                    }
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private var inspectorHeader: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            HStack {
                Text("阅读辅助")
                    .font(DS.Typography.Chrome.sectionTitle)
                Spacer()
                Button {
                    model.isInspectorPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .frame(minWidth: DS.Metrics.actionHeight, minHeight: DS.Metrics.actionHeight)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭阅读辅助")
            }
            if dynamicTypeSize.isAccessibilitySize {
                inspectorPicker.pickerStyle(.menu)
            } else {
                inspectorPicker.pickerStyle(.segmented)
            }
        }
        .padding(DS.Space.md)
    }

    private var inspectorPicker: some View {
        Picker("阅读辅助视图", selection: $model.inspectorTab) {
            ForEach(model.availableInspectorTabs) { tab in
                Text(tab.title)
                    .tag(tab)
                    .help(tab.title)
                    .accessibilityLabel(tab.title)
            }
        }
        .labelsHidden()
    }

    @ViewBuilder
    private var inspectorContent: some View {
        switch model.inspectorTab {
        case .annotations:
            InspectorAnnotationsTab(
                notesEditing: $notesEditing,
                pendingNoteDeletion: $pendingNoteDeletion
            )
        case .evidence:
            InspectorEvidenceTab()
        case .activity:
            InspectorActivityTab()
        case .ask:
            InspectorAskTab(onOpenProviderSettings: openProviderSettings)
        case .translation:
            if model.isBilingualReadingAvailable {
                BilingualReadingView(controller: model.bilingualReading)
            } else {
                ContentUnavailableView("双语阅读暂未开放", systemImage: "character.bubble")
            }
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
