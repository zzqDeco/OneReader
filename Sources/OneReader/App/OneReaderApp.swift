import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
private final class OneReaderMacAppDelegate: NSObject, NSApplicationDelegate {
    func application(
        _ application: NSApplication,
        didReceiveRemoteNotification userInfo: [String: Any]
    ) {
        NotificationCenter.default.post(name: .oneReaderDidReceiveCloudKitPush, object: nil)
    }
}
#else
private final class OneReaderIOSAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        NotificationCenter.default.post(name: .oneReaderDidReceiveCloudKitPush, object: nil)
        return .newData
    }
}
#endif

public struct OneReaderScene: Scene {
#if os(macOS)
    @NSApplicationDelegateAdaptor(OneReaderMacAppDelegate.self) private var appDelegate
#else
    @UIApplicationDelegateAdaptor(OneReaderIOSAppDelegate.self) private var appDelegate
#endif
    @StateObject private var model: AppModel

    public init() {
#if DEBUG && os(iOS)
        if let rawID = ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_RECOVERY_ID"] {
            _model = StateObject(wrappedValue: AppModel.makeRecoveryUITestFixture(rawID: rawID))
        } else if let fixture = ProcessInfo.processInfo.environment["ONEREADER_UI_TEST_FIXTURE"] {
            _model = StateObject(wrappedValue: AppModel.makeUITestFixture(named: fixture))
        } else {
            _model = StateObject(wrappedValue: AppModel())
        }
#elseif DEBUG && os(macOS)
        if let stage = ProcessInfo.processInfo.environment["ONEREADER_LIVE_CLOUDKIT_STAGE"], !stage.isEmpty {
            _model = StateObject(wrappedValue: AppModel(automaticBootstrap: false))
            LiveCloudKitAcceptanceHarness.scheduleMacProcessStage()
        } else {
            _model = StateObject(wrappedValue: AppModel())
        }
#else
        _model = StateObject(wrappedValue: AppModel())
#endif
    }

    public var body: some Scene {
#if os(macOS)
        WindowGroup {
            WorkspaceView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 650)
                .handlesExternalEvents(
                    preferring: Set(arrayLiteral: "*"),
                    allowing: Set(arrayLiteral: "*")
                )
        }
        .handlesExternalEvents(matching: Set(arrayLiteral: "*"))
        .defaultSize(width: 1_440, height: 900)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            SidebarCommands()
            CommandGroup(after: .newItem) {
                Button("打开材料…") {
                    model.presentLocalSourceImporter(destination: .newSpace)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("添加 URL…") {
                    model.isImportSheetPresented = true
                }
                .keyboardShortcut("l", modifiers: [.command])

                Button("收集到待整理…") {
                    model.presentLocalSourceImporter(destination: .inbox)
                }
                .keyboardShortcut("o", modifiers: [.command, .option])

                if model.isReadingWorkspaceOpen {
                    Button("加入当前阅读空间…") {
                        model.presentLocalSourceImporter(destination: .currentSpace)
                    }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                }
            }
            CommandMenu("阅读") {
                Button("返回资料库") { model.closeReadingWorkspace() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(!model.isReadingWorkspaceOpen)
                Button("笔记中心") { model.openNotesCenter() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("立即同步") { model.triggerManualSync() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(
                        !model.syncStatus.isEnabled
                            || !model.syncStatus.availability.isUsable
                            || model.syncStatus.phase.isSyncing
                    )
                Divider()
                Button("上一项") {
                    model.selectPreviousNode()
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!model.canSelectPreviousNode)

                Button("下一项") {
                    model.selectNextNode()
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!model.canSelectNextNode)

                Divider()

                Button("添加书签") {
                    model.addBookmark()
                }
                .keyboardShortcut("d", modifiers: [.command])

                Button("高亮所选文本") {
                    model.addHighlight()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(!model.canCreateHighlight)

                if model.isBilingualReadingAvailable {
                    Divider()

                    Button("双语对照") {
                        model.openBilingualReading(useSelection: false)
                    }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(!model.isReadingWorkspaceOpen || !model.canTranslateCurrentPresentation)

                    Button("翻译所选片段") {
                        model.openBilingualReading(useSelection: true)
                    }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(
                        !model.isReadingWorkspaceOpen
                            || !model.canTranslateCurrentPresentation
                            || model.currentSelection == nil
                    )
                }

                Divider()

                Button("在当前材料中查找…") {
                    model.presentReaderFind()
                }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(!model.isReadingWorkspaceOpen || !model.canSearchCurrentPresentation)

                Button("查找下一个") {
                    model.selectNextReaderFindMatch()
                }
                .keyboardShortcut("g", modifiers: [.command])
                .disabled(!model.isReadingWorkspaceOpen || model.readerFindMatches.isEmpty)

                Button("查找上一个") {
                    model.selectPreviousReaderFindMatch()
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!model.isReadingWorkspaceOpen || model.readerFindMatches.isEmpty)

                Button("搜索阅读空间") {
                    model.revealReaderNavigation(.search)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])

                Divider()

                Button("放大") {
                    model.zoomInReader()
                }
                .keyboardShortcut("=", modifiers: [.command])
                .disabled(!model.isReadingWorkspaceOpen || model.presentationDocument == nil)

                Button("缩小") {
                    model.zoomOutReader()
                }
                .keyboardShortcut("-", modifiers: [.command])
                .disabled(!model.isReadingWorkspaceOpen || model.presentationDocument == nil)

                Button("实际大小 / 适合宽度") {
                    model.resetReaderZoom()
                }
                .keyboardShortcut("0", modifiers: [.command])
                .disabled(!model.isReadingWorkspaceOpen || model.presentationDocument == nil)
            }
            CommandMenu("窗口布局") {
                Button("紧凑窗口") {
                    model.resizeMainWindow(width: 900, height: 650)
                }
                .keyboardShortcut("1", modifiers: [.control, .option])

                Button("专注阅读窗口") {
                    model.resizeMainWindow(width: 1_440, height: 900)
                }
                .keyboardShortcut("2", modifiers: [.control, .option])
            }
        }

        Settings {
            ReaderSettingsView()
                .environmentObject(model)
        }
#else
        WindowGroup {
            WorkspaceView()
                .environmentObject(model)
        }
#endif
    }
}
