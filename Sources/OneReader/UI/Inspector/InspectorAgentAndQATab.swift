import SwiftUI

struct InspectorActivityTab: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if model.waitingAgentRun != nil {
                ReaderNoticeBanner(
                    tone: .warning,
                    title: attentionTitle,
                    subtitle: attentionDescription,
                    systemImage: "exclamationmark.shield",
                    isEmphasizedTitle: true
                ) {
                    if model.waitingAgentAttentionKind == .adapterCandidate {
                        Button("保留基础方案") { model.dismissWaitingAgentRun() }
                    }
                    if model.waitingAgentAttentionKind == .interrupted {
                        Button("放弃任务") { model.abandonInterruptedAgentRun() }
                    }
                    Button(
                        model.waitingAgentAttentionKind == .interrupted
                            ? "恢复任务"
                            : "确认并继续"
                    ) { model.confirmWaitingAgentRun() }
                        .buttonStyle(.borderedProminent)
                }
                Divider()
            }

            if model.activity.isEmpty {
                ContentUnavailableView(
                    "还没有运行活动",
                    systemImage: "waveform.path",
                    description: Text("这里记录来源整理、索引、引用验证和阅读路线的执行结果。")
                )
            } else {
                List(model.activity) { item in
                    ActivityRow(item: item)
                }
                .listStyle(.inset)
            }

            Divider()
            if model.spaceSupportsAgentEvidence {
                HStack {
                    Button("生成阅读结构") { model.launchIntentAgentPipeline() }
                        .buttonStyle(.borderedProminent)
                    Spacer()
                    Button("取消") { model.cancelAgentRun() }
                        .disabled(!model.agentRuns.contains {
                            $0.state == .running || $0.state == .queued
                        })
                }
                .padding(DS.Space.sm)
            } else {
                Label(
                    "系统预览只提供来源级书签和笔记，不支持正文引用或智能问答",
                    systemImage: "eye"
                )
                .font(DS.Typography.Chrome.caption)
                .foregroundStyle(.secondary)
                .padding(DS.Space.sm)
            }
        }
    }

    private var attentionTitle: String {
        switch model.waitingAgentAttentionKind {
        case .disclosure: "需要确认数据外发"
        case .adapterCandidate: "需要确认适配器候选"
        case .interrupted: "整理任务已中断"
        case nil: "整理任务需要处理"
        }
    }

    private var attentionDescription: String {
        switch model.waitingAgentAttentionKind {
        case .disclosure:
            "远程模型将读取运行详情中列出的原文片段；确认后才会继续。"
        case .adapterCandidate:
            "候选置信度未达到自动采用阈值，基础适配器会继续工作。"
        case .interrupted:
            "应用重启或任务中断后不会自动重放网络操作；请确认是否恢复。"
        case nil:
            "请查看运行详情后决定是否继续。"
        }
    }
}

struct InspectorAskTab: View {
    @EnvironmentObject private var model: AppModel
    let onOpenProviderSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if model.isEvidenceQARunning {
                ReaderNoticeBanner(
                    tone: .brand,
                    title: "正在检索原文证据并生成回答…",
                    systemImage: "sparkles",
                    showsProgress: true
                ) {
                    Button("取消") {
                        model.cancelAgentRun()
                    }
                    .buttonStyle(.borderless)
                    .font(DS.Typography.Chrome.caption)
                    .accessibilityIdentifier("ask-cancel-run-button")
                }
                Divider()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.sm + 2) {
                    if let currentQA = model.currentEvidenceQA {
                        EvidenceQACard(
                            qa: currentQA,
                            onOpenCitation: { model.openEvidenceCitation($0) },
                            onSaveAsNote: { model.saveEvidenceQAAsNote(currentQA, citationIndex: $0) }
                        )

                        let previousItems = model.evidenceQAHistory.filter { $0.id != currentQA.id }
                        if !previousItems.isEmpty {
                            Divider()
                            VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
                                Label("历史问答记录", systemImage: "clock.arrow.circlepath")
                                    .font(DS.Typography.Chrome.sectionTitle)
                                ForEach(previousItems) { item in
                                    EvidenceQACard(
                                        qa: item,
                                        onOpenCitation: { model.openEvidenceCitation($0) },
                                        onSaveAsNote: { model.saveEvidenceQAAsNote(item, citationIndex: $0) }
                                    )
                                }
                            }
                        }
                    } else {
                        ContentUnavailableView {
                            Label("带证据问答", systemImage: "sparkles")
                        } description: {
                            Text("回答只会引用当前版本中已经验证、可以跳转的原文。")
                        } actions: {
                            if model.activeProvider == nil {
                                Button("配置模型…") {
                                    onOpenProviderSettings()
                                }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("ask-configure-provider-button")
                            }
                        }
                        .frame(minHeight: 300)
                    }
                }
                .padding(DS.Space.sm + 1)
            }
            Divider()
            VStack(spacing: DS.Space.xs + 1) {
                TextEditor(text: $model.inspectorQuestionDraft)
                    .font(DS.Typography.Chrome.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 58, maxHeight: 100)
                    .padding(DS.Space.xxs)
                    .background(DS.Color.Chrome.raised, in: DS.Radius.shape(DS.Radius.compact))
                    .overlay {
                        DS.Radius.shape(DS.Radius.compact).strokeBorder(.separator)
                    }
                    .accessibilityLabel("向阅读助手提问")
                HStack {
                    if let provider = model.activeProvider {
                        Text(provider.displayName)
                            .font(DS.Typography.Chrome.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("配置模型…") {
                            onOpenProviderSettings()
                        }
                        .buttonStyle(.borderless)
                        .font(DS.Typography.Chrome.caption)
                        .foregroundStyle(DS.Color.Chrome.brand)
                        .accessibilityIdentifier("ask-footer-configure-provider-button")
                    }
                    Spacer()
                    Button {
                        model.askAgent(model.inspectorQuestionDraft)
                        model.inspectorQuestionDraft = ""
                    } label: {
                        ReaderActionLabel(title: "提问", systemImage: "arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        model.activeProvider == nil
                            || model.isEvidenceQARunning
                            || model.inspectorQuestionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
            .padding(DS.Space.sm)
        }
    }
}

struct EvidenceQACard: View {
    let qa: CompletedEvidenceQA
    let onOpenCitation: (Locator) -> Void
    let onSaveAsNote: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
            HStack(alignment: .top, spacing: DS.Space.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(qa.question)
                        .font(.subheadline.weight(.semibold))
                    Text(qa.createdAt, style: .time)
                        .font(DS.Typography.Chrome.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: DS.Space.xxs)
                Button("存为笔记") {
                    onSaveAsNote(0)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(qa.answer.citations.isEmpty)
            }

            Text(qa.answer.answer)
                .font(DS.Typography.Chrome.callout)
                .textSelection(.enabled)

            if !qa.answer.citations.isEmpty {
                Divider()
                Text("证据")
                    .font(DS.Typography.Chrome.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(Array(qa.answer.citations.enumerated()), id: \.element.id) { index, citation in
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            onOpenCitation(citation.locator)
                        } label: {
                            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                                Text("“\(citation.quote)”")
                                    .foregroundStyle(.primary)
                                    .lineLimit(4)
                                Text(citation.locator.conciseDescription)
                                    .font(DS.Typography.Chrome.monoCaption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)

                        if qa.answer.citations.count > 1 {
                            HStack {
                                Spacer()
                                Button("按此引证存为笔记") {
                                    onSaveAsNote(index)
                                }
                                .buttonStyle(.plain)
                                .font(DS.Typography.Chrome.caption2)
                                .foregroundStyle(DS.Color.Chrome.brand)
                            }
                        }
                    }
                    .readerCard(
                        tone: .regularMaterial,
                        radius: DS.Radius.compact,
                        padding: DS.Space.xs + 1,
                        borderOpacity: nil
                    )
                }
            }

            ForEach(qa.answer.limitations, id: \.self) { limitation in
                Label(limitation, systemImage: "info.circle")
                    .font(DS.Typography.Chrome.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .readerCard(
            tone: .thinMaterial,
            radius: DS.Radius.card,
            padding: DS.Space.sm,
            borderOpacity: DS.Border.standardOpacity
        )
    }
}

struct ActivityRow: View {
    let item: ReaderActivityItem

    var body: some View {
        HStack(alignment: .top, spacing: DS.Space.xs + 2) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.phase)
                    .font(DS.Typography.Chrome.cardTitle)
                Text(item.message)
                    .font(DS.Typography.Chrome.caption)
                    .foregroundStyle(.secondary)
                if !auditSummary.isEmpty {
                    DisclosureGroup("运行详情") {
                        Text(auditSummary)
                            .font(DS.Typography.Chrome.monoCaption2)
                            .foregroundStyle(.tertiary)
                            .textSelection(.enabled)
                            .padding(.top, 3)
                    }
                    .font(DS.Typography.Chrome.caption2)
                }
                Text(item.date, style: .time)
                    .font(DS.Typography.Chrome.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var auditSummary: String {
        let labels: [(String, String)] = [
            ("sourceID", "来源"),
            ("snapshotID", "版本"),
            ("adapterID", "阅读方式"),
            ("locatorDigest", "位置"),
            ("sentByteRange", "字节范围"),
        ]
        return labels.compactMap { key, label in
            guard let value = item.metadata[key], !value.isEmpty else { return nil }
            let displayed = key == "locatorDigest" ? String(value.prefix(12)) : value
            return "\(label): \(displayed)"
        }.joined(separator: "  ·  ")
    }

    private var symbol: String {
        switch item.state {
        case .pending: "clock"
        case .running: "arrow.triangle.2.circlepath"
        case .completed: "checkmark.circle.fill"
        case .attention: "exclamationmark.circle"
        case .failed: "xmark.circle.fill"
        }
    }

    private var color: Color {
        switch item.state {
        case .pending, .running: DS.Color.Chrome.warning
        case .completed: DS.Color.Chrome.brand
        case .attention: .yellow
        case .failed: DS.Color.Chrome.destructive
        }
    }
}
