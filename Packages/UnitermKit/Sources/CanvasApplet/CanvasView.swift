import AppKit
import CanvasModel
import Theme

/// The pane's drawing surface. It draws the committed scene with Core Graphics, fitted to the view
/// with its aspect ratio kept, under the user's pan and zoom.
///
/// A drag pans and the scroll wheel zooms, about the pointer. A pinch zooms too. With the keyboard
/// in the view, the arrow keys pan. None of these reach a program.
///
/// A press that moves no farther than the slop before it lets go is a click, and goes to
/// `onClick`. Past the slop it is a drag, which pans from where it began and sends no click. A
/// Control-click is the context-menu gesture, so it sends no click either.
///
/// The scene draws in `draw(_:)`, not in layers of its own, so a view capture holds it.
@MainActor
final class CanvasView: NSView {
  /// The scene the view draws. The applet sets it on every commit and every user change.
  var scene = CanvasScene() {
    didSet { changed() }
  }

  /// The revision the drawn scene carries, which the accessibility value reports.
  var revision = 0 {
    didSet { changed() }
  }

  /// True while the scene is from a run that has ended. A marker says so over the drawing.
  var isFromEarlierRun = false {
    didSet {
      earlierRun.isHidden = !isFromEarlierRun
      changed()
    }
  }

  /// The flavor tokens resolve in when the scene declares no literal background.
  var appearanceFlavor = ThemeFlavor.latte {
    didSet { needsDisplay = true }
  }

  private(set) var viewport = CanvasViewport()

  /// The pane's own colors around the extent.
  private var surround = ThemePalette.latte[.mantle]

  /// The applet's undo stack, for the user's Clear Canvas. Edit > Undo reaches it through the
  /// responder chain while the canvas has the keyboard.
  weak var ownUndoManager: UndoManager?

  override var undoManager: UndoManager? { ownUndoManager ?? super.undoManager }

  private let earlierRun = CanvasView.badge("From an earlier run")
  private let empty = CanvasView.badge(
    "Nothing drawn yet. A program draws here with drawing commands.")

  /// Called with the point of a click in the view's own coordinates.
  var onClick: (@MainActor (CGPoint) -> Void)?

  /// Where the press began, while the mouse is down.
  private var pressStart: CGPoint?

  /// Where the last pan step left off, once the press has moved past the slop. Nil while the press
  /// can still be a click.
  private var dragPoint: CGPoint?

  /// True when the press began with Control held.
  private var pressIsControl = false

  /// How far a press may move, in points, and still be a click.
  static let clickSlop: CGFloat = 3

  /// How far one wheel step zooms. A trackpad's fine steps add up to the same rate.
  private static let zoomPerPoint = 0.01

  /// How far an arrow key pans, in points.
  private static let keyPan: CGFloat = 40

  override init(frame: NSRect) {
    super.init(frame: frame)

    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel("Canvas")
    setAccessibilityIdentifier("canvas-view")

    earlierRun.setAccessibilityIdentifier("canvas-earlier-run")
    earlierRun.isHidden = true
    empty.setAccessibilityIdentifier("canvas-empty")

    // A badge wraps or truncates in a narrow pane. It never widens the pane to fit its text.
    for badge in [earlierRun, empty] {
      badge.translatesAutoresizingMaskIntoConstraints = false
      badge.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      addSubview(badge)
    }

    NSLayoutConstraint.activate([
      earlierRun.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      earlierRun.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      empty.centerXAnchor.constraint(equalTo: centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: centerYAnchor),
      empty.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
    ])

    changed()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  private static func badge(_ text: String) -> NSTextField {
    let label = NSTextField(labelWithString: text)

    label.font = .preferredFont(forTextStyle: .callout)
    label.lineBreakMode = .byWordWrapping
    label.maximumNumberOfLines = 0
    label.alignment = .center
    label.drawsBackground = true

    return label
  }

  override var isFlipped: Bool { true }

  override var acceptsFirstResponder: Bool { true }

  override var mouseDownCanMoveWindow: Bool { false }

  func apply(_ palette: ThemePalette) {
    appearanceFlavor = palette.flavor
    surround = palette[.mantle]

    for badge in [earlierRun, empty] {
      badge.textColor = palette[.text].nsColor
      badge.backgroundColor = palette[.surface0].nsColor
    }

    needsDisplay = true
  }

  /// The transform from scene coordinates to the view's, under the current pan and zoom.
  var sceneTransform: CGAffineTransform {
    viewport.transform(extent: scene.extent, in: bounds.size)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }

    context.setFillColor(surround.cgColor)
    context.fill(bounds)

    CanvasRenderer.draw(
      scene, in: context, transform: sceneTransform, appearance: appearanceFlavor)
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    changed()
  }

  // MARK: Pan and zoom

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    pressStart = convert(event.locationInWindow, from: nil)
    dragPoint = nil
    pressIsControl = event.modifierFlags.contains(.control)
  }

  override func mouseDragged(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)

    guard let start = pressStart else { return }

    if dragPoint == nil {
      guard hypot(point.x - start.x, point.y - start.y) > Self.clickSlop else { return }

      dragPoint = start
    }

    guard let last = dragPoint else { return }

    pan(by: CGVector(dx: point.x - last.x, dy: point.y - last.y))
    dragPoint = point
  }

  override func mouseUp(with event: NSEvent) {
    defer {
      pressStart = nil
      dragPoint = nil
    }

    guard let start = pressStart, dragPoint == nil, !pressIsControl else { return }

    let point = convert(event.locationInWindow, from: nil)

    // A press that moved past the slop with no drag event in between is still a drag.
    guard hypot(point.x - start.x, point.y - start.y) <= Self.clickSlop else { return }

    onClick?(start)
  }

  override func scrollWheel(with event: NSEvent) {
    let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10

    guard delta != 0 else { return }

    zoom(
      by: exp(Double(delta) * Self.zoomPerPoint), about: convert(event.locationInWindow, from: nil))
  }

  override func magnify(with event: NSEvent) {
    zoom(by: 1 + Double(event.magnification), about: convert(event.locationInWindow, from: nil))
  }

  override func keyDown(with event: NSEvent) {
    switch event.specialKey {
    case .leftArrow?: pan(by: CGVector(dx: Self.keyPan, dy: 0))
    case .rightArrow?: pan(by: CGVector(dx: -Self.keyPan, dy: 0))
    case .upArrow?: pan(by: CGVector(dx: 0, dy: Self.keyPan))
    case .downArrow?: pan(by: CGVector(dx: 0, dy: -Self.keyPan))
    default: super.keyDown(with: event)
    }
  }

  func pan(by delta: CGVector) {
    viewport.drag(by: delta)
    changed()
  }

  /// Zooms about a point in the view. Nil zooms about the view's center, as a menu command does.
  func zoom(by factor: Double, about point: CGPoint? = nil) {
    let anchor = point ?? CGPoint(x: bounds.midX, y: bounds.midY)

    viewport.zoom(by: factor, about: anchor, extent: scene.extent, in: bounds.size)
    changed()
  }

  /// Back to the extent fitted to the pane.
  func fitToPane() {
    viewport.reset()
    changed()
  }

  private func changed() {
    empty.isHidden = scene.shapeCount > 0
    needsDisplay = true
    setAccessibilityValue(accessibilityText)
  }

  /// What VoiceOver reads, and what a UI test checks: the revision, the shapes, the view's zoom and
  /// pan, and whether the scene is from an earlier run.
  var accessibilityText: String {
    let zoom = String(format: "%.2f", viewport.zoom)
    let pan = String(format: "%.0f %.0f", viewport.pan.x, viewport.pan.y)
    let shapes = scene.shapeCount == 1 ? "1 shape" : "\(scene.shapeCount) shapes"
    let earlier = isFromEarlierRun ? ", from an earlier run" : ""

    return "revision \(revision), \(shapes), zoom \(zoom), pan \(pan)\(earlier)"
  }
}
