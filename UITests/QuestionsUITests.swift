import AppKit
import XCTest

/// Drives the Questions pane in the running app. A debug build reads request files from the folder
/// `UNITERM_TEST_QUESTIONS_DIR` names, and opens each form through the window layer's own entry for
/// a script's form, so the placement, the focus, and the badge are the real ones. A test writes a
/// file, the app opens the form, and the form's outcome comes back in a file beside it.
/// `QuestionsWireUITests` drives the same pane from a script through the wire.
///
/// Each test proves a contract that only AppKit's key routing, real controls, and the window
/// server show: where the keyboard goes, which key reaches which button, and how the pane looks.
/// The package tests prove the model beneath them.
@MainActor
final class QuestionsUITests: UnitermUITestCase {
  private var requests: URL { URL(fileURLWithPath: scratch + "-questions", isDirectory: true) }
  private var sequence = 0

  // MARK: Helpers

  private func launchQuestions(
    environment: [String: String] = [:], arguments: [String] = [], settings: [String: String] = [:]
  ) -> XCUIApplication {
    let folder = requests

    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let app = launchApp(
      environment: environment.merging(["UNITERM_TEST_QUESTIONS_DIR": folder.path]) { $1 },
      arguments: arguments, settings: settings)

    XCTAssertTrue(mainWindow(in: app).appears(timeout: 10))
    _ = waitForTerminal(in: app)

    return app
  }

  private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    mainWindow(in: app).descendants(matching: .any)[identifier]
  }

  /// Waits until the element named `identifier` holds the keyboard.
  private func waitForFocus(on identifier: String, in app: XCUIApplication) -> Bool {
    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch

    return pollUntil(timeout: 5) { focused.exists && focused.identifier == identifier }
  }

  /// Asks a form as a requester. Returns the name of the request, which finds its outcome.
  @discardableResult
  private func ask(
    _ spec: String, requester: String = "build", name: String = "Build script",
    pane: String? = "Pane 1"
  ) throws -> String {
    sequence += 1

    let base = "request-\(sequence)"
    let paneField = pane.map { #", "pane": "\#($0)""# } ?? ""

    try send(
      #"{"requester": "\#(requester)", "name": "\#(name)"\#(paneField), "spec": \#(spec)}"#,
      as: base)

    return base
  }

  private func command(_ command: String, requester: String) throws {
    sequence += 1

    try send(
      #"{"command": "\#(command)", "requester": "\#(requester)"}"#, as: "command-\(sequence)")
  }

  private func send(_ json: String, as base: String) throws {
    try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
    try Data(json.utf8).write(
      to: requests.appendingPathComponent(base + ".json"), options: .atomic)
  }

  /// What the app did with a request: `opened`, `reused`, or why it was refused.
  private func opening(of base: String) -> String? {
    pollFile(base + ".opened") { String(decoding: $0, as: UTF8.self) }
  }

  /// The outcome a script would receive, once the form resolves.
  private func outcome(of base: String, timeout: TimeInterval = 15) -> [String: Any]? {
    pollFile(base + ".outcome.json", timeout: timeout) {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    } ?? nil
  }

  private func noOutcome(of base: String) -> Bool {
    Thread.sleep(forTimeInterval: 0.6)

    return !FileManager.default.fileExists(
      atPath: requests.appendingPathComponent(base + ".outcome.json").path)
  }

  private func pollFile<T>(_ name: String, timeout: TimeInterval = 15, _ read: (Data) -> T) -> T? {
    let url = requests.appendingPathComponent(name)
    var found: T?

    _ = pollUntil(timeout: timeout) {
      guard let data = try? Data(contentsOf: url), !data.isEmpty else { return false }

      found = read(data)

      return true
    }

    return found
  }

  /// Attaches a screenshot of the uniterm window element only, never the screen. A window
  /// screenshot shows whatever is on screen over the window's rectangle, so the app must be in front
  /// first. When it cannot be brought forward, the test fails and attaches nothing, rather than
  /// attach pixels that belong to other applications.
  private func attachWindow(named name: String, in app: XCUIApplication) {
    guard waitForForeground(app, activating: true) else {
      XCTFail("uniterm was not frontmost, so no screenshot was taken: \(name)")
      return
    }

    let attachment = XCTAttachment(screenshot: mainWindow(in: app).screenshot())

    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func answers(_ outcome: [String: Any]?) -> [String: Any] {
    outcome?["answers"] as? [String: Any] ?? [:]
  }

  private let deploy = """
    {"title": "Deploy settings", "items": [
      {"block": "notice", "level": "warning", "text": "This deploys to production."},
      {"id": "region", "text": "Which region?", "detail": "Pick where the build goes.",
       "type": "choice", "choices": [{"value": "us-east"}, {"value": "eu-west"}], "other": true, "required": true},
      {"id": "replicas", "text": "How many replicas?", "type": "integer", "default": 3,
       "validate": {"minimum": 1, "maximum": 20}},
      {"id": "notes", "text": "Anything else?", "type": "text", "multiline": true,
       "placeholder": "Notes for the team", "validate": {"maxLength": 500}}],
     "actions": [
      {"id": "deploy", "label": "Deploy", "role": "primary"},
      {"id": "skip", "label": "Skip", "validates": false},
      {"id": "cancel", "role": "cancel"}]}
    """

  private let branch = """
    {"title": "New branch", "items": [
      {"id": "name", "text": "Branch name?", "type": "string", "required": true,
       "placeholder": "feature/thing", "validate": {"pattern": "^[a-z0-9/-]+$"}}]}
    """

  // MARK: The pane and its chrome

  /// Catches a bar that shows for one form, a blank strip where it was, and chrome that is missing
  /// the requester. One form shows no tab bar, and the header says who asks and from where. The
  /// question numbers, the notice, and the buttons are there. A second form brings the bar, and
  /// the form moves down by exactly the bar's height, so none of that height was left behind.
  func testOneFormShowsNoTabBarAndNoBlankStripTheRequesterHeaderAndItsNumberedQuestions() throws {
    let app = launchQuestions()
    let request = try ask(deploy, name: "Deploy script")

    XCTAssertEqual(opening(of: request), "opened")

    let header = element("questions-requester-name", in: app)

    XCTAssertTrue(header.appears(timeout: 10), "the form never opened")
    XCTAssertFalse(element("tab-0", in: app).exists, "a single form showed the tab bar")

    let alone = header.frame.minY

    XCTAssertEqual(
      element("questions-requester-name", in: app).value as? String, "Deploy script")
    XCTAssertEqual(
      element("questions-requester-pane", in: app).value as? String, "Asked from Pane 1")
    XCTAssertEqual(
      element("questions-form-title", in: app).value as? String, "Deploy settings")
    XCTAssertEqual(
      element("question-region-caption", in: app).value as? String,
      "Question 1 of 3 \u{00B7} Required")
    XCTAssertEqual(
      element("question-notes-caption", in: app).value as? String,
      "Question 3 of 3 \u{00B7} Optional")
    XCTAssertEqual(
      element("question-region-detail", in: app).value as? String, "Pick where the build goes.")
    XCTAssertTrue(element("form-block-0", in: app).exists, "the notice is missing")
    XCTAssertTrue(element("form-button-deploy", in: app).exists)
    XCTAssertTrue(element("form-button-cancel", in: app).exists)

    try ask(branch, requester: "other", name: "Second script", pane: nil)

    XCTAssertTrue(element("tab-1", in: app).appears(timeout: 10), "two forms showed no bar")
    XCTAssertEqual(element("tab-0", in: app).label, "Deploy script")
    XCTAssertEqual(
      element("questions-requester-name", in: app).frame.minY - alone, 28, accuracy: 1,
      "the bar's height is not what separates one form from two")
  }

  /// Catches the pane in light with unreadable chrome. The screenshots are for the user's look at
  /// the layout and the header's contrast with a permission prompt.
  func testThePaneInLight() throws {
    try capturePane(in: "light")
  }

  /// As `testThePaneInLight`, in dark.
  func testThePaneInDark() throws {
    try capturePane(in: "dark")
  }

  /// Each appearance is its own test and launch, so no other window covers the pane when it is
  /// captured, and no earlier layout adds a second Questions pane.
  private func capturePane(in mode: String) throws {
    let app = launchQuestions(settings: ["appearance": mode])

    try ask(deploy, requester: "deploy", name: "Deploy script")

    XCTAssertTrue(element("question-region-choice-0", in: app).appears(timeout: 10))
    Thread.sleep(forTimeInterval: 0.5)
    keepForReview(mainWindow(in: app), check: Self.paneLookCheck, name: "\(mode)-one-form")

    try ask(branch, requester: "other", name: "Terminal session in Pane 2", pane: nil)

    XCTAssertTrue(element("tab-1", in: app).appears(timeout: 10))
    Thread.sleep(forTimeInterval: 0.5)
    keepForReview(mainWindow(in: app), check: Self.paneLookCheck, name: "\(mode)-two-forms")
  }

  private static let paneLookCheck = "uterm-022-m5-questions-pane-look"

  /// Catches a Save Screenshot As that writes no file for a Questions pane, a PNG that is not the
  /// form's size, and one that is one flat color. With one form the pane shows no tab bar, so the
  /// form fills the pane and the PNG is the pane's size.
  ///
  /// It cannot prove the PNG shows the typed answer. A person reads that in the screenshot review.
  func testSaveScreenshotAsWritesAPNGOfTheForm() throws {
    let target = URL(fileURLWithPath: scratch + "-form.png")

    addTeardownBlock { try? FileManager.default.removeItem(at: target) }

    let app = launchQuestions()

    try ask(branch)

    let field = element("question-name", in: app)

    XCTAssertTrue(field.appears(timeout: 10))
    app.typeText("main")
    XCTAssertTrue(waitFor(field, timeout: 5) { $0 == "main" }, "typing never reached the form")
    XCTAssertFalse(element("tab-0", in: app).exists, "a single form showed the tab bar")

    try saveFocusedTabScreenshot(to: target, in: app, window: mainWindow(in: app))
    try expectSavedScreenshot(
      at: target, toCover: element("questions-applet", in: app), in: mainWindow(in: app))
  }

  /// Catches a form whose fields do not take keys at once. The form opens, and typing reaches the
  /// first field with no click, which "Focus when a form arrives" settles.
  func testANewFormTakesKeysAtOnce() throws {
    let app = launchQuestions()

    try ask(branch)

    let field = element("question-name", in: app)

    XCTAssertTrue(field.appears(timeout: 10))

    app.typeText("main")

    XCTAssertTrue(waitFor(field, timeout: 5) { $0 == "main" }, "typing never reached the form")
  }

  // MARK: Screenshots for review

  private static let looksCheck = "form-choices-and-new-types"

  /// Catches choice details, a `multi` with `other`, or an email, URL, date, or date-time question
  /// that no longer reaches its state on screen. It judges nothing about the look. A person reads
  /// that in the screenshots it keeps under the review id `form-choices-and-new-types`, each named
  /// for its appearance and one of `choice-details`, `popup-open`, `multi-other`, `multi-long`,
  /// `address-errors`, `url-notice`, `dates`, and `resolved`.
  ///
  /// Each appearance is one launch with its forms asked one after another in one tab.
  func testChoicesAndNewTypesForReviewInLight() throws {
    try keepLooks(in: "light")
  }

  /// As `testChoicesAndNewTypesForReviewInLight`, in dark.
  func testChoicesAndNewTypesForReviewInDark() throws {
    try keepLooks(in: "dark")
  }

  private func keepLooks(in mode: String) throws {
    let app = launchDatedQuestions(settings: ["appearance": mode])

    try keepChoiceLooks(in: app, mode: mode)
    try keepAddressLooks(in: app, mode: mode)
    try keepDateLooks(in: app, mode: mode)
    try keepResolvedLooks(in: app, mode: mode)
  }

  private func keep(
    _ state: String, of shown: XCUIElement? = nil, in app: XCUIApplication, mode: String
  ) {
    let name = "\(mode)-\(state)"

    guard waitForForeground(app, activating: true) else {
      XCTFail("uniterm was not frontmost, so no screenshot was taken: \(name)")
      return
    }

    keepForReview(shown ?? mainWindow(in: app), check: Self.looksCheck, name: name)
  }

  /// Waits for each named element, so no screenshot is taken of a form that is still arriving.
  private func expect(_ identifiers: [String], in app: XCUIApplication) {
    for identifier in identifiers {
      XCTAssertTrue(element(identifier, in: app).appears(timeout: 10), "\(identifier) never showed")
    }
  }

  private func cancelForm(_ request: String, in app: XCUIApplication) {
    element("form-button-cancel", in: app).click()

    XCTAssertEqual(outcome(of: request)?["outcome"] as? String, "cancelled")
  }

  /// A `choice` or `multi` entry's JSON.
  private func entry(_ value: String, _ label: String, _ detail: String) -> String {
    #"{"value": "\#(value)", "label": "\#(label)", "detail": "\#(detail)"}"#
  }

  private func keepChoiceLooks(in app: XCUIApplication, mode: String) throws {
    let regions = [
      entry("us", "US East", "Closest to most of the current users."),
      entry("eu", "EU West", "Keeps the data inside the European Union."),
      #"{"value": "ap", "label": "Asia Pacific"}"#,
    ].joined(separator: ", ")
    let sizes = [
      entry("xs", "Tiny", "A shared core, for trying things out."),
      entry("s", "Small", "One core."),
      entry("m", "Medium", "Two cores."),
      entry("l", "Large", "Four cores."),
      entry("xl", "Very large", "Eight cores, billed by the hour."),
      entry("xxl", "Huge", "Sixteen cores."),
    ].joined(separator: ", ")

    let single = try ask(
      """
      {"title": "Choices with details", "items": [
        {"id": "where", "text": "Which region?", "type": "choice", "choices": [\(regions)],
         "default": "eu"},
        {"id": "size", "text": "Which size?", "type": "choice", "choices": [\(sizes)],
         "default": "m"}]}
      """)

    expect(["question-where-choice-0", "question-size", "question-size-choice-detail"], in: app)
    XCTAssertEqual(
      element("question-size-choice-detail", in: app).value as? String, "Two cores.")
    keep("choice-details", in: app, mode: mode)

    element("question-size", in: app).click()

    let picked = app.menuItems["Medium, Two cores."]
    let menu = app.menus.containing(.menuItem, identifier: "Medium, Two cores.").firstMatch

    XCTAssertTrue(picked.appears(timeout: 5), "the pop-up never opened")
    XCTAssertTrue(pollUntil(timeout: 5) { !menu.frame.isEmpty }, "the menu has no frame")
    keep("popup-open", of: menu, in: app, mode: mode)

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(picked.disappears(timeout: 5), "Escape left the menu open")
    cancelForm(single, in: app)

    let tools = [
      entry("a", "Linter", "Reads every file the change touches."),
      entry("b", "Formatter", "Rewrites files in place."),
      entry("c", "Tests", "Runs the package tests."),
    ].joined(separator: ", ")

    let few = try ask(
      """
      {"title": "Several, with your own", "items": [
        {"id": "tools", "text": "Which steps should run?", "type": "multi", "choices": [\(tools)],
         "other": true, "default": ["a", {"other": "Zulu"}]}]}
      """)

    expect(["question-tools-choice-other", "question-tools-other"], in: app)
    XCTAssertEqual(element("question-tools-other", in: app).value as? String, "Zulu")
    keep("multi-other", in: app, mode: mode)
    cancelForm(few, in: app)

    let services = (1...10).map {
      entry("s\($0)", "Service \($0)", "What service \($0) does, in a line under its name.")
    }.joined(separator: ", ")

    let many = try ask(
      """
      {"title": "A long list", "items": [
        {"id": "services", "text": "Which services?", "type": "multi", "choices": [\(services)],
         "other": true}]}
      """)

    expect(["question-services-choice-0", "question-services-choice-other"], in: app)
    keep("multi-long", in: app, mode: mode)
    cancelForm(many, in: app)
  }

  private func keepAddressLooks(in app: XCUIApplication, mode: String) throws {
    let refused = try ask(
      """
      {"title": "Addresses", "items": [
        {"id": "email", "text": "Email address?", "type": "email"},
        {"id": "homepage", "text": "Homepage?", "type": "url"}]}
      """)

    expect(["question-email", "question-homepage"], in: app)
    XCTAssertTrue(waitForFocus(on: "question-email", in: app), "the form never took the keyboard")

    app.typeText("ada@")
    app.typeKey(.tab, modifierFlags: [])
    app.typeText("example.com/doc")
    app.typeKey(.tab, modifierFlags: [])

    expect(["question-email-error", "question-homepage-error"], in: app)
    keep("address-errors", in: app, mode: mode)
    cancelForm(refused, in: app)

    let start = "https://example.com/"
    let address = start + String(repeating: "a", count: 4000 - start.utf8.count)

    let long = try ask(
      """
      {"title": "A long address", "items": [
        {"id": "long", "text": "Callback address?", "type": "url", "default": "\(address)"}]}
      """)

    expect(["question-long"], in: app)
    XCTAssertTrue(waitForFocus(on: "question-long", in: app), "the form never took the keyboard")

    // The text system's own kill and yank grow the field without touching any pasteboard. Eight
    // yanks make 32000 bytes, and the ninth would pass the field's 32 KiB, so it is refused.
    app.typeKey("a", modifierFlags: .control)
    app.typeKey("k", modifierFlags: .control)

    for _ in 1...9 {
      app.typeKey("y", modifierFlags: .control)
    }

    let notice = element("question-long-notice", in: app)

    XCTAssertTrue(notice.appears(timeout: 10), "no edit was refused")
    XCTAssertEqual((element("question-long", in: app).value as? String)?.utf8.count, 32000)
    keep("url-notice", in: app, mode: mode)
    cancelForm(long, in: app)
  }

  private func keepDateLooks(in app: XCUIApplication, mode: String) throws {
    let dated = try ask(
      """
      {"title": "Dates", "items": [
        {"id": "start", "text": "Start date?", "type": "date", "default": "2026-06-15"},
        {"id": "launch", "text": "Launch time?", "type": "date-time",
         "default": "2026-07-04T19:30:00Z"},
        {"id": "end", "text": "End date?", "type": "date"},
        {"id": "review", "text": "Review time?", "type": "date-time"}]}
      """)

    expect(
      [
        "question-start-clear", "question-launch-clear", "question-end-state",
        "question-end-set", "question-review-state", "question-review-set",
      ], in: app)
    keep("dates", in: app, mode: mode)
    cancelForm(dated, in: app)
  }

  private func keepResolvedLooks(in app: XCUIApplication, mode: String) throws {
    let answered = try ask(
      """
      {"title": "Answered", "items": [
        {"id": "plan", "text": "Which plan?", "type": "choice",
         "choices": [{"value": "p1", "label": "Monthly"}, {"value": "p2", "label": "Yearly"}],
         "default": "p2"},
        {"id": "extras", "text": "Which extras?", "type": "multi",
         "choices": [{"value": "x1", "label": "Backups"}, {"value": "x2", "label": "Alerts"}],
         "other": true, "default": ["x1", {"other": "Zulu"}]},
        {"id": "from", "text": "Starting?", "type": "date", "default": "2026-06-15"},
        {"id": "call", "text": "Call at?", "type": "date-time",
         "default": "2026-07-04T19:30:00Z"}]}
      """)

    expect(["question-plan-choice-0", "question-from", "question-call"], in: app)
    element("form-button-ok", in: app).click()

    XCTAssertEqual(outcome(of: answered)?["action"] as? String, "ok")
    expect(["questions-outcome"], in: app)

    let shown = mainWindow(in: app).staticTexts.matching(
      NSPredicate(format: "value == %@", "Jun 15, 2026"))

    XCTAssertTrue(shown.firstMatch.appears(timeout: 5), "the tab did not show the date")
    keep("resolved", in: app, mode: mode)
  }

  // MARK: Answers

  /// Catches an answer type that renders wrong or returns the wrong shape. Three forms in one tab
  /// cover every type except a chosen file, and each outcome is the shape the type table gives. The
  /// file question only has to draw and answer null while nothing is chosen. A chosen file's answer
  /// is proven by `FieldWidgetTests`, since the open panel runs in another process and a test
  /// cannot type into it reliably.
  func testEveryAnswerTypeReturnsItsShape() throws {
    let app = launchQuestions()

    let texts = try ask(
      """
      {"items": [
        {"block": "paragraph", "text": "Plain text only."},
        {"block": "list", "items": ["one", "two"]},
        {"id": "name", "text": "Name?", "type": "string"},
        {"id": "bio", "text": "Bio?", "type": "text", "multiline": true},
        {"id": "count", "text": "Count?", "type": "integer"},
        {"id": "ratio", "text": "Ratio?", "type": "number"}]}
      """)

    XCTAssertTrue(element("question-name", in: app).appears(timeout: 10))

    // The form takes the keyboard a moment after its fields appear. This test is about the answers,
    // and `testANewFormTakesKeysAtOnce` owns how soon keys arrive.
    XCTAssertTrue(waitForFocus(on: "question-name", in: app), "the form never took the keyboard")

    // Tab moves between the fields. The ratio field starts below the form's visible part, and a click
    // on it can land before the scroll that brings it into view does. Its keys then go to the count
    // field, and the button stays disabled. Tab reaches the field however the form is scrolled.
    app.typeText("Ada")
    app.typeKey(.tab, modifierFlags: [])
    app.typeText("a")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("b")
    app.typeKey(.tab, modifierFlags: [])
    app.typeText("7")
    app.typeKey(.tab, modifierFlags: [])
    app.typeText("-0.5")

    element("form-button-ok", in: app).click()

    let first = answers(outcome(of: texts))

    XCTAssertEqual(first["name"] as? String, "Ada")
    XCTAssertEqual(first["bio"] as? String, "a\nb")
    XCTAssertEqual(first["count"] as? Int, 7)
    XCTAssertEqual(first["ratio"] as? Double, -0.5)

    let choices = try ask(
      """
      {"items": [
        {"id": "flag", "text": "Flag?", "type": "boolean", "default": false},
        {"id": "maybe", "text": "Maybe?", "type": "boolean"},
        {"id": "region", "text": "Region?", "type": "choice", "choices": [{"value": "us"}, {"value": "eu"}]},
        {"id": "size", "text": "Size?", "type": "choice",
         "choices": [{"value": "a"}, {"value": "b"}, {"value": "c"}, {"value": "d"}, {"value": "e"}, {"value": "f"}]}]}
      """)

    XCTAssertEqual(opening(of: choices), "reused")
    XCTAssertTrue(element("question-flag", in: app).appears(timeout: 10))

    element("question-flag", in: app).click()
    element("question-region-choice-1", in: app).click()
    element("question-size", in: app).click()
    app.menuItems["c"].click()

    XCTAssertEqual(element("question-maybe", in: app).value as? Int, 2)

    element("form-button-ok", in: app).click()

    let second = answers(outcome(of: choices))

    XCTAssertEqual(second["flag"] as? Bool, true)
    XCTAssertTrue(second["maybe"] is NSNull)
    XCTAssertEqual(second["region"] as? String, "eu")
    XCTAssertEqual(second["size"] as? String, "c")

    let rest = try ask(
      """
      {"items": [
        {"id": "tags", "text": "Tags?", "type": "multi", "choices": [{"value": "x"}, {"value": "y"}, {"value": "z"}]},
        {"id": "accent", "text": "Accent?", "type": "color", "default": "#336699"},
        {"id": "config", "text": "Config?", "type": "file"}]}
      """)

    XCTAssertEqual(opening(of: rest), "reused")
    XCTAssertTrue(element("question-tags-choice-0", in: app).appears(timeout: 10))

    element("question-tags-choice-2", in: app).click()
    element("question-tags-choice-0", in: app).click()

    XCTAssertTrue(element("question-config", in: app).exists, "the file question did not draw")
    XCTAssertEqual(element("question-config-paths", in: app).value as? String, "Nothing chosen")

    element("form-button-ok", in: app).click()

    let last = answers(outcome(of: rest))

    XCTAssertEqual(last["tags"] as? [String], ["x", "z"])
    XCTAssertEqual(last["accent"] as? String, "#336699ff")
    XCTAssertTrue(last["config"] is NSNull, "an unchosen file answered something")
  }

  /// Catches an email or URL question whose field takes no keys, leaves the Tab order, or answers
  /// anything but what was typed.
  func testEmailAndURLAnswerAsTyped() throws {
    let app = launchQuestions()

    let request = try ask(
      """
      {"items": [
        {"id": "email", "text": "Email?", "type": "email", "required": true},
        {"id": "homepage", "text": "Homepage?", "type": "url", "required": true}]}
      """)

    XCTAssertTrue(element("question-email", in: app).appears(timeout: 10))
    XCTAssertTrue(waitForFocus(on: "question-email", in: app), "the form never took the keyboard")

    app.typeText("ada@example.com")
    app.typeKey(.tab, modifierFlags: [])
    app.typeText("https://example.com/doc#s2")

    element("form-button-ok", in: app).click()

    let typed = answers(outcome(of: request))

    XCTAssertEqual(typed["email"] as? String, "ada@example.com")
    XCTAssertEqual(typed["homepage"] as? String, "https://example.com/doc#s2")
  }

  /// The app in a fixed time zone and locale, so what a date question answers and shows does not
  /// depend on the machine the test runs on.
  private func launchDatedQuestions(settings: [String: String] = [:]) -> XCUIApplication {
    launchQuestions(
      environment: ["TZ": "America/Los_Angeles"],
      arguments: ["-AppleLocale", "en_US", "-AppleLanguages", "(en)"], settings: settings)
  }

  /// Catches a date picker that takes no keys, keeps the Tab key to itself, or answers anything
  /// but what it shows. It also catches a default that loses its own digits, a Choose or Clear
  /// control that cannot be reached, and a resolved tab that shows the answer's raw text.
  func testDateAndDateTimeAnswerWhatTheirPickersShow() throws {
    let app = launchDatedQuestions()

    let request = try ask(
      """
      {"items": [
        {"id": "day", "text": "Day?", "type": "date", "default": "2026-06-15", "required": true},
        {"id": "exact", "text": "Exact?", "type": "date-time",
         "default": "2026-12-21T23:11:07.25Z"},
        {"id": "edited", "text": "Edited?", "type": "date-time",
         "default": "2026-07-04T19:30:45Z"},
        {"id": "chosen", "text": "Chosen?", "type": "date"},
        {"id": "cleared", "text": "Cleared?", "type": "date"}]}
      """)

    XCTAssertTrue(element("question-day", in: app).appears(timeout: 10))
    XCTAssertTrue(waitForFocus(on: "question-day", in: app), "the form never took the keyboard")

    // The month is selected first, and the right arrow moves to the day.
    app.typeKey(.upArrow, modifierFlags: [])
    app.typeKey(.rightArrow, modifierFlags: [])
    app.typeKey(.upArrow, modifierFlags: [])
    app.typeKey(.tab, modifierFlags: [])

    XCTAssertTrue(waitForFocus(on: "question-exact", in: app), "Tab never left the picker")

    app.typeKey(.tab, modifierFlags: .shift)

    XCTAssertTrue(waitForFocus(on: "question-day", in: app), "Shift-Tab never left the picker")
    XCTAssertTrue(element("question-exact-clear", in: app).exists)
    XCTAssertEqual(element("question-chosen-state", in: app).label, "No date for Chosen?")

    element("question-edited", in: app).click()
    app.typeKey(.upArrow, modifierFlags: [])

    element("question-chosen-set", in: app).click()

    XCTAssertTrue(waitForFocus(on: "question-chosen", in: app), "Choose kept the keyboard")

    element("question-cleared-set", in: app).click()
    element("question-cleared-clear", in: app).click()

    XCTAssertTrue(element("question-cleared-state", in: app).appears(timeout: 5))

    element("form-button-ok", in: app).click()

    let given = answers(outcome(of: request))

    XCTAssertEqual(given["day"] as? String, "2026-07-16")
    XCTAssertEqual(given["exact"] as? String, "2026-12-21T15:11:07.25-08:00")

    let edited = try XCTUnwrap(given["edited"] as? String)

    XCTAssertTrue(edited.hasSuffix(":00-07:00"), edited)
    XCTAssertNotEqual(edited, "2026-07-04T12:30:00-07:00", "the arrow key changed nothing")

    let chosen = try XCTUnwrap(given["chosen"] as? String)

    XCTAssertNotNil(chosen.wholeMatch(of: /\d{4}-\d{2}-\d{2}/), chosen)
    XCTAssertTrue(given["cleared"] is NSNull, "a cleared date answered something")

    let shown = mainWindow(in: app).staticTexts.matching(
      NSPredicate(format: "value == %@", "Jul 16, 2026"))

    XCTAssertTrue(shown.firstMatch.appears(timeout: 5), "the tab did not show the date as written")
  }

  /// Catches Return and Escape that the picker keeps, and a digit typed just before Return that
  /// never reaches the answer.
  func testReturnAndEscapeInADatePickerPressTheFormsButtons() throws {
    let app = launchDatedQuestions()
    let spec = """
      {"items": [{"id": "day", "text": "Day?", "type": "date", "default": "2026-06-15"}]}
      """

    let submitted = try ask(spec)

    XCTAssertTrue(waitForFocus(on: "question-day", in: app), "the form never took the keyboard")

    // A month could still take a second digit after a 1.
    app.typeText("1")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertEqual(answers(outcome(of: submitted))["day"] as? String, "2026-01-15")

    let cancelled = try ask(spec)

    XCTAssertTrue(waitForFocus(on: "question-day", in: app), "the form never took the keyboard")

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertEqual(outcome(of: cancelled)?["outcome"] as? String, "cancelled")
  }

  /// Catches a choice that shows its value, a detail that never reaches the screen or the
  /// accessibility tree, a pop-up that cannot be picked from, and a free text that does not come
  /// back beside the checked choices. The line under the closed pop-up follows the selection.
  func testChoicesShowLabelsAndDetailsAndAMultiTakesAFreeText() throws {
    let app = launchQuestions()

    let request = try ask(
      """
      {"items": [
        {"id": "where", "text": "Where?", "type": "choice", "choices": [
          {"value": "eu", "label": "Europe", "detail": "Closest to the team."},
          {"value": "us", "label": "America"}]},
        {"id": "size", "text": "Size?", "type": "choice", "choices": [
          {"value": "s1", "label": "Small", "detail": "One core."},
          {"value": "s2", "label": "Medium", "detail": "Two cores."},
          {"value": "s3", "label": "Large"}, {"value": "s4", "label": "Huge"},
          {"value": "s5", "label": "Giant"}, {"value": "s6", "label": "Vast"}]},
        {"id": "tags", "text": "Tags?", "type": "multi", "other": true, "choices": [
          {"value": "a", "label": "Alpha", "detail": "The first one."},
          {"value": "b", "label": "Bravo"}]}]}
      """)

    let europe = element("question-where-choice-0", in: app)

    XCTAssertTrue(europe.appears(timeout: 10))
    XCTAssertEqual(europe.title, "Europe, Closest to the team.")
    europe.click()

    element("question-size", in: app).click()

    // A menu item with a subtitle names both in its title.
    let medium = app.menuItems["Medium, Two cores."]

    XCTAssertTrue(medium.appears(timeout: 5), "the pop-up shows no subtitle")

    medium.click()

    let line = element("question-size-choice-detail", in: app)

    XCTAssertTrue(line.appears(timeout: 5), "the selected detail is not under the pop-up")
    XCTAssertEqual(line.value as? String, "Two cores.")

    element("question-tags-choice-0", in: app).click()
    element("question-tags-choice-other", in: app).click()
    app.typeText("Zulu")
    attachWindow(named: "questions-choice-details", in: app)
    element("form-button-ok", in: app).click()

    let result = answers(outcome(of: request))

    XCTAssertEqual(result["where"] as? String, "eu")
    XCTAssertEqual(result["size"] as? String, "s2")

    let tags = try XCTUnwrap(result["tags"] as? [Any])

    XCTAssertEqual(tags.count, 2)
    XCTAssertEqual(tags.first as? String, "a")
    XCTAssertEqual(tags.last as? [String: String], ["other": "Zulu"])
  }

  /// Catches a content block that does not draw. Each block has its own identifier.
  func testEveryContentBlockRenders() throws {
    let app = launchQuestions()

    try ask(
      """
      {"title": "Blocks", "items": [
        {"block": "paragraph", "text": "A paragraph."},
        {"block": "list", "items": ["one", "two"]},
        {"block": "code", "text": "git push origin main"},
        {"block": "table", "rows": {"Branch": "main", "Remote": "origin"}},
        {"block": "notice", "level": "danger", "text": "This cannot be undone."},
        {"id": "q", "text": "Go?", "type": "boolean", "default": true}]}
      """)

    for index in 0..<5 {
      XCTAssertTrue(element("form-block-\(index)", in: app).appears(timeout: 10), "block \(index)")
    }

    XCTAssertEqual(
      element("question-q-caption", in: app).value as? String, "Question 1 of 1 \u{00B7} Optional")
  }

  // MARK: Keys

  /// Catches Return that does not press the primary button outside a multiline field, and Return
  /// that presses it inside one. A checkbox has the keyboard here, so Return reaches the form.
  func testReturnPressesPrimaryOutsideAMultilineFieldAndInsertsANewlineInside() throws {
    let app = launchQuestions()

    let multiline = try ask(
      """
      {"items": [{"id": "bio", "text": "Bio?", "type": "text", "multiline": true}]}
      """)

    let bio = element("question-bio", in: app)

    XCTAssertTrue(bio.appears(timeout: 10))

    app.typeText("one")
    app.typeKey(.return, modifierFlags: [])
    app.typeText("two")

    XCTAssertTrue(noOutcome(of: multiline), "Return in a multiline field submitted the form")
    XCTAssertEqual(bio.value as? String, "one\ntwo")

    element("form-button-ok", in: app).click()

    XCTAssertEqual(answers(outcome(of: multiline))["bio"] as? String, "one\ntwo")

    let checkbox = try ask(
      #"{"items": [{"id": "sure", "text": "Sure?", "type": "boolean", "default": true}]}"#)

    XCTAssertTrue(element("question-sure", in: app).appears(timeout: 10))

    app.typeKey(.return, modifierFlags: [])

    XCTAssertEqual(answers(outcome(of: checkbox))["sure"] as? Bool, true)
    XCTAssertEqual(outcome(of: checkbox)?["action"] as? String, "ok")
  }

  /// Catches Return in a one-line field that does nothing. It presses the primary button.
  func testReturnInAOneLineFieldPressesPrimary() throws {
    let app = launchQuestions()
    let request = try ask(branch)

    XCTAssertTrue(element("question-name", in: app).appears(timeout: 10))

    app.typeText("main")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertEqual(answers(outcome(of: request))["name"] as? String, "main")
  }

  /// Catches Escape that does nothing, and a form with no cancel button that closes anyway.
  func testEscapePressesCancel() throws {
    let app = launchQuestions()
    let request = try ask(branch)

    XCTAssertTrue(element("question-name", in: app).appears(timeout: 10))

    app.typeKey(.escape, modifierFlags: [])

    let result = outcome(of: request)

    XCTAssertEqual(result?["outcome"] as? String, "cancelled")
    XCTAssertEqual(result?["action"] as? String, "cancel")
    XCTAssertNil(result?["answers"])
  }

  /// Catches a destructive button that Return presses. Only a click activates it, and its label is
  /// the script's. The form has no primary button, so Return does nothing.
  func testReturnNeverPressesADestructiveButton() throws {
    let app = launchQuestions()

    let request = try ask(
      """
      {"items": [{"block": "paragraph", "text": "Delete the build?"}],
       "actions": [{"id": "wipe", "label": "Delete", "role": "destructive"},
                   {"id": "cancel", "role": "cancel"}]}
      """)

    let button = element("form-button-wipe", in: app)

    XCTAssertTrue(button.appears(timeout: 10))

    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(noOutcome(of: request), "Return pressed the destructive button")

    button.click()

    XCTAssertEqual(outcome(of: request)?["action"] as? String, "wipe")
  }

  /// Catches Escape that cancels the form while a pop-up is open. The first Escape closes the
  /// menu, and only the next one cancels.
  func testEscapeClosesAnOpenPopUpBeforeItCancels() throws {
    let app = launchQuestions()

    let request = try ask(
      """
      {"items": [{"id": "size", "text": "Size?", "type": "choice",
                  "choices": [{"value": "a"}, {"value": "b"}, {"value": "c"}, {"value": "d"}, {"value": "e"}, {"value": "f"}]}]}
      """)

    let popup = element("question-size", in: app)

    XCTAssertTrue(popup.appears(timeout: 10))

    popup.click()
    XCTAssertTrue(app.menuItems["c"].appears(timeout: 5))

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(app.menuItems["c"].disappears(timeout: 5), "Escape left the menu open")
    XCTAssertTrue(noOutcome(of: request), "the Escape that closed the menu also cancelled")

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertEqual(outcome(of: request)?["outcome"] as? String, "cancelled")
  }

  /// Catches Escape that cancels the form while the file panel is open. The panel is a sheet, and
  /// the first Escape closes it.
  func testEscapeClosesTheFilePanelBeforeItCancels() throws {
    let app = launchQuestions()
    let window = mainWindow(in: app)

    let request = try ask(
      #"{"items": [{"id": "config", "text": "Config?", "type": "file"}]}"#)

    let button = element("question-config", in: app)

    XCTAssertTrue(button.appears(timeout: 10))

    button.click()
    XCTAssertTrue(window.sheets.firstMatch.appears(timeout: 20), "the file panel never opened")

    // The panel's contents belong to another process, and a query for its sheet is unreliable. The
    // proof comes from the outcomes and the focus uniterm owns. An Escape that arrives before the
    // panel is ready to take keys is lost, and it leaves the panel up. So the Escape is sent again
    // while the keyboard has not come back to the form's button and the sheet is still there. No
    // Escape sent while the panel is up can cancel the form. Once the keyboard is back on the
    // button, the panel is closed, and the form must be open with no outcome. The next Escape then
    // cancels it.
    let focused = app.descendants(matching: .any)
      .matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
    var closed = false

    _ = pollUntil(timeout: 5) { focused.exists && focused.identifier != "question-config" }

    for _ in 0..<3 {
      app.typeKey(.escape, modifierFlags: [])

      if pollUntil(timeout: 5, { focused.exists && focused.identifier == "question-config" }) {
        closed = true
        break
      }

      guard window.sheets.firstMatch.exists else { break }
    }

    XCTAssertTrue(closed, "Escape left the file panel open. \(focusReport(app))")
    XCTAssertTrue(noOutcome(of: request), "the Escape that closed the panel also cancelled")

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertEqual(
      outcome(of: request)?["outcome"] as? String, "cancelled",
      "Escape did not cancel the form with the keyboard on the file button. \(focusReport(app))")
  }

  /// Catches Escape that cancels the form while the color panel is open. The first Escape closes
  /// the panel.
  func testEscapeClosesTheColorPanelBeforeItCancels() throws {
    let app = launchQuestions()

    let request = try ask(
      #"{"items": [{"id": "accent", "text": "Accent?", "type": "color"}]}"#)

    let well = element("question-accent", in: app)

    XCTAssertTrue(well.appears(timeout: 10))

    well.click()

    let panel = app.windows["Colors"]

    XCTAssertTrue(panel.appears(timeout: 10), "the color panel never opened")

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertTrue(panel.disappears(timeout: 5), "Escape left the color panel open")
    XCTAssertTrue(noOutcome(of: request), "the Escape that closed the panel also cancelled")

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertEqual(outcome(of: request)?["outcome"] as? String, "cancelled")
  }

  // MARK: Validation

  /// Catches an error that shows while the user types, one that never shows on leaving the field,
  /// and one that stays after the fix. The button stays disabled until the form passes. The user
  /// leaves the field with Tab, since the form's own container offers no point a click is sure to
  /// reach.
  func testAnErrorShowsOnLeavingTheFieldAndClearsAtOnce() throws {
    let app = launchQuestions()
    let request = try ask(branch)

    let field = element("question-name", in: app)
    let error = element("question-name-error", in: app)
    let ok = element("form-button-ok", in: app)

    XCTAssertTrue(field.appears(timeout: 10))
    XCTAssertFalse(ok.isEnabled, "a required field is empty and the button is live")

    app.typeText("BAD")

    XCTAssertFalse(error.exists, "an error showed while the user typed")
    XCTAssertFalse(ok.isEnabled)

    app.typeKey(.tab, modifierFlags: [])

    XCTAssertTrue(error.appears(timeout: 5), "leaving the field showed no error")
    XCTAssertEqual(error.value as? String, "Does not match the required format.")

    field.click()
    app.typeKey("a", modifierFlags: .command)
    app.typeText("good")

    XCTAssertTrue(error.disappears(timeout: 5), "the error stayed after the fix")
    XCTAssertTrue(waitUntilEnabled(ok), "the button stayed disabled after the form passed")

    ok.click()

    XCTAssertEqual(answers(outcome(of: request))["name"] as? String, "good")
  }

  private func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
    pollUntil(timeout: timeout) { element.isEnabled }
  }

  /// Catches a click on the disabled button that does nothing, and Return that does nothing on a
  /// form that cannot submit. Each counts as trying to submit: every error shows and the keyboard
  /// goes to the first one.
  func testTryingToSubmitShowsEveryErrorAndFocusesTheFirstOne() throws {
    let app = launchQuestions()

    let request = try ask(
      """
      {"items": [
        {"id": "first", "text": "First?", "type": "string", "required": true},
        {"id": "second", "text": "Second?", "type": "string", "required": true}]}
      """)

    let ok = element("form-button-ok", in: app)

    XCTAssertTrue(ok.appears(timeout: 10))
    XCTAssertFalse(ok.isEnabled)

    element("question-second", in: app).click()
    ok.click()

    XCTAssertTrue(element("question-first-error", in: app).appears(timeout: 5))
    XCTAssertTrue(element("question-second-error", in: app).exists)
    XCTAssertTrue(noOutcome(of: request))

    app.typeText("one")

    XCTAssertTrue(
      waitFor(element("question-first", in: app), timeout: 5) { $0 == "one" },
      "the keyboard did not move to the first error")

    element("question-second", in: app).click()
    app.typeText("two")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertEqual(answers(outcome(of: request))["first"] as? String, "one")
  }

  // MARK: Placement

  private func isFocused(_ pane: XCUIElement) -> Bool {
    (pane.value as? String) == "focused"
  }

  /// Catches a form that opens in a pane that is not beside its asker, or that leaves the keyboard
  /// in the asker's terminal. With no Questions pane in the window, a pane opens in a split beside
  /// the asker and takes focus as a split the user makes does. Typing reaches the form's field, and
  /// a second requester's form joins that pane, with no third pane.
  func testAFormOpensInASplitBesideTheAskerAndTakesFocus() throws {
    let app = launchQuestions()
    let window = mainWindow(in: app)

    XCTAssertFalse(window.groups["pane-2"].exists, "a pane was open before any form")

    try ask(branch, requester: "a", name: "First script")

    XCTAssertTrue(window.groups["pane-2"].appears(timeout: 10), "no pane opened beside the asker")
    XCTAssertTrue(window.groups["pane-1"].exists, "the asker's pane went")
    XCTAssertTrue(
      waitFor(window.groups["pane-2"], timeout: 10) { $0 == "focused" },
      "the split did not take focus. \(focusReport(app))")
    XCTAssertFalse(isFocused(window.groups["pane-1"]), "the asker's pane kept focus")

    app.typeText("main")

    XCTAssertTrue(
      waitFor(element("question-name", in: app), timeout: 5) { $0 == "main" },
      "typing never reached the form")

    mainWindow(in: app).textViews["terminal"].click()

    try ask(branch, requester: "b", name: "Second script")

    XCTAssertTrue(element("tab-1", in: app).appears(timeout: 10), "the second form got no tab")
    XCTAssertFalse(window.groups["pane-3"].exists, "a second requester got a pane of its own")
  }

  /// Catches an asker that shows nothing while its form waits, a badge that does not name the
  /// Questions pane, and one that stays after the form resolves. The asking pane shows the badge,
  /// its label names the Questions pane, and cancelling the form clears it.
  func testTheAskingPaneShowsABadgeUntilTheFormResolves() throws {
    let app = launchQuestions()
    let badge = element("pane-asking-1", in: app)

    XCTAssertFalse(badge.exists, "a badge showed before any form")

    let request = try ask(branch)

    XCTAssertTrue(badge.appears(timeout: 10), "the asking pane showed no badge")
    XCTAssertTrue(
      badge.label.contains("Pane 2"), "the badge says \(badge.label), not the Questions pane")
    XCTAssertFalse(element("pane-asking-2", in: app).exists, "the Questions pane is no asker")

    attachWindow(named: "questions-asking-badge", in: app)

    app.typeKey(.escape, modifierFlags: [])

    XCTAssertEqual(outcome(of: request)?["outcome"] as? String, "cancelled")
    XCTAssertTrue(waitUntilGone(badge), "the badge stayed after the form resolved")
  }

  // MARK: Lifecycle

  /// Catches a second requester that shares the first one's tab, and a next form that opens a
  /// third. A new requester opens a new tab that takes the keyboard, and a requester's next form
  /// reuses its own tab, selects it, and takes the keyboard.
  func testTabsFollowRequestersAndAReusedTabTakesTheKeyboard() throws {
    let app = launchQuestions()

    let first = try ask(branch, requester: "a", name: "First script")

    XCTAssertTrue(element("question-name", in: app).appears(timeout: 10))

    mainWindow(in: app).textViews["terminal"].click()

    let second = try ask(branch, requester: "b", name: "Second script")

    XCTAssertEqual(opening(of: second), "opened")
    XCTAssertTrue(element("tab-1", in: app).appears(timeout: 10))
    XCTAssertEqual(element("tab-1", in: app).value as? String, "selected")
    XCTAssertEqual(
      element("questions-requester-name", in: app).value as? String, "Second script")

    app.typeText("second")

    XCTAssertTrue(
      waitFor(element("question-name", in: app), timeout: 5) { $0 == "second" },
      "the new tab's field took no keys")

    app.typeKey(.return, modifierFlags: [])

    XCTAssertEqual(answers(outcome(of: second))["name"] as? String, "second")
    XCTAssertTrue(
      element("questions-outcome", in: app).appears(timeout: 5),
      "a resolved form did not stay in its tab")

    app.typeKey("1", modifierFlags: .command)

    XCTAssertEqual(element("tab-0", in: app).value as? String, "selected")

    mainWindow(in: app).textViews["terminal"].click()

    let again = try ask(branch, requester: "b", name: "Second script")

    XCTAssertEqual(opening(of: again), "reused")
    XCTAssertFalse(element("tab-2", in: app).exists, "the next form opened a third tab")
    XCTAssertEqual(element("tab-1", in: app).value as? String, "selected")

    app.typeText("next")

    XCTAssertTrue(
      waitFor(element("question-name", in: app), timeout: 5) { $0 == "next" },
      "the reused tab's field took no keys")

    XCTAssertEqual(outcome(of: first, timeout: 1) == nil, true)
  }

  /// Catches a resolved form that sends the keyboard away. After it resolves, the pane still has
  /// the keyboard, so the pane's tab keys work, and nothing typed lands in the asker's terminal.
  func testResolvingKeepsTheKeyboardInTheTab() throws {
    let app = launchQuestions()

    try ask(branch, requester: "a", name: "First script")
    try ask(branch, requester: "b", name: "Second script")

    XCTAssertTrue(element("tab-1", in: app).appears(timeout: 10))

    app.typeText("ok")
    app.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(element("questions-outcome", in: app).appears(timeout: 5))

    app.typeKey(.tab, modifierFlags: .control)

    XCTAssertTrue(
      waitFor(element("tab-0", in: app), timeout: 5) { $0 == "selected" },
      "the pane's tab key did nothing, so the keyboard left the tab")
  }

  /// Catches a close that asks first, a close that tells the script nothing, and a last form whose
  /// close leaves an empty pane. A pane with one form has no tab bar, so Cmd-W is the user's close.
  /// It dismisses the form with no sheet, and the pane closes with it.
  func testCmdWOnTheOnlyFormDismissesItAndClosesThePane() throws {
    let app = launchQuestions()
    let request = try ask(branch)

    let pane = element("questions-applet", in: app)

    XCTAssertTrue(pane.appears(timeout: 10))
    XCTAssertTrue(element("question-name", in: app).appears(timeout: 10))
    XCTAssertFalse(element("tab-close-0", in: app).exists, "a single form showed a tab close")

    app.typeKey("w", modifierFlags: .command)

    let result = outcome(of: request)

    XCTAssertEqual(result?["outcome"] as? String, "dismissed")
    XCTAssertFalse(mainWindow(in: app).sheets.firstMatch.exists, "closing the form asked first")
    XCTAssertTrue(pane.disappears(timeout: 10), "the pane stayed after its only form closed")
  }

  /// Catches a tab whose requester ended that stays, and a close of one of two tabs that closes
  /// the pane. The requester ends, and its tab closes as the user's close does.
  func testARequesterEndingClosesItsTab() throws {
    let app = launchQuestions()

    let first = try ask(branch, requester: "a", name: "First script")

    try ask(branch, requester: "b", name: "Second script")

    XCTAssertTrue(element("tab-1", in: app).appears(timeout: 10))

    try command("end", requester: "a")

    XCTAssertEqual(outcome(of: first)?["outcome"] as? String, "ended")
    XCTAssertTrue(element("tab-1", in: app).disappears(timeout: 10))
    XCTAssertTrue(
      element("tab-0", in: app).disappears(timeout: 10), "one form left, and the bar stayed")
    XCTAssertEqual(
      element("questions-requester-name", in: app).value as? String, "Second script")
    XCTAssertTrue(element("questions-applet", in: app).exists)
  }

  /// Catches a header that keeps naming a pane that closed. The header says the asking pane is
  /// gone and names no other.
  func testTheHeaderSaysWhenTheAskingPaneIsGone() throws {
    let app = launchQuestions()

    try ask(branch)

    XCTAssertTrue(element("questions-requester-pane", in: app).appears(timeout: 10))

    try command("pane-closed", requester: "build")

    XCTAssertTrue(
      waitFor(element("questions-requester-pane", in: app), timeout: 10) {
        $0.contains("the pane that asked is gone")
      })
  }

  /// Catches arrival that posts no status line, and one that carries the script's text.
  func testArrivalPostsAStatusLine() throws {
    let app = launchQuestions()

    try ask(branch, name: "Deploy script")

    let message = mainWindow(in: app).staticTexts["status-message"]

    XCTAssertTrue(
      waitFor(message, timeout: 10) { $0.contains("Deploy script is asking you a question.") })
  }

  // MARK: Restore

  /// Catches a restored Questions pane that sits blank. The layout keeps the pane and no form, and
  /// the relaunched pane says it is empty.
  func testARestoredPaneShowsItsEmptyState() throws {
    let app = launchQuestions(arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])

    try ask(branch)

    XCTAssertTrue(element("questions-applet", in: app).appears(timeout: 10))

    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))

    let relaunched = launchApp(
      environment: ["UNITERM_TEST_QUESTIONS_DIR": requests.path],
      arguments: ["-NSQuitAlwaysKeepsWindows", "NO"])

    XCTAssertTrue(mainWindow(in: relaunched).appears(timeout: 20))

    let title = element("questions-empty-title", in: relaunched)

    XCTAssertTrue(title.appears(timeout: 20), "the restored pane shows nothing")
    XCTAssertEqual(title.value as? String, "No questions are open")
    XCTAssertFalse(element("question-name", in: relaunched).exists)
  }
}
