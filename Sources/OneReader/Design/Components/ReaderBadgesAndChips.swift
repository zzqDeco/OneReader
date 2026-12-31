import SwiftUI

struct ReaderStatusBadge: View {
    let title: String
    let systemImage: String
    var tint: Color = .secondary

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(DS.Typography.Chrome.caption)
            .foregroundStyle(tint)
            .padding(.horizontal, DS.Space.xs)
            .padding(.vertical, DS.Space.xxs)
            .background(tint.opacity(0.08), in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ReaderPillBadge: View {
    let title: String
    var tint: Color = DS.Color.Chrome.brand

    var body: some View {
        Text(title)
            .font(DS.Typography.Chrome.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// Reusable five-color highlight selector used across selection bars, active
/// highlight toolbars, the live appearance popover, and Settings.
struct HighlightSwatchPicker: View {
    enum Size {
        case compact
        case regular

        var dotDiameter: CGFloat {
            switch self {
            case .compact: 16
            case .regular: 22
            }
        }

        var hitDiameter: CGFloat {
            switch self {
            case .compact: 22
            case .regular: 30
            }
        }

        var spacing: CGFloat {
            switch self {
            case .compact: 6
            case .regular: 10
            }
        }
    }

    let selectedColor: HighlightColor
    var size: Size = .regular
    var labelSuffix: String = "高亮"
    var showsSelectedTitle: Bool = false
    let onSelect: (HighlightColor) -> Void

    var body: some View {
        HStack(spacing: size.spacing) {
            ForEach(HighlightColor.allCases) { color in
                let isSelected = selectedColor == color
                Button {
                    onSelect(color)
                } label: {
                    Circle()
                        .fill(DS.Color.Highlight.swatch(for: color))
                        .frame(width: size.dotDiameter, height: size.dotDiameter)
                        .overlay {
                            if isSelected {
                                Circle()
                                    .strokeBorder(
                                        Color.primary.opacity(0.78),
                                        lineWidth: DS.Border.focusRing
                                    )
                                    .padding(-2.5)
                            }
                        }
                        .frame(minWidth: size.hitDiameter, minHeight: size.hitDiameter)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(color.title)\(labelSuffix)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .help("\(color.title)\(labelSuffix)")
            }

            if showsSelectedTitle {
                Spacer(minLength: DS.Space.xs)
                Text(selectedColor.title)
                    .font(DS.Typography.Chrome.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview("Badges & Highlight Picker") {
    VStack(alignment: .leading, spacing: DS.Space.md) {
        HStack {
            ReaderStatusBadge(title: "在读", systemImage: "book")
            ReaderPillBadge(title: "默认")
        }
        HighlightSwatchPicker(
            selectedColor: .amber,
            size: .regular,
            labelSuffix: "设为默认高亮颜色",
            showsSelectedTitle: true,
            onSelect: { _ in }
        )
    }
    .padding(DS.Space.md)
}
