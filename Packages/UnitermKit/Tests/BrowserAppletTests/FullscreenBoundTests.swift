import AppKit
import AppletKit
import ProcessInspection
import StatusKit
import WebKit
import XCTest

@testable import BrowserApplet

/// A panel that shows nothing. A test presses its buttons by hand.
@MainActor
final class FakePanel: FullscreenPanelHandle {
  let question: FullscreenQuestion
  let answer: @MainActor (FullscreenAnswer) -> Void

  private(set) var status: String?
  private(set) var isDismissed = false

  init(question: FullscreenQuestion, answer: @escaping @MainActor (FullscreenAnswer) -> Void) {
    self.question = question
    self.answer = answer
  }

  func setStatus(_ text: String?) { status = text }
  func dismiss() { isDismissed = true }

  func press(_ choice: FullscreenAnswer) { answer(choice) }
}

/// What the bound reads from the app, in a test's hands: which app is in front, the keys the user
/// types, and the panels the bound opens. No window shows and no key monitor listens.
@MainActor
final class FakeFullscreenEnvironment {
  var isActive = true

  private(set) var panels: [FakePanel] = []
  private(set) var keyWatchers = 0
  private(set) var spaceWatchers = 0
  private var spaceHandler: (@MainActor () -> Void)?
  private var keyHandler: (@MainActor (NSEvent) -> Void)?
  private var activityHandlers: [Int: @MainActor (Bool) -> Void] = [:]
  private var nextWatch = 0

  var shown: [FakePanel] { panels.filter { !$0.isDismissed } }

  var environment: FullscreenEnvironment {
    FullscreenEnvironment(
      isAppActive: { [self] in isActive },
      watchActivity: { [self] handler in
        nextWatch += 1

        let id = nextWatch

        activityHandlers[id] = handler

        return { [self] in activityHandlers[id] = nil }
      },
      watchSpaces: { [self] handler in
        spaceWatchers += 1
        spaceHandler = handler

        return { [self] in
          spaceWatchers -= 1
          spaceHandler = nil
        }
      },
      watchKeys: { [self] handler in
        keyWatchers += 1
        keyHandler = handler

        return { [self] in
          keyWatchers -= 1
          keyHandler = nil
        }
      },
      present: { [self] question, answer in
        let panel = FakePanel(question: question, answer: answer)

        panels.append(panel)

        return panel
      })
  }

  /// A key press the user typed, or one a program's command built when `synthesized` is set.
  func type(escape: Bool = true, synthesized: Bool = false) {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, characters: escape ? "\u{1B}" : "a",
      charactersIgnoringModifiers: escape ? "\u{1B}" : "a",
      isARepeat: false, keyCode: escape ? 53 : 0)

    guard let event else { return XCTFail("no key event") }

    if synthesized { SynthesizedEvents.mark(event) }

    keyHandler?(event)
  }

  func switchSpace() { spaceHandler?() }

  func becomeActive(_ active: Bool) {
    isActive = active

    for handler in activityHandlers.values { handler(active) }
  }
}

/// A page the bound watches, with every answer a test sets.
@MainActor
final class FakeFullscreenSubject: FullscreenSubject {
  var title = "Player"
  var isUp = true
  var place = FullscreenPlace.activeSpace
  var waitsInItsOwnDialog = false
  var waitsOnAnotherTabsDialog = false
  var holdsUnsentInput = false
  var reloadsOnReplace = true
  var endResult = ProcessEnd.ended
  var pageWindow: NSWindow?
  var paneWindow: NSWindow?
  var spinEnds: [Bool] = []

  private(set) var ended = 0
  private(set) var replaced = 0
  private(set) var dismissed = 0

  func escapeTarget(of window: NSWindow?) -> EscapeTarget? {
    if window === pageWindow { return .page }

    return window === paneWindow ? .pane : nil
  }

  func endProcess() -> ProcessEnd {
    ended += 1

    return endResult
  }

  func replacePage() { replaced += 1 }

  func dismissTheDialogsItWaitsOn() {
    dismissed += 1
    waitsOnAnotherTabsDialog = false
  }

  func endsOnItsOwn() -> Bool { spinEnds.isEmpty ? false : spinEnds.removeFirst() }
}

/// The wait for a fullscreen page that does not leave, against a page and an app a test controls.
@MainActor
final class FullscreenBoundTests: XCTestCase {
  private let timer = ManualHangTimer()
  private let app = FakeFullscreenEnvironment()
  private let subject = FakeFullscreenSubject()
  private var bound: FullscreenBound!

  override func setUp() async throws {
    var policy = timer.policy

    policy.environment = app.environment

    bound = FullscreenBound(policy: policy)
    bound.subject = subject
    bound.pageEntered()
  }

  /// Catches a wait that a second Esc restarts, since the user pressing Esc again would then push
  /// the question off forever. One Esc starts one wait, and a second changes nothing.
  func testASecondEscDoesNotRestartTheWait() {
    app.type()

    XCTAssertEqual(bound.phase, .waiting)
    XCTAssertEqual(timer.scheduled, 1)

    app.type()
    app.type()

    XCTAssertEqual(timer.scheduled, 1, "a second Esc started another wait")
    XCTAssertEqual(timer.cancelled, 0, "a second Esc cancelled the first")
  }

  /// Catches a program's Esc taking the wait's start, which would let a program put a question on
  /// the user's screen. A program's key goes to the web view directly, marked as synthesized, and
  /// only a key the user typed starts the wait. Another key starts nothing.
  func testAProgramsEscAndOtherKeysStartNothing() {
    app.type(synthesized: true)
    app.type(escape: false)

    XCTAssertEqual(bound.phase, .idle)
    XCTAssertEqual(timer.scheduled, 0)
  }

  /// Catches an Esc in a window that is not the page's. The page's windows are WebKit's fullscreen
  /// window and the pane's own, so an Esc typed into another uniterm window is not a request.
  func testAnEscInSomeOtherWindowStartsNothing() {
    let page = NSWindow()
    let other = NSWindow()

    subject.pageWindow = page

    bound.userEscape(in: other)

    XCTAssertEqual(bound.phase, .idle)

    bound.userEscape(in: page)

    XCTAssertEqual(bound.phase, .waiting)
  }

  /// Catches an Esc typed beside the page, such as in a terminal pane of the same window, taken for the
  /// page's while the page fills another Space. Over a covered screen the pane's window can hold the
  /// keyboard, as after a tab switch away from a busy page, so an Esc there is the page's.
  func testAnEscInThePanesWindowCountsWhileThePageCoversTheScreen() {
    let pane = NSWindow()

    subject.pageWindow = NSWindow()
    subject.paneWindow = pane

    for place in [FullscreenPlace.otherSpace, .gone] {
      subject.place = place
      bound.userEscape(in: pane)

      XCTAssertEqual(bound.phase, .idle, "\(place)")
    }

    subject.place = .activeSpace
    bound.userEscape(in: pane)

    XCTAssertEqual(bound.phase, .waiting)
  }

  /// Catches a page that keeps the screen because it raised a dialog. It is spared the question only
  /// once WebKit's window is gone.
  func testAPageInItsOwnDialogIsAskedAboutWhileItsWindowIsUp() {
    subject.waitsInItsOwnDialog = true

    bound.requestToLeave()
    timer.fire()

    XCTAssertEqual(bound.phase, .asking)
  }

  /// Catches a page whose process serves another tab's dialog that is asked about after WebKit's
  /// window left, where Replace Page would end the other tab's page. The wait starts over, and the
  /// other tab's dialog is left for the user to answer.
  func testAPageThatWaitsOnAnotherTabsDialogIsNotAskedAboutOnceItsWindowIsGone() {
    subject.waitsOnAnotherTabsDialog = true
    subject.place = .gone

    bound.requestToLeave()
    timer.fire()
    timer.fire()

    XCTAssertTrue(app.panels.isEmpty, "the panel offered to end the other tab's page")
    XCTAssertEqual(bound.phase, .waiting)
    XCTAssertEqual(subject.dismissed, 0, "a dialog nothing covers was dismissed for the user")
    XCTAssertEqual(subject.ended, 0)
  }

  /// Catches a page whose process serves another tab's dialog that is asked about while WebKit's
  /// window is still up. The other tab's dialog is dismissed once, which frees the exit, and the wait
  /// starts over. A page that still has not left after that is asked about as any other.
  func testAPageThatWaitsOnAnotherTabsDialogHasItDismissedWhileItsWindowIsUp() {
    subject.waitsOnAnotherTabsDialog = true

    bound.requestToLeave()
    timer.fire()

    XCTAssertTrue(app.panels.isEmpty, "the panel offered to end the other tab's page")
    XCTAssertEqual(subject.dismissed, 1)
    XCTAssertEqual(bound.phase, .waiting)

    timer.fire()

    XCTAssertEqual(subject.dismissed, 1, "the dialog was dismissed twice")
    XCTAssertEqual(app.shown.count, 1, "nothing asks about a page that stays after the dismissal")
    XCTAssertEqual(subject.ended, 0)
  }

  /// Catches a panel that keeps the keyboard when the user swipes away from the page, where they type
  /// into other windows, and one that leaves it with the page when they come back.
  func testThePanelHoldsTheKeyboardOnlyOnThePagesSpace() throws {
    app.type()
    timer.fire()

    XCTAssertTrue(try XCTUnwrap(app.shown.first).question.takesKeyboard)

    app.switchSpace()

    XCTAssertEqual(app.panels.count, 1, "the panel was shown again with nothing changed")

    for (place, takes) in [(FullscreenPlace.otherSpace, false), (.activeSpace, true)] {
      subject.place = place
      app.switchSpace()

      XCTAssertEqual(app.shown.count, 1, "\(place)")
      XCTAssertEqual(app.shown.last?.question.takesKeyboard, takes, "\(place)")
    }

    bound.pageLeft()

    XCTAssertEqual(app.spaceWatchers, 0, "the bound listens for a page that is out")
  }

  /// Catches a wait that starts for a page that is not up, so a late Esc after the page left would
  /// ask a question about nothing.
  func testAnEscForAPageThatLeftStartsNothing() {
    subject.isUp = false

    app.type()
    bound.requestToLeave()

    XCTAssertEqual(bound.phase, .idle)
    XCTAssertEqual(timer.scheduled, 0)
  }

  /// Catches a panel that shows before the bound runs out, and one that does not take the keyboard
  /// while WebKit's window covers the screen, where the user could not answer by keyboard.
  func testWhenTheWaitRunsOutThePanelTakesTheKeyboardWhileTheScreenIsCovered() throws {
    app.type()

    XCTAssertTrue(app.panels.isEmpty, "the question showed before the wait ran out")

    timer.fire()

    let panel = try XCTUnwrap(app.shown.first)

    XCTAssertEqual(bound.phase, .asking)
    XCTAssertTrue(panel.question.takesKeyboard)
    XCTAssertTrue(panel.question.title.contains("is not leaving fullscreen"), panel.question.title)
    XCTAssertEqual(panel.question.replaceTitle, "Replace Page")
    XCTAssertEqual(panel.question.keepTitle, "Keep Waiting")
  }

  /// Catches a panel that claims the screen is covered, or takes the keyboard, after a tab switch
  /// when WebKit's window is already gone. The bound still runs until the page leaves, since the
  /// page is still up, but the words and the keyboard follow the window.
  func testAfterATabSwitchWithTheWindowGoneThePanelClaimsNothingAndTakesNoKeyboard() throws {
    subject.place = .gone

    bound.requestToLeave()
    timer.fire()

    let panel = try XCTUnwrap(app.shown.first)

    XCTAssertFalse(panel.question.takesKeyboard)
    XCTAssertTrue(panel.question.title.contains("has not left fullscreen"), panel.question.title)
    XCTAssertFalse(panel.question.title.contains("is not leaving"), panel.question.title)
  }

  /// Catches a wait that outlives the page leaving, and a panel that stays after the page is gone.
  func testThePageLeavingEndsTheWaitAndTheQuestion() throws {
    app.type()
    bound.pageLeft()

    XCTAssertEqual(bound.phase, .idle)
    XCTAssertEqual(timer.cancelled, 1)
    XCTAssertEqual(app.keyWatchers, 0, "the bound listens to keys for a page that is out")

    bound.pageEntered()
    app.type()
    timer.fire()

    let panel = try XCTUnwrap(app.shown.first)

    bound.pageLeft()

    XCTAssertTrue(panel.isDismissed)
    XCTAssertEqual(bound.phase, .idle)
    XCTAssertEqual(subject.ended, 0, "the page left on its own, so nothing was ended")
  }

  /// Catches Keep Waiting that ends or replaces anything, a panel that stays, a next Esc that does
  /// not start a new wait, and one that does not when the tab is no longer the selected one. The
  /// subject answers an Esc in the window the pane had, so the tab being unselected changes nothing.
  func testKeepWaitingEndsNothingAndTheNextEscStartsANewWait() throws {
    app.type()
    timer.fire()

    let panel = try XCTUnwrap(app.shown.first)

    panel.press(.keepWaiting)

    XCTAssertTrue(panel.isDismissed)
    XCTAssertEqual(bound.phase, .declined)
    XCTAssertEqual(subject.ended, 0)
    XCTAssertEqual(subject.replaced, 0)
    XCTAssertEqual(timer.scheduled, 1, "Keep Waiting started a wait of its own")

    app.type()

    XCTAssertEqual(bound.phase, .waiting)
    XCTAssertEqual(timer.scheduled, 2)

    timer.fire()

    XCTAssertEqual(app.shown.count, 1, "the second wait asked again")
  }

  /// Catches Replace Page that claims success without the process ending, and one that replaces a
  /// page whose process the system would not let uniterm end. A process that is already gone has
  /// freed the screen, so it replaces.
  func testReplacePageReplacesOnlyWhenTheProcessEndedOrWasGone() throws {
    for (result, replaces) in [
      (ProcessEnd.ended, true), (.alreadyGone, true), (.notEnded, false),
    ] {
      let subject = FakeFullscreenSubject()

      var policy = timer.policy

      policy.environment = app.environment

      let local = FullscreenBound(policy: policy)

      local.subject = subject
      subject.endResult = result
      local.requestToLeave()
      timer.fire()

      let panel = try XCTUnwrap(app.shown.last, "\(result)")

      panel.press(.replace)

      XCTAssertEqual(subject.ended, 1, "\(result)")
      XCTAssertEqual(subject.replaced, replaces ? 1 : 0, "\(result)")

      if replaces {
        XCTAssertTrue(panel.isDismissed, "\(result)")
        XCTAssertEqual(local.phase, .idle, "\(result)")
      } else {
        XCTAssertFalse(panel.isDismissed, "the panel closed over a page that is still up")
        XCTAssertEqual(local.phase, .asking)
        XCTAssertNotNil(panel.status, "the user was not told the process was not ended")
        XCTAssertTrue(
          try XCTUnwrap(panel.status).contains("could not end"),
          "\(String(describing: panel.status))")
      }

      local.cancel()
    }
  }

  /// Catches a panel that asks only when the page holds unsent input. The question is always asked,
  /// and it names the loss only when there is one to lose.
  func testTheQuestionAsksWithAndWithoutUnsentInput() throws {
    for holds in [false, true] {
      subject.holdsUnsentInput = holds
      bound.requestToLeave()
      timer.fire()

      let panel = try XCTUnwrap(app.shown.last)

      XCTAssertEqual(panel.question.detail.contains("not sent"), holds, "\(holds)")

      panel.press(.keepWaiting)
    }
  }

  /// Catches a panel that appears over another app the user moved to, and one that never comes back
  /// to uniterm. It waits for uniterm to be in front, hides when the user leaves, and shows again.
  func testThePanelWaitsForTheAppAndHidesWhenTheUserLeaves() throws {
    app.isActive = false

    app.type()
    timer.fire()

    XCTAssertEqual(bound.phase, .asking)
    XCTAssertTrue(app.shown.isEmpty, "the panel showed over another app")

    app.becomeActive(true)

    let panel = try XCTUnwrap(app.shown.first)

    app.becomeActive(false)

    XCTAssertTrue(panel.isDismissed, "the panel stayed over another app")

    app.becomeActive(true)

    XCTAssertEqual(app.shown.count, 1)
    XCTAssertEqual(bound.phase, .asking)
  }

  /// Catches a closed page that is left spinning until the user answers. When the page ends on its
  /// own, the bound waits once more for the screen to clear and asks only if it does not.
  func testAPageThatEndsOnItsOwnIsNotAskedAboutUntilItFailsToLeave() throws {
    subject.spinEnds = [true, false]

    bound.requestToLeave()
    timer.fire()

    XCTAssertEqual(bound.phase, .waiting)
    XCTAssertTrue(app.panels.isEmpty)

    timer.fire()

    XCTAssertEqual(bound.phase, .asking)
    XCTAssertEqual(app.shown.count, 1)
  }

  /// Catches a question that keeps the old page's words when a tab closes under it. The panel asks
  /// again for the closed page, which loads nowhere, so its button says End Page.
  func testAClosedPageAsksAgainInItsOwnWords() throws {
    bound.requestToLeave()
    timer.fire()

    let live = try XCTUnwrap(app.shown.first)

    let closed = FakeFullscreenSubject()

    closed.reloadsOnReplace = false

    bound.replaceSubject(with: closed)

    XCTAssertTrue(live.isDismissed)

    let again = try XCTUnwrap(app.shown.last)

    XCTAssertEqual(again.question.replaceTitle, "End Page")
    XCTAssertTrue(again.question.detail.contains("nothing loads again"), again.question.detail)
  }

  /// Catches a closed tab's wait that dies with the tab, and a watch that outlives the page. The app
  /// holds the bound until the page is gone, and drops it then.
  func testTheAppHoldsAClosedPagesWaitUntilThePageHasLeft() {
    let closed = FakeFullscreenSubject()
    var policy = timer.policy

    policy.environment = app.environment

    let orphan = FullscreenBound(policy: policy)
    let before = FullscreenWatches.count

    FullscreenWatches.adopt(orphan, for: closed, policy: policy)

    XCTAssertEqual(FullscreenWatches.count, before + 1)
    XCTAssertEqual(orphan.phase, .waiting)

    closed.isUp = false
    timer.fire()

    XCTAssertEqual(FullscreenWatches.count, before, "the watch outlived the page")
    XCTAssertEqual(orphan.phase, .idle)
  }

  /// The subject keeps a process identity and weak windows, so a window nobody holds reads as gone.
  /// The watch of a closed page ends with that.
  func testAClosedPageReadsAGoneWindowAsLeft() {
    var window: NSWindow? = NSWindow()

    let closed = ClosedFullscreenSubject(
      title: "Player", holdsUnsentInput: false, identity: nil, spinSample: nil,
      process: .live, screenWindow: window, paneWindow: nil)

    XCTAssertFalse(closed.isUp, "a window that is not on screen is not covering it")

    window?.orderFrontRegardless()

    XCTAssertTrue(closed.isUp)
    XCTAssertTrue(closed.coversScreen)

    window?.orderOut(nil)

    XCTAssertFalse(closed.isUp)

    window = nil

    XCTAssertFalse(closed.coversScreen)
    XCTAssertEqual(closed.endProcess(), .alreadyGone, "with no process to name nothing was left")
  }

  /// Catches an end that reports success for a process the system would not let uniterm signal. A
  /// closed page's process maps each result of the guarded call the way a live tab's does.
  func testAClosedPageReportsHowItsProcessEnded() {
    let cases: [(ProcessInspection.SignalResult, ProcessEnd)] = [
      (.byToken, .ended), (.byPid, .ended), (.gone, .alreadyGone), (.unreached, .notEnded),
      (.refused, .notEnded),
    ]

    for (signalled, expected) in cases {
      let process = WebContentProcess(
        pathOf: { _ in contentPath }, identify: { madeUp($0) }, signal: { _, _ in signalled })

      let closed = ClosedFullscreenSubject(
        title: "", holdsUnsentInput: false, identity: madeUp(4242), spinSample: nil,
        process: process, screenWindow: nil, paneWindow: nil)

      XCTAssertEqual(closed.endProcess(), expected, "\(signalled)")
    }
  }

  /// Catches an End Page that claims success when the process id could not be read. A process that
  /// is gone is a success, but one whose id the system would not report may still cover the screen.
  func testAClosedPageWhoseProcessCouldNotBeReadIsNotReportedEnded() {
    let unread = ClosedFullscreenSubject(
      title: "", holdsUnsentInput: false, identity: nil, spinSample: nil, process: .live,
      screenWindow: nil, paneWindow: nil, processReadable: false)

    XCTAssertEqual(unread.endProcess(), .notEnded)

    let gone = ClosedFullscreenSubject(
      title: "", holdsUnsentInput: false, identity: nil, spinSample: nil, process: .live,
      screenWindow: nil, paneWindow: nil, processReadable: true)

    XCTAssertEqual(gone.endProcess(), .alreadyGone)
  }
}
