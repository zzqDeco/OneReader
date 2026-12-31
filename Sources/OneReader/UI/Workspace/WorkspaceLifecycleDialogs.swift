import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Present from the persistent workspace, or from its currently visible
/// navigation sheet. The conditional Library sidebar cannot own these dialogs.
struct WorkspaceLifecycleDialogs: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Binding var spaceRenameDraft: String
    @Binding var sourceRenameDraft: String
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .alert("重命名空间", isPresented: Binding(
                get: { isActive && model.spacePendingRename != nil },
                set: { if !$0 && isActive { model.spacePendingRename = nil } }
            ), presenting: model.spacePendingRename) { space in
                TextField("空间名称", text: $spaceRenameDraft)
                    .accessibilityIdentifier("space-rename-field")
                Button("保存") { model.renameSpace(space.id, title: spaceRenameDraft) }
                Button("取消", role: .cancel) { model.spacePendingRename = nil }
            } message: { space in
                Text("为“\(space.title)”输入新的空间名称。")
            }
            .alert("重命名来源", isPresented: Binding(
                get: { isActive && model.sourcePendingRename != nil },
                set: { if !$0 && isActive { model.sourcePendingRename = nil } }
            ), presenting: model.sourcePendingRename) { source in
                TextField("来源名称", text: $sourceRenameDraft)
                    .accessibilityIdentifier("source-rename-field")
                Button("保存") { model.renameSource(source.id, displayName: sourceRenameDraft) }
                Button("取消", role: .cancel) { model.sourcePendingRename = nil }
            } message: { source in
                Text("为“\(source.displayName)”输入新的显示名称。")
            }
            .alert("删除阅读空间？", isPresented: Binding(
                get: { isActive && model.spacePendingDeletion != nil },
                set: { if !$0 && isActive { model.spacePendingDeletion = nil } }
            ), presenting: model.spacePendingDeletion) { _ in
                Button("删除空间", role: .destructive) { model.confirmSpaceDeletion() }
                Button("取消", role: .cancel) { model.spacePendingDeletion = nil }
            } message: { space in
                Text("将删除“\(space.title)”及其仅属于该空间的来源；与其他空间共享的来源会继续保留。")
            }
    }
}

#if os(macOS)
struct ReadingPositionCaptureWindowObserver: NSViewRepresentable {
    let onBecomeKey: @MainActor () -> Void

    func makeNSView(context: Context) -> KeyWindowObserverView {
        KeyWindowObserverView(onBecomeKey: onBecomeKey)
    }

    func updateNSView(_ view: KeyWindowObserverView, context: Context) {
        view.onBecomeKey = onBecomeKey
    }

    final class KeyWindowObserverView: NSView {
        var onBecomeKey: @MainActor () -> Void
        private var activationScheduled = false

        init(onBecomeKey: @escaping @MainActor () -> Void) {
            self.onBecomeKey = onBecomeKey
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didBecomeKeyNotification,
                object: nil
            )
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowDidBecomeKey(_:)),
                name: NSWindow.didBecomeKeyNotification,
                object: window
            )
            activateIfKey()
        }

        func activateIfKey() {
            guard window?.isKeyWindow == true, !activationScheduled else { return }
            activationScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.activationScheduled = false
                guard self.window?.isKeyWindow == true else { return }
                self.onBecomeKey()
            }
        }

        @objc private func windowDidBecomeKey(_ notification: Notification) {
            onBecomeKey()
        }
    }
}
#else
struct ReadingPositionCaptureWindowObserver: UIViewRepresentable {
    let onBecomeKey: @MainActor () -> Void

    func makeUIView(context: Context) -> KeyWindowObserverView {
        KeyWindowObserverView(onBecomeKey: onBecomeKey)
    }

    func updateUIView(_ view: KeyWindowObserverView, context: Context) {
        view.onBecomeKey = onBecomeKey
    }

    final class KeyWindowObserverView: UIView {
        var onBecomeKey: @MainActor () -> Void
        private var activationScheduled = false

        init(onBecomeKey: @escaping @MainActor () -> Void) {
            self.onBecomeKey = onBecomeKey
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            NotificationCenter.default.removeObserver(
                self,
                name: UIWindow.didBecomeKeyNotification,
                object: nil
            )
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowDidBecomeKey(_:)),
                name: UIWindow.didBecomeKeyNotification,
                object: window
            )
            activateIfKey()
        }

        func activateIfKey() {
            guard window?.isKeyWindow == true, !activationScheduled else { return }
            activationScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.activationScheduled = false
                guard self.window?.isKeyWindow == true else { return }
                self.onBecomeKey()
            }
        }

        @objc private func windowDidBecomeKey(_ notification: Notification) {
            onBecomeKey()
        }
    }
}
#endif
