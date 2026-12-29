import XCTest

/// Run only on the disposable, signed-out simulator created by test-public-iphone.py.
@MainActor final class PublicReleaseUI: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.neven.bracketlist.mobile")

    private func node(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func touch(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let item = node(id)
        if !item.waitForExistence(timeout: 6) || !item.isHittable {
            app.swipeUp()
            XCTAssertTrue(item.waitForExistence(timeout: 6), id + "\n" + app.debugDescription, file: file, line: line)
        }
        item.tap()
    }

    private func leave(_ title: String) {
        let bar = app.navigationBars[title]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
    }

    private func start() {
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    func testNewUser() {
        continueAfterFailure = false
        start()
        XCTAssertTrue(node("welcome-idea").waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(node("welcome-task").exists)
        XCTAssertTrue(node("welcome-collection").exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        touch("welcomeExplore")
        // On a cold start the system can still be presenting the settings sheet.
        // Wait for its own toolbar before trying to scroll to a settings row.
        XCTAssertTrue(node("closeFirstExplore").waitForExistence(timeout: 15), app.debugDescription)
        touch("phoneCaptureModelSettings")
        XCTAssertTrue(node("model-local").waitForExistence(timeout: 4))
        XCTAssertTrue(node("model-local").isSelected)
        XCTAssertFalse(node("model-use-compatible").exists)
        touch("captureModelSettings")
        XCTAssertTrue(node("modelEndpoint").waitForExistence(timeout: 4))
        XCTAssertFalse(node("modelProvider").exists)
        XCTAssertFalse(node("verifyCaptureModel").isEnabled)
        // The address fails local validation. Never contact a live model or enter a real key.
        let endpoint = app.textFields["modelEndpoint"]
        endpoint.tap()
        endpoint.typeText("http://model.invalid/v1\n")
        let model = app.textFields["modelID"]
        model.typeText("sample-123\n")
        XCTAssertEqual(model.value as? String, "sample-123")
        app.secureTextFields["modelAPIKey"].typeText("fixture-only")
        XCTAssertTrue(node("verifyCaptureModel").isEnabled, app.debugDescription)
        touch("verifyCaptureModel")
        XCTAssertTrue(node("modelTestFailure").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(node("enableCaptureModel").exists)
        let editor = app.navigationBars["连接 API"]
        editor.buttons["取消"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertTrue(node("model-local").waitForExistence(timeout: 5))
        XCTAssertTrue(node("model-local").isSelected)
        XCTAssertFalse(node("model-use-compatible").exists)
        let demo = app.buttons["modelLocalDemo"]
        XCTAssertTrue(demo.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertFalse(app.sheets["保存密码？"].exists)
        demo.tap()
        XCTAssertTrue(node("modelLocalDemoAnswer").waitForExistence(timeout: 4))
        leave("智能助手")
        touch("phoneSync")
        XCTAssertTrue(node("cloudKitEnabled").waitForExistence(timeout: 5))
        XCTAssertFalse(node("chooseSyncFolder").exists)
        XCTAssertFalse(node("syncNow").exists)
        leave("iCloud 同步")
        touch("phonePrivacySettings")
        XCTAssertTrue(app.navigationBars["隐私与数据"].waitForExistence(timeout: 6))
        let previews = app.switches["publicLinkPreviews"].firstMatch
        if !previews.exists { app.swipeUp() }
        XCTAssertTrue(previews.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(previews.value as? String, "0")
        leave("隐私与数据")
        touch("closeFirstExplore")
        touch("welcome-idea")
        XCTAssertTrue(node("phoneNewRecordText").waitForExistence(timeout: 6))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.typeText("Public sample 781")
        touch("phoneSaveNewRecord")
        let record = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Public sample 781'")).firstMatch
        XCTAssertTrue(record.waitForExistence(timeout: 6), app.debugDescription)
        app.terminate()
        start()
        XCTAssertTrue(record.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(node("welcome-idea").exists)
        touch("phoneTab-task")
        touch("phoneSearch")
        XCTAssertTrue(node("phoneSearchInput").waitForExistence(timeout: 4))
        node("phoneSearchInput").typeText("sample 781")
        XCTAssertTrue(record.waitForExistence(timeout: 6))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }
}
