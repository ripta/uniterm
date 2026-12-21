import AppKit
import AppletKit
import OSLog
import WebKit

/// How a request to end a content process came out. An ended process frees the screen. A process
/// that was already gone has done so too. Anything else leaves the page where it was, and the user
/// must be told.
enum ProcessEnd: Equatable {
  case ended
  case alreadyGone
  case notEnded

  var freedTheScreen: Bool { self != .notEnded }
}

/// Where WebKit's fullscreen window is. The user can swipe back to uniterm's Space while the page
/// fills another, so a window that is up does not always cover the screen.
enum FullscreenPlace: Equatable {
  case gone
  case otherSpace
  case activeSpace

  @MainActor
  init(of window: NSWindow?) {
    guard let window, window.isVisible else {
      self = .gone
      return
    }

    self = window.isOnActiveSpace ? .activeSpace : .otherSpace
  }
}

/// Which of a fullscreen page's windows a key reached.
enum EscapeTarget {
  /// The window that holds the page, which is WebKit's while the page is fullscreen.
  case page

  /// The window of the page's pane, which other panes share.
  case pane
}

/// What the bound on a fullscreen page needs to know about the page it watches. A live tab is one
/// subject. A closed tab's page is another, which holds no web view, so nothing keeps a closed view
/// alive to watch it.
@MainActor
protocol FullscreenSubject: AnyObject {
  /// The page's name for the question, empty when it has none.
  var title: String { get }

  /// True until the page has left fullscreen. Only the page leaving ends the bound.
  var isUp: Bool { get }

  /// Where WebKit's fullscreen window is.
  var place: FullscreenPlace { get }

  /// Whether the page waits for the user to answer a dialog it raised. It cannot leave before that,
  /// and it is not stuck. A debugger's pause does not count.
  var waitsInItsOwnDialog: Bool { get }

  /// Whether the page's content process serves a dialog that another tab waits in. The page cannot
  /// leave before that dialog ends either. Ending its process would end the other tab's page and
  /// lose its question, so the user is never offered that.
  var waitsOnAnotherTabsDialog: Bool { get }

  /// Dismisses each dialog of another tab that the page's process serves, and tells the user which
  /// tab's dialog it was. The dismissal frees the process, so the page can then leave.
  func dismissTheDialogsItWaitsOn()

  /// Whether the page holds input that was not sent.
  var holdsUnsentInput: Bool { get }

  /// Whether replacing the page loads it again in its pane. A closed tab's page loads nowhere.
  var reloadsOnReplace: Bool { get }

  /// Which of the page's windows `window` is, or nil when it is none of them.
  func escapeTarget(of window: NSWindow?) -> EscapeTarget?

  /// Ends the page's content process, whoever else shares it and whatever it is doing.
  func endProcess() -> ProcessEnd

  /// Puts a new page where the ended one was.
  func replacePage()

  /// Called when the wait runs out, before the user is asked. A page that spins with no tab left
  /// is ended here without a question, as a closed tab's spinning page always was. Returns whether
  /// it ended the process, in which case the bound waits once more for the screen to clear.
  func endsOnItsOwn() -> Bool
}

extension FullscreenSubject {
  /// Whether the page fills a screen, on any Space, while its process serves another tab's dialog.
  /// The page can then neither answer nor leave the fullscreen until the dialog ends, and a snapshot
  /// of the app waits on it.
  var holdsTheScreenForAnotherTabsDialog: Bool {
    isUp && place != .gone && waitsOnAnotherTabsDialog
  }

  /// A dialog started or ended somewhere. While the page holds the screen for another tab's dialog,
  /// that dialog is dismissed. No exit could free the screen first: on every macOS build probed, an
  /// exit waits until the dialog ends.
  ///
  /// The dismissal waits one turn, and checks again then. A dialog announces its start from inside
  /// the dialog list's change, and a dismissal there would change the list under that change.
  func dismissOtherTabsDialogsIfItHoldsTheScreen() {
    guard holdsTheScreenForAnotherTabsDialog else { return }

    Task { @MainActor [weak self] in
      guard let self, holdsTheScreenForAnotherTabsDialog else { return }

      dismissTheDialogsItWaitsOn()
    }
  }

  /// Whether WebKit's fullscreen window covers the screen the user sees. The panel then takes the
  /// keyboard, since the keyboard may be in a window nobody can see. Otherwise the panel shows without
  /// taking it, and its words do not claim the screen is covered.
  var coversScreen: Bool { place == .activeSpace }

  var waitsInItsOwnDialog: Bool { false }

  var waitsOnAnotherTabsDialog: Bool { false }

  func dismissTheDialogsItWaitsOn() {}

  func endsOnItsOwn() -> Bool { false }
}

/// What the panel asks. The words come from the bound, so a test reads them without a window.
struct FullscreenQuestion: Equatable {
  var title: String
  var detail: String
  var replaceTitle: String
  var keepTitle = "Keep Waiting"
  var takesKeyboard: Bool
}

enum FullscreenAnswer: Equatable {
  case replace
  case keepWaiting
}

/// The panel on screen. The bound owns it, and closes it when the page leaves.
@MainActor
protocol FullscreenPanelHandle: AnyObject {
  /// A line under the question, such as the reason a request to end the page failed. Nil clears it.
  func setStatus(_ text: String?)

  func dismiss()
}

/// Everything the bound reads from the app around it. A test supplies its own, so no package test
/// puts a window on screen or listens to the user's keyboard.
struct FullscreenEnvironment: Sendable {
  typealias Cancel = @MainActor () -> Void

  /// Whether uniterm is the frontmost app. The panel never brings the app forward.
  var isAppActive: @MainActor () -> Bool

  /// Calls back with true when uniterm becomes the frontmost app and false when it stops being.
  var watchActivity: @MainActor (@escaping @MainActor (Bool) -> Void) -> Cancel

  /// Calls back when the user moves to another Space.
  var watchSpaces: @MainActor (@escaping @MainActor () -> Void) -> Cancel

  /// Calls back with each key event that goes to one of uniterm's windows, before the window sees
  /// it. The bound reads Esc from these, since a view that was taken off screen gets no key.
  var watchKeys: @MainActor (@escaping @MainActor (NSEvent) -> Void) -> Cancel

  /// Puts the question on screen without bringing the app forward.
  var present:
    @MainActor (FullscreenQuestion, @escaping @MainActor (FullscreenAnswer) -> Void) ->
      any FullscreenPanelHandle

  static let live = FullscreenEnvironment(
    isAppActive: { NSApp.isActive },
    watchActivity: { change in
      let center = NotificationCenter.default

      let tokens = [
        center.addObserver(
          forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { change(true) } },
        center.addObserver(
          forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { change(false) } },
      ]

      return { for token in tokens { center.removeObserver(token) } }
    },
    watchSpaces: { change in
      let center = NSWorkspace.shared.notificationCenter

      let token = center.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
      ) { _ in MainActor.assumeIsolated { change() } }

      return { center.removeObserver(token) }
    },
    watchKeys: { handler in
      let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        MainActor.assumeIsolated { handler(event) }

        return event
      }

      return { if let monitor { NSEvent.removeMonitor(monitor) } }
    },
    present: { question, answer in FullscreenPanel(question: question, answer: answer) })
}

/// The bound on a page that does not leave fullscreen when asked.
///
/// A request to leave comes from the user's Esc, from a refusal that arrives after the page
/// entered, or from the page's view being taken off screen. Each starts one wait of the policy's
/// bound. A request while a wait runs, or while the question is up, changes nothing, so a second
/// Esc never restarts the wait. When the wait runs out and the page is still up, a panel asks the
/// user whether to replace it. Only the page leaving fullscreen ends the bound. A callback from the
/// page does not, and neither does a debugger pause or a page dialog.
///
/// A page that waits for the user to answer its own dialog is not stuck. While WebKit's window is gone
/// too, the wait starts over instead of asking, so the page is asked about only if it stays after the
/// answer.
///
/// A page whose process serves another tab's dialog is never asked about, since Replace Page would end
/// that tab's page too. While WebKit's window is gone, the wait starts over, as for the page's own
/// dialog. While it is up, the other tab's dialog is dismissed, which lets the exit finish, and the
/// wait starts over.
///
/// "Keep Waiting" closes the panel and starts no wait. The user's next Esc starts a new one.
@MainActor
final class FullscreenBound {
  enum Phase: Equatable {
    case idle
    case waiting
    case asking
    case declined
  }

  private(set) var phase = Phase.idle

  /// Called once the bound ends for a page that no tab holds any more.
  var onFinished: (() -> Void)?

  weak var subject: (any FullscreenSubject)?

  private let policy: HangPolicy
  private var cancelWait: HangPolicy.Cancel?
  private var cancelKeys: FullscreenEnvironment.Cancel?
  private var cancelActivity: FullscreenEnvironment.Cancel?
  private var cancelSpaces: FullscreenEnvironment.Cancel?
  private var panel: (any FullscreenPanelHandle)?
  private var watching = false

  /// The failure the question still shows, so a question shown again keeps it.
  private var status: String?

  init(policy: HangPolicy) {
    self.policy = policy
  }

  /// The words the question shows now, or nil when none is up.
  private(set) var question: FullscreenQuestion?

  /// The page entered, or is entering. The bound starts listening for the user's Esc.
  func pageEntered() {
    guard !watching else { return }

    watching = true
    cancelKeys = policy.environment.watchKeys { [weak self] event in
      self?.keyDown(event)
    }
  }

  /// The page is out of fullscreen. Whatever the bound held ends.
  func pageLeft() {
    cancelWait?()
    cancelWait = nil

    phase = .idle

    closePanel()
    stopListening()
    onFinished?()
  }

  /// Something asked the page to leave: the user's Esc, a late refusal, or a removal.
  func requestToLeave() {
    guard let subject, subject.isUp else { return }

    pageEntered()

    switch phase {
    case .idle, .declined:
      startWait()

    case .waiting, .asking:
      break
    }
  }

  private func startWait() {
    phase = .waiting
    cancelWait = policy.schedule(policy.bound) { [weak self] in self?.expired() }
  }

  /// Hands the bound a different page, as a tab does when it closes while the page is up. A
  /// question that is up asks again in the words of the new page.
  func replaceSubject(with next: any FullscreenSubject) {
    subject = next

    guard phase == .asking else { return }

    closePanel()
    present()
  }

  /// Drops the bound with the tab that held it, when no page is up. A page that is up goes on in a
  /// closed subject, so this is only for a bound that watches nothing.
  func cancel() {
    cancelWait?()
    cancelWait = nil
    phase = .idle

    closePanel()
    stopListening()
  }

  private func keyDown(_ event: NSEvent) {
    guard event.keyCode == 53, !SynthesizedEvents.contains(event) else { return }

    userEscape(in: event.window)
  }

  /// The user's Esc reached `window`. A program's Esc goes to the web view directly and never
  /// comes here.
  ///
  /// The pane's window holds other panes too, so an Esc there is this page's only while the page
  /// covers the screen, or once the user chose Keep Waiting, whose panel says that Esc asks again.
  func userEscape(in window: NSWindow?) {
    guard let subject, subject.isUp, let target = subject.escapeTarget(of: window) else { return }

    guard target == .page || subject.coversScreen || phase == .declined else { return }

    requestToLeave()
  }

  private func expired() {
    cancelWait = nil

    guard phase == .waiting else { return }

    guard let subject, subject.isUp else {
      pageLeft()
      return
    }

    let othersDialog = subject.waitsOnAnotherTabsDialog

    if subject.place == .gone, subject.waitsInItsOwnDialog || othersDialog {
      startWait()
      return
    }

    if othersDialog {
      subject.dismissTheDialogsItWaitsOn()
      startWait()
      return
    }

    if subject.endsOnItsOwn() {
      startWait()
      return
    }

    phase = .asking
    present()
  }

  private func present() {
    guard let subject else { return }

    let words = Self.words(for: subject)

    question = words

    cancelActivity?()
    cancelActivity = policy.environment.watchActivity { [weak self] active in
      self?.appActivityChanged(active)
    }

    cancelSpaces?()
    cancelSpaces = policy.environment.watchSpaces { [weak self] in self?.spaceChanged() }

    guard policy.environment.isAppActive() else {
      return
    }

    show(words)
  }

  private func show(_ words: FullscreenQuestion) {
    let handle = policy.environment.present(words) { [weak self] answer in
      self?.answered(answer)
    }

    handle.setStatus(status)

    panel = handle
  }

  private func appActivityChanged(_ active: Bool) {
    guard phase == .asking else { return }

    if active {
      guard panel == nil else { return }

      showAgain()
    } else {
      panel?.dismiss()
      panel = nil
    }
  }

  /// The panel is on every Space, and the page on one. The panel gives the keyboard up when the user
  /// leaves the page's Space, where they type into other windows, and takes it when they come back.
  private func spaceChanged() {
    guard phase == .asking, panel != nil, let question, let subject,
      question.takesKeyboard != subject.coversScreen
    else { return }

    panel?.dismiss()
    panel = nil

    showAgain()
  }

  private func showAgain() {
    guard let subject else { return }

    let words = Self.words(for: subject)

    question = words
    show(words)
  }

  private func answered(_ answer: FullscreenAnswer) {
    guard phase == .asking, let subject else { return }

    switch answer {
    case .keepWaiting:
      phase = .declined
      status = nil

      closePanel()

    case .replace:
      let result = subject.endProcess()

      guard result.freedTheScreen else {
        status =
          "uniterm could not end the page's process, so the page may still cover the screen."
        panel?.setStatus(status)
        return
      }

      status = nil
      phase = .idle

      closePanel()
      stopListening()
      onFinished?()
      subject.replacePage()
    }
  }

  private func closePanel() {
    panel?.dismiss()
    panel = nil
    question = nil

    cancelActivity?()
    cancelActivity = nil

    cancelSpaces?()
    cancelSpaces = nil
  }

  private func stopListening() {
    cancelKeys?()
    cancelKeys = nil
    watching = false
  }

  /// The words of the question for `subject`. The panel never claims the screen is covered when
  /// WebKit's window is gone or on another Space, and a closed page promises no reload.
  static func words(for subject: any FullscreenSubject) -> FullscreenQuestion {
    let name = subject.title.isEmpty ? "This page" : "\u{201C}\(subject.title)\u{201D}"
    let covers = subject.coversScreen

    let title =
      covers
      ? "\(name) is not leaving fullscreen"
      : "\(name) has not left fullscreen and may not be answering"

    var detail: String

    if subject.reloadsOnReplace {
      detail =
        "Replace Page ends the page and loads it again. Keep Waiting leaves it as it is, and Esc asks "
        + "it to leave again."
    } else {
      detail =
        "The tab was closed, but the page is still up. End Page ends it, and nothing loads again. "
        + "Keep Waiting leaves it as it is."
    }

    if subject.holdsUnsentInput {
      detail += " The page holds text that was not sent, and ending it loses that text."
    }

    return FullscreenQuestion(
      title: title, detail: detail,
      replaceTitle: subject.reloadsOnReplace ? "Replace Page" : "End Page", takesKeyboard: covers)
  }
}

/// The page of a tab that closed, or whose view was replaced, while WebKit's fullscreen window was
/// up. It holds the process's identity and a weak reference to WebKit's window, and never the web
/// view. Holding a closed view to watch it crashed WebKit on macOS 26.7 when its process died.
/// WebKit's window keeps the view while its exit needs it. See `BrowserWebView.removeFromPane()`.
@MainActor
final class ClosedFullscreenSubject: FullscreenSubject {
  let title: String
  let holdsUnsentInput: Bool
  let reloadsOnReplace = false

  private let identity: ContentProcessIdentity?
  private let processReadable: Bool
  private let spinSample: ProcessSample?
  private let process: WebContentProcess
  private weak var screenWindow: NSWindow?
  private weak var paneWindow: NSWindow?

  init(
    title: String, holdsUnsentInput: Bool, identity: ContentProcessIdentity?,
    spinSample: ProcessSample?, process: WebContentProcess, screenWindow: NSWindow?,
    paneWindow: NSWindow?, processReadable: Bool = true
  ) {
    self.processReadable = processReadable
    self.title = title
    self.holdsUnsentInput = holdsUnsentInput
    self.identity = identity
    self.spinSample = spinSample
    self.process = process
    self.screenWindow = screenWindow
    self.paneWindow = paneWindow
  }

  var place: FullscreenPlace { FullscreenPlace(of: screenWindow) }

  /// The page is up while WebKit's window is, on any Space. WebKit tells nobody when it leaves, since
  /// the web view that would hear of it is gone.
  var isUp: Bool { place != .gone }

  func escapeTarget(of window: NSWindow?) -> EscapeTarget? {
    guard let window else { return nil }

    if window === screenWindow { return .page }

    return window === paneWindow ? .pane : nil
  }

  func endProcess() -> ProcessEnd {
    guard let identity else { return processReadable ? .alreadyGone : .notEnded }

    return process.end(identity)
  }

  func replacePage() {}

  /// A closed page has no tab of its own, so any tab whose dialog waits in its process is another's.
  /// A page whose process this macOS does not report is treated as serving none, since a closed page
  /// has no opener chain to fall back on.
  var waitsOnAnotherTabsDialog: Bool { !tabsWaitingInItsProcess.isEmpty }

  func dismissTheDialogsItWaitsOn() {
    for tab in tabsWaitingInItsProcess {
      tab.delegate?.tabDismissDialogsForAFullscreenPage(tab)
    }
  }

  /// The tabs whose dialogs wait in the page's process. The process is matched by its id and its
  /// start time, so a later process that reuses the id is not taken for it.
  private var tabsWaitingInItsProcess: [BrowserTab] {
    guard let identity, process.identify(identity.pid) == identity else { return [] }

    return PageWaits.tabs(waitingIn: identity.pid)
  }

  func endsOnItsOwn() -> Bool {
    guard let identity, let spinSample else { return false }

    return ClosedProcessWatch.endsIfSpinning(
      identity: identity, first: spinSample, process: process)
  }
}

/// The bounds of pages that no tab holds. A bound lives here until its page has left, so closing a
/// tab never drops the wait for a page that still covers the screen.
@MainActor
enum FullscreenWatches {
  private static var held:
    [ObjectIdentifier: (bound: FullscreenBound, subject: any FullscreenSubject)] =
      [:]

  /// How often a closed page is checked for having left. WebKit's window leaves without a callback
  /// to uniterm, so the watch looks.
  static let checkInterval = Duration.milliseconds(500)

  /// Keeps `bound` and `subject` until the page is gone, and starts the bound on it.
  static func adopt(
    _ bound: FullscreenBound, for subject: any FullscreenSubject, policy: HangPolicy
  ) {
    let key = ObjectIdentifier(bound)

    held[key] = (bound, subject)

    bound.onFinished = { held[key] = nil }
    bound.replaceSubject(with: subject)
    bound.requestToLeave()

    check(bound, subject: subject, policy: policy)
  }

  static var count: Int { held.count }

  /// A dialog started or ended. A closed page still in fullscreen holds the screen for another tab's
  /// dialog as a live one would.
  static func pageWaitsChanged() {
    for entry in held.values { entry.subject.dismissOtherTabsDialogsIfItHoldsTheScreen() }
  }

  private static func check(
    _ bound: FullscreenBound, subject: any FullscreenSubject, policy: HangPolicy
  ) {
    _ = policy.schedule(checkInterval) { [weak bound, weak subject] in
      guard let bound, let subject, held[ObjectIdentifier(bound)] != nil else { return }

      guard subject.isUp else {
        bound.pageLeft()
        return
      }

      check(bound, subject: subject, policy: policy)
    }
  }
}
