import AppKit
import AppletKit
import PaneModel
import Theme

/// What the pane's control badge shows. The window builds it from its own control table and the
/// pane tree, never from the applet.
struct PaneControlMark: Equatable {
  /// What revoking a connection's controller ends, in words. The badge, the tab menu, the palette,
  /// and the menu bar's Revoke line all say it, so they agree.
  static let connectionRevocationReach = "Its grant ends in every window."

  var access: PaneAccessMode
  var driver: PaneDriverKind

  /// What pane chrome calls the controller that owns a group the pane is a member of. Nil when no
  /// live controller owns one.
  var owner: String?

  /// The pane is a member of a group that no live controller owns now.
  var inUnownedGroup: Bool

  /// What pane chrome calls each controller with authority over the pane, the ones acting from it
  /// included. Revoke All Controllers ends all of them.
  var controllers: [String] = []

  /// The owner's name split for the menu's owner line: the name, and the detail under it.
  var ownerMenuName: ControllerMenuName?

  /// One controller the user may revoke alone, with what its revoke reaches. The reach is the
  /// item's subtitle, so the user sees what a revoke ends before choosing it.
  struct Revocation: Equatable {
    let owner: GroupOwner
    let name: String

    /// The name split for the revoke item: the title, and the detail on its second line.
    var menuName: ControllerMenuName? = nil

    let reach: String

    /// What the controller's process is doing, when uniterm started it. Its Suspend or Resume item
    /// sits beside its revoke item.
    var suspend: ControllerLine?
  }

  /// The controllers with authority over the pane, one per revoke item beside Revoke All
  /// Controllers.
  var revocations: [Revocation] = []

  /// The control the pane had when the layout was saved. It is inactive until the user enables it.
  var savedIntent: PaneAccessMode?

  /// The pane holds a saved control this build cannot read. It is inert and kept as it was.
  var holdsUnreadControl = false

  var enableAvailable: Bool
  var revokeAvailable: Bool

  /// One controller with authority over the pane, with what its process is doing. Only a REPL
  /// helper or a driver that uniterm started has a target. A controller started from a shell has
  /// none, and shows only that its shell stopped it.
  struct ControllerLine: Equatable {
    enum State: Equatable {
      case running
      case suspended
      case stoppedByShell
    }

    var name: String

    /// The name split for the suspend or resume item, when the item has one.
    var menuName: ControllerMenuName? = nil

    var target: SuspendTarget?
    var state: State

    /// True when Resume has a stop to continue.
    var canResume: Bool
  }

  /// What each controller that has authority over the pane is doing, for the suspend items and the
  /// lines under the summary.
  var controllerLines: [ControllerLine] = []

  /// Where the owner's program started, as one line. It is shown and never decides anything.
  var ownerOrigin: String?

  /// A live controller the user may give the pane's group to, when the pane is a member of a group
  /// with no owner.
  struct Adoption: Equatable {
    let owner: GroupOwner
    let name: String

    /// The tabs Give Group hands over, pane by pane, for the item's subtitle. Empty says nothing.
    var tabSummary = ""
  }

  /// One line about a restored group's adoption, which the badge shows with no action.
  struct AdoptionLine: Equatable {
    enum Kind: String, Equatable {
      /// A run's request waits in Pending Requests.
      case waiting

      /// A matching group cannot be adopted as it stands, and the line says why.
      case blocked

      /// A run asked and the group's record is not its own.
      case mismatch
    }

    let kind: Kind
    let text: String
  }

  /// What a restored group's adoption says about the pane, from the live tree.
  var adoptionLines: [AdoptionLine] = []

  /// The controllers the badge offers the pane's unowned group to. It is empty when the pane is in
  /// no such group, or no controller acts in the window.
  var adoptions: [Adoption] = []

  /// What the controller's keys look like while they are live in the pane.
  struct KeyTaking: Equatable {
    struct Command: Equatable {
      let title: String
      let keys: String
    }

    /// The most commands the badge lists. The rest are counted.
    static let maximumCommands = 8

    var controller: String
    var commands: [Command]

    /// How many more commands the controller declared than the list shows.
    var more: Int

    /// The kind word each listed command carries, as the palette's rows do.
    static let kindWord = "Controller"
  }

  /// The directories a driver in the pane may have read for it, while its read grant stands.
  struct ReadTaking: Equatable {
    /// The most directories the badge lists. The rest are counted.
    static let maximumDirectories = 8

    var controller: String
    var directories: [String]

    /// How many more directories the grant holds than the list shows.
    var more: Int
  }

  /// Set while a driver in the pane holds a read grant.
  var reads: ReadTaking?

  /// Set only on the pane where the controller's keys are live: the keyboard is in the content of
  /// a body that opts in.
  var keys: KeyTaking?

  /// The badge shows only on a pane that is not in the default state. A controller acting from the
  /// pane keeps it out of that state, so Revoke All Controllers stays in pane chrome after the user
  /// disconnects the pane.
  var isShown: Bool {
    access != .disconnected || driver != .none || owner != nil || inUnownedGroup
      || !controllers.isEmpty || savedIntent != nil || !adoptionLines.isEmpty || holdsUnreadControl
  }

  /// The lines the badge's tooltip shows: the mode, the owner, the driver, and the keys the controller
  /// takes while they are live. The menu lists the keys as items of its own.
  var summary: [String] {
    var lines = summaryWithoutKeys + adoptionLines.map(\.text)

    if let keys {
      lines.append("Keys taken by \(keys.controller)")

      for command in keys.commands {
        lines.append("\(command.title): \(command.keys.isEmpty ? "palette only" : command.keys)")
      }

      if keys.more > 0 { lines.append("and \(keys.more) more") }
    }

    if let reads {
      lines.append("Files read for \(reads.controller)")
      lines += reads.directories

      if reads.more > 0 { lines.append("and \(reads.more) more") }
    }

    return lines
  }

  /// The mode, the owner, the driver, and what each controller is doing. The menu lists the keys
  /// apart from these, as items of their own.
  var summaryWithoutKeys: [String] {
    var lines: [String] = []

    switch access {
    case .remoteControlled: lines.append("Remote-controlled")
    case .disconnected: lines.append("Disconnected")
    }

    if let owner {
      lines.append("Owner: \(owner)")

      if let ownerOrigin { lines.append("Started: \(ownerOrigin)") }
    } else if inUnownedGroup {
      lines.append("Owner: none, the controller is gone")
    }

    for controller in controllers where controller != owner {
      lines.append("Controller: \(controller)")
    }

    lines.append(driver == .none ? "Driver: none" : "Driver: \(driver.rawValue)")

    for line in controllerLines {
      switch line.state {
      case .running: break
      case .suspended: lines.append(SuspensionWording.suspended(line.name))
      case .stoppedByShell: lines.append(SuspensionWording.stoppedByShell(line.name))
      }
    }

    if let savedIntent, access == .disconnected {
      lines.append("Saved as \(savedIntent.rawValue). Enable it again to resume.")
    }

    if holdsUnreadControl {
      lines.append("Holds control this version of uniterm cannot read. It is kept as it was.")
    }

    return lines
  }

  /// The value accessibility reads, and the UI tests with it.
  var accessibilityValue: String {
    [
      access.rawValue, owner.map { "owned by \($0)" },
      keys == nil ? nil : "controller taking keys",
      holdsUnreadControl ? "holds unread control" : nil,
    ].compactMap { $0 }.joined(separator: ", ")
  }
}

/// What the pane's exec strip shows: where its driver stands, and the action the user can take.
/// The window builds it from the pane's exec attachment, never from the applet or the driver.
struct PaneExecStatus: Equatable {
  var text: String

  /// Run, Restart, or Resume, or nil while nothing can be started.
  var action: String?

  /// True while the driver is suspended. The strip is the banner then, and its action is Resume.
  var isSuspended = false
}

/// The control actions the badge's menu offers. The window runs each one for this pane.
enum PaneControlAction: Equatable {
  case enable
  case disconnect
  case revoke

  /// Ends one controller's authority and leaves the pane's other controllers in place.
  case revokeOne(GroupOwner)

  /// Stops one controller uniterm started.
  case suspend(SuspendTarget)

  /// Continues one controller that is stopped.
  case resume(SuspendTarget)

  /// Gives the unowned group the pane is a member of to a live controller.
  case adopt(GroupOwner)
}

/// The view under a pane's markers. It takes the clicks the markers do not, so the gaps between
/// them behave as the markers do. It is not an accessibility element, since each marker is one.
@MainActor
final class PaneMarkerCluster: NSView {
  var onMenu: ((NSEvent?) -> Bool)?

  override var isFlipped: Bool { true }

  override var mouseDownCanMoveWindow: Bool { false }

  init() {
    super.init(frame: .zero)

    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) { _ = onMenu?(event) }
  }

  override func rightMouseDown(with event: NSEvent) {
    _ = onMenu?(event)
  }
}

/// The dashed outline over a pane that the palette's selected command will run in. It is visibly
/// unlike the focus marker's solid blue border, takes no click, and is no accessibility element.
@MainActor
final class PaneTargetOutlineView: NSView {
  static let lineWidth: CGFloat = 3

  private let shape = CAShapeLayer()

  override var isFlipped: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    wantsLayer = true
    shape.fillColor = nil
    shape.lineWidth = Self.lineWidth
    shape.lineDashPattern = [8, 5]
    layer?.addSublayer(shape)

    setAccessibilityElement(false)
    apply(.latte)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func apply(_ palette: ThemePalette) {
    shape.strokeColor = palette[.peach].cgColor
  }

  override func layout() {
    super.layout()

    shape.frame = bounds
    shape.path = CGPath(
      rect: bounds.insetBy(dx: Self.lineWidth / 2, dy: Self.lineWidth / 2), transform: nil)
  }
}

/// Hosts one applet's view inside a pane. A gutter around the applet holds the focus marker.
@MainActor
final class PaneFrameView: NSView {
  static let gutter: CGFloat = 2

  /// The badge's side, in points.
  static let badgeSize: CGFloat = 20

  let paneID: NodeID
  private(set) var applet: any Applet

  private var palette: ThemePalette = .latte

  /// The width last told to the applet, so it hears only changes.
  private var reportedBadgeReach: CGFloat = 0

  /// The host's own badge, above the applet's view. It opens the pane's control actions with the
  /// mouse, so they stay reachable when the applet takes every key.
  let controlBadge = NSButton()

  /// The host's marker for a pane whose program waits for the user's answer in the Questions pane.
  /// It sits beside the control badge and never takes a click.
  let askingBadge = NSImageView()

  /// The markers of the pane's one tab, drawn leading of the control badge. They show only while
  /// the pane has no tab bar, so the host sets none otherwise.
  var paneMarkers: [AppletMarker] = [] {
    didSet {
      guard paneMarkers != oldValue else { return }

      syncMarkerViews()
    }
  }

  private var markerViews: [AppletMarkerView] = []

  /// A transparent view under the pane's markers and across their gaps. A right-click or
  /// Control-click anywhere on it opens the tab's menu, and a left-click on it goes nowhere, so
  /// none of them reaches the applet beneath.
  private let markerCluster = PaneMarkerCluster()

  /// Builds the menu of the pane's one tab as it opens. Nil when the window offers none.
  var tabMenu: (() -> NSMenu?)?

  /// How a menu reaches the screen. A test replaces it, since a pop-up menu runs its own loop.
  var presentMenu: (NSMenu, NSEvent?, NSView) -> Void = { menu, event, view in
    AppletContextMenu.present(menu, event: event, from: view)
  }

  /// Opens the tab menu at the event, or under the cluster when VoiceOver asks. False when the
  /// window has no menu to offer.
  @discardableResult
  func showTabMenu(_ event: NSEvent?) -> Bool {
    guard !markerViews.isEmpty, let menu = tabMenu?() else { return false }

    presentMenu(menu, event, markerCluster)
    return true
  }

  var askingMark: PaneAskingMark? {
    didSet {
      if askingMark != oldValue { refreshAskingBadge() }
    }
  }

  var controlMark: PaneControlMark? {
    didSet {
      if controlMark != oldValue { refreshBadge() }
    }
  }

  /// The host's strip at the pane's foot, for a pane that declares an exec driver. Its button is
  /// the only way to start the driver, so a run is always the user's own action.
  let execStrip = NSView()
  let execLabel = NSTextField(labelWithString: "")
  private let execButton = NSButton(title: "Run", target: nil, action: nil)

  /// The exec strip's height for one line. It grows when its text wraps in a narrow pane.
  static let execStripHeight: CGFloat = 28

  /// The host's banner across the pane's top, for a file the user chose that did not load, a drop
  /// the pane refused, or a page dialog uniterm dismissed. It sits above the applet, which it pushes
  /// down. It is never saved with the pane.
  let loadFailureStrip = NSView()
  private let loadFailureIcon = NSImageView()
  let loadFailureLabel = NSTextField(labelWithString: "")
  let loadFailureKept = NSTextField(labelWithString: "")
  let loadFailureChoose = NSButton(title: "Choose Another\u{2026}", target: nil, action: nil)
  let loadFailureDismiss = NSButton(title: "", target: nil, action: nil)

  /// The banner's heights for one line of each. It grows when its text wraps in a narrow pane.
  static let loadFailureHeight: CGFloat = 52
  static let loadFailureHeightWithoutKept: CGFloat = 34

  /// The height a wrapping label needs to show all of its text at `width`.
  private static func wrappedHeight(_ label: NSTextField, width: CGFloat) -> CGFloat {
    guard !label.stringValue.isEmpty, let cell = label.cell else { return 0 }

    return ceil(
      cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(1, width), height: 10_000)).height)
  }

  /// Makes a host strip's label wrap. A strip's text is the only place some of it shows, such as
  /// the note that page code keeps running, so a narrow pane must not cut it.
  private static func wrap(_ label: NSTextField) {
    label.cell?.wraps = true
    label.cell?.isScrollable = false
    label.lineBreakMode = .byWordWrapping
    label.maximumNumberOfLines = 0
  }

  /// The failure the banner shows, or nil while it is hidden. Setting a new one replaces the old.
  var loadFailure: LoadFailureNotice? {
    didSet {
      if loadFailure != oldValue { refreshLoadFailure(announce: loadFailure != nil) }
    }
  }

  /// Runs when the user presses Choose Another.
  var onChooseAnother: (() -> Void)?

  /// Asks VoiceOver to read a banner as it appears, ahead of what it was reading. A test reads what
  /// would be said, and by which element.
  var postAnnouncement: (Any, String) -> Void = { element, text in
    NSAccessibility.post(
      element: element, notification: .announcementRequested,
      userInfo: [
        .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }

  /// The element a banner's announcement is posted on. The pane's window can sit on another Space,
  /// as while a page fills the screen, and an element there may not reach VoiceOver. The app itself
  /// is reachable from any Space. The strip stays the place to read the banner afterwards.
  static var announcementElement: Any { NSApp as Any }

  /// The host's pending-capture pill, a sibling above the applet view. A capture draws the applet's
  /// own views, so the pill is never in the image. Its Cancel never takes the keyboard focus.
  let capturePill = NSView()
  private let captureSpinner = NSProgressIndicator()
  private let captureLabel = NSTextField(labelWithString: "Taking a screenshot\u{2026}")
  let captureCancelButton = NSButton(title: "Cancel", target: nil, action: nil)

  static let capturePillSize = NSSize(width: 214, height: 26)

  /// True while a screenshot of this pane is pending.
  var capturePending = false {
    didSet {
      guard capturePending != oldValue else { return }

      refreshCapturePill()
    }
  }

  /// Runs when the user cancels the pending capture.
  var onCancelCapture: (() -> Void)?

  var execStatus: PaneExecStatus? {
    didSet {
      if execStatus != oldValue { refreshExecStrip() }
    }
  }

  var onExecAction: (() -> Void)?

  /// Runs a control action the user chose from the badge's menu.
  var onControlAction: ((PaneControlAction) -> Void)?

  /// Builds the badge's mark from the window's live state. The menu reads it as it opens, so it
  /// never shows a controller that has gone or misses one that has come.
  var currentControlMark: (() -> PaneControlMark?)?

  var isFocused = false {
    didSet { refresh() }
  }

  /// True while the palette's selected command will run in this pane. The pane then wears a dashed
  /// outline that differs from the focus marker, and its accessibility value says so.
  var isPaletteTarget = false {
    didSet {
      guard isPaletteTarget != oldValue else { return }

      targetOutline.isHidden = !isPaletteTarget
      refresh()
    }
  }

  /// The outline over the applet. It never takes a click.
  let targetOutline = PaneTargetOutlineView()

  /// A lone pane has no neighbor to tell apart from, so it shows no marker.
  var showsFocusMarker = false {
    didSet { refresh() }
  }

  override var wantsUpdateLayer: Bool { true }

  // AppKit reads this off the main thread while it converts the frames of dragged rows.
  override nonisolated var isFlipped: Bool { true }

  override var mouseDownCanMoveWindow: Bool { false }

  /// True when the window's first responder is this frame or inside it. It is the test
  /// `PaneAreaView.followResponder` uses to move the focus mark. The mark itself is no guard, since
  /// it stays on a pane while the message history panel holds the keyboard.
  var holdsKeyboard: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }

    return responder.isDescendant(of: self)
  }

  /// A press that nothing inside the pane handled lands here, either by hit-testing to the gutter
  /// or by travelling up the responder chain. It moves the keyboard to the pane, unless the keyboard
  /// is already inside it, so a click in a focused form or address bar changes nothing.
  ///
  /// A Control-click is a menu request and focuses nothing. The press stops here. No ancestor
  /// handles `mouseDown`, and the frame never starts a window drag.
  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) || holdsKeyboard { return }

    applet.focus()
  }

  /// `frame` is the pane's frame, so the applet's view starts at its size.
  init(paneID: NodeID, applet: any Applet, frame: NSRect = .zero) {
    self.paneID = paneID
    self.applet = applet
    super.init(frame: frame)

    wantsLayer = true
    applet.view.frame = innerFrame
    addSubview(applet.view)

    targetOutline.isHidden = true
    targetOutline.frame = bounds
    addSubview(targetOutline)

    controlBadge.isBordered = false
    controlBadge.bezelStyle = .regularSquare
    controlBadge.imagePosition = .imageOnly
    controlBadge.image = NSImage(
      systemSymbolName: "antenna.radiowaves.left.and.right",
      accessibilityDescription: "Pane control")
    controlBadge.wantsLayer = true
    controlBadge.layer?.cornerRadius = 4
    controlBadge.target = self
    controlBadge.action = #selector(showControlMenu(_:))
    controlBadge.setAccessibilityIdentifier("pane-control-\(paneID)")
    controlBadge.setAccessibilityLabel("Pane control")
    controlBadge.isHidden = true
    addSubview(controlBadge)

    markerCluster.isHidden = true
    markerCluster.onMenu = { [weak self] event in self?.showTabMenu(event) ?? false }
    addSubview(markerCluster)

    askingBadge.image = NSImage(
      systemSymbolName: "questionmark.bubble.fill", accessibilityDescription: "Asking")
    askingBadge.imageScaling = .scaleProportionallyDown
    askingBadge.wantsLayer = true
    askingBadge.layer?.cornerRadius = 4
    askingBadge.setAccessibilityElement(true)
    askingBadge.setAccessibilityRole(.image)
    askingBadge.setAccessibilityIdentifier("pane-asking-\(paneID)")
    askingBadge.isHidden = true
    addSubview(askingBadge)

    execStrip.wantsLayer = true
    execStrip.isHidden = true
    execStrip.setAccessibilityElement(true)
    execStrip.setAccessibilityRole(.group)
    execStrip.setAccessibilityIdentifier("pane-exec-\(paneID)")
    execLabel.font = .systemFont(ofSize: 11)
    Self.wrap(execLabel)
    execLabel.setAccessibilityIdentifier("pane-exec-status-\(paneID)")
    execButton.controlSize = .small
    execButton.bezelStyle = .push
    execButton.target = self
    execButton.action = #selector(runExecAction)
    execButton.setAccessibilityIdentifier("pane-exec-run-\(paneID)")
    execStrip.addSubview(execLabel)
    execStrip.addSubview(execButton)
    addSubview(execStrip)

    configureLoadFailureStrip()

    capturePill.wantsLayer = true
    capturePill.layer?.cornerRadius = 6
    capturePill.isHidden = true
    capturePill.setAccessibilityElement(true)
    capturePill.setAccessibilityRole(.group)
    capturePill.setAccessibilityIdentifier("pane-capture-pending-\(paneID)")
    capturePill.setAccessibilityLabel("Taking a screenshot")
    captureSpinner.style = .spinning
    captureSpinner.controlSize = .small
    captureSpinner.isIndeterminate = true
    captureLabel.font = .systemFont(ofSize: 11)
    captureCancelButton.controlSize = .small
    captureCancelButton.bezelStyle = .rounded
    captureCancelButton.refusesFirstResponder = true
    captureCancelButton.target = self
    captureCancelButton.action = #selector(cancelCapture)
    captureCancelButton.setAccessibilityIdentifier("pane-capture-cancel-\(paneID)")
    capturePill.addSubview(captureSpinner)
    capturePill.addSubview(captureLabel)
    capturePill.addSubview(captureCancelButton)
    addSubview(capturePill)

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("pane-\(paneID)")
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Puts another applet in this pane. The old applet's view leaves, and the caller closes it.
  func replaceApplet(_ replacement: any Applet) {
    applet.view.removeFromSuperview()
    applet = replacement

    replacement.view.frame = innerFrame
    addSubview(replacement.view, positioned: .below, relativeTo: controlBadge)
    replacement.apply(palette)
    reportedBadgeReach = 0
    reportBadgeReach()
  }

  private var innerFrame: NSRect {
    var frame = Self.appletFrame(in: bounds)

    if execStatus != nil {
      frame.size.height = max(0, frame.height - execStripHeight)
    }

    let banner = loadFailureStripHeight
    frame.origin.y += min(banner, frame.height)
    frame.size.height = max(0, frame.height - banner)

    return frame
  }

  private var loadFailureStripHeight: CGFloat {
    guard loadFailure != nil else { return 0 }

    return loadFailureMetrics(width: Self.appletFrame(in: bounds).width).height
  }

  /// How the banner lays out at a strip `width`. A wide banner keeps Choose Another at its trailing
  /// end beside the text. A narrow one gives the text the width and puts the button on a row
  /// under it, since a column beside the text would leave a few words to a line. A banner that
  /// offers no other file gives the text the button's room too.
  private struct LoadFailureMetrics {
    var stacked: Bool
    var textWidth: CGFloat
    var chooseWidth: CGFloat
    var label: CGFloat
    var kept: CGFloat
    var height: CGFloat
  }

  private static let loadFailureTextX: CGFloat = 32
  private static let loadFailureDismissSize: CGFloat = 22
  private static let loadFailureChooseWidth: CGFloat = 130

  /// The narrowest text column the banner keeps beside its button before it stacks them.
  private static let loadFailureSideTextMinimum: CGFloat = 200

  private func loadFailureMetrics(width: CGFloat) -> LoadFailureMetrics {
    let dismiss = Self.loadFailureDismissSize
    let offersAnotherFile = loadFailure?.offersAnotherFile ?? true
    let button = offersAnotherFile ? Self.loadFailureChooseWidth + 10 : 0
    let sideText = width - Self.loadFailureTextX - dismiss - button - 14
    let stacked = offersAnotherFile && sideText < Self.loadFailureSideTextMinimum
    let textWidth = max(0, stacked ? width - Self.loadFailureTextX - dismiss - 14 : sideText)
    let chooseWidth =
      stacked
      ? min(max(0, width - Self.loadFailureTextX - 8), loadFailureChoose.fittingSize.width)
      : Self.loadFailureChooseWidth

    let label = max(16, Self.wrappedHeight(loadFailureLabel, width: textWidth))
    let hasKept = loadFailure?.keptName != nil
    let kept = hasKept ? max(15, Self.wrappedHeight(loadFailureKept, width: textWidth)) : 0
    let text = hasKept ? label + 4 + kept : label
    let minimum = hasKept ? Self.loadFailureHeight : Self.loadFailureHeightWithoutKept
    let needed = stacked ? 8 + text + 8 + 22 + 8 : (hasKept ? 8 + text + 9 : 9 + text + 9)

    return LoadFailureMetrics(
      stacked: stacked, textWidth: textWidth, chooseWidth: chooseWidth, label: label, kept: kept,
      height: max(minimum, needed))
  }

  /// The exec strip's height at the pane's current width: one line, or as many as its text needs.
  private var execStripHeight: CGFloat {
    let width = Self.appletFrame(in: bounds).width
    let label = max(16, Self.wrappedHeight(execLabel, width: execTextWidth(stripWidth: width)))

    return max(Self.execStripHeight, label + 12)
  }

  private func execButtonWidth(stripWidth: CGFloat) -> CGFloat {
    execButton.isHidden ? 0 : min(stripWidth / 3, 90)
  }

  private func execTextWidth(stripWidth: CGFloat) -> CGFloat {
    max(0, stripWidth - execButtonWidth(stripWidth: stripWidth) - 20)
  }

  /// The applet's frame for a pane with these bounds: the bounds less the gutter on every side.
  /// It is the bounds inset by hand on purpose. Core Graphics returns the null rect, with an
  /// infinite origin, for bounds smaller than the inset, and a pane is zero size before its
  /// first layout.
  static func appletFrame(in bounds: NSRect) -> NSRect {
    NSRect(
      x: bounds.minX + gutter, y: bounds.minY + gutter,
      width: max(0, bounds.width - 2 * gutter), height: max(0, bounds.height - 2 * gutter))
  }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    applet.view.frame = innerFrame
    targetOutline.frame = bounds
    layoutBadges()
    layoutExecStrip()
    layoutLoadFailureStrip()
    layoutCapturePill()
    reportBadgeReach()
  }

  /// How far the shown badge reaches in from the applet's trailing edge, with a gap. The applet
  /// keeps its top bar's trailing controls clear of it.
  static func badgeReach(badge: NSRect, appletFrame: NSRect) -> CGFloat {
    max(0, appletFrame.maxX - badge.minX) + 4
  }

  private func reportBadgeReach() {
    let leading = ([controlBadge, askingBadge] + markerViews).filter { !$0.isHidden }
      .map(\.frame.minX).min()

    let reach =
      leading.map {
        Self.badgeReach(
          badge: NSRect(x: $0, y: 0, width: 0, height: 0), appletFrame: applet.view.frame)
      } ?? 0

    guard reach != reportedBadgeReach else { return }

    reportedBadgeReach = reach
    applet.hostBadgeReachDidChange(reach)
  }

  private func configureLoadFailureStrip() {
    loadFailureStrip.wantsLayer = true
    loadFailureStrip.isHidden = true
    loadFailureStrip.setAccessibilityElement(true)
    loadFailureStrip.setAccessibilityRole(.group)
    loadFailureStrip.setAccessibilityLabel("File did not open")
    loadFailureStrip.setAccessibilityIdentifier("pane-load-failure-\(paneID)")

    loadFailureIcon.image = NSImage(
      systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
    loadFailureIcon.setAccessibilityElement(false)

    loadFailureLabel.font = .systemFont(ofSize: 12, weight: .semibold)
    Self.wrap(loadFailureLabel)
    loadFailureLabel.setAccessibilityIdentifier("pane-load-failure-text-\(paneID)")

    loadFailureKept.font = .systemFont(ofSize: 11)
    Self.wrap(loadFailureKept)
    loadFailureKept.setAccessibilityIdentifier("pane-load-failure-kept-\(paneID)")

    loadFailureChoose.controlSize = .small
    loadFailureChoose.bezelStyle = .push
    loadFailureChoose.target = self
    loadFailureChoose.action = #selector(chooseAnotherAfterFailure)
    loadFailureChoose.setAccessibilityIdentifier("pane-load-failure-choose-\(paneID)")

    loadFailureDismiss.isBordered = false
    loadFailureDismiss.image = NSImage(
      systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
    loadFailureDismiss.imagePosition = .imageOnly
    loadFailureDismiss.target = self
    loadFailureDismiss.action = #selector(dismissLoadFailure)
    loadFailureDismiss.setAccessibilityLabel("Dismiss")
    loadFailureDismiss.setAccessibilityIdentifier("pane-load-failure-dismiss-\(paneID)")

    for view in [
      loadFailureIcon, loadFailureLabel, loadFailureKept, loadFailureChoose, loadFailureDismiss,
    ] {
      loadFailureStrip.addSubview(view)
    }

    addSubview(loadFailureStrip)
  }

  private func layoutLoadFailureStrip() {
    let inner = Self.appletFrame(in: bounds)
    let height = min(inner.height, loadFailureStripHeight)

    loadFailureStrip.frame = NSRect(
      x: inner.minX, y: inner.minY, width: inner.width, height: height)

    let width = loadFailureStrip.bounds.width
    let dismiss = Self.loadFailureDismissSize
    let textX = Self.loadFailureTextX
    let metrics = loadFailureMetrics(width: width)
    let hasKept = loadFailure?.keptName != nil

    // The strip is not flipped, so its y axis runs up. Offsets below are measured from its top.
    // A wide banner centers its icon and buttons. A stacked one lines the icon and the dismiss up
    // with the first line, and puts Choose Another under the text.
    if metrics.stacked {
      let firstLine = height - 8 - 8

      loadFailureIcon.frame = NSRect(x: 8, y: firstLine - 8, width: 18, height: 16)
      loadFailureDismiss.frame = NSRect(
        x: width - dismiss - 6, y: firstLine - dismiss / 2, width: dismiss, height: dismiss)
      loadFailureChoose.frame = NSRect(
        x: textX - 6, y: 8, width: metrics.chooseWidth, height: 22)
    } else {
      loadFailureIcon.frame = NSRect(x: 8, y: (height - 16) / 2, width: 18, height: 16)
      loadFailureDismiss.frame = NSRect(
        x: width - dismiss - 6, y: (height - dismiss) / 2, width: dismiss, height: dismiss)
      loadFailureChoose.frame = NSRect(
        x: width - dismiss - metrics.chooseWidth - 14, y: (height - 22) / 2,
        width: metrics.chooseWidth, height: 22)
    }

    // Without a kept line a wide banner's one line sits in the middle.
    let labelTop = hasKept || metrics.stacked ? height - 8 : (height + metrics.label) / 2

    loadFailureLabel.frame = NSRect(
      x: textX, y: labelTop - metrics.label, width: metrics.textWidth, height: metrics.label)
    loadFailureKept.frame = NSRect(
      x: textX, y: loadFailureLabel.frame.minY - 4 - metrics.kept, width: metrics.textWidth,
      height: metrics.kept)
  }

  private func refreshLoadFailure(announce: Bool) {
    guard let notice = loadFailure else {
      loadFailureStrip.isHidden = true
      applet.view.frame = innerFrame
      layoutLoadFailureStrip()
      layoutCapturePill()
      return
    }

    loadFailureStrip.isHidden = false

    switch notice.cause {
    case .failed: loadFailureStrip.setAccessibilityLabel("File did not open")
    case .refused: loadFailureStrip.setAccessibilityLabel("Drop refused")
    case .dialogDismissed: loadFailureStrip.setAccessibilityLabel("Dialog dismissed")
    case .tabRebuilt: loadFailureStrip.setAccessibilityLabel("Tab rebuilt")
    }

    loadFailureChoose.isHidden = !notice.offersAnotherFile

    loadFailureLabel.stringValue = notice.text
    loadFailureLabel.toolTip = notice.text
    loadFailureKept.stringValue = notice.keptLine ?? ""
    loadFailureKept.isHidden = notice.keptLine == nil
    loadFailureStrip.setAccessibilityValue(
      [notice.text, notice.keptLine].compactMap { $0 }.joined(separator: " "))
    paintLoadFailure()
    applet.view.frame = innerFrame
    layoutLoadFailureStrip()
    layoutCapturePill()

    if announce {
      postAnnouncement(
        Self.announcementElement,
        [notice.text, notice.keptLine].compactMap { $0 }.joined(separator: " "))
    }
  }

  private func paintLoadFailure() {
    loadFailureStrip.layer?.backgroundColor = palette[.surface0].cgColor
    loadFailureIcon.contentTintColor = palette[.yellow].nsColor
    loadFailureLabel.textColor = palette[.text].nsColor
    loadFailureKept.textColor = palette[.subtext1].nsColor
    loadFailureDismiss.contentTintColor = palette[.subtext1].nsColor
  }

  @objc private func chooseAnotherAfterFailure() {
    onChooseAnother?()
  }

  @objc private func dismissLoadFailure() {
    loadFailure = nil
  }

  private func layoutExecStrip() {
    let inner = Self.appletFrame(in: bounds)

    let height = execStripHeight

    execStrip.frame = NSRect(
      x: inner.minX, y: max(inner.minY, inner.maxY - height), width: inner.width,
      height: min(inner.height, height))

    let stripHeight = execStrip.bounds.height
    let button = execButtonWidth(stripWidth: inner.width)
    let textWidth = execTextWidth(stripWidth: inner.width)
    let label = min(stripHeight, max(16, Self.wrappedHeight(execLabel, width: textWidth)))

    execButton.frame = NSRect(
      x: execStrip.bounds.width - button - 6, y: (stripHeight - 22) / 2, width: button, height: 22)
    execLabel.frame = NSRect(
      x: 8, y: (stripHeight - label) / 2, width: textWidth, height: label)
  }

  /// The pill sits at the pane's bottom trailing corner, above the exec strip when one shows.
  private func layoutCapturePill() {
    let inner = innerFrame
    let size = Self.capturePillSize

    capturePill.frame = NSRect(
      x: max(inner.minX, inner.maxX - size.width - 8),
      y: max(inner.minY, inner.maxY - size.height - 8), width: min(size.width, inner.width),
      height: min(size.height, inner.height))

    captureSpinner.frame = NSRect(x: 8, y: 5, width: 16, height: 16)
    captureLabel.frame = NSRect(x: 30, y: 5, width: 106, height: 16)
    captureCancelButton.frame = NSRect(x: 140, y: 2, width: 68, height: 22)
  }

  private func refreshCapturePill() {
    capturePill.isHidden = !capturePending
    layoutCapturePill()

    if capturePending {
      captureSpinner.startAnimation(nil)
    } else {
      captureSpinner.stopAnimation(nil)
    }

    capturePill.layer?.backgroundColor = palette[.surface0].cgColor
    captureLabel.textColor = palette[.text].nsColor
  }

  @objc private func cancelCapture() {
    onCancelCapture?()
  }

  private func refreshExecStrip() {
    guard let status = execStatus else {
      execStrip.isHidden = true
      applet.view.frame = innerFrame
      layoutCapturePill()
      return
    }

    execStrip.isHidden = false
    execLabel.stringValue = status.text
    execLabel.toolTip = status.text
    execButton.isHidden = status.action == nil
    execButton.title = status.action ?? ""
    execStrip.layer?.backgroundColor =
      (status.isSuspended ? palette[.surface0] : palette[.mantle]).cgColor
    applet.view.frame = innerFrame
    layoutExecStrip()
    layoutCapturePill()
  }

  @objc private func runExecAction() {
    onExecAction?()
  }

  /// The badge sits in the pane's top right corner, inside the gutter.
  static func badgeFrame(in bounds: NSRect) -> NSRect {
    NSRect(
      x: max(0, bounds.maxX - gutter - badgeSize - 4), y: bounds.minY + gutter + 4,
      width: badgeSize, height: badgeSize)
  }

  /// The control badge sits in the corner. The pane's markers sit leading of it, or take the corner
  /// when it is hidden, so they move only when the badge's visibility changes. The asking badge
  /// sits leading of both, and takes the corner when neither shows.
  private func layoutBadges() {
    let corner = Self.badgeFrame(in: bounds)
    let gap: CGFloat = 4

    controlBadge.frame = corner

    var edge = controlBadge.isHidden ? corner.maxX : corner.minX - gap

    for view in markerViews.reversed() {
      view.frame = NSRect(
        x: edge - Self.badgeSize, y: corner.minY, width: Self.badgeSize, height: Self.badgeSize)
      edge = view.frame.minX - gap
    }

    markerCluster.isHidden = markerViews.isEmpty

    if let first = markerViews.first {
      markerCluster.frame = markerViews.dropFirst().reduce(first.frame) { $0.union($1.frame) }
    }

    var asking = corner

    if !controlBadge.isHidden || !markerViews.isEmpty { asking.origin.x = edge - Self.badgeSize }

    askingBadge.frame = asking
  }

  private func syncMarkerViews() {
    while markerViews.count > paneMarkers.count {
      markerViews.removeLast().removeFromSuperview()
    }

    while markerViews.count < paneMarkers.count {
      let view = AppletMarkerView(paneMarkers[markerViews.count], palette: palette)

      view.forwardsClicks = false
      view.onContextMenu = { [weak self] event in self?.showTabMenu(event) ?? false }
      view.wantsLayer = true
      view.layer?.cornerRadius = 4
      addSubview(view)
      markerViews.append(view)
    }

    for (view, marker) in zip(markerViews, paneMarkers) {
      view.configure(marker)
      view.apply(palette)
      view.layer?.backgroundColor = palette[.surface0].cgColor
      view.setAccessibilityIdentifier("pane-marker-\(marker.kind.rawValue)-\(paneID)")
    }

    layoutBadges()
    reportBadgeReach()
  }

  private func refreshAskingBadge() {
    guard let mark = askingMark else {
      askingBadge.isHidden = true
      reportBadgeReach()
      return
    }

    askingBadge.isHidden = false
    layoutBadges()
    askingBadge.toolTip = mark.summary
    askingBadge.setAccessibilityLabel(mark.summary)
    askingBadge.contentTintColor = palette[.blue].nsColor
    askingBadge.layer?.backgroundColor = palette[.surface0].cgColor
    reportBadgeReach()
  }

  private func refreshBadge() {
    guard let mark = controlMark, mark.isShown else {
      controlBadge.isHidden = true
      layoutBadges()
      reportBadgeReach()
      return
    }

    let active = mark.access == .remoteControlled || mark.driver != .none
    let takingKeys = mark.keys != nil

    controlBadge.image = NSImage(
      systemSymbolName: takingKeys ? "keyboard" : "antenna.radiowaves.left.and.right",
      accessibilityDescription: "Pane control")
    controlBadge.isHidden = false
    layoutBadges()
    controlBadge.toolTip = mark.summary.joined(separator: "\n")
    controlBadge.setAccessibilityValue(mark.accessibilityValue)
    controlBadge.contentTintColor =
      takingKeys
      ? palette[.blue].nsColor : active ? palette[.peach].nsColor : palette[.overlay1].nsColor
    controlBadge.layer?.backgroundColor = palette[.surface0].cgColor
    reportBadgeReach()
  }

  /// The menu names the mode, the owner, and the driver, then offers the actions that apply.
  func controlMenu() -> NSMenu {
    let menu = NSMenu()
    let mark = controlMark

    let ownerLine = mark?.owner.map { "Owner: \($0)" }

    for line in mark?.summaryWithoutKeys ?? [] {
      let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
      item.isEnabled = false

      if line == ownerLine, let name = mark?.ownerMenuName {
        item.title = "Owner: \(name.title)"
        item.subtitle = name.detail
      }

      menu.addItem(item)
    }

    for line in mark?.adoptionLines ?? [] {
      let item = NSMenuItem(title: line.text, action: nil, keyEquivalent: "")
      item.isEnabled = false
      item.setAccessibilityIdentifier("pane-control-adoption-\(line.kind.rawValue)")
      menu.addItem(item)
    }

    if let keys = mark?.keys {
      let header = NSMenuItem(
        title: "Keys taken by \(keys.controller)", action: nil, keyEquivalent: "")
      header.isEnabled = false
      header.setAccessibilityIdentifier("pane-control-keys-header")
      menu.addItem(header)

      for (index, command) in keys.commands.enumerated() {
        let item = NSMenuItem(title: command.title, action: nil, keyEquivalent: "")
        let spelled = command.keys.isEmpty ? "palette only" : command.keys

        item.subtitle = "\(PaneControlMark.KeyTaking.kindWord) \u{00B7} \(spelled)"
        item.isEnabled = false
        item.setAccessibilityIdentifier("pane-control-key-\(index)")
        menu.addItem(item)
      }

      if keys.more > 0 {
        let item = NSMenuItem(title: "and \(keys.more) more", action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.setAccessibilityIdentifier("pane-control-keys-more")
        menu.addItem(item)
      }
    }

    if let reads = mark?.reads {
      let header = NSMenuItem(
        title: "Files read for \(reads.controller)", action: nil, keyEquivalent: "")
      header.isEnabled = false
      header.setAccessibilityIdentifier("pane-control-reads-header")
      menu.addItem(header)

      for (index, directory) in reads.directories.enumerated() {
        let item = NSMenuItem(title: directory, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.setAccessibilityIdentifier("pane-control-read-\(index)")
        menu.addItem(item)
      }

      if reads.more > 0 {
        let item = NSMenuItem(title: "and \(reads.more) more", action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.setAccessibilityIdentifier("pane-control-reads-more")
        menu.addItem(item)
      }
    }

    menu.addItem(.separator())

    let actions: [(String, PaneControlAction, Bool, String)] = [
      ("Enable Remote Control", .enable, mark?.enableAvailable == true, "enable"),
      ("Disconnect", .disconnect, mark?.access == .remoteControlled, "disconnect"),
      ("Revoke All Controllers", .revoke, mark?.revokeAvailable == true, "revoke"),
    ]

    menu.autoenablesItems = false

    for (title, action, enabled, name) in actions {
      let item = NSMenuItem(
        title: title, action: #selector(runControlAction(_:)), keyEquivalent: "")
      item.setAccessibilityIdentifier("pane-control-\(name)")
      item.target = self
      item.representedObject = action
      item.isEnabled = enabled
      menu.addItem(item)
    }

    let revocations = mark?.revocations ?? []
    let suspendable = (mark?.controllerLines ?? []).filter { $0.target != nil }

    func addSuspend(_ line: PaneControlMark.ControllerLine) {
      guard let target = line.target,
        let index = suspendable.firstIndex(where: { $0.target == target })
      else { return }

      let resuming = line.state == .suspended || line.canResume
      let item = NSMenuItem(
        title: "\(resuming ? "Resume" : "Suspend") \(line.menuName?.title ?? line.name)",
        action: #selector(runControlAction(_:)), keyEquivalent: "")

      item.subtitle = line.menuName?.detail

      item.setAccessibilityIdentifier("pane-control-\(resuming ? "resume" : "suspend")-\(index)")
      item.target = self
      item.representedObject = resuming ? PaneControlAction.resume(target) : .suspend(target)
      menu.addItem(item)
    }

    var placed = Set<SuspendTarget>()

    for (index, revocation) in revocations.enumerated() {
      let item = NSMenuItem(
        title: "Revoke \(revocation.menuName?.title ?? revocation.name)",
        action: #selector(runControlAction(_:)), keyEquivalent: "")

      item.subtitle = ControllerMenuName.subtitle(revocation.menuName?.detail, revocation.reach)
      item.setAccessibilityIdentifier("pane-control-revoke-\(index)")
      item.target = self
      item.representedObject = PaneControlAction.revokeOne(revocation.owner)
      menu.addItem(item)

      if let line = revocation.suspend, let target = line.target, placed.insert(target).inserted {
        addSuspend(line)
      }
    }

    for line in suspendable where line.target.map({ !placed.contains($0) }) == true {
      addSuspend(line)
    }

    let adoptions = mark?.adoptions ?? []

    if !adoptions.isEmpty { menu.addItem(.separator()) }

    for (index, adoption) in adoptions.enumerated() {
      let item = NSMenuItem(
        title: "Give Group to \(adoption.name)", action: #selector(runControlAction(_:)),
        keyEquivalent: "")
      if !adoption.tabSummary.isEmpty { item.subtitle = adoption.tabSummary }

      item.setAccessibilityIdentifier("pane-control-adopt-\(index)")
      item.target = self
      item.representedObject = PaneControlAction.adopt(adoption.owner)
      menu.addItem(item)
    }

    return menu
  }

  @objc private func showControlMenu(_ sender: NSButton) {
    if let mark = currentControlMark?() { controlMark = mark }

    controlMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
  }

  @objc private func runControlAction(_ item: NSMenuItem) {
    guard let action = item.representedObject as? PaneControlAction else { return }

    onControlAction?(action)
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    applet.apply(palette)
    targetOutline.apply(palette)
    refresh()
    refreshBadge()
    refreshAskingBadge()
    syncMarkerViews()
    refreshExecStrip()
    paintLoadFailure()
    refreshCapturePill()
  }

  private func refresh() {
    setAccessibilityValue(
      (isFocused ? "focused" : "unfocused") + (isPaletteTarget ? ", palette target" : ""))
    needsDisplay = true
  }

  override func updateLayer() {
    guard let layer else { return }

    layer.backgroundColor = palette[.base].cgColor
    layer.borderWidth = isFocused && showsFocusMarker ? Self.gutter : 0
    layer.borderColor = palette[.blue].cgColor
  }
}

/// A controller's name as a menu item shows it: the name alone as the title, and what tells it
/// apart from another of the same name, its kind, ID, driver number, and PID, as the detail on the
/// item's second line.
struct ControllerMenuName: Equatable {
  var title: String
  var detail: String?

  /// The detail, then the item's own note, as one second line.
  static func subtitle(_ detail: String?, _ note: String) -> String {
    guard let detail else { return note }

    return "\(detail). \(note)"
  }
}
