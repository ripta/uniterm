import AppKit
import AppletKit
import ImageViewerModel
import QuartzCore
import Theme
import os

/// What the pane shows apart from the image: a message, and the buttons that go with it.
struct PaneMessage: Equatable {
  var text: String
  var offersOpen: Bool
  var offersRetry: Bool
}

/// A key the image view acts on.
enum ImageKey: Equatable {
  case left
  case right
  case up
  case down
  case home
  case end
  case space
  case shiftSpace

  /// The key an event stands for, or nil when the view leaves it alone. A command, option, or
  /// control chord is never an image key, so the menu and the palette's own text keys are not
  /// taken from them.
  static func key(for event: NSEvent) -> ImageKey? {
    guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
      return nil
    }

    switch event.specialKey {
    case .leftArrow: return .left
    case .rightArrow: return .right
    case .upArrow: return .up
    case .downArrow: return .down
    case .home: return .home
    case .end: return .end
    default: break
    }

    guard event.charactersIgnoringModifiers == " " else { return nil }

    return event.modifierFlags.contains(.shift) ? .shiftSpace : .space
  }
}

/// One decoded tile of the zoomed image, ready to draw.
struct TileSprite {
  var key: TileKey
  var image: CGImage

  /// The tile's rectangle in its level's pixels.
  var rect: (x: Int, y: Int, width: Int, height: Int)

  /// Level pixels per native pixel.
  var ratio: Double

  var hdr: Bool
}

/// What changed in the viewport, for the owner that keeps tiles for it.
enum ViewportChange {
  /// The user moved the image or changed the zoom in one step.
  case moved

  /// A pinch ended. The view scaled what it held until now.
  case settled
}

/// The image viewer's body. A layer holds the fit-size bitmap, the backdrop, and sits where the
/// zoom puts the image. Tile layers lie over it and show the detail the helper decoded. A message
/// and its buttons stand in for the image when there is none.
///
/// The view owns the zoom and the pan. It never waits for a tile: a missing tile shows the
/// backdrop scaled to the same place.
///
/// A drop is accepted anywhere in the pane, and the owner decides what to do with it.
@MainActor
final class ImageViewerView: NSView {
  var onOpen: (() -> Void)?
  var onRetry: (() -> Void)?

  /// Gets a key the view acts on. Returns false to leave it unhandled.
  var onKey: ((ImageKey) -> Bool)?

  /// Gets the dropped file URLs, which may be none. Returns false to refuse them.
  var onDrop: (([URL]) -> Bool)?

  /// The pane changed size or moved to a display with another scale.
  var onGeometryChange: (() -> Void)?

  /// The zoom or the pan changed. Not called while a pinch is in progress.
  var onViewportChange: ((ViewportChange) -> Void)?

  /// Holds the backdrop and the tiles in the view's top-down space, which is `ZoomViewport`'s.
  private let contentLayer = CALayer()
  private let imageLayer = CALayer()
  private let tileContainer = CALayer()
  private var tileLayers: [TileKey: CALayer] = [:]
  private var sprites: [TileKey: TileSprite] = [:]
  private let messageLabel = NSTextField(wrappingLabelWithString: "")
  private let openButton = NSButton(title: "Open\u{2026}", target: nil, action: nil)
  private let retryButton = NSButton(title: "Try Again", target: nil, action: nil)
  private let buttons = NSStackView()
  private let messageStack = NSStackView()
  private let notice = NoticeBar(
    identifier: "image-viewer-notice",
    retryButton: NSButton(title: "Try Again", target: nil, action: nil))

  /// Says what a read of an image waits for.
  let readWait = ReadWaitNotice()

  /// The zoom and pan of the image on screen, or nil while there is none.
  private(set) var viewport: ZoomViewport?

  /// True from the first to the last event of a pinch.
  private(set) var isPinching = false

  private var lastDragLocation: CGPoint?

  /// A pinch began. The viewport is reported only when the fingers lift, so this is the owner's
  /// first word of the gesture.
  var onPinchBegin: (() -> Void)?

  private var resignObserver: (any NSObjectProtocol)?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)

    wantsLayer = true
    registerForDraggedTypes([.fileURL, .URL, .tiff, .png])

    layer?.masksToBounds = true

    imageLayer.magnificationFilter = .linear
    imageLayer.minificationFilter = .trilinear
    imageLayer.contentsGravity = .resize
    imageLayer.isHidden = true
    contentLayer.masksToBounds = true
    contentLayer.addSublayer(imageLayer)
    contentLayer.addSublayer(tileContainer)
    layer?.addSublayer(contentLayer)

    messageLabel.alignment = .center
    messageLabel.font = .systemFont(ofSize: 13)
    messageLabel.setAccessibilityIdentifier("image-viewer-message")

    openButton.target = self
    openButton.action = #selector(openPressed)
    openButton.bezelStyle = .rounded
    openButton.setAccessibilityIdentifier("image-viewer-open")

    retryButton.target = self
    retryButton.action = #selector(retryPressed)
    retryButton.bezelStyle = .rounded
    retryButton.setAccessibilityIdentifier("image-viewer-retry")

    buttons.orientation = .horizontal
    buttons.spacing = 8
    buttons.addArrangedSubview(retryButton)
    buttons.addArrangedSubview(openButton)

    messageStack.orientation = .vertical
    messageStack.alignment = .centerX
    messageStack.spacing = 12
    messageStack.translatesAutoresizingMaskIntoConstraints = false
    messageStack.addArrangedSubview(messageLabel)
    messageStack.addArrangedSubview(buttons)
    addSubview(messageStack)

    NSLayoutConstraint.activate([
      messageStack.centerXAnchor.constraint(equalTo: centerXAnchor),
      messageStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      messageStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
      messageStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
    ])

    notice.retryButton.target = self
    notice.retryButton.action = #selector(retryPressed)
    notice.translatesAutoresizingMaskIntoConstraints = false
    notice.isHidden = true
    addSubview(notice)

    NSLayoutConstraint.activate([
      notice.centerXAnchor.constraint(equalTo: centerXAnchor),
      notice.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
      notice.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
      notice.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
    ])

    readWait.translatesAutoresizingMaskIntoConstraints = false
    addSubview(readWait)

    NSLayoutConstraint.activate([
      readWait.centerXAnchor.constraint(equalTo: centerXAnchor),
      readWait.topAnchor.constraint(equalTo: topAnchor, constant: 16),
      readWait.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
      readWait.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("image-viewer")
    apply(.latte)
    show(message: PaneMessage(text: "", offersOpen: false, offersRetry: false))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// The scale of the display the pane is on.
  var backingScale: CGFloat {
    backingScaleSource?() ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
  }

  /// Stands in for the window's display, so a test can move the pane to a display of another
  /// scale.
  var backingScaleSource: (() -> CGFloat)?

  /// The size `native` shows at fit in this pane, in backing pixels. Nothing is enlarged past
  /// actual size.
  func displayedPixels(for native: PixelSize, actualScale: Double) -> PixelSize {
    let fit = ZoomViewport(native: native, pane: bounds.size, actualScale: actualScale).fitScale
    let scale = Double(backingScale)

    return PixelSize(
      width: Int((Double(native.width) * fit * scale).rounded()),
      height: Int((Double(native.height) * fit * scale).rounded()))
  }

  func apply(_ palette: ThemePalette) {
    appearance = NSAppearance(named: palette.flavor == .mocha ? .darkAqua : .aqua)
    layer?.backgroundColor = palette[.base].cgColor
    messageLabel.textColor = palette[.subtext1].nsColor
    notice.apply(palette)
    readWait.apply(palette)
  }

  /// Says something over the image that stays on screen, with a way to try again.
  func showNotice(_ text: String, offersRetry: Bool = true) {
    notice.label.stringValue = text
    notice.retryButton.isHidden = !offersRetry
    notice.isHidden = false
    NSAccessibility.post(
      element: notice.label, notification: .announcementRequested,
      userInfo: [
        .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }

  /// Tells VoiceOver something that shows away from where the user is.
  func announce(_ text: String) {
    NSAccessibility.post(
      element: self, notification: .announcementRequested,
      userInfo: [
        .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
  }

  func hideNotice() {
    notice.isHidden = true
  }

  /// The words shown over the image, or nil with none.
  var noticeText: String? { notice.isHidden ? nil : notice.label.stringValue }

  /// True while the words over the image come with a Try Again button.
  var noticeOffersRetry: Bool { !notice.isHidden && !notice.retryButton.isHidden }

  /// Shows `image`, whose pixels are of `native` size at full resolution. The image shows at fit,
  /// unless `keepingZoom` is set and the image on screen is the same size, as when a sharper decode
  /// of the same image replaces its backdrop.
  func show(
    image: CGImage, native: PixelSize, actualScale: Double, hdr: Bool, keepingZoom: Bool = false
  ) {
    let keep = keepingZoom && viewport?.native == native

    if !keep { isPinching = false }

    if !keep {
      viewport = ZoomViewport(native: native, pane: bounds.size, actualScale: actualScale)
      setTiles([])
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    imageLayer.contents = image
    imageLayer.magnificationFilter = .linear
    imageLayer.preferredDynamicRange = hdr ? .high : .standard
    imageLayer.isHidden = false
    CATransaction.commit()

    messageStack.isHidden = true
    needsLayout = true
    placeLayers()
    setAccessibilityLabel("Image")
  }

  /// Swaps the bitmap without touching the pane's state, as an animation does. A frame decoded for
  /// a zoom magnifies with nearest-neighbor sampling, as the tiles of a still do.
  func swap(image: CGImage, zoomed: Bool = false) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    imageLayer.contents = image
    imageLayer.magnificationFilter = zoomed ? .nearest : .linear
    CATransaction.commit()
  }

  func show(message: PaneMessage) {
    isPinching = false
    viewport = nil
    setTiles([])
    imageLayer.contents = nil
    imageLayer.isHidden = true
    messageStack.isHidden = false
    hideNotice()
    messageLabel.stringValue = message.text
    messageLabel.isHidden = message.text.isEmpty
    openButton.isHidden = !message.offersOpen
    retryButton.isHidden = !message.offersRetry
    buttons.isHidden = !message.offersOpen && !message.offersRetry
    setAccessibilityLabel(message.text)
  }

  /// The words the pane shows in place of an image.
  var messageText: String { messageLabel.stringValue }

  /// True while the pane shows an image, and not a message in its place.
  var showsImage: Bool { !imageLayer.isHidden }

  /// The frame of the image layer in points, or nil with no image.
  var imageFrame: CGRect? {
    guard !imageLayer.isHidden else { return nil }

    return imageLayer.frame
  }

  override func keyDown(with event: NSEvent) {
    if let key = ImageKey.key(for: event), onKey?(key) == true { return }

    super.keyDown(with: event)
  }

  override func layout() {
    super.layout()

    viewport?.resize(pane: bounds.size)
    placeLayers()
    onGeometryChange?()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    clampToCeiling()
    placeLayers()
    onGeometryChange?()
  }

  /// Brings a scale past the current display's ceiling down to it. Returns true when it changed the
  /// viewport. The caller places the layers and tells the owner.
  @discardableResult
  private func clampToCeiling() -> Bool {
    guard var next = viewport else { return false }

    let before = next

    next.clampScale(backing: Double(backingScale))

    guard next != before else { return false }

    viewport = next

    return true
  }

  /// Puts the backdrop and every tile where the viewport says. Edges snap to whole device pixels,
  /// so neighboring tiles share an edge and no seam shows.
  private func placeLayers() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    // A flipped view's backing layer is already top-down on screen, whatever its
    // `isGeometryFlipped` reads. Sublayers use the view's own coordinates, so no layer here flips.
    contentLayer.frame = bounds
    tileContainer.frame = contentLayer.bounds

    guard let viewport else { return }

    let backing = backingScale
    let origin = viewport.origin
    let scale = viewport.scale

    func snap(_ value: Double) -> CGFloat {
      CGFloat((value * Double(backing)).rounded() / Double(backing))
    }

    imageLayer.contentsScale = backing
    imageLayer.frame = CGRect(
      x: snap(origin.x), y: snap(origin.y),
      width: snap(Double(viewport.native.width) * scale),
      height: snap(Double(viewport.native.height) * scale))

    for (key, sprite) in sprites {
      guard let tile = tileLayers[key] else { continue }

      let left = snap(origin.x + Double(sprite.rect.x) / sprite.ratio * scale)
      let top = snap(origin.y + Double(sprite.rect.y) / sprite.ratio * scale)
      let right = snap(origin.x + Double(sprite.rect.x + sprite.rect.width) / sprite.ratio * scale)
      let bottom = snap(
        origin.y + Double(sprite.rect.y + sprite.rect.height) / sprite.ratio * scale)

      tile.frame = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
  }

  /// Replaces the tiles on screen. A tile already shown keeps its layer.
  func setTiles(_ next: [TileSprite]) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    let wanted = Set(next.map(\.key))

    for key in tileLayers.keys where !wanted.contains(key) {
      tileLayers.removeValue(forKey: key)?.removeFromSuperlayer()
    }

    sprites = [:]

    for sprite in next {
      sprites[sprite.key] = sprite

      let tile: CALayer

      if let existing = tileLayers[sprite.key] {
        tile = existing
      } else {
        tile = CALayer()
        tile.magnificationFilter = .nearest
        tile.minificationFilter = .trilinear
        tile.contentsGravity = .resize
        tileContainer.addSublayer(tile)
        tileLayers[sprite.key] = tile
      }

      tile.contents = sprite.image
      tile.contentsScale = backingScale
      tile.preferredDynamicRange = sprite.hdr ? .high : .standard
    }

    placeLayers()
  }

  /// The number of tile layers on screen, for tests.
  var tileCount: Int { tileLayers.count }

  // MARK: Zoom

  enum ZoomTarget {
    case fit
    case actual
    case step(zoomingIn: Bool)

    /// An exact scale in points per image pixel. A scale at or below fit shows fit, and one past
    /// the ceiling is held at it.
    case scale(Double)
  }

  /// Changes the zoom. Returns false when nothing changed, as at fit when zooming out.
  @discardableResult
  func zoom(_ target: ZoomTarget, anchor: CGPoint? = nil) -> Bool {
    guard var next = viewport else { return false }

    let before = next

    switch target {
    case .fit: next.showFit()
    case .actual: next.showActualSize(anchor: anchor, backing: Double(backingScale))
    case .step(let zoomingIn):
      next.setScale(
        next.steppedScale(zoomingIn: zoomingIn), anchor: anchor, backing: Double(backingScale))
    case .scale(let scale):
      next.setScale(scale, anchor: anchor, backing: Double(backingScale))
    }

    guard next != before else { return false }

    viewport = next
    placeLayers()
    onViewportChange?(.moved)

    return true
  }

  /// Puts back a viewport the pane held before, as when a zoom is refused.
  func restore(_ saved: ZoomViewport) {
    guard saved.native == viewport?.native else { return }

    var next = saved

    next.resize(pane: bounds.size)
    next.clampScale(backing: Double(backingScale))
    viewport = next
    placeLayers()
    onViewportChange?(.moved)
  }

  /// Moves the image under the pane by `delta` points. Does nothing at fit.
  @discardableResult
  func pan(byPoints delta: CGSize) -> Bool {
    guard var next = viewport, !next.isFit else { return false }

    let before = next

    next.pan(byPoints: delta)

    guard next != before else { return true }

    viewport = next
    placeLayers()

    if !isPinching { onViewportChange?(.moved) }

    return true
  }

  override func scrollWheel(with event: NSEvent) {
    guard viewport?.isFit == false else {
      #if DEBUG
        ImageViewerScrollLog.log(event, unit: 0, viewport: viewport)
      #endif

      super.scrollWheel(with: event)
      return
    }

    let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10

    pan(byPoints: CGSize(width: event.scrollingDeltaX * unit, height: event.scrollingDeltaY * unit))

    #if DEBUG
      ImageViewerScrollLog.log(event, unit: unit, viewport: viewport)
    #endif
  }

  enum PinchPhase {
    case began
    case changed
    case ended
  }

  override func magnify(with event: NSEvent) {
    let phase: PinchPhase

    switch event.phase {
    case .began: phase = .began
    case .ended, .cancelled: phase = .ended
    default: phase = .changed
    }

    pinch(phase, magnification: event.magnification, at: convert(event.locationInWindow, from: nil))
  }

  /// Ends a pinch whose last event never came, as when the window loses key in the middle of one.
  /// AppKit promises an end event only while the gesture's window stays the target, so the view
  /// does not wait for one. The owner hears a settled viewport, as it would at a normal end.
  func cancelPinch() {
    guard isPinching else { return }

    isPinching = false
    onViewportChange?(.settled)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    cancelPinch()

    // A view out of the window reads the main screen's scale, which is not the display it left.
    // A tab hidden during a display move may get no word of it, so the clamp runs on return.
    if window != nil, clampToCeiling() {
      placeLayers()
      onViewportChange?(.moved)
    }

    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }

    resignObserver = window.map { window in
      NotificationCenter.default.addObserver(
        forName: NSWindow.didResignKeyNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.cancelPinch() }
      }
    }
  }

  isolated deinit {
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
  }

  /// One step of a pinch. The view scales what it holds while the fingers move. It reports a
  /// settled viewport once, when they lift, so the tiles for the new zoom are asked for then.
  func pinch(_ phase: PinchPhase, magnification: CGFloat, at location: CGPoint) {
    switch phase {
    case .began:
      isPinching = true
      onPinchBegin?()

    case .ended:
      isPinching = false
      onViewportChange?(.settled)
      return

    case .changed:
      break
    }

    guard var next = viewport else { return }

    next.zoom(by: 1 + Double(magnification), anchor: location, backing: Double(backingScale))

    guard next != viewport else { return }

    viewport = next
    placeLayers()
  }

  /// A two-finger double-tap. At fit it zooms in around the pointer, and anywhere else it goes
  /// back to fit. An image that fits at actual size has no actual-size zoom to go to, so the tap
  /// steps in once instead, as the zoom-in command does.
  override func smartMagnify(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)

    #if DEBUG
      ImageViewerScrollLog.logSmartMagnify(at: point, viewport: viewport)
    #endif

    guard let viewport else { return }

    if !viewport.isFit {
      zoom(.fit)
    } else if viewport.fitScale < viewport.actualScale {
      zoom(.actual, anchor: point)
    } else {
      zoom(.step(zoomingIn: true), anchor: point)
    }
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    lastDragLocation = convert(event.locationInWindow, from: nil)
  }

  /// Pans by the pointer's own movement in this view's top-down space. The event's `deltaX` and
  /// `deltaY` carry no sign contract that matches the scroll path, so they stay unused.
  override func mouseDragged(with event: NSEvent) {
    let current = convert(event.locationInWindow, from: nil)

    guard let last = lastDragLocation else {
      lastDragLocation = current
      return
    }

    lastDragLocation = current
    pan(byPoints: CGSize(width: current.x - last.x, height: current.y - last.y))
  }

  override func mouseUp(with event: NSEvent) {
    lastDragLocation = nil
  }

  @objc private func openPressed() {
    onOpen?()
  }

  @objc private func retryPressed() {
    onRetry?()
  }

  // MARK: Drop

  private func droppedFiles(_ sender: any NSDraggingInfo) -> [URL] {
    let objects = sender.draggingPasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])

    return (objects as? [URL]) ?? []
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    onDrop?(droppedFiles(sender)) ?? false
  }
}

#if DEBUG
  /// Logs one line per scroll event the image view pans with, for capturing what a real trackpad
  /// sends. The app turns it on at start when `UNITERM_DEBUG_SCROLL=1` was in its environment.
  /// The app reads its debug variables once, in `main`, from its startup snapshot, and sets this.
  public enum ImageViewerScrollLog {
    @MainActor public static var enabled = false

    private static let logger = Logger(subsystem: "dev.uniterm.app", category: "scroll")

    @MainActor
    static func logSmartMagnify(at point: CGPoint, viewport: ZoomViewport?) {
      guard enabled else { return }

      let isFit = viewport?.isFit ?? true
      let fit = viewport?.fitScale ?? 0
      let actual = viewport?.actualScale ?? 0

      logger.notice(
        """
        smartMagnify at=(\(point.x, privacy: .public), \(point.y, privacy: .public)) \
        isFit=\(isFit, privacy: .public) fitScale=\(fit, privacy: .public) \
        actualScale=\(actual, privacy: .public)
        """)
    }

    @MainActor
    static func log(_ event: NSEvent, unit: CGFloat, viewport: ZoomViewport?) {
      guard enabled else { return }

      let dx = event.scrollingDeltaX
      let dy = event.scrollingDeltaY
      let precise = event.hasPreciseScrollingDeltas
      let inverted = event.isDirectionInvertedFromDevice
      let phase = event.phase.rawValue
      let momentum = event.momentumPhase.rawValue
      let isFit = viewport?.isFit ?? true

      logger.notice(
        """
        scroll dx=\(dx, privacy: .public) dy=\(dy, privacy: .public) \
        precise=\(precise, privacy: .public) inverted=\(inverted, privacy: .public) \
        phase=\(phase, privacy: .public) momentum=\(momentum, privacy: .public) \
        isFit=\(isFit, privacy: .public) \
        pan=(\(dx * unit, privacy: .public), \(dy * unit, privacy: .public))
        """)
    }
  }
#endif
