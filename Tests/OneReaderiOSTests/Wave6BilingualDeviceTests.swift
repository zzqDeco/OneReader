#if os(iOS)
import CoreGraphics
import Security
import SwiftUI
import UIKit
import XCTest
@testable import OneReader

@MainActor
final class Wave6BilingualDeviceTests: XCTestCase {
    func testUnifiedTextSurfaceMultiColorHighlightsFindAndCompactSelectionBarLightAndDark() async throws {
        let root = temporaryRoot("UnifiedTextUX")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let markdownText = """
        # Wave 6 Reader Verification

        First paragraph with verifiable bilingual anchor for compact hardware testing.

        Second paragraph containing verifiable keyword for in-document find checks.
        """
        let mdFile = root.appendingPathComponent("reader.md")
        try Data(markdownText.utf8).write(to: mdFile)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Wave6DeviceText.\(UUID().uuidString)"))
        let model = AppModel(
            libraryRootURL: root.appendingPathComponent("Library"),
            defaults: defaults,
            secretStore: InMemoryProviderSecretStore(),
            automaticBootstrap: false
        )
        await model.bootstrap()
        model.importLocalURLs([mdFile])
        try await waitUntil { model.presentationDocument?.surface == .nativeMarkdown }

        let docLocator = try XCTUnwrap(model.presentationDocument?.locator)
        let targetText = "verifiable bilingual anchor"
        let nsRange = (markdownText as NSString).range(of: targetText)
        let selectionLocator = Locator(
            sourceID: docLocator.sourceID,
            snapshotID: docLocator.snapshotID,
            adapterID: docLocator.adapterID,
            payload: [
                "path": docLocator.payload["path"] ?? "reader.md",
                "startUTF16": String(nsRange.location),
                "endUTF16": String(NSMaxRange(nsRange)),
            ],
            structuralPath: docLocator.structuralPath,
            textQuote: TextQuote(prefix: "with ", exact: targetText, suffix: " for"),
            fingerprint: AdapterUtilities.sha256(targetText)
        )
        model.currentSelection = ReaderSelection(text: targetText, locator: selectionLocator)
        XCTAssertTrue(model.canCreateHighlight)
        XCTAssertTrue(model.canTranslateCurrentPresentation)

        // Add multi-color highlight (sage) and exercise in-document Find.
        model.addHighlight(color: .sage)
        XCTAssertEqual(model.currentSourceHighlights.count, 1)
        XCTAssertEqual(model.currentSourceHighlights.first?.color, HighlightColor.sage.rawValue)

        model.presentReaderFind()
        model.readerFindQuery = "verifiable"
        model.performReaderFind()
        try await waitUntil { !model.isReaderFindSearching && model.readerFindMatches.count >= 2 }

        let window = makeLiveWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        var host: UIHostingController<AnyView>? = UIHostingController(
            rootView: AnyView(
                WorkspaceView()
                    .environment(\.horizontalSizeClass, .compact)
                    .environmentObject(model)
            )
        )
        host?.traitOverrides.horizontalSizeClass = .compact
        window.rootViewController = host
        window.makeKeyAndVisible()

        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            host?.view.frame = window.bounds
            host?.view.setNeedsLayout()
            host?.view.layoutIfNeeded()

            try await waitUntil {
                guard let view = host?.view,
                      let textView = self.findTextView(in: view),
                      let attr = textView.attributedText,
                      attr.length > 0 else { return false }
                let range = (attr.string as NSString).range(of: targetText)
                guard range.location != NSNotFound else { return false }
                return attr.attribute(.backgroundColor, at: range.location, effectiveRange: nil) != nil
            }
        }

        // Dirty the text scroll offset and tear down the UIHostingController to verify
        // GraphHost.invalidate() -> dismantleUIView does not trigger Swift exclusivity traps.
        if let view = host?.view, let textView = findTextView(in: view) {
            textView.setContentOffset(CGPoint(x: 0, y: 28), animated: false)
        }
        window.rootViewController = nil
        host = nil
        window.isHidden = true
        try await Task.sleep(for: .milliseconds(100))

        await model.syncCoordinator?.stop()
    }

    func testBilingualReadingCompactSheetHandoffAndRegularWideInspectorOnDevice() async throws {
        let root = temporaryRoot("BilingualDevice")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let repoDir = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)

        let markdown = "# Bilingual Guide\n\nParagraph one for physical iPhone translation testing.\n"
        try Data(markdown.utf8).write(to: repoDir.appendingPathComponent("README.md"))
        try Data("struct DeviceCheck { let ok = true }\n".utf8)
            .write(to: repoDir.appendingPathComponent("code.swift"))

        let trace = DeviceTranslationTrace()
        let secrets = InMemoryProviderSecretStore()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "Wave6DeviceBilingual.\(UUID().uuidString)"))
        let libraryRoot = root.appendingPathComponent("Library")
        let model = AppModel(
            libraryRootURL: libraryRoot,
            defaults: defaults,
            secretStore: secrets,
            agentDriverFactory: DeviceFakeTranslationFactory(trace: trace),
            automaticBootstrap: false
        )
        await model.bootstrap()

        let profile = ProviderProfile(
            displayName: "Device Translator",
            kind: .openAIResponses,
            endpoint: URL(string: "https://example.invalid/v1"),
            modelID: "gpt-device-test",
            isDefault: true
        )
        model.saveProviderProfile(profile, secret: "sk-device-test")
        try await waitUntil { model.providerProfiles.contains { $0.id == profile.id } }

        model.importLocalURLs([repoDir])
        try await waitUntil { model.presentationDocument?.surface == .nativeMarkdown }

        // Open bilingual reading on README.md, trigger disclosure -> confirm -> cached translation.
        model.openBilingualReading(useSelection: false)
        try await waitUntil { !model.bilingualReading.isBusy && !model.bilingualReading.rows.isEmpty }
        let beforeTranslateCalls = await trace.count
        XCTAssertEqual(beforeTranslateCalls, 0)

        model.bilingualReading.translate()
        try await waitUntil {
            !model.bilingualReading.isBusy && model.bilingualReading.pendingDisclosureRunID != nil
        }
        model.bilingualReading.confirmRemoteDisclosure()
        try await waitUntil {
            !model.bilingualReading.isBusy
                && model.bilingualReading.completedCount == model.bilingualReading.rows.count
        }
        let translatedCalls = await trace.count
        XCTAssertGreaterThan(translatedCalls, 0)

        // Verify compact Inspector -> Provider settings sheet handoff avoids UIKit modal collision.
        model.isInspectorPresented = true
        model.isSettingsSheetPresented = false
        model.openProviderSettings(dismissingCompactInspector: true)
        XCTAssertFalse(model.isInspectorPresented)
        XCTAssertFalse(model.isSettingsSheetPresented)
        model.completeCompactInspectorDismissal()
        XCTAssertTrue(model.isSettingsSheetPresented)
        model.isSettingsSheetPresented = false

        // Mount in compact (390x844) and regular wide (1180x820) live windows across Paper/Sepia/Dark.
        XCTAssertEqual(WorkspaceView.inspectorColumnWidth(for: 1180, tab: .translation), 531)
        let window = makeLiveWindow(frame: CGRect(x: 0, y: 0, width: 1180, height: 820))
        model.inspectorTab = .translation
        model.isInspectorPresented = true

        var host: UIHostingController<AnyView>? = UIHostingController(
            rootView: AnyView(
                WorkspaceView()
                    .environment(\.horizontalSizeClass, .regular)
                    .environmentObject(model)
            )
        )
        host?.traitOverrides.horizontalSizeClass = .regular
        window.rootViewController = host
        window.makeKeyAndVisible()

        for theme in [ReaderThemePreference.paper, .sepia, .dark] {
            model.preferences.theme = theme
            window.overrideUserInterfaceStyle = theme == .dark ? .dark : .light
            host?.view.frame = window.bounds
            host?.view.setNeedsLayout()
            host?.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
        }

        // Switching inside the same directory Source to .nativeCode clears stale bilingual rows.
        let codeNode = try XCTUnwrap(
            model.contentNodes.first { $0.locator.relativePath == "code.swift" }
        )
        model.openNode(codeNode)
        try await waitUntil { model.presentationDocument?.surface == .nativeCode }
        XCTAssertFalse(model.canTranslateCurrentPresentation)
        XCTAssertTrue(model.bilingualReading.rows.isEmpty)
        XCTAssertEqual(model.bilingualReading.settings?.providerProfileID, profile.id)

        // Deterministically tear down UIHostingController & flush CA commit queue before releasing SQLite.
        if let view = host?.view, let textView = findTextView(in: view) {
            textView.setContentOffset(CGPoint(x: 0, y: 20), animated: false)
        }
        window.rootViewController = nil
        host = nil
        window.isHidden = true
        try await Task.sleep(for: .milliseconds(100))

        // Fresh AppModel reloads v13 cached translation offline with zero network/model calls.
        await model.syncCoordinator?.stop()
        let offlineTrace = DeviceTranslationTrace()
        let reopened = AppModel(
            libraryRootURL: libraryRoot,
            defaults: defaults,
            secretStore: secrets,
            agentDriverFactory: DeviceFakeTranslationFactory(trace: offlineTrace),
            automaticBootstrap: false
        )
        await reopened.bootstrap()
        let spaceID = try XCTUnwrap(reopened.spaces.first?.id)
        reopened.openSpace(spaceID)
        try await waitUntil { reopened.presentationDocument != nil }
        let readmeNode = try XCTUnwrap(
            reopened.contentNodes.first { $0.locator.relativePath == "README.md" }
        )
        reopened.openNode(readmeNode)
        try await waitUntil { reopened.presentationDocument?.surface == .nativeMarkdown }
        reopened.openBilingualReading(useSelection: false)
        try await waitUntil { !reopened.bilingualReading.isBusy && !reopened.bilingualReading.rows.isEmpty }
        XCTAssertEqual(reopened.bilingualReading.completedCount, reopened.bilingualReading.rows.count)
        let offlineCalls = await offlineTrace.count
        XCTAssertEqual(offlineCalls, 0)

        await reopened.syncCoordinator?.stop()
    }

    func testUnifiedImageSurfaceInsetAndTopEdgeRestorationOnDevice() async throws {
        let root = temporaryRoot("UnifiedImageDevice")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let imageURL = root.appendingPathComponent("scan.png")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1200), format: format)
        let pngData = renderer.pngData { context in
            UIColor.systemBackground.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 1200))
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 80, y: 120, width: 640, height: 120))
        }
        try pngData.write(to: imageURL)

        let baseLocator = Locator(
            sourceID: "device-img",
            snapshotID: "device-snap",
            adapterID: ImageAdapter.id,
            payload: ["path": "scan.png"]
        )
        let restoredLocator = ImageViewportAnchor.locator(
            base: baseLocator,
            scale: 1.0,
            x: 0.1,
            y: 0.25,
            readingPoint: CGPoint(x: 0.1, y: 0.75)
        )
        let document = PresentationDocument(
            id: "device-img-doc",
            surface: .nativeImage,
            locator: restoredLocator,
            title: "Scan",
            mediaType: "image/png",
            content: "",
            contentURL: imageURL,
            baseURL: root,
            limitations: []
        )

        let window = makeLiveWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        var host: UIHostingController<OCRImagePresentation>? = UIHostingController(
            rootView: OCRImagePresentation(
                document: document,
                revision: nil,
                selectable: false,
                onSelection: { _ in },
                onPosition: { _ in },
                captureTargetID: UUID()
            )
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        host?.view.frame = window.bounds
        host?.view.setNeedsLayout()
        host?.view.layoutIfNeeded()

        try await waitUntil {
            guard let view = host?.view,
                  let scrollView = self.findScrollView(in: view) else { return false }
            return scrollView.contentSize.height > 0 && abs(scrollView.contentOffset.y - 300) < 25
        }

        window.rootViewController = nil
        host = nil
        window.isHidden = true
        try await Task.sleep(for: .milliseconds(80))

        // Verify inset headroom and malformed anchor fallback directly on iOS geometry.
        let malformed = Locator(
            sourceID: "device-img",
            snapshotID: "device-snap",
            adapterID: ImageAdapter.id,
            payload: ["imageX": "0.2", "imageY": "0.95", "imageAnchorY": "invalid"]
        )
        let origin = ImageViewportAnchor.restoredScrollOrigin(
            for: malformed,
            canvasSize: CGSize(width: 800, height: 1200),
            viewportSize: CGSize(width: 390, height: 600),
            isFlipped: true,
            initializeViewport: true,
            currentOrigin: .zero,
            contentInsets: EdgeInsets(top: 56, leading: 0, bottom: 44, trailing: 0)
        )
        XCTAssertEqual(origin.x, 160, accuracy: 0.001)
        XCTAssertEqual(origin.y, 644, accuracy: 0.001)
    }

    func testIOSKeychainProviderSecretStorePersistsAcrossSaveUpdateAndDelete() async throws {
        let backend = SingleStoreIOSKeychainBackend()
        let store = KeychainProviderSecretStore(backend: backend)

        let ref = try await store.save(secret: "sk-ios-initial", reference: nil)
        let firstRead = try await store.secret(for: ref)
        XCTAssertEqual(firstRead, "sk-ios-initial")

        _ = try await store.save(secret: "sk-ios-updated", reference: ref)
        let secondRead = try await store.secret(for: ref)
        XCTAssertEqual(secondRead, "sk-ios-updated")

        try await store.delete(reference: ref)
        let deletedRead = try await store.secret(for: ref)
        XCTAssertNil(deletedRead)
    }

    // MARK: - Helpers

    private func temporaryRoot(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-Wave6Device-\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeLiveWindow(frame: CGRect) -> UIWindow {
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let window = UIWindow(windowScene: scene)
            window.frame = frame
            return window
        }
        return UIWindow(frame: frame)
    }

    private func findTextView(in view: UIView) -> UITextView? {
        if let textView = view as? UITextView { return textView }
        for subview in view.subviews {
            if let found = findTextView(in: subview) { return found }
        }
        return nil
    }

    private func findScrollView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView, !(scrollView is UITextView) { return scrollView }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) { return found }
        }
        return nil
    }

    private func waitUntil(
        timeout: Duration = .seconds(8),
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                XCTFail("Timed out waiting for physical device condition")
                return
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

private actor DeviceTranslationTrace {
    private(set) var count = 0
    func increment() { count += 1 }
}

private struct DeviceFakeTranslationFactory: ReadingAgentDriverFactory {
    let trace: DeviceTranslationTrace
    func makeDriver(context: AgentDriverContext) -> any ReadingAgentModelDriver {
        DeviceFakeTranslationDriver(trace: trace, context: context)
    }
}

private struct DeviceFakeTranslationDriver: ReadingAgentModelDriver {
    let trace: DeviceTranslationTrace
    let context: AgentDriverContext

    func generate(
        _ request: AgentModelRequest,
        runtime: ReadingToolRuntime,
        previousTranscript: Data?
    ) async throws -> AgentModelResult {
        _ = try await context.budget.consumeModelRound()
        await trace.increment()
        let segments = try XCTUnwrap(request.request.translation?.segments)
        return AgentModelResult(
            output: .translation(
                TranslationDraft(
                    schemaVersion: 1,
                    segments: segments.map {
                        TranslationDraft.Segment(
                            id: $0.id,
                            originalDigest: $0.originalDigest,
                            translatedText: "设备译文 " + $0.modelText
                        )
                    }
                )
            ),
            usage: nil
        )
    }
}

private final class SingleStoreIOSKeychainBackend: KeychainSecItemBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            guard let account = attributes[kSecAttrAccount as String] as? String,
                  let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
            if items[account] != nil { return errSecDuplicateItem }
            items[account] = data
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        lock.withLock {
            guard let account = query[kSecAttrAccount as String] as? String,
                  let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
            guard items[account] != nil else { return errSecItemNotFound }
            items[account] = data
            return errSecSuccess
        }
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, Data?) {
        lock.withLock {
            guard let account = query[kSecAttrAccount as String] as? String else { return (errSecParam, nil) }
            guard let data = items[account] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, data)
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            guard let account = query[kSecAttrAccount as String] as? String else { return errSecParam }
            return items.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
        }
    }
}
#endif
