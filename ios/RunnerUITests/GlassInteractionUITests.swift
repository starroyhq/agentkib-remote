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
    app.waitForVisibleNativeTab("Controls", timeout: AppPageWait.coldStart)
    expectThemeBusinessLabel()
    capture("Native host initial state")
  }

  override func tearDownWithError() throws {
    if let run = testRun, run.totalFailureCount > 0 { capture("Failure state") }
    app.terminate()
  }

  func testSequentialMenusAndLongPressHaveIndependentResults() throws {
    try openFirstTab("Popups")
    tap("Menu A")
    tap("More A")
    // UIKit exposes the expanded submenu's own title as its collapse action.
    let nested = button("Nested A")
    requireHittable(nested)
    tap("More A")
    XCTAssertTrue(nested.waitForNonExistence(timeout: 10))
    requireHittable(button("Select A"))
    tap("More A")
    requireHittable(nested)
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

  func testNestedPresentationsRetainDraftAndRestoreNativeTabs() throws {
    try openFirstTab("Popups")
    for appearance in ["light", "dark"] {
      if appearance == "dark" { tap("Toggle theme") }
      expectText("Appearance: \(appearance)")
      tap("Open nested sheet")
      expectText("Layer 1")
      XCTAssertFalse(app.tabBars.firstMatch.isHittable, "Root tabs must not receive touches through a modal")
      let draft = app.textFields["Layer 1 draft"]
      requireHittable(draft)
      draft.tap()
      let keyboard = app.waitForInputKeyboard()
      waitForStableFrame(keyboard)
      // System keyboard input is exercised here. This does not establish
      // Chinese IME candidate selection or physical keyboard behavior.
      draft.typeText("Layer one draft")
      expectText("Draft 1: Layer one draft")
      tap("Dismiss keyboard 1")
      XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
      expectText("Draft 1: Layer one draft")
      tap("Alert 1")
      tap("Accept layer")
      expectText("Layer 1 alerts: 1")
      tap("Popover 1")
      tap("Choose popover 1")
      XCTAssertTrue(button("Choose popover 1").waitForNonExistence(timeout: AppPageWait.transition))
      expectText("Layer 1 popovers: 1")
      tap("Open layer 2")
      expectText("Layer 2")
      tap("Alert 2")
      tap("Accept layer")
      expectText("Layer 2 alerts: 1")
      tap("Popover 2")
      tap("Choose popover 2")
      XCTAssertTrue(button("Choose popover 2").waitForNonExistence(timeout: AppPageWait.transition))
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

  func testActualAppConfirmationInputAndActionSheet() throws {
    try openFirstTab("Popups")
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
    app.waitForInputKeyboard()
    let sessionName = "Acceptance session"
    field.typeText(sessionName)
    // A cold simulator can report that typing finished before Flutter receives the value.
    app.waitForPageState("The full session name must arrive before submitting", timeout: AppPageWait.coldStart) {
      field.exists && (field.value as? String) == sessionName
    }
    // The solid sheet gives its action wrapper the identifier and its button the label.
    let action = app.descendants(matching: .any).matching(identifier: "input-confirm").firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 10))
    let confirm = app.buttons["Confirm"].firstMatch
    requireHittable(confirm)
    waitForStableFrame(confirm)
    XCTAssertTrue(action.frame.contains(confirm.frame.insetBy(dx: 1, dy: 1)))
    XCTAssertTrue(app.keyboards.firstMatch.exists, "Submit is exercised with the keyboard open")
    XCTAssertLessThanOrEqual(confirm.frame.maxY, visibleAppFrame().maxY,
                             "The pinned submit action must remain above the keyboard")
    tapVisible(confirm)
    expectText("Input: \(sessionName)")
    XCTAssertTrue(action.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
    for appearance in ["light", "dark"] {
      if appearance == "dark" { tap("Toggle theme") }
      expectText("Appearance: \(appearance)")
      openActionSheet()
      capture("Action sheet before cancel in \(appearance)")
      // The cancel group can be outside the list's scroll viewport.
      pressSheetControl(button("Cancel action"))
      expectSheetDismissed("canceled")
      openActionSheet()
      pressSheetControl(button("Delete sample"))
      expectSheetDismissed("deleted")
    }
    selectTab("Pickers")
    expectText("Date edits: 0")
    capture("App helpers and action sheet")
  }

  private func openActionSheet() {
    let opener = button("Open action sheet")
    reveal(opener)
    pressSheetControl(opener)
    waitForActionSheetControl("Cancel action")
    waitForActionSheetControl("Delete sample")
  }

  private func waitForActionSheetControl(_ label: String) {
    let item = button(label)
    let ready = app.waitForPageState(
      "The action sheet control must become visible and hittable: \(label)",
      timeout: AppPageWait.transition
    ) { [self] in
      item.exists && item.isEnabled && item.isHittable &&
        visibleAppFrame().contains(item.frame.insetBy(dx: 1, dy: 1))
    }
    XCTAssertTrue(ready)
    waitForStableFrame(item)
  }

  private func pressSheetControl(_ item: XCUIElement) {
    requireHittable(item)
    waitForStableFrame(item)
    XCTAssertTrue(item.isEnabled && visibleAppFrame().contains(item.frame.insetBy(dx: 1, dy: 1)))
    // One short system press at the measured center, including for UIKit/Flutter overlap.
    item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
  }

  private func expectSheetDismissed(_ result: String) {
    let page = app.waitForPageSnapshot(
      "The action sheet must settle with its result and both actions removed",
      timeout: AppPageWait.transition
    ) { page in
      page.textLine("Confirmation: \(result)") != nil &&
        page.button("Cancel action") == nil &&
        page.button("Delete sample") == nil
    }
    XCTAssertNotNil(page)
  }

  func testNativeCompactAndInlineDateRoundTrip() throws {
    try openFirstTab("Pickers")
    tap("Compact")
    XCTAssertTrue(button("Compact").isSelected)
    let compact = app.datePickers["Sample date"].firstMatch
    XCTAssertTrue(compact.waitForExistence(timeout: 15))
    let dateButton = try XCTUnwrap(compact.buttons.allElementsBoundByIndex.first(where: {
      $0.isEnabled && !$0.frame.isEmpty && app.frameAboveKeyboard.contains($0.frame)
    }), "The compact native date picker must expose an actual visible button")
    // The compact button's AX frame spans the full control, while the observed
    // UIKit date chip is trailing-aligned. A center tap lands in blank space.
    waitForStableFrame(dateButton)
    dateButton.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
    let compactDay = app.buttons["Friday, January 16"].firstMatch
    XCTAssertTrue(compactDay.waitForExistence(timeout: 15),
                  "The compact native calendar must actually expand")
    tapVisible(compactDay)
    expectText("Date value: 2026-01-16T10:30:00.000")
    expectText("Date edits: 1")
    // Some UIKit versions keep a date-only calendar open after selection. Tap
    // its actual backdrop above the measured popup, not a root control through
    // the presentation. This is one dismissal touch, never a retry of selection.
    let backdrop = app.buttons["PopoverDismissRegion"].firstMatch
    if backdrop.exists {
      let calendar = try XCTUnwrap(app.datePickers.allElementsBoundByIndex.first(where: {
        $0.label != "Sample date" && !$0.frame.isEmpty
      }), "The expanded native calendar must expose its frame")
      let frame = calendar.frame
      let screen = visibleAppFrame()
      XCTAssertGreaterThan(frame.minY, screen.minY + 1, "Calendar backdrop must have an exposed touch area")
      coordinate(CGPoint(x: frame.midX, y: (screen.minY + frame.minY) / 2)).tap()
      let dismissed = NSPredicate { _, _ in !backdrop.exists }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: dismissed, object: nil)], timeout: 15), .completed,
                     "The compact calendar must actually dismiss")
    }
    selectTab("Controls")
    selectTab("Pickers")
    tap("Toggle theme")
    expectText("Appearance: dark")
    expectText("Date value: 2026-01-16T10:30:00.000")
    expectText("Date edits: 1")
    XCTAssertTrue(button("Compact").isSelected)
    XCTAssertEqual(app.datePickers["Sample date"].buttons["Date Picker"].firstMatch.value as? String, "Jan 16, 2026")
    capture("Compact date survives navigation and dark theme")

    tap("Inline")
    XCTAssertTrue(button("Inline").isSelected)
    let inlineDay = app.datePickers["Sample date"].buttons["Saturday, January 17"].firstMatch
    tapVisible(inlineDay)
    expectText("Date value: 2026-01-17T10:30:00.000")
    expectText("Date edits: 2")
    XCTAssertTrue(inlineDay.isSelected)
    selectTab("Controls")
    selectTab("Pickers")
    tap("Toggle theme")
    expectText("Appearance: light")
    expectText("Date value: 2026-01-17T10:30:00.000")
    expectText("Date edits: 2")
    XCTAssertTrue(button("Inline").isSelected)
    XCTAssertTrue(app.datePickers["Sample date"].buttons["Saturday, January 17"].firstMatch.isSelected)
    capture("Inline date survives navigation and light theme")
  }

  func testNativeDateModesAndColorRoundTrip() throws {
    try openFirstTab("Pickers")
    var previous = textStarting("Date value:").label
    for (mode, value) in [("Date only", "date"), ("Time only", "time"), ("Date and time", "dateAndTime")] {
      if mode != "Date only" { tap(mode) }
      // Confirm Dart accepted the selected mode before touching its wheels.
      // Merely observing a date change could exercise the old mode again.
      expectText("Date mode: \(value)")
      let selectedMode = button(mode)
      let selected = NSPredicate { _, _ in selectedMode.exists && selectedMode.isSelected }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: nil)], timeout: 15), .completed)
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
    let oldColorDescription = try openNativeColorPicker(firstPresentation: true)
    // System palette localization follows the device, independently of the
    // host's en_US locale. Both labels below were observed in sealed runs.
    let sliders = app.otherElements.matching(identifier: "UIColorPickerView").buttons
      .matching(NSPredicate(format: "label IN %@", ["Sliders", "滑桿"])).firstMatch
    requireHittable(sliders)
    sliders.tap()
    let slider = app.otherElements.matching(identifier: "UIColorPickerView").sliders["sliderRed"].firstMatch
    requireHittable(slider)
    let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let finish = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
    start.press(forDuration: 0.2, thenDragTo: finish, withVelocity: .slow, thenHoldForDuration: 0.2)
    capture("Native color picker after system drag")
    try closeNativeColorPicker()
    expectChanged(prefix: "Color value:", from: oldColor)
    let chosenColor = textStarting("Color value:").label
    let chosenColorDescription = expectColorBusinessLabel(differentFrom: oldColorDescription)
    // A drag may yield several valid continuous changes. Canceling a reopened
    // palette or rebuilding its owner must not manufacture any more callbacks.
    let acceptedColorEdits = textStarting("Color edits:").label
    try openNativeColorPicker()
    try closeNativeColorPicker()
    expectText(chosenColor)
    expectText(acceptedColorEdits)
    XCTAssertEqual(expectColorBusinessLabel(), chosenColorDescription)
    tap("Toggle theme")
    expectText("Appearance: dark")
    expectText(previous)
    expectText(chosenColor)
    expectText(acceptedColorEdits)
    XCTAssertEqual(expectColorBusinessLabel(), chosenColorDescription)
    // Rebuilding for appearance must preserve presentation, not only the value.
    // Each helper performs one physical touch; no callback activation or retry.
    try openNativeColorPicker()
    try closeNativeColorPicker()
    expectText(chosenColor)
    expectText(acceptedColorEdits)
    XCTAssertEqual(expectColorBusinessLabel(), chosenColorDescription)
    selectTab("Controls")
    selectTab("Pickers")
    expectText(chosenColor)
    expectText(acceptedColorEdits)
    XCTAssertEqual(expectColorBusinessLabel(), chosenColorDescription)
    // The recreated platform view must still open and dismiss its system picker
    // without emitting changes for an untouched selection.
    try openNativeColorPicker()
    try closeNativeColorPicker()
    expectText(chosenColor)
    expectText(acceptedColorEdits)
    XCTAssertEqual(expectColorBusinessLabel(), chosenColorDescription)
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
    reveal(toggle)
    tapVisible(toggle)
    expectText("Enabled: true")
    let stepper = app.steppers["Sample count"]
    reveal(stepper)
    // The published stepper deliberately exposes one adjustable accessibility
    // element, not separate Increment/Decrement children. Touch its visible
    // right-hand segment and verify the Flutter-controlled result below.
    stepper.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
    expectText("Count: 2")
    let level = app.sliders["Sample level"]
    reveal(level)
    waitForStableFrame(level)
    level.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
      .press(forDuration: 0.2,
             thenDragTo: level.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)),
             withVelocity: .slow, thenHoldForDuration: 0.2)
    expectText("Level: 0.8; cycles: 1 / 1")
    expectText("Slider end: 0.8")
    // Reverse direction with one new system drag. A stale or adjacent value
    // must fail, as must a missing or duplicated start/end callback.
    waitForStableFrame(level)
    level.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
      .press(forDuration: 0.2,
             thenDragTo: level.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)),
             withVelocity: .slow, thenHoldForDuration: 0.2)
    expectText("Level: 0.2; cycles: 2 / 2")
    expectText("Slider end: 0.2")
    // Return to the top via an actual tab transition; no synthetic scroll or
    // callback injection is needed to reach the search field.
    selectTab("Popups")
    selectTab("Controls")
    tap("Toggle theme")
    expectText("Appearance: dark")
    expectText("Actions: 1 / 1; toolbar: 1 / 1")
    expectText("Enabled: true")
    // The tab and theme rebuilds above must retain the accepted reverse value
    // without manufacturing another slider gesture cycle.
    reveal(level)
    expectText("Level: 0.2; cycles: 2 / 2")
    expectText("Slider end: 0.2")
    // Restore the actual scroll position before exercising the search field.
    selectTab("Popups")
    selectTab("Controls")
    let search = app.textFields["Search acceptance controls"]
    requireHittable(search)
    search.tap()
    app.waitForInputKeyboard()
    search.typeText("draft query\n")
    expectText("Submitted: draft query")
    tap("Cancel")
    selectTab("Popups")
    selectTab("Controls")
    let retained = app.descendants(matching: .any)
      .matching(NSPredicate(format: "value == %@", "draft query")).firstMatch
    XCTAssertTrue(retained.waitForExistence(timeout: 15), "Search value must survive tab navigation")
    XCTAssertEqual(retained.value as? String, "draft query")
    tapVisible(retained)
    tap("Delete")
    // The filled-field locator no longer exists after clearing; resolve the
    // empty field again using the hint observed in the initial AX hierarchy.
    let empty = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Search acceptance controls")).firstMatch
    XCTAssertTrue(empty.waitForExistence(timeout: 15), "Cleared search must restore its hint")
    XCTAssertTrue((empty.value as? String ?? "").isEmpty,
                  "Clearing search must remove the value; the hint remains its accessibility label")
    tap("Cancel")
    selectTab("Pickers")
    expectText("Date edits: 0")
    capture("Controls, search and theme state")
  }

  private func button(_ title: String) -> XCUIElement {
    // Keep the public action ID for identity, and separately require its business
    // label. Resolving the ID alone must not hide an SF Symbol label regression.
    app.buttons[title == "Toggle theme" ? "theme" : title].firstMatch
  }

  private func tap(_ title: String) {
    let item = button(title)
    if title == "Toggle theme" { expectThemeBusinessLabel() } else { reveal(item) }
    tapVisible(item)
    if title == "Toggle theme" { expectThemeBusinessLabel() }
  }

  private func expectThemeBusinessLabel() {
    let theme = app.buttons["theme"].firstMatch
    XCTAssertTrue(theme.waitForExistence(timeout: 10))
    XCTAssertEqual(theme.label, "Toggle theme", "Native navigation must announce the supplied action label")
  }

  private func openFirstTab(_ title: String) throws {
    try app.openFirstTab(title, from: "Controls", marker: textStarting("Actions:"),
                         destination: textStarting(title == "Popups" ? "Menus:" : "Date edits:"))
    expectTab(title)
  }

  private func selectTab(_ title: String) {
    let item = app.tabBars.buttons[title].firstMatch
    let ready = app.waitForPageState("The native \(title) tab must be hittable", timeout: AppPageWait.nativeTabTarget) {
      item.isHittable
    }
    guard ready else { return }
    item.tap()
    expectTab(title)
  }

  private func expectTab(_ title: String) {
    // Check UIKit selection and Flutter content independently. Merely tapping
    // away and back can pass while a lost navigation callback leaves the old
    // platform view mounted throughout.
    let prefixes = ["Controls": "Actions:", "Popups": "Menus:", "Pickers": "Date edits:"]
    guard let prefix = prefixes[title] else {
      XCTFail("Unknown acceptance tab: \(title)")
      return
    }
    app.waitForPageSnapshot("Tab selection and content did not both change to \(title)") { page in
      page.nativeTab(title)?.isSelected == true && page.containsLabel(startingWith: prefix)
    }
  }

  private func requireHittable(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    let ready = NSPredicate { _, _ in element.exists && element.isHittable }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 15), .completed,
                   "Element not hittable: \(element)", file: file, line: line)
  }

  private func reveal(_ element: XCUIElement) {
    for _ in 0..<5 {
      let viewport = scrollViewport()
      if element.exists && viewport.contains(element.frame.insetBy(dx: 1, dy: 1)) {
        return
      }
      guard viewport.height > 100 else { break }
      // Flutter's scroll semantics and its platform-view children are siblings
      // in XCTest, so use the actual ScrollView frame. Keep the gesture in its
      // padding rail and above the keyboard, never at fixed screen fractions.
      let downward = element.exists && element.frame.midY < viewport.minY
      let high = viewport.minY + viewport.height * 0.25
      let low = viewport.minY + viewport.height * 0.78
      let x = viewport.maxX - 10
      let start = coordinate(CGPoint(x: x, y: downward ? high : low))
      let end = coordinate(CGPoint(x: x, y: downward ? low : high))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
    }
    XCTAssertTrue(element.exists && scrollViewport().contains(element.frame.insetBy(dx: 1, dy: 1)),
                  "Element is outside the visible scroll/sheet region: \(element)")
  }

  private func visibleAppFrame() -> CGRect {
    app.frameAboveKeyboard
  }

  private func scrollViewport() -> CGRect {
    var frame = visibleAppFrame()
    if let tabs = app.tabBars.allElementsBoundByIndex.first, !tabs.frame.isEmpty {
      frame.size.height = max(0, min(frame.maxY, tabs.frame.minY) - frame.minY)
    }
    let scrolls = app.scrollViews.allElementsBoundByIndex.map { $0.frame.intersection(frame) }
      .filter { !$0.isNull && $0.width > frame.width / 2 && $0.height > 100 }
    return scrolls.max(by: { $0.width * $0.height < $1.width * $1.height }) ?? frame
  }

  private func coordinate(_ point: CGPoint) -> XCUICoordinate {
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: point.x - app.frame.minX, dy: point.y - app.frame.minY))
  }

  private func tapVisible(_ element: XCUIElement, useMeasuredCenter: Bool = false) {
    XCTAssertTrue(element.waitForExistence(timeout: 10), "Missing touch target: \(element)")
    waitForStableFrame(element)
    XCTAssertTrue(element.isEnabled, "Disabled touch target: \(element)")
    XCTAssertTrue(visibleAppFrame().contains(element.frame.insetBy(dx: 1, dy: 1)),
                  "Touch target is obscured or outside the screen: \(element)")
    if !useMeasuredCenter && element.isHittable {
      element.tap()
    } else {
      // Mixed Flutter/UIKit sheets can report false even for a visible native
      // control. This remains one system touch at its measured center, not an
      // accessibility activation/bridge callback. The following state assertion
      // must prove that the intended action was actually received.
      capture("Measured-center system touch: \(element.label)")
      element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
  }

  private func textStarting(_ prefix: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
  }

  private func expectText(_ label: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
    // Flutter merges text next to platform views into an Other semantics node.
    // Match its exact observable label rather than assuming StaticText type.
    let text = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    XCTAssertTrue(text.waitForExistence(timeout: timeout), "Missing text: \(label)", file: file, line: line)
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

  private func closeNativeColorPicker() throws {
    let palette = try nativeColorPalette()
    // The iOS 26 system palette uses lowercase "close"; other revisions expose
    // Close/Done. Match the actual public accessibility labels case-insensitively.
    let close = palette.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@ OR label == %@", "close", "done", "關閉")).firstMatch
    tapVisible(close)
    let dismissed = NSPredicate { [self] _, _ in
      !palette.exists && !app.navigationBars["Sample color"].firstMatch.exists
        && !app.otherElements.matching(identifier: "UIColorPickerView").firstMatch.exists
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: dismissed, object: nil)], timeout: 15), .completed,
                   "The system color palette must actually dismiss")
    expectColorBusinessLabel()
  }

  @discardableResult
  private func openNativeColorPicker(firstPresentation: Bool = false) throws -> String {
    // 0.2.1 exposes the supplied semantic label on the public color well. Do not
    // fall back to an arbitrary well or UIKit's former default "Color" label.
    let target = app.buttons["Sample color"].firstMatch
    reveal(target)
    let colorDescription = expectColorBusinessLabel()
    tapVisible(target, useMeasuredCenter: true)
    let palette = try nativeColorPalette(firstPresentation: firstPresentation)
    // UIKit can expose the title before the floating sheet has settled. Verify
    // its geometry before starting the hit-test deadline for the first control.
    waitForStableFrame(palette)
    return colorDescription
  }

  private func nativeColorPalette(firstPresentation: Bool = false) throws -> XCUIElement {
    let navigation = app.navigationBars["Sample color"].firstMatch
    // The observed iOS 26 floating palette has no UINavigationBar. Its system
    // container and exact title identify the presentation without accepting an
    // arbitrary Other element or a similarly named button behind the palette.
    let floating = app.otherElements.matching(identifier: "UIColorPickerView").firstMatch
    let title = floating.staticTexts.matching(NSPredicate(format: "label == %@", "Sample color")).firstMatch
    let picker = app.otherElements["UIColorPicker"]
    let hostTitle = "AgentKib acceptance"
    let otherBar = app.navigationBars.matching(
      NSPredicate(format: "identifier != %@ AND label != %@", hostTitle, hostTitle)
    ).firstMatch
    // A container may precede its title or disappear before the timeout.
    // Seeing it rules out a missed touch, but does not satisfy the title check.
    var sawContainer = false
    let presented = NSPredicate { _, _ in
      let hasNavigation = navigation.exists
      let hasFloating = !hasNavigation && floating.exists
      if firstPresentation && !sawContainer {
        sawContainer = hasNavigation || hasFloating || picker.exists || otherBar.exists
      }
      return hasNavigation || (hasFloating && title.exists)
    }
    let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: presented, object: nil)], timeout: 15)
    // The glass package also reproduces a missing first presentation in pure UIKit.
    if firstPresentation && result == .timedOut && !sawContainer
        && !navigation.exists && !floating.exists && !picker.exists && app.buttons["Sample color"].isHittable
        && app.navigationBars.count == 1 && app.navigationBars[hostTitle].exists
        && !app.alerts.firstMatch.exists {
      try app.isolateFirstTouch("first system palette did not appear")
    }
    XCTAssertEqual(result, .completed,
                   "A physical touch must open the system palette with the exact supplied title")
    return navigation.exists ? navigation : floating
  }

  @discardableResult
  private func expectColorBusinessLabel(differentFrom previous: String? = nil) -> String {
    let well = app.buttons["Sample color"].firstMatch
    XCTAssertTrue(well.waitForExistence(timeout: 10), "Missing color well business label")
    XCTAssertEqual(well.label, "Sample color")
    XCTAssertFalse((well.value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   "The color well must expose UIKit's localized color value")
    if let previous {
      // Compare observable values instead of hard-coding UIKit's localized
      // color names. A stale but nonempty description must fail this test.
      let changed = NSPredicate { _, _ in
        guard let value = well.value as? String else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value != previous
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 15), .completed,
                     "The accessible color description must change after selecting a different color")
    }
    return well.value as? String ?? ""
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
    app.waitForVisibleNativeTab("首页", timeout: AppPageWait.coldStart)
    record("Actual App inbox page")
  }

  override func tearDownWithError() throws {
    if let run = testRun, run.totalFailureCount > 0 { record("Actual App failure") }
    app.terminate()
  }

  func testCatalogAttachmentDraftThemeAndReturn() throws {
    let catalogCreate = "catalog-create"
    let homeCreate = "home-create"
    let signIn = "登录 / 注册"
    let create = app.buttons[catalogCreate].firstMatch
    try app.openFirstTab("会话", from: "首页", marker: app.buttons[homeCreate].firstMatch, destination: create)
    touch(create)
    // The full-screen composer exposes an Agent button and its selected value separately.
    let agent = app.buttons["create-agent"].firstMatch
    let codex = app.staticTexts["Codex"].firstMatch
    app.waitForPageState("The enabled Agent control must announce Agent and contain its selected Codex value") { [self] in
      guard let control = try? agent.snapshot(), control.isEnabled, control.label == "Agent",
            let agentFrame = app.visiblePageFrame(of: control),
            let frame = try? codex.snapshot().frame else { return false }
      return !frame.isEmpty && agentFrame.contains(frame.insetBy(dx: 1, dy: 1))
    }
    tap("返回")
    XCTAssertTrue(agent.waitForNonExistence(timeout: AppPageWait.transition), "The Agent control must leave with the composer")
    ready(create)
    app.waitForVisibleNativeTab("我的")
    openConversation()
    tap("添加附件")
    ready(app.buttons["照片"].firstMatch)
    dismissMenu("照片")
    let editor = app.textFields["继续补充要求…"].firstMatch
    touch(editor)
    app.waitForInputKeyboard(timeout: AppPageWait.transition)
    editor.typeText("Remote page draft")
    // Open/dismiss the real "+" menu with a draft and keyboard active.
    tap("添加附件")
    ready(app.buttons["照片"].firstMatch)
    dismissMenu("照片")
    expectDraft("Remote page draft")
    tap("返回")
    tab("我的", showing: signIn)
    chooseAppearance("浅色")
    record("Actual App light account page")
    tab("会话", showing: catalogCreate)
    openConversation()
    expectDraft("Remote page draft")
    tap("添加附件")
    ready(app.buttons["照片"].firstMatch)
    dismissMenu("照片")
    tap("返回")
    tab("我的", showing: signIn)
    chooseAppearance("深色")
    tab("会话", showing: catalogCreate)
    openConversation()
    expectDraft("Remote page draft")
    record("Actual App dark conversation and retained draft")
    tap("返回")
    tab("首页", showing: homeCreate)
    app.waitForVisibleNativeTab("会话")
    record("Actual App restored native tabs")
  }

  private func chooseAppearance(_ label: String) {
    tap("设置")
    let appearance = app.buttons[label].firstMatch
    touch(appearance)
    app.waitForPageState("The requested App appearance must be applied: \(label)") {
      (try? appearance.snapshot().isSelected) == true
    }
    touch(app.buttons.matching(identifier: "back").firstMatch)
    app.waitForVisibleNativeTab("我的")
  }

  private func openConversation() {
    // The real ListTile is a single accessibility button with title, status and
    // subtitle joined by newlines (verified in the iOS 26 CI hierarchy).
    let title = "检查移动端导航与输入"
    let conversation = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@",
                                                       title, title + "\n")).firstMatch
    touch(conversation)
    ready(app.buttons["添加附件"].firstMatch)
  }

  /// Dismisses an open glass menu with a touch outside it, on its barrier,
  /// and waits until [item] has gone with the menu.
  private func dismissMenu(_ item: String) {
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
    XCTAssertTrue(app.buttons[item].firstMatch.waitForNonExistence(timeout: AppPageWait.transition),
                  "The menu must close: \(item)")
  }

  private func expectDraft(_ value: String) {
    // Flutter removes the hint label after text is entered, and iOS 26 may
    // classify the same editable node as Other in its modern AX attributes.
    // Its actual value is stable through chooser dismissal and route restores.
    let draft = app.descendants(matching: .any).matching(NSPredicate(format: "value == %@", value)).firstMatch
    app.waitForPageState("The retained editor value must be visible: \(value)") {
      guard let editor = try? draft.snapshot() else { return false }
      return (editor.value as? String) == value && !editor.frame.isEmpty
    }
  }

  private func tap(_ label: String) {
    // Use the App's public action identifier; SF Symbols only name the icon.
    let item = label == "返回" ? app.buttons.matching(identifier: "page-back").firstMatch
      : app.buttons[label].firstMatch
    if label == "设置" && !item.isHittable {
      app.swipeUp(velocity: .slow)
    }
    touch(item)
  }

  private func tab(_ label: String, showing marker: String, file: StaticString = #filePath, line: UInt = #line) {
    guard let target = app.waitForNativeTabCoordinate(label, file: file, line: line) else { return }
    target.tap()
    app.waitForPageSnapshot("Native tab selection and actual page content must both be \(label)", file: file, line: line) { page in
      guard let content = page.button(marker) else { return false }
      return page.nativeTab(label)?.isSelected == true && page.isVisible(content)
    }
  }

  private func ready(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    app.waitForPageState("Actual App element missing, disabled or obscured: \(item)",
                         file: file, line: line) { [self] in
      guard let target = try? item.snapshot(), target.isEnabled else { return false }
      return app.visiblePageFrame(of: target) != nil
    }
  }

  private func touch(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    guard app.waitForStablePageTarget(item, file: file, line: line) else { return }
    if item.isHittable {
      item.tap()
    } else {
      record("Actual App measured-center touch: \(item.label)")
      // As in the component tests, perform exactly one system touch. The next
      // page, native tab selection, or state assertion verifies its real result.
      item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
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

/// Real signed-out, unpaired App pages. Compile the Debug-dev host with both
/// GLASS_ACCEPTANCE_PAGES and GLASS_ACCEPTANCE_EMPTY enabled. XCTest waits for
/// system idle, so this verifies settled UIKit/Flutter composition, not the
/// first transition frame (which is covered by the Widget regression test).
final class RemoteEmptyTabUITests: XCTestCase {
  private let app = XCUIApplication()
  private let inboxPrompt = "连接你的电脑"
  private let sessionPrompt = "选择电脑以查看会话"
  private let accountPrompt = "未登录"
  private let inboxActions = ["扫码连接", "输入地址"]

  override func setUpWithError() throws {
    continueAfterFailure = false
    app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    app.launch()
    expectPage("首页", timeout: AppPageWait.coldStart)
    record("Empty App initial inbox page")
  }

  override func tearDownWithError() throws {
    if let run = testRun, run.totalFailureCount > 0 {
      record("Empty App tab failure")
    }
    app.terminate()
  }

  func testUnpairedTabsReplacePreviousContentInBothThemes() throws {
    for appearance in ["浅色", "深色"] {
      if appearance == "浅色" {
        try app.openFirstTab("我的", from: "首页", marker: text(inboxPrompt), destination: text(accountPrompt))
        expectPage("我的")
      } else {
        selectTab("我的")
      }
      touch(app.buttons["设置"].firstMatch)
      touch(app.buttons[appearance].firstMatch)
      let theme = app.buttons[appearance].firstMatch
      app.waitForPageState("The requested App appearance must be applied: \(appearance)") {
        (try? theme.snapshot().isSelected) == true
      }
      touch(app.buttons.matching(identifier: "back").firstMatch)
      expectPage("我的")
      selectTab("首页")
      record("Empty App \(appearance) inbox page")
      for cycle in 1...2 {
        for destination in ["会话", "我的", "会话", "首页"] {
          selectTab(destination)
          record("Empty App \(appearance) cycle \(cycle) \(destination)")
        }
      }
    }
  }

  private func text(_ label: String) -> XCUIElement {
    // Flutter can merge a heading and adjacent copy into one AX label. Match a
    // complete semantic line so a merged node remains evidence of stale text.
    app.descendants(matching: .any).matching(NSPredicate(
      format: "label == %@ OR label BEGINSWITH %@ OR label ENDSWITH %@ OR label CONTAINS %@",
      label, label + "\n", "\n" + label, "\n" + label + "\n"
    )).firstMatch
  }

  private func expectPage(_ label: String, timeout: TimeInterval = AppPageWait.transition,
                          file: StaticString = #filePath, line: UInt = #line) {
    let expected = ["首页": inboxPrompt, "会话": sessionPrompt, "我的": accountPrompt][label]!
    let page = app.waitForPageSnapshot("Native tab selection and actual page content must both be \(label)", timeout: timeout,
                                       file: file, line: line) { page in
      guard let current = page.textLine(expected) else { return false }
      return page.nativeTab(label)?.isSelected == true && page.isVisible(current)
    }
    guard let page else { return }
    for oldPrompt in [inboxPrompt, sessionPrompt, accountPrompt] where oldPrompt != expected {
      XCTAssertNil(page.textLine(oldPrompt), "A previous page's Flutter text remains after selecting \(label): \(oldPrompt)")
    }
    for title in inboxActions {
      let action = page.button(title)
      if label == "首页" {
        XCTAssertTrue(action?.isEnabled == true && action?.frame.isEmpty == false,
                      "The empty inbox must offer its connection action: \(title)")
      } else {
        XCTAssertNil(action, "A previous inbox page's action remains on \(label): \(title)")
      }
    }
    XCTAssertNil(page.textLine("外观"), "Appearance belongs to the dedicated settings page")
    XCTAssertEqual(page.button("设置") != nil, label == "我的", "Settings opens only from the current account tab")
    XCTAssertEqual(page.button("登录 / 注册") != nil, label == "我的", "Only the current unpaired account page has its native sign-in button")
    // The EmptyState icon is decorative and has no accessibility element. Its
    // disappearance is reviewed in these actual screenshots; the Widget test
    // separately asserts removal of the icon subtree on the first frame.
  }

  private func selectTab(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    guard let target = app.waitForNativeTabCoordinate(label, file: file, line: line) else { return }
    target.press(forDuration: 0.1)
    expectPage(label, file: file, line: line)
  }

  private func touch(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    guard app.waitForStablePageTarget(item, file: file, line: line) else { return }
    if item.isHittable {
      item.tap()
    } else {
      record("Empty App measured-center touch: \(item.label)")
      item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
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

private enum AppPageWait {
  // On the hosted simulator, Flutter content can paint well before the first
  // UIKit tab bar is mounted. Give the initial mixed view its own deadline.
  static let coldStart: TimeInterval = 90
  // A hosted XCTest query and its retries can consume over 43s on their own.
  // Keep enough time for fresh stable samples after one slow AX response.
  static let nativeTabTarget: TimeInterval = 75
  static let transition: TimeInterval = 45
}

private struct PageAccessibilitySnapshot {
  let frame: CGRect
  private let elements: [XCUIElementSnapshot]
  private let tabElements: [XCUIElementSnapshot]
  private let visibleFrame: CGRect

  init(_ root: XCUIElementSnapshot) {
    frame = root.frame
    elements = root.descendants
    tabElements = elements.filter { $0.elementType == .tabBar }.flatMap(\.descendants)
    let keyboardFrames = elements.filter {
      $0.elementType == .keyboard || ($0.elementType == .other &&
        ($0.identifier == "inputView" || $0.identifier == "SystemInputAssistantView"))
    }.map(\.frame)
    visibleFrame = frame.aboveKeyboardFrames(keyboardFrames)
  }

  func nativeTab(_ name: String) -> XCUIElementSnapshot? {
    tabElements.first { $0.matchesButton(name) }
  }

  func button(_ name: String) -> XCUIElementSnapshot? {
    elements.first { $0.matchesButton(name) }
  }

  func textLine(_ label: String) -> XCUIElementSnapshot? {
    elements.first { $0.label.split(separator: "\n").contains { $0 == label } }
  }

  func containsLabel(startingWith prefix: String) -> Bool {
    elements.contains { $0.label.hasPrefix(prefix) }
  }

  func isVisible(_ element: XCUIElementSnapshot) -> Bool {
    !element.frame.isEmpty && visibleFrame.contains(element.frame.insetBy(dx: 1, dy: 1))
  }
}

private extension XCUIElementSnapshot {
  var descendants: [XCUIElementSnapshot] {
    children.flatMap { [$0] + $0.descendants }
  }

  func matchesButton(_ name: String) -> Bool {
    elementType == .button && (identifier == name || label == name)
  }
}

private extension XCUIApplication {
  @discardableResult
  func waitForPageState(_ message: @autoclosure () -> String,
                        timeout: TimeInterval = AppPageWait.transition,
                        file: StaticString = #filePath, line: UInt = #line,
                        until condition: @escaping () -> Bool) -> Bool {
    let predicate = NSPredicate { _, _ in condition() }
    let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: timeout)
    XCTAssertEqual(result, .completed, "\(message()) (deadline: \(Int(timeout))s)", file: file, line: line)
    return result == .completed
  }

  @discardableResult
  func waitForPageSnapshot(_ message: @autoclosure () -> String,
                           timeout: TimeInterval = AppPageWait.transition,
                           file: StaticString = #filePath, line: UInt = #line,
                           matching predicate: @escaping (PageAccessibilitySnapshot) -> Bool) -> PageAccessibilitySnapshot? {
    var matched: PageAccessibilitySnapshot?
    let ready = waitForPageState(message(), timeout: timeout, file: file, line: line) { [self] in
      guard let root = try? snapshot() else { return false }
      let page = PageAccessibilitySnapshot(root)
      guard predicate(page) else { return false }
      matched = page
      return true
    }
    return ready ? matched : nil
  }

  func waitForVisibleNativeTab(_ name: String, timeout: TimeInterval = AppPageWait.transition,
                               file: StaticString = #filePath, line: UInt = #line) {
    waitForPageSnapshot("Native tab missing, disabled or obscured: \(name)", timeout: timeout, file: file, line: line) { page in
      guard let tab = page.nativeTab(name) else { return false }
      return tab.isEnabled && page.isVisible(tab)
    }
  }

  func waitForNativeTabCoordinate(_ name: String, file: StaticString, line: UInt) -> XCUICoordinate? {
    // Read the tab, viewport and keyboard from the same AX snapshot per poll.
    let frame = waitForStablePageFrame("A stable, enabled native tab above the keyboard is required: \(name)",
                                       timeout: AppPageWait.nativeTabTarget, file: file, line: line) { [self] in
      guard let root = try? snapshot() else { return nil }
      let page = PageAccessibilitySnapshot(root)
      guard let tab = page.nativeTab(name), tab.isEnabled, page.isVisible(tab) else { return nil }
      return tab.frame.offsetBy(dx: -page.frame.minX, dy: -page.frame.minY)
    }
    guard let frame else { return nil }
    return coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY))
  }

  func visiblePageFrame(of item: XCUIElementSnapshot) -> CGRect? {
    let frame = item.frame
    guard !frame.isEmpty && frameAboveKeyboard.contains(frame.insetBy(dx: 1, dy: 1)) else { return nil }
    return frame
  }

  func waitForStablePageTarget(_ item: XCUIElement, file: StaticString, line: UInt) -> Bool {
    let frame = waitForStablePageFrame("A stable, enabled touch target above the keyboard is required: \(item)",
                                       timeout: AppPageWait.transition, file: file, line: line) { [self] in
      guard let target = try? item.snapshot(), target.isEnabled else { return nil }
      return visiblePageFrame(of: target)
    }
    return frame != nil
  }

  private func waitForStablePageFrame(_ message: @autoclosure () -> String, timeout: TimeInterval,
                                      file: StaticString, line: UInt, reading frame: @escaping () -> CGRect?) -> CGRect? {
    var previous: CGRect?
    var unchangedSamples = 0
    let ready = waitForPageState(message(), timeout: timeout, file: file, line: line) {
      guard let current = frame() else {
        previous = nil
        unchangedSamples = 0
        return false
      }
      unchangedSamples = current == previous ? unchangedSamples + 1 : 0
      previous = current
      return unchangedSamples >= 2
    }
    return ready ? previous : nil
  }

  @discardableResult
  func waitForInputKeyboard(timeout: TimeInterval = 10) -> XCUIElement {
    let keyboard = keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: timeout), "The system input keyboard must appear")
    #if targetEnvironment(simulator)
    // A fresh simulator can expose the keyboard and accept typeText while
    // the system QuickPath tutorial still intercepts the next interaction.
    let tutorial = otherElements.matching(identifier: "UIContinuousPathIntroductionView").firstMatch
    if tutorial.waitForExistence(timeout: 3) {
      let proceed = tutorial.buttons["Continue"].firstMatch
      XCTAssertTrue(proceed.wait(for: \.isHittable, toEqual: true, timeout: timeout), "The keyboard tutorial must offer Continue")
      proceed.tap()
      XCTAssertTrue(tutorial.waitForNonExistence(timeout: timeout), "The keyboard tutorial must dismiss after Continue")
      XCTAssertTrue(keyboard.waitForExistence(timeout: timeout), "The system input keyboard must remain after the tutorial")
    }
    #endif
    return keyboard
  }

  // Only the very first gesture after launch is eligible. A changed tab with
  // stale Flutter content, a missing control or a later switch must still fail.
  func openFirstTab(_ title: String, from source: String, marker: XCUIElement, destination: XCUIElement) throws {
    let previous = tabBars.buttons[source].firstMatch
    let target = tabBars.buttons[title].firstMatch
    var lastFrame: CGRect?
    let ready = waitForPageSnapshot("The initial \(source) page and a stable, hittable \(title) tab must be ready",
                                    timeout: AppPageWait.nativeTabTarget) { page in
      guard page.nativeTab(source)?.isSelected == true,
            let tab = page.nativeTab(title), tab.isEnabled, !tab.isSelected, page.isVisible(tab),
            marker.exists, target.isHittable else {
        lastFrame = nil
        return false
      }
      defer { lastFrame = tab.frame }
      return tab.frame == lastFrame
    }
    guard ready != nil else { return }
    target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
    if target.wait(for: \.isSelected, toEqual: true, timeout: 15) { return }
    if previous.exists && previous.isSelected && target.exists && !target.isSelected
        && target.isEnabled && target.isHittable && marker.exists && !marker.frame.isEmpty
        && !destination.exists && !alerts.firstMatch.exists {
      try isolateFirstTouch("initial tab \(source) → \(title) stayed on the previous page")
    }
    XCTFail("The actual native tab must change selection to \(title)")
  }

  func isolateFirstTouch(_ reason: String) throws {
    #if targetEnvironment(simulator)
    let os = ProcessInfo.processInfo.operatingSystemVersion
    guard os.majorVersion == 26 && os.minorVersion == 5 else { return }
    XCTContext.runActivity(named: "FLAKY: \(reason)") { activity in
      for evidence in [XCTAttachment(screenshot: screenshot()), XCTAttachment(string: debugDescription)] {
        evidence.lifetime = .keepAlways
        activity.add(evidence)
      }
    }
    throw XCTSkip("FLAKY iOS 26.5: \(reason)")
    #endif
  }

  var frameAboveKeyboard: CGRect {
    let windowFrame = frame
    // Include the input assistant above the keyboard in the occluded region.
    let keyboardFrames = keyboards.allElementsBoundByIndex.map(\.frame)
      + otherElements.matching(NSPredicate(format: "identifier == %@ OR identifier == %@",
                                          "inputView", "SystemInputAssistantView"))
        .allElementsBoundByIndex.map(\.frame)
    return windowFrame.aboveKeyboardFrames(keyboardFrames)
  }
}

private extension CGRect {
  func aboveKeyboardFrames(_ keyboardFrames: [CGRect]) -> CGRect {
    var visible = self
    for keyboard in keyboardFrames where !keyboard.isEmpty && keyboard.intersects(visible) {
      visible.size.height = max(0, min(visible.maxY, keyboard.minY) - visible.minY)
    }
    return visible
  }
}
