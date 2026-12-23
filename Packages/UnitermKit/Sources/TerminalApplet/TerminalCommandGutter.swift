import AppKit
import TerminalSurface
import Theme

/// The column beside the terminal that holds each command's result stripe, and the jump's target.
/// Every terminal pane has it, with marks or without, so the grid never changes width when the first
/// mark arrives.
///
/// The stripes, and the arrowhead over the jump's target, are drawn in `draw(_:)`, so a screenshot
/// of the pane holds them. A click, a drag, and a scroll over the gutter go to the terminal. A
/// right-click beside a command opens its menu instead.
@MainActor
final class TerminalCommandGutter: NSView, NSViewToolTipOwner {
  nonisolated static let width: CGFloat = 8

  static let identifier = "terminal-command-gutter"

  /// The accessibility identifier of each stripe.
  static let stripeIdentifier = "terminal-command-stripe"

  /// The accessibility identifier of the jump target's arrowhead.
  static let targetIdentifier = "terminal-command-jump-target"

  private(set) var stripes: [CommandStripe] = []
  private(set) var target: CommandJumpMark?

  /// Opens the menu of the command beside a right-click, and says whether there was one.
  var openMenu: ((NSEvent) -> Bool)?

  /// True from a right press that opened the menu to the release that goes with it, so the terminal
  /// gets neither.
  private var opened = false

  /// Says what a stripe's command was and how it went, as of now.
  var summary: ((TerminalCommandNumber) -> String)?

  var forward: ((NSEvent) -> Void)?

  private var palette: ThemePalette = .latte

  /// One element per stripe, kept while the command stays in view, so VoiceOver's cursor stays on
  /// it as output moves it.
  private var elements: [TerminalCommandNumber: NSAccessibilityElement] = [:]

  private var targetElement: NSAccessibilityElement?

  override var isFlipped: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Command results")
    setAccessibilityIdentifier(Self.identifier)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette
    needsDisplay = true
  }

  func show(_ stripes: [CommandStripe], target: CommandJumpMark?) {
    guard stripes != self.stripes || target != self.target else { return }

    if target?.number != self.target?.number { targetElement = nil }

    self.target = target

    if let target, let targetElement {
      place(targetElement, at: target.frame)
    }

    let styles = Dictionary(self.stripes.map { ($0.number, $0.style) }) { first, _ in first }

    self.stripes = stripes
    needsDisplay = true

    let shown = Set(stripes.map(\.number))
    elements = elements.filter { shown.contains($0.key) }

    removeAllToolTips()

    // VoiceOver may hold an element from before the change, so it moves with its stripe.
    for stripe in stripes {
      addToolTip(hitArea(of: stripe), owner: self, userData: nil)

      guard let element = elements[stripe.number] else { continue }

      place(element, at: stripe.frame)

      if styles[stripe.number] != stripe.style {
        element.setAccessibilityLabel(summary?(stripe.number))
      }
    }

    NSAccessibility.post(element: self, notification: .layoutChanged)
  }

  /// An element's frame is set in the gutter's space, so its place on screen follows the window.
  /// AppKit counts that space from the bottom, whether or not the view is flipped.
  private func place(_ element: NSAccessibilityElement, at frame: CGRect) {
    var flipped = frame
    flipped.origin.y = bounds.height - frame.maxY

    element.setAccessibilityFrameInParentSpace(flipped)
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)

    for stripe in stripes {
      if let element = elements[stripe.number] { place(element, at: stripe.frame) }
    }

    if let target, let targetElement { place(targetElement, at: target.frame) }
  }

  func color(of style: CommandStripeStyle) -> ThemeColor {
    switch style {
    case .succeeded: return palette[.green]
    case .failed: return palette[.red]
    case .noExitCode: return palette[.overlay2]
    case .running: return palette[.blue]
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    palette.terminal.background.nsColor.setFill()
    bounds.fill()

    for stripe in stripes {
      color(of: stripe.style).nsColor.setFill()
      stripe.frame.fill()
    }

    if let target {
      accent.nsColor.setFill()
      Self.arrowhead(in: target.frame).fill()
    }
  }

  /// uniterm's accent, the color of its selection and of the focused pane's border.
  var accent: ThemeColor { palette[.blue] }

  /// A triangle pointing at the grid, centered on the row and as wide as the gutter.
  static func arrowhead(in row: CGRect) -> NSBezierPath {
    let half = min(row.height, width) / 2
    let path = NSBezierPath()

    path.move(to: CGPoint(x: row.minX, y: row.midY - half))
    path.line(to: CGPoint(x: row.maxX, y: row.midY))
    path.line(to: CGPoint(x: row.minX, y: row.midY + half))
    path.close()

    return path
  }

  /// The gutter's whole width beside a stripe's rows, since a stripe alone is a few points wide.
  private func hitArea(of stripe: CommandStripe) -> NSRect {
    NSRect(x: 0, y: stripe.frame.minY, width: Self.width, height: stripe.frame.height)
  }

  func view(
    _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
    userData data: UnsafeMutableRawPointer?
  ) -> String {
    guard let stripe = stripes.first(where: { hitArea(of: $0).contains(point) }) else { return "" }

    return summary?(stripe.number) ?? ""
  }

  override func accessibilityChildren() -> [Any]? {
    let marks: [NSAccessibilityElement] = stripes.map { stripe in
      let element = elements[stripe.number] ?? NSAccessibilityElement()
      elements[stripe.number] = element

      element.setAccessibilityParent(self)
      element.setAccessibilityRole(.image)
      element.setAccessibilityIdentifier(Self.stripeIdentifier)
      element.setAccessibilityLabel(summary?(stripe.number))

      place(element, at: stripe.frame)

      return element
    }

    guard let target else { return marks }

    let element = targetElement ?? NSAccessibilityElement()
    targetElement = element

    element.setAccessibilityParent(self)
    element.setAccessibilityRole(.image)
    element.setAccessibilityIdentifier(Self.targetIdentifier)
    element.setAccessibilityLabel(summary.map { "Jump target, \($0(target.number))" })

    place(element, at: target.frame)

    return marks + [element]
  }

  override func mouseDown(with event: NSEvent) { forward?(event) }
  override func mouseDragged(with event: NSEvent) { forward?(event) }
  override func mouseUp(with event: NSEvent) { forward?(event) }
  override func rightMouseDown(with event: NSEvent) {
    opened = openMenu?(event) == true

    if !opened { forward?(event) }
  }

  override func rightMouseDragged(with event: NSEvent) {
    if !opened { forward?(event) }
  }

  override func rightMouseUp(with event: NSEvent) {
    if !opened { forward?(event) }

    opened = false
  }
  override func otherMouseDown(with event: NSEvent) { forward?(event) }
  override func otherMouseDragged(with event: NSEvent) { forward?(event) }
  override func otherMouseUp(with event: NSEvent) { forward?(event) }
  override func scrollWheel(with event: NSEvent) { forward?(event) }
}
