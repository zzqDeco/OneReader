import SwiftUI

struct ReaderSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView(selection: $model.selectedSettingsTab) {
            ReadingAppearanceSettings()
                .environmentObject(model)
                .tabItem { Label("阅读", systemImage: "textformat.size") }
                .tag(ReaderSettingsTab.appearance)

            ProviderSettings()
                .environmentObject(model)
                .tabItem { Label("模型", systemImage: "sparkles") }
                .tag(ReaderSettingsTab.provider)

            CloudSyncSettingsView()
                .environmentObject(model)
                .tabItem { Label("同步", systemImage: "icloud") }
                .tag(ReaderSettingsTab.sync)

            AboutAndStorageSettingsView()
                .environmentObject(model)
                .tabItem { Label("关于", systemImage: "info.circle") }
                .tag(ReaderSettingsTab.about)
        }
#if os(macOS)
        .frame(width: 700, height: 540)
#endif
    }
}

struct ReadingAppearanceSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section("阅读主题") {
                Picker("主题", selection: $model.preferences.theme) {
                    ForEach(ReaderThemePreference.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("排版") {
                Picker("字体", selection: $model.preferences.fontFamily) {
                    ForEach(ReaderFontFamily.allCases) { family in
                        Text(family.title).tag(family)
                    }
                }
                .pickerStyle(.segmented)
                LabeledContent("字号 \(Int(model.preferences.fontSize)) pt") {
                    Slider(value: $model.preferences.fontSize, in: 12...30, step: 1)
                }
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
                LabeledContent("行距 \(Int(model.preferences.lineSpacing)) pt") {
                    Slider(value: $model.preferences.lineSpacing, in: 0...18, step: 1)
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

            Section("PDF") {
                LabeledContent("默认缩放 \(Int(model.preferences.pdfScale * 100))%") {
                    Slider(value: $model.preferences.pdfScale, in: 0.5...2.5, step: 0.05)
                }
                Text("100% 表示适合阅读区域宽度。阅读时可用双指缩放、快捷键或 PDF 缩放按钮调整。")
                    .font(DS.Typography.Chrome.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("恢复默认阅读排版") {
                    model.preferences = ReaderPreferences()
                }
                .disabled(model.preferences == ReaderPreferences())
                .accessibilityIdentifier("settings-reset-appearance")
            }
        }
        .formStyle(.grouped)
#if os(macOS)
        .padding()
#endif
    }
}
