import SwiftUI

struct LibraryUnifiedSearchSection: View {
    @EnvironmentObject private var model: AppModel
    let compactLayout: Bool
    @Binding var isSelectingSpaces: Bool
    @Binding var selectedSpaceIDs: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: compactLayout ? DS.Space.lg : DS.Space.xl + 2) {
            if model.isUnifiedSearching {
                HStack(spacing: DS.Space.xs + 2) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在搜索资料库…")
                        .font(DS.Typography.Chrome.callout)
                        .foregroundStyle(.secondary)
                }
            }

            if !model.visibleSpaces.isEmpty {
                LibraryShelfSection(
                    compactLayout: compactLayout,
                    isSelectingSpaces: $isSelectingSpaces,
                    selectedSpaceIDs: $selectedSpaceIDs
                )
            }

            if !model.unifiedSearchResults.contentHits.isEmpty {
                contentHitsSection
            }

            if !model.unifiedSearchResults.noteEntries.isEmpty {
                noteHitsSection
            }

            if model.unifiedSearchResults.isEmpty && !model.isUnifiedSearching {
                ContentUnavailableView(
                    "未找到匹配的空间、正文或笔记",
                    systemImage: "magnifyingglass",
                    description: Text("请尝试其他关键词，或确认材料已完成后台索引。")
                )
                .frame(maxWidth: .infinity, minHeight: 280)
                .readerCard(padding: nil, borderOpacity: nil)
                .accessibilityIdentifier("library-search-empty-state")
            }
        }
    }

    private var contentHitsSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
            ReaderSectionHeading(
                title: "正文命中",
                systemImage: "doc.text.magnifyingglass",
                count: model.unifiedSearchResults.contentHits.count
            )
            ForEach(model.unifiedSearchResults.contentHits) { hit in
                Button {
                    model.openLibraryContentSearchHit(hit)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                            Text(model.source(id: hit.sourceID)?.displayName ?? hit.sourceID)
                                .font(DS.Typography.Chrome.caption.weight(.semibold))
                                .foregroundStyle(DS.Color.Chrome.brand)
                            Text("·")
                                .font(DS.Typography.Chrome.caption)
                                .foregroundStyle(.tertiary)
                            Text(hit.title.isEmpty ? hit.locator.conciseDescription : hit.title)
                                .font(DS.Typography.Chrome.cardTitle)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if let structuralPath = hit.locator.structuralPath,
                               !structuralPath.isEmpty,
                               structuralPath != hit.title {
                                Text(structuralPath)
                                    .font(DS.Typography.Chrome.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        SearchSnippetText(rawSnippet: hit.context, lineLimit: 3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .readerCard(clipHitShape: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("library-content-hit-\(hit.id)")
            }
        }
    }

    private var noteHitsSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
            ReaderSectionHeading(
                title: "笔记与高亮命中",
                systemImage: "note.text",
                count: model.unifiedSearchResults.noteEntries.count
            )
            ForEach(model.unifiedSearchResults.noteEntries) { entry in
                Button {
                    model.openLibraryNoteHit(entry)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                            Label(entry.annotation.kind.notesTitle, systemImage: entry.annotation.kind.notesSymbol)
                                .font(DS.Typography.Chrome.caption.weight(.semibold))
                                .foregroundStyle(DS.Color.Chrome.brand)
                            Text("\(entry.spaceTitle) · \(entry.sourceTitle) · \(entry.location)")
                                .font(DS.Typography.Chrome.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        Text(entry.preview)
                            .font(DS.Typography.Chrome.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                        if entry.annotation.selectedText != nil,
                           let note = entry.annotation.note,
                           !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(note)
                                .font(DS.Typography.Chrome.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        if !entry.tags.isEmpty {
                            Text(entry.tags.map { "#\($0.name)" }.joined(separator: "  "))
                                .font(DS.Typography.Chrome.caption2.weight(.medium))
                                .foregroundStyle(DS.Color.Chrome.brand)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .readerCard(clipHitShape: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("library-note-hit-\(entry.id)")
            }
        }
    }
}
