import SwiftUI

/// A continuation card always shows a determinate track, including at zero.
/// The minimum survives an adjacent Spacer; the maximum leaves room for copy.
struct ReaderProgressSummary: View {
    let fraction: Double

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            Text("\(Int(fraction * 100))%")
                .font(DS.Typography.Chrome.monoStat)
                .fixedSize(horizontal: true, vertical: false)
            ProgressView(value: fraction, total: 1)
                .progressViewStyle(.linear)
                .tint(DS.Color.Chrome.brand)
                .frame(minWidth: 72, maxWidth: 190)
                .accessibilityHidden(true)
        }
        .foregroundStyle(.secondary)
    }
}

/// Presentation-only continuation card label; opening the Space stays in LibraryHomeView.
struct LibraryContinuationLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let resume: String?
    let symbol: String
    let color: Color
    let fraction: Double
    let compact: Bool

    var body: some View {
        LibraryContinuationLayout(
            spacing: compact ? DS.Space.md : DS.Space.lg,
            stacksVertically: dynamicTypeSize.isAccessibilitySize
        ) {
            EditorialCover(
                title: title,
                symbol: symbol,
                color: color,
                progress: fraction,
                showsTitle: false
            )
            .frame(width: compact ? 64 : 72, height: compact ? 84 : 96)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(title)
                    .font(compact ? .headline : .title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let resume {
                    Text(resume)
                        .font(DS.Typography.Chrome.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ReaderProgressSummary(fraction: fraction)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(DS.Color.Chrome.brand)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .readerCard(
            tone: .raised,
            radius: DS.Radius.card,
            padding: DS.Space.md,
            borderOpacity: DS.Border.standardOpacity,
            clipHitShape: true
        )
    }
}

/// A narrow card gives the copy the full width below a small cover/action header.
/// Measuring with an unspecified height lets long titles grow instead of clipping.
struct LibraryContinuationLayout: Layout {
    var spacing: CGFloat
    var stacksVertically: Bool

    private struct Measurement {
        let size: CGSize
        let cover: CGSize
        let copy: CGSize
        let arrow: CGSize
        let copyWidth: CGFloat
        let stacked: Bool
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        measurement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard subviews.count == 3 else { return }
        let measured = measurement(width: bounds.width, subviews: subviews)
        let headerHeight = measured.stacked
            ? max(measured.cover.height, measured.arrow.height)
            : measured.size.height
        subviews[0].place(
            at: CGPoint(
                x: bounds.minX,
                y: bounds.minY + (headerHeight - measured.cover.height) / 2
            ),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: measured.cover.width, height: measured.cover.height)
        )
        subviews[1].place(
            at: CGPoint(
                x: bounds.minX + (measured.stacked ? 0 : measured.cover.width + spacing),
                y: bounds.minY + (
                    measured.stacked
                        ? headerHeight + spacing
                        : (headerHeight - measured.copy.height) / 2
                )
            ),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: measured.copyWidth, height: measured.copy.height)
        )
        subviews[2].place(
            at: CGPoint(
                x: bounds.minX + measured.size.width - measured.arrow.width,
                y: bounds.minY + (headerHeight - measured.arrow.height) / 2
            ),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: measured.arrow.width, height: measured.arrow.height)
        )
    }

    private func measurement(width proposedWidth: CGFloat?, subviews: Subviews) -> Measurement {
        guard subviews.count == 3 else {
            return Measurement(
                size: .zero,
                cover: .zero,
                copy: .zero,
                arrow: .zero,
                copyWidth: 0,
                stacked: true
            )
        }
        let cover = subviews[0].sizeThatFits(.unspecified)
        let arrow = subviews[2].sizeThatFits(.unspecified)
        let minimumCopy = subviews[1].sizeThatFits(ProposedViewSize(width: 0, height: nil))
        let horizontalMinimum = cover.width + arrow.width + spacing * 2
            + DS.Metrics.continuationMinimumCopyWidth
        // A finite ideal proposal also keeps a long filename from defining window width.
        let idealWidth = max(horizontalMinimum, 440)
        let offeredWidth = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth
        let width = max(offeredWidth, max(cover.width + arrow.width + spacing, minimumCopy.width))
        let stacked = stacksVertically || width < horizontalMinimum
        let copyWidth = stacked ? width : width - cover.width - arrow.width - spacing * 2
        let copy = subviews[1].sizeThatFits(ProposedViewSize(width: copyWidth, height: nil))
        let headerHeight = max(cover.height, arrow.height)
        let height = stacked ? headerHeight + spacing + copy.height : max(headerHeight, copy.height)
        return Measurement(
            size: CGSize(width: width, height: height),
            cover: cover,
            copy: copy,
            arrow: arrow,
            copyWidth: copyWidth,
            stacked: stacked
        )
    }
}

/// The shelf keeps its familiar minimum cover ratio, but the title may make it taller.
private struct LibraryShelfCoverLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let proposedWidth = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 172
        let width = max(1, proposedWidth)
        let contentSize = content.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: max(width, contentSize.width), height: max(width / 0.82, contentSize.height))
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        subviews.first?.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

struct EditorialCover: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let symbol: String
    let color: Color
    let progress: Double
    var isFavorite = false
    var showsTitle = true

    var body: some View {
        if showsTitle {
            LibraryShelfCoverLayout { coverContent }
        } else {
            coverContent
        }
    }

    private var coverContent: some View {
        let coverShape = DS.Radius.shape(DS.Radius.cover)
        return ZStack(alignment: .bottom) {
            coverShape
                .fill(DS.Color.Chrome.raised)
            HStack(spacing: 0) {
                Rectangle()
                    .fill(color)
                    .frame(width: DS.Border.coverSpineWidth)
                Spacer()
            }
            .clipShape(coverShape)

            VStack(alignment: .leading, spacing: DS.Space.sm) {
                HStack {
                    Image(systemName: symbol)
                    Spacer()
                    if isFavorite { Image(systemName: "star.fill") }
                }
                // The title-free thumbnail is decorative, not a text-size control.
                .font(showsTitle ? .body : .system(size: 24))
                .foregroundStyle(DS.Color.Chrome.brand)
                Spacer()
                if showsTitle {
                    Text(title)
                        .font(DS.Typography.Chrome.sectionTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 4)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(DS.Space.md)

            if progress > 0 {
                GeometryReader { geometry in
                    VStack {
                        Spacer()
                        Rectangle()
                            .fill(color.opacity(0.7))
                            .frame(
                                width: geometry.size.width * min(max(progress, 0), 1),
                                height: DS.Border.coverProgressHeight
                            )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .clipShape(coverShape)
            }
        }
        .overlay {
            coverShape
                .stroke(.separator.opacity(DS.Border.emphasizedOpacity), lineWidth: DS.Border.hairline)
        }
    }
}

#Preview("Editorial Cover & Continuation") {
    VStack(spacing: DS.Space.md) {
        LibraryContinuationLabel(
            title: "Designing Data-Intensive Applications",
            resume: "第 5 章 · 分区与复制",
            symbol: "book.closed.fill",
            color: DS.Color.BookSpine.color(for: "ddia"),
            fraction: 0.42,
            compact: false
        )
        EditorialCover(
            title: "Swift Concurrency Notes",
            symbol: "chevron.left.forwardslash.chevron.right",
            color: DS.Color.BookSpine.color(for: "swift"),
            progress: 0.65,
            isFavorite: true
        )
        .frame(width: 180)
    }
    .padding(DS.Space.md)
    .background(DS.Color.Chrome.grouped)
}
