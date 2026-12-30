import AppKit
import AppletKit
import Foundation
import StatusKit

/// Stands in for the pane's host in applet tests. It collects what an applet tells its pane, and it
/// numbers each history record it admits.
@MainActor
public final class RecordingHost: AppletHost {
  /// One delivery, in the order the applet sent it.
  public struct Sent: Equatable {
    public var delivery: StatusDelivery
    public var level: StatusLevel
    public var text: String
  }

  public private(set) var sent: [Sent] = []

  public var changes = 0
  public var tabChanges = 0

  /// Every tab change the applet reported, in order.
  public private(set) var tabChangeValues: [AppletTabChange] = []

  /// Runs inside each tab report, as the window's own handler does, with the applet and the change.
  /// A replayer applies the change here, so it reads the list at the moment of the report.
  public var onTabChange: ((any Applet, AppletTabChange) -> Void)?
  public var exited = false

  /// The answer to a question, unless `holdsQuestions` is set.
  public var answer = false
  public var confirmations: [AppletConfirmation] = []

  /// The lifetime each question in `confirmations` carried, in the same order.
  public var confirmLifetimes: [LinkLifetime?] = []

  /// When set, a question waits here until a test answers it.
  public var holdsQuestions = false
  public var pendingAnswer: CheckedContinuation<Bool, Never>?

  /// Signals each question as it is asked, so a test awaits it and never polls.
  public let questions = AsyncStream.makeStream(of: Void.self)

  public var lastStamp: UInt64 = 0

  /// The files the applet asked the pane to open, in order.
  public private(set) var openedFiles: [URL] = []

  private var lastRecord: StatusRecordID = 0

  public init() {}

  /// The batches of files the applet asked the pane to open, in order.
  public private(set) var openedBatches: [[URL]] = []

  public func applet(_ applet: any Applet, openFiles files: [URL]) {
    openedBatches.append(files)
  }

  /// Forgets what the applet sent so far, so a test reads only what comes after.
  public func forgetSent() {
    sent = []
  }

  /// Forgets the tab reports so far.
  public func forgetReports() {
    tabChanges = 0
    tabChangeValues = []
  }

  /// What the applet delivered with a turn on the bar.
  public var posts: [(level: StatusLevel, text: String)] { texts(of: .message) }

  /// What the applet recorded in the history without a turn on the bar.
  public var records: [(level: StatusLevel, text: String)] { texts(of: .historyOnly) }

  /// What the applet delivered with the unseen signal and no turn on the bar.
  public var attentions: [(level: StatusLevel, text: String)] { texts(of: .attention) }

  private func texts(of delivery: StatusDelivery) -> [(level: StatusLevel, text: String)] {
    sent.filter { $0.delivery == delivery }.map { ($0.level, $0.text) }
  }

  public func applet(
    _ applet: any Applet, send delivery: StatusDelivery, level: StatusLevel, text: String
  ) -> StatusRecordID? {
    sent.append(Sent(delivery: delivery, level: level, text: text))

    lastRecord += 1
    return lastRecord
  }

  /// A route that records into this host, as the pane's own window would show the outcome. It
  /// holds the host strongly, so a test that drops the applet's host still sees the outcome.
  public func outcomeRoute() -> (any AppletOutcomeRoute)? {
    RecordingOutcomeRoute(host: self)
  }

  /// The banner notices the applet raised or cleared, in order. A clear records nil.
  public private(set) var banners: [LoadFailureNotice?] = []

  public func applet(_ applet: any Applet, loadFailure notice: LoadFailureNotice?) {
    banners.append(notice)
  }

  public func appletDidExit(_ applet: any Applet) { exited = true }

  /// Runs inside each change report, as the window's own handler does. A test reads the applet's
  /// state there to show what the window would have seen at the moment of the report.
  public var onChange: ((any Applet) -> Void)?

  public func appletDidChange(_ applet: any Applet) {
    changes += 1
    onChange?(applet)
  }

  public func appletTabsDidChange(_ applet: any Applet, change: AppletTabChange) {
    tabChanges += 1
    tabChangeValues.append(change)
    onTabChange?(applet, change)
  }

  /// The menus the host hands out, by tab. A tab with none gets no menu, and every request is
  /// recorded.
  public var tabMenus: [AppletTabID: NSMenu] = [:]
  public private(set) var menuRequests: [AppletTabID] = []

  public func applet(_ applet: any Applet, menuForTab tab: AppletTabID) -> NSMenu? {
    menuRequests.append(tab)
    return tabMenus[tab]
  }

  /// The permissions asked for, and the answer each gets.
  public var permissions: [AppletPermissionRequest] = []

  /// The lifetime each permission question carried, in the same order.
  public var permissionLifetimes: [LinkLifetime?] = []
  public var permissionAnswer = AppletPermissionAnswer.deny

  public func applet(
    _ applet: any Applet, askPermission request: AppletPermissionRequest, lifetime: LinkLifetime?
  ) async -> AppletPermissionAnswer {
    permissions.append(request)
    permissionLifetimes.append(lifetime)

    return permissionAnswer
  }

  /// The questions about unsaved work the applet asked, in order, and the lifetime each carried.
  public var unsavedQuestions: [AppletUnsavedQuestion] = []
  public var unsavedLifetimes: [LinkLifetime] = []

  /// The answer to every question about unsaved work. A test sets it before the close.
  public var unsavedAnswer = AppletUnsavedAnswer.cancel

  /// Signals each question about unsaved work as it is asked.
  public let unsavedAsked = AsyncStream.makeStream(of: Void.self)

  /// Runs while each question about unsaved work is up, before its answer, with the count of
  /// questions so far. A test acts here as a program does while the user reads the question.
  public var whileUnsavedAsked: ((Int) -> Void)?

  public func applet(
    _ applet: any Applet, askUnsaved question: AppletUnsavedQuestion, lifetime: LinkLifetime
  ) async -> AppletUnsavedAnswer {
    unsavedQuestions.append(question)
    unsavedLifetimes.append(lifetime)
    unsavedAsked.continuation.yield()
    whileUnsavedAsked?(unsavedQuestions.count)

    return unsavedAnswer
  }

  /// The waits for saves the applet asked for, in order.
  public var saveWaits: [AppletSaveWait] = []

  /// What the user picks at each wait, in order. A wait with no answer left lasts until its saves
  /// end.
  public var saveWaitAnswers: [AppletSaveWaitAnswer] = []

  /// Signals each wait as it is shown.
  public let savesAwaited = AsyncStream.makeStream(of: Void.self)

  /// The calls around a save's own questions, in order.
  public var savePrompts: [Bool] = []

  public func applet(_ applet: any Applet, awaitSaves wait: AppletSaveWait, lifetime: LinkLifetime)
    async -> AppletSaveWaitAnswer
  {
    saveWaits.append(wait)
    savesAwaited.continuation.yield()

    if !saveWaitAnswers.isEmpty { return saveWaitAnswers.removeFirst() }

    while !wait.isOver() { await wait.untilOver() }

    return lifetime.hasEnded ? .cancel : .ended
  }

  public func applet(_ applet: any Applet, savePrompting: Bool) {
    savePrompts.append(savePrompting)
  }

  public func applet(
    _ applet: any Applet, confirm request: AppletConfirmation, lifetime: LinkLifetime?
  ) async -> Bool {
    confirmations.append(request)
    confirmLifetimes.append(lifetime)
    questions.continuation.yield()

    if holdsQuestions {
      let handler = lifetime.map { lifetime in
        lifetime.onEnd { [weak self] in
          guard let self, heldLifetime === lifetime else { return }

          pendingAnswer?.resume(returning: false)
          pendingAnswer = nil
          heldLifetime = nil
        }
      }

      let held = await withCheckedContinuation {
        pendingAnswer = $0
        heldLifetime = lifetime
      }

      lifetime?.removeHandler(handler ?? nil)

      return held
    }

    return answer
  }

  /// The lifetime of the question that waits in `pendingAnswer`. Ending it answers that question
  /// as a cancel, as the window's sheet does.
  private var heldLifetime: LinkLifetime?

  public func applet(_ applet: any Applet, open file: URL) {
    openedFiles.append(file)
  }

  /// Stands for the window's check of a shown path. A test holds or fails it here, and false means
  /// the check found nothing to open.
  public var checkShownPath: (String) async -> Bool = { _ in true }

  public func applet(_ applet: any Applet, openShown shown: ShownPath) async {
    guard await checkShownPath(shown.path), !shown.lifetime.hasEnded, shown.admit() else { return }

    openedFiles.append(URL(fileURLWithPath: shown.path, isDirectory: false))
  }

  /// The links the applet asked the pane to open, in order, with the request each came in.
  public private(set) var requests: [LinkRequest] = []
  public var openedLinks: [URL] { requests.map(\.url) }
  public var linkOutcome = LinkOpenOutcome.opened

  /// When set, a link waits here until a test answers it, as a question the window asks would.
  public var holdsLinks = false
  public var pendingLink: CheckedContinuation<LinkOpenOutcome, Never>?

  public func applet(_ applet: any Applet, openLink request: LinkRequest) async -> LinkOpenOutcome {
    requests.append(request)

    if holdsLinks {
      return await withCheckedContinuation { pendingLink = $0 }
    }

    return linkOutcome
  }

  /// The budgets a program's moves spend, and the sources that ran out, in order. A test sets the
  /// budgets' clock to refill them.
  public let budgets = ProgramBudgets()
  public private(set) var refusedSources: [ProgramBudgetSource] = []

  public func applet(
    _ applet: any Applet, take kind: ProgramBudgetKind, for source: ProgramBudgetSource?,
    move: () -> Bool
  ) throws(AppletCommandError) -> Bool {
    guard let source else { throw AppletCommandError(.failed, ProgramBudgetKind.noSourceText) }

    switch budgets.take(kind, for: source.key, move: move) {
    case .moved: return true
    case .notMoved: return false

    case .refused(let first):
      if first { refusedSources.append(source) }

      throw AppletCommandError(.rateLimited, kind.refusalText)
    }
  }

  public func applet(
    _ applet: any Applet, secondsUntilTurn kind: ProgramBudgetKind, for source: ProgramBudgetSource?
  ) -> TimeInterval? {
    guard let source else { return .infinity }

    return budgets.secondsUntilTurn(kind, for: source.key)
  }

  public func applet(
    _ applet: any Applet, noteRefusal kind: ProgramBudgetKind, for source: ProgramBudgetSource?
  ) {
    guard let source, budgets.noteRefusal(kind, for: source.key) else { return }

    refusedSources.append(source)
  }

  public func issueCloseStamp() -> UInt64 {
    lastStamp += 1
    return lastStamp
  }

  /// A terminal session an applet reported, by its spawned process.
  public struct Session: Equatable {
    public let tab: AppletTabID
    public let pid: pid_t
    public let started: Int
  }

  /// The sessions applets reported starting, and those they reported ending, oldest first.
  public private(set) var startedSessions: [Session] = []
  public private(set) var endedSessions: [Session] = []

  public func applet(
    _ applet: any Applet, sessionStarted tab: AppletTabID, pid: pid_t, started: Int,
    generation: UInt64
  ) {
    startedSessions.append(Session(tab: tab, pid: pid, started: started))
  }

  public func applet(_ applet: any Applet, sessionEnded tab: AppletTabID, pid: pid_t, started: Int)
  {
    endedSessions.append(Session(tab: tab, pid: pid, started: started))
  }
}

/// The route `RecordingHost` hands out. It records each outcome as a user-origin notice.
@MainActor
private final class RecordingOutcomeRoute: AppletOutcomeRoute {
  private let host: RecordingHost

  init(host: RecordingHost) {
    self.host = host
  }

  func deliver(_ notice: AppletNotice) {
    host.record(notice)
  }
}

extension RecordingHost {
  fileprivate func record(_ notice: AppletNotice) {
    sent.append(
      Sent(
        delivery: AppletAlerts.delivery(of: notice, origin: .user), level: notice.level,
        text: notice.text))
  }
}
