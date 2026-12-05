import AppKit
import Foundation
import ScriptHost

/// The menu bar extras of controller runs, one `NSStatusItem` for each icon.
///
/// An untinted icon is a template, so macOS draws it in the menu bar's own color. A tinted icon
/// takes one of two routes. The palette route draws the symbol in its color as a non-template
/// image, and redraws it when the menu bar's appearance changes. The template route keeps the
/// symbol a template and sets the button's `contentTintColor`. The real screen decides which one
/// shows a color. See `TintRoute.standard`.
@MainActor
public final class StatusItemMenuBar: MenuBarPresenting {
  /// How a tinted icon is drawn.
  public enum TintRoute: String, Sendable {
    /// A non-template symbol in a palette configuration of the tint's dynamic system color.
    case palette

    /// A template symbol with the button's `contentTintColor` set.
    case template

    /// The route the real-screen check picked. A template symbol with `contentTintColor` drew no
    /// color in a status item, and a palette configuration did.
    public static let standard = TintRoute.palette
  }

  private final class Entry {
    let item: NSStatusItem
    var state: MenuBarIconState
    var label: String
    var observers: [NSObjectProtocol] = []
    var appearance: NSKeyValueObservation?
    var visibility: NSKeyValueObservation?

    /// True while a hide has been reported and the icon has not shown since.
    var isHidden = false

    init(item: NSStatusItem, state: MenuBarIconState, label: String) {
      self.item = item
      self.state = state
      self.label = label
    }
  }

  private var entries: [UInt64: Entry] = [:]
  private let route: TintRoute

  /// How often a live icon is checked again. macOS moves a status item off screen when the bar
  /// fills, and posts no notification a window observer reliably sees, so the check also runs on
  /// a timer while any icon is up.
  static let recheckInterval: TimeInterval = 2
  private var cancelRecheck: (() -> Void)?

  /// What the check reads of the screen and the item. Only a test replaces it.
  private let observe: @MainActor (NSStatusItem) -> Observation

  /// Waits the given seconds, runs its closure once, and returns a function that cancels the wait.
  /// Only a test replaces it, so no test waits on a real timer.
  private let schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

  public var onHidden: ((UInt64) -> Void)?

  public init(
    route: TintRoute = .standard,
    observe: @escaping @MainActor (NSStatusItem) -> Observation =
      StatusItemMenuBar.liveObservation,
    schedule: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      StatusItemMenuBar.liveSchedule
  ) {
    self.route = route
    self.observe = observe
    self.schedule = schedule
  }

  public func hasSymbol(_ name: String) -> Bool {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
  }

  public func show(icon id: UInt64, state: MenuBarIconState, label: String) {
    if let entry = entries[id] {
      entry.state = state
      entry.label = label
      draw(entry)

      return
    }

    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let entry = Entry(item: item, state: state, label: label)

    entries[id] = entry
    draw(entry)
    watch(entry, id: id)
    startRechecking()
  }

  public func remove(icon id: UInt64) {
    guard let entry = entries.removeValue(forKey: id) else { return }

    for observer in entry.observers { NotificationCenter.default.removeObserver(observer) }

    entry.appearance?.invalidate()
    entry.visibility?.invalidate()
    NSStatusBar.system.removeStatusItem(entry.item)

    if entries.isEmpty {
      cancelRecheck?()
      cancelRecheck = nil
    }
  }

  private func startRechecking() {
    guard cancelRecheck == nil else { return }

    cancelRecheck = schedule(Self.recheckInterval) { [weak self] in
      guard let self else { return }

      self.cancelRecheck = nil

      for id in self.entries.keys { self.evaluateVisibility(id) }

      if !self.entries.isEmpty { self.startRechecking() }
    }
  }

  public static func liveSchedule(
    _ seconds: TimeInterval, _ fire: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
      MainActor.assumeIsolated { fire() }
    }

    return { timer.invalidate() }
  }

  /// The icons now up, by run. Tests read it.
  var iconCount: Int { entries.count }

  /// The status item of a run's icon. A test reads its button.
  func statusItem(of id: UInt64) -> NSStatusItem? { entries[id]?.item }

  /// The color of a tint, as a dynamic system color.
  static func color(of tint: MenuBarTint) -> NSColor {
    switch tint {
    case .red: return .systemRed
    case .orange: return .systemOrange
    case .yellow: return .systemYellow
    case .green: return .systemGreen
    case .blue: return .systemBlue
    case .purple: return .systemPurple
    }
  }

  // MARK: Drawing

  private func draw(_ entry: Entry) {
    guard let button = entry.item.button else { return }

    let base = NSImage(systemSymbolName: entry.state.symbol, accessibilityDescription: entry.label)

    button.toolTip = entry.label
    button.setAccessibilityLabel(entry.label)
    button.setAccessibilityValue(entry.state.tint.map { "tinted \($0.rawValue)" })
    button.contentTintColor = nil

    guard let tint = entry.state.tint else {
      base?.isTemplate = true
      button.image = base

      return
    }

    switch route {
    case .palette:
      let configuration = NSImage.SymbolConfiguration(paletteColors: [Self.color(of: tint)])
      let colored = base?.withSymbolConfiguration(configuration)

      colored?.isTemplate = false
      button.image = colored

    case .template:
      base?.isTemplate = true
      button.image = base
      button.contentTintColor = Self.color(of: tint)
    }
  }

  // MARK: Watching

  /// Follows the two things that change what the icon needs: the menu bar's appearance, which
  /// redraws a palette image, and whether macOS shows the icon at all.
  private func watch(_ entry: Entry, id: UInt64) {
    guard let button = entry.item.button else { return }

    entry.appearance = button.observe(\.effectiveAppearance, options: [.new]) {
      [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, let entry = self.entries[id] else { return }

        self.draw(entry)
      }
    }

    entry.visibility = entry.item.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.evaluateVisibility(id) }
    }

    let center = NotificationCenter.default

    for name in [
      NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification,
      NSWindow.didChangeScreenNotification,
    ] {
      let observer = center.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] note in
        let window = note.object as? NSWindow

        MainActor.assumeIsolated {
          guard let self, let window, window === self.entries[id]?.item.button?.window else {
            return
          }

          self.evaluateVisibility(id)
        }
      }

      entry.observers.append(observer)
    }

    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated { self?.evaluateVisibility(id) }
    }
  }

  /// What the check reads: the item, its window, the screens, and whether the menu bar itself is
  /// on screen.
  public struct Observation: Equatable {
    public var itemVisible: Bool
    public var windowFrame: CGRect?
    public var windowShowing: Bool
    public var screens: [CGRect]
    public var barShowing: Bool

    public init(
      itemVisible: Bool, windowFrame: CGRect?, windowShowing: Bool, screens: [CGRect],
      barShowing: Bool
    ) {
      self.itemVisible = itemVisible
      self.windowFrame = windowFrame
      self.windowShowing = windowShowing
      self.screens = screens
      self.barShowing = barShowing
    }
  }

  public static func liveObservation(_ item: NSStatusItem) -> Observation {
    let window = item.button?.window

    return Observation(
      itemVisible: item.isVisible, windowFrame: window?.frame,
      windowShowing: window?.occlusionState.contains(.visible) == true,
      screens: NSScreen.screens.map(\.frame), barShowing: menuBarIsShowing())
  }

  /// Whether the menu bar itself is on screen. It is not while it auto-hides in a full screen
  /// window, while the display sleeps, and while the screen is locked or the session is not on the
  /// console. Every item's window lies off screen or occluded then, so none of them is hidden.
  static func menuBarIsShowing() -> Bool {
    guard NSMenu.menuBarVisible(), CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return false }

    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }

    let onConsole = session["kCGSSessionOnConsoleKey"] as? Bool ?? true
    let locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false

    return onConsole && !locked
  }

  /// Whether macOS shows the icon, or nil when the check cannot tell, such as while the menu bar
  /// itself is not showing. A hidden item is one the user
  /// turned off, one that did not fit in a crowded bar, or one under the notch. macOS reports the
  /// crowded and the notched case as an item whose window lies off every screen.
  static func isShown(_ observation: Observation) -> Bool? {
    guard observation.barShowing else { return nil }

    guard observation.itemVisible else { return false }

    guard let frame = observation.windowFrame, frame.width > 0 else { return nil }

    guard observation.screens.contains(where: { $0.intersects(frame) }) else { return false }

    return observation.windowShowing
  }

  private func evaluateVisibility(_ id: UInt64) {
    guard let entry = entries[id], let shown = Self.isShown(observe(entry.item)) else { return }

    if shown {
      entry.isHidden = false

      return
    }

    guard !entry.isHidden else { return }

    entry.isHidden = true
    onHidden?(id)
  }
}
