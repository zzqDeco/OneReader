import SwiftUI

struct CloudSyncSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isResetConfirmationPresented = false

    private var status: SyncStatusSnapshot {
        model.syncStatus
    }

    var body: some View {
        Form {
            Section("iCloud 跨设备同步") {
                Toggle(
                    "启用原生 CloudKit 同步",
                    isOn: Binding(
                        get: { status.isEnabled },
                        set: { model.setCloudSyncEnabled($0) }
                    )
                )
                .accessibilityIdentifier("sync-enabled-toggle")

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: status.systemImage)
                        .foregroundStyle(statusColor)
                        .font(.title3)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(statusHeading)
                            .font(.subheadline.weight(.medium))
                        Text(statusDetail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if status.phase.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityIdentifier("sync-status-card")
            }

            Section("同步状态与数据概览") {
                LabeledContent("CloudKit 容器") {
                    Text(status.containerID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                LabeledContent("本机设备标识") {
                    Text(status.deviceID.isEmpty ? "初始化中" : String(status.deviceID.prefix(12)))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                LabeledContent("上次同步") {
                    if let lastSyncedAt = status.lastSyncedAt {
                        Text(lastSyncedAt.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("尚未完成同步")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("待上传变更") {
                    Text("\(status.pendingUploadCount) 条")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("已同步文档快照") {
                    Text(
                        "\(status.syncedBlobCount) 份（\(ByteCountFormatter.string(fromByteCount: status.syncedBlobBytes, countStyle: .file))）"
                    )
                    .foregroundStyle(.secondary)
                }
                if status.pendingBlobCount > 0 {
                    LabeledContent("待同步文档快照") {
                        Text("\(status.pendingBlobCount) 份")
                            .foregroundStyle(.secondary)
                    }
                }
                if status.deferredRecordCount > 0 {
                    LabeledContent("等待父级依赖的记录") {
                        Text("\(status.deferredRecordCount) 条")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("操作") {
                HStack(spacing: 12) {
                    Button {
                        model.triggerManualSync()
                    } label: {
                        Label("立即同步", systemImage: "arrow.triangle.2.circlepath.icloud")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!status.isEnabled || !status.availability.isUsable || status.phase.isSyncing)
                    .accessibilityIdentifier("sync-now-button")

                    Spacer()

                    Button("重建同步状态", role: .destructive) {
                        isResetConfirmationPresented = true
                    }
                    .disabled(status.phase.isSyncing)
                    .accessibilityIdentifier("sync-reset-button")
                }
            }

            Section("同步范围与隐私边界") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("• 同步内容：阅读空间（含整理状态与主/副材料角色）、来源与原始不可变快照（按 SHA-256 去重）、阅读进度与历史、高亮/笔记/书签/标签与删除记录。")
                    Text("• 仅留本机：AI 模型配置与钥匙串 API Key、本机文件安全书签、收集暂存队列、全文 FTS 索引（接收端自动在本机重建）。")
                    Text("• 隐私与离线：数据只写入你自己的 iCloud 私有数据库，不经过第三方服务器；未登录或关闭同步时，本地阅读与笔记完全离线可用。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
#if os(macOS)
        .padding()
#endif
        .confirmationDialog(
            "重建本机同步状态？",
            isPresented: $isResetConfirmationPresented
        ) {
            Button("重建并重新比对", role: .destructive) {
                model.resetCloudSyncState()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作仅清除本机 CloudKit 同步游标并重新比对云端记录，不会删除任何本地文档、笔记或阅读进度。")
        }
    }

    private var statusColor: Color {
        switch status.phase {
        case .disabled:
            .secondary
        case .unavailable:
            .orange
        case .idle:
            status.pendingUploadCount > 0 ? ReaderTheme.teal : .green
        case .syncing:
            ReaderTheme.teal
        case .error:
            .red
        }
    }

    private var statusHeading: String {
        switch status.phase {
        case .disabled:
            status.availability.isUsable ? "iCloud 同步已关闭（已就绪）" : "iCloud 同步已关闭"
        case .unavailable:
            "当前构建或账号无法使用 CloudKit 同步"
        case .idle:
            status.pendingUploadCount > 0 ? "有 \(status.pendingUploadCount) 项本地变更待上传" : "已与 iCloud 私有数据库保持同步"
        case .syncing(let detail):
            detail
        case .error:
            "同步遇到错误"
        }
    }

    private var statusDetail: String {
        switch status.phase {
        case .disabled:
            if status.availability.isUsable {
                return "打开上方开关后，将在启动、切回前台与本地编辑后自动同步，并支持随时手动同步。"
            }
            return status.availability.summary
        case .unavailable(let reason):
            return reason
        case .idle:
            return "启动、切回前台及编辑后会自动同步，也可随时点击“立即同步”。"
        case .syncing:
            return "正在通过 Apple CKSyncEngine 与 iCloud 私有数据库交换增量记录与内容寻址快照。"
        case .error(let message, _):
            return message
        }
    }
}
