import SwiftUI

struct ProviderSettings: View {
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
                            Spacer(minLength: DS.Space.xxs)
                            if profile.isDefault {
                                ReaderPillBadge(title: "默认")
                            }
                            if let passed = profile.lastTestSucceeded {
                                Image(systemName: passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                    .font(DS.Typography.Chrome.caption2)
                                    .foregroundStyle(passed ? DS.Color.Chrome.brand : DS.Color.Chrome.warning)
                                    .accessibilityLabel(passed ? "连接已验证" : "最近测试未通过")
                            }
                        }
                        Text("\(profile.kind.displayName) · \(profile.modelID)")
                            .font(DS.Typography.Chrome.caption2)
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
                        .foregroundStyle(result.succeeded ? DS.Color.Chrome.brand : DS.Color.Chrome.destructive)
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
                    .font(DS.Typography.Chrome.caption)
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

extension ProviderKind {
    var displayName: String {
        switch self {
        case .appleOnDevice: "Apple On-device"
        case .openAIResponses: "OpenAI Responses"
        case .anthropicMessages: "Anthropic Messages"
        }
    }
}
