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
/// The committed scene is kept in a file beside the layout, which the description names, so a
/// layout save never encodes the scene. See `CanvasSidecars`. A relaunch brings the scene back from
/// that file, and an undo from the description's undo part, marked as from an earlier run either
/// way. Restoring runs no program.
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

  /// The SVG exports programs read under handles.
  let exports: CanvasExports

  /// The user's Export as SVG: the export in flight, and the hooks a test replaces.
  var exporting: CanvasExporting

  /// Builds a program's export. Nil builds with the pane's fonts, off the main thread. A test sets
  /// it to hold a build open.
  var buildSVG: CanvasSVGBuild?

  /// Called where an export's file is built or streamed, so a test can see which thread that runs
  /// on.
  var onBuild: (@Sendable () -> Void)?

  /// True once the pane has closed.
  private(set) var isClosed = false

  let tabID = AppletTabID.make()
  private var authority = PaneAuthority.none

  /// Where the committed scene is kept.
  let sidecars: CanvasSidecars

  /// The scene file the description names, or nil until the scene first changes in an instance
  /// that writes.
  private(set) var sidecarID: UUID?

  /// The writer of the scene file, once the canvas has one.
  private var writer: CanvasSidecarWriter?

  /// How many names the canvas has made for its file.
  private var freshNamesMade = 0

  /// True once every name the canvas may make was taken. It writes no more.
  private var gaveUpWriting = false

  /// What the restore found, for the notice `start` gives and for whether the scene is written
  /// again. It is the fresh canvas's for a canvas that was not restored.
  private let restore: CanvasRestore

  /// `waitScheduler` times out a `next-clicks` call. A test passes one it fires by hand.
  /// `savePicker` asks where Export as SVG writes. A UI test passes one it answers through files.
  /// `sidecars` keeps the committed scene beside the layout. A canvas without one keeps its scene
  /// in memory alone.
  public convenience init(
    waitScheduler: @escaping CanvasWaitScheduler = CanvasWaits.realScheduler,
    savePicker: @escaping SavePicker = { request, window in
      await SystemSavePanel.pick(request, over: window)
    },
    sidecars: CanvasSidecars = .disabled
  ) {
    self.init(
      waitScheduler: waitScheduler, savePicker: savePicker, resultLimits: .live,
      sidecars: sidecars)
  }

  /// `resultLimits` bounds what programs' exports keep. A test passes small ones. `restore` is
  /// what the restore step found.
  init(
    waitScheduler: @escaping CanvasWaitScheduler, savePicker: @escaping SavePicker,
    resultLimits: ResultLimits, sidecars: CanvasSidecars = .disabled,
    restore: CanvasRestore = .fresh
  ) {
    clicks = CanvasClickHub(scheduler: waitScheduler)
    exports = CanvasExports(limits: resultLimits)
    exporting = CanvasExporting(choose: savePicker)
    self.sidecars = sidecars
    self.restore = restore
    sidecarID = restore.sidecar

    switch restore.content {
    case .empty, .missing:
      break

    case .fromMemory(let scene), .fromFile(let scene):
      board = CanvasBoard(restoring: scene)

    case .unreadable(let reason):
      board = CanvasBoard(lockedBecause: reason)
    }

    canvas.ownUndoManager = undoManager
    canvas.onClick = { [weak self] point in self?.deliverClick(atViewPoint: point) }
    exports.onFinish = { [weak self] owner, handle, size in
      self?.exportFinished(owner: owner, handle: handle, size: size)
    }
    refresh()
  }

  public var title: String { "Canvas" }

  public var segments: [AppletSegment] {
    var segments: [AppletSegment] = []

    if board.lockReason != nil {
      segments.append(
        AppletSegment(symbolName: "exclamationmark.triangle", text: "Scene not loaded"))
    }

    if board.showsEarlierRun {
      segments.append(AppletSegment(symbolName: "clock.arrow.circlepath", text: "Earlier run"))
    }

    return segments
  }

  public var publishedTabs: AppletTabList {
    AppletTabList(first: authority.applyingOneTabMarker(to: AppletTab(id: tabID, title: title)))
  }

  /// Says when the restore found the scene file gone, or found one this build cannot read. A scene
  /// that undo brought back from memory is written again, since the file may have been tidied
  /// away while the pane was closed.
  public func start(origin: StartOrigin) {
    let loadOrigin = origin.loadOrigin

    switch restore.content {
    case .missing:
      AppletAlerts().deliver(
        AppletNotice(
          .warning,
          "A canvas's saved scene was not found, so the canvas starts empty. A program can draw "
            + "on it again."),
        origin: loadOrigin, from: self, to: host)

    case .unreadable(let reason):
      AppletAlerts().deliver(
        AppletNotice(
          .warning,
          "A canvas's saved scene could not be read: \(reason). It is kept unchanged, and the "
            + "canvas takes no drawing until a build that reads it runs."),
        origin: loadOrigin, from: self, to: host)

    case .fromMemory:
      if sidecarID != nil { sceneDidChange() }

    case .empty, .fromFile:
      break
    }
  }

  /// Drops what every program staged, every click queue and waiting call, every export and the
  /// user's export in flight, the undo history, and the event stream. The scene's pending write
  /// starts now, and finishes after the close.
  public func close() {
    isClosed = true
    board.discardAllStaging()
    clicks.closeAll()
    exports.closeAll()
    exporting.inFlight?.cancel()
    undoManager.removeAllActions()
    events.close()
    releaseWriter()
  }

  /// Starts the scene's pending write, so quit finds it on its way to the disk.
  public func willQuit() {
    writer?.flush()
  }

  public func focus() {
    canvas.window?.makeFirstResponder(canvas)
  }

  /// The description, with the committed scene in its undo part. A locked pane carries none, so a
  /// reopen reads its file again and stays locked.
  public func describe() -> AppletDescription {
    CanvasDescription.description(
      sidecar: sidecarID,
      undo: board.lockReason == nil ? CanvasUndoState(scene: board.scene) : nil)
  }

  /// The description a layout file holds. It never carries the scene.
  public func savedDescription() -> AppletDescription {
    CanvasDescription.description(sidecar: sidecarID)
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
    let ended = AppletCommandError(.notFound, "the program's run ended")

    board.grantEnded(caller)
    clicks.end(caller, ended)
    exports.end(caller, ended)
    refresh()
  }

  /// The revoked driver goes on with this pane still its own. Its staged changes go, and its scene
  /// stays live and takes clicks, which go on queuing for it. Its export handles go, since a
  /// revoke frees handles.
  ///
  /// A `next-clicks` call or a `read-result` it has waiting fails with the revoke's error, since a
  /// revoke fails every pending reply. That failure is how the program hears of the revoke, so its
  /// next command runs.
  public func driverWasRevoked(_ caller: AppletCaller) {
    board.revoked(caller)

    var revoked = AppletCommandError(.refused, "the user revoked this program's control")

    if clicks.isWaiting(caller) || exports.isWaiting(caller) {
      do throws(CanvasError) {
        try board.admit(caller)
      } catch {
        revoked = AppletCommandError(.refused, error.message)
      }

      clicks.fail(waitersOf: caller, revoked)
    }

    exports.end(caller, revoked)
  }

  public func shareResults(_ budget: ResultBudget) {
    exports.results.share(budget)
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
    sceneDidChange()
  }

  private func undoClear(_ snapshot: CanvasBoard<AppletCaller>.Snapshot) {
    _ = board.restore(snapshot)

    registerUndo { applet in applet.clearCanvas() }
    refresh()
    sceneDidChange()
  }

  // MARK: The scene file

  /// The committed scene changed: a program committed, or the user cleared it or undid a clear.
  /// The scene file is written once the changes stop for a moment. A cleared scene is written as an
  /// empty scene, never by removing the file.
  ///
  /// The first change in an instance that writes makes the file's name, and tells the host at once,
  /// so the layout names the file within the layout saver's own timing. A locked pane, a closed one,
  /// and a canvas in an instance that does not write never write.
  func sceneDidChange() {
    guard board.lockReason == nil, !isClosed, !gaveUpWriting, sidecars.canWrite else { return }

    if writer == nil {
      let fresh = sidecarID == nil

      if fresh { freshNamesMade += 1 }

      let id = sidecarID ?? sidecars.makeID()
      let taken = sidecars.writers.writer(for: id, fresh: fresh, sidecars: sidecars)

      taken.isHeld = true
      taken.onFailure = { [weak self] error in self?.sidecarWriteFailed(error) }
      writer = taken

      if fresh {
        sidecarID = id
        host?.appletDidChange(self)
      }
    }

    writer?.changed(board.scene)
  }

  /// Hands the writer back, with its pending write started.
  private func releaseWriter() {
    writer?.flush()
    dropWriter()
  }

  private func dropWriter() {
    writer?.isHeld = false
    writer?.onFailure = nil
    writer = nil
  }

  /// The most names a canvas makes for its file: the first, and three more when each is taken.
  static let maxFreshNames = 4

  /// A write of the scene file failed.
  ///
  /// A name the canvas made that turned out to be taken is dropped, so the description never names
  /// a file the canvas did not write, and the canvas makes another name and writes again. The scene
  /// is in memory, so nothing is lost and the pane keeps taking drawing. When every name it may make
  /// is taken, it names no file, writes no more, and says so.
  ///
  /// Any other failure is reported, once until a write succeeds, and the next change or the quit
  /// tries again.
  private func sidecarWriteFailed(_ error: any Error) {
    guard case .nameTaken = error as? CanvasSidecarError else {
      AppletAlerts().deliver(
        .warning, "A canvas's scene could not be saved: \(error)", from: self, to: host)
      return
    }

    dropWriter()
    sidecarID = nil
    host?.appletDidChange(self)

    guard freshNamesMade < Self.maxFreshNames else {
      gaveUpWriting = true

      AppletAlerts().deliver(
        .warning,
        "A canvas's scene could not be saved: each of the \(Self.maxFreshNames) names it made "
          + "for its file was already taken. The scene stays in this pane, but a relaunch will "
          + "not bring it back.", from: self, to: host)
      return
    }

    sceneDidChange()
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
