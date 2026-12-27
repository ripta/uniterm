import AppKit
import AppletKit
import AtomicFile
import CanvasModel
import StatusKit
import UniformTypeIdentifiers

/// The scene as an SVG file, for the user and for programs. Both write the same file from the
/// committed scene, in the flavor the pane draws with, off the main thread.
///
/// The user's export streams the file to disk with no bound, as "the whole scene" asks. A program's
/// export is kept in memory under a handle, so it takes the bound of one kept result.
extension CanvasApplet {
  // MARK: The user's export

  /// True when no export runs. An empty scene exports its background alone, as a program's export
  /// of one does.
  public var canExport: Bool {
    !isClosed && exporting.inFlight == nil
  }

  /// The user's Export as SVG. It takes the scene the pane shows now, asks where the file goes,
  /// then streams the file there off the main thread. A pane that closed while the panel was up
  /// writes nothing. A close during the stream stops it, and leaves the target as it was.
  public func exportSVG() async {
    guard canExport else { return }

    let task = Task { await performExport() }

    exporting.inFlight = task

    await task.value

    exporting.inFlight = nil
  }

  /// The panel's request.
  static func exportRequest(folder: URL) -> SavePanelRequest {
    SavePanelRequest(
      suggestedName: "Canvas.svg", folder: folder.path,
      message: "Export the whole scene of this canvas as an SVG file", contentTypes: [.svg])
  }

  private func performExport() async {
    let scene = board.scene
    let appearance = canvas.appearanceFlavor

    guard
      let choice = await exporting.choose(
        Self.exportRequest(folder: exporting.folder), canvas.window),
      !isClosed
    else { return }

    let name = "\u{201C}\(choice.url.lastPathComponent)\u{201D}"
    let expected = await FileReplacement.seen(at: choice.url)

    guard !isClosed else { return }

    let written = await CanvasSVGBuilds.writeFile(
      scene, appearance: appearance, to: choice.url, over: expected, measure: exporting.measure,
      onBuild: onBuild)

    switch written {
    case .success:
      tellExport(.info, "Exported the canvas as \(name).")

    case .failure(.cancelled):
      return

    case .failure(.targetChanged(let found)):
      tellExport(.error, "\(name) was not exported. \(found) Export again.")

    case .failure(let error):
      tellExport(
        .error,
        "\(name) could not be exported: \(Self.reason(error)) Any earlier file of that name is "
          + "unchanged.")
    }
  }

  /// Why a write failed, as a sentence.
  private static func reason(_ error: CanvasSVGError) -> String {
    switch error {
    case .writeFailed(let text), .targetChanged(let text): return text
    case .tooLarge, .cancelled: return error.message + "."
    }
  }

  /// Delivers an export's outcome, even after the pane closed during the write.
  private func tellExport(_ level: StatusLevel, _ text: String) {
    AppletAlerts().deliver(level, text, from: self, to: host)
  }

  /// What builds a program's export: a test's build, or the pane's fonts off the main thread.
  var svgBuild: CanvasSVGBuild { buildSVG ?? CanvasSVGBuilds.live(onBuild: onBuild) }

  // MARK: A program's export

  /// Snapshots the committed scene and answers at once with a handle. Only the program whose commit
  /// made the scene may export it, while it runs. Any other gets `not-owned`.
  func exportForProgram(_ command: ValidatedAppletCommand, caller: AppletCaller)
    throws(AppletCommandError) -> AppletCommandReply
  {
    guard board.clickRecipient == caller else {
      throw AppletCommandError(.notOwned, Self.exportNotOwnedMessage)
    }

    let handle = try exports.begin(
      owner: caller, tab: tabID, kind: command.callerKind, scene: board.scene,
      appearance: canvas.appearanceFlavor, build: svgBuild)

    return .immediate(.object(["handle": .string(handle)]))
  }

  /// Tells the owner's attached driver that an export finished: its handle, its size, and whether it
  /// failed. A driver attached under another grant hears nothing.
  func exportFinished(owner: AppletCaller, handle: String, size: Int?) {
    guard events.sinkGrant == owner else { return }

    events.emit(
      "export-finished",
      .object([
        "handle": .string(handle), "size": .number(Double(size ?? 0)), "error": .bool(size == nil),
      ]))
  }

  func readExport(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let offset = CanvasDecoding.number(command.arguments["offset"]).map { Int($0) } ?? 0

    return try exports.read(
      try Self.handle(of: command), by: command.caller, kind: command.callerKind, offset: offset)
  }

  func discardExport(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    try exports.discard(try Self.handle(of: command), by: command.caller)

    return .immediate(.object([:]))
  }

  private static func handle(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> String
  {
    guard let handle = CanvasDecoding.string(command.arguments["handle"]) else {
      throw AppletCommandError(.badArgument, "the handle is missing")
    }

    return handle
  }

  nonisolated static let exportNotOwnedMessage =
    "the canvas exports only for the program whose commit made the scene it shows, while that "
    + "program runs. Commit a drawing first"
}
