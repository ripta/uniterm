import AppKit
import AppletKit
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// A controller's answers to page dialogs against a real browser. Each test waits on a real web
/// view, since only WebKit raises a JavaScript dialog and holds the page's call until it is
/// answered. The card's own logic, the guard against a click that began on an earlier dialog, needs
/// no page and is proved on the card.
@MainActor
final class BrowserScriptDialogTests: XCTestCase {
  private func make(hosting: BrowserHarness.Hosting = .window) async throws -> BrowserHarness {
    try await BrowserHarness.make(
      hosting: hosting,
      handler: { request in Pages.page(String(request.path.dropFirst()).uppercased()) })
  }

  private func opened(_ driver: ControllerDriver, titled title: String) async throws
    -> (String, BrowserTab, Int)
  {
    let (reference, tab) = try driver.open("/" + title.lowercased())

    await driver.harness.host.until("the page loads") { tab.pageTitle == title && !tab.isLoading }

    let start = try driver.events(on: reference, after: 0).cursor

    return (reference, tab, start)
  }

  /// Catches a dialog that raises no event, or one an answer does not reach. An alert, a
  /// confirmation, and a prompt each appear as an event with their kind and message, and
  /// answer-dialog answers them: the prompt's text, the confirmation's yes, and the alert's close.
  func testAnAlertAConfirmAndAPromptEachAppearAsAnEventAndAnswerDialogAnswersThem() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _, start) = try await opened(driver, titled: "A")

    let cases: [(script: String, type: String, action: String, text: String?, result: String)] = [
      ("alert('hi'); return 'done'", "alert", "accept", nil, "\"done\""),
      ("return confirm('go on?')", "confirm", "accept", nil, "true"),
      ("return confirm('go on?')", "confirm", "dismiss", nil, "false"),
      ("return prompt('name?', 'dflt')", "prompt", "accept", "typed", "\"typed\""),
      ("return prompt('name?', 'dflt')", "prompt", "accept", nil, "\"dflt\""),
      ("return prompt('name?', 'dflt')", "prompt", "dismiss", nil, ":null"),
    ]

    var cursor = start

    for item in cases {
      let handle = try driver.run(item.script, on: reference)
      let (event, after) = try await driver.waitFor("dialog-opened", on: reference, after: cursor)

      cursor = after

      XCTAssertEqual(event["type"], .string(item.type))
      XCTAssertEqual(event["answered"], .bool(false))
      XCTAssertNotNil(event["message"])

      guard case .string(let id)? = event["dialog"] else { return XCTFail("no dialog id") }

      var arguments: [String: JSONValue] = ["dialog": .string(id), "action": .string(item.action)]

      if let text = item.text { arguments["text"] = .string(text) }

      _ = try driver.fields(driver.send("answer-dialog", arguments, on: reference))

      let outcome = try await driver.outcome(of: handle, on: reference)

      XCTAssertEqual(outcome, .text(item.result), "\(item.type) \(item.action)")
    }
  }

  /// Catches a dialog that stalls the app while it waits for its answer. While a page holds a
  /// confirmation, the main thread still takes other commands, and the dialog stays until it is
  /// answered.
  func testADialogWaitingForItsAnswerNeverBlocksTheMainThread() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _, start) = try await opened(driver, titled: "A")
    let handle = try driver.run("return confirm('hold')", on: reference)
    let (event, _) = try await driver.waitFor("dialog-opened", on: reference, after: start)

    var turns = 0

    for _ in 0..<50 {
      XCTAssertNotNil(driver.send("list-frames", on: reference))

      await Task.yield()
      turns += 1
    }

    XCTAssertEqual(turns, 50)
    XCTAssertEqual(try driver.read(handle, offset: 0, on: reference).fields["pending"], .bool(true))

    guard case .string(let id)? = event["dialog"] else { return XCTFail("no id") }

    _ = try driver.fields(
      driver.send(
        "answer-dialog", ["dialog": .string(id), "action": .string("accept")], on: reference))
  }

  /// Catches a dialog of a tab that is not selected that shows to the user, or one the script
  /// cannot answer. The user's view waits until the tab is selected, and the script answers
  /// meanwhile, so a controller's own confirmation never stalls its run.
  func testAnUnselectedTabHoldsTheUsersViewAndTheScriptCanAnswerMeanwhile() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab, start) = try await opened(driver, titled: "A")

    harness.applet.selectTab(at: 0)

    XCTAssertFalse(harness.applet.tab === tab)

    let handle = try driver.run("return confirm('hidden')", on: reference)
    let (event, _) = try await driver.waitFor("dialog-opened", on: reference, after: start)

    XCTAssertNil(harness.applet.content.dialogView.shown, "the user sees a dialog of another tab")

    harness.applet.selectTab(at: 1)

    XCTAssertNotNil(harness.applet.content.dialogView.shown, "the dialog waits for its tab")

    harness.applet.selectTab(at: 0)

    XCTAssertNil(harness.applet.content.dialogView.shown)

    guard case .string(let id)? = event["dialog"] else { return XCTFail("no id") }

    _ = try driver.fields(
      driver.send(
        "answer-dialog", ["dialog": .string(id), "action": .string("accept")], on: reference))

    let outcome = try await driver.outcome(of: handle, on: reference)

    XCTAssertEqual(outcome, .text("true"))
  }

  /// Catches a controller tab that is an exception to the rule that a dialog takes the keyboard when
  /// its pane held it, and a card that does not say a controller drives the tab.
  func testADialogInAControllerTabTakesTheFirstResponderAndTheCardSaysAControllerDrivesIt()
    async throws
  {
    let harness = try await make(hosting: .focusedWindow)
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab, start) = try await opened(driver, titled: "A")

    harness.window?.makeFirstResponder(tab.webView)

    _ = try driver.run("return confirm('now')", on: reference)
    _ = try await driver.waitFor("dialog-opened", on: reference, after: start)

    let view = harness.applet.content.dialogView

    XCTAssertTrue(harness.window?.firstResponder === view.okButton)
    XCTAssertFalse(view.controllerLabel.isHidden)
    XCTAssertTrue(view.controllerLabel.stringValue.contains("controller drives this tab"))

    view.cancel()
  }

  /// Catches a card that claims a controller drives a tab no controller owns, or one whose owner has
  /// no browser script, which could not answer it.
  func testTheCardSaysNothingAboutAControllerForAUsersTabOrAReadOnlyRun() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let user = harness.applet.tab

    await harness.run("setTimeout(function () { confirm('user tab') }, 0)")
    await harness.host.until("the card shows") { harness.applet.content.dialogView.shown != nil }

    XCTAssertTrue(harness.applet.content.dialogView.controllerLabel.isHidden)
    XCTAssertTrue(user === harness.applet.tab)

    harness.applet.content.dialogView.cancel()

    let driver = ControllerDriver(harness)

    driver.powers = [.browserNavigation, .browserRead]

    let (_, controllerTab) = try driver.open("/b")

    await harness.host.until("the page loads") { controllerTab.pageTitle == "B" }
    await harness.run("setTimeout(function () { confirm('read only') }, 0)")
    await harness.host.until("the card shows") { harness.applet.content.dialogView.shown != nil }

    XCTAssertTrue(harness.applet.content.dialogView.controllerLabel.isHidden)

    harness.applet.content.dialogView.cancel()
  }

  /// Catches a click or a key that began on one dialog and answers the one shown after it. A press
  /// that began under the first dialog answers nothing once a second replaced it. A fresh press
  /// answers the second, and a key's repeats answer nothing.
  func testAPressThatBeganOnOneDialogNeverAnswersADialogShownAfterIt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let tab = harness.tab
    let view = harness.applet.content.dialogView
    var answers: [String] = []

    view.onAnswer = { dialog, answer in answers.append("\(dialog.message) \(answer)") }

    let first = PageDialog(kind: .confirm, message: "first", source: "x", tab: tab) { _ in }
    let second = PageDialog(kind: .confirm, message: "second", source: "x", tab: tab) { _ in }

    view.show(first)
    view.okButton.onPressBegan()
    view.show(second)
    view.accept()

    XCTAssertEqual(answers, [], "a press that began on the first answered the second")

    view.okButton.onPressBegan()
    view.accept()

    XCTAssertEqual(answers, ["second accepted"])

    view.show(first)
    view.cancelButton.onPressBegan()
    view.show(second)
    view.cancel()

    XCTAssertEqual(answers, ["second accepted"], "a cancel press crossed dialogs")

    let repeating = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: true,
      keyCode: 36)

    XCTAssertTrue(try XCTUnwrap(repeating).isARepeat)
    XCTAssertTrue(view.okButton.performKeyEquivalent(with: try XCTUnwrap(repeating)))
    XCTAssertEqual(answers, ["second accepted"], "a repeated key answered a dialog")
  }

  /// Catches a press dragged off a button and released, which fires no action and used to leave its
  /// mark set. The next dialog's keyboard activation, with no mouse down, was then swallowed once.
  /// The button reports the start and the end of every press, and the card clears its mark at the
  /// end. AppKit's own tracking loop, which sits between the two, is not driven here.
  func testAPressDraggedOffAButtonLeavesNoMarkThatSwallowsTheNextActivation() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let view = harness.applet.content.dialogView
    var answers: [String] = []

    view.onAnswer = { dialog, answer in answers.append("\(dialog.message) \(answer)") }
    view.show(PageDialog(kind: .confirm, message: "first", source: "x", tab: harness.tab) { _ in })

    view.okButton.onPressBegan()
    view.okButton.onPressEnded()

    XCTAssertEqual(answers, [], "a release outside the button answered")

    view.show(PageDialog(kind: .confirm, message: "second", source: "x", tab: harness.tab) { _ in })
    view.okButton.performClick(nil)

    XCTAssertEqual(answers, ["second accepted"], "the stale mark swallowed the next activation")
  }

  /// Catches a dialog dismissed at once that reports as open, which a script would then try to
  /// answer. A dialog over the held limit, and one after the user stopped the page's dialogs, each
  /// carry `answered`, and answer-dialog on either is an error. The page's call got its dismissal.
  func testADialogDismissedAtOnceReportsAsAnsweredAndAnswerDialogRefusesIt() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, tab, start) = try await opened(driver, titled: "A")
    var cursor = start

    for index in 0..<PageDialogs.heldLimit {
      harness.applet.dialogs.hold(
        PageDialog(kind: .alert, message: "filler \(index)", source: "x", tab: harness.applet.tab) {
          _ in
        })
    }

    let over = try driver.run("return confirm('too many')", on: reference)
    let (event, after) = try await driver.waitFor("dialog-opened", on: reference, after: cursor)

    cursor = after

    XCTAssertEqual(event["answered"], .bool(true))
    let overOutcome = try await driver.outcome(of: over, on: reference)

    XCTAssertEqual(overOutcome, .text("false"))

    guard case .string(let id)? = event["dialog"] else { return XCTFail("no id") }

    let refused = driver.error(
      driver.send(
        "answer-dialog", ["dialog": .string(id), "action": .string("accept")], on: reference))

    XCTAssertEqual(refused?.code, .failed)

    harness.applet.dialogs.dismissAll()
    tab.stopDialogs()

    let stopped = try driver.run("return confirm('after stop')", on: reference)
    let (second, _) = try await driver.waitFor("dialog-opened", on: reference, after: cursor)

    XCTAssertEqual(second["answered"], .bool(true))
    let stoppedOutcome = try await driver.outcome(of: stopped, on: reference)

    XCTAssertEqual(stoppedOutcome, .text("false"))
  }

  /// Catches an answer for a dialog the user answered first. The first answer wins, and the script's
  /// gets a structured error.
  func testADialogTheUserAnsweredFirstReturnsAnErrorToTheScript() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _, start) = try await opened(driver, titled: "A")
    let handle = try driver.run("return confirm('race')", on: reference)
    let (event, _) = try await driver.waitFor("dialog-opened", on: reference, after: start)

    harness.applet.content.dialogView.accept()

    guard case .string(let id)? = event["dialog"] else { return XCTFail("no id") }

    let late = driver.error(
      driver.send(
        "answer-dialog", ["dialog": .string(id), "action": .string("dismiss")], on: reference))

    XCTAssertEqual(late?.code, .failed)
    let answered = try await driver.outcome(of: handle, on: reference)

    XCTAssertEqual(answered, .text("true"))
  }

  /// Catches a command that answers a dialog of a tab the controller did not open, or one that lacks
  /// the power.
  func testAnswerDialogNeedsBrowserScriptAndAnOwnedTab() async throws {
    let harness = try await make()
    defer { harness.stop() }

    let driver = ControllerDriver(harness)
    let (reference, _, _) = try await opened(driver, titled: "A")

    XCTAssertEqual(
      driver.error(
        driver.send(
          "answer-dialog", ["dialog": .string("d1"), "action": .string("accept")], on: reference,
          holding: [.browserNavigation, .browserRead]))?.code, .permissionMissing)
    XCTAssertEqual(
      driver.error(
        driver.send(
          "answer-dialog", ["dialog": .string("d1"), "action": .string("accept")], on: reference,
          as: AppletCaller(grant: "other")))?.code, .notOwned)
  }
}
