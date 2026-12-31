import SwiftUI

/// Shared live appearance controls used in the desktop popover and compact iPhone sheet.
struct ReaderAppearancePanel: View {
    @EnvironmentObject private var model: AppModel
    let showsLineWidth: Bool
    let showsTypography: Bool
    var onOpenBilingualReading: (() -> Void)? = nil

    var body: some View {
        Form {
            Section("主题") {
                Picker("主题", selection: $model.preferences.theme) {
                    ForEach(ReaderThemePreference.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if showsTypography {
                Section("排版") {
                    Picker("字体", selection: $model.preferences.fontFamily) {
                        ForEach(ReaderFontFamily.allCases) { family in
                            Text(family.title).tag(family)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("字号")
                            Spacer()
                            Button {
                                model.preferences.fontSize = max(12, model.preferences.fontSize - 1)
                            } label: {
                                Image(systemName: "textformat.size.smaller")
                                    .frame(minWidth: 28, minHeight: 28)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("缩小字号")
                            Text("\(Int(model.preferences.fontSize)) pt")
                                .font(.callout.monospacedDigit())
                                .frame(minWidth: 44)
                            Button {
                                model.preferences.fontSize = min(30, model.preferences.fontSize + 1)
                            } label: {
                                Image(systemName: "textformat.size.larger")
                                    .frame(minWidth: 28, minHeight: 28)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("放大字号")
                        }
                        Slider(value: $model.preferences.fontSize, in: 12...30, step: 1)
                    }

                    LabeledContent("行距 \(Int(model.preferences.lineSpacing)) pt") {
                        Slider(value: $model.preferences.lineSpacing, in: 0...18, step: 1)
                    }

                    if showsLineWidth {
                        LabeledContent("行宽 \(Int(min(max(model.preferences.lineWidth, DS.Metrics.proseMinWidth), DS.Metrics.proseMaxWidth))) pt") {
                            Slider(
                                value: Binding(
                                    get: { min(max(model.preferences.lineWidth, DS.Metrics.proseMinWidth), DS.Metrics.proseMaxWidth) },
                                    set: { model.preferences.lineWidth = $0 }
                                ),
                                in: DS.Metrics.proseMinWidth...DS.Metrics.proseMaxWidth,
                                step: 20
                            )
                        }
                    }
                }
            }

            Section("默认高亮颜色") {
                HighlightSwatchPicker(
                    selectedColor: model.preferences.defaultHighlightColor,
                    size: .regular,
                    labelSuffix: "设为默认高亮颜色",
                    showsSelectedTitle: true
                ) { color in
                    model.preferences.defaultHighlightColor = color
                }
            }

            if model.isBilingualReadingAvailable {
                Section {
                    Button {
                        if let onOpenBilingualReading {
                            onOpenBilingualReading()
                        } else {
                            model.openBilingualReading(useSelection: false)
                        }
                    } label: {
                        Label("打开双语对照", systemImage: "character.book.closed")
                    }
                    .disabled(!model.canTranslateCurrentPresentation)
                }
            }

            Section {
                Button("恢复默认阅读排版") {
                    model.preferences = ReaderPreferences()
                }
                .disabled(model.preferences == ReaderPreferences())
                .accessibilityIdentifier("appearance-reset-defaults")
            }
        }
        .formStyle(.grouped)
    }
}
