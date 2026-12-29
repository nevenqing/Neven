import XCTest

/// Run only on the disposable, signed-out simulator created by test-public-iphone.py.
@MainActor final class PublicReleaseUI: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.neven.bracketlist.mobile")

    private func node(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func touch(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let item = node(id)
        if !item.waitForExistence(timeout: 4) || !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.waitForExistence(timeout: 4), id + "\n" + app.debugDescription, file: file, line: line)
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
        touch("phoneCaptureModelSettings")
        XCTAssertFalse(node("captureModelSettings").exists)
        touch("modelLocalDemo")
        XCTAssertTrue(node("modelLocalDemoAnswer").waitForExistence(timeout: 4))
        leave("智能助手")
        touch("phoneSync")
        XCTAssertTrue(node("cloudKitEnabled").waitForExistence(timeout: 5))
        XCTAssertFalse(node("chooseSyncFolder").exists)
        XCTAssertFalse(node("syncNow").exists)
        leave("iCloud 同步")
        touch("phonePrivacySettings")
        XCTAssertTrue(node("publicLinkPreviews").waitForExistence(timeout: 4), app.debugDescription)
        let previews = app.switches["publicLinkPreviews"].firstMatch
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
