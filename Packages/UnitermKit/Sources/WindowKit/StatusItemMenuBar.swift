import AppKit
import AppletKit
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
    var label: ControllerNameParts
    var observers: [NSObjectProtocol] = []
    var appearance: NSKeyValueObservation?
    var visibility: NSKeyValueObservation?

    /// True while a hide has been reported and the icon has not shown since.
    var isHidden = false

    /// The drop-down. It is built from app-side state alone, so opening it never asks the
    /// controller. uniterm's own items are made once and keep their place for the entry's life.
    let menu = NSMenu()
    let header: NSMenuItem
    let topSeparator = NSMenuItem.separator()
    let bottomSeparator = NSMenuItem.separator()
    let revoke: NSMenuItem

    /// The items of the script's part, or of the stopped line in its place.
    var scriptItems: [NSMenuItem] = []
    var rows: [MenuBarRow] = []
    var stopped = false
    var hasTerminal = false

    init(item: NSStatusItem, state: MenuBarIconState, label: ControllerNameParts) {
      self.item = item
      self.state = state
      self.label = label

      header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
      revoke = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    }
  }

  /// The target of every actionable item. An item's action names this object, never the controller.
  @MainActor
  private final class Actions: NSObject {
    weak var owner: StatusItemMenuBar?

    @objc func choose(_ item: NSMenuItem) {
      guard let pick = item.representedObject as? Pick else { return }

      owner?.choose(pick, item: item)
    }

    @objc func revoke(_ item: NSMenuItem) {
      guard let id = item.representedObject as? NSNumber else { return }

      owner?.revoke(id.uint64Value)
    }
  }

  /// What choosing an item records: the icon, the command, and an entry's value.
  private final class Pick: NSObject {
    let icon: UInt64
    let command: String
    let value: String?

    init(icon: UInt64, command: String, value: String?) {
      self.icon = icon
      self.command = command
      self.value = value
    }
  }

  private let actions = Actions()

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
  public var onChoose: ((UInt64, String, String?) -> Void)?
  public var onRevoke: ((UInt64) -> Void)?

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

    actions.owner = self
  }

  public func hasSymbol(_ name: String) -> Bool {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
  }

  public func show(icon id: UInt64, state: MenuBarIconState, label: ControllerNameParts) {
    if let entry = entries[id] {
      entry.state = state
      entry.label = label
      draw(entry)
      nameLines(entry)

      return
    }

    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let entry = Entry(item: item, state: state, label: label)

    entries[id] = entry
    buildMenu(entry, id: id)
    draw(entry)
    watch(entry, id: id)
    startRechecking()
  }

  public func remove(icon id: UInt64) {
    guard let entry = entries.removeValue(forKey: id) else { return }

    for observer in entry.observers { NotificationCenter.default.removeObserver(observer) }

    entry.appearance?.invalidate()
    entry.visibility?.invalidate()
    entry.item.menu = nil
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

  /// How much of its color a stopped controller's icon keeps. A palette image is not a template, so
  /// the button's disabled look alone would leave a tinted symbol at full strength.
  static let stoppedAlpha: CGFloat = 0.4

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

    let base = NSImage(
      systemSymbolName: entry.state.symbol, accessibilityDescription: entry.label.full)

    let stoppedNote = entry.stopped ? "stopped" : nil
    let values = [entry.state.tint.map { "tinted \($0.rawValue)" }, stoppedNote].compactMap { $0 }

    button.toolTip = entry.stopped ? "\(entry.label.full), stopped" : entry.label.full
    button.setAccessibilityLabel(entry.label.full)
    button.setAccessibilityValue(values.isEmpty ? nil : values.joined(separator: ", "))
    button.contentTintColor = nil
    button.appearsDisabled = entry.stopped
    button.alphaValue = entry.stopped ? Self.stoppedAlpha : 1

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

  // MARK: The drop-down

  /// The items the user sees, top to bottom, for tests.
  func menu(of id: UInt64) -> NSMenu? { entries[id]?.menu }

  public func setMenu(icon id: UInt64, rows: [MenuBarRow]) {
    guard let entry = entries[id] else { return }

    entry.rows = rows
    rebuild(entry, id: id)
  }

  public func setStopped(icon id: UInt64, stopped: Bool, hasTerminal: Bool) {
    guard let entry = entries[id] else { return }

    entry.stopped = stopped
    entry.hasTerminal = hasTerminal
    draw(entry)
    rebuild(entry, id: id)
  }

  private static func appIcon() -> NSImage {
    let icon = (NSApplication.shared.applicationIconImage.copy() as? NSImage) ?? NSImage()

    icon.size = NSSize(width: 16, height: 16)

    return icon
  }

  /// Makes uniterm's own lines. They name the controller in text uniterm draws, and the script has
  /// no element that reaches them.
  private func buildMenu(_ entry: Entry, id: UInt64) {
    entry.menu.autoenablesItems = false

    nameLines(entry)

    entry.header.image = Self.appIcon()
    entry.header.isEnabled = false
    entry.header.identifier = NSUserInterfaceItemIdentifier("menu-bar-header")

    entry.revoke.subtitle = PaneControlMark.connectionRevocationReach
    entry.revoke.image = Self.appIcon()
    entry.revoke.target = actions
    entry.revoke.action = #selector(Actions.revoke(_:))
    entry.revoke.representedObject = NSNumber(value: id)
    entry.revoke.identifier = NSUserInterfaceItemIdentifier("menu-bar-revoke")

    entry.menu.addItem(entry.header)
    entry.menu.addItem(entry.topSeparator)
    entry.menu.addItem(entry.revoke)
    entry.item.menu = entry.menu
  }

  /// Gives the header and the Revoke line the controller's name. The drawn text is bounded so the
  /// drop-down stays about as wide as a system one. The tooltip and the accessibility label carry the
  /// full name.
  private func nameLines(_ entry: Entry) {
    let drawn = PaletteText.neutralized(entry.label.drawn)
    let full = entry.label.full

    entry.header.title = drawn
    entry.header.toolTip = full
    entry.header.setAccessibilityLabel(full)
    entry.revoke.title = "Revoke \(drawn)"
    entry.revoke.toolTip = "Revoke \(full)"
    entry.revoke.setAccessibilityLabel("Revoke \(full)")
  }

  /// Replaces the items between uniterm's header and its Revoke line. The header and the Revoke
  /// line are the same items throughout, so they keep their order while the menu is open.
  private func rebuild(_ entry: Entry, id: UInt64) {
    for item in entry.scriptItems { entry.menu.removeItem(item) }

    let content: [NSMenuItem]

    if entry.stopped {
      content = [stoppedLine(entry)]
    } else {
      let titles = entry.rows.filter { if case .title = $0 { return true } else { return false } }
      let rest = entry.rows.filter { if case .title = $0 { return false } else { return true } }

      content = (titles + rest).flatMap { items(for: $0, icon: id, entry: entry) }
    }

    let hasBottom = entry.menu.index(of: entry.bottomSeparator) >= 0

    if content.isEmpty, hasBottom {
      entry.menu.removeItem(entry.bottomSeparator)
    } else if !content.isEmpty, !hasBottom {
      entry.menu.insertItem(entry.bottomSeparator, at: entry.menu.index(of: entry.revoke))
    }

    var index = entry.menu.index(of: entry.topSeparator) + 1

    for item in content {
      entry.menu.insertItem(item, at: index)
      index += 1
    }

    entry.scriptItems = content
  }

  private func stoppedLine(_ entry: Entry) -> NSMenuItem {
    let text =
      entry.hasTerminal
      ? SuspensionWording.stoppedByShellUnnamed : SuspensionWording.stoppedNoTerminalUnnamed
    let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")

    item.isEnabled = false
    item.image = Self.appIcon()
    item.identifier = NSUserInterfaceItemIdentifier("menu-bar-stopped")

    return item
  }

  private func items(for row: MenuBarRow, icon id: UInt64, entry: Entry) -> [NSMenuItem] {
    switch row {
    case .title(let text, let value):
      let shown = PaletteText.neutralized(text)
      let item = NSMenuItem(title: shown, action: nil, keyEquivalent: "")

      item.view = Self.titleView(title: shown, value: value.map(PaletteText.neutralized))

      return [item]

    case .status(let text):
      let item = NSMenuItem(title: PaletteText.neutralized(text), action: nil, keyEquivalent: "")

      item.isEnabled = false

      return [item]

    case .heading(let text):
      return [NSMenuItem.sectionHeader(title: PaletteText.neutralized(text))]

    case .separator:
      return [NSMenuItem.separator()]

    case .action(let command, let title):
      return [pickable(PaletteText.neutralized(title), icon: id, command: command, value: nil)]

    case .choices(let command, let selected, let entries):
      return entries.map { entry in
        let item = pickable(
          PaletteText.neutralized(entry.title), icon: id, command: command, value: entry.value,
          symbol: entry.symbol)

        item.state = entry.value == selected ? .on : .off

        return item
      }

    case .list(let command, let entries):
      return entries.map {
        pickable(
          PaletteText.neutralized($0.title), icon: id, command: command, value: $0.value,
          symbol: $0.symbol)
      }
    }
  }

  /// An item the user can choose. It never takes a state change of its own: the checkmark of a
  /// group moves only when the script's next layout selects another entry.
  private func pickable(
    _ title: String, icon id: UInt64, command: String, value: String?, symbol: String? = nil
  ) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(Actions.choose(_:)), keyEquivalent: "")

    item.target = actions
    item.representedObject = Pick(icon: id, command: command, value: value)

    if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
      image.isTemplate = true
      item.image = image
    }

    return item
  }

  /// The title row: the script's title on the left and its value on the right, in normal text and
  /// with nothing to highlight, as a system drop-down's heading row reads.
  private static func titleView(title: String, value: String?) -> NSView {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 22))
    let name = NSTextField(labelWithString: title)

    name.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    name.lineBreakMode = .byTruncatingTail
    name.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(name)

    var constraints = [
      name.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
      name.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    ]

    if let value {
      let shown = NSTextField(labelWithString: value)

      shown.font = NSFont.menuFont(ofSize: 0)
      shown.textColor = .secondaryLabelColor
      shown.alignment = .right
      shown.translatesAutoresizingMaskIntoConstraints = false
      shown.setContentCompressionResistancePriority(.required, for: .horizontal)
      view.addSubview(shown)

      constraints += [
        shown.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
        shown.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        name.trailingAnchor.constraint(lessThanOrEqualTo: shown.leadingAnchor, constant: -12),
      ]
    } else {
      constraints.append(name.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor))
    }

    NSLayoutConstraint.activate(constraints)
    view.autoresizingMask = [.width]
    view.setAccessibilityElement(true)
    view.setAccessibilityLabel([title, value].compactMap { $0 }.joined(separator: ", "))
    view.setAccessibilityIdentifier("menu-bar-title")

    return view
  }

  private func choose(_ pick: Pick, item: NSMenuItem) {
    guard let entry = entries[pick.icon], entry.scriptItems.contains(where: { $0 === item })
    else { return }

    onChoose?(pick.icon, pick.command, pick.value)
  }

  private func revoke(_ id: UInt64) {
    guard entries[id] != nil else { return }

    onRevoke?(id)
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
