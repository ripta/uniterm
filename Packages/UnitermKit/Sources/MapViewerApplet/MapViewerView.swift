import AppKit
import AppletKit
import GeoData
import MapKit
import PlaceSearch
import Theme

/// The map viewer's body: a map view, and a box over it that says the file failed or is opening.
///
/// The map belongs to MapKit, which owns pan and zoom. This view hands it a region and a style,
/// and reports the region the map settles on. It never reads its window's appearance. The owner
/// sets the light or dark look from the palette.
@MainActor
final class MapViewerView: NSView, MKMapViewDelegate, NSPopoverDelegate {
  /// Gets the region the map settled on after the user moved it.
  var onRegionSettled: ((GeoRegion) -> Void)?

  /// Gets every region the map settles on, whoever moved it.
  var onRegionShown: ((GeoRegion) -> Void)?

  /// Gets the region of a place the user picked in the place search.
  var onPlacePicked: ((GeoRegion) -> Void)?

  /// Gets a request to add a pin at a coordinate, from the map's context menu.
  var onAddPin: ((GeoCoordinate) -> Void)?

  /// Gets a pin the user edited in the popover: the pin as it was, and as it is now.
  var onUpdatePin: ((GeoPin, GeoPin) -> Void)?

  /// Gets a pin the user asked to remove.
  var onRemovePin: ((GeoPin) -> Void)?

  /// Gets the Add Pin button of the pin list.
  var onAddPinAtCenter: (() -> Void)?

  /// Gets the coordinate of a single primary click on the empty map.
  var onMapClicked: ((GeoCoordinate) -> Void)?

  /// Gets a single pin the user selected. A cluster is never reported.
  var onPinSelected: ((MapPinAnnotation) -> Void)?

  /// The applet's undo stack. The window's Undo reaches it through the responder chain while the
  /// map has focus.
  weak var ownUndoManager: UndoManager?

  override var undoManager: UndoManager? { ownUndoManager ?? super.undoManager }

  /// The file's pins in file order, as the last update gave them. MapKit keeps its annotations in no
  /// order, so the list reads this.
  private var filePinsInOrder: [GeoPin] = []

  /// The list of pins beside the map, while it shows.
  private(set) var pinList: PinListView?
  private var mapTrailing: NSLayoutConstraint?

  /// The pin editor, while it shows.
  private(set) var editor: (popover: NSPopover, controller: PinEditorController)?

  /// The place search over the map, while it shows.
  private(set) var placeSearch: PlaceSearchView?

  /// Gets the reason the map could not load.
  /// Called with why the map's tiles fail to load, and with nil once they load. MapKit can
  /// report the same failure many times.
  var onTilesChanged: ((String?) -> Void)?

  /// Gets the files dropped on the pane. Returns false to refuse them.
  var onDrop: (([URL]) -> Bool)?

  let mapView = MKMapView()

  /// The tab's words for a read that waits for its drive, over the map.
  private let readWait: ReadWaitNotice

  /// Says over the map that a save or a check was refused. It takes no focus.
  private(set) lazy var notice = NoticeBar(
    identifier: "map-viewer-notice",
    retryButton: PaneActionButton(title: "Try Again", identifier: "map-viewer-notice-retry") {
      [weak self] in self?.onNoticeRetry?()
    })
  var onNoticeRetry: (() -> Void)?

  /// How the bar's words reach VoiceOver. A test records them.
  var announce: ((String) -> Void)?

  /// The refusal the bar shows, and the last one VoiceOver heard.
  private var refusal = 0
  private var saidRefusal = 0

  /// Keeps those words above the explanation while both show.
  private var readWaitAboveExplanation: NSLayoutConstraint?

  private let explanation = NSBox()
  private let explanationLabel = NSTextField(wrappingLabelWithString: "")
  private lazy var tryAgainButton = PaneActionButton(
    title: "Try Again", identifier: "map-viewer-try-again"
  ) { [weak self] in self?.onTryAgain?() }
  var onTryAgain: (() -> Void)?
  private lazy var reloadButton = PaneActionButton(
    title: "Reload", identifier: "map-viewer-reload"
  ) { [weak self] in self?.onReload?() }
  var onReload: (() -> Void)?
  private var markers = NSHashTable<MapMarkerView>.weakObjects()
  private var palette = ThemePalette.latte
  private var pendingRegion: GeoRegion?
  private var eventMonitor: Any?
  private var click = MapClickTracker()

  /// The pin a replaced layer selected again, so the selection it restores is not reported as the
  /// user's. It is weak, so a removed pin is not held. A deselect of the pin clears it, so a later
  /// selection by the user is always reported, even when MapKit never reported the restored one.
  private weak var restoredSelection: MapPinAnnotation?

  /// True from the user's first gesture on the map until MapKit reports where it settled. Only a
  /// settle the user caused is reported. MapKit also reports a region after one is set, after a
  /// resize, and for its own default, and none of those belongs in the description.
  ///
  /// A gesture can move nothing, such as a click or a keystroke the map ignores. Setting a region
  /// and resizing the map both clear the mark, so a stale one never claims the report that follows.
  private(set) var userIsMoving = false
  private(set) var style = MapStyle.standard

  init(readWait: ReadWaitNotice = ReadWaitNotice()) {
    self.readWait = readWait

    super.init(frame: .zero)

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("map-viewer")
    setAccessibilityLabel("Map")

    mapView.delegate = self
    mapView.translatesAutoresizingMaskIntoConstraints = false
    mapView.setAccessibilityIdentifier("map-viewer-map")
    addSubview(mapView)

    explanationLabel.translatesAutoresizingMaskIntoConstraints = false
    explanationLabel.setAccessibilityIdentifier("map-viewer-explanation")
    explanationLabel.maximumNumberOfLines = 0

    explanation.boxType = .custom
    explanation.cornerRadius = 8
    explanation.borderWidth = 0
    explanation.translatesAutoresizingMaskIntoConstraints = false
    tryAgainButton.isHidden = true
    reloadButton.isHidden = true

    let explained = NSStackView(views: [explanationLabel, tryAgainButton, reloadButton])
    explained.orientation = .vertical
    explained.alignment = .leading
    explained.translatesAutoresizingMaskIntoConstraints = false
    explanation.contentView = explained
    explanation.isHidden = true
    addSubview(explanation)

    readWait.translatesAutoresizingMaskIntoConstraints = false
    addSubview(readWait)

    notice.translatesAutoresizingMaskIntoConstraints = false
    notice.isHidden = true
    addSubview(notice)

    // It stands at the map's top, and below the place search while that shows.
    let noticeAtTop = notice.topAnchor.constraint(equalTo: mapView.topAnchor, constant: 12)
    noticeAtTop.priority = .defaultHigh
    readWaitAboveExplanation = readWait.bottomAnchor.constraint(
      lessThanOrEqualTo: explanation.topAnchor, constant: -8)

    // It stands where the explanation does, clear of the map's own words along the bottom edge.
    let readWaitAtBottom = readWait.bottomAnchor.constraint(
      equalTo: bottomAnchor, constant: -28)
    readWaitAtBottom.priority = .defaultHigh

    mapView.register(
      MapMarkerView.self, forAnnotationViewWithReuseIdentifier: MapMarkerView.pinReuse)
    mapView.register(
      MapMarkerView.self, forAnnotationViewWithReuseIdentifier: MapMarkerView.clusterReuse)
    registerForDraggedTypes([.fileURL])

    NSLayoutConstraint.activate([
      readWaitAtBottom,
      noticeAtTop,
      notice.centerXAnchor.constraint(equalTo: mapView.centerXAnchor),
      notice.leadingAnchor.constraint(greaterThanOrEqualTo: mapView.leadingAnchor, constant: 12),
      notice.trailingAnchor.constraint(lessThanOrEqualTo: mapView.trailingAnchor, constant: -12),
      readWait.centerXAnchor.constraint(equalTo: mapView.centerXAnchor),
      readWait.leadingAnchor.constraint(greaterThanOrEqualTo: mapView.leadingAnchor, constant: 12),
      readWait.trailingAnchor.constraint(lessThanOrEqualTo: mapView.trailingAnchor, constant: -12),
      explanation.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      explanation.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28),
      explanation.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
      explanation.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
      // The box takes no size from its content view by itself, and then fills nothing.
      explained.leadingAnchor.constraint(equalTo: explanation.leadingAnchor, constant: 12),
      explained.trailingAnchor.constraint(equalTo: explanation.trailingAnchor, constant: -12),
      explained.topAnchor.constraint(equalTo: explanation.topAnchor, constant: 8),
      explained.bottomAnchor.constraint(equalTo: explanation.bottomAnchor, constant: -8),
      mapView.leadingAnchor.constraint(equalTo: leadingAnchor),
      mapView.topAnchor.constraint(equalTo: topAnchor),
      mapView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    let trailing = mapView.trailingAnchor.constraint(equalTo: trailingAnchor)
    trailing.isActive = true
    mapTrailing = trailing

    show(style: .standard)
    apply(.latte)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  // MARK: Region

  /// Shows `region`. A map with no size yet takes it at its first layout, since a region set on a
  /// map with no frame is fitted to nothing.
  func show(region: GeoRegion) {
    userIsMoving = false
    pendingRegion = region
    applyPendingRegion()
  }

  /// A resize makes MapKit report a region before the layout pass, so the mark clears here.
  override func setFrameSize(_ newSize: NSSize) {
    if newSize != frame.size { userIsMoving = false }

    super.setFrameSize(newSize)
  }

  override func layout() {
    super.layout()
    applyPendingRegion()
  }

  private func applyPendingRegion() {
    guard let region = pendingRegion, mapView.bounds.width > 0, mapView.bounds.height > 0 else {
      return
    }

    pendingRegion = nil

    mapView.setRegion(
      MKCoordinateRegion(
        center: CLLocationCoordinate2D(
          latitude: region.center.latitude, longitude: region.center.longitude),
        span: MKCoordinateSpan(
          latitudeDelta: region.span.latitudeDelta, longitudeDelta: region.span.longitudeDelta)),
      animated: false)
  }

  /// The region the map shows now, or nil when MapKit reports one a region cannot hold.
  var currentRegion: GeoRegion? {
    let region = mapView.region

    return GeoRegion(
      center: GeoCoordinate(
        latitude: region.center.latitude, longitude: region.center.longitude),
      span: GeoSpan(
        latitudeDelta: region.span.latitudeDelta, longitudeDelta: region.span.longitudeDelta))
  }

  func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
    if pendingRegion == nil, let shown = currentRegion { onRegionShown?(shown) }

    guard userIsMoving, pendingRegion == nil, let reported = currentRegion else { return }

    userIsMoving = false
    onRegionSettled?(reported)
  }

  // MARK: User gestures

  /// Marks the map as moved by the user. The next settle is reported, and the mark clears.
  func noteUserGesture() {
    userIsMoving = true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    sayNotice()

    if let eventMonitor {
      NSEvent.removeMonitor(eventMonitor)
      self.eventMonitor = nil
    }

    guard window != nil else { return }

    let gestures: NSEvent.EventTypeMask = [
      .leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .magnify, .smartMagnify,
      .keyDown, .rightMouseDown,
    ]

    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: gestures) { [weak self] event in
      let taken = MainActor.assumeIsolated { () -> Bool in
        guard let self else { return false }

        if event.type == .rightMouseDown { return self.showContextMenu(for: event) }

        self.observe(event)
        self.track(click: event)
        return false
      }

      return taken ? nil : event
    }
  }

  func observe(_ event: NSEvent) {
    guard let window, event.window === window else { return }

    let point = mapView.convert(event.locationInWindow, from: nil)

    if event.type == .keyDown {
      // A command moves nothing on the map. Cmd-O and Cmd-K reach it while the map has focus.
      if event.modifierFlags.contains(.command) { return }

      if let responder = window.firstResponder as? NSView, responder.isDescendant(of: mapView) {
        noteUserGesture()
      }
    } else if let placeSearch,
      placeSearch.isMousePoint(
        placeSearch.convert(event.locationInWindow, from: nil), in: placeSearch.bounds)
    {
      return
    } else if mapView.isMousePoint(point, in: mapView.bounds) {
      noteUserGesture()

      if event.type == .leftMouseDown { takeFocus(in: window) }
    }
  }

  // MARK: Clicks

  /// Feeds a mouse event to the click tracker. A click is reported only when it is a single primary
  /// press and release on the empty map, with no drag between.
  func track(click event: NSEvent) {
    guard let window, event.window === window else { return }

    switch event.type {
    case .leftMouseDown:
      clickBegan(
        atWindowPoint: event.locationInWindow,
        hit: window.contentView?.hitTest(event.locationInWindow), clickCount: event.clickCount,
        control: event.modifierFlags.contains(.control))

    case .leftMouseDragged:
      clickDragged(toWindowPoint: event.locationInWindow)

    case .leftMouseUp:
      clickEnded(atWindowPoint: event.locationInWindow)

    default:
      break
    }
  }

  /// Moves the press to a point in the window. A move past a few points makes it a drag.
  func clickDragged(toWindowPoint point: NSPoint) {
    click.dragged(to: point)
  }

  /// Reports the click that just ended at a point in the window, when it was one.
  func clickEnded(atWindowPoint point: NSPoint) {
    guard click.ended(at: point) else { return }

    let local = mapView.convert(point, from: nil)
    let coordinate = mapView.convert(local, toCoordinateFrom: mapView)

    onMapClicked?(GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude))
  }

  /// Starts a press at a point in the window. It can become a click only when it is a first
  /// press, made without Control, on the empty map under `hit`.
  func clickBegan(
    atWindowPoint point: NSPoint, hit: NSView?, clickCount: Int = 1, control: Bool = false
  ) {
    click.began(
      at: point, eligible: clickCount == 1 && !control && isEmptyMap(hit: hit))
  }

  /// Fragments of the class names of MapKit's callout and its controls. MapKit does not publish the
  /// classes, so the names are matched.
  private static let mapKitChrome = [
    "Callout", "Control", "Compass", "Scale", "Legal", "Attribution",
  ]

  /// True when `hit`, the view under a press, is the map's own surface. A pin or a cluster, a
  /// callout, MapKit's own controls such as the zoom control, the compass, and the scale, the
  /// legal link, the place search, and the pin list are not, and a press there is theirs.
  func isEmptyMap(hit: NSView?) -> Bool {
    guard let hit, hit.isDescendant(of: mapView) else { return false }

    var view: NSView? = hit

    while let current = view, current !== mapView {
      if current is MapMarkerView || current is MKAnnotationView { return false }

      if current is NSControl { return false }

      let name = String(describing: type(of: current))

      if Self.mapKitChrome.contains(where: name.contains) { return false }

      view = current.superview
    }

    return true
  }

  /// MapKit's map does not take the first responder on a click, so the pane's focus mark, which
  /// follows the responder, would stay on the pane clicked before.
  private func takeFocus(in window: NSWindow) {
    if let responder = window.firstResponder as? NSView, responder.isDescendant(of: mapView) {
      return
    }

    window.makeFirstResponder(mapView)
  }

  /// Stops watching events. The owner calls it when the pane closes.
  func stopObserving() {
    if let eventMonitor {
      NSEvent.removeMonitor(eventMonitor)
      self.eventMonitor = nil
    }
  }

  // MARK: Commands

  /// False in tests, so a command's move lands before the test reads the camera.
  var animatesCommands = true

  /// Moves the camera closer by `factor`, or away when it is below 1. MapKit clamps the distance
  /// to the zoom range it allows, so a zoom at either end does nothing.
  ///
  /// A zoom is the user's move. Its settle is reported, so the region it shows is saved.
  func zoom(closerBy factor: Double) {
    guard let camera = mapView.camera.copy() as? MKMapCamera else { return }

    camera.centerCoordinateDistance /= factor
    move(to: camera)
  }

  /// True when the map is turned away from north.
  var isTurned: Bool { abs(mapView.camera.heading) > 0.5 }

  /// Turns the map back to face north, keeping its center and zoom.
  func faceNorth() {
    guard let camera = mapView.camera.copy() as? MKMapCamera else { return }

    camera.heading = 0
    move(to: camera)
  }

  private func move(to camera: MKMapCamera) {
    noteUserGesture()
    mapView.setCamera(camera, animated: animatesCommands)
  }

  // MARK: Editing pins

  /// The file pin at a point in the window, as a right-click finds it.
  private func filePin(atWindowPoint point: NSPoint) -> MapPinAnnotation? {
    var view = window?.contentView?.hitTest(point)

    while let current = view {
      if let marker = current as? MapMarkerView {
        return (marker.annotation as? MapPinAnnotation).flatMap { $0.isEditable ? $0 : nil }
      }

      view = current.superview
    }

    return nil
  }

  /// True while the map itself has the keyboard. Remove Pin's key is Cmd-Delete, which a text
  /// field such as the place search uses to delete text, so the key works only here.
  var mapHasKeyboard: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }

    return responder === mapView || responder.isDescendant(of: mapView)
  }

  /// The selected file pin, which Edit Pin and Remove Pin act on.
  var selectedFilePin: MapPinAnnotation? {
    mapView.selectedAnnotations.lazy.compactMap { $0 as? MapPinAnnotation }.first {
      $0.isEditable
    }
  }

  /// Shows the map's context menu for a right-click on the map, and returns true when it took the
  /// click. The map's own views never see it, since MapKit's inner views do not ask the map for a
  /// menu. A click on the place search or the pin list is theirs.
  private func showContextMenu(for event: NSEvent) -> Bool {
    guard let window, event.window === window else { return false }

    let point = mapView.convert(event.locationInWindow, from: nil)

    guard mapView.isMousePoint(point, in: mapView.bounds) else { return false }

    if let placeSearch,
      placeSearch.isMousePoint(
        placeSearch.convert(event.locationInWindow, from: nil), in: placeSearch.bounds)
    {
      return false
    }

    let menu = NSMenu()
    menu.setAccessibilityIdentifier("map-context-menu")
    contextItems(atWindowPoint: event.locationInWindow).forEach(menu.addItem)
    NSMenu.popUpContextMenu(menu, with: event, for: mapView)

    return true
  }

  /// The context menu's items for a click at a point in the window. A test reads them.
  func contextItems(atWindowPoint point: NSPoint) -> [NSMenuItem] {
    if let pin = filePin(atWindowPoint: point) {
      return [
        ClosureMenuItem("Edit Pin\u{2026}") { [weak self] in self?.showEditor(for: pin) },
        ClosureMenuItem("Remove Pin") { [weak self] in self?.onRemovePin?(pin.pin) },
      ]
    }

    let local = mapView.convert(point, from: nil)
    let coordinate = mapView.convert(local, toCoordinateFrom: mapView)
    let target = GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude)

    return [ClosureMenuItem("Add Pin Here") { [weak self] in self?.onAddPin?(target) }]
  }

  /// A drag of a file pin ends as a move. MapKit moved the annotation, and the edit puts the file's
  /// new coordinate in place.
  func mapView(
    _ mapView: MKMapView, annotationView view: MKAnnotationView,
    didChange newState: MKAnnotationView.DragState,
    fromOldState oldState: MKAnnotationView.DragState
  ) {
    guard newState == .ending || newState == .canceling,
      let annotation = view.annotation as? MapPinAnnotation
    else { return }

    view.dragState = .none

    guard newState == .ending else { return }

    let moved = annotation.coordinate
    let old = annotation.pin
    let new = GeoPin(
      id: old.id, coordinate: GeoCoordinate(latitude: moved.latitude, longitude: moved.longitude),
      label: old.label == GeoFileLayerBuilder.coordinateText(old.coordinate)
        ? GeoFileLayerBuilder.coordinateText(
          GeoCoordinate(latitude: moved.latitude, longitude: moved.longitude)) : old.label,
      accent: old.accent, glyph: old.glyph)

    onUpdatePin?(old, new)
  }

  /// A pin selected on the map is selected in the list too, without moving the map.
  func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
    if let cluster = view.annotation as? MKClusterAnnotation {
      expand(cluster)
      return
    }

    guard let pin = view.annotation as? MapPinAnnotation else { return }

    if pin.isEditable { pinList?.select(id: pin.pin.id) }

    if pin === restoredSelection {
      restoredSelection = nil
      return
    }

    onPinSelected?(pin)
  }

  /// Marks `pin` as selected again by a redraw, so the selection MapKit reports for it is not the
  /// user's.
  func markSelectionRestored(_ pin: MapPinAnnotation) {
    restoredSelection = pin
  }

  func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
    if let pin = view.annotation as? MapPinAnnotation, pin === restoredSelection {
      restoredSelection = nil
    }
  }

  /// Zooms to the members of a cluster the user selected, so they show apart. Selecting a cluster
  /// selects no pin.
  func expand(_ cluster: MKClusterAnnotation) {
    mapView.deselectAnnotation(cluster, animated: false)

    let members = cluster.memberAnnotations.map {
      GeoCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
    }

    guard let region = GeoRegion.fitting(members) else { return }

    // MapKit reports the change inside `setRegion`, before a gesture mark could catch it. The fit is
    // the user's move, so it is reported here as settled, the way Zoom to Fit Pins saves its fit.
    show(region: region)
    onRegionSettled?(region)
  }

  /// Shows the editor for a file pin, over its marker when it is on screen.
  func showEditor(for annotation: MapPinAnnotation) {
    closeEditor()

    var used: [PinGlyph] = []

    for glyph in filePinsInOrder.compactMap(\.glyph) where !used.contains(glyph) {
      used.append(glyph)
    }

    let controller = PinEditorController(
      pin: annotation.pin, layerAccent: annotation.layerAccent, palette: palette, used: used)
    let popover = NSPopover()
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.delegate = self

    controller.onDone = { [weak self] edited in
      self?.closeEditor()
      self?.onUpdatePin?(annotation.pin, edited)
    }
    controller.onCancel = { [weak self] in self?.closeEditor() }

    editor = (popover, controller)

    if let marker = mapView.view(for: annotation), marker.window != nil {
      popover.show(relativeTo: marker.bounds, of: marker, preferredEdge: .maxY)
    } else if window != nil {
      let center = NSRect(x: bounds.midX - 1, y: bounds.midY - 1, width: 2, height: 2)
      popover.show(relativeTo: center, of: self, preferredEdge: .maxY)
    }
  }

  func closeEditor() {
    editor?.popover.close()
    editor = nil
  }

  func popoverDidClose(_ notification: Notification) {
    if (notification.object as? NSPopover) === editor?.popover { editor = nil }
  }

  // MARK: Capture

  /// The markers on screen now, single pins and clusters. A screenshot draws each over the map's
  /// image, since MapKit's own drawing of the map does not include its annotation views.
  var visibleMarkers: [MapMarkerView] {
    var found: [MapMarkerView] = []

    func collect(_ view: NSView) {
      if let marker = view as? MapMarkerView, !marker.isHiddenOrHasHiddenAncestor,
        marker.alphaValue > 0, !(marker.layer?.isHidden ?? false)
      {
        found.append(marker)
      }

      view.subviews.forEach(collect)
    }

    collect(mapView)

    return found
  }

  /// The views that sit over the map and above its markers: the place search, and the box that
  /// explains a failed file.
  var viewsOverMap: [NSView] {
    [
      placeSearch, explanation.isHidden ? nil : explanation, readWait.isHidden ? nil : readWait,
      notice.isHidden ? nil : notice,
    ].compactMap { $0 }
  }

  // MARK: Pin list

  var showsPinList: Bool { pinList != nil }

  /// Shows or hides the pin list at the map's trailing edge.
  func setPinList(visible: Bool) {
    guard visible != showsPinList else { return }

    if visible {
      let list = PinListView()
      list.translatesAutoresizingMaskIntoConstraints = false
      list.apply(palette)
      list.onSelect = { [weak self] id in self?.reveal(pinID: id) }
      list.onEdit = { [weak self] id in
        guard let self, let pin = annotation(forPinID: id) else { return }

        reveal(pinID: id)
        showEditor(for: pin)
      }
      list.onRemove = { [weak self] id in
        guard let self, let pin = annotation(forPinID: id) else { return }

        onRemovePin?(pin.pin)
      }
      list.onAdd = { [weak self] in self?.onAddPinAtCenter?() }
      addSubview(list)

      mapTrailing?.isActive = false
      let trailing = mapView.trailingAnchor.constraint(equalTo: list.leadingAnchor)

      NSLayoutConstraint.activate([
        trailing,
        list.trailingAnchor.constraint(equalTo: trailingAnchor),
        list.topAnchor.constraint(equalTo: topAnchor),
        list.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])

      mapTrailing = trailing
      pinList = list
      list.show(pins: filePinsInOrder)
    } else {
      pinList?.removeFromSuperview()
      pinList = nil

      let trailing = mapView.trailingAnchor.constraint(equalTo: trailingAnchor)
      trailing.isActive = true
      mapTrailing = trailing
    }
  }

  private func annotation(forPinID id: String) -> MapPinAnnotation? {
    mapView.annotations.lazy.compactMap { $0 as? MapPinAnnotation }.first {
      $0.layer == .file && $0.pin.id == id
    }
  }

  /// Selects a pin and moves the map to it, as the user's own move.
  func reveal(pinID id: String) {
    guard let pin = annotation(forPinID: id) else { return }

    noteUserGesture()
    mapView.setCenter(pin.coordinate, animated: animatesCommands)
    mapView.selectAnnotation(pin, animated: animatesCommands)
  }

  // MARK: Place search

  /// Shows an empty place search over the top of the map and puts the keyboard in it. Each showing
  /// starts a new search, so the field never holds a stale query.
  func showPlaceSearch(makeSearcher: @MainActor () -> any PlaceSearching) {
    if placeSearch == nil {
      let search = PlaceSearchView(searcher: makeSearcher(), placeholder: "Go to place")
      search.translatesAutoresizingMaskIntoConstraints = false
      search.apply(palette)
      search.onPick = { [weak self] region, _ in self?.onPlacePicked?(region) }
      search.onEscapeEmpty = { [weak self] in self?.hidePlaceSearch() }
      search.onSubmitWithoutPlace = { [weak self] in self?.hidePlaceSearch() }
      addSubview(search)
      notice.topAnchor.constraint(greaterThanOrEqualTo: search.bottomAnchor, constant: 8).isActive =
        true

      let preferredWidth = search.widthAnchor.constraint(equalToConstant: 460)
      preferredWidth.priority = .defaultHigh

      NSLayoutConstraint.activate([
        search.topAnchor.constraint(equalTo: topAnchor, constant: 12),
        search.centerXAnchor.constraint(equalTo: centerXAnchor),
        search.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
        search.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
        preferredWidth,
      ])

      placeSearch = search
    }

    layoutSubtreeIfNeeded()
    placeSearch?.focusField()
  }

  /// Takes the place search away. The keyboard goes back to the map when the search had it.
  func hidePlaceSearch() {
    guard let search = placeSearch else { return }

    let hadKeyboard = search.hasKeyboard

    search.stop()
    search.removeFromSuperview()
    placeSearch = nil

    if hadKeyboard { window?.makeFirstResponder(mapView) }
  }

  // MARK: Style

  func show(style: MapStyle) {
    self.style = style

    switch style {
    case .standard: mapView.preferredConfiguration = MKStandardMapConfiguration()
    case .satellite: mapView.preferredConfiguration = MKImageryMapConfiguration()
    case .hybrid: mapView.preferredConfiguration = MKHybridMapConfiguration()
    }
  }

  // MARK: Loading

  func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: any Error) {
    var reason = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)

    while reason.hasSuffix(".") { reason.removeLast() }

    onTilesChanged?(
      "The map could not load: \(reason). The map needs a network connection to fetch its tiles.")
  }

  func mapViewDidFinishLoadingMap(_ mapView: MKMapView) {
    onTilesChanged?(nil)
  }

  // MARK: Pins

  /// Replaces every pin of `layer` with `pins`. The other layers keep theirs.
  ///
  /// A selected pin stays selected only when `moves` says where it is now. A file pin's ID is its
  /// place in the file, so the same ID can name another pin after a change. `moves` gives the ID
  /// the selected pin has in `pins`. Nil says the pins are not known to be the same ones, and
  /// nothing is selected. The pin list selects the same pin as the map, or none.
  ///
  /// `isEditable` says which of a file layer's pins the user may change. Every other layer's pins
  /// are read-only.
  func replacePins(
    layer: MapLayer, pins: [GeoPin], defaultAccent: ThemeToken, moves: PinMoves? = PinMoves.none,
    isEditable: (GeoPin) -> Bool = { _ in true }
  ) {
    let selected = (mapView.selectedAnnotations.first as? MapPinAnnotation).flatMap {
      $0.layer == layer ? moves?.newID(for: $0.pin.id) : nil
    }

    removePins(layer: layer)

    let annotations = pins.map {
      MapPinAnnotation(
        pin: $0, layer: layer, layerAccent: defaultAccent,
        isEditable: layer == .file && isEditable($0))
    }

    mapView.addAnnotations(annotations)

    restoredSelection = nil

    // The list is filled before the pin is selected, so the row for it is there to select.
    if layer == .file {
      filePinsInOrder = pins
      pinList?.show(pins: pins)
    }

    let again = selected.flatMap { id in annotations.first { $0.pin.id == id } }

    if let again {
      markSelectionRestored(again)
      mapView.selectAnnotation(again, animated: false)
    }

    if layer == .file {
      pinList?.select(id: again.flatMap { $0.isEditable ? $0.pin.id : nil })
    }
  }

  func removePins(layer: MapLayer) {
    if layer == .file {
      filePinsInOrder = []
      pinList?.show(pins: [])
    }

    let old = mapView.annotations.filter { ($0 as? MapPinAnnotation)?.layer == layer }

    mapView.removeAnnotations(old)
  }

  /// The pins of `layer` on the map now.
  func pins(layer: MapLayer) -> [GeoPin] {
    mapView.annotations.compactMap { $0 as? MapPinAnnotation }.filter { $0.layer == layer }
      .map(\.pin)
  }

  func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
    let reuse: String

    if annotation is MKClusterAnnotation {
      reuse = MapMarkerView.clusterReuse
    } else if annotation is MapPinAnnotation {
      reuse = MapMarkerView.pinReuse
    } else {
      return nil
    }

    let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuse, for: annotation)

    if let marker = view as? MapMarkerView {
      marker.palette = palette
      marker.onEdit = { [weak self] annotation in self?.showEditor(for: annotation) }
      markers.add(marker)
    }

    return view
  }

  // MARK: Notices

  /// Shows `lines` under the map, or hides the box when there are none. The box stands in for
  /// content the map lacks, so it holds only the wait while a file opens and a failure that leaves
  /// the map empty.
  func show(explanation lines: [String]) {
    explanationLabel.stringValue = lines.joined(separator: "\n")
    explanation.isHidden = lines.isEmpty
    readWaitAboveExplanation?.isActive = !lines.isEmpty
  }

  /// Offers Try Again in the explanation's box, or takes the offer away.
  func offerTryAgain(_ offers: Bool) {
    tryAgainButton.isHidden = !offers
  }

  /// Offers Reload in the explanation's box, for a file that is no longer watched.
  func offerReload(_ offers: Bool) {
    reloadButton.isHidden = !offers
  }

  /// Shows `text` in the bar above the map, or takes the bar away.
  func show(notice text: String?, refusal: Int) {
    notice.label.stringValue = text ?? ""
    notice.isHidden = text == nil
    self.refusal = refusal
    sayNotice()
  }

  /// Says the bar's words once for each refusal, and only where somebody can see them.
  private func sayNotice() {
    guard !notice.isHidden, refusal != saidRefusal, window != nil, !isHiddenOrHasHiddenAncestor
    else { return }

    saidRefusal = refusal

    let text = notice.label.stringValue

    if let announce {
      announce(text)
    } else {
      NSAccessibility.post(
        element: notice.label, notification: .announcementRequested,
        userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    sayNotice()
  }

  /// The lines under the map now.
  var explanationLines: [String] {
    explanation.isHidden ? [] : explanationLabel.stringValue.components(separatedBy: "\n")
  }

  // MARK: Drop

  private func droppedFiles(_ sender: any NSDraggingInfo) -> [URL] {
    let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    return sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options)
      as? [URL] ?? []
  }

  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    droppedFiles(sender).isEmpty ? [] : .copy
  }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    onDrop?(droppedFiles(sender)) ?? false
  }

  // MARK: Palette

  /// Sets the light or dark look from the palette's flavor. A standard or hybrid map follows it.
  /// A satellite map has no dark variant and does not change.
  func apply(_ palette: ThemePalette) {
    appearance = NSAppearance(named: palette.flavor.isDark ? .darkAqua : .aqua)

    self.palette = palette

    explanation.fillColor = palette[.mantle].nsColor
    explanationLabel.textColor = palette[.text].nsColor
    readWait.apply(palette)
    notice.apply(palette)

    for marker in markers.allObjects { marker.palette = palette }

    placeSearch?.apply(palette)
    pinList?.apply(palette)
  }
}

/// A menu item that runs a closure, for menus built on the fly.
@MainActor
final class ClosureMenuItem: NSMenuItem {
  private let handler: @MainActor () -> Void

  init(_ title: String, handler: @escaping @MainActor () -> Void) {
    self.handler = handler
    super.init(title: title, action: #selector(run), keyEquivalent: "")
    target = self
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

  @objc private func run() {
    handler()
  }

  /// Runs the item as a click would. A test calls it.
  func perform() {
    handler()
  }
}

/// Tells a click from a drag. A press and release that stay within a few points of each other, with
/// no drag past that between them, are a click.
struct MapClickTracker {
  static let slop = 4.0

  private var start: NSPoint?
  private var moved = false

  mutating func began(at point: NSPoint, eligible: Bool) {
    start = eligible ? point : nil
    moved = false
  }

  mutating func dragged(to point: NSPoint) {
    guard let start, Self.distance(start, point) > Self.slop else { return }

    moved = true
  }

  /// Ends the press. Returns true when it was a click.
  mutating func ended(at point: NSPoint) -> Bool {
    defer {
      start = nil
      moved = false
    }

    guard let start, !moved else { return false }

    return Self.distance(start, point) <= Self.slop
  }

  private static func distance(_ a: NSPoint, _ b: NSPoint) -> Double {
    hypot(a.x - b.x, a.y - b.y)
  }
}
