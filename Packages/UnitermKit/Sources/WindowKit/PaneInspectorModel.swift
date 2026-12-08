import AppKit
import AppletKit
import Foundation
import PaneModel
import ScriptHost

/// What the Pane Inspector reads, when it reads, and what it reads it from.
///
/// The model holds a target by window identity and node ID, never by a path, an index, or the window
/// server's number. A window's script ID is never reused in a launch, so a target whose window
/// closed shows as gone and never lands on a window opened later. Following is the default: the
/// target is then the focused pane of the window that was key last.
///
/// Reading is a local main-thread read that changes nothing. While the panel is hidden the model
/// holds no observer and runs no timer. While it shows, an announced change marks the model dirty,
/// and one read runs at the end of the turn however many changes came. A timer marks it dirty too,
/// about once a second, for changes that announce nothing, such as a description. A read that finds
/// the inspection unchanged tells nobody.
@MainActor
final class PaneInspectorModel {
  enum Target: Equatable {
    case following
    /// A pane chosen in pick mode, and the tab the click landed on, when it landed on one. The
    /// tab is held by its ID, so a tab that closes shows as gone while the pane stays shown.
    case picked(window: UInt64, pane: NodeID, tab: AppletTabID?)
  }

  /// Runs an action at the end of the current turn.
  typealias Schedule = @MainActor (@escaping @MainActor () -> Void) -> Void

  /// Starts a repeating timer and returns its cancel.
  typealias StartTimer =
    @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void

  static let pollInterval: TimeInterval = 1

  static let endOfTurn: Schedule = { action in
    DispatchQueue.main.async { MainActor.assumeIsolated { action() } }
  }

  static let systemTimer: StartTimer = { interval, action in
    let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
      MainActor.assumeIsolated { action() }
    }

    return { timer.invalidate() }
  }

  private let windows: WindowSet
  private let schedule: Schedule
  private let startTimer: StartTimer

  private(set) var target = Target.following

  /// The tab sections the user opened or closed by hand, over the selected and picked tabs'
  /// defaults. The model owns it, since it decides which tabs the snapshot reads.
  private(set) var overrides: [String: Bool] = [:]
  private(set) var inspection = PaneInspection.empty
  private(set) var isActive = false

  /// Reads that built an inspection, and the ones that found it changed. A test counts them.
  private(set) var readCount = 0
  private(set) var changeCount = 0

  /// Runs when a read found the inspection changed. The panel redraws.
  var onChange: (() -> Void)?

  private var observer: ChangeObservers.Token?
  private var cancelTimer: (@MainActor () -> Void)?
  private var isDirty = false

  init(
    windows: WindowSet, schedule: @escaping Schedule = PaneInspectorModel.endOfTurn,
    startTimer: @escaping StartTimer = PaneInspectorModel.systemTimer
  ) {
    self.windows = windows
    self.schedule = schedule
    self.startTimer = startTimer
  }

  /// Turns the model on or off with the panel's visibility. Hidden means nothing runs at all.
  func setActive(_ active: Bool) {
    guard active != isActive else { return }

    isActive = active

    guard active else {
      observer = nil
      cancelTimer?()
      cancelTimer = nil
      isDirty = false
      inspection = .empty

      return
    }

    observer = windows.paneChanges.add { [weak self] in self?.markDirty() }
    cancelTimer = startTimer(Self.pollInterval) { [weak self] in self?.markDirty() }

    read()
  }

  func follow() {
    target = .following
    markDirty()
  }

  /// A pick opens its tab, whatever the user did by hand before.
  func pick(window: UInt64, pane: NodeID, tab: AppletTabID? = nil) {
    if let tab { overrides[PaneInspection.tabSectionID(tab)] = nil }

    target = .picked(window: window, pane: pane, tab: tab)
    markDirty()
  }

  /// Opens or closes one tab section by hand. The next read reads that tab's sections, or skips them.
  func setExpanded(_ sectionID: String, _ open: Bool) {
    overrides[sectionID] = open
  }

  /// Whether a tab section shows open in the current inspection.
  func isExpanded(_ sectionID: String) -> Bool {
    inspection.sections.first { $0.id == sectionID }?.isExpanded ?? false
  }

  /// Asks for a read at the end of this turn. Any number of calls in a turn make one read.
  func markDirty() {
    guard isActive, !isDirty else { return }

    isDirty = true

    schedule { [weak self] in
      guard let self, self.isDirty else { return }

      self.isDirty = false
      self.read()
    }
  }

  /// Reads the target now. The panel calls it when it opens, so it never shows a stale pane.
  func read() {
    guard isActive else { return }

    readCount += 1

    let next = resolve()

    guard next != inspection else { return }

    inspection = next
    changeCount += 1
    onChange?()
  }

  private func resolve() -> PaneInspection {
    switch target {
    case .following:
      guard let controller = windows.launchAnchorController else { return .empty }

      return inspect(controller, pane: controller.focusedPane, pickedTab: nil)

    case .picked(let window, let pane, let tab):
      guard let controller = windows.controller(forScriptWindow: window) else {
        return .gone(window: window, pane: pane)
      }

      return inspect(controller, pane: pane, pickedTab: tab)
    }
  }

  private func inspect(
    _ controller: MainWindowController, pane: NodeID, pickedTab: AppletTabID?
  ) -> PaneInspection {
    let expansion = TabExpansion(overrides: overrides, picked: pickedTab)

    guard
      let snapshot = controller.snapshot(
        of: pane, reading: PaneInspection.readFields, expanding: expansion)
    else {
      return .gone(window: controller.scriptWindowID, pane: pane)
    }

    return PaneInspection.build(from: snapshot, pickedTab: pickedTab, overrides: overrides)
  }
}
