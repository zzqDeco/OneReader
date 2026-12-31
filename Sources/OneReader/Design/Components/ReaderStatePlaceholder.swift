import SwiftUI

/// Formats FTS5 search snippets delimited by ASCII record/unit separators without
/// mangling literal brackets such as `[1]` or `items[0]` in source text.
enum SearchSnippetFormatter {
    static let matchStart = SearchSnippetMarkers.matchStart
    static let matchEnd = SearchSnippetMarkers.matchEnd

    static func plainText(_ raw: String) -> String {
        SearchSnippetMarkers.strip(raw)
    }

    static func attributed(_ raw: String) -> AttributedString {
        var result = AttributedString()
        var remaining = raw[...]
        while !remaining.isEmpty {
            guard let startRange = remaining.range(of: matchStart) else {
                result.append(
                    AttributedString(String(remaining).replacingOccurrences(of: matchEnd, with: ""))
                )
                break
            }
            if startRange.lowerBound > remaining.startIndex {
                let prefix = String(remaining[..<startRange.lowerBound])
                    .replacingOccurrences(of: matchEnd, with: "")
                result.append(AttributedString(prefix))
            }
            let afterStart = remaining[startRange.upperBound...]
            guard let endRange = afterStart.range(of: matchEnd) else {
                var highlighted = AttributedString(String(afterStart))
                highlighted.inlinePresentationIntent = .stronglyEmphasized
                highlighted.foregroundColor = DS.Color.Chrome.brand
                result.append(highlighted)
                break
            }
            var highlighted = AttributedString(String(afterStart[..<endRange.lowerBound]))
            highlighted.inlinePresentationIntent = .stronglyEmphasized
            highlighted.foregroundColor = DS.Color.Chrome.brand
            result.append(highlighted)
            remaining = afterStart[endRange.upperBound...]
        }
        return result
    }
}

struct SearchSnippetText: View {
    let rawSnippet: String
    var lineLimit: Int? = 3

    var body: some View {
        Text(SearchSnippetFormatter.attributed(rawSnippet))
            .font(DS.Typography.Chrome.callout)
            .foregroundStyle(.secondary)
            .lineLimit(lineLimit)
            .multilineTextAlignment(.leading)
    }
}

/// Unified loading / empty / error placeholder that keeps loading distinct from empty states.
struct ReaderStatePlaceholder<Actions: View>: View {
    enum Mode {
        case loading(title: String, detail: String? = nil)
        case empty(title: String, systemImage: String, detail: String)
    }

    let mode: Mode
    @ViewBuilder let actions: Actions

    init(mode: Mode, @ViewBuilder actions: () -> Actions) {
        self.mode = mode
        self.actions = actions()
    }

    var body: some View {
        switch mode {
        case .loading(let title, let detail):
            VStack(spacing: DS.Space.sm) {
                ProgressView()
                Text(title)
                    .font(DS.Typography.Chrome.callout)
                    .foregroundStyle(.secondary)
                if let detail {
                    Text(detail)
                        .font(DS.Typography.Chrome.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        case .empty(let title, let systemImage, let detail):
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(detail)
            } actions: {
                actions
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension ReaderStatePlaceholder where Actions == EmptyView {
    init(mode: Mode) {
        self.init(mode: mode) { EmptyView() }
    }
}
