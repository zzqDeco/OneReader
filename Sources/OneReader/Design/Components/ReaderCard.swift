import SwiftUI

enum ReaderCardTone {
    case raised
    case window
    case muted
    case brandSubtle
    case warningSubtle
    case regularMaterial
    case thinMaterial
    case custom(Color)
}

/// Unified raised/surface card container with continuous superellipse corners
/// and single hairline semantic separation (no decorative card shadows).
struct ReaderCardModifier: ViewModifier {
    let tone: ReaderCardTone
    let radius: CGFloat
    let padding: CGFloat?
    let borderOpacity: Double?
    let clipHitShape: Bool

    func body(content: Content) -> some View {
        let shape = DS.Radius.shape(radius)
        let padded = Group {
            if let padding {
                content.padding(padding)
            } else {
                content
            }
        }
        let surfaced = Group {
            switch tone {
            case .raised:
                padded.background(DS.Color.Chrome.raised, in: shape)
            case .window:
                padded.background(DS.Color.Chrome.window, in: shape)
            case .muted:
                padded.background(DS.Color.Chrome.mutedFill, in: shape)
            case .brandSubtle:
                padded.background(DS.Color.Chrome.brandMuted, in: shape)
            case .warningSubtle:
                padded.background(DS.Color.Chrome.warningMuted, in: shape)
            case .regularMaterial:
                padded.background(.regularMaterial, in: shape)
            case .thinMaterial:
                padded.background(.thinMaterial, in: shape)
            case .custom(let color):
                padded.background(color, in: shape)
            }
        }
        let bordered = Group {
            if let borderOpacity {
                surfaced.overlay {
                    shape.strokeBorder(
                        .separator.opacity(borderOpacity),
                        lineWidth: DS.Border.hairline
                    )
                }
            } else {
                surfaced
            }
        }
        if clipHitShape {
            bordered.contentShape(shape)
        } else {
            bordered
        }
    }
}

/// Elevated floating action bar for contextual selection and active highlight controls.
struct ReaderFloatingBarModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = DS.Radius.shape(DS.Radius.card)
        content
            .padding(.horizontal, DS.Space.sm + 2)
            .padding(.vertical, DS.Space.xs + 1)
            .background(DS.Color.Chrome.raised, in: shape)
            .overlay {
                shape.strokeBorder(
                    .separator.opacity(DS.Border.emphasizedOpacity),
                    lineWidth: DS.Border.hairline
                )
            }
            .shadow(color: Color.black.opacity(0.12), radius: 12, y: 4)
    }
}

extension View {
    func readerCard(
        tone: ReaderCardTone = .raised,
        radius: CGFloat = DS.Radius.card,
        padding: CGFloat? = DS.Space.md,
        borderOpacity: Double? = DS.Border.standardOpacity,
        clipHitShape: Bool = false
    ) -> some View {
        modifier(
            ReaderCardModifier(
                tone: tone,
                radius: radius,
                padding: padding,
                borderOpacity: borderOpacity,
                clipHitShape: clipHitShape
            )
        )
    }

    func readerFloatingBar() -> some View {
        modifier(ReaderFloatingBarModifier())
    }
}

struct ReaderCard<Content: View>: View {
    var tone: ReaderCardTone = .raised
    var radius: CGFloat = DS.Radius.card
    var padding: CGFloat? = DS.Space.md
    var borderOpacity: Double? = DS.Border.standardOpacity
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .readerCard(
                tone: tone,
                radius: radius,
                padding: padding,
                borderOpacity: borderOpacity
            )
    }
}

#Preview("ReaderCard Tones") {
    VStack(spacing: DS.Space.sm) {
        ReaderCard {
            Text("Raised Research Card")
                .font(DS.Typography.Chrome.cardTitle)
        }
        ReaderCard(tone: .warningSubtle, radius: DS.Radius.compact, borderOpacity: nil) {
            Text("Historical Snapshot Notice")
                .font(DS.Typography.Chrome.caption)
        }
    }
    .padding(DS.Space.md)
    .background(DS.Color.Chrome.grouped)
}
