import SwiftUI

enum ReaderNoticeTone {
    case brand
    case warning
    case neutral
    case error

    var backgroundColor: Color {
        switch self {
        case .brand: DS.Color.Chrome.brand.opacity(0.09)
        case .warning: DS.Color.Chrome.warning.opacity(0.11)
        case .neutral: DS.Color.Chrome.mutedFill.opacity(0.6)
        case .error: DS.Color.Chrome.destructive.opacity(0.09)
        }
    }

    var iconColor: Color {
        switch self {
        case .brand: DS.Color.Chrome.brand
        case .warning: DS.Color.Chrome.warning
        case .neutral: .secondary
        case .error: DS.Color.Chrome.destructive
        }
    }
}

/// Unified inline banner for historical snapshot previews, background CloudKit
/// downloads, Agent disclosure prompts, and recoverable operational notices.
struct ReaderNoticeBanner<Actions: View>: View {
    let tone: ReaderNoticeTone
    let title: String
    var subtitle: String? = nil
    let systemImage: String
    var isEmphasizedTitle: Bool = false
    var showsProgress: Bool = false
    @ViewBuilder let actions: Actions

    init(
        tone: ReaderNoticeTone,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        isEmphasizedTitle: Bool = false,
        showsProgress: Bool = false,
        @ViewBuilder actions: () -> Actions
    ) {
        self.tone = tone
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.isEmphasizedTitle = isEmphasizedTitle
        self.showsProgress = showsProgress
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if Actions.self == EmptyView.self {
                headerLabel
                subtitleLabel
            } else if subtitle != nil || isEmphasizedTitle {
                headerLabel
                subtitleLabel
                ReaderAdaptiveActions {
                    actions
                }
            } else {
                ReaderSurfaceAdaptiveActions(horizontalSpacing: DS.Space.sm) {
                    headerLabel
                        .frame(maxWidth: .infinity, alignment: .leading)
                    actions
                }
            }
        }
        .padding(.horizontal, DS.Space.sm + 2)
        .padding(.vertical, subtitle == nil && !isEmphasizedTitle ? DS.Space.xs + 2 : DS.Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.backgroundColor)
    }

    @ViewBuilder
    private var subtitleLabel: some View {
        if let subtitle {
            Text(subtitle)
                .font(DS.Typography.Chrome.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headerLabel: some View {
        HStack(alignment: .center, spacing: DS.Space.xs) {
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: systemImage)
                    .foregroundStyle(tone.iconColor)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(isEmphasizedTitle ? DS.Typography.Chrome.sectionTitle : DS.Typography.Chrome.caption)
                .foregroundStyle(tone == .neutral ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension ReaderNoticeBanner where Actions == EmptyView {
    init(
        tone: ReaderNoticeTone,
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        isEmphasizedTitle: Bool = false,
        showsProgress: Bool = false
    ) {
        self.init(
            tone: tone,
            title: title,
            subtitle: subtitle,
            systemImage: systemImage,
            isEmphasizedTitle: isEmphasizedTitle,
            showsProgress: showsProgress
        ) {
            EmptyView()
        }
    }
}

#Preview("Notice Banners") {
    VStack(spacing: 0) {
        ReaderNoticeBanner(
            tone: .brand,
            title: "正在查看旧版原文 · 不会覆盖当前阅读进度",
            systemImage: "clock.arrow.circlepath"
        ) {
            Button("切回最新版") {}
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        Divider()
        ReaderNoticeBanner(
            tone: .neutral,
            title: "新版本内容正在后台同步，下载完成后将自动切换",
            systemImage: "icloud.and.arrow.down"
        )
    }
}
