import AppKit
import AppletKit
import BrowserInspector
import StatusKit
import WebKit

/// What a tab's web view leaves behind when it is taken away while its page is fullscreen.
struct FullscreenLeftover {
  var title: String
  var holdsUnsentInput: Bool
  var identity: ContentProcessIdentity?
  var processReadable = true
  var spinSample: ProcessSample?
  var screenWindow: NSWindow?
  var paneWindow: NSWindow?
}

/// Counts the activation on its way to a page. Input waits in WebKit's queue, and a call waits for
/// the page or the inspector, so a page can be given activation well after uniterm sent it. A check
/// of what the page holds says nothing of what is still to come, so the tab asks this first.
///
/// The user's own input takes over from everything sent before it, and what is sent afterwards must
/// not be taken as handled because something older was. A call knows the generation it went out in, so
/// an old one's answer counts for nothing. The page's report of an input names none. The page handles
/// inputs in the order they were sent, so the first reports after the user's input are for the old
/// ones.
///
/// An input the page never reports, such as a press on a disabled control, stays on its way. The next
/// report is then taken for it. Both err one way: the tab treats the page as one that may still get
/// activation, and never as one that holds none.
@MainActor
final class ActivationLedger {
  private var inputs = 0
  private var oldInputs = 0
  private var calls = 0
  private var generation = 0
  private var waiting: [@MainActor () -> Void] = []

  var outstanding: Int { inputs + calls }

  func inputBegan() {
    inputs += 1
  }

  /// The page reported an input.
  func inputHandled() {
    if oldInputs > 0 {
      oldInputs -= 1
      return
    }

    guard inputs > 0 else { return }

    inputs -= 1
    tellWaiting()
  }

  /// A call went out. Returns the generation its answer must name.
  func callBegan() -> Int {
    calls += 1

    return generation
  }

  func callAnswered(from sent: Int) {
    guard sent == generation, calls > 0 else { return }

    calls -= 1
    tellWaiting()
  }

  /// The user's own input takes over, so nothing sent before matters.
  func reset() {
    oldInputs += inputs
    inputs = 0
    calls = 0
    generation += 1

    tellWaiting()
  }

  /// The web view is gone, and its reports with it.
  func forget() {
    reset()

    oldInputs = 0
  }

  /// Runs `work` once nothing is on its way, at once when nothing is.
  func whenSettled(_ work: @escaping @MainActor () -> Void) {
    if outstanding == 0 { work() } else { waiting.append(work) }
  }

  private func tellWaiting() {
    guard outstanding == 0 else { return }

    let ready = waiting

    waiting = []

    for work in ready { work() }
  }
}

/// One call of a program that gives the page activation, from when it goes out to its answer.
@MainActor
final class ActivationCall {
  private let ledger: ActivationLedger
  private var sent: Int?

  init(in ledger: ActivationLedger) {
    self.ledger = ledger
  }

  func began() {
    sent = ledger.callBegan()
  }

  /// The page ran the call, or never will. It does nothing for a call that never went out.
  func answered() {
    guard let sent else { return }

    self.sent = nil
    ledger.callAnswered(from: sent)
  }

  /// The call failed. A refusal and a reply that says why are answers. After a timeout, a cancel, or
  /// the end of the inspector's session the page may still run the call, so it stays on its way.
  func failed(_ error: any Error) {
    switch error {
    case RawError.ended, RawError.timedOut, DebugError.ended, DebugError.timedOut: return

    case is RawError, is DebugError: answered()

    default: return
    }
  }
}

extension BrowserTab {
  /// How long a load waits to learn that the page holds no activation. A page that answers does so
  /// in a few milliseconds, and one that does not is busy. A policy value with no setting.
  static let activationCheckLimit = Duration.seconds(1)

  func connectFullscreen() {
    fullscreen.owner = self
    fullscreenBound.subject = self
    fullscreenErrors.onReport = { [weak self] time in self?.fullscreen.refusalReported(at: time) }
    fullscreenErrors.onActivation = { [weak self] in self?.activations.inputHandled() }
  }

  /// What the page leaves when `view` goes away, or nil when it is not fullscreen. It reads the
  /// process and WebKit's window before the view goes, and the result holds no view.
  func fullscreenLeftover(of view: WKWebView) -> FullscreenLeftover? {
    guard fullscreenStateOf(view) != .notInFullscreen else { return nil }

    let pane = delegate?.tabHostWindow(self) ?? paneWindowAtEntry
    let inView = view.window
    let pid = hangPolicy.process.identifier(of: view)
    let identity = pid.flatMap { hangPolicy.process.identify($0) }

    return FullscreenLeftover(
      title: pageTitle ?? currentURL?.host ?? "", holdsUnsentInput: hasUnsentInput,
      identity: identity, processReadable: pid != nil,
      spinSample: identity.flatMap { hangPolicy.process.sample($0.pid) },
      screenWindow: (inView !== pane ? inView : nil) ?? fullscreenWindow, paneWindow: pane)
  }

  /// Gives the page's wait to the app's watches. The tab holds nothing of the page afterwards, and
  /// its next page gets a bound of its own.
  func handOffFullscreen(_ leftover: FullscreenLeftover) {
    let subject = ClosedFullscreenSubject(
      title: leftover.title, holdsUnsentInput: leftover.holdsUnsentInput,
      identity: leftover.identity, spinSample: leftover.spinSample, process: hangPolicy.process,
      screenWindow: leftover.screenWindow, paneWindow: leftover.paneWindow,
      processReadable: leftover.processReadable)

    let bound = fullscreenBound

    fullscreenBound = FullscreenBound(policy: hangPolicy)
    fullscreenBound.subject = self
    fullscreenWindow = nil

    FullscreenWatches.adopt(bound, for: subject, policy: hangPolicy)
  }

  /// The view has no window. Moving into WebKit's fullscreen window passes through none, so the
  /// check waits one turn, and then asks the pane for the view only when it is still nowhere. That
  /// is what a page dialog leaves behind when it ends a fullscreen, with the dialog's card over an
  /// empty pane.
  func viewLeftItsWindow() {
    Task { @MainActor [weak self] in
      guard let self, !isClosed, let view = current, view.window == nil, view.superview == nil
      else { return }

      delegate?.tabDidLeaveFullscreen(self)
    }
  }

  /// WebKit reported a new fullscreen state for the view on screen.
  func fullscreenStateChanged() {
    guard let view = current else { return }

    let state = fullscreenStateOf(view)

    if state != .notInFullscreen {
      let pane = delegate?.tabHostWindow(self)

      if let pane { paneWindowAtEntry = pane }

      if let window = view.window, window !== paneWindowAtEntry { fullscreenWindow = window }

      fullscreenBound.pageEntered()

      if delegate?.tabIsViewed(self) == false {
        (view as? BrowserWebView)?.leaveFullscreenUnseen()
        fullscreenBound.requestToLeave()
      }
    }

    fullscreen.stateChanged(to: state)

    guard state == .notInFullscreen else { return }

    fullscreenBound.pageLeft()
    fullscreenWindow = nil

    delegate?.tabDidLeaveFullscreen(self)
  }
}

extension BrowserTab: PageFullscreenOwner {
  var fullscreenProgram: ProgramInput? { programInput }

  func setFullscreenEnabled(_ enabled: Bool) {
    current?.configuration.preferences.isElementFullscreenEnabled = enabled
  }

  func fullscreenWait(for source: ProgramBudgetSource?) -> TimeInterval? {
    guard let delegate else { return .infinity }

    return delegate.tab(self, secondsUntilFullscreenTurnFor: source)
  }

  func chargeEntry(for source: ProgramBudgetSource?) throws(AppletCommandError) {
    guard let delegate else { throw AppletCommandError(.refused, "uniterm is closing this pane") }

    try delegate.tab(self, chargeFullscreenFor: source)
  }

  func noteBudgetRefusal(for source: ProgramBudgetSource?) {
    delegate?.tab(self, noteFullscreenRefusalFor: source)
  }

  /// WebKit takes a page's activation away when a script from the public evaluate ends, in every
  /// frame, so an empty script uses up what the page holds. The public evaluate gives activation
  /// while it runs, so only the private one, with no gesture, can read what is left after it.
  func useUpActivation(_ answer: @escaping @MainActor (Bool) -> Void) {
    var pending: (@MainActor (Bool) -> Void)? = answer
    var cancelLimit: HangPolicy.Cancel?

    let finish: @MainActor (Bool) -> Void = { gone in
      guard let answer = pending else { return }

      pending = nil
      cancelLimit?()
      answer(gone)
    }

    cancelLimit = hangPolicy.schedule(Self.activationCheckLimit) { finish(false) }

    activations.whenSettled { [weak self] in
      guard pending != nil else { return }

      guard let self, let view = current, let gate = delegate?.tabPrivateGate(self) else {
        finish(false)
        return
      }

      let world = FullscreenErrorTracker.world

      view.evaluateJavaScript("0", in: nil, in: world) { _ in }

      do {
        try DirectWebKit.evaluate(
          "navigator.userActivation.isActive", in: world, activation: .none, on: view, gate: gate
        ) { result in
          finish((try? result.get()) as? Bool == false)
        }
      } catch {
        finish(false)
      }
    }
  }

  /// Sends what the user's Esc sends to WebKit's fullscreen window. WebKit takes it once the entry
  /// finishes if it has not yet, and the page leaves about 0.7 s later. The bound starts at once,
  /// since a busy page never answers.
  func endRefusedEntry() {
    if let window = current?.window, window !== paneWindowAtEntry {
      cancelFullscreenWindow(window)
    }

    fullscreenBound.requestToLeave()
  }
}

extension BrowserTab: FullscreenSubject {
  var title: String { pageTitle ?? currentURL?.host ?? "" }

  var isUp: Bool {
    guard let current else { return false }

    return fullscreenStateOf(current) != .notInFullscreen
  }

  var place: FullscreenPlace { FullscreenPlace(of: screenWindow) }

  var waitsInItsOwnDialog: Bool { delegate?.tabHoldsDialog(self) == true }

  var waitsOnAnotherTabsDialog: Bool {
    PageWaits.tabs(keeping: self).contains { $0 !== self }
  }

  /// Each tab whose dialog keeps this page from answering is told through its own pane, which may
  /// not be this tab's.
  func dismissTheDialogsItWaitsOn() {
    for waiting in PageWaits.tabs(keeping: self) where waiting !== self {
      waiting.delegate?.tabDismissDialogsForAFullscreenPage(waiting)
    }
  }

  /// WebKit's fullscreen window. The state can change before WebKit moves the view there, so a window
  /// the tab has not noted yet is read from the view.
  private var screenWindow: NSWindow? {
    if let fullscreenWindow { return fullscreenWindow }

    guard let window = current?.window, window !== paneWindowAtEntry else { return nil }

    return window
  }

  var holdsUnsentInput: Bool { hasUnsentInput }

  var reloadsOnReplace: Bool { true }

  func escapeTarget(of window: NSWindow?) -> EscapeTarget? {
    guard let window else { return nil }

    if window === screenWindow { return .page }

    return window === paneWindowAtEntry || window === current?.window ? .pane : nil
  }

  func endProcess() -> ProcessEnd {
    guard let view = current else { return .alreadyGone }

    let process = hangPolicy.process

    guard let pid = process.identifier(of: view) else { return .notEnded }
    guard let identity = process.identify(pid) else { return .alreadyGone }

    return process.end(identity)
  }

  func replacePage() {
    replaceFullscreenPage()
  }
}
