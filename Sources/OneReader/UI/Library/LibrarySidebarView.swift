import SwiftUI

struct LibrarySidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            brandHeader
            Divider()
            List {
                Section("资料库") {
                    Button(action: model.openNotesCenter) {
                        Label("笔记", systemImage: "note.text")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("library-notes")
                    ForEach(LibraryCollection.allCases) { collection in
                        Button {
                            model.selectCollection(collection)
                        } label: {
                            HStack {
                                Label(collection.title, systemImage: collection.systemImage)
                                Spacer()
                                if count(for: collection) > 0 {
                                    Text("\(count(for: collection))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(
                            model.selectedCollection == collection && !model.isReadingWorkspaceOpen
                                ? ReaderTheme.teal.opacity(0.12)
                                : Color.clear
                        )
                        .accessibilityAddTraits(
                            model.selectedCollection == collection && !model.isReadingWorkspaceOpen ? .isSelected : []
                        )
                    }
                }

                if !model.spaces.isEmpty {
                    Section("阅读空间") {
                        ForEach(model.spaces.filter { $0.organizationState != .archived }) { space in
                            let isFavorite = model.isSpaceEffectivelyFavorite(space.id)
                            let summary = model.spaceSourceSummary(for: space.id)
                            Button {
                                model.openSpace(space.id)
                            } label: {
                                SpaceSidebarRow(
                                    space: space,
                                    isFavorite: isFavorite,
                                    sourceSummary: summary,
                                    progress: model.progressFraction(for: space.id)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(model.selectedSpaceID == space.id && model.isReadingWorkspaceOpen ? .isSelected : [])
                            .listRowBackground(
                                model.selectedSpaceID == space.id && model.isReadingWorkspaceOpen
                                    ? ReaderTheme.teal.opacity(0.12)
                                    : Color.clear
                            )
                            .contextMenu {
                                Button(isFavorite ? "取消收藏" : "收藏") {
                                    model.toggleSpaceFavorite(space.id)
                                }
                                Button("重命名空间…") {
                                    model.requestSpaceRename(space)
                                }
                                Divider()
                                SpaceOrganizationMenu(spaceIDs: [space.id])
                                Divider()
                                Button("删除空间…", role: .destructive) {
                                    model.requestSpaceDeletion(space)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()
            Button {
                model.isImportSheetPresented = true
            } label: {
                ReaderActionLabel(title: "添加材料", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .padding(12)
            .accessibilityHint("打开统一来源导入器")
        }
        .navigationTitle("OneReader")
        .background(ReaderTheme.window)
    }

    private var brandHeader: some View {
        HStack(spacing: DS.Space.sm) {
            ZStack {
                DS.Radius.shape(DS.Radius.compact)
                    .fill(DS.Color.Chrome.brandMuted)
                Image(systemName: "books.vertical.fill")
                    .foregroundStyle(DS.Color.Chrome.brand)
                    .font(.body.weight(.semibold))
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text("OneReader")
                    .font(.headline)
                Text(brandSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }

    private var brandSubtitle: String {
        if model.syncStatus.isEnabled && model.syncStatus.availability.isUsable {
            return "iCloud 同步已开启"
        }
        return "本机优先 · 离线资料库"
    }

    private func count(for collection: LibraryCollection) -> Int {
        switch collection {
        case .allSpaces: model.spaces.filter { $0.organizationState != .archived }.count
        case .recent: model.spaces.filter { $0.lastOpenedAt != nil && $0.organizationState != .archived }.count
        case .processing: model.activePendingImportCount + model.agentRuns.filter {
            $0.state == .queued || $0.state == .running
        }.count
        case .favorites: model.spaces.filter {
            model.isSpaceEffectivelyFavorite($0.id) && $0.organizationState != .archived
        }.count
        case .inbox: model.spaces.filter { $0.organizationState == .inbox }.count
            + model.captureJobs.filter { $0.phase != .ready && $0.sourceID == nil }.count
        case .reading: model.spaces.filter { $0.organizationState == .reading }.count
        case .read: model.spaces.filter { $0.organizationState == .read }.count
        case .archived: model.spaces.filter { $0.organizationState == .archived }.count
        }
    }
}

private struct SpaceSidebarRow: View {
    let space: ReadingSpace
    let isFavorite: Bool
    let sourceSummary: String
    let progress: Double

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: isFavorite ? "star.fill" : "book.closed")
                .foregroundStyle(isFavorite ? ReaderTheme.orange : ReaderTheme.teal)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(space.title)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(sourceSummary)
                    if progress > 0 {
                        Text("·")
                        Text("\(Int(progress * 100))%")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(space.title)，\(sourceSummary)，进度 \(Int(progress * 100))%")
    }
}
