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

/// What the bound on a fullscreen page needs to know about the page it watches. A live tab is one
/// subject. A closed tab's page is another, which holds no web view, so nothing keeps a closed view
/// alive to watch it.
@MainActor
protocol FullscreenSubject: AnyObject {
  /// The page's name for the question, empty when it has none.
  var title: String { get }

  /// True until the page has left fullscreen. Only the page leaving ends the bound.
  var isUp: Bool { get }

  /// Whether WebKit's fullscreen window still covers the screen. The panel then takes the keyboard,
  /// since the keyboard may be in a window nobody can see. When the window is gone, the panel shows
  /// without taking it, and its words do not claim the screen is covered.
  var coversScreen: Bool { get }

  /// Whether the page holds input that was not sent.
  var holdsUnsentInput: Bool { get }

  /// Whether replacing the page loads it again in its pane. A closed tab's page loads nowhere.
  var reloadsOnReplace: Bool { get }

  /// Whether a key event that reached `window` is the user's Esc for this page. The window is
  /// WebKit's fullscreen window, or the pane's own window while WebKit's still covers the screen.
  func answersEscape(in window: NSWindow?) -> Bool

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
      phase = .waiting
      cancelWait = policy.schedule(policy.bound) { [weak self] in self?.expired() }

    case .waiting, .asking:
      break
    }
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
  func userEscape(in window: NSWindow?) {
    guard let subject, subject.isUp, subject.answersEscape(in: window) else { return }

    requestToLeave()
  }

  private func expired() {
    cancelWait = nil

    guard phase == .waiting else { return }

    guard let subject, subject.isUp else {
      pageLeft()
      return
    }

    if subject.endsOnItsOwn() {
      phase = .waiting
      cancelWait = policy.schedule(policy.bound) { [weak self] in self?.expired() }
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
      guard panel == nil, let question else { return }

      var words = question
      words.takesKeyboard = subject?.coversScreen ?? false
      self.question = words

      show(words)
    } else {
      panel?.dismiss()
      panel = nil
    }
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
  }

  private func stopListening() {
    cancelKeys?()
    cancelKeys = nil
    watching = false
  }

  /// The words of the question for `subject`. The panel never claims the screen is covered when
  /// WebKit's window is gone, and a closed page promises no reload.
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

  var coversScreen: Bool { screenWindow?.isVisible == true }

  /// The page is up while WebKit's window covers the screen. WebKit tells nobody when it leaves,
  /// since the web view that would hear of it is gone.
  var isUp: Bool { coversScreen }

  func answersEscape(in window: NSWindow?) -> Bool {
    guard let window else { return false }

    return window === screenWindow || window === paneWindow
  }

  func endProcess() -> ProcessEnd {
    guard let identity else { return processReadable ? .alreadyGone : .notEnded }

    return process.end(identity)
  }

  func replacePage() {}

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
