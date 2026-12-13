import AppKit
import AppletKit
import CanvasModel
import Theme

/// Where a click on the canvas would go: the program that owns the scene, the point in the scene's
/// own coordinates, the revision it hit, and the topmost clickable shape there.
public struct CanvasClickTarget: Equatable, Sendable {
  public let recipient: AppletCaller
  public let point: CGPoint
  public let revision: Int
  public let shapeID: String?
}

/// A pane that programs draw on. A program builds a scene of shapes in named layers through drawing
/// commands, stages changes over several commands, and commits them as one revision. The user views
/// the scene, pans and zooms it, and may clear it. The user does not draw.
///
/// A run is a grant, and the scene belongs to the grant whose commit made it. See `CanvasBoard` for
/// the rules on owners, staging, and the user's clear.
///
/// The description holds no scene, so a layout save never encodes one. A restored or reopened
/// canvas starts empty, and restoring runs no program.
@MainActor
public final class CanvasApplet: Applet, AppletCommandHandling {
  public let typeID = CanvasSchema.typeID
  public let isRunningSomething = false
  public weak var host: (any AppletHost)?
  public let events = AppletEventOutlet()

  let canvas = CanvasView()

  public var view: NSView { canvas }

  public internal(set) var board = CanvasBoard<AppletCaller>()

  /// The pane's undo stack, for the user's Clear Canvas. Cmd-Z reaches it while the canvas has the
  /// keyboard. A program's commit empties it, since undo past a later commit would wipe a live
  /// program's newer drawing.
  let undoManager: UndoManager = {
    let manager = UndoManager()
    manager.levelsOfUndo = 20
    manager.groupsByEvent = false
    return manager
  }()

  /// The clicks the scene's owner has not read, and its calls waiting for them.
  let clicks: CanvasClickHub

  private let tabID = AppletTabID.make()
  private var authority = PaneAuthority.none

  /// `waitScheduler` times out a `next-clicks` call. A test passes one it fires by hand.
  public init(waitScheduler: @escaping CanvasWaitScheduler = CanvasWaits.realScheduler) {
    clicks = CanvasClickHub(scheduler: waitScheduler)
    canvas.ownUndoManager = undoManager
    canvas.onClick = { [weak self] point in self?.deliverClick(atViewPoint: point) }
    refresh()
  }

  public var title: String { "Canvas" }

  public var segments: [AppletSegment] {
    guard board.showsEarlierRun else { return [] }

    return [AppletSegment(symbolName: "clock.arrow.circlepath", text: "Earlier run")]
  }

  public var publishedTabs: AppletTabList {
    AppletTabList(first: authority.applyingOneTabMarker(to: AppletTab(id: tabID, title: title)))
  }

  public func start(origin: StartOrigin) {}

  /// Drops what every program staged, every click queue and waiting call, the undo history, and the
  /// event stream.
  public func close() {
    board.discardAllStaging()
    clicks.closeAll()
    undoManager.removeAllActions()
    events.close()
  }

  public func focus() {
    canvas.window?.makeFirstResponder(canvas)
  }

  public func describe() -> AppletDescription {
    CanvasDescription.description()
  }

  public func apply(_ palette: ThemePalette) {
    canvas.apply(palette)
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority
    host?.appletTabsDidChange(self, change: .all)
  }

  public func grantDidEnd(_ caller: AppletCaller) {
    board.grantEnded(caller)
    clicks.end(caller, AppletCommandError(.notFound, "the program's run ended"))
    refresh()
  }

  /// The revoked driver goes on with this pane still its own. Its staged changes go, and its scene
  /// stays live and takes clicks, which go on queuing for it.
  ///
  /// A `next-clicks` call it has waiting fails with the revoke's error, since a revoke fails every
  /// pending reply. That failure is how the program hears of the revoke, so its next command runs.
  public func driverWasRevoked(_ caller: AppletCaller) {
    board.revoked(caller)

    guard clicks.isWaiting(caller) else { return }

    do throws(CanvasError) {
      try board.admit(caller)
    } catch {
      clicks.fail(waitersOf: caller, AppletCommandError(.refused, error.message))
    }
  }

  /// The canvas keeps nothing for a program's reads, so a read grant's end leaves the run's scene
  /// and staging as they are.
  public func driverReadsDidEnd(_ caller: AppletCaller) {}

  public var commandSchema: AppletCommandSchema { CanvasSchema.schema }

  // MARK: The user's commands

  /// True when Clear Canvas has something to clear.
  public var canClear: Bool { board.canClear }

  /// The user's Clear Canvas: what a program's clear and commit do, as one revision. Undo brings
  /// the scene back until a program's next commit.
  public func clearCanvas() {
    guard board.canClear else { return }

    let before = board.clearByUser()

    registerUndo { applet in applet.undoClear(before) }
    refresh()
  }

  private func undoClear(_ snapshot: CanvasBoard<AppletCaller>.Snapshot) {
    _ = board.restore(snapshot)

    registerUndo { applet in applet.clearCanvas() }
    refresh()
  }

  /// Registers one undo step. The stack does not group by event, so a step outside an undo or a
  /// redo opens its own group.
  private func registerUndo(_ action: @escaping @MainActor (CanvasApplet) -> Void) {
    let opensGroup = !undoManager.isUndoing && !undoManager.isRedoing

    if opensGroup { undoManager.beginUndoGrouping() }

    undoManager.registerUndo(withTarget: self) { applet in action(applet) }

    undoManager.setActionName("Clear Canvas")

    if opensGroup { undoManager.endUndoGrouping() }
  }

  public func zoomIn() { canvas.zoom(by: 2) }

  public func zoomOut() { canvas.zoom(by: 0.5) }

  public func fitToPane() { canvas.fitToPane() }

  // MARK: Clicks

  /// Where a click at a point of the view would go, or nil when no live program owns the scene. A
  /// scene from an earlier run takes no click. The click is in the scene's own coordinates and
  /// names the topmost clickable shape it hits.
  public func clickTarget(atViewPoint point: CGPoint) -> CanvasClickTarget? {
    guard let recipient = board.clickRecipient else { return nil }

    let transform = canvas.sceneTransform
    let scenePoint = point.applying(transform.inverted())
    let tolerance = 4 / max(Double(transform.a), 0.0001)
    let shape = board.scene.clickableShape(
      at: scenePoint, tolerance: tolerance, measure: CanvasFonts())

    return CanvasClickTarget(
      recipient: recipient, point: scenePoint, revision: board.revision, shapeID: shape?.id)
  }

  /// Sends a click at a point of the view to the program that owns the scene: into its queue, and
  /// as a `click` event when the attached driver is that program. A scene from an earlier run, or
  /// one no program drew, takes no click. A point far outside the extent is clamped to the
  /// coordinates a scene may hold.
  func deliverClick(atViewPoint point: CGPoint) {
    guard let target = clickTarget(atViewPoint: point) else { return }

    let limit = CanvasSchema.maxCoordinate
    let click = CanvasClick(
      x: min(max(Double(target.point.x), -limit), limit),
      y: min(max(Double(target.point.y), -limit), limit), revision: target.revision,
      shape: target.shapeID)

    clicks.record(click, for: target.recipient)

    if events.sinkGrant == target.recipient { events.emit("click", CanvasClickHub.value(click)) }
  }

  /// Hands the board's committed state to the view, and tells the host when the segments changed.
  func refresh() {
    let earlier = canvas.isFromEarlierRun

    canvas.scene = board.scene
    canvas.revision = board.revision
    canvas.isFromEarlierRun = board.showsEarlierRun

    if earlier != board.showsEarlierRun { host?.appletDidChange(self) }
  }
}
