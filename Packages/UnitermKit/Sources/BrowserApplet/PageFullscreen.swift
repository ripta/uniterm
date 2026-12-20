import AppKit
import AppletKit
import StatusKit
import WebKit

/// What the charge and the preference switch need from the tab around them.
@MainActor
protocol PageFullscreenOwner: AnyObject {
  /// The program whose input the page last answered, or nil when the user's own came after.
  var fullscreenProgram: ProgramInput? { get }

  /// Switches the web view's element fullscreen preference.
  func setFullscreenEnabled(_ enabled: Bool)

  /// Waits until the page has handled the activation a program gave it, uses up what is left of it,
  /// and answers whether the page was then seen to hold none. It answers once, and answers false
  /// when the page does not say in time.
  func useUpActivation(_ answer: @escaping @MainActor (Bool) -> Void)

  /// How long until the program may take an Opening turn, or nil when it may now.
  func fullscreenWait(for source: ProgramBudgetSource?) -> TimeInterval?

  /// Spends one Opening turn through the host's gate. It throws when the gate refuses.
  func chargeEntry(for source: ProgramBudgetSource?) throws(AppletCommandError)

  /// Posts the limit line once for the stretch, and spends nothing.
  func noteBudgetRefusal(for source: ProgramBudgetSource?)

  /// Asks WebKit's fullscreen window to leave, as the user's Esc does, and starts the bound.
  func endRefusedEntry()
}

/// The bound a program's fullscreen is under.
///
/// Every entry that answers a program spends one Opening turn, through the host's gate, when the
/// web view reports that it is entering. While the page's latest input is a program's and that
/// program has no turn left, the preference is off, so the page cannot enter at all. The
/// preference changes only while the page is out of fullscreen, and comes back on at the user's next
/// input or when the program has a turn again. An entry the gate refuses anyway, because the last
/// turn went elsewhere in between, is ended.
///
/// One load may have the preference on though the budget says off: a load that replaces the tab's
/// document, once the old document is seen to hold no activation. See `loadStarting`.
@MainActor
final class PageFullscreen {
  weak var owner: (any PageFullscreenOwner)?

  /// The state the web view last reported.
  private(set) var state = WKWebView.FullscreenState.notInFullscreen

  /// What the budget says the preference is. A new web view starts on.
  private(set) var isEnabled = true

  /// What the web view's preference was last set to. It differs from `isEnabled` while a load holds
  /// the preference on, and while the page is fullscreen, when nothing switches it.
  private var applied = true

  /// One stretch in which the preference was off for a program, kept after it ends so a report that
  /// arrives late is still judged against it.
  struct Stretch: Equatable {
    var source: ProgramBudgetSource?
    var since: Date
    var until: Date?
    var markedAt: Date

    /// When later input took the page's activation over: the user's, or that of a program with a
    /// turn. A request that fails after it answers that input.
    var takenOverAt: Date?

    /// Whether the document the program's input went to is gone. The next one holds no activation
    /// of the program's, so a request it makes fails for a reason of its own.
    var documentGone = false
  }

  private(set) var lastStretch: Stretch?

  /// How long activation lasts after the input that gave it, and how much later a failed request may
  /// be heard of. WebKit fires the event at the page's next rendering, so the time it carries is
  /// after the failure. The slack never reaches past the user's input.
  static let activationLifetime: TimeInterval = 5
  static let tolerance: TimeInterval = 0.5

  /// How long one load may hold the preference on. A load that stalls gives it back then, and the
  /// frames it makes later have no fullscreen functions. A policy value with no setting.
  static let loadHoldLimit = Duration.seconds(10)

  private let clock: @Sendable () -> Date
  private let schedule: HangPolicy.Schedule
  private var cancelRefill: HangPolicy.Cancel?
  private var charged = false

  /// Whether the preference is on for a load though the budget says off.
  private(set) var heldOnForLoad = false
  private var cancelHold: HangPolicy.Cancel?

  /// The load that holds the preference, once WebKit has named it.
  private var heldLoad: AnyObject?

  /// Whether another load was allowed since, and has not shown yet whether it replaces `heldLoad`.
  /// WebKit asks about a redirect as it asks about a new load, and says which it was only afterwards.
  private var nextLoadIsUnnamed = false

  /// Counts the inputs, so a check that began before the latest one counts for nothing.
  private var inputs = 0

  init(clock: @escaping @Sendable () -> Date, schedule: @escaping HangPolicy.Schedule) {
    self.clock = clock
    self.schedule = schedule
  }

  /// The tab's program mark or the user's input changed, so the preference may have to. New input
  /// ends a load's hold on the preference at once, since it gives the old page activation again.
  func inputChanged() {
    inputs += 1

    endHold()
    refresh()

    if isEnabled || owner?.fullscreenProgram == nil, lastStretch?.takenOverAt == nil {
      lastStretch?.takenOverAt = clock()
    }
  }

  /// A load that replaces the tab's document is about to be allowed. A document made while the
  /// preference is off never gets the page's fullscreen functions, even after the preference comes
  /// back, so the preference is on while the load runs.
  ///
  /// The old document goes on running until the new one arrives, which a slow server can put off for
  /// as long as it likes. So the preference comes on only once the old document is seen to hold no
  /// activation. When that cannot be shown, the load runs with the preference off.
  ///
  /// `proceed` runs once, when the load may start.
  func loadStarting(then proceed: @escaping @MainActor () -> Void) {
    if heldOnForLoad {
      nextLoadIsUnnamed = true
      armLimit()
    }

    guard !isEnabled, !heldOnForLoad, state == .notInFullscreen, let owner else {
      proceed()
      return
    }

    let before = inputs

    owner.useUpActivation { [weak self] gone in
      if gone, let self, inputs == before { hold() }

      proceed()
    }
  }

  /// WebKit named a main-frame load that started. The first one after a load was allowed is the load
  /// the hold is for, and the end of the one it replaced must not take the preference from it.
  func loadNamed(_ load: AnyObject?) {
    guard heldOnForLoad, heldLoad == nil || nextLoadIsUnnamed else { return }

    heldLoad = load
    nextLoadIsUnnamed = false
  }

  /// The server sent `load` elsewhere. It is the same load, so its end still ends the hold.
  func loadRedirected(_ load: AnyObject?) {
    guard heldLoad === load else { return }

    nextLoadIsUnnamed = false
  }

  /// A main-frame load ended. The preference goes back to what the budget says, when it is the load
  /// that held it. The end of an earlier load changes nothing.
  func loadEnded(_ load: AnyObject?) {
    guard heldOnForLoad, !nextLoadIsUnnamed, heldLoad === load else { return }

    endHold()
  }

  /// A new document took the old one's place in the tab.
  func documentChanged() {
    lastStretch?.documentGone = true
  }

  private func hold() {
    guard !isEnabled, !heldOnForLoad, state == .notInFullscreen else { return }

    heldOnForLoad = true
    heldLoad = nil
    nextLoadIsUnnamed = true

    armLimit()
    apply()
  }

  /// Gives the hold its whole limit again. A page that navigates again ends its first load, and the
  /// second has as long as the first had.
  private func armLimit() {
    cancelHold?()
    cancelHold = schedule(Self.loadHoldLimit) { [weak self] in self?.endHold() }
  }

  private func endHold() {
    cancelHold?()
    cancelHold = nil
    heldLoad = nil

    guard heldOnForLoad else { return }

    heldOnForLoad = false

    apply()
  }

  /// Sets the web view's preference to what it should be now, if it is not that already. The
  /// preference never changes while the page is fullscreen. The page leaving applies it.
  private func apply() {
    let wanted = isEnabled || heldOnForLoad

    guard state == .notInFullscreen, wanted != applied else { return }

    applied = wanted
    owner?.setFullscreenEnabled(wanted)
  }

  /// The web view reported a new state.
  func stateChanged(to new: WKWebView.FullscreenState) {
    state = new

    switch new {
    case .enteringFullscreen, .inFullscreen:
      chargeEntry()

    case .exitingFullscreen:
      charged = false

    case .notInFullscreen:
      charged = false
      refresh()

    @unknown default:
      break
    }
  }

  /// A new web view stands in. The old one's state and timer mean nothing to it, and it starts with
  /// the preference on.
  func reset() {
    cancelRefill?()
    cancelRefill = nil
    cancelHold?()
    cancelHold = nil
    heldLoad = nil

    inputs += 1
    state = .notInFullscreen
    isEnabled = true
    applied = true
    charged = false
    heldOnForLoad = false

    if var stretch = lastStretch, stretch.until == nil {
      stretch.until = clock()
      lastStretch = stretch
    }
  }

  private func chargeEntry() {
    guard !charged else { return }

    charged = true

    guard let owner, let program = owner.fullscreenProgram else { return }

    do {
      try owner.chargeEntry(for: program.source)
    } catch {
      owner.endRefusedEntry()
    }
  }

  private func refresh() {
    guard let owner else { return }

    var wanted = true
    var wait: TimeInterval?

    if let program = owner.fullscreenProgram {
      wait = owner.fullscreenWait(for: program.source)
      wanted = wait == nil
    }

    cancelRefill?()
    cancelRefill = nil

    guard state == .notInFullscreen else { return }

    if !wanted, !isEnabled, let program = owner.fullscreenProgram, var stretch = lastStretch,
      stretch.until == nil
    {
      stretch.source = program.source
      stretch.markedAt = program.markedAt
      stretch.documentGone = false
      lastStretch = stretch
    }

    if wanted != isEnabled {
      let now = clock()

      if !wanted, let program = owner.fullscreenProgram {
        lastStretch = Stretch(
          source: program.source, since: now, until: nil, markedAt: program.markedAt)
      } else if var stretch = lastStretch, stretch.until == nil {
        stretch.until = now
        lastStretch = stretch
      }

      isEnabled = wanted
    }

    apply()

    guard !wanted, let wait, wait.isFinite else { return }

    cancelRefill = schedule(.seconds(wait + 0.05)) { [weak self] in
      self?.cancelRefill = nil
      self?.refresh()
    }
  }

  /// A page reported that a fullscreen request failed at `time`. It counts as the budget's refusal
  /// only when the preference was off for a program then, and that program's input was within the
  /// life of its activation. Anything else, such as a hidden page or a frame without permission,
  /// is not the budget's to report. Returns whether it was reported.
  ///
  /// No slack reaches before the stretch or past the input that took the activation over, since a
  /// request that fails there answers someone else. The page's clock counts whole milliseconds, so
  /// those two times are read in them too.
  @discardableResult
  func refusalReported(at time: Date) -> Bool {
    guard let stretch = lastStretch, !stretch.documentGone, let owner else { return false }

    let slack = Self.tolerance

    guard time >= Self.wholeMilliseconds(stretch.since) else { return false }

    if let until = stretch.until, time > until + slack { return false }

    if let taken = stretch.takenOverAt, time >= Self.wholeMilliseconds(taken) { return false }

    let age = time.timeIntervalSince(stretch.markedAt)

    guard age <= Self.activationLifetime + slack else { return false }

    owner.noteBudgetRefusal(for: stretch.source)

    return true
  }

  private static func wholeMilliseconds(_ date: Date) -> Date {
    Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
  }
}
