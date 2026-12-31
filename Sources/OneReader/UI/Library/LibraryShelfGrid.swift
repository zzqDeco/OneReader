import SwiftUI

struct LibraryShelfSection: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let compactLayout: Bool
    @Binding var isSelectingSpaces: Bool
    @Binding var selectedSpaceIDs: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            HStack {
                ReaderSectionHeading(
                    title: model.selectedCollection == .allSpaces ? "书架" : model.selectedCollection.title,
                    count: model.visibleSpaces.count
                )
                Spacer()
                if isSelectingSpaces && !selectedSpaceIDs.isEmpty {
                    Menu("整理 \(selectedSpaceIDs.count) 项") {
                        SpaceOrganizationMenu(spaceIDs: selectedSpaceIDs)
                    }
                }
                Button {
                    isSelectingSpaces.toggle()
                    if !isSelectingSpaces { selectedSpaceIDs.removeAll() }
                } label: {
                    ReaderActionLabel(title: isSelectingSpaces ? "完成" : "选择", systemImage: "checkmark.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(isSelectingSpaces ? "完成选择空间" : "选择空间")
            }
            LazyVGrid(columns: shelfColumns, alignment: .leading, spacing: DS.Space.xl) {
                ForEach(model.visibleSpaces) { space in
                    SpaceBookCard(
                        space: space,
                        isSelecting: isSelectingSpaces,
                        isSelected: selectedSpaceIDs.contains(space.id),
                        onSelect: {
                            if !selectedSpaceIDs.insert(space.id).inserted {
                                selectedSpaceIDs.remove(space.id)
                            }
                        }
                    )
                    .environmentObject(model)
                }
            }
        }
    }

    private var shelfColumns: [GridItem] {
        [GridItem(.adaptive(
            minimum: DS.Metrics.shelfMinimumWidth(
                compact: compactLayout,
                accessibilitySize: dynamicTypeSize >= .xxLarge
            ),
            maximum: dynamicTypeSize >= .xxLarge ? 320 : 220
        ), spacing: compactLayout ? DS.Space.md : DS.Space.xl)]
    }
}

struct SpaceBookCard: View {
    @EnvironmentObject private var model: AppModel
    let space: ReadingSpace
    var isSelecting = false
    var isSelected = false
    var onSelect: () -> Void = {}

    private var sources: [Source] {
        model.sourceIDs(in: space.id).compactMap(model.source(id:))
    }

    private var isEffectivelyFavorite: Bool {
        model.isSpaceEffectivelyFavorite(space.id)
    }

    var body: some View {
        Button {
            if isSelecting { onSelect() } else { model.openSpace(space.id) }
        } label: {
            VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
                EditorialCover(
                    title: space.title,
                    symbol: leadingSymbol,
                    color: DS.Color.BookSpine.color(for: space.id),
                    progress: model.progressFraction(for: space.id),
                    isFavorite: isEffectivelyFavorite
                )

                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(cardDetail)
                        .font(DS.Typography.Chrome.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    ReaderStatusBadge(
                        title: space.organizationState.title,
                        systemImage: space.organizationState.systemImage
                    )
                }
            }
            .overlay(alignment: .topTrailing) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(isSelected ? DS.Color.Chrome.brand : Color.secondary)
                        .padding(DS.Space.xs)
                        .background(.regularMaterial, in: Circle())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(isEffectivelyFavorite ? "取消收藏" : "收藏") {
                model.toggleSpaceFavorite(space.id)
            }
            Button("重命名空间…") {
                model.spacePendingRename = space
            }
            Divider()
            SpaceOrganizationMenu(spaceIDs: [space.id])
            Divider()
            Button("删除空间…", role: .destructive) {
                model.spacePendingDeletion = space
            }
        }
        .accessibilityLabel(
            "\(space.title)，\(sources.count) 个来源，进度 \(Int(model.progressFraction(for: space.id) * 100))%"
        )
        .accessibilityIdentifier("space-card-\(space.id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var cardDetail: String {
        model.spaceSourceSummary(for: space.id, includeProgress: true)
    }

    private var leadingSymbol: String {
        if sources.contains(where: { $0.originKind == .githubRepository }) {
            return "chevron.left.forwardslash.chevron.right"
        }
        return sources.count > 1 ? "books.vertical.fill" : "book.closed.fill"
    }
}
