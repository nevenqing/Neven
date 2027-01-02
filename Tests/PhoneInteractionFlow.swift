import XCTest
import UIKit

@MainActor final class WalkthroughUI: XCTestCase {
  let app = XCUIApplication()
  func start(_ scene: String) {
    continueAfterFailure = false
    app.launchEnvironment["SNAPSHOT_SCENE"] = scene
    app.launchEnvironment["LOCAL_READER_FIXTURE"] = "__LOCAL_URL__"
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
    app.launch()
    Thread.sleep(forTimeInterval: 0.85)
  }
  func node(_ id: String) -> XCUIElement {
    // The entire trailing toolbar inherits the first child's ID on some iOS
    // versions. Tapping its midpoint would open the view menu instead of classification.
    if id == "phoneContextInsight" || id == "phoneBrowseMenu" { return app.buttons[id].firstMatch }
    return app.descendants(matching: .any)[id].firstMatch
  }
  func touch(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
    let item = node(id)
    if !item.exists { XCTAssertTrue(item.waitForExistence(timeout: 4), id, file: file, line: line) }
    item.tap()
  }

  func verify(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
    let item = node(id)
    if !item.exists { XCTAssertTrue(item.waitForExistence(timeout: 4), id, file: file, line: line) }
  }

  // The fixture has no widget extension. List feedback lives in the title menu;
  // a detail editor keeps its own actions.
  private enum MenuSource { case title(String), button(String) }
  private func menuAction(_ id: String, _ label: String, via menu: MenuSource, afterExpiry: Bool = false,
                          file: StaticString = #filePath, line: UInt = #line) {
    switch menu {
    case .title(let title): openTitleMenu(title)
    case .button(let id): touch(id, file: file, line: line)
    }
    // Some system menus expose only the title. Look for both in the same query
    // so a missing identifier never consumes the action's short lifetime.
    let item = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == %@ OR label == %@", id, label)).firstMatch
    guard item.exists || item.waitForExistence(timeout: 3) else {
      add(XCTAttachment(screenshot: app.screenshot()))
      XCTFail("Missing \(label) in \(menu)\n\(app.debugDescription)", file: file, line: line)
      return
    }
    // An open native menu can outlive the eight-second inline notice.
    if afterExpiry { Thread.sleep(forTimeInterval: 8.2) }
    item.tap()
  }

  func row(containing text: String) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  @discardableResult
  func verifyRow(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    let item = row(containing: text)
    XCTAssertTrue(item.exists || item.waitForExistence(timeout: 6), app.debugDescription, file: file, line: line)
    return item
  }

  // Quick entry starts with a native text view. Rich formatting can replace
  // it with a web view whose editable text is a child accessibility element.
  private var entryEditor: XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(
      format: "identifier == 'phoneNewRecordText' AND (elementType == %d OR elementType == %d)",
      XCUIElement.ElementType.textView.rawValue, XCUIElement.ElementType.webView.rawValue
    )).firstMatch
  }

  private func entryField(_ editor: XCUIElement) -> XCUIElement {
    editor.elementType == .webView ? editor.textViews.firstMatch : editor
  }

  private func verifyEntryText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
    let editor = entryEditor
    XCTAssertTrue(editor.waitForExistence(timeout: 5), file: file, line: line)
    let field = entryField(editor)
    let filled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: field)
    XCTAssertEqual(XCTWaiter.wait(for: [filled], timeout: 5), .completed,
                   "Expected \(text), got \(String(describing: field.value))", file: file, line: line)
  }

  private func typeInEntry(_ text: String) {
    XCTAssertTrue(entryEditor.waitForExistence(timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
    app.typeText(text)
    verifyEntryText(text)
  }
  func testSlidingTabs() {
    start("journalTabs")
    let first = node("phoneTab-idea")
    let last = node("phoneTab-journal")
    let middle = CGVector(dx: 0.5, dy: 0.5)
    verify("phoneTab-journal")
    last.coordinate(withNormalizedOffset: middle).press(forDuration: 0.42,
        thenDragTo: first.coordinate(withNormalizedOffset: middle), withVelocity: .slow, thenHoldForDuration: 0.12)
    XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 4))
    XCTAssertLessThan(first.frame.midX, last.frame.midX)
    first.coordinate(withNormalizedOffset: middle).press(forDuration: 0.06,
        thenDragTo: last.coordinate(withNormalizedOffset: middle), withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(last.wait(for: \.isSelected, toEqual: true, timeout: 4))
  }

  func testReviewLarge() {
    app.launchEnvironment["SNAPSHOT_STYLE"] = "dark"
    start("large")
    switchBrowse("逐条处理")
    verify("reviewDetail")
    settingsShot("review-large")
    XCTAssertTrue(node("reviewDone").isHittable && node("reviewLater").isHittable, app.debugDescription)
    XCTAssertLessThan(node("reviewDone").frame.maxY, node("phoneTab-task").frame.minY)
    touch("reviewDate")
    verify("明天")
  }

  func testReviewDetail() {
    start("today")
    switchBrowse("逐条处理")
    let title = node("reviewDetail").label
    touch("reviewLater")
    touch("phoneTab-idea")
    touch("phoneTab-task")
    verify("reviewUndo")
    touch("reviewUndo")
    XCTAssertEqual(node("reviewDetail").label, title)
    touch("reviewDetail")
    verify("phoneEditTaskDate")
  }

  func testReviewDeck() {
    start("today")
    switchBrowse("逐条处理")
    verify("reviewDetail")
    settingsShot("review-start")
    let body = node("reviewDetail")
    let original = body.label
    XCTAssertTrue(original.contains("整理周末徒步"), app.debugDescription)
    let start = body.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 34, dy: 0)),
                withVelocity: .slow, thenHoldForDuration: 0.15)
    XCTAssertEqual(body.label, original)
    XCTAssertFalse(node("reviewUndo").exists)
    body.swipeLeft()
    verify("reviewUndo")
    settingsShot("review-skip")
    let second = "给阳台的迷迭香浇水"
    XCTAssertTrue(body.wait(for: \.label, toEqual: second, timeout: 3), app.debugDescription)
    body.swipeRight()
    XCTAssertTrue(body.wait(for: \.label, toEqual: "准备生日礼物", timeout: 3), app.debugDescription)
    settingsShot("review-done")
    touch("reviewUndo")
    XCTAssertEqual(body.label, second)
    touch("reviewUndo")
    XCTAssertEqual(body.label, original)
    touch("reviewLater")
    touch("reviewLater")
    touch("reviewDone")
    verify("reviewSummary")
    settingsShot("review-summary")
    touch("reviewUndo")
    verify("reviewDetail")
    touch("reviewLater")
    touch("reviewAgain")
    XCTAssertEqual(body.label, original)
    switchBrowse("列表")
  }

  func testModuleContinuity() {
    start("journalTabs")
    let tabs = ["idea", "collection", "task", "journal"]
    verify("phoneTab-journal")
    let frames = tabs.map { node("phoneTab-" + $0).frame }
    XCTAssertEqual(frames.map(\.midX), frames.map(\.midX).sorted())
    for page in ["task", "idea", "collection", "journal", "journal", "task"] {
        touch("phoneTab-" + page)
        XCTAssertTrue(node("phoneTab-" + page).wait(for: \.isSelected, toEqual: true, timeout: 6))
        for (i, key) in tabs.enumerated() {
            let tab = node("phoneTab-" + key)
            XCTAssertEqual(tab.frame.midX, frames[i].midX, accuracy: 1)
            XCTAssertEqual(tab.frame.midY, frames[i].midY, accuracy: 1)
            XCTAssertEqual(tab.isSelected, key == page)
        }
    }
  }
  func testDrawerModuleContinuity() {
    start("journalTabs")
    touch("日记分类")
    verify("phoneDrawerTab-journal")
    let anchor = node("phoneDrawerTab-journal").frame
    for (page, category) in [("task", "phoneCategory-task.all"), ("idea", "phoneCategory-idea.all"),
                             ("collection", "phoneCategory-collection.all"), ("journal", "全部类型"),
                             ("journal", "全部类型"), ("collection", "phoneCategory-collection.all")] {
      let tab = "phoneDrawerTab-" + page
      touch(tab)
      verify(category)
      verify("phoneProfile")
      XCTAssertTrue(node(tab).wait(for: \.isSelected, toEqual: true, timeout: 4))
      if page == "journal" {
        XCTAssertTrue(node("phoneDrawerAdd").waitForNonExistence(timeout: 4))
      } else {
        XCTAssertTrue(node("phoneDrawerAdd").wait(for: \.isHittable, toEqual: true, timeout: 4))
      }
      XCTAssertFalse(node("phoneTab-" + page).exists)
      let frame = node("phoneDrawerTab-journal").frame
      XCTAssertEqual(frame.midX, anchor.midX, accuracy: 1)
      XCTAssertEqual(frame.midY, anchor.midY, accuracy: 1)
    }
    touch("phoneCategory-collection.all")
    XCTAssertTrue(app.navigationBars["全部收藏"].waitForExistence(timeout: 4))
    XCTAssertTrue(node("phoneTab-collection").wait(for: \.isHittable, toEqual: true, timeout: 4))
    touch("phoneBrowseCategories")
    touch("phoneDrawerTab-journal")
    touch("工作")
    verify("phoneDiarySearch")
    XCTAssertTrue(node("phoneTab-journal").wait(for: \.isHittable, toEqual: true, timeout: 4))
    touch("日记分类")
    touch("phoneDrawerTab-idea")
    touch("phoneDrawerTab-journal")
    XCTAssertTrue(app.buttons["工作"].firstMatch.isSelected)
    app.buttons["全部类型"].firstMatch.swipeLeft()
    XCTAssertTrue(node("phoneTab-journal").wait(for: \.isHittable, toEqual: true, timeout: 4))
  }

  func testSidebarCreation() {
    start("tasks")
    touch("phoneBrowseCategories")
    func enterName(_ name: String) {
      verify("phoneSidebarName")
      let confirm = node("phoneSidebarConfirm")
      XCTAssertFalse(confirm.isEnabled)
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
      app.typeText(name)
      XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 4))
      // The keyboard can still be repositioning the sheet after the section
      // picker closes. Require a hittable button before the single tap.
      XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 4))
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "Sidebar-" + name
      shot.lifetime = .keepAlways
      add(shot)
      confirm.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      XCTAssertTrue(node("phoneSidebarName").waitForNonExistence(timeout: 5), app.debugDescription)
    }

    menuAction("phoneNewSection", "新建分区", via: .button("phoneDrawerAdd"))
    enterName("Projects")
    let section = verifyRow("Projects")
    XCTAssertTrue(section.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(section.value as? String, "已展开")

    // Select a real section and make sure its new category becomes the
    // active list and the destination when saving a task.
    menuAction("phoneNewTopic", "新建分类", via: .button("phoneDrawerAdd"))
    let picker = node("phoneSidebarSectionPicker")
    XCTAssertTrue(picker.waitForExistence(timeout: 4))
    XCTAssertEqual(picker.value as? String, "Projects")
    for name in ["我的分类", "Projects"] {
      picker.tap()
      // The drawer behind the sheet has an identically titled section button.
      let choices = app.buttons.matching(NSPredicate(format: "label == %@", name))
      guard let option = choices.allElementsBoundByIndex.first(where: \.isHittable) else {
        return XCTFail("No selectable section for \(name)\n\(app.debugDescription)")
      }
      option.tap()
      XCTAssertEqual(picker.value as? String, name)
    }
    touch("phoneSidebarName")
    enterName("Launch")
    XCTAssertTrue(app.navigationBars["Launch"].waitForExistence(timeout: 5))
    _ = openEntryFromCenter()
    verify("phoneEntryTopic")
    XCTAssertEqual(node("phoneEntryTopic").value as? String, "Launch")
    typeInEntry("Prepare samples")
    touch("phoneSaveNewRecord")
    verifyRow("Prepare samples")

    // The bookmark fixture starts with no custom section.
    for (page, title) in [("idea", "Research"), ("collection", "References")] {
      touch("phoneBrowseCategories")
      touch("phoneDrawerTab-" + page)
      verify("phoneCategory-" + page + ".all")
      menuAction("phoneNewTopic", "新建分类", via: .button("phoneDrawerAdd"))
      enterName(title)
      XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
      XCTAssertTrue(node("phoneTab-" + page).isSelected)
    }
  }

  func testModuleReorder() {
    start("tasks")
    verify("phoneTab-idea")
    let note = node("phoneTab-idea")
    let tasks = node("phoneTab-task")
    XCTAssertTrue(tasks.isSelected)
    let initial = tasks.frame.midX
    note.press(forDuration: 0.48, thenDragTo: tasks, withVelocity: .slow, thenHoldForDuration: 0.2)
    // The slot animation continues briefly after the finger lifts.
    let deadline = Date().addingTimeInterval(2)
    while abs(note.frame.midX - initial) > 2 && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.1)
    }
    XCTAssertEqual(note.frame.midX, initial, accuracy: 2, app.debugDescription)
    XCTAssertTrue(tasks.isSelected, "Reordering should not select the dragged tab")
    note.tap()
    XCTAssertTrue(note.wait(for: \.isSelected, toEqual: true, timeout: 5))
    touch("phoneBrowseCategories")
    verify("phoneDrawerTab-idea")
    XCTAssertLessThan(node("phoneDrawerTab-idea").frame.midX, node("phoneDrawerTab-task").frame.midX)
  }
  func testEditorToolbar() {
    for scene in ["detail", "memo", "bookmarkDetail"] {
      start(scene)
      let editor = scene == "memo" ? "phoneMemoInput" : "phoneEditTitle"
      verify(editor)
      verify(scene == "memo" ? "phoneMemoClassify" : "phoneDetailMore")
      XCTAssertFalse(node("phoneContextInsight").exists)
      app.terminate()
    }
  }

  func testFilingEntry() {
    start("categoryFlow")
    for (module, title) in [("idea", "花市随想"), ("task", "预约周末的展览"), ("collection", "色彩与版式")] {
      if module != "idea" { touch("phoneTab-" + module) }
      XCTAssertTrue(node("phoneTab-" + module).wait(for: \.isSelected, toEqual: true, timeout: 4))
      XCTAssertTrue(node("phoneContextInsight").waitForNonExistence(timeout: 4))
      chooseTitleCategory("待分类", module + ".unsorted")
      verifyRow(title)
      let action = node("phoneContextInsight")
      XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 4))
      XCTAssertEqual(action.label, "智能分类")
      action.tap()
      verify("filingConfirm")
      XCTAssertFalse(node("recallInput").exists)
      XCTAssertFalse(node("contextChatPreview").exists)
      touch("取消")
      XCTAssertTrue(node("filingConfirm").waitForNonExistence(timeout: 4))
      verifyRow(title)
      touch("phoneSearch")
      verify("phoneSearchInput")
      XCTAssertFalse(node("phoneContextInsight").exists)
      touch("phoneSearch")
      XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 4))
    }
  }

  func testBasic() {
    start("today")
    touch("phoneBrowseCategories")
    touch("phoneCategory-task.all")
    XCTAssertTrue(app.navigationBars["全部待办"].waitForExistence(timeout: 4))
    let tab = node("phoneTab-idea")
    XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 4))
    tab.tap()
    XCTAssertTrue(app.navigationBars["全部笔记"].waitForExistence(timeout: 4))
    XCTAssertFalse(node("phoneContextInsight").exists)
    touch("phoneNewRecord")
    verify("phoneSaveNewRecord")
    XCTAssertFalse(node("phoneMemoClassify").exists)
    typeInEntry("Fieldnotes 47")
    touch("phoneSaveNewRecord")
    verifyRow("Fieldnotes 47")
  }
  func testIslandCategoryHint() {
    start("tasks")
    touch("phoneBrowseCategories")
    touch("phoneCategory-task.today")
    XCTAssertTrue(app.navigationBars["今天"].waitForExistence(timeout: 4))
    XCTAssertFalse(node("phoneContextInsight").exists)
    let overlays = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == 'phoneIslandHint' OR identifier == 'phoneIslandAction'")).firstMatch
    XCTAssertFalse(overlays.waitForExistence(timeout: 3))
    XCTAssertFalse(node("phoneContextInsight").exists)
    verify("phoneSearch")
  }

  func testIslandTodaySettings() {
    start("tasks")
    touch("phoneBrowseCategories")
    touch("phoneProfile")
    touch("phoneSettings")
    verify("phoneCaptureSettings")
    if !node("phoneIslandSettings").isHittable { app.swipeUp() }
    touch("phoneIslandSettings")
    let settings = app.navigationBars["今日灵动岛"]
    XCTAssertTrue(settings.waitForExistence(timeout: 4))
    settings.buttons.firstMatch.tap()
    XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
    leaveSettingsPage("设置")
    touch("phoneProfileClose")
    XCTAssertTrue(node("phoneProfile").wait(for: \.isHittable, toEqual: true, timeout: 4))
  }

  func testProfileNavigation() {
    start("tasks")
    for page in ["idea", "collection", "journal", "task"] {
      touch("phoneTab-" + page)
      XCTAssertTrue(node("phoneTab-" + page).wait(for: \.isSelected, toEqual: true, timeout: 4))
      verify(page == "journal" ? "phoneDiarySearch" : "phoneSearch")
      XCTAssertFalse(node("phoneContextInsight").exists)
      XCTAssertFalse(node("phoneMore").exists)
      XCTAssertFalse(app.navigationBars.buttons["更多操作"].exists)
    }
    touch("phoneBrowseCategories")
    verify("phoneDrawerAdd")
    XCTAssertFalse(node("phoneDrawerSync").exists)
    touch("phoneDrawerTab-journal")
    verify("全部类型")
    touch("phoneProfile")
    touch("phoneSettings")
    for (id, title) in [("phoneSync", "iCloud 同步"), ("phoneWatchVoice", "Apple Watch")] {
      touch(id)
      leaveSettingsPage(title)
    }
    leaveSettingsPage("设置")
    touch("phoneTrash")
    leaveSettingsPage("最近删除")
    touch("phoneHome")
    XCTAssertTrue(app.navigationBars["我的点滴"].waitForExistence(timeout: 4))
    touch("返回")
    touch("phoneProfileClose")
    XCTAssertTrue(node("phoneDrawerTab-journal").wait(for: \.isSelected, toEqual: true, timeout: 4))
    touch("工作")
    verify("phoneDiarySearch")
  }

  func testBackTapGuide() throws {
    start("notes")
    touch("phoneBrowseCategories")
    touch("phoneProfile")
    touch("phoneSettings")
    touch("phoneCaptureSettings")
    verify("phoneBackTap")
    XCTAssertTrue(app.navigationBars["iPhone"].exists)
    XCTAssertLessThan(node("backTap-double").frame.minY, node("backTapTry").frame.minY)
    settingsShot("Quick collect preview")
    verify("doubleInstallShortcut")
    verify("tripleInstallShortcut")
    let two = node("backTap-double"), three = node("backTap-triple")
    verify("backTap-double")
    // Depending on the OS, a menu picker reports its selection as a
    // separate value or as part of the combined accessibility label.
    func selection(_ item: XCUIElement) -> String? {
      ["收藏", "任务"].first { item.label.contains($0) || item.value as? String == $0 }
    }
    func choose(_ item: XCUIElement, _ target: String) throws {
      item.tap()
      // The covered drawer also contains buttons called 任务 and 收藏.
      let options = app.buttons.matching(NSPredicate(format: "label == %@", target))
      let visible = try XCTUnwrap(options.allElementsBoundByIndex.last(where: \.isHittable))
      visible.tap()
      // Wait for the menu dismissal and both rows to reflect the same preference.
      for _ in 0..<12 {
        if selection(item) == target && selection(two) != selection(three) { return }
        Thread.sleep(forTimeInterval: 0.1)
      }
      settingsShot("Back tap selection")
      XCTFail("The two back tap choices did not update together.")
    }
    let original = try XCTUnwrap(selection(two))
    let opposite = original == "收藏" ? "任务" : "收藏"
    XCTAssertEqual(selection(three), opposite)
    try choose(two, opposite)
    XCTAssertEqual(selection(two), opposite)
    XCTAssertEqual(selection(three), original)
    touch("backTapTry")
    verify("backTapResult")
    XCTAssertEqual(node("backTapResult").label, "轻点 iPhone 背面")
    touch("backTapBack")
    try choose(three, opposite)
    XCTAssertEqual(selection(two), original)
    XCTAssertEqual(selection(three), opposite)
  }

  func testWatchGestureGuide() {
    start("notes")
    touch("phoneBrowseCategories")
    touch("phoneProfile")
    touch("phoneSettings")
    touch("phoneWatchVoice")
    func shot(_ name: String) {
      let picture = XCTAttachment(screenshot: app.screenshot())
      picture.name = name
      picture.lifetime = .keepAlways
      add(picture)
    }
    verify("watchMethod-fingers")
    shot("watch-guide")
    XCTAssertFalse(node("watchMethod-siri").exists)
    verify("dayLiveService")
    touch("watchSpeechModel")
    verify("model-local")
    verify("dayLiveService")
    leaveSettingsPage("智能服务")
    for (method, title) in [("fingers","双指互点录音"), ("face","推荐表盘")] {
      touch("watchMethod-" + method)
      verify("watchTry")
      if method == "fingers" {
        verify("watchInstallShortcut")
        shot("watch-setup")
      }
      touch("watchTry")
      verify("watchTestResult")
      XCTAssertEqual(node("watchTestResult").label, "等待手表开始录音")
      if method == "face" {
        XCTAssertTrue(app.staticTexts["请轻点表盘上的「记一条」，或在手表的括号清单里点「记一条」。"].waitForExistence(timeout: 4))
      }
      if method == "fingers" { shot("watch-trial") }
      touch("watchTrialBack")
      verify("watchTry")
      let bar = app.navigationBars[title]
      XCTAssertTrue(bar.waitForExistence(timeout: 5))
      bar.buttons.firstMatch.tap()
      verify("watchMethod-fingers")
    }
  }

  func testWatchVoiceDelete() {
    start("watchVoiceDelete")
    touch("phoneBrowseCategories")
    touch("phoneProfile")
    touch("phoneSettings")
    touch("phoneWatchVoice")
    XCTAssertTrue(app.navigationBars["Apple Watch"].waitForExistence(timeout: 4))
    let pending = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "转写超时")).firstMatch
    XCTAssertTrue(pending.waitForExistence(timeout: 4), app.debugDescription)
    let corner = app.coordinate(withNormalizedOffset: .zero)
    corner.withOffset(CGVector(dx: app.frame.midX, dy: pending.frame.midY)).press(
      forDuration: 0.05, thenDragTo: corner.withOffset(CGVector(dx: 38, dy: pending.frame.midY)))
    touch("删除")
    let confirm = app.alerts.buttons["删除录音"].firstMatch
    XCTAssertTrue(confirm.waitForExistence(timeout: 4))
    app.alerts.buttons["取消"].tap()
    XCTAssertTrue(confirm.waitForNonExistence(timeout: 4))
    XCTAssertTrue(pending.wait(for: \.isHittable, toEqual: true, timeout: 4))
    pending.press(forDuration: 0.9)
    touch("删除")
    XCTAssertTrue(confirm.waitForExistence(timeout: 4))
    confirm.tap()
    verify("暂无待处理的录音")
    XCTAssertFalse(pending.exists)
  }

  func testFirstTaskAndFavorite() {
    for (kind, name) in [("task", "Pack notebook"), ("collection", "Studio reference")] {
      start("emptyGuide")
      touch("welcome-" + kind)
      verify("phoneSaveNewRecord")
      XCTAssertEqual(node("phoneEntryDate").exists, kind == "task")
      typeInEntry(name)
      touch("phoneSaveNewRecord")
      verifyRow(name)
      XCTAssertTrue(node("phoneTab-" + kind).isSelected)
      XCTAssertFalse(node("welcome-task").exists)
    }
  }

  func testFirstWorkspace() {
    start("emptyGuide")
    func shot(_ name: String) {
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = name
      image.lifetime = .keepAlways
      add(image)
    }
    verify("welcome-idea")
    verify("welcome-collection")
    verify("welcome-task")
    shot("Welcome")
    touch("welcomeExplore")
    verify("phoneCaptureModelSettings")
    verify("phoneCaptureSettings")
    verify("phoneDiarySources")
    verify("phoneSync")
    shot("First settings")
    touch("closeFirstExplore")
    XCTAssertFalse(node("welcome-ai").exists)
    touch("welcome-idea")
    typeInEntry("Launch memo 57")
    touch("phoneSaveNewRecord")
    verifyRow("Launch memo 57")
    XCTAssertFalse(node("phoneContextInsight").exists)
    touch("phoneTab-task")
    XCTAssertFalse(node("welcome-idea").exists)
    touch("phoneSearch")
    verify("phoneSearchScope")
    node("phoneSearchInput").typeText("Launch")
    verifyRow("Launch memo 57")
    touch("phoneSearchScope")
    touch("phoneSearchType-task")
    touch("phoneEmptyAction")
    XCTAssertEqual(node("phoneSearchInput").value as? String, "Launch")
    verifyRow("Launch memo 57")
    shot("Found")
  }

  private func leaveSettingsPage(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
    let bar = app.navigationBars[title]
    XCTAssertTrue(bar.waitForExistence(timeout: 4), title, file: file, line: line)
    bar.buttons.firstMatch.tap()
    XCTAssertTrue(bar.waitForNonExistence(timeout: 4), title, file: file, line: line)
  }

  private func settingsShot(_ name: String) {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = name
    image.lifetime = .keepAlways
    add(image)
  }

  func testLargeSettings() {
    continueAfterFailure = false
    app.launchEnvironment["SNAPSHOT_SCENE"] = "emptyGuide"
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
    app.launch()
    touch("welcomeExplore")
    verify("phoneCaptureSettings")
    settingsShot("Settings large")
    for _ in 0..<4 {
      if node("phoneIslandSettings").isHittable { break }
      app.swipeUp()
    }
    settingsShot("Preferences large")
    touch("phoneIslandSettings")
    leaveSettingsPage("今日灵动岛")
    touch("closeFirstExplore")
    verify("welcome-idea")
  }

  func testSettingsFromProfile() {
    start("emptyGuide")
    touch("phoneBrowseCategories")
    touch("phoneProfile")
    verify("phoneSettings")
    settingsShot("Profile")
    for id in ["phoneExplore", "phoneSync", "phoneCaptureModelSettings", "phoneWatchVoice"] {
      XCTAssertFalse(node(id).exists)
    }
    touch("phoneSettings")
    verify("phoneCaptureSettings")
    verify("phoneCaptureModelSettings")
    verify("phoneDiarySources")
    verify("phoneSync")
    verify("phoneWatchVoice")
    settingsShot("Settings")
    let ordered = ["phoneCaptureSettings", "phoneWatchVoice", "phoneMacCapture", "phoneDiarySources",
                   "phoneAutomaticDiary", "phoneCaptureModelSettings", "phoneSync"]
    for (a, b) in zip(ordered, ordered.dropFirst()) {
      XCTAssertLessThan(node(a).frame.minY, node(b).frame.minY, "Unexpected order of settings \(a), \(b)")
    }
    touch("phoneCaptureSettings")
    verify("phoneBackTap")
    settingsShot("Quick capture")
    leaveSettingsPage("iPhone")
    touch("phoneDiarySources")
    verify("phoneDiarySourcesConnect")
    verify("phonePhotosSource")
    verify("phoneVisitSource")
    verify("phoneCalendarSource")
    XCTAssertLessThan(node("phonePhotosSource").frame.minY, node("phoneVisitSource").frame.minY)
    XCTAssertLessThan(node("phoneVisitSource").frame.minY, node("phoneCalendarSource").frame.minY)
    settingsShot("Connectors")
    leaveSettingsPage("连接器")
    touch("phoneMacCapture")
    settingsShot("Mac capture")
    leaveSettingsPage("Mac")
    touch("phoneAutomaticDiary")
    verify("phoneDiarySync")
    settingsShot("Automatic diary")
    leaveSettingsPage("自动日记")
    if !node("phoneSync").isHittable { app.swipeUp() }
    touch("phoneSync")
    verify("chooseSyncFolder")
    settingsShot("Sync")
    leaveSettingsPage("iCloud 同步")
    leaveSettingsPage("设置")
    touch("phoneProfileClose")
    verify("phoneProfile")
  }

  func testFirstLocalAssistant() {
    start("emptyGuide")
    touch("welcomeExplore")
    touch("phoneCaptureModelSettings")
    verify("model-local")
    verify("dayLiveService")
    verify("singleSpeechService")
    XCTAssertFalse(node("modelLocalDemo").exists)
    XCTAssertFalse(node("watchSpeechModel").exists)
    settingsShot("Local intelligence")
    touch("captureModelSettings")
    verify("modelAPIKey")
    settingsShot("Connect model")
    touch("modelProvider")
    verify("通义千问")
    verify("智谱 GLM")
    verify("自定义兼容接口")
    settingsShot("Provider choices")
    touch("通义千问")
    verify("modelProvider")
    settingsShot("Selected provider")
    XCTAssertFalse(node("modelID").exists)
    touch("高级设置")
    verify("modelID")
    XCTAssertEqual(node("modelID").value as? String, "qwen-plus")
    touch("取消")
    verify("model-local")
    leaveSettingsPage("智能服务")
    touch("closeFirstExplore")
    verify("welcome-idea")
  }

  func testFreshSyncGuide() {
    start("emptyGuide")
    touch("phoneTab-journal")
    touch("phoneDiaryConnect")
    verify("chooseSyncFolder")
    XCTAssertFalse(node("verifySyncConnection").exists)
    let guide = XCTAttachment(screenshot: app.screenshot())
    guide.name = "First connection"
    guide.lifetime = .keepAlways
    add(guide)
    touch("完成")
    touch("phoneTab-idea")
    touch("phoneBrowseCategories")
    touch("phoneProfile")
    XCTAssertTrue(node("phoneProfileEdit").waitForExistence(timeout: 4))
    XCTAssertTrue(node("phoneProfileEdit").label.contains("我的清单"))
    touch("phoneSettings")
    touch("phoneDiarySources")
    touch("phoneDiarySourcesConnect")
    verify("chooseSyncFolder")
  }

  func testProfileNickname() {
    start("notes")
    touch("phoneBrowseCategories")
    touch("phoneProfile")
    touch("phoneProfileEdit")
    let field = app.textFields["phoneNickname"]
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    field.coordinate(withNormalizedOffset: .init(dx: 0.98, dy: 0.5)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    let nickname = "Lyra"
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String)?.count ?? 0) + nickname)
    let edited = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", nickname), object: field)
    XCTAssertEqual(XCTWaiter.wait(for: [edited], timeout: 4), .completed)
    touch("phoneProfileSave")
    func checkName(_ id: String) {
      let item = node(id)
      XCTAssertTrue(item.waitForExistence(timeout: 4))
      XCTAssertTrue(item.label.contains(nickname), item.label)
    }
    checkName("phoneProfileEdit")
    touch("phoneProfileClose")
    checkName("phoneProfile")
    app.terminate()
    app.launchEnvironment["FIXTURE_KEEP_PROFILE"] = "1"
    start("collection")
    touch("phoneBrowseCategories")
    checkName("phoneProfile")
    touch("phoneProfile")
    checkName("phoneProfileEdit")
    touch("phoneProfileEdit")
    let restored = app.textFields["phoneNickname"]
    XCTAssertTrue(restored.waitForExistence(timeout: 4))
    XCTAssertEqual(restored.value as? String, nickname)
  }

  func testEntryNoteLayout() { checkEntryLayout("notes", prompt: "写下笔记…") }
  func testEntryTaskLayout() { checkEntryLayout("tasks", prompt: "准备做什么？") }
  func testEntryCollectionLayout() { checkEntryLayout("collection", prompt: "粘贴链接或添加收藏内容") }

  private func openHomeMenu(_ springboard: XCUIApplication) {
    let icon = springboard.icons["Walkthrough"].firstMatch
    for _ in 0..<3 {
      if icon.exists && icon.isHittable { break }
      springboard.swipeLeft()
    }
    guard icon.exists && icon.isHittable else {
      XCTFail("Missing Walkthrough icon on the simulator Home Screen")
      return
    }
    icon.press(forDuration: 1.2)
  }

  func testHomeTaskFromDatedDraft() {
    start("today")
    _ = openEntryFromCenter()
    typeInEntry("Draft74")
    let date = node("phoneEntryDate")
    XCTAssertEqual(date.value as? String, "今天")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    openHomeMenu(springboard)
    springboard.descendants(matching: .any)["添加任务"].firstMatch.tap()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    let automatic = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "自动识别"), object: date)
    XCTAssertEqual(XCTWaiter.wait(for: [automatic], timeout: 7), .completed,
                   "Expected an unscoped task, got \(String(describing: date.value))")
    XCTAssertFalse(node("phoneSaveNewRecord").isEnabled)
    tapOutsideEntry()
    _ = openEntryFromCenter()
    verifyEntryText("Draft74")
    XCTAssertEqual(date.value as? String, "今天")
  }

  func testTaskDraftAcrossFilters() {
    start("tasks")
    touch("phoneBrowseCategories")
    touch("phoneCategory-task.unsorted")
    func filter(_ name: String) {
      let id = name == "明天" ? "phoneTime-task.tomorrow" : "phoneTime-task.undated"
      chooseFilters(id)
      verifyFilteredTitle("待分类", name)
    }
    filter("明天")
    _ = openEntryFromCenter()
    typeInEntry("Pickup")
    let date = node("phoneEntryDate")
    XCTAssertEqual(date.value as? String, "明天")
    tapOutsideEntry()
    filter("无日期")
    _ = openEntryFromCenter()
    XCTAssertTrue(date.waitForExistence(timeout: 5))
    XCTAssertEqual(date.value as? String, "无日期")
    XCTAssertFalse(node("phoneSaveNewRecord").isEnabled)
    typeInEntry("Read")
    tapOutsideEntry()
    filter("明天")
    _ = openEntryFromCenter()
    verifyEntryText("Pickup")
    XCTAssertEqual(date.value as? String, "明天")
  }

  func testHomeScreenCapture() {
    start("today")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let actions = ["笔记", "任务", "收藏"]
    for (index, category) in (actions + ["笔记"]).enumerated() {
      XCUIDevice.shared.press(.home)
      XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
      // Exercise both scene connection and return to an existing scene.
      if index == 0 { app.terminate() }
      openHomeMenu(springboard)
      for name in actions {
        let item = springboard.descendants(matching: .any)["添加" + name].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 4), "Missing 添加" + name)
      }
      if index == 0 {
        let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        menu.name = "Home Screen actions"
        menu.lifetime = .keepAlways
        add(menu)
      }
      springboard.descendants(matching: .any)["添加" + category].firstMatch.tap()
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
      let save = node("phoneSaveNewRecord")
      XCTAssertTrue(save.wait(for: \.label, toEqual: "保存" + category, timeout: 8))
      XCTAssertTrue(app.textViews["phoneNewRecordText"].firstMatch.waitForExistence(timeout: 8))
      if index == actions.count {
        verifyEntryText("123")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        touch("phoneTab-idea")
        verifyRow("123")
        return
      }
      XCTAssertFalse(save.isEnabled)
      let topic = node("phoneEntryTopic")
      // Categories use a menu with a value. With no categories the same
      // destination is exposed as the label of a noninteractive view.
      let expected = "待分类"
      XCTAssertTrue(topic.label == expected || topic.value as? String == expected, topic.debugDescription)
      if category == "任务" {
        // The fixture starts on Today. A Home Screen task must not inherit that date.
        XCTAssertEqual(node("phoneEntryDate").value as? String, "自动识别")
      }
      typeInEntry(["123", "456", "789"][index])
      XCTAssertTrue(save.isEnabled)
      // Leave the note in the editor. An incoming task must preserve it
      // before opening the other editor, and restoring it must not send it.
      if index == 0 { continue }
      tapOutsideEntry()
      XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
    }
  }

  func testTopicAppearance() {
    start("tasks")
    touch("phoneBrowseCategories")
    let reading = node("phoneCategory-reading")
    func editStyle() {
        XCTAssertTrue(reading.waitForExistence(timeout: 5))
        reading.press(forDuration: 0.8)
        touch("图标与颜色")
        verify("恢复默认")
    }
    editStyle()
    touch("团队")
    let candidate = app.buttons["礼物"].firstMatch
    XCTAssertTrue(candidate.waitForExistence(timeout: 3))
    let neutral = candidate.screenshot().pngRepresentation
    touch("靛蓝")
    XCTAssertEqual(candidate.screenshot().pngRepresentation, neutral,
                   "Changing the preview color must leave other icons unchanged")
    XCTAssertTrue(app.buttons["团队"].firstMatch.isSelected)
    touch("完成")
    XCTAssertTrue(node("恢复默认").waitForNonExistence(timeout: 4))
    editStyle()
    XCTAssertTrue(app.buttons["靛蓝"].firstMatch.isSelected)
    XCTAssertTrue(app.buttons["团队"].firstMatch.isSelected)
    touch("恢复默认")
    XCTAssertTrue(app.buttons["默认"].firstMatch.isSelected)
    XCTAssertTrue(app.buttons["文件夹"].firstMatch.isSelected)
    touch("完成")
  }

  private func verifyBrowse(_ mode: String, diary: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
    let menu = node("phoneBrowseMenu")
    let search = node(diary ? "phoneDiarySearch" : "phoneSearch")
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 4), file: file, line: line)
    XCTAssertTrue(search.isHittable, file: file, line: line)
    XCTAssertEqual(menu.label, "切换视图，当前为" + mode, file: file, line: line)
    XCTAssertEqual(menu.frame.midY, search.frame.midY, accuracy: 2, file: file, line: line)
    XCTAssertLessThanOrEqual(menu.frame.maxX, search.frame.minX + 1, file: file, line: line)
    XCTAssertLessThan(search.frame.minX - menu.frame.maxX, 24, file: file, line: line)
  }

  private func switchBrowse(_ mode: String, file: StaticString = #filePath, line: UInt = #line) {
    let id: String
    switch mode {
    case "周度": id = "phoneWeekPlan"
    case "月度": id = "phoneBrowse-月历"
    case "月历": id = "phoneDiaryToggle"
    default: id = "phoneBrowse-" + mode
    }
    menuAction(id, mode, via: .button("phoneBrowseMenu"), file: file, line: line)
    verifyBrowse(mode, diary: mode == "月历" || mode == "时间线", file: file, line: line)
  }

  private func verifyFilteredTitle(_ category: String, _ filter: String, file: StaticString = #filePath, line: UInt = #line) {
    let bar = app.navigationBars.firstMatch
    let matched = NSPredicate { _, _ in
      guard bar.exists else { return false }
      let description = bar.debugDescription
      return description.contains(category) && description.contains(filter)
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: matched, object: bar)], timeout: 5),
                   .completed, bar.debugDescription, file: file, line: line)
  }

  func testFilteredProjectToolbar() {
    start("filteredProject")
    verifyFilteredTitle("阅读清单", "无日期")
    verifyBrowse("列表")
    XCTAssertFalse(node("phoneContextInsight").exists)
    switchBrowse("月度")
    switchBrowse("列表")
    touch("phoneSearch")
    verify("phoneSearchInput")
    touch("phoneSearch")
    verifyBrowse("列表")
  }

  // Each call exercises a single presentation. A second tap must work without reopening the panel.
  private func chooseFilters(_ ids: String..., capture: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
    touch("phoneFilterTitle", file: file, line: line)
    for id in ids {
      let chip = node(id)
      let expand = node(id.hasPrefix("phoneTime-") ? "phoneFilterExpand-time" : "phoneFilterExpand-topic")
      if (!chip.exists || !chip.isHittable) && expand.exists && expand.isHittable { expand.tap() }
      XCTAssertTrue(chip.wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription, file: file, line: line)
      chip.tap()
    }
    if let capture {
      for id in ids {
        XCTAssertTrue(node(id).wait(for: \.isSelected, toEqual: true, timeout: 3), id, file: file, line: line)
      }
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "DualFilters-" + capture
      shot.lifetime = .keepAlways
      add(shot)
    }
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.83)).tap()
    XCTAssertTrue(node(ids.last!).waitForNonExistence(timeout: 4), app.debugDescription, file: file, line: line)
  }

  private func chooseTitleCategory(_ label: String, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
    chooseFilters("phoneProject-" + id, file: file, line: line)
    XCTAssertTrue(app.navigationBars[label].waitForExistence(timeout: 4), app.debugDescription, file: file, line: line)
  }

  func testDualFilterExpansion() {
    start("categoryFlow")
    touch("phoneFilterTitle")
    touch("phoneFilterExpand-topic")
    let baking = node("phoneProject-baking")
    XCTAssertTrue(baking.wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "DualFilters-expanded"
    shot.lifetime = .keepAlways
    add(shot)
    baking.tap()
    touch("phoneTime-idea.today")
    XCTAssertTrue(baking.wait(for: \.isSelected, toEqual: true, timeout: 3))
    touch("phoneFilterExpand-topic")
    XCTAssertTrue(baking.wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.83)).tap()
    verifyFilteredTitle("烘焙", "今天")
    touch("phoneTab-task")
    touch("phoneFilterTitle")
    touch("phoneFilterExpand-time")
    touch("phoneTime-task.completed")
    touch("phoneProject-work")
    XCTAssertTrue(node("phoneTime-task.completed").isSelected && node("phoneProject-work").isSelected)
  }

  func testMatchExcerpt() {
    start("contextSearch")
    let title = verifyRow("微信 试用")
    let excerpt = verifyRow("微信试用的招募名单已经确认")
    XCTAssertLessThan(title.frame.minY, excerpt.frame.minY)
    XCTAssertTrue(excerpt.label.contains("收集反馈"))
    excerpt.tap()
    verify("phoneDetailMore")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    verify("phoneSearchInput")
    XCTAssertEqual(node("phoneSearchInput").value as? String, "微信 试用")
    verifyRow("微信试用的招募名单已经确认")
  }

  func testDualFilters() {
    start("categoryDual")
    // Check the visible list count for the intersection, without opening a second view.
    func verifyScope(_ title: String, _ group: String, _ count: Int, file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 4), app.debugDescription, file: file, line: line)
      let header = node("phoneGroup-" + group)
      XCTAssertTrue(header.waitForExistence(timeout: 4), file: file, line: line)
      XCTAssertEqual(header.value as? String, "\(count) 条，已展开", file: file, line: line)
      XCTAssertFalse(node("phoneContextInsight").exists, file: file, line: line)
      XCTAssertTrue(node("phoneFilterTitle").wait(for: \.isHittable, toEqual: true, timeout: 4))
    }
    chooseFilters("phoneTime-idea.today", "phoneProject-design", capture: "notes")
    verifyRow("设计走查")
    XCTAssertFalse(row(containing: "收集灵感的方式").exists)
    XCTAssertFalse(row(containing: "徒步路线与海拔").exists)
    verifyScope("今天 · 产品与设计", "今天", 3)
    // Tapping the selected topic clears just that row. The time survives until explicitly cleared.
    chooseFilters("phoneProject-design")
    verifyRow("徒步路线与海拔")
    XCTAssertFalse(row(containing: "收集灵感的方式").exists)
    chooseFilters("phoneTime-all", "phoneProject-design", "phoneTime-idea.today")
    verifyFilteredTitle("产品与设计", "今天")
    verifyRow("设计走查")
    XCTAssertFalse(row(containing: "徒步路线与海拔").exists)
    XCTAssertFalse(row(containing: "收集灵感的方式").exists)

    touch("phoneTab-task")
    chooseFilters("phoneProject-work", "phoneTime-task.tomorrow", capture: "tasks")
    verifyRow("产品评审记录")
    XCTAssertFalse(row(containing: "归还借阅的书").exists)
    XCTAssertFalse(row(containing: "和设计师确认").exists)
    verifyScope("明天 · 👨🏻‍💻 工作", "tomorrow", 1)
    chooseFilters("phoneProject-reading")
    verifyRow("归还借阅的书")
    XCTAssertFalse(row(containing: "设计心理学").exists)
    chooseFilters("phoneTime-task.tomorrow")
    verifyRow("设计心理学")
    XCTAssertFalse(row(containing: "产品评审记录").exists)

    touch("phoneTab-collection")
    chooseFilters("phoneTime-collection.today", "phoneProject-places", capture: "bookmarks")
    verifyRow("杭州的秋天")
    XCTAssertFalse(row(containing: "昨天的公园").exists)
    XCTAssertFalse(row(containing: "图标设计手册").exists)
    verifyScope("今天 · 去过的地方", "今天", 2)
    chooseFilters("phoneProject-all")
    verifyRow("图标设计手册")
    XCTAssertFalse(row(containing: "昨天的公园").exists)
  }

  func testNoteTitleCategories() {
    start("categoryFlow")
    chooseTitleCategory("产品与设计", "design")
    verifyRow("设计走查")
    verifyRow("收集灵感的方式")
    XCTAssertFalse(row(containing: "花市随想").exists)
    chooseFilters("phoneTime-idea.today")
    verifyFilteredTitle("产品与设计", "今天")
    verifyRow("设计走查")
    XCTAssertFalse(row(containing: "收集灵感的方式").exists)
    chooseFilters("phoneTime-all")
    verifyRow("收集灵感的方式")
    XCTAssertFalse(row(containing: "花市随想").exists)
    chooseTitleCategory("待分类", "idea.unsorted")
    verifyRow("花市随想")
    XCTAssertFalse(row(containing: "设计走查").exists)
    chooseTitleCategory("全部笔记", "all")
    verifyRow("设计走查")
    verifyRow("花市随想")
    switchBrowse("分类")
    chooseTitleCategory("户外旅行", "outdoor")
    verifyBrowse("分类")
    XCTAssertTrue(boardRow("徒步路线与海拔").waitForExistence(timeout: 4))
    XCTAssertTrue(boardRow("设计走查").waitForNonExistence(timeout: 4))
    touch("categoryCard-outdoor")
    verifyBrowse("列表")
    chooseTitleCategory("阅读计划", "books")
    verifyRow("重读《小王子》")
    touch("phoneBoardBack")
    verifyBrowse("分类")
    XCTAssertTrue(boardRow("徒步路线与海拔").waitForExistence(timeout: 4))
    XCTAssertFalse(boardRow("重读《小王子》").exists)
  }

  func testCollectionTitleCategories() {
    start("categoryFlow")
    touch("phoneTab-collection")
    chooseTitleCategory("去过的地方", "places")
    verifyRow("杭州的秋天")
    XCTAssertFalse(row(containing: "图标设计手册").exists)
    chooseTitleCategory("灵感库", "inspiration")
    verifyRow("图标设计手册")
    XCTAssertFalse(row(containing: "杭州的秋天").exists)
    chooseTitleCategory("网页", "collection.web")
    verifyRow("本月书单")
    chooseFilters("phoneTime-collection.today")
    verifyFilteredTitle("网页", "今天")
    verifyRow("本月书单")
    XCTAssertFalse(row(containing: "杭州的秋天").exists)
    chooseFilters("phoneProject-all", "phoneTime-all")
    XCTAssertTrue(app.navigationBars["全部收藏"].waitForExistence(timeout: 4))
    verifyRow("杭州的秋天")
    verifyRow("图标设计手册")
  }

  func testTaskProjectTitleMenu() throws {
    start("tasks")
    verifyBrowse("列表")
    chooseTitleCategory("阅读清单", "reading")
    _ = verifyRow("设计心理学")
    XCTAssertFalse(row(containing: "产品评审记录").exists)
    switchBrowse("周度")
    chooseTitleCategory("👨🏻‍💻 工作", "work")
    verify("weekAdd-周一")
    XCTAssertFalse(row(containing: "设计心理学").exists)
    switchBrowse("月度")
    touch("下个月")
    // Wait for the destination month rather than reading the outgoing
    // selected cell during the crossfade.
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd"
    let next = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: Date()))
    let selected = "phoneMonthDay-" + format.string(from: next)
    XCTAssertTrue(node(selected).waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(node(selected).isSelected)
    chooseTitleCategory("待分类", "task.unsorted")
    XCTAssertTrue(node(selected).isSelected)
    chooseTitleCategory("全部待办", "all")
    XCTAssertTrue(node(selected).isSelected)
    chooseTitleCategory("阅读清单", "reading")
    chooseFilters("phoneTime-task.undated")
    verifyFilteredTitle("阅读清单", "无日期")
    _ = verifyRow("设计心理学")
    switchBrowse("月度")
    chooseTitleCategory("全部待办", "all")
    verify("phoneMonthAdd")
    switchBrowse("列表")
    _ = verifyRow("产品评审记录")
  }

  func testTaskBrowseModes() throws {
    start("tasks")
    switchBrowse("月度")
    // Exercise a deliberate selection away from today, including a month change.
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd"
    let month = try XCTUnwrap(Calendar.current.dateInterval(of: .month, for: Date()))
    let date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 14, to: month.start))
    let initial = "phoneMonthDay-" + format.string(from: date)
    touch(initial)
    XCTAssertTrue(node(initial).isSelected, app.debugDescription)
    let next = try XCTUnwrap(Calendar.current.date(byAdding: .month, value: 1, to: date))
    let day = "phoneMonthDay-" + format.string(from: next)
    touch("下个月")
    XCTAssertTrue(node(day).waitForExistence(timeout: 4), app.debugDescription)
    XCTAssertTrue(node(day).isSelected, app.debugDescription)
    switchBrowse("周度")
    verify("weekAdd-周一")
    switchBrowse("月度")
    XCTAssertTrue(node(day).waitForExistence(timeout: 4), app.debugDescription)
    XCTAssertTrue(node(day).isSelected, app.debugDescription)
    touch("phoneMonthAdd")
    typeInEntry("CalendarAdd")
    touch("phoneSaveNewRecord")
    _ = verifyRow("CalendarAdd")
    switchBrowse("列表")
  }

  func testNoteBrowseModes() {
    start("notes")
    verifyBrowse("列表")
    switchBrowse("卡片")
    let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phoneTile-'"))
    XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 4))
    XCTAssertEqual(tiles.count, 3)
    if app.frame.width >= 350 {
      XCTAssertEqual(tiles.element(boundBy: 0).frame.minY, tiles.element(boundBy: 1).frame.minY, accuracy: 1)
    }
    switchBrowse("列表")
    _ = verifyRow("设计走查")
  }

  func testCollectionBrowseModes() {
    start("collection")
    XCTAssertFalse(node("phoneMedia-collection.image").exists)
    chooseFilters("phoneProject-collection.image")
    verifyBrowse("画廊")
    switchBrowse("列表")
    chooseFilters("phoneProject-collection.file")
    verifyBrowse("列表")
    chooseFilters("phoneProject-collection.image")
    verifyBrowse("列表")
    switchBrowse("画廊")
  }

  private func boardRow(_ title: String) -> XCUIElement {
    app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH 'categoryEntry-' AND label CONTAINS %@", title)
    ).firstMatch
  }

  func testCategoryBrowse() {
    start("categoryFlow")
    verifyBrowse("列表")
    switchBrowse("分类")
    verify("categoryCard-design")
    XCTAssertTrue(boardRow("设计走查").waitForExistence(timeout: 4))
    touch("phoneTab-task")
    verifyBrowse("列表")
    switchBrowse("分类")
    verify("categoryCard-work")
    touch("phoneTab-collection")
    verifyBrowse("列表")
    switchBrowse("分类")
    verify("categoryCard-places")
    XCTAssertTrue(boardRow("杭州的秋天").waitForExistence(timeout: 4))
    chooseFilters("phoneProject-collection.web")
    verifyBrowse("分类")
    XCTAssertTrue(boardRow("本月书单").waitForExistence(timeout: 4))
    XCTAssertTrue(boardRow("杭州的秋天").waitForNonExistence(timeout: 4))
    chooseFilters("phoneProject-all")
    switchBrowse("列表")
    touch("phoneTab-idea")
    verifyBrowse("分类")
    // The time shortcut must constrain the same records as the ordinary list.
    touch("phoneBrowseCategories")
    touch("phoneCategory-idea.yesterday")
    verifyBrowse("分类")
    let yesterday = boardRow("花市随想")
    XCTAssertTrue(yesterday.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(boardRow("设计走查").waitForNonExistence(timeout: 4))
    yesterday.tap()
    verify("phoneMemoInput")
    touch("phoneMemoBrowse")
    verifyBrowse("分类")
    touch("phoneTab-task")
    verifyBrowse("分类")
    touch("phoneTab-collection")
    verifyBrowse("列表")
  }

  func testCategoryMove() {
    start("categoryNotes")
    verifyBrowse("分类")
    func move(_ title: String, to key: String) {
      let source = boardRow(title)
      let target = node("categoryCard-" + key)
      XCTAssertTrue(source.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
      XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
      let center = CGVector(dx: 0.5, dy: 0.5)
      source.coordinate(withNormalizedOffset: center)
        .press(forDuration: 0.8, thenDragTo: target.coordinate(withNormalizedOffset: center),
               withVelocity: .slow, thenHoldForDuration: 0.35)
      XCTAssertTrue(node("categoryMoveUndo").wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription)
    }
    let baking = node("categoryCard-baking")
    XCTAssertTrue(baking.waitForExistence(timeout: 4))
    XCTAssertEqual(baking.value as? String, "0")
    move("花市随想", to: "baking")
    XCTAssertEqual(baking.value as? String, "1")
    touch("categoryMoveUndo")
    XCTAssertTrue(node("categoryMoveUndo").waitForNonExistence(timeout: 4))
    XCTAssertEqual(baking.value as? String, "0")
    move("设计走查", to: "unsorted")
    // Verify the persisted membership from the normal list, independently of
    // the board. The original unfiled row must also be back after the undo.
    XCTAssertLessThanOrEqual(node("categoryCard-unsorted").frame.maxY, boardRow("设计走查").frame.minY + 1)
    touch("categoryCard-unsorted")
    verifyBrowse("列表")
    verifyRow("设计走查")
    verifyRow("花市随想")
    XCTAssertFalse(row(containing: "加快录入").exists)
    touch("phoneBoardBack")
    verifyBrowse("分类")
    verify("categoryCard-design")
  }

  func testCategoryTaskDrill() {
    start("categoryTasks")
    verifyBrowse("分类")
    touch("categoryCard-work")
    verifyBrowse("列表")
    verifyRow("整理产品评审记录")
    XCTAssertFalse(row(containing: "设计心理学").exists)
    touch("phoneBoardBack")
    verifyBrowse("分类")
    let task = boardRow("整理产品评审记录")
    XCTAssertTrue(task.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
    task.tap()
    verify("phoneEditTaskDate")
  }

  func testWeekPlanDrag() {
    start("tasks")
    switchBrowse("周度")
    let backlog = verifyRow("设计心理学")
    XCTAssertFalse(node("phoneNewRecord").frame.intersects(backlog.frame))
    touch("weekAdd-周一")
    typeInEntry("WeekMove")
    touch("phoneSaveNewRecord")
    let source = verifyRow("WeekMove")
    let target = node("weekAdd-周二")
    XCTAssertTrue(target.waitForExistence(timeout: 5))
    let left = source.frame.midX
    XCTAssertLessThan(left, target.frame.minX)
    let destination = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .withOffset(CGVector(dx: -48, dy: 48))
    source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .press(forDuration: 0.75, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.35)
    let undo = app.buttons["撤销"].firstMatch
    XCTAssertTrue(undo.waitForExistence(timeout: 3), app.debugDescription)
    XCTAssertGreaterThan(verifyRow("WeekMove").frame.midX, left + 60)
    // Use the actual tap point, not an accessibility action that could mask a hit-test bug.
    XCTAssertGreaterThanOrEqual(undo.frame.height, 44)
    XCTAssertLessThanOrEqual(undo.frame.maxY, target.frame.minY)
    undo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(undo.waitForNonExistence(timeout: 3))
    XCTAssertEqual(verifyRow("WeekMove").frame.midX, left, accuracy: 3)
    let originalY = source.frame.midY
    let wednesday = node("weekAdd-周三").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .withOffset(CGVector(dx: -48, dy: 48))
    source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .press(forDuration: 0.7, thenDragTo: wednesday, withVelocity: .slow, thenHoldForDuration: 0.2)
    XCTAssertTrue(undo.waitForExistence(timeout: 3))
    XCTAssertGreaterThan(verifyRow("WeekMove").frame.midY, originalY + 60)
    undo.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
    XCTAssertTrue(undo.waitForNonExistence(timeout: 3))
    XCTAssertEqual(verifyRow("WeekMove").frame.midY, originalY, accuracy: 3)
    let noDate = backlog.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .press(forDuration: 0.7, thenDragTo: noDate, withVelocity: .default, thenHoldForDuration: 0.2)
    XCTAssertTrue(undo.waitForExistence(timeout: 3))
    XCTAssertTrue(app.staticTexts["已移至无日期"].firstMatch.exists)
    XCTAssertGreaterThan(verifyRow("WeekMove").frame.midY, originalY + 200)
    undo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(undo.waitForNonExistence(timeout: 3))
    XCTAssertEqual(verifyRow("WeekMove").frame.midY, originalY, accuracy: 3)
    source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    verify("phoneEditTaskDate")
  }

  func testEntryDestination() {
    start("tasks")
    _ = openEntryFromCenter()
    let topic = node("phoneEntryTopic")
    XCTAssertTrue(topic.waitForExistence(timeout: 5))
    XCTAssertEqual(topic.value as? String, "待分类")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
    app.typeText("Draft")
    menuAction("阅读清单", "阅读清单", via: .button("phoneEntryTopic"))
    XCTAssertTrue(app.keyboards.firstMatch.exists)
    XCTAssertEqual(topic.value as? String, "阅读清单")
    tapOutsideEntry()
    _ = openEntryFromCenter()
    XCTAssertTrue(topic.waitForExistence(timeout: 5))
    XCTAssertEqual(topic.value as? String, "阅读清单")
    verifyEntryText("Draft")
    menuAction("待分类", "待分类", via: .button("phoneEntryTopic"))
    XCTAssertEqual(topic.value as? String, "待分类")
    verifyEntryText("Draft")
  }

  func testEntryHeldDelete() {
    start("entryDelete")
    let key = app.keyboards.keys["delete"].firstMatch
    XCTAssertTrue(key.waitForExistence(timeout: 8))
    let editor = entryEditor
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    let field = entryField(editor)
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    let original = field.value as? String ?? ""
    XCTAssertTrue(original.hasSuffix("尾"))
    key.tap()
    let once = String(original.dropLast())
    let single = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", once), object: field)
    XCTAssertEqual(XCTWaiter.wait(for: [single], timeout: 3), .completed)
    key.press(forDuration: 4.8)
    let remaining = field.value as? String ?? ""
    XCTAssertTrue(remaining.hasPrefix("保留开头") && once.hasPrefix(remaining))
    XCTAssertTrue(remaining.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("。"), remaining)
    XCTAssertGreaterThan(once.count - remaining.count, 48)
    Thread.sleep(forTimeInterval: 0.6)
    XCTAssertEqual(field.value as? String, remaining)
    tapOutsideEntry()
  }

  func testEntryReopenPasteHeldDelete() {
    let sample = String(repeating: "今天天气不错我们一起去公园散步吧", count: 3)
    app.launchEnvironment["ENTRY_PASTE_SAMPLE"] = sample
    start("notes")
    let keyboard = app.keyboards.firstMatch
    let field = app.textViews["phoneNewRecordText"].firstMatch
    let save = node("phoneSaveNewRecord")
    let key = keyboard.keys["delete"].firstMatch

    _ = openEntryFromCenter()
    XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
    tapOutsideEntry()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    _ = openEntryFromCenter()
    XCTAssertTrue(key.waitForExistence(timeout: 8))
    XCTAssertTrue(field.waitForExistence(timeout: 5), "Plain text must reopen in the native editor")
    XCTAssertFalse(app.webViews["phoneNewRecordText"].firstMatch.exists)
    XCTAssertFalse(save.isEnabled)

    // Paste is the first edit in the reopened editor. Do not send a single
    // backspace or tap the caret before testing the physical key hold.
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.32)).press(forDuration: 0.9)
    let paste = app.descendants(matching: .any).matching(NSPredicate(
      format: "identifier == 'com.apple.menu.standard-paste' OR label == '粘贴' OR label == 'Paste'"
    )).firstMatch
    XCTAssertTrue(paste.waitForExistence(timeout: 4), app.debugDescription)
    paste.tap()

    for source in ["paste", "type"] {
      if source == "type" { app.typeText(sample) }
      let filled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", sample), object: field)
      XCTAssertEqual(XCTWaiter.wait(for: [filled], timeout: 5), .completed, source)
      XCTAssertFalse(app.webViews["phoneNewRecordText"].firstMatch.exists, source)
      XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 3))
      key.press(forDuration: 4.8)
      XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 3),
                    "\(source) left \(String(describing: field.value))")
      XCTAssertTrue(field.exists, source)
      XCTAssertTrue((field.value as? String ?? "").isEmpty, source)
      XCTAssertTrue(keyboard.exists, source)
    }
    tapOutsideEntry()
  }

  func testEntryAfterForeground() {
    start("notes")
    let keyboard = app.keyboards.firstMatch
    _ = openEntryFromCenter()
    XCTAssertTrue(keyboard.waitForExistence(timeout: 6))
    tapOutsideEntry()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 4))
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
    app.activate()
    _ = openEntryFromCenter()
    XCTAssertTrue(keyboard.waitForExistence(timeout: 6))
    // Never tap the text area. The first keystroke must reach the new editor.
    app.typeText("7")
    verifyEntryText("7")
    tapOutsideEntry()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 4))
  }

  func testEntryReopen() {
    start("tasks")
    let plus = node("phoneNewRecord")
    XCTAssertTrue(plus.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let initial = plus.frame
    for _ in 0..<3 {
      _ = openEntryFromCenter()
      XCTAssertTrue(entryEditor.waitForExistence(timeout: 6))
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
      XCTAssertFalse(plus.exists && plus.isHittable)
      tapOutsideEntry()
      XCTAssertTrue(plus.wait(for: \.isHittable, toEqual: true, timeout: 2))
      XCTAssertEqual(plus.frame.midY, initial.midY, accuracy: 1)
      XCTAssertEqual(plus.frame.midX, initial.midX, accuracy: 1)
    }
  }

  private func openEntryFromCenter() -> XCUIElement {
    // A hit outside the circular button can select a row that also contains a WebView.
    let plus = node("phoneNewRecord")
    XCTAssertTrue(plus.wait(for: \.isHittable, toEqual: true, timeout: 10))
    plus.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    return plus
  }

  private func checkEntryLayout(_ scene: String, prompt: String) {
    func snapshot(_ stage: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "entry-\(scene)-\(stage)"
      shot.lifetime = .keepAlways
      add(shot)
    }
    start(scene)
    let plus = openEntryFromCenter()
    let editor = entryEditor
    let save = node("phoneSaveNewRecord")
    XCTAssertTrue(editor.waitForExistence(timeout: 10), "Quick entry did not open")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    snapshot("empty")
    let empty = editor.frame
    XCTAssertGreaterThan(empty.width, app.frame.width * 0.78)
    XCTAssertEqual(empty.midX, app.frame.midX, accuracy: 6)
    XCTAssertLessThan(empty.height, 100)
    XCTAssertFalse(save.isEnabled)
    XCTAssertFalse(plus.exists && plus.isHittable)

    // WebKit can report local coordinates for both the text view and its placeholder.
    let field = entryField(editor)
    let hint = editor.elementType == .webView ? field.staticTexts[prompt].firstMatch : app.staticTexts[prompt].firstMatch
    if field.exists && hint.exists {
      let rect = field.frame, text = hint.frame
      XCTAssertEqual(text.minX, rect.minX, accuracy: 6)
      XCTAssertEqual(text.minY, rect.minY, accuracy: 14)
      XCTAssertLessThanOrEqual(text.maxX, rect.maxX + 1)
    }

    // Type without tapping the editor again, exercising initial autofocus.
    let lines = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon"]
    for (index, line) in lines.enumerated() {
      if index > 0 {
        // Wait for the new line to resize the sheet before synthesizing
        // another keyboard event. Rapid input is covered in PhoneMarkdownEditor.
        let oldHeight = editor.frame.height
        app.typeText("\n")
        let resized = XCTNSPredicateExpectation(
          predicate: NSPredicate { _, _ in editor.frame.height > oldHeight + 4 }, object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 4), .completed, line)
      }
      app.typeText(line)
      if editor.elementType == .webView {
        XCTAssertTrue(editor.staticTexts[line].firstMatch.waitForExistence(timeout: 4), line)
      } else {
        verifyEntryText(lines[...index].joined(separator: "\n"))
      }
    }
    XCTAssertTrue(save.isEnabled)
    let grows = NSPredicate { _, _ in editor.frame.height > empty.height + 18 }
    let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: grows, object: editor)], timeout: 4)
    snapshot("multiline")
    XCTAssertEqual(result, .completed)
    XCTAssertEqual(editor.frame.width, empty.width, accuracy: 4)
    XCTAssertTrue(save.isHittable)
    if editor.elementType == .webView {
      let rendered = editor.staticTexts.allElementsBoundByIndex.map(\.label)
      XCTAssertTrue(lines.allSatisfy(rendered.contains), "Expected all five lines, got \(rendered)")
    } else {
      XCTAssertEqual(field.value as? String, lines.joined(separator: "\n"))
    }
  }

  func testSharedPageDeadline() {
    start("webShare")
    verify("今天更新的分析报告")
    XCTAssertFalse(node("shareDeadlineLabel").exists)
    touch("shareDestination")
    let task = app.buttons.matching(NSPredicate(format: "label == '任务' AND NOT (identifier BEGINSWITH 'phoneTab-')")).firstMatch
    XCTAssertTrue(task.wait(for: \.isHittable, toEqual: true, timeout: 4))
    task.tap()
    verify("shareEditDate")
    let day = node("shareEditDate")
    XCTAssertTrue(day.label.contains("明天"), day.label)
    let preview = XCTAttachment(screenshot: app.screenshot())
    preview.name = "share-web-instruction"
    preview.lifetime = .keepAlways
    add(preview)
    touch("shareClearDate")
    verify("shareTomorrow")
    XCTAssertFalse(day.exists)
    touch("shareToday")
    XCTAssertTrue(day.label.contains("今天"), day.label)
  }

  func testScreenshotShare() {
    start("screenshotShare")
    func snapshot(_ name: String) {
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = name
      image.lifetime = .keepAlways
      add(image)
    }
    let picker = node("shareDestination")
    func choose(_ label: String) {
      picker.tap()
      // Exclude the fixture's similarly named tabs behind the share sheet.
      let item = app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'phoneTab-')", label)).firstMatch
      XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription)
      item.tap()
    }
    verify("shareDestination")
    XCTAssertTrue(picker.label.contains("收藏"), picker.label)
    XCTAssertFalse(node("shareToday").exists)
    let deadline = node("shareDeadlineLabel")
    XCTAssertFalse(deadline.exists)
    snapshot("share-auto")
    touch("shareComment")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    choose("任务")
    verify("shareTomorrow")
    XCTAssertTrue(deadline.isHittable)
    XCTAssertTrue(app.buttons["保存"].firstMatch.isEnabled)
    XCTAssertTrue(node("shareCustomDate").isHittable)
    snapshot("share-task")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    app.typeText(Array(repeating: "Share note", count: 8).joined(separator: "\n"))
    // XCUI uses simulated hardware input for typeText. Wait for the software
    // keyboard and the sheet to return before tapping a date.
    XCTAssertTrue(app.keyboards.keys["delete"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertTrue(node("shareTomorrow").wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(deadline.isHittable)
    XCTAssertTrue(node("shareCustomDate").isHittable)
    XCTAssertLessThanOrEqual(node("shareTomorrow").frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
    snapshot("share-task-keyboard")
    touch("shareTomorrow")
    XCTAssertTrue(node("shareEditDate").label.contains("明天"))
    XCTAssertTrue(deadline.isHittable)
    touch("shareClearDate")
    XCTAssertTrue(deadline.isHittable)
    XCTAssertTrue(node("shareToday").isHittable)
    touch("shareCustomDate")
    verify("shareApplyDate")
    let time = app.switches["时间"].firstMatch
    // UIKit includes the entire form row in the switch's accessibility frame.
    time.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.5)).tap()
    XCTAssertEqual(time.value as? String, "1")
    snapshot("share-calendar")
    verify("截止时间")
    touch("shareApplyDate")
    verify("shareEditDate")
    choose("收藏")
    XCTAssertFalse(node("shareEditDate").exists)
    XCTAssertFalse(deadline.exists)
    XCTAssertTrue(picker.label.contains("收藏"))
    snapshot("share-bookmark")
    choose("任务")
    verify("shareEditDate")
    XCTAssertTrue(deadline.isHittable)
    choose("笔记")
    XCTAssertFalse(deadline.exists)
  }

  func testBookmarkToTask() {
    start("bookmarkDetail")
    menuAction("phoneRecordOptions", "更改类型与链接", via: .button("phoneDetailMore"))
    menuAction("任务", "任务", via: .button("phoneRecordType"))
    touch("phoneConversionDate")
    touch("明天")
    XCTAssertEqual(node("phoneConversionDate").value as? String, "明天")
    touch("phoneRecordOptionsSave")
    verify("phoneEditTaskDate")
  }

  func testMemoToTask() {
    start("memo")
    menuAction("转为任务", "转为任务", via: .button("phoneMemoClassify"))
    verify("phoneConvertUndated")
    touch("取消")
    verify("phoneMemoClassify")
    menuAction("转为任务", "转为任务", via: .button("phoneMemoClassify"))
    touch("今天")
    touch("phoneMemoUndo")
    verify("phoneMemoInput")
  }

  func testEntryDate() {
    start("tasks")
    touch("phoneNewRecord")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    app.typeText("tomorrow 15:00 Call client")
    let date = node("phoneEntryDate")
    // The date button is present even before date recognition finishes.
    let recognized = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "15:00"), object: date)
    XCTAssertEqual(XCTWaiter.wait(for: [recognized], timeout: 5), .completed, app.debugDescription)
    touch("phoneSaveNewRecord")
    let row = verifyRow("Call client")
    XCTAssertFalse(row.label.lowercased().contains("tomorrow"))
  }
  func testEntryTable() {
    start("notes")
    touch("phoneNewRecord")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    touch("phoneNewRecordFormat")
    touch("插入表格")
    let save = node("phoneSaveNewRecord")
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    let web = app.webViews["phoneNewRecordText"].firstMatch
    XCTAssertTrue(web.waitForExistence(timeout: 5), "Inserting a table must switch to rich editing")
    web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(forDuration: 0.7)
    touch("删除表格")
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 4), app.debugDescription)
    app.typeText("After table")
    touch("phoneSaveNewRecord")
    verifyRow("After table")
  }
  func tapOutsideEntry() {
    let save = node("phoneSaveNewRecord")
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    XCTAssertFalse(node("phoneEntryMore").exists)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.17)).tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 4), app.debugDescription)
    XCTAssertEqual(app.alerts.count, 0)
  }

  func expandEntry(_ editor: XCUIElement) {
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    let height = app.frame.height
    XCTAssertGreaterThan(editor.frame.minY, height * 0.28)
    let origin = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.62))
    origin.press(forDuration: 0.06, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -height * 0.32)))
    let expanded = NSPredicate { _, _ in editor.frame.minY < height * 0.22 }
    let wait = XCTNSPredicateExpectation(predicate: expanded, object: editor)
    XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 4), .completed, app.debugDescription)
    XCTAssertTrue(node("phoneSaveNewRecord").isHittable)
  }

  func testEntryDraft() {
    start("notes")
    _ = openEntryFromCenter()
    let editor = entryEditor
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    let content = "tomorrow 15:00 Fieldnotes"
    app.typeText(content)
    verifyEntryText(content)
    XCTAssertFalse(node("phoneEntryDate").exists)
    tapOutsideEntry()
    XCTAssertFalse(app.debugDescription.contains("Fieldnotes"))
    _ = openEntryFromCenter()
    let save = node("phoneSaveNewRecord")
    XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    verifyEntryText(content)
    expandEntry(editor)
    verifyEntryText(content)
    touch("phoneSaveNewRecord")
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'tomorrow 15:00 Fieldnotes'")).firstMatch.waitForExistence(timeout: 6), app.debugDescription)
  }

  func testAttachmentDraft() {
    start("entryAttachment")
    verify("phoneRemoveAttachment-0")
    tapOutsideEntry()
    touch("phoneNewRecord")
    let file = node("phoneRemoveAttachment-0")
    XCTAssertTrue(file.waitForExistence(timeout: 6))
    XCTAssertTrue(file.label.contains("entry-test.txt"))
    file.tap()
    XCTAssertTrue(node("phoneSaveNewRecord").wait(for: \.isEnabled, toEqual: false, timeout: 4))
    tapOutsideEntry()
    touch("phoneNewRecord")
    verify("phoneSaveNewRecord")
    XCTAssertFalse(file.exists)
  }

  func testEmptyTaskGesture() {
    start("tasks")
    touch("phoneNewRecord")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    tapOutsideEntry()
    touch("phoneNewRecord")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    expandEntry(entryEditor)
    verify("phoneEntryDate")
    XCTAssertFalse(node("phoneSaveNewRecord").isEnabled)
  }

  func testEntryHandle() {
    start("notes")
    _ = openEntryFromCenter()
    let editor = entryEditor
    let keyboard = app.keyboards.firstMatch
    let handle = node("phoneEntryHandle")
    XCTAssertTrue(editor.waitForExistence(timeout: 10))
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    XCTAssertEqual(handle.value as? String, "紧凑")
    app.typeText("731")
    verifyEntryText("731")
    let height = app.frame.height
    XCTAssertGreaterThan(editor.frame.minY, height * 0.28)
    for (step, expanded) in [true, false, true, false].enumerated() {
      if step == 3 {
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.08, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 95)))
      } else {
        handle.tap()
      }
      let moved = NSPredicate { _, _ in
        guard editor.exists else { return false }
        return expanded ? editor.frame.minY < height * 0.22 : editor.frame.minY > height * 0.28
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: editor)],
                                    timeout: 5), .completed)
      XCTAssertEqual(handle.value as? String, expanded ? "全屏" : "紧凑")
      XCTAssertTrue(keyboard.exists)
      verifyEntryText("731")
      XCTAssertTrue(node("phoneSaveNewRecord").isHittable)
    }
    app.typeText("2")
    verifyEntryText("7312")
    // As in the share sheet, simulated hardware input can move the toolbar
    // until the software keyboard returns. Verify the actual tap target.
    XCTAssertTrue(keyboard.keys["delete"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
    let save = node("phoneSaveNewRecord")
    XCTAssertTrue(save.isHittable)
    XCTAssertLessThanOrEqual(save.frame.maxY, keyboard.frame.minY + 1)
    save.tap()
    verifyRow("7312")
  }

  func testCaptureTask() {
    start("tasks")
    touch("phoneNewRecord")
    typeInEntry("Plan sprint 57")
    touch("phoneSaveNewRecord")
    verifyRow("Plan sprint 57")
    touch("phoneSearch")
    node("phoneSearchInput").typeText("sprint")
    verifyRow("Plan sprint 57")
    touch("phoneSearch")
    verify("phoneBrowseCategories")
  }
  func testCollection() {
    start("collection")
    touch("phoneNewRecord")
    verify("phoneEntryPaste")
    typeInEntry("Reference 52")
    XCTAssertTrue(node("phoneSaveNewRecord").wait(for: \.isEnabled, toEqual: true, timeout: 5))
    touch("phoneSaveNewRecord")
    verifyRow("Reference 52")
  }
  func testEmptyAction() {
    start("emptyNote")
    touch("phoneEmptyAction")
    verify("phoneSaveNewRecord")
    XCTAssertFalse(node("phoneEntryDate").exists)
    typeInEntry("A new beginning")
    touch("phoneSaveNewRecord")
    verifyRow("A new beginning")
    XCTAssertFalse(node("phoneEmptyAction").exists)
  }

  func testFoldAndExpand() {
    start("today")
    let count = app.buttons.matching(NSPredicate(format: "label == '标为完成'"))
    XCTAssertEqual(count.count, 3)
    touch("phoneGroup-overdue")
    XCTAssertEqual(count.count, 0)
    touch("phoneGroup-overdue")
    XCTAssertEqual(count.count, 3)
  }

  func testCompletionUndoStack() {
    start("today")
    // Match the checkbox visually aligned with this task. Accessibility order
    // can differ from the visible order while a repeating task advances.
    func check(_ row: XCUIElement, line: UInt = #line) {
      let origin = row.frame.minY
      let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "标为完成"))
      guard let mark = buttons.allElementsBoundByIndex.first(where: { abs($0.frame.minY - origin) < 3 }) else {
        XCTFail("Missing checkbox at \(origin)\n" + app.debugDescription, line: line)
        return
      }
      XCTAssertGreaterThanOrEqual(mark.frame.width, 44, line: line)
      XCTAssertGreaterThanOrEqual(mark.frame.height, 44, line: line)
      mark.tap()
      XCTAssertTrue(row.waitForNonExistence(timeout: 3), app.debugDescription, line: line)
    }
    let first = verifyRow("整理周末徒步")
    let second = verifyRow("给阳台的迷迭香浇水")
    check(first)
    let undo = app.buttons["phoneUndoTaskCompletion"].firstMatch
    XCTAssertTrue(undo.isHittable)
    XCTAssertTrue(node("completedTaskTitle").label.contains("整理周末徒步"))
    XCTAssertLessThan(undo.frame.maxY, node("phoneTab-task").frame.minY)
    XCTAssertLessThan(undo.frame.maxX, node("phoneNewRecord").frame.minX)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "completion-toast"
    shot.lifetime = .keepAlways
    add(shot)
    check(second)
    XCTAssertTrue(node("completedTaskTitle").label.contains("迷迭香"))
    undo.tap()
    verifyRow("给阳台的迷迭香浇水")
    XCTAssertTrue(node("completedTaskTitle").label.contains("整理周末徒步"))
    undo.tap()
    verifyRow("整理周末徒步")
    XCTAssertTrue(undo.waitForNonExistence(timeout: 3))
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == '标为完成'")).count, 3)
  }

  func testCompletionHistory() {
    start("completionHistory")
    chooseFilters("phoneTime-task.completed")
    for id in ["completedToday", "completedYesterday", "completedWeek", "completedEarlier"] {
      verify("phoneGroup-" + id)
    }
    let row = verifyRow("今天刚刚完成")
    XCTAssertLessThan(row.frame.midY, verifyRow("给自行车打气").frame.midY)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "completed-groups"
    shot.lifetime = .keepAlways
    add(shot)
    touch("标为未完成")
    XCTAssertTrue(row.waitForNonExistence(timeout: 4))
    verifyRow("给自行车打气")
  }

  func testTaskComplete() {
    start("today")
    let first = verifyRow("整理周末徒步")
    touch("标为完成")
    XCTAssertTrue(first.waitForNonExistence(timeout: 3))
    menuAction("phoneUndoFeedback", "撤销", via: .title("今天"), afterExpiry: true)
    verifyRow("整理周末徒步")
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == '标为完成'")).count, 3)
    touch("phonePostponeOverdue")
    touch("移到明天")
    verify("今天没有待办")
    menuAction("phoneUndoFeedback", "撤销", via: .title("今天"))
    verify("phonePostponeOverdue")
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == '标为完成'")).count, 3)
    touch("phoneListTaskDate")
    touch("明天")
    menuAction("phoneViewSavedRecord", "查看", via: .title("今天"))
    verify("phoneGroup-tomorrow")
    verifyRow("整理周末徒步")
  }
  private func filingCount(_ text: String) {
    let button = app.buttons["filingConfirm"]
    XCTAssertTrue(button.waitForExistence(timeout: 6))
    let changed = expectation(for: NSPredicate(format: "label == %@", text), evaluatedWith: button)
    wait(for: [changed], timeout: 4)
  }
  private func moveFilingRow(_ title: String, to target: String) {
    let row = app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
    let destination = node(target)
    XCTAssertTrue(row.waitForExistence(timeout: 5) && destination.waitForExistence(timeout: 5), app.debugDescription)
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .press(forDuration: 0.8, thenDragTo: destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
             withVelocity: .slow, thenHoldForDuration: 0.35)
    Thread.sleep(forTimeInterval: 0.55)
  }
  func testFiling() {
    start("filing")
    filingCount("确认分类（9）")
    moveFilingRow("加快录入", to: "filingFolder-outdoor")
    filingCount("确认分类（9）")
    let moved = app.buttons.matching(NSPredicate(format: "label == '加快录入'")).firstMatch
    XCTAssertGreaterThan(moved.frame.midX, app.frame.midX)
    moveFilingRow("加快录入", to: "filingTray")
    filingCount("确认分类（8）")
    moveFilingRow("加快录入", to: "filingFolder-design")
    filingCount("确认分类（9）")
    touch("filingConfirm")
    verify("已处理 9 条")
    touch("一键撤销")
    verify("返回列表")
    touch("返回列表")
  }
  func testFilingDeletion() {
    start("filing")
    filingCount("确认分类（9）")
    let original = app.buttons.matching(NSPredicate(format: "label == '加快录入'")).firstMatch
    original.tap()
    verify("filingMarkTrash")
    settingsShot("Mark one item")
    touch("filingMarkTrash")
    filingCount("确认处理（9）")
    XCTAssertFalse(original.exists)
    settingsShot("Pending deletion")
    app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'filingRestore-'")).firstMatch.tap()
    filingCount("确认分类（9）")
    XCTAssertTrue(original.exists)
    original.tap()
    touch("filingMarkTrash")
    touch("filingConfirm")
    XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS '移至最近删除 1 条'")).firstMatch.waitForExistence(timeout: 3))
    app.alerts.buttons["取消"].tap()
    filingCount("确认处理（9）")
    touch("filingConfirm")
    touch("执行 9 项")
    verify("已处理 9 条")
    touch("一键撤销")
    verify("返回列表")
  }
  func testFilingWithConversion() {
    start("filing")
    filingCount("确认分类（9）")
    app.buttons.matching(NSPredicate(format: "label == '明天联系产品经理'")).firstMatch.tap()
    touch("转为任务")
    filingCount("确认处理（10）")
    touch("filingConfirm")
    app.alerts.buttons["取消"].tap()
    filingCount("确认处理（10）")
    touch("filingConfirm")
    touch("执行 10 项")
    verify("已处理 10 条")
    touch("一键撤销")
    verify("返回列表")
    touch("返回列表")
  }
  func testFilingNewFolder() {
    start("filing")
    filingCount("确认分类（9）")
    moveFilingRow("花市随想", to: "新建分类")
    let field = app.alerts.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("Garden")
    app.alerts.buttons["添加"].tap()
    filingCount("确认分类（10）")
    touch("filingConfirm")
    verify("已处理 10 条")
    touch("一键撤销")
    verify("返回列表")
  }
  func testVoiceTaskGestures() {
    start("tasks")
    let button = node("phoneNewRecord")
    XCTAssertTrue(button.waitForExistence(timeout: 8))
    let plus = button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    plus.press(forDuration: 1.7, thenDragTo: plus.withOffset(CGVector(dx: -115, dy: 0)))
    XCTAssertFalse(node("phoneSaveNewRecord").exists)
    XCTAssertFalse(node("undoQuickVoice").exists)
    XCTAssertFalse(row(containing: "给客户打电话").exists)
    plus.press(forDuration: 1.7, thenDragTo: plus.withOffset(CGVector(dx: -12, dy: -115)))
    verifyEntryText("明天下午 3:00给客户打电话，确认合作方案。")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
    tapOutsideEntry()
    touch("phoneNewRecord")
    verifyEntryText("明天下午 3:00给客户打电话，确认合作方案。")
    touch("phoneSaveNewRecord")
    verifyRow("给客户打电话")
  }

  func testVoicePreview() {
    start("voicePreview")
    verify("quickVoiceTranscript")
    verify("松开保存")
    verify("左滑取消")
    verify("上滑编辑")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "voice-preview"
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testVoiceRoutes() {
    start("notes")
    let plus = node("phoneNewRecord")
    XCTAssertTrue(plus.waitForExistence(timeout: 6))
    plus.press(forDuration: 1.6)
    verify("undoQuickVoice")
    touch("phoneTab-task")
    verifyRow("给客户打电话")
    touch("phoneTab-collection")
    plus.press(forDuration: 1.6)
    verifyRow("明天要读的行业报告")
  }

  func testVoiceTaskReview() {
    start("voiceReview")
    let button = node("phoneNewRecord")
    XCTAssertTrue(button.waitForExistence(timeout: 8))
    button.press(forDuration: 2.4)
    verify("拆成 3 项")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "voice-tasks"
    shot.lifetime = .keepAlways
    add(shot)
    touch("voiceTaskInclude")
    XCTAssertEqual(node("voiceTaskSave").label, "保存 2 项")
    touch("voiceTaskInclude")
    XCTAssertEqual(node("voiceTaskSave").label, "保存 3 项")
    touch("合为一项")
    XCTAssertEqual(node("voiceTaskSave").label, "保存")
    touch("拆成 3 项")
    touch("voiceTaskAI")
    verify("voiceRawText")
    touch("voiceTaskAI")
    verify("voiceTaskMore")
    touch("voiceTaskMore")
    touch("移除这项")
    verify("拆成 2 项")
    touch("关闭并保留草稿")
    XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 6))
    button.press(forDuration: 2.4)
    verify("拆成 2 项")
    touch("voiceTaskPriority")
    touch("中优先级")
    touch("voiceTaskSave")
    verifyRow("给小李打电话")
    verifyRow("取快递")
    XCTAssertFalse(row(containing: "回复客户邮件").exists)
  }

  func testVoice() {
    start("tasks")
    let button = node("phoneNewRecord")
    button.press(forDuration: 0.14)
    verify("phoneSaveNewRecord")
    XCTAssertFalse(node("undoQuickVoice").exists)
    XCTAssertFalse(row(containing: "给客户打电话").exists)
    tapOutsideEntry()
    XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 6))
    button.press(forDuration: 0.39)
    verify("undoQuickVoice")
    XCTAssertFalse(node("fixtureVoiceMode").exists)
    let created = verifyRow("给客户打电话")
    touch("undoQuickVoice")
    XCTAssertTrue(created.waitForNonExistence(timeout: 4))
    touch("phoneNewRecord")
    verify("phoneSaveNewRecord")
  }
  func openTitleMenu(_ name: String) {
    XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 4))
    touch("phoneFilterTitle")
  }

  func testDiary() {
    start("journal")
    verify("phoneDiarySearch")
    touch("diaryDate")
    touch("phoneDiaryToggle")
    touch("diaryCalendarBack")
    touch("phoneDiaryToggle")
    verify("回到今天")
    touch("回到今天")
    touch("日记分类")
    touch("工作")
    verify("清除筛选")
    XCTAssertFalse(node("phoneContextInsight").exists)
    touch("补记日记")
    verify("phoneSaveNewRecord")
    tapOutsideEntry()
  }
  func testMoveTrash() {
    start("notes")
    let note = verifyRow("设计走查")
    note.swipeLeft()
    touch("删除")
    XCTAssertTrue(note.waitForNonExistence(timeout: 3))
    menuAction("phoneUndoFeedback", "撤销", via: .title("全部笔记"))
    verifyRow("设计走查")
  }

  func testTrashPermanent() {
    start("notes")
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '设计走查'")).firstMatch
    row.swipeLeft()
    touch("删除")
    touch("phoneBrowseCategories")
    touch("phoneProfile")
    touch("phoneTrash")
    verify("恢复")
    Thread.sleep(forTimeInterval: 0.8)
    do {
      let pos = app.buttons["恢复"].firstMatch.frame.midY
      let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
      origin.withOffset(CGVector(dx: 245, dy: pos)).press(
        forDuration: 0.04, thenDragTo: origin.withOffset(CGVector(dx: 48, dy: pos)))
    }
    touch("彻底删除")
    app.alerts.buttons["取消"].tap()
    verify("恢复")
    Thread.sleep(forTimeInterval: 0.8)
    do {
      let pos = app.buttons["恢复"].firstMatch.frame.midY
      let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
      origin.withOffset(CGVector(dx: 245, dy: pos)).press(
        forDuration: 0.04, thenDragTo: origin.withOffset(CGVector(dx: 48, dy: pos)))
    }
    touch("彻底删除")
    app.alerts.buttons["彻底删除"].tap()
    verify("最近没有删除的记录")
  }
  func testLunarBirthday() {
    start("today")
    touch("phoneListTaskDate")
    touch("phoneLunarBirthday")
    let wheels = app.pickerWheels
    XCTAssertTrue(wheels.element(boundBy: 1).waitForExistence(timeout: 5))
    wheels.element(boundBy: 0).adjust(toPickerWheelValue: "冬月")
    wheels.element(boundBy: 1).adjust(toPickerWheelValue: "初二")
    touch("phoneLunarApply")
    let repeatRow = node("phoneDueRepeat")
    XCTAssertTrue(repeatRow.waitForExistence(timeout: 5))
    XCTAssertTrue(repeatRow.label.contains("冬月初二") || node("农历每年（冬月初二）").exists, app.debugDescription)
    touch("确定")
    XCTAssertTrue(repeatRow.waitForNonExistence(timeout: 4))
  }

  func testTime() {
    start("today")
    touch("phoneListTaskDate")
    let toggle = app.switches["phoneDueTime"]
    XCTAssertTrue(toggle.exists)
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.50)).tap()
    touch("phoneDueRepeat")
    touch("每天")
    touch("确定")
    XCTAssertTrue(toggle.waitForNonExistence(timeout: 4))
    touch("phoneListTaskDate")
    verify("每天")
    touch("清除日期和重复")
    verify("清除日期会同时取消重复。")
    app.sheets.buttons["清除日期和重复"].firstMatch.tap()
    XCTAssertTrue(toggle.waitForNonExistence(timeout: 4))
    XCTAssertTrue(row(containing: "整理周末徒步").waitForNonExistence(timeout: 4))
    XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == '标为完成'")).count, 2)
  }
  func testScope() {
    start("notes")
    touch("phoneSearch")
    verify("phoneSearchScope")
    node("phoneSearchInput").typeText("abc")
    touch("phoneSearchScope")
    for type in ["all", "idea", "task", "collection", "journal"] {
      verify("phoneSearchType-" + type)
    }
    touch("phoneSearchType-task")
    XCTAssertTrue(node("phoneSearchType").wait(for: \.label, toEqual: "任务", timeout: 3))
    touch("phoneClearSearchType")
    XCTAssertFalse(node("phoneSearchType").exists)
    XCTAssertEqual(node("phoneSearchInput").value as? String, "abc")
    verify("全部记录")
    verify("phoneSearchInput")
    touch("phoneSearch")
    verify("全部笔记")
    chooseFilters("phoneTime-idea.yesterday")
    XCTAssertTrue(app.debugDescription.contains("花市随想"))
    XCTAssertFalse(app.debugDescription.contains("设计走查"))
  }
  func testReorder() {
    start("drawer")
    let all = node("phoneCategory-task.all")
    let today = node("phoneCategory-task.today")
    verify("phoneCategory-task.today")
    let old = all.frame.minY
    let at = today.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.5))
    let to = all.coordinate(withNormalizedOffset: CGVector(dx: 0.07, dy: 0.13))
    at.press(forDuration: 0.24, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
    XCTAssertLessThan(today.frame.minY, all.frame.minY)
    XCTAssertEqual(today.frame.minY, old, accuracy: 4)
  }

  func testEditorActionMenus() {
    func checkMenu(_ name: String, _ labels: [String]) {
      for label in labels { verify(label) }
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    start("detail")
    touch("phoneRecordFormat")
    checkMenu("Format", ["标题", "小标题", "正文", "粗体", "斜体", "列表", "Markdown 源码"])
    touch("列表")
    checkMenu("Lists", ["项目符号", "编号列表", "勾选清单", "增加缩进", "减少缩进"])
    app.terminate()
    start("memo")
    touch("phoneAddAttachment")
    checkMenu("Attachments", ["照片或视频", "从文件选择"])
    app.terminate()
    start("bookmarkDetail")
    touch("phoneDetailMore")
    checkMenu("More", ["phoneRecordOptions", "移入最近删除"])
    touch("phoneRecordOptions")
    verify("phoneRecordType")
  }

  func testUnifiedEditorBar() {
    var positions: [CGFloat] = []
    for scene in ["detail", "memo", "bookmarkDetail"] {
      start(scene)
      let prefix = scene == "memo" ? "phoneMemo" : "phoneRecord"
      let ids = [prefix + "Format", prefix + "List", prefix + "Table", "phoneAddAttachment", "phoneEditorTopic"]
      verify(scene == "detail" ? "phoneEditTaskDate" : "phoneEditorTimestamp")
      for id in ids { verify(id) }
      let centers = ids.map { node($0).frame.midX }
      XCTAssertEqual(centers.sorted(), centers)
      if positions.isEmpty { positions = centers }
      for index in 0..<4 {
        XCTAssertEqual(positions[index], centers[index], accuracy: 2, scene)
        XCTAssertGreaterThanOrEqual(node(ids[index]).frame.height, 43)
      }
      touch(prefix + "Table")
      XCTAssertTrue(app.webViews.firstMatch.descendants(matching: .any)
                    .matching(NSPredicate(format: "label CONTAINS '列 1'")).firstMatch.waitForExistence(timeout: 5), scene)
      XCTAssertTrue(node("phoneEditorTopic").isHittable)
      app.terminate()
    }
  }

  func testTaskEditorTarget() throws {
    try checkEditorTarget("detail", title: "整理周末徒步的路线和集合地点，确认两条路线分别需要多长时间",
                          body: "先看天气预报，再把路线和集合时间发到群里，提醒大家带好雨具。")
  }

  func testBookmarkEditorTarget() throws {
    try checkEditorTarget("bookmarkDetail", title: "城市建筑手绘地图", body: "周末沿着河边慢慢走")
  }

  func testKeyboardHandoff() {
    // XCUI typeText temporarily switches the input method on a Chinese
    // keyboard. Isolate the actual touches from synthetic keyboard changes.
    app.launchEnvironment["CHECK_KEYBOARD_HANDOFF"] = "1"
    start("detail")
    let web = app.webViews.firstMatch
    XCTAssertTrue(web.waitForExistence(timeout: 8))
    touch("phoneEditTitle")
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    XCTAssertFalse(node("fixtureKeyboardDismissed").exists, "opening title")
    tapBodySpace(below: web, above: keyboard)
    verify("phoneDescriptionInput")
    verify("phoneRecordFormat")
    XCTAssertTrue(keyboard.exists)
    XCTAssertFalse(node("fixtureKeyboardDismissed").exists, "title to body")
    touch("phoneEditTitle")
    verify("phoneTitleInput")
    XCTAssertTrue(keyboard.exists)
    XCTAssertFalse(node("fixtureKeyboardDismissed").exists, "body to title")
    touch("隐藏键盘")
    XCTAssertTrue(node("fixtureKeyboardDismissed").waitForExistence(timeout: 5))
  }

  private func checkEditorTarget(_ scene: String, title: String, body: String) throws {
    start(scene)
    let heading = node("phoneEditTitle")
    let web = app.webViews.firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 8))
    XCTAssertTrue(web.staticTexts[body].waitForExistence(timeout: 8))
    // Tap about two glyphs into the first line. Calling field.tap() or
    // field.typeText() afterwards could move the insertion point again.
    heading.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.28)).tap()
    let field = node("phoneTitleInput")
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    let tools = ["phoneRecordFormat", "phoneRecordList", "phoneRecordTable"]
    for tool in tools { XCTAssertFalse(node(tool).exists, tool) }
    let date = node("phoneTitleSchedule")
    if scene == "detail" {
      XCTAssertTrue(date.isHittable)
    } else {
      XCTAssertFalse(date.exists)
    }
    XCTAssertTrue(node("phoneAddAttachment").isHittable)
    XCTAssertTrue(node("phoneEditorTopic").isHittable)
    app.typeText("9")
    let changed = try XCTUnwrap(field.value as? String)
    XCTAssertEqual(changed.replacingOccurrences(of: "9", with: ""), title)
    XCTAssertEqual(changed.count, title.count + 1)
    let index = try XCTUnwrap(changed.firstIndex(of: "9"))
    XCTAssertTrue((1...3).contains(changed.distance(from: changed.startIndex, to: index)), changed)

    tapBodySpace(below: web, above: keyboard)
    XCTAssertTrue(node("phoneDescriptionInput").waitForExistence(timeout: 5))
    for tool in tools { XCTAssertTrue(node(tool).wait(for: \.isHittable, toEqual: true, timeout: 5), tool) }
    XCTAssertFalse(date.exists)
    XCTAssertTrue(keyboard.exists)
    app.typeText("8")
    XCTAssertTrue(web.staticTexts[body + "8"].waitForExistence(timeout: 5))
    touch("phoneSaveAndReturn")
    XCTAssertTrue(verifyRow(changed).label.contains(body + "8"))
  }

  private func tapBodySpace(below web: XCUIElement, above keyboard: XCUIElement) {
    let attachment = node("phoneAddAttachment")
    // Keyboard existence can precede its final frame, particularly on a
    // cold launch. Tap only once the toolbar is actually above it.
    let settled = NSPredicate { _, _ in
      keyboard.frame.height > 100 && attachment.frame.maxY <= keyboard.frame.minY + 2
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: keyboard)],
                                  timeout: 5), .completed)
    // The web surface includes whitespace below the fixture's 1–2 text lines.
    let bodyBottom = web.frame.minY + 88
    let toolbarTop = attachment.frame.minY
    XCTAssertGreaterThan(toolbarTop - bodyBottom, 44)
    let blank = CGPoint(x: app.frame.midX, y: (bodyBottom + toolbarTop) / 2)
    XCTAssertFalse(keyboard.frame.contains(blank))
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: blank.x - app.frame.minX, dy: blank.y - app.frame.minY)).tap()
  }

  func testDetailTopic() {
    start("detail")
    touch("phoneEditorTopic")
    touch("phoneMove-work")
    XCTAssertTrue(node("phoneEditorTopic").wait(for: \.isHittable, toEqual: true, timeout: 4))
    XCTAssertTrue(String(describing: node("phoneEditorTopic").value).contains("工作"))
    touch("phoneEditTaskDate")
    verify("phoneDueTime")
  }

  func testTopic() {
    start("notes")
    app.buttons.matching(NSPredicate(format: "label CONTAINS '花市随想'")).firstMatch.tap()
    touch("phoneEditorTopic")
    touch("phoneMove-design")
    touch("phoneMemoBrowse")
    let moved = verifyRow("花市随想")
    XCTAssertTrue(moved.label.contains("产品与设计"))
  }
  func testNoteThenNext() {
    start("notes")
    touch("phoneNewRecord")
    typeInEntry("Alpha orchid")
    XCTAssertTrue(node("phoneSaveNewRecord").wait(for: \.isEnabled, toEqual: true, timeout: 4))
    touch("phoneSaveNewRecord")
    menuAction("phoneAddAnother", "继续添加", via: .title("全部笔记"))
    verify("phoneSaveNewRecord")
    typeInEntry("Beta violet")
    XCTAssertTrue(node("phoneSaveNewRecord").wait(for: \.isEnabled, toEqual: true, timeout: 4))
    touch("phoneSaveNewRecord")
    verifyRow("Alpha orchid")
    verifyRow("Beta violet")
  }
  func testConcurrentTitle() {
    start("overlap")
    touch("phoneEditTitle")
    let field = node("phoneTitleInput")
    field.tap()
    field.typeText("Mobile")
    touch("phoneSaveAndReturn")
    verify("保留两份")
    touch("继续编辑")
    XCTAssertTrue(String(describing: field.value).contains("Mobile"))
    touch("phoneSaveAndReturn")
    touch("保留两份")
    verifyRow("Desktop revision")
    touch("phoneTab-idea")
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '编辑副本'")).firstMatch.waitForExistence(timeout: 5))
  }

  func testConcurrentBodyAndTitle() {
    start("parallel")
    touch("phoneEditTitle")
    let field = node("phoneTitleInput")
    field.tap()
    field.typeText("Mobile")
    touch("phoneSaveAndReturn")
    XCTAssertTrue(verifyRow("Mobile").label.contains("Desktop body"))
  }

  func testEditTitle() {
    start("detail")
    touch("phoneEditTitle")
    let input = node("phoneTitleInput")
    input.tap()
    input.typeText("EDIT")
    touch("phoneSaveAndReturn")
    verifyRow("EDIT")
  }

  func testDiarySources() {
    start("journalDetail")
    verify("日记分类")
    settingsShot("DiaryTimeline")
    touch("日记分类")
    touch("工作")
    // Wait for the moving navigation button to return from the drawer.
    XCTAssertTrue(node("diarySource-all").waitForNonExistence(timeout: 4))
    verify("清除筛选")
    touch("日记分类")
    touch("diaryExpand-聊天")
    verify("diarySource-微信")
    let feishu = node("diarySource-飞书")
    XCTAssertTrue(feishu.wait(for: \.isHittable, toEqual: true, timeout: 3))
    XCTAssertLessThan(feishu.frame.maxY, node("phoneDrawerTab-journal").frame.minY)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "DiarySources"
    shot.lifetime = .keepAlways
    add(shot)
    touch("diarySource-飞书")
    XCTAssertTrue(node("diarySource-all").waitForNonExistence(timeout: 4))
    verify("工作 · 飞书")
    XCTAssertFalse(node("phoneContextInsight").exists)
    touch("日记分类")
    touch("diarySource-主动记录")
    XCTAssertTrue(node("diarySource-all").waitForNonExistence(timeout: 4))
    verify("工作 · 主动记录")
    touch("日记分类")
    touch("diarySource-all")
    XCTAssertTrue(node("diarySource-all").waitForNonExistence(timeout: 4))
    verify("工作")
    verify("清除筛选")
  }

  func testDiaryTask() {
    start("journalDetail")
    let expectedDay = (node("diaryDate").value as? String) ?? ""
    verify("phoneTab-journal")
    XCTAssertFalse(node("diaryLens").exists)
    XCTAssertFalse(node("phoneDiaryTask").exists)
    XCTAssertFalse(node("建议设为任务").exists)
    touch("日记分类")
    touch("diarySource-聊天")
    let first = node("phoneDiaryTask")
    XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(node("diaryWeek-" + expectedDay).isSelected)
    XCTAssertTrue(app.debugDescription.contains("和团队敲定了下周的发布计划"))
    touch("phoneDiaryTask")
    verify("phoneSaveNewRecord")
    Thread.sleep(forTimeInterval: 1.0)
    touch("phoneSaveNewRecord")
    menuAction("phoneViewSavedRecord", "查看", via: .button("phoneJournalTaskMenu"))
    verify("phoneEditTitle")
    XCTAssertFalse(node("phoneTab-task").exists)
    XCTAssertTrue(node("phoneEditTitle").label.contains("敲定了下周"))
    let link = app.links.matching(NSPredicate(format: "label CONTAINS '日记'")).firstMatch
    Thread.sleep(forTimeInterval: 1.5)
    XCTAssertTrue(link.waitForExistence(timeout: 15), app.debugDescription)
    link.tap()
    XCTAssertTrue(node("phoneDiarySearch").waitForExistence(timeout: 15), app.debugDescription)
  }
  func testDayCapsule() {
    start("journalLive")
    touch("dayCapsule")
    verify("dayPanelRead")
    touch("dayPanelPause")
    XCTAssertTrue(node("dayPanelPause").label.contains("继续"))
    touch("dayPanelPause")
    touch("dayPanelMark")
    XCTAssertTrue(node("dayPanelMark").label.contains("保存"))
    XCTAssertFalse(node("dayPanelStop").exists)
    touch("dayPanelMark")
    touch("dayPanelStop")
    touch("取消")
    touch("dayPanelRead")
    verify("dayLiveDone")
    touch("dayLiveDone")
    touch("dayCapsule")
    touch("dayPanelClose")
    verify("diaryLiveCard")
    touch("dayCapsule")
    touch("dayPanelStop")
    touch("结束录音")
    XCTAssertTrue(node("dayCapsule").waitForNonExistence(timeout: 4))
  }

  func testRecordingOffline() {
    start("liveOffline")
    touch("dayCapsule")
    verify("dayPanelWatchOnly")
    XCTAssertFalse(node("dayPanelPause").exists)
    touch("dayPanelRead")
    verify("dayLiveWatchOnly")
    XCTAssertFalse(node("dayLiveStop").exists)
    touch("dayLiveService")
    touch("高精度 · DeepSeek 整段转写")
    verify("开启高精度转写？")
    touch("取消")
    XCTAssertTrue(node("dayLiveService").label.contains("本机"))
    touch("dayLiveService")
    touch("高精度 · DeepSeek 整段转写")
    touch("同意并开启")
    XCTAssertTrue(node("dayLiveService").label.contains("高精度"))
    touch("dayLiveService")
    touch("标准 · 本机转写")
    XCTAssertTrue(node("dayLiveService").label.contains("本机"))
    touch("dayLiveDone")
  }

  func testRecordingToolbar() {
    start("liveToolbar")
    touch("dayCapsule")
    verify("dayPanelPause")
    app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.82)).tap()
    XCTAssertTrue(node("dayPanelPause").waitForNonExistence(timeout: 4))
    touch("dayCapsule")
    node("dayPanelRead").swipeUp()
    XCTAssertTrue(node("dayPanelPause").waitForNonExistence(timeout: 4))
    verify("phoneBrowseCategories")
    verify("phoneSearch")
  }

  func testDiaryLive() {
    start("journalLive")
    touch("diaryLiveCard")
    verify("dayLivePause")
    XCTAssertTrue(app.textViews.matching(NSPredicate(format: "value CONTAINS '第10段'")).firstMatch.waitForExistence(timeout: 4))
    node("dayLiveTranscript").swipeDown()
    touch("dayLiveFollow")
    touch("dayLiveMark")
    XCTAssertTrue(node("dayLiveMark").label.contains("保存"))
    XCTAssertFalse(node("dayLiveStop").exists)
    touch("dayLiveMark")
    touch("dayLivePause")
    XCTAssertTrue(app.buttons["继续"].exists || node("dayLivePause").label.contains("继续"))
    touch("dayLivePause")
    XCTAssertTrue(node("dayLivePause").label.contains("暂停"))
    touch("dayLiveStop")
    verify("结束录音")
    touch("取消")
    touch("dayLiveDone")
    touch("diaryLiveCard")
    touch("dayLiveStop")
    touch("结束录音")
    XCTAssertFalse(node("dayLivePause").exists)
    touch("dayLiveDone")
    XCTAssertFalse(node("diaryLiveCard").exists)
  }

  func testDiaryNow() throws {
    let clock = Calendar(identifier: .gregorian)
    let local = clock.dateComponents(in: TimeZone(identifier: "Asia/Shanghai")!, from: Date())
    try XCTSkipIf(local.hour == 23 && (local.minute ?? 0) >= 58, "临近午夜，没有第二个可用的分钟")
    start("journalNow")
    verify("diaryNowRule")
    verify("diaryUpcoming")
    verify("diaryPlanLabel")
    let more = node("diaryUpcoming")
    let walk = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "去河边散步")).firstMatch
    XCTAssertEqual(more.value as? String, "已收起")
    XCTAssertFalse(walk.exists)
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    capture("Now")
    touch("diaryUpcoming")
    XCTAssertTrue(walk.waitForExistence(timeout: 3))
    XCTAssertEqual(more.value as? String, "已展开")
    capture("Expanded")
    touch("diaryUpcoming")
    XCTAssertEqual(more.value as? String, "已收起")
    let day = try XCTUnwrap(node("diaryDate").value as? String)
    let stream = node("journalTimeline")
    for _ in 0..<3 where !node("diaryToday").exists {
      stream.coordinate(withNormalizedOffset: .init(dx: 0.54, dy: 0.78))
        .press(forDuration: 0.06, thenDragTo: stream.coordinate(withNormalizedOffset: .init(dx: 0.54, dy: 0.13)),
               withVelocity: .slow, thenHoldForDuration: 0.12)
      Thread.sleep(forTimeInterval: 0.25)
      capture("Crossing")
    }
    verify("diaryToday")
    XCTAssertNotEqual(node("diaryDate").value as? String, day)
    XCTAssertLessThanOrEqual(node("diaryDate").frame.maxX, node("diaryToday").frame.minX + 1)
    if node("diaryPeriod").exists {
      XCTAssertLessThanOrEqual(node("diaryToday").frame.maxX, node("diaryPeriod").frame.minX + 1)
    }
    touch("diaryToday")
    XCTAssertEqual(node("diaryDate").value as? String, day)
    XCTAssertTrue(node("diaryNowRule").wait(for: \.isHittable, toEqual: true, timeout: 3))
  }

  func testDiaryReview() {
    start("journalReview")
    func text(_ part: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }
    XCTAssertTrue(text("确认青竹试点").waitForExistence(timeout: 6))
    XCTAssertFalse(text("试点报价").exists || text("截图 ·").exists)
    touch("diaryRelated")
    XCTAssertTrue(text("试点报价").waitForExistence(timeout: 4))
    XCTAssertTrue(text("试点先收集反馈").exists && text("试点文档").exists)
    touch("diaryRelated")
    XCTAssertTrue(text("试点报价").waitForNonExistence(timeout: 4))
    touch("diaryTucked")
    let entry = text("截图 ·")
    XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 5))
    entry.press(forDuration: 0.9)
    touch("在这一天单独展示")
    XCTAssertTrue(node("diaryTucked").waitForNonExistence(timeout: 4))
    XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 4))
    entry.press(forDuration: 0.9)
    touch("恢复自动判断")
    verify("diaryTucked")
  }

  func testDiaryRecordingGroup() throws {
    start("journalDetail")
    touch("diaryDate")
    verify("journalRecordings")
    XCTAssertEqual(node("journalRecordings").value as? String, "已收起")
    touch("journalRecordings")
    XCTAssertEqual(node("journalRecordings").value as? String, "已展开")
    XCTAssertTrue(app.debugDescription.contains("按下按钮时增加一次轻微振动"))
    XCTAssertTrue(app.debugDescription.contains("讨论了手表录音的交互细节"))
    touch("journalRecordings")
    XCTAssertEqual(node("journalRecordings").value as? String, "已收起")
    // Preview another week without selecting it. A small vertical gesture
    // within this long day must restore the original week without a day jump.
    let active = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'diaryWeek-' AND selected == true"))
    let before = active.firstMatch.identifier
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "Asia/Shanghai")
    format.dateFormat = "yyyy-MM-dd"
    let day = try XCTUnwrap(format.date(from: String(before.suffix(10))))
    let preceding = "diaryWeek-" + format.string(from: day.addingTimeInterval(-7 * 86400))
    node("diaryWeek").swipeRight()
    // The pager can retain off-screen neighbours in the accessibility tree.
    XCTAssertTrue(node(preceding).wait(for: \.isHittable, toEqual: true, timeout: 3))
    let start = node("journalTimeline").coordinate(withNormalizedOffset: .init(dx: 0.23, dy: 0.64))
    start.press(forDuration: 0.06, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -56)),
                withVelocity: .slow, thenHoldForDuration: 0.25)
    XCTAssertTrue(node(before).wait(for: \.isHittable, toEqual: true, timeout: 3))
    XCTAssertTrue(node(before).isSelected)
  }
  func testDiarySingleAndLarge() throws {
    start("journalSingle")
    verify("diaryDate")
    let day = try XCTUnwrap(node("diaryDate").value as? String)
    let occurrences = app.staticTexts.matching(NSPredicate(format: "label == %@", "路过一棵开花的树。"))
    verify("diaryReplay-" + day)
    XCTAssertEqual(occurrences.count, 1)
    XCTAssertFalse(node("diaryHighlight-" + day).exists)
    app.terminate()
    start("journalLarge")
    verify("diaryDate")
    let previous = try XCTUnwrap(node("diaryDate").value as? String)
    XCTAssertNotEqual(day, previous)
    XCTAssertTrue(node("diaryRuler-" + previous).isHittable)
    touch("diaryReplay-" + previous)
    touch("diaryReplayClose")
    XCTAssertTrue(node("diaryRuler-" + previous).wait(for: \.isHittable, toEqual: true, timeout: 5))
  }

  func testDiaryDaylight() throws {
    start("journalDaylight")
    let day = try XCTUnwrap(node("diaryDate").value as? String)
    func capture(_ name: String) {
      let snap = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      snap.name = name
      snap.lifetime = .keepAlways
      add(snap)
    }
    capture("Timeline")
    touch("diaryReplay-" + day)
    verify("diaryReplayToggle")
    XCTAssertEqual(node("diaryReplayToggle").label, "暂停")
    touch("diaryReplayToggle")
    XCTAssertEqual(node("diaryReplayToggle").label, "播放")
    let ruler = node("diaryReplayRuler")
    let first = ruler.coordinate(withNormalizedOffset: .init(dx: 0.005, dy: 0.5))
    let last = ruler.coordinate(withNormalizedOffset: .init(dx: 0.995, dy: 0.5))
    first.tap()
    XCTAssertEqual(node("diaryReplayTime").label, "00:00")
    XCTAssertFalse(node("diaryReplayCaption").exists)
    touch("diaryReplayNext")
    XCTAssertEqual(node("diaryReplayTime").label, "07:30")
    XCTAssertTrue(node("diaryReplayPlace").label.contains("湖边"))
    XCTAssertTrue(node("diaryReplayWeather").waitForExistence(timeout: 4))
    XCTAssertTrue(node("diaryReplayWeather").label.contains("雨"))
    touch("diaryReplayNext")
    XCTAssertTrue(node("diaryReplayCaption").label.contains("沿湖"))
    capture("First")
    ruler.coordinate(withNormalizedOffset: .init(dx: 0.50, dy: 0.5)).tap()
    let noon = node("diaryReplayTime").label
    XCTAssertTrue(noon.hasPrefix("12:0") || noon.hasPrefix("11:5"), noon)
    XCTAssertFalse(node("diaryReplayCaption").exists)
    XCTAssertFalse(node("diaryReplaySource").exists)
    capture("Quiet")
    first.press(forDuration: 0.08, thenDragTo: last, withVelocity: .slow, thenHoldForDuration: 0.1)
    XCTAssertEqual(node("diaryReplayTime").label, "23:59")
    XCTAssertFalse(node("diaryReplayPlace").exists)
    XCTAssertFalse(node("diaryReplayWeather").exists)
    touch("diaryReplayPrevious")
    XCTAssertEqual(node("diaryReplayTime").label, "22:36")
    XCTAssertTrue(node("diaryReplayCaption").label.contains("合上书"))
    capture("Night")
    last.press(forDuration: 0.08, thenDragTo: first, withVelocity: .slow, thenHoldForDuration: 0.1)
    XCTAssertEqual(node("diaryReplayTime").label, "00:00")
    touch("diaryReplayNext")
    XCTAssertEqual(node("diaryReplayTime").label, "07:30")
    XCTAssertTrue(node("diaryReplayWeather").waitForExistence(timeout: 4))
    XCTAssertTrue(node("diaryReplayWeather").label.contains("雨"))
    capture("Reverse")
    touch("diaryReplayClose")
    XCTAssertEqual(node("diaryDate").value as? String, day)
    XCTAssertFalse(node("diaryNow-" + day).exists)
  }

  func testDiaryAutoplay() throws {
    start("journalDaylight")
    let day = try XCTUnwrap(node("diaryDate").value as? String)
    touch("diaryReplay-" + day)
    verify("diaryReplayToggle")
    let position = node("diaryReplayPosition")
    // Waiting for the first map to settle can exceed a reading interval on a
    // cold simulator. Verify that playback advances without touching the screen.
    let before = position.label
    XCTAssertEqual(node("diaryReplayToggle").label, "暂停")
    let next = NSPredicate(format: "label != %@", before)
    let reached = XCTNSPredicateExpectation(predicate: next, object: position)
    XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 15), .completed)
    touch("diaryReplayToggle")
    let time = node("diaryReplayTime").label
    Thread.sleep(forTimeInterval: 0.7)
    XCTAssertEqual(time, node("diaryReplayTime").label)
    node("diaryReplayRuler").coordinate(withNormalizedOffset: .init(dx: 0.995, dy: 0.5)).tap()
    touch("diaryReplayEarlier")
    XCTAssertTrue(node("diaryReplayClose").wait(for: \.isHittable, toEqual: true, timeout: 6))
    touch("diaryReplayClose")
    XCTAssertNotEqual(node("diaryDate").value as? String, day)
  }

  func testDiaryPeriod() throws {
    start("journalDaylight")
    let today = try XCTUnwrap(node("diaryDate").value as? String)
    touch("diaryPeriod")
    let evening = app.buttons.matching(NSPredicate(format: "label CONTAINS '18:42'")).firstMatch
    XCTAssertTrue(evening.waitForExistence(timeout: 3))
    evening.tap()
    let lamps = app.staticTexts["沿着湖边走回来，路灯亮了。"].firstMatch
    XCTAssertTrue(lamps.wait(for: \.isHittable, toEqual: true, timeout: 3))
    XCTAssertLessThan(lamps.frame.midY, app.frame.height * 0.27)
    XCTAssertEqual(node("diaryPeriod").value as? String, "入夜")
    XCTAssertEqual(node("diaryDate").value as? String, today)
    let proof = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    proof.name = "Night"
    proof.lifetime = .keepAlways
    add(proof)
    touch("diaryPeriod")
    app.buttons.matching(NSPredicate(format: "label CONTAINS '07:42'")).firstMatch.tap()
    XCTAssertTrue(app.staticTexts["沿湖走了一小段，雾还没散。"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 3))
    XCTAssertEqual(node("diaryPeriod").value as? String, "清晨")
  }

  func testDiaryRuler() throws {
    start("journalClock")
    verify("diaryDate")
    let today = try XCTUnwrap(node("diaryDate").value as? String)
    let ruler = node("diaryRuler-" + today)
    let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '找到原话'")).firstMatch
    XCTAssertTrue(text.label.contains("找到原话"))
    XCTAssertFalse(node("diaryWeek").exists)
    let left = ruler.coordinate(withNormalizedOffset: .init(dx: 0.01, dy: 0.48))
    let middle = ruler.coordinate(withNormalizedOffset: .init(dx: 0.50, dy: 0.48))
    left.press(forDuration: 0.06, thenDragTo: middle, withVelocity: .slow, thenHoldForDuration: 0.14)
    let value = try XCTUnwrap(ruler.value as? String)
    XCTAssertTrue(value.hasPrefix("12:") || value.hasPrefix("11:5"), value)
    XCTAssertEqual(node("diaryDate").value as? String, today)
    left.tap()
    XCTAssertEqual(ruler.value as? String, "00:00")
    touch("diaryReplay-" + today)
    verify("diaryReplayClose")
    touch("diaryReplayNext")
    XCTAssertTrue(node("diaryReplayPosition").label.hasPrefix("2 /"))
    touch("diaryReplayClose")
    XCTAssertEqual(ruler.value as? String, "00:00")
    touch("diaryNow-" + today)
    XCTAssertFalse(node("diaryNow-" + today).exists)
    XCTAssertTrue(text.label.contains("找到原话"))
    // A vertical flick starting on the ruler must leave the clock alone.
    let firstY = ruler.frame.minY
    middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(.init(dx: 1, dy: -125)),
                 withVelocity: .slow, thenHoldForDuration: 0.1)
    XCTAssertLessThan(ruler.frame.minY, firstY - 70)
    XCTAssertFalse(node("diaryNow-" + today).exists)
  }

  func testDiaryPhotos() {
    start("journalPhotos")
    let more = row(containing: "的照片")
    XCTAssertTrue(more.waitForExistence(timeout: 6))
    more.tap()
    verify("diaryReplayClose")
    XCTAssertTrue(node("diaryReplayPosition").label.hasSuffix("/ 5"))
    let position = node("diaryReplayPosition").label
    if node("diaryReplayNext").isEnabled { touch("diaryReplayNext") } else { touch("diaryReplayPrevious") }
    XCTAssertNotEqual(node("diaryReplayPosition").label, position)
    touch("diaryReplayClose")
    XCTAssertTrue(more.waitForExistence(timeout: 4))
  }

  func testDiaryRemoval() {
    start("journalDetail")
    touch("日记分类")
    touch("diarySource-聊天")
    let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "和团队敲定了下周的发布计划")).firstMatch
    XCTAssertTrue(line.wait(for: \.isHittable, toEqual: true, timeout: 6))
    for action in ["取消", "删除"] {
        line.press(forDuration: 0.9)
        touch("删除日记记录")
        let button = app.alerts.buttons[action].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 4))
        button.tap()
    }
    XCTAssertTrue(line.waitForNonExistence(timeout: 4))
    XCTAssertTrue(app.debugDescription.contains("收到试用反馈"))
  }

  func testDiaryRemovePhoto() {
    start("journalPhotos")
    let thumbnail = verifyRow("的照片")
    thumbnail.tap()
    touch("diaryRemovePhoto")
    app.alerts.buttons["取消"].firstMatch.tap()
    XCTAssertTrue(node("diaryReplayPosition").label.hasSuffix("/ 5"))
    touch("diaryRemovePhoto")
    app.alerts.buttons["移除"].firstMatch.tap()
    XCTAssertTrue(node("diaryReplayClose").waitForNonExistence(timeout: 5))
    verifyRow("的照片").tap()
    verify("diaryReplayClose")
    XCTAssertTrue(node("diaryReplayPosition").label.hasSuffix("/ 4"))
    touch("diaryReplayClose")
    verifyRow("的照片").press(forDuration: 0.9)
    touch("从日记移除照片")
    app.alerts.buttons["移除"].firstMatch.tap()
    verifyRow("的照片").tap()
    verify("diaryReplayClose")
    XCTAssertTrue(node("diaryReplayPosition").label.hasSuffix("/ 3"))
  }

  func testDiaryReplayReading() throws {
    start("journalDetail")
    let day = try XCTUnwrap(node("diaryDate").value as? String)
    let ruler = node("diaryRuler-" + day)
    let start = ruler.coordinate(withNormalizedOffset: .init(dx: 0.398, dy: 0.5))
    start.tap()
    XCTAssertTrue(node("diaryHighlight-" + day).label.contains("轻微振动"))
    touch("diaryReplay-" + day)
    verify("diaryReplaySource")
    touch("diaryReplaySource")
    let group = node("journalRecordings")
    XCTAssertTrue(group.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(group.value as? String, "已展开")
    touch("journalRecordings")
    XCTAssertEqual(group.value as? String, "已收起")
    node("journalTimeline").swipeDown()
    if node("diaryClockToggle-" + day).isHittable && !ruler.isHittable {
      touch("diaryClockToggle-" + day)
    }
    touch("diaryReveal-" + day)
    XCTAssertTrue(group.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(group.value as? String, "已展开")
  }

  func testDiaryNavigation() {
    start("journal")
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "Asia/Shanghai")
    format.dateFormat = "yyyy-MM-dd"
    func date(_ offset: Int) -> String { format.string(from: Date().addingTimeInterval(86400 * Double(offset))) }
    let today = date(0), yesterday = date(-1)
    verify("diarySection-" + today)
    touch("diaryDate")
    XCTAssertTrue(node("diaryWeek-" + today).isSelected, app.debugDescription)
    node("diaryWeek").swipeRight()
    XCTAssertTrue(node("diaryWeek-" + date(-7)).wait(for: \.isHittable, toEqual: true, timeout: 3))
    node("diaryWeek").swipeLeft()
    XCTAssertTrue(node("diaryWeek-" + today).wait(for: \.isHittable, toEqual: true, timeout: 3))
    touch("phoneDiaryToggle")
    if !node("diaryDay-" + yesterday).exists { touch("上个月") }
    touch("diaryDay-" + yesterday)
    verify("diaryToday")
    XCTAssertLessThan(node("diaryToday").frame.midY, node("diaryWeek").frame.minY)
    XCTAssertTrue(node("diaryRuler-" + yesterday).isHittable)
    XCTAssertTrue(node("diaryWeek-" + yesterday).isSelected)
    node("journalTimeline").swipeUp()
    Thread.sleep(forTimeInterval: 0.45)
    // A fast flick can move the whole visible week out of the accessibility tree.
    let selected = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'diaryWeek-' AND selected == true"))
    XCTAssertEqual(selected.count, 1, app.debugDescription)
    let afterSwipe = String(selected.firstMatch.identifier.suffix(10))
    XCTAssertLessThan(afterSwipe, yesterday)
    XCTAssertTrue(node("diarySection-" + afterSwipe).exists)
    for _ in 0..<5 where selected.firstMatch.identifier != "diaryWeek-" + date(-44) {
      node("journalTimeline").swipeUp(velocity: .fast)
    }
    XCTAssertEqual(selected.firstMatch.identifier, "diaryWeek-" + date(-44))
    XCTAssertTrue(node("diarySection-" + date(-44)).isHittable)
    touch("diaryToday")
    XCTAssertTrue(node("diaryWeek-" + today).isSelected)
    touch("phoneDiaryToggle")
    touch("上个月")
    let previous = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'diaryDay-'")).firstMatch
    let key = String(previous.identifier.suffix(10))
    previous.tap()
    verify("diarySection-" + key)
    XCTAssertTrue(node("diaryWeek-" + key).isSelected)
    touch("diaryToday")
    XCTAssertTrue(node("diaryWeek-" + today).isSelected)
  }
  func testDiarySearch() {
    start("journal")
    touch("phoneDiarySearch")
    verify("phoneSearchInput")
    node("phoneSearchInput").typeText("09")
    touch("phoneSearchScope")
    touch("phoneSearchType-journal")
    verify("phoneJournalQuery")
    XCTAssertFalse(node("phoneBrowseMenu").exists)
    let input = node("phoneJournalQuery")
    XCTAssertEqual(input.value as? String, "09")
    input.typeText(":30")
    Thread.sleep(forTimeInterval: 0.45)
    XCTAssertTrue(app.debugDescription.contains("飞书 1"))
    XCTAssertFalse(app.debugDescription.contains("微信 1"))
    input.typeText("xyz")
    verify("没有找到相关日记")
    touch("取消")
    verify("diaryDate")
    // Cancelling restores both individual source rows without an extra disclosure.
    XCTAssertFalse(row(containing: "2 条聊天").exists)
    verify("收到试用反馈，确认两个需要调整的细节。")
    verify("和团队敲定了下周的发布计划。")
    XCTAssertTrue(app.debugDescription.contains("微信"))
    XCTAssertTrue(app.debugDescription.contains("飞书"))
  }
  func testDiaryProtection() {
    start("journal")
    touch("补记日记")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    app.typeText("journal 77")
    tapOutsideEntry()
    XCTAssertFalse(app.debugDescription.contains("journal 77"))
    touch("补记日记")
    verify("phoneDiaryInput")
    XCTAssertTrue(app.debugDescription.contains("journal 77"))
    expandEntry(node("phoneDiaryInput"))
  }
  func testMemoClear() {
    start("notes")
    _ = openEntryFromCenter()
    typeInEntry("847")
    let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS '847'")).firstMatch
    touch("phoneSaveNewRecord")
    XCTAssertTrue(entry.waitForExistence(timeout: 10), app.debugDescription)
    entry.tap()
    verify("phoneMemoBrowse")
    let memo = node("phoneMemoInput")
    let keyboard = app.buttons["隐藏键盘"]
    for _ in 0..<4 {
      memo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.055)).tap()
      if keyboard.waitForExistence(timeout: 4) { break }
    }
    XCTAssertTrue(keyboard.exists, app.debugDescription)
    app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
    touch("phoneMemoBrowse")
    app.alerts.buttons["保留原文并返回"].tap()
    XCTAssertTrue(entry.waitForExistence(timeout: 4))
  }

  func testInlineScreenshots() {
    for scene in ["imageMemo", "imageTask", "imageBookmark"] {
      start(scene)
      let image = node("phoneExpandImage")
      XCTAssertTrue(image.waitForExistence(timeout: 8), app.debugDescription)
      XCTAssertLessThan(image.frame.minY, app.frame.height * 0.45, scene)
      XCTAssertGreaterThan(image.frame.width, app.frame.width * 0.75, scene)
      XCTAssertEqual(image.frame.height / image.frame.width, 2.25, accuracy: 0.04, scene)
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = scene
      shot.lifetime = .keepAlways
      add(shot)
      image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
      verify("phoneCopyImage")
      touch("phoneCloseImage")
      if scene == "imageMemo" {
        node("phoneMemoInput").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
        verify("phoneRemoveAttachment-0")
        XCTAssertLessThanOrEqual(image.frame.height, 65)
        touch("隐藏键盘")
        XCTAssertTrue(node("phoneRemoveAttachment-0").waitForNonExistence(timeout: 4))
        XCTAssertGreaterThan(image.frame.width, app.frame.width * 0.75)
      }
    }
  }

  func testRepeatedImage() {
    start("duplicateImages")
    let images = app.buttons.matching(identifier: "phoneExpandImage")
    let first = images.element(boundBy: 0)
    let second = images.element(boundBy: 1)
    XCTAssertTrue(second.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertLessThan(first.frame.maxY, second.frame.minY)
    touch("phoneDetailMore")
    touch("管理附件")
    touch("phoneRemoveAttachment-1")
    touch("phoneSaveInlineEdit")
    XCTAssertTrue(node("phoneSaveInlineEdit").waitForNonExistence(timeout: 3))
    XCTAssertTrue(first.waitForExistence(timeout: 4))
    XCTAssertEqual(images.count, 1)
  }

  func testMedia() {
    start("media")
    touch("phoneExpandImage")
    touch("phoneCloseImage")
    touch("phonePreviewAttachmentFile")
    touch("phoneCloseAttachmentFile")
    touch("phoneDetailMore")
    touch("管理附件")
    touch("phoneRemoveAttachment-0")
    touch("phoneSaveInlineEdit")
    XCTAssertTrue(node("phoneSaveInlineEdit").waitForNonExistence(timeout: 3))
    XCTAssertFalse(node("phoneExpandImage").exists)
    verify("phonePreviewAttachmentFile")
    menuAction("phoneUndoFeedback", "撤销", via: .button("phoneDetailMore"))
    verify("phoneExpandImage")
    verify("phonePreviewAttachmentFile")
  }

  func testVideo() throws {
    try XCTSkipIf("__MOVIE__" != "ready", "ffmpeg unavailable")
    start("video")
    touch("phonePlayVideo")
    verify("phoneVideoPlayer")
    XCTAssertFalse(node("这个视频暂时无法播放").exists)
    touch("关闭")
    verify("phonePlayVideo")
  }

  func testPrivacySettings() {
    start("emptyGuide")
    touch("welcomeExplore")
    if !node("phonePrivacySettings").isHittable { app.swipeUp() }
    touch("phonePrivacySettings")
    XCTAssertTrue(app.navigationBars["隐私与数据"].waitForExistence(timeout: 5))
    settingsShot("Privacy")
    let previews = app.switches["publicLinkPreviews"].firstMatch
    if !previews.isHittable { app.swipeUp() }
    XCTAssertTrue(previews.waitForExistence(timeout: 4))
    XCTAssertEqual(previews.value as? String, "0")
    previews.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
    XCTAssertEqual(previews.value as? String, "1")
    previews.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
    XCTAssertEqual(previews.value as? String, "0")
    leaveSettingsPage("隐私与数据")
  }

  func testWeb() {
    start("web")
    verify("publicPreviewOnce")
    XCTAssertFalse(node("Fixture article").exists)
    touch("publicPreviewOnce")
    verify("Fixture article")
    touch("phoneExpandWeb")
    verify("Fixture article")
    touch("收起")
    verify("phoneExpandWeb")
    verify("Fixture article")
  }

  func testWebFailure() {
    start("webError")
    touch("publicPreviewOnce")
    verify("网页暂时无法预览")
    touch("重试")
    verify("网页暂时无法预览")
    verify("打开原网页")
    verify("phoneEditTitle")
  }
}
