import XCTest

@MainActor
final class CrossFormatRecoveryUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testCompactLibraryAndNavigationSheetLifecycleDialogs() throws {
        let app = XCUIApplication()
        app.launchEnvironment["ONEREADER_UI_TEST_RECOVERY_ID"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(app.staticTexts["recovery-fixture-ready"].waitForExistence(timeout: 45))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "space-card-", "Recovery Markdown")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        card.press(forDuration: 1)
        app.buttons["重命名空间…"].tap()
        let spaceAlert = app.alerts["重命名空间"]
        XCTAssertTrue(spaceAlert.waitForExistence(timeout: 10), "Compact Library has no LibrarySidebar; the workspace must present this alert")
        let spaceField = spaceAlert.textFields.firstMatch
        let originalTitle = try XCTUnwrap(spaceField.value as? String)
        XCTAssertFalse(originalTitle.isEmpty)
        spaceField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        // These short fixture names fit in the field. Tap beyond the last
        // glyph so backspace removes the whole value, not just its prefix.
        spaceField.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        spaceField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: originalTitle.count) + "Renamed evidence space")
        XCTAssertEqual(spaceField.value as? String, "Renamed evidence space")
        // XCTest hides the software keyboard during typeText on hardware, then
        // restores it at the next touch. Refocus before locating Save so that
        // keyboard-driven alert movement happens before the action's tap.
        spaceField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(spaceAlert.buttons["保存"].wait(for: \.isHittable, toEqual: true, timeout: 10))
        attach(app, name: "Lifecycle-space-rename-before-save")
        spaceAlert.buttons["保存"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(spaceAlert.waitForNonExistence(timeout: 10))
        let renamedCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "space-card-", "Renamed evidence space")).firstMatch
        XCTAssertTrue(renamedCard.waitForExistence(timeout: 10))
        renamedCard.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "reader-text-view").firstMatch.waitForExistence(timeout: 20))

        // This action is inside an already presented navigation sheet. Present
        // from that sheet rather than from the obscured root controller.
        app.buttons["目录"].tap()
        app.buttons["来源"].tap()
        let source = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Recovery Markdown.md")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        source.press(forDuration: 1)
        app.buttons["重命名来源…"].tap()
        let sourceAlert = app.alerts["重命名来源"]
        XCTAssertTrue(sourceAlert.waitForExistence(timeout: 10))
        let sourceField = sourceAlert.textFields.firstMatch
        let originalName = try XCTUnwrap(sourceField.value as? String)
        XCTAssertEqual(originalName, "Recovery Markdown.md")
        sourceField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        sourceField.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        sourceField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: originalName.count) + "Renamed evidence source.md")
        XCTAssertEqual(sourceField.value as? String, "Renamed evidence source.md")
        sourceField.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(sourceAlert.buttons["保存"].wait(for: \.isHittable, toEqual: true, timeout: 10))
        sourceAlert.buttons["保存"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(sourceAlert.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Renamed evidence source.md")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Renamed evidence source.md"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Renamed evidence source.md.md"].exists)
        attach(app, name: "Lifecycle-source-renamed-inside-navigation-sheet")
        app.buttons["完成"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["完成"].waitForNonExistence(timeout: 10))
        backToLibrary(app)

        renamedCard.press(forDuration: 1)
        app.buttons["删除空间…"].tap()
        let deletion = app.alerts["删除阅读空间？"]
        XCTAssertTrue(deletion.waitForExistence(timeout: 10))
        deletion.buttons["取消"].tap()
        XCTAssertTrue(deletion.waitForNonExistence(timeout: 10))
        XCTAssertTrue(renamedCard.exists, "Cancelling deletion must retain the Space")
        attach(app, name: "Lifecycle-compact-library-cancelled-deletion")
    }

    func testPDFWithinPagePositionSurvivesSpaceSwitchAndRelaunch() throws {
        try verifyRecovery(format: "PDF")
    }

    func testPDFLaterPagePositionSurvivesSpaceSwitchAndRelaunch() throws {
        try verifyRecovery(format: "PDF", advancePages: true)
    }

    func testHTMLPositionSurvivesSpaceSwitchAndRelaunch() throws {
        try verifyRecovery(format: "HTML")
    }

    func testEPUBPositionSurvivesSpaceSwitchAndRelaunch() throws {
        try verifyRecovery(format: "EPUB")
    }

    func testEPUBSecondSpinePositionSurvivesSpaceSwitchAndRelaunch() throws {
        try verifyRecovery(format: "EPUB", secondSpine: true)
    }

    func testManagedMarkdownPositionSurvivesSpaceSwitchAndRelaunch() throws {
        try verifyRecovery(format: "Markdown")
    }

    func testMarkdownLibraryBodySearchNavigatesAndSurvivesRelaunch() throws {
        let app = XCUIApplication()
        app.launchEnvironment["ONEREADER_UI_TEST_RECOVERY_ID"] = UUID().uuidString
        app.launch()
        let reader = try open("Markdown", in: app)
        let initial = try stableViewport(reader)
        let identity = try persisted(in: app)

        // Search from another Space so a failed scope change cannot pass via
        // the current Space/Source adapter fallback.
        backToLibrary(app)
        _ = try open("HTML", in: app)
        app.buttons["更多"].tap()
        app.buttons["搜索正文"].tap()
        let field = app.textFields["搜索正文"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let scope = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "当前空间")).firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 10))
        scope.tap()
        app.buttons["整个资料库"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@", "整个资料库"
        )).firstMatch.waitForExistence(timeout: 10))

        // Library search must use the published FTS projection, never the
        // Source/Space direct-adapter fallback that hid the heading-only bug.
        let query = "Visible marker 90"
        field.tap()
        field.typeText(query + "\n")
        let hit = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@",
            "来源 Recovery Markdown.md", query
        )).firstMatch
        let deadline = Date().addingTimeInterval(30)
        while !hit.waitForExistence(timeout: 2), Date() < deadline {
            // Import readiness precedes background index publication. Retry the
            // user's query, not the import or a hidden database/test-only API.
            field.tap()
            field.typeText("\n")
        }
        XCTAssertTrue(hit.exists, "Body-only Library search result missing: \(app.debugDescription)")
        attach(app, name: "Markdown-library-body-search")
        hit.tap()
        app.buttons["完成"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["完成"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(reader.waitForExistence(timeout: 20), "The cross-Space hit must mount the Markdown reader")

        let navigated = try stableViewport(reader)
        // These fixture bytes are independently reconstructed, not read from
        // the saved locator. The native TextKit viewport must reach section 90.
        let source = (1...120).map {
            "## Markdown section \($0)\n\nVisible marker \($0). This managed Markdown fixture verifies the actual source anchor after scrolling, leaving the Space, and restarting the application.\n"
        }.joined(separator: "\n") as NSString
        let target = source.range(of: query).location
        XCTAssertNotEqual(target, NSNotFound)
        let visible = try XCTUnwrap(navigated["visible"])
        XCTAssertGreaterThan(try XCTUnwrap(navigated["y"]), try XCTUnwrap(initial["y"]) + 24)
        XCTAssertGreaterThanOrEqual(visible, Double(target - 1_000))
        XCTAssertLessThanOrEqual(visible, Double(target))
        attach(app, name: "Markdown-body-search-original-text")
        let saved = try waitForPersistence(in: app, viewport: navigated, format: "Markdown")
        XCTAssertEqual(saved["source"], identity["source"])
        XCTAssertEqual(saved["snapshot"], identity["snapshot"])
        XCTAssertEqual(saved["path"], identity["path"])

        app.terminate()
        app.launch()
        let restored = try open("Markdown", in: app)
        attach(app, name: "Markdown-body-search-process-restored")
        try assertRestored(restored, expected: navigated, format: "Markdown")
        let reopened = try persisted(in: app)
        XCTAssertEqual(reopened["source"], saved["source"])
        XCTAssertEqual(reopened["snapshot"], saved["snapshot"])
        XCTAssertEqual(reopened["path"], saved["path"])
    }

    private func verifyRecovery(format: String, advancePages: Bool = false, secondSpine: Bool = false) throws {
        let app = XCUIApplication()
        app.launchEnvironment["ONEREADER_UI_TEST_RECOVERY_ID"] = UUID().uuidString
        app.launch()
        let reader = try open(format, in: app)
        if secondSpine {
            app.buttons["目录"].tap()
            let chapter = app.buttons["EPUB Second Chapter"]
            XCTAssertTrue(chapter.waitForExistence(timeout: 10))
            chapter.tap()
            // The device's AssistiveTouch control can cover the leading edge
            // of this button. Keep system accessibility settings untouched.
            app.buttons["完成"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            XCTAssertTrue(app.buttons["完成"].waitForNonExistence(timeout: 10), "Dismiss the navigation sheet before testing a reader gesture")
            _ = try stableViewport(reader)
            XCTAssertEqual(try persisted(in: app)["path"], "OEBPS/second.xhtml")
        }
        let initial = try stableViewport(reader)
        let documentTitle = format == "EPUB" ? (secondSpine ? "EPUB Second Chapter" : "EPUB First Chapter") : "Recovery HTML"
        if format == "EPUB" || format == "HTML" { try assertLoadedDocument(reader, title: documentTitle) }
        let initialPersistence = try persisted(in: app)
        if format == "Markdown" {
            XCTAssertGreaterThan(
                try XCTUnwrap(initial["ch"]), try XCTUnwrap(initial["bh"]) + 24,
                "The managed Markdown viewport must be scrollable before issuing a drag: \(initial)"
            )
            attach(app, name: "Markdown-before-drag")
        }
        let start = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        let end = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        start.press(forDuration: 0.1, thenDragTo: end)
        if advancePages {
            for _ in 0..<10 {
                if (try stableViewport(reader)["page"] ?? 0) >= 2 { break }
                reader.swipeUp(velocity: .slow)
            }
        }
        let scrolled = try stableViewport(reader)
        if format == "Markdown" { attach(app, name: "Markdown-after-drag") }
        if format == "PDF" {
            if advancePages {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(scrolled["page"]), 2)
            } else {
                XCTAssertEqual(scrolled["page"], initial["page"], "Fixture must exercise a same-page scroll")
                XCTAssertLessThan(try XCTUnwrap(scrolled["y"]), try XCTUnwrap(initial["y"]) - 24)
            }
        } else {
            XCTAssertGreaterThan(
                try XCTUnwrap(scrolled["y"]), try XCTUnwrap(initial["y"]) + 24,
                "\(format) native drag did not move; initial=\(initial), settled=\(scrolled)"
            )
        }
        attach(app, name: "\(format)-scrolled")
        let saved = try waitForPersistence(in: app, viewport: scrolled, format: format)
        XCTAssertEqual(saved["source"], initialPersistence["source"])
        XCTAssertEqual(saved["snapshot"], initialPersistence["snapshot"])
        if format == "PDF" {
            XCTAssertFalse(saved["rect", default: ""].isEmpty, "Same-page PDF scroll must save viewport geometry")
        } else if format != "Markdown" {
            XCTAssertGreaterThan(Double(saved["fraction"] ?? "") ?? -1, 0)
            XCTAssertFalse(saved["dom", default: ""].isEmpty)
        }

        backToLibrary(app)
        _ = try open(format == "HTML" ? "EPUB" : "HTML", in: app)
        backToLibrary(app)
        let switched = try open(format, in: app)
        if format == "EPUB" || format == "HTML" { try assertLoadedDocument(switched, title: documentTitle) }
        try assertRestored(switched, expected: scrolled, format: format)
        XCTAssertEqual(try persisted(in: app)["source"], saved["source"])
        attach(app, name: "\(format)-space-restored")

        app.terminate()
        app.launch()
        let restored = try open(format, in: app)
        if format == "EPUB" || format == "HTML" { try assertLoadedDocument(restored, title: documentTitle) }
        try assertRestored(restored, expected: scrolled, format: format)
        let reopened = try persisted(in: app)
        XCTAssertEqual(reopened["source"], saved["source"])
        XCTAssertEqual(reopened["snapshot"], saved["snapshot"])
        XCTAssertEqual(reopened["path"], saved["path"])
        attach(app, name: "\(format)-process-restored")
    }

    private func open(_ format: String, in app: XCUIApplication) throws -> XCUIElement {
        XCTAssertTrue(app.staticTexts["recovery-fixture-ready"].waitForExistence(timeout: 45))
        let card = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "space-card-",
            "Recovery \(format)"
        )).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 45), "Imported \(format) fixture missing: \(app.debugDescription)")
        scrollCardIntoUnobstructedViewport(card, in: app)
        card.tap()
        let identifier = format == "PDF" ? "reader-pdf-view" : (format == "Markdown" ? "reader-text-view" : "reader-web-view")
        let reader = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 20), "\(format) native surface missing: \(app.debugDescription)")
        _ = try stableViewport(reader)
        return reader
    }

    private func scrollCardIntoUnobstructedViewport(_ card: XCUIElement, in app: XCUIApplication) {
        let scrollView = app.scrollViews["library-scroll-view"]
        guard scrollView.exists else { return }
        let safeTop = app.frame.minY + 130
        let safeBottom = app.frame.maxY - 150
        for _ in 0..<6 {
            let frame = card.frame
            if frame.midY >= safeTop && frame.midY <= safeBottom {
                return
            }
            if frame.midY > safeBottom {
                let start = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                let end = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                start.press(forDuration: 0.05, thenDragTo: end)
            } else {
                let start = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                let end = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                start.press(forDuration: 0.05, thenDragTo: end)
            }
        }
    }

    private func backToLibrary(_ app: XCUIApplication) {
        app.navigationBars.buttons.firstMatch.tap()
        let returned = app.scrollViews["library-scroll-view"].waitForExistence(timeout: 10)
        if !returned { attach(app, name: "Library-back-navigation-failed") }
        XCTAssertTrue(returned, "Library did not appear after the native Back tap: \(app.debugDescription)")
    }

    private func viewport(_ reader: XCUIElement) throws -> [String: Double] {
        guard let value = reader.value as? String else { throw RecoveryObservationError.notReady }
        if !value.hasPrefix("{") {
            return Dictionary(uniqueKeysWithValues: value.split(separator: ";").compactMap { item in
                let parts = item.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, let number = Double(parts[1]) else { return nil }
                return (String(parts[0]), number)
            })
        }
        return try JSONDecoder().decode([String: Double].self, from: Data(value.utf8))
    }

    private func persisted(in app: XCUIApplication) throws -> [String: String] {
        let element = app.staticTexts["reader-persisted-position"]
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        let predicate = NSPredicate { _, _ in (element.value as? String)?.hasPrefix("{") == true }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 10), .completed)
        return try JSONDecoder().decode([String: String].self, from: Data((element.value as? String ?? "").utf8))
    }

    private func assertRestored(_ reader: XCUIElement, expected: [String: Double], format: String) throws {
        let actual = try stableViewport(reader)
        if format == "PDF" { XCTAssertEqual(actual["page"], expected["page"]) }
        if format == "Markdown" {
            XCTAssertEqual(try XCTUnwrap(actual["visible"]), try XCTUnwrap(expected["visible"]), accuracy: 64)
            XCTAssertEqual(try XCTUnwrap(actual["lineY"]), try XCTUnwrap(expected["lineY"]), accuracy: 16, "Markdown visible line drift")
        } else {
            XCTAssertEqual(try XCTUnwrap(actual["y"]), try XCTUnwrap(expected["y"]), accuracy: 16, "\(format) visible viewport drift")
        }
    }

    private func assertLoadedDocument(_ reader: XCUIElement, title: String) throws {
        let predicate = NSPredicate(format: "label == %@", title)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: reader)], timeout: 10), .completed, "The mounted WKWebView DOM must be the expected chapter")
    }

    private func stableViewport(_ reader: XCUIElement) throws -> [String: Double] {
        let deadline = Date().addingTimeInterval(12)
        var previous: [String: Double]?
        var stableSamples = 0
        while Date() < deadline {
            if let sample = try? viewport(reader), let y = sample["y"], y.isFinite,
               sample["loading"] != 1, sample["height", default: 100] > 40,
               sample["visible", default: 0] >= 0, sample["lineY"]?.isFinite != false {
                let lineSettled = sample["lineY"].map { lineY in
                    previous?["lineY"].map { abs(lineY - $0) < 0.5 } ?? false
                } ?? true
                if let previousY = previous?["y"], abs(y - previousY) < 0.5,
                   sample["visible"] == previous?["visible"], lineSettled {
                    stableSamples += 1
                    if stableSamples >= 3 { return sample }
                } else { stableSamples = 0 }
                previous = sample
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("Native viewport never settled")
        return try XCTUnwrap(previous)
    }

    private func waitForPersistence(in app: XCUIApplication, viewport: [String: Double], format: String) throws -> [String: String] {
        let deadline = Date().addingTimeInterval(10)
        var latest: [String: String] = [:]
        while Date() < deadline {
            latest = try persisted(in: app)
            if format == "PDF", let y = Double(latest["viewportY"] ?? ""),
               abs(y - (viewport["y"] ?? -.infinity)) < 3 { return latest }
            if format == "Markdown", let start = Double(latest["start"] ?? ""),
               abs(start - (viewport["visible"] ?? -.infinity)) <= 64 { return latest }
            if format != "PDF", format != "Markdown", let fraction = Double(latest["fraction"] ?? ""),
               fraction > 0, abs(fraction - (viewport["fraction"] ?? -.infinity)) < 0.0005 { return latest }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("Saved position did not catch up to the independently measured viewport: \(latest)")
        return latest
    }

    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private enum RecoveryObservationError: Error { case notReady }
