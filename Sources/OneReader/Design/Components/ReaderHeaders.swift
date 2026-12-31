import SwiftUI

struct ReaderSectionHeading: View {
    let title: String
    var systemImage: String? = nil
    var count: Int? = nil

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(DS.Color.Chrome.brand)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(DS.Typography.Chrome.sectionTitle)
            if let count {
                Text("\(count)")
                    .font(DS.Typography.Chrome.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

struct ReaderPanelHeading: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.sm) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(DS.Color.Chrome.brand)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(title)
                    .font(DS.Typography.Chrome.sectionTitle)
                Text(subtitle)
                    .font(DS.Typography.Chrome.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
