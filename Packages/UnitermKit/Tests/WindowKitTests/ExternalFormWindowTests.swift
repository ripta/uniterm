import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import PaneModel
import Preferences
import QuestionForm
import QuestionsApplet
import ScriptHost
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost
@testable import WindowKit

/// The first form of an external program that has no pane, against real windows with fake applets.
/// `uniterm ask` from outside any tab is such a program. Its first form is its first pane, so it
/// lands where an open with no origin pane lands, and the window it lands in becomes the program's.
@MainActor
final class ExternalFormWindowTests: XCTestCase {
  private var testDefaults: TestDefaults!
  private var windows: WindowSet!
  private var scripting: WindowScripting!
  private var onSleep: @MainActor () -> Void = {}
  private var appIsActive = false

  private static let declarations = [
    AppletTypeDeclaration(
      typeID: "terminal", displayName: "Terminal", symbolName: "terminal", opens: [],
      controlSupport: [.remoteControlled])
  ]

  private static let spec = try! FormSpecReader.decode(
    Data(#"{"items": [{"id": "ok", "text": "Sure?", "type": "boolean"}]}"#.utf8))

  override func setUp() async throws {
    testDefaults = TestDefaults(prefix: "uniterm-external-form-test")

    let store = SettingsStore(defaults: testDefaults.defaults)
    let appearance = AppearanceController(store: store)
    let declarations = Self.declarations

    windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeRoutedController: { identifier, applet in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier,
          appletTypes: declarations, startingWith: applet,
          directories: .testing(), makeApplet: { _, _ in FakeApplet() }
        ).detachFromRealScreen()
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          appletTypes: declarations, directories: .testing(), makeApplet: { _, _ in FakeApplet() }
        ).detachFromRealScreen()
      })

    scripting = WindowScripting(
      windows: windows, directories: .testing(),
      sheetSleeper: { [unowned self] in
        onSleep()
        await Task.yield()
      },
      appIsActive: { [unowned self] in appIsActive })
  }

  override func tearDown() async throws {
    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()

    testDefaults = nil
    windows = nil
    scripting = nil
  }

  private func caller(window: UInt64? = nil) -> ScriptCaller {
    ScriptCaller(connection: 5, source: .external(window: window))
  }

  private let requester = FormRequester(key: "run:5", name: "uniterm ask")

  private func openFirstForm(
    stillAllowed: @MainActor () throws -> Void = {}
  ) async throws -> UInt64? {
    var opened: UInt64?

    _ = try await scripting.openFirstForm(
      Self.spec, requester: requester, caller: caller(), stillAllowed: stillAllowed,
      windowOpened: { opened = $0 }, resolved: { _ in })

    return opened
  }

  /// Catches a first form that opens a window of its own while one is open, or that marks the
  /// user's pane as the asker. It lands beside the focused pane, takes a Questions pane, and the
  /// user's pane shows no asking badge, since the program never asked from it.
  func testTheFirstFormOpensBesideTheFocusedPaneAndNamesNoAskingPane() async throws {
    let user = try windows.open()
    let focused = user.focusedPane
    let opened = try await openFirstForm()

    XCTAssertEqual(opened, user.scriptWindowID)
    XCTAssertEqual(windows.controllers.count, 1)
    XCTAssertEqual(user.paneIDs.count, 2)
    XCTAssertNotNil(user.questionsPane())
    XCTAssertNil(user.askingMark(for: focused))
  }

  /// Catches a first form with nowhere to land. With no window open it makes one, shown without
  /// being made key while uniterm is in the background, and the Questions pane is its only pane.
  func testTheFirstFormOpensANewWindowWhenNoneIsOpen() async throws {
    let opened = try await openFirstForm()
    let controller = try XCTUnwrap(windows.controllers.first)

    XCTAssertEqual(windows.controllers.count, 1)
    XCTAssertEqual(opened, controller.scriptWindowID)
    XCTAssertEqual(controller.paneIDs.count, 1)
    XCTAssertNotNil(controller.questionsPane())
    XCTAssertFalse(controller.window?.isKeyWindow ?? true)
  }

  /// Catches a program whose approval ends while a sheet holds its form, which then opens a pane
  /// or a window for a dead connection. The form checks again after the wait and opens nothing.
  func testAuthorityEndingDuringTheSheetWaitOpensNothing() async throws {
    let user = try windows.open()
    let window = try XCTUnwrap(user.window)

    window.orderFrontRegardless()

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)

    window.beginSheet(sheet, completionHandler: nil)

    var revoked = false

    onSleep = {
      revoked = true
      window.endSheet(sheet)
    }

    do {
      _ = try await openFirstForm(stillAllowed: {
        if revoked { throw ScriptCallError.refused("revoked") }
      })

      XCTFail("the form opened after the revoke")
    } catch let error as ScriptCallError {
      XCTAssertTrue(error.text.contains("revoked"), error.text)
    }

    XCTAssertEqual(user.paneIDs.count, 1)
    XCTAssertEqual(windows.controllers.count, 1)
    XCTAssertNil(user.questionsPane())
  }

  /// Catches a later form that cannot be asked because the program holds no pane of its own, or
  /// that opens a second Questions pane. It lands in the program's window, in the pane it has.
  func testALaterFormLandsInTheProgramsWindowAndReusesItsQuestionsPane() async throws {
    let user = try windows.open()
    let first = try await openFirstForm()
    let other = FormRequester(key: "run:6", name: "another")

    _ = try scripting.openForm(
      Self.spec, requester: other, caller: caller(window: first), resolved: { _ in })

    XCTAssertEqual(user.paneIDs.count, 2)
    XCTAssertEqual(user.questionsApplet?.openFormCount, 2)
  }

  // MARK: Questions budget

  private let asking = ProgramBudgetSource(
    key: "run:5", name: "uniterm ask", window: nil, pane: nil)

  private func openFirstForm(payment: FormPayment) async throws -> UInt64? {
    var opened: UInt64?

    _ = try await scripting.openFirstForm(
      Self.spec, requester: requester, caller: caller(), payment: payment, stillAllowed: {},
      windowOpened: { opened = $0 }, resolved: { _ in })

    return opened
  }

  /// Catches a form that takes a window and no turn, or one that takes a turn for the window and
  /// another for the form. A first form with no room opens a window of its own and spends one
  /// Questions turn, which five more spends and a refusal prove. Opening is not touched.
  func testAFormThatNeedsANewWindowSpendsOneQuestionsTurn() async throws {
    let opened = try await openFirstForm(payment: .turn(asking))

    XCTAssertNotNil(opened)
    XCTAssertEqual(windows.controllers.count, 1)

    for _ in 0..<5 { windows.programBudgets.spend(.questions, for: asking.key) }

    XCTAssertFalse(windows.programBudgets.canSpend(.questions, for: asking.key))
    XCTAssertTrue(windows.programBudgets.canSpend(.opening, for: asking.key))
  }

  /// Catches a form that opens when the program has no Questions turn. The ask is refused as
  /// `rate-limited` and no window opens.
  func testAFormPastItsQuestionsBudgetOpensNoWindow() async throws {
    for _ in 0..<6 { windows.programBudgets.spend(.questions, for: asking.key) }

    do {
      _ = try await openFirstForm(payment: .turn(asking))
      XCTFail("a form opened with no turn")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .rateLimited)
      XCTAssertEqual(error.text, ProgramBudgetKind.questions.refusalText)
    }

    XCTAssertEqual(windows.controllers.count, 0)
  }

  /// Catches a credited ask that spends. The ask the user's last submission covers opens with no
  /// turn, even when the program has none left.
  func testACreditedFormSpendsNothingEvenWithNoTurnLeft() async throws {
    for _ in 0..<6 { windows.programBudgets.spend(.questions, for: asking.key) }

    let opened = try await openFirstForm(payment: .credit(FormCreditToken()))

    XCTAssertNotNil(opened)
  }
}
