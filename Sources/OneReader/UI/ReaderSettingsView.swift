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

private struct ReadingAppearanceSettings: View {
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
                LabeledContent("行宽 \(Int(min(max(model.preferences.lineWidth, 520), ReaderTheme.proseMaxWidth))) pt") {
                    Slider(
                        value: Binding(
                            get: { min(max(model.preferences.lineWidth, 520), ReaderTheme.proseMaxWidth) },
                            set: { model.preferences.lineWidth = $0 }
                        ),
                        in: 520...ReaderTheme.proseMaxWidth,
                        step: 20
                    )
                }
                LabeledContent("行距 \(Int(model.preferences.lineSpacing)) pt") {
                    Slider(value: $model.preferences.lineSpacing, in: 0...18, step: 1)
                }
            }

            Section("默认高亮颜色") {
                HStack(spacing: 12) {
                    ForEach(HighlightColor.allCases) { color in
                        let isSelected = model.preferences.defaultHighlightColor == color
                        Button {
                            model.preferences.defaultHighlightColor = color
                        } label: {
                            Circle()
                                .fill(InlineHighlightSupport.swatchColor(for: color))
                                .frame(width: 22, height: 22)
                                .overlay {
                                    if isSelected {
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(0.8), lineWidth: 2)
                                            .padding(-3)
                                    }
                                }
                                .frame(minWidth: 30, minHeight: 30)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(color.title)设为默认高亮颜色")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .help(color.title)
                    }
                    Spacer()
                    Text(model.preferences.defaultHighlightColor.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("PDF") {
                LabeledContent("默认缩放 \(Int(model.preferences.pdfScale * 100))%") {
                    Slider(value: $model.preferences.pdfScale, in: 0.5...2.5, step: 0.05)
                }
                Text("100% 表示适合阅读区域宽度。阅读时可用双指缩放、快捷键或 PDF 缩放按钮调整。")
                    .font(.caption)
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

private struct ProviderSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectionID: String?
    @State private var displayName = ""
    @State private var kind: ProviderKind = .appleOnDevice
    @State private var endpoint = ""
    @State private var modelID = ""
    @State private var secret = ""
    @State private var isDefault = true
    @State private var contextWindow = 32_000
    @State private var timeoutSeconds = 120.0
    @State private var draftID = UUID().uuidString.lowercased()
    @State private var isDeleteConfirmationPresented = false

    var body: some View {
        Group {
#if os(macOS)
            HSplitView {
                providerSidebar
                    .frame(minWidth: 200, idealWidth: 230)
                providerForm
                    .frame(minWidth: 440)
            }
#else
            NavigationStack {
                providerForm
                    .navigationTitle("模型")
            }
#endif
        }
        .onAppear {
            selectionID = model.providerProfiles.first?.id
            loadSelection()
        }
        .onChange(of: selectionID) { _, _ in loadSelection() }
        .onChange(of: model.providerProfiles.map(\.id)) { _, ids in
            if selectionID == nil || !ids.contains(selectionID!) {
                self.selectionID = ids.first
                loadSelection()
            }
        }
        .confirmationDialog(
            "删除模型配置？",
            isPresented: $isDeleteConfirmationPresented,
            presenting: existingProfile
        ) { profile in
            Button("删除“\(profile.displayName)”", role: .destructive) {
                model.deleteProviderProfile(profile.id)
            }
            Button("取消", role: .cancel) {}
        } message: { profile in
            Text("将移除“\(profile.displayName)”配置及其在设备钥匙串中保存的 API Key，不影响任何本地文档、标注或已有译文缓存。")
        }
    }

    private var providerSidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selectionID) {
                ForEach(model.providerProfiles) { profile in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(profile.displayName)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if profile.isDefault {
                                Text("默认")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(ReaderTheme.teal)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(ReaderTheme.teal.opacity(0.12), in: Capsule())
                            }
                            if let passed = profile.lastTestSucceeded {
                                Image(systemName: passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(passed ? ReaderTheme.teal : .orange)
                                    .accessibilityLabel(passed ? "连接已验证" : "最近测试未通过")
                            }
                        }
                        Text("\(profile.kind.displayName) · \(profile.modelID)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .tag(profile.id)
                }
            }
            Divider()
            Button {
                resetDraft()
            } label: {
                Label("新建模型配置", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .buttonStyle(.plain)
        }
    }

    private var providerForm: some View {
        Form {
#if os(iOS)
            Section("模型配置") {
                Picker("配置", selection: $selectionID) {
                    Text("新建模型配置").tag(String?.none)
                    ForEach(model.providerProfiles) { profile in
                        Text(profile.isDefault ? "\(profile.displayName)（默认）" : profile.displayName)
                            .tag(String?.some(profile.id))
                    }
                }
                Button("新建模型配置", systemImage: "plus") { resetDraft() }
            }
#endif
            Section("模型服务") {
                TextField("名称", text: $displayName)
                Picker("类型", selection: $kind) {
                    ForEach(ProviderKind.allCases, id: \.self) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                TextField(modelIDPlaceholder, text: $modelID)
                if kind != .appleOnDevice {
                    TextField("服务地址（留空使用默认值）", text: $endpoint)
                }
                if kind.requiresSecret {
                    SecureField(
                        existingProfile?.keychainReference == nil
                            ? "API Key"
                            : "API Key（留空保持不变）",
                        text: $secret
                    )
                }
                Toggle("设为全局默认", isOn: $isDefault)
            }

            Section("运行边界") {
                Stepper(
                    "上下文窗口 \(contextWindow.formatted()) tokens",
                    value: $contextWindow,
                    in: 8_000...1_000_000,
                    step: 8_000
                )
                Stepper(
                    "超时 \(Int(timeoutSeconds)) 秒",
                    value: $timeoutSeconds,
                    in: 10...600,
                    step: 10
                )
            }

            Section {
                HStack {
                    Button("连接与工具能力测试") {
                        model.testProvider(draftProfile, secret: secret)
                    }
                    .disabled(!isDraftValid || model.providerTestInFlightID != nil)
                    if model.providerTestInFlightID != nil {
                        ProgressView()
                            .controlSize(.small)
                    }
                    if let result = model.providerTestResult,
                       result.profileID == draftProfile.id {
                        Label(
                            result.succeeded ? "通过" : "失败：\(result.category)",
                            systemImage: result.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill"
                        )
                        .foregroundStyle(result.succeeded ? ReaderTheme.teal : .red)
                    }
                    Spacer()
                    if existingProfile != nil {
                        Button("删除…", role: .destructive) {
                            isDeleteConfirmationPresented = true
                        }
                        .accessibilityIdentifier("provider-delete-button")
                    }
                    Button("保存") {
                        model.saveProviderProfile(draftProfile, secret: secret)
                        secret = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isDraftValid)
                    .accessibilityIdentifier("provider-save-button")
                }
            }

            Section {
                Text("API Key 只写入设备钥匙串，不随 iCloud 同步。数据库与日志只保存引用；核心阅读、目录、搜索、标注和本地 OCR 无需配置模型。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var modelIDPlaceholder: String {
        switch kind {
        case .appleOnDevice: "模型 ID（例如 apple-on-device）"
        case .openAIResponses: "模型 ID（例如 gpt-5-mini）"
        case .anthropicMessages: "模型 ID（例如 claude-sonnet-4-5）"
        }
    }

    private var existingProfile: ProviderProfile? {
        guard let selectionID else { return nil }
        return model.providerProfiles.first { $0.id == selectionID }
    }

    private var draftProfile: ProviderProfile {
        ProviderProfile(
            id: existingProfile?.id ?? draftID,
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind,
            endpoint: endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
            modelID: modelID.trimmingCharacters(in: .whitespacesAndNewlines),
            keychainReference: existingProfile?.keychainReference,
            isDefault: isDefault,
            contextWindow: contextWindow,
            timeoutSeconds: timeoutSeconds,
            capabilities: existingProfile?.capabilities ?? [],
            lastTestedAt: existingProfile?.lastTestedAt,
            lastTestSucceeded: existingProfile?.lastTestSucceeded,
            createdAt: existingProfile?.createdAt ?? .now,
            updatedAt: .now
        )
    }

    private var isDraftValid: Bool {
        !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!kind.requiresSecret
                || !secret.isEmpty
                || existingProfile?.keychainReference != nil)
            && (endpoint.isEmpty || URL(string: endpoint) != nil)
    }

    private func loadSelection() {
        guard let profile = existingProfile else {
            resetDraft()
            return
        }
        displayName = profile.displayName
        kind = profile.kind
        endpoint = profile.endpoint?.absoluteString ?? ""
        modelID = profile.modelID
        secret = ""
        isDefault = profile.isDefault
        contextWindow = profile.contextWindow ?? 32_000
        timeoutSeconds = profile.timeoutSeconds
    }

    private func resetDraft() {
        draftID = UUID().uuidString.lowercased()
        selectionID = nil
        displayName = ""
        kind = .appleOnDevice
        endpoint = ""
        modelID = ""
        secret = ""
        isDefault = model.providerProfiles.isEmpty
        contextWindow = 32_000
        timeoutSeconds = 120
    }
}

private struct AboutAndStorageSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isLicenseSheetPresented = false

    private static let thirdPartyPackages: [(name: String, version: String, license: String)] = [
        ("GRDB.swift", "7.10.0", "MIT"),
        ("ZIPFoundation", "0.9.20", "MIT"),
        ("SwiftSoup", "2.13.9", "MIT"),
        ("swift-markdown", "0.8.0", "Apache-2.0"),
        ("swift-cmark", "0.8.0", "BSD-2-Clause & MIT"),
    ]

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(ReaderTheme.accentMuted)
                        Image(systemName: "books.vertical.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(ReaderTheme.accent)
                    }
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("OneReader")
                            .font(.headline)
                        Text("版本 \(appVersionDescription)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(
                            "数据架构 v\(LibraryDatabase.schemaVersion) · 适配器 v\(LibraryDatabase.adapterSchemaVersion) · 阅读助手 v\(LibraryDatabase.agentRuntimeSchemaVersion)"
                        )
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("本机存储与维护") {
                LabeledContent("阅读空间与来源") {
                    Text("\(model.spaces.count) 个空间 · \(model.sources.count) 份来源")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("托管原始快照") {
                    Text(formattedBytes(model.storageSummary.managedBytes))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("派生索引与缓存") {
                    Text(formattedBytes(model.storageSummary.derivedBytes))
                        .foregroundStyle(.secondary)
                }
                LabeledContent("资料库数据库") {
                    Text(formattedBytes(model.storageSummary.databaseBytes))
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button {
                        Task { await model.performManualStorageMaintenance() }
                    } label: {
                        Label("整理孤立缓存与过期同步墓碑", systemImage: "internaldrive")
                    }
                    .disabled(model.isRunningStorageMaintenance)
                    .accessibilityIdentifier("settings-storage-maintenance-button")
                    if model.isRunningStorageMaintenance {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                if let message = model.lastStorageMaintenanceMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("隐私与数据主权") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• 100% 本机优先：核心阅读、全文搜索、标注与本地 Vision OCR 完全离线工作，不收集任何遥测或广告追踪数据。")
                    Text("• 显式披露：仅在你主动发起 AI 问答、路线整理或双语翻译并确认发送范围后，才会将声明片段发往你指定的模型服务。")
                    Text("• 私有同步：开启 iCloud 同步后，数据仅保存在你的个人 iCloud 私有数据库，API Key 始终保留在本机钥匙串。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("开源许可与第三方致谢") {
                LabeledContent("OneReader 许可协议") {
                    Text("Apache License 2.0")
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("已锁定的 5 项开源依赖") {
                    ForEach(Self.thirdPartyPackages, id: \.name) { pkg in
                        LabeledContent(pkg.name) {
                            Text("\(pkg.version) · \(pkg.license)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Button("查看完整开源许可与版权声明…") {
                    isLicenseSheetPresented = true
                }
                .accessibilityIdentifier("settings-open-source-notices-button")
            }
        }
        .formStyle(.grouped)
#if os(macOS)
        .padding()
#endif
        .onAppear {
            model.refreshStorageSummary()
        }
        .sheet(isPresented: $isLicenseSheetPresented) {
            OpenSourceNoticesSheet()
        }
    }

    private var appVersionDescription: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let short, let build, !short.isEmpty, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return "0.6.1 (11)"
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

private struct OpenSourceNoticesSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(Self.fullNoticesText)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(20)
            }
            .navigationTitle("开源许可与版权声明")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
#if os(macOS)
        .frame(minWidth: 560, idealWidth: 660, minHeight: 460, idealHeight: 600)
#endif
    }

    private static var fullNoticesText: String {
        var sections: [String] = []
        if let bundledLicense = readBundledText(name: "LICENSE", ext: nil) {
            sections.append("=== OneReader (Apache License 2.0) ===\n\n\(bundledLicense)")
        } else {
            sections.append("""
            === OneReader ===
            Licensed under the Apache License, Version 2.0 (the "License");
            you may not use this software except in compliance with the License.
            You may obtain a copy of the License at http://www.apache.org/licenses/LICENSE-2.0
            """)
        }

        sections.append("""
        === GRDB.swift (7.10.0) — MIT License ===
        Copyright (C) 2015-2025 Gwendal Roué

        === ZIPFoundation (0.9.20) — MIT License ===
        Copyright (c) 2017-2025 Thomas Zoechling (https://www.peakstep.com)

        === SwiftSoup (2.13.9) — MIT License ===
        Copyright (c) 2009-2025 Jonathan Hedley <https://jsoup.org/>
        Copyright (c) 2016-2025 Nabil Chatbi (Swift port)

        MIT License Terms (GRDB.swift, ZIPFoundation, SwiftSoup):
        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the Software is
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
        SOFTWARE.

        === swift-markdown (0.8.0) — Apache License 2.0 NOTICE ===
        The Swift Markdown Project (https://github.com/apple/swift-markdown)
        Copyright (c) 2021 Apple Inc. and the Swift project authors
        Licensed under the Apache License, Version 2.0 with Runtime Library Exception.

        === swift-cmark (0.8.0) — BSD-2-Clause License ===
        Copyright (c) 2014, John MacFarlane. All rights reserved.

        Redistribution and use in source and binary forms, with or without
        modification, are permitted provided that the following conditions are met:
        * Redistributions of source code must retain the above copyright notice,
          this list of conditions and the following disclaimer.
        * Redistributions in binary form must reproduce the above copyright notice,
          this list of conditions and the following disclaimer in the documentation
          and/or other materials provided with the distribution.

        THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
        AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
        IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
        ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE
        LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
        CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
        SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
        INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
        CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
        ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
        POSSIBILITY OF SUCH DAMAGE.
        """)
        return sections.joined(separator: "\n\n")
    }

    private static func readBundledText(name: String, ext: String?) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

private extension ProviderKind {
    var displayName: String {
        switch self {
        case .appleOnDevice: "Apple On-device"
        case .openAIResponses: "OpenAI Responses"
        case .anthropicMessages: "Anthropic Messages"
        }
    }
}
