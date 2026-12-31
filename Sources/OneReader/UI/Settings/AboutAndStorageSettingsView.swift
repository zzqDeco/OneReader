import SwiftUI

struct AboutAndStorageSettingsView: View {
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
                HStack(spacing: DS.Space.sm + 2) {
                    ZStack {
                        DS.Radius.shape(DS.Radius.card)
                            .fill(DS.Color.Chrome.brandMuted)
                        Image(systemName: "books.vertical.fill")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(DS.Color.Chrome.brand)
                    }
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("OneReader")
                            .font(DS.Typography.Chrome.sectionTitle)
                        Text("版本 \(appVersionDescription)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(
                            "数据架构 v\(LibraryDatabase.schemaVersion) · 适配器 v\(LibraryDatabase.adapterSchemaVersion) · 阅读助手 v\(LibraryDatabase.agentRuntimeSchemaVersion)"
                        )
                        .font(DS.Typography.Chrome.monoCaption2)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, DS.Space.xxs)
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
                        .font(DS.Typography.Chrome.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("隐私与数据主权") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• 100% 本机优先：核心阅读、全文搜索、标注与本地 Vision OCR 完全离线工作，不收集任何遥测或广告追踪数据。")
                    Text("• 显式披露：仅在你主动发起 AI 问答、路线整理或双语翻译并确认发送范围后，才会将声明片段发往你指定的模型服务。")
                    Text("• 私有同步：开启 iCloud 同步后，数据仅保存在你的个人 iCloud 私有数据库，API Key 始终保留在本机钥匙串。")
                }
                .font(DS.Typography.Chrome.caption)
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
                                .font(DS.Typography.Chrome.monoCaption)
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

struct OpenSourceNoticesSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.lg - 2) {
                    Text(Self.fullNoticesText)
                        .font(DS.Typography.Chrome.monoCaption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(DS.Space.lg)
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
