import SwiftUI

/// The minimum hit area is part of the button's label, not an inert outer frame.
struct ReaderActionLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .frame(minHeight: DS.Metrics.actionHeight)
            .contentShape(Rectangle())
    }
}

/// Actions remain separate accessibility children and stack before clipping.
struct ReaderAdaptiveActions<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DS.Space.xs) { content }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Space.xs) { content }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: DS.Space.xs) { content }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Platform-neutral chrome lets shared macOS tests exercise the compact layout;
/// its actions still belong to the native iPhone safe-area footer.
struct ReaderSurfaceCompactAction: View {
    let title: String
    let systemImage: String
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.body.weight(.medium))
                Text(title)
                    .font(DS.Typography.Chrome.caption2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, DS.Space.xxs)
            .frame(maxWidth: .infinity, minHeight: DS.Metrics.minimumActionHeight(touch: true))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .disabled(isDisabled)
    }
}

/// One content tree owns every control. Flexible metadata contributes only its
/// reserved width; actionable labels decide whether the group needs to stack.
/// Accessibility sizes always get a vertical action group.
struct ReaderSurfaceAdaptiveActions<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var minimumHorizontalWidth: CGFloat? = nil
    var flexibleSubviewIndex: Int? = nil
    var minimumFlexibleWidth: CGFloat = 0
    var horizontalSpacing: CGFloat = DS.Space.xs
    var verticalSpacing: CGFloat = DS.Space.xs
    @ViewBuilder let content: Content

    var body: some View {
        ReaderSurfaceAdaptiveLayout(
            forceVertical: dynamicTypeSize.isAccessibilitySize,
            minimumHorizontalWidth: minimumHorizontalWidth,
            flexibleSubviewIndex: flexibleSubviewIndex,
            minimumFlexibleWidth: minimumFlexibleWidth,
            horizontalSpacing: horizontalSpacing,
            verticalSpacing: verticalSpacing
        ) {
            content
        }
        .accessibilityElement(children: .contain)
    }
}

/// AnyLayout delegates placement without alternate native control trees.
private struct ReaderSurfaceAdaptiveLayout: Layout {
    let forceVertical: Bool
    let minimumHorizontalWidth: CGFloat?
    let flexibleSubviewIndex: Int?
    let minimumFlexibleWidth: CGFloat
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let layout = layout(for: proposal.width, subviews: subviews)
        var layoutCache = layout.makeCache(subviews: subviews)
        return layout.sizeThatFits(proposal: proposal, subviews: subviews, cache: &layoutCache)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let layout = layout(for: proposal.width, subviews: subviews)
        var layoutCache = layout.makeCache(subviews: subviews)
        layout.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &layoutCache)
    }

    private func layout(for width: CGFloat?, subviews: Subviews) -> AnyLayout {
        let requiredWidth = minimumHorizontalWidth ?? (
            subviews.indices.reduce(CGFloat.zero) { sum, index in
                let isFlexible = flexibleSubviewIndex.map { $0 == index } ?? false
                return sum + (
                    isFlexible
                        ? minimumFlexibleWidth
                        : subviews[index].sizeThatFits(.unspecified).width
                )
            }
                + CGFloat(max(0, subviews.count - 1)) * horizontalSpacing
        )
        let fitsHorizontally = width.map { $0 >= requiredWidth } ?? true
        if !forceVertical && fitsHorizontally {
            return AnyLayout(HStackLayout(alignment: .center, spacing: horizontalSpacing))
        }
        return AnyLayout(VStackLayout(alignment: .leading, spacing: verticalSpacing))
    }
}

struct ReaderSurfacePDFZoomControls: View {
    let zoomFactor: Double
    var controlHeight: CGFloat = DS.Metrics.minimumActionHeight(touch: true)
    let onAction: (PDFZoomAction) -> Void

    var body: some View {
        ReaderSurfaceAdaptiveActions(horizontalSpacing: DS.Space.sm, verticalSpacing: DS.Space.xxs) {
            adjustmentControls
            fitWidthControl
        }
        .buttonStyle(.plain)
        .tint(DS.Color.Chrome.brand)
    }

    var adjustmentControls: some View {
        HStack(spacing: DS.Space.xs) {
            Button { onAction(.zoomOut) } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(controlHeight < 40 ? .callout : .body)
                    .frame(minWidth: controlHeight, minHeight: controlHeight)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("缩小 PDF")
            .accessibilityIdentifier("pdf-zoom-out")
            Text("\(Int((zoomFactor * 100).rounded()))%")
                .font((controlHeight < 40 ? Font.caption : Font.callout).monospacedDigit())
                .fixedSize(horizontal: true, vertical: true)
                .frame(minWidth: controlHeight < 40 ? 42 : 52)
                .accessibilityLabel("PDF 缩放比例")
                .accessibilityValue("\(Int((zoomFactor * 100).rounded()))%")
                .accessibilityIdentifier("pdf-zoom-percentage")
            Button { onAction(.zoomIn) } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(controlHeight < 40 ? .callout : .body)
                    .frame(minWidth: controlHeight, minHeight: controlHeight)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("放大 PDF")
            .accessibilityIdentifier("pdf-zoom-in")
        }
    }

    var fitWidthControl: some View {
        Button { onAction(.fitWidth) } label: {
            Text("适合宽度")
                .font(controlHeight < 40 ? .caption : .callout)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DS.Space.xs)
                .frame(minHeight: controlHeight)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("pdf-fit-width")
    }
}

/// Compact controls can gain rows instead of clipping their text or shrinking
/// the hit area. Larger sizes reduce the column cap, not the text scale.
struct ReaderSurfaceCompactBar<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let content: Content

    var body: some View {
        let accessibilitySize = dynamicTypeSize.isAccessibilitySize
        let enlargedSize = dynamicTypeSize >= .xxLarge
        ReaderSurfaceCompactGridLayout(
            maximumColumns: accessibilitySize ? 2 : enlargedSize ? 3 : 5,
            minimumColumnWidth: accessibilitySize ? 132 : enlargedSize ? 80 : 64
        ) {
            content
        }
        .padding(.horizontal, DS.Space.xs)
        .padding(.vertical, DS.Space.xs)
        .tint(DS.Color.Chrome.brand)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
    }
}

private struct ReaderSurfaceCompactGridLayout: Layout {
    let maximumColumns: Int
    let minimumColumnWidth: CGFloat
    private let spacing: CGFloat = DS.Space.xs

    private struct Arrangement {
        let width: CGFloat
        let columns: Int
        let columnWidth: CGFloat
        let rowHeights: [CGFloat]

        var height: CGFloat {
            rowHeights.reduce(0, +) + CGFloat(max(0, rowHeights.count - 1)) * DS.Space.xs
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let arrangement = arrangement(for: proposal.width, subviews: subviews)
        return CGSize(width: arrangement.width, height: arrangement.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !subviews.isEmpty else { return }
        let arrangement = arrangement(for: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in arrangement.rowHeights.indices {
            for column in 0..<arrangement.columns {
                let index = row * arrangement.columns + column
                guard index < subviews.count else { break }
                subviews[index].place(
                    at: CGPoint(
                        x: bounds.minX + CGFloat(column) * (arrangement.columnWidth + spacing),
                        y: y
                    ),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(
                        width: arrangement.columnWidth,
                        height: arrangement.rowHeights[row]
                    )
                )
            }
            y += arrangement.rowHeights[row] + spacing
        }
    }

    private func arrangement(for proposedWidth: CGFloat?, subviews: Subviews) -> Arrangement {
        let idealWidth = subviews.compactMap { subview -> CGFloat? in
            let width = subview.sizeThatFits(.unspecified).width
            return width.isFinite ? width : nil
        }.max() ?? minimumColumnWidth
        let minimumWidth = max(minimumColumnWidth, idealWidth)
        let cap = max(1, min(maximumColumns, subviews.count))
        let naturalWidth = minimumWidth * CGFloat(cap) + spacing * CGFloat(cap - 1)
        let width = max(0, proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? naturalWidth)
        let columns = max(1, min(cap, Int((width + spacing) / (minimumWidth + spacing))))
        let columnWidth = max(0, (width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        var rowHeights: [CGFloat] = []
        for index in subviews.indices {
            let row = index / columns
            let height = subviews[index]
                .sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height
            if row == rowHeights.count { rowHeights.append(height) }
            else { rowHeights[row] = max(rowHeights[row], height) }
        }
        return Arrangement(
            width: width,
            columns: columns,
            columnWidth: columnWidth,
            rowHeights: rowHeights
        )
    }
}
