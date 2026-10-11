import XCTest

/// Uses XCTest's system input, not Flutter's synthetic pointer channel or bridge
/// callbacks. The Debug-dev host has only synthetic in-memory state.
final class GlassInteractionUITests: XCTestCase {
  private let app = XCUIApplication()

  override func setUpWithError() throws {
    continueAfterFailure = false
    app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()
    expectText("Renderer: native", timeout: 30)
    XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "An actual UIKit tab bar is required")
    capture("Native host initial state")
  }

  override func tearDownWithError() throws {
    if let run = testRun, !run.hasSucceeded { capture("Failure state") }
    app.terminate()
  }

  func testSequentialMenusAndLongPressHaveIndependentResults() {
    selectTab("Popups")
    tap("Menu A")
    tap("More A")
    tap("Back")
    tap("More A")
    tap("Nested A")
    expectText("Menus: A=1 B=0 C=0; canceled=0")

    let second = button("Menu B")
    requireHittable(second)
    second.press(forDuration: 0.8)
    tap("Select B")
    expectText("Menus: A=1 B=1 C=0; canceled=0")

    tap("Menu C")
    XCTAssertFalse(button("Disabled C").isEnabled)
    tap("Select C")
    expectText("Menus: A=1 B=1 C=1; canceled=0")
    tap("Menu A")
    tap("Select A")
    expectText("Menus: A=2 B=1 C=1; canceled=0")
    selectTab("Controls")
    expectText("Actions: 0 / 0; toolbar: 0 / 0")
    capture("Independent menus and restored tab")
  }

  func testNestedPresentationsRetainDraftAndRestoreNativeTabs() {
    selectTab("Popups")
    for appearance in ["light", "dark"] {
      if appearance == "dark" { tap("Toggle theme") }
      expectText("Appearance: \(appearance)")
      tap("Open nested sheet")
      expectText("Layer 1")
      XCTAssertFalse(app.tabBars.firstMatch.isHittable, "Root tabs must not receive touches through a modal")
      let draft = app.textFields["Layer 1 draft"]
      requireHittable(draft)
      draft.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
      // System keyboard input is exercised here. This does not establish
      // Chinese IME candidate selection or physical keyboard behavior.
      draft.typeText("Layer one draft")
      tap("Dismiss keyboard 1")
      expectText("Draft 1: Layer one draft")
      tap("Alert 1")
      tap("Accept layer")
      expectText("Layer 1 alerts: 1")
      tap("Popover 1")
      tap("Choose popover 1")
      expectText("Layer 1 popovers: 1")
      tap("Open layer 2")
      expectText("Layer 2")
      tap("Alert 2")
      tap("Accept layer")
      expectText("Layer 2 alerts: 1")
      tap("Popover 2")
      tap("Choose popover 2")
      expectText("Layer 2 popovers: 1")
      tap("Close layer 2")
      expectText("Draft 1: Layer one draft")
      expectText("Layer 1 alerts: 1")
      tap("Close layer 1")
      selectTab("Controls")
      expectText("Actions: 0 / 0; toolbar: 0 / 0")
      selectTab("Popups")
      capture("Nested layers dismissed in \(appearance)")
    }
  }

  func testActualAppConfirmationInputAndActionSheet() {
    selectTab("Popups")
    tap("App confirmation")
    expectText("Confirm sample operation")
    tap("Cancel")
    expectText("Confirmation: canceled")
    tap("App confirmation")
    tap("Confirm")
    expectText("Confirmation: accepted")
    tap("App input dialog")
    let field = app.textFields["Session name"]
    requireHittable(field)
    field.tap()
    field.typeText("Acceptance session")
    tap("Confirm")
    expectText("Input: Acceptance session")
    tap("Open action sheet")
    tap("Cancel action")
    expectText("Confirmation: canceled")
    tap("Open action sheet")
    tap("Delete sample")
    expectText("Confirmation: deleted")
    selectTab("Pickers")
    expectText("Date edits: 0")
    capture("App helpers and action sheet")
  }

  func testNativeDateModesAndColorRoundTrip() {
    selectTab("Pickers")
    var previous = textStarting("Date value:").label
    for mode in ["Date only", "Time only", "Date and time"] {
      if mode != "Date only" { tap(mode) }
      let wheel = app.pickerWheels.firstMatch
      requireHittable(wheel)
      wheel.swipeUp(velocity: .slow)
      expectChanged(prefix: "Date value:", from: previous)
      previous = textStarting("Date value:").label
    }
    // Pickers are controlled by Flutter; switching away and back must preserve
    // the accepted value instead of reconstructing the UIKit default.
    selectTab("Controls")
    selectTab("Pickers")
    expectText(previous)
    let oldColor = textStarting("Color value:").label
    tap("Sample color")
    let sliders = app.buttons["Sliders"]
    requireHittable(sliders)
    sliders.tap()
    let slider = app.sliders.firstMatch
    requireHittable(slider)
    let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let finish = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
    start.press(forDuration: 0.2, thenDragTo: finish, withVelocity: .slow, thenHoldForDuration: 0.2)
    capture("Native color picker after system drag")
    closeNativeColorPicker()
    expectChanged(prefix: "Color value:", from: oldColor)
    let chosenColor = textStarting("Color value:").label
    tap("Sample color")
    closeNativeColorPicker()
    expectText(chosenColor)
    tap("Toggle theme")
    expectText("Appearance: dark")
    expectText(previous)
    expectText(chosenColor)
    selectTab("Controls")
    selectTab("Pickers")
    expectText(chosenColor)
    capture("Picker values retained after theme and navigation")
  }

  func testValueControlsToolbarSearchAndThemeRetainState() {
    tap("Tap or hold")
    button("Tap or hold").press(forDuration: 0.8)
    expectText("Actions: 1 / 1; toolbar: 0 / 0")
    tap("Undo sample")
    tap("Redo sample")
    expectText("Actions: 1 / 1; toolbar: 1 / 1")
    tap("Second segment")
    expectText("Segment: 1")
    let toggle = app.switches["Enable sample"]
    requireHittable(toggle)
    toggle.tap()
    expectText("Enabled: true")
    let stepper = app.steppers["Sample count"]
    requireHittable(stepper)
    let increment = stepper.buttons["Increment"]
    requireHittable(increment)
    increment.tap()
    expectText("Count: 2")
    let level = app.sliders["Sample level"]
    reveal(level)
    waitForStableFrame(level)
    level.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
      .press(forDuration: 0.2,
             thenDragTo: level.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)),
             withVelocity: .slow, thenHoldForDuration: 0.2)
    expectText("Level: 0.8; cycles: 1 / 1")
    // Return to the top via an actual tab transition; no synthetic scroll or
    // callback injection is needed to reach the search field.
    selectTab("Popups")
    selectTab("Controls")
    tap("Toggle theme")
    expectText("Appearance: dark")
    expectText("Actions: 1 / 1; toolbar: 1 / 1")
    expectText("Enabled: true")
    let search = app.textFields["Search acceptance controls"]
    requireHittable(search)
    search.tap()
    search.typeText("draft query\n")
    expectText("Submitted: draft query")
    tap("Cancel")
    selectTab("Popups")
    selectTab("Controls")
    let retained = app.textFields["Search acceptance controls"]
    XCTAssertEqual(retained.value as? String, "draft query")
    retained.tap()
    tap("Delete")
    XCTAssertEqual(retained.value as? String, "Search acceptance controls")
    tap("Cancel")
    selectTab("Pickers")
    expectText("Date edits: 0")
    capture("Controls, search and theme state")
  }

  private func button(_ title: String) -> XCUIElement { app.buttons[title].firstMatch }

  private func tap(_ title: String) {
    let item = button(title)
    reveal(item)
    item.tap()
  }

  private func selectTab(_ title: String) {
    let item = app.tabBars.buttons[title].firstMatch
    requireHittable(item)
    item.tap()
  }

  private func requireHittable(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    let ready = NSPredicate { _, _ in element.exists && element.isHittable }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 15), .completed,
                   "Element not hittable: \(element)", file: file, line: line)
  }

  private func reveal(_ element: XCUIElement) {
    for _ in 0..<4 {
      if element.exists && element.isHittable { break }
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.74))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.44))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
    }
    requireHittable(element)
  }

  private func textStarting(_ prefix: String) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
  }

  private func expectText(_ label: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(app.staticTexts[label].firstMatch.waitForExistence(timeout: timeout), "Missing text: \(label)", file: file, line: line)
  }

  private func expectChanged(prefix: String, from previous: String) {
    let changed = NSPredicate { [self] _, _ in
      let label = textStarting(prefix)
      return label.exists && label.label != previous
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 20), .completed,
                   "No change to \(prefix), was \(previous)")
  }

  private func waitForStableFrame(_ element: XCUIElement) {
    var previous = CGRect.null
    var stable = 0
    let settled = NSPredicate { _, _ in
      let frame = element.frame
      let valid = !frame.isNull && !frame.isInfinite && !frame.isEmpty
      stable = valid && frame == previous ? stable + 1 : 0
      previous = frame
      return stable >= 2
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 45), .completed)
  }

  private func closeNativeColorPicker() {
    // UIKit's public accessibility label varies between runtime revisions.
    // No screen-coordinate guess or private selector is used for dismissal.
    let close = app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Close", "Done")).firstMatch
    requireHittable(close)
    close.tap()
  }

  private func capture(_ name: String) {
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
    let hierarchy = XCTAttachment(string: app.debugDescription)
    hierarchy.name = "\(name) accessibility tree"
    hierarchy.lifetime = .keepAlways
    add(hierarchy)
  }
}

/// A separately compiled entry uses tool/preview_app.dart, which runs the actual
/// AgentKibApp routes, providers and screens with a synthetic host. Run only this
/// class when GLASS_ACCEPTANCE_PAGES=true; there is no production test switch.
final class RemotePageUITests: XCTestCase {
  private let app = XCUIApplication()

  override func setUpWithError() throws {
    continueAfterFailure = false
    app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()
    ready(app.tabBars.buttons["电脑"].firstMatch)
    record("Actual App computer page")
  }

  override func tearDownWithError() throws {
    if let run = testRun, !run.hasSucceeded { record("Actual App failure") }
    app.terminate()
  }

  func testCatalogAttachmentDraftThemeAndReturn() {
    tab("会话")
    tap("新建会话")
    ready(app.buttons["Codex"].firstMatch)
    tap("取消")
    XCTAssertFalse(app.buttons["Codex"].exists)
    ready(app.tabBars.buttons["我的"].firstMatch)
    openConversation()
    tap("添加附件")
    ready(app.buttons["照片"].firstMatch)
    tap("取消")
    XCTAssertFalse(app.buttons["照片"].exists)
    let editor = app.textFields["消息"].firstMatch
    ready(editor)
    editor.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
    editor.typeText("Remote page draft")
    // Open/cancel the real attachment chooser with a draft and keyboard active.
    tap("添加附件")
    tap("取消")
    XCTAssertEqual(editor.value as? String, "Remote page draft")
    tap("返回")
    tab("我的")
    tap("浅色")
    XCTAssertTrue(app.buttons["浅色"].firstMatch.isSelected)
    record("Actual App light account page")
    tab("会话")
    openConversation()
    XCTAssertEqual(app.textFields["消息"].firstMatch.value as? String, "Remote page draft")
    tap("添加附件")
    tap("取消")
    tap("返回")
    tab("我的")
    tap("深色")
    XCTAssertTrue(app.buttons["深色"].firstMatch.isSelected)
    tab("会话")
    openConversation()
    XCTAssertEqual(app.textFields["消息"].firstMatch.value as? String, "Remote page draft")
    record("Actual App dark conversation and retained draft")
    tap("返回")
    tab("电脑")
    ready(app.tabBars.buttons["会话"].firstMatch)
    record("Actual App restored native tabs")
  }

  private func openConversation() {
    let conversation = app.staticTexts["检查移动端导航与输入"].firstMatch
    ready(conversation)
    conversation.tap()
    ready(app.textFields["消息"].firstMatch)
  }

  private func tap(_ label: String) {
    let item = app.buttons[label].firstMatch
    ready(item)
    item.tap()
  }

  private func tab(_ label: String) {
    let item = app.tabBars.buttons[label].firstMatch
    ready(item)
    item.tap()
  }

  private func ready(_ item: XCUIElement) {
    let predicate = NSPredicate { _, _ in item.exists && item.isHittable }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 25), .completed,
                   "Actual App element not hittable: \(item)")
  }

  private func record(_ name: String) {
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
    let tree = XCTAttachment(string: app.debugDescription)
    tree.name = "\(name) accessibility tree"
    tree.lifetime = .keepAlways
    add(tree)
  }
}
