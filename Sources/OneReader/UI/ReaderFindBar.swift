import SwiftUI

struct ReaderFindBar: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                TextField("在当前材料中查找…", text: $model.readerFindQuery)
                    .textFieldStyle(.plain)
                    .focused($isSearchFieldFocused)
                    .onSubmit {
                        if model.readerFindMatches.isEmpty {
                            model.performReaderFind()
                        } else {
                            model.selectNextReaderFindMatch()
                        }
                    }
                    .accessibilityLabel("在当前材料中查找")
                    .accessibilityIdentifier("reader-find-field")
                if !model.readerFindQuery.isEmpty {
                    Button {
                        model.readerFindQuery = ""
                        model.performReaderFind()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空查找词")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(ReaderTheme.window, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
            }

            Group {
                if model.isReaderFindSearching {
                    ProgressView()
                        .controlSize(.small)
                } else if !model.readerFindQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(matchStatusText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(model.readerFindMatches.isEmpty ? .secondary : .primary)
                        .accessibilityIdentifier("reader-find-count")
                }
            }
            .frame(minWidth: 52, alignment: .trailing)

            HStack(spacing: 4) {
                Button {
                    model.selectPreviousReaderFindMatch()
                } label: {
                    Image(systemName: "chevron.up")
                        .frame(minWidth: 26, minHeight: 26)
                }
                .disabled(model.readerFindMatches.isEmpty)
                .help("上一个匹配 (⇧⌘G)")
                .accessibilityLabel("上一个匹配")
                .accessibilityIdentifier("reader-find-previous")

                Button {
                    model.selectNextReaderFindMatch()
                } label: {
                    Image(systemName: "chevron.down")
                        .frame(minWidth: 26, minHeight: 26)
                }
                .disabled(model.readerFindMatches.isEmpty)
                .help("下一个匹配 (⌘G)")
                .accessibilityLabel("下一个匹配")
                .accessibilityIdentifier("reader-find-next")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                model.dismissReaderFind()
            } label: {
                Image(systemName: "xmark")
                    .frame(minWidth: 26, minHeight: 26)
            }
            .buttonStyle(.borderless)
            .help("关闭查找 (Esc)")
            .accessibilityLabel("关闭查找")
            .accessibilityIdentifier("reader-find-close")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .onAppear {
            isSearchFieldFocused = true
        }
        .onChange(of: model.readerFindFocusToken) { _, _ in
            isSearchFieldFocused = true
        }
        .onChange(of: model.readerFindQuery) { _, _ in
            model.scheduleReaderFind()
        }
#if os(macOS)
        .onExitCommand {
            model.dismissReaderFind()
        }
#endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader-find-bar")
    }

    private var matchStatusText: String {
        guard !model.readerFindMatches.isEmpty else { return "无匹配" }
        let displayIndex = min(model.readerFindCurrentIndex + 1, model.readerFindMatches.count)
        return "\(displayIndex) / \(model.readerFindMatches.count)"
    }
}
