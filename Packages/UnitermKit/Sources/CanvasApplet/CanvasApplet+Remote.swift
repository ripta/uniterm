import AppletKit
import CanvasModel

extension CanvasApplet {
  /// Runs one drawing command. Every command but `commit`, `status`, and `next-clicks` stages: it
  /// changes the scene the caller's next commit produces and nothing the pane shows. A command that
  /// throws stages nothing.
  ///
  /// A command must come under a grant, since the scene's owner is a grant. A program's command
  /// after the user cleared the canvas under it, or revoked it, fails once, whatever the command, so
  /// the program learns its staged changes are gone. A `next-clicks` hears it too, before it reads.
  public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard let caller = command.caller else {
      throw AppletCommandError(
        .refused, "the canvas takes drawing commands only from a program that holds a grant")
    }

    do throws(CanvasError) {
      if command.name == "next-clicks" {
        try board.admit(caller)
      } else {
        return .immediate(try run(command.name, command.arguments, for: caller))
      }
    } catch {
      throw AppletCommandError(error.kind == .refused ? .refused : .badArgument, error.message)
    }

    return try nextClicks(command.arguments, for: caller)
  }

  /// A read that waits for the owner's next clicks. It changes nothing, so it may hold its reply.
  private func nextClicks(_ arguments: [String: JSONValue], for caller: AppletCaller)
    throws(AppletCommandError) -> AppletCommandReply
  {
    let cursor = CanvasDecoding.number(arguments["cursor"]).map { UInt64($0) } ?? 0
    let timeout =
      CanvasDecoding.number(arguments["timeout-ms"]).map { Int($0) }
      ?? CanvasClickHub.defaultWaitMilliseconds

    return try clicks.read(caller, cursor: cursor, timeout: timeout)
  }

  private func run(_ name: String, _ arguments: [String: JSONValue], for caller: AppletCaller)
    throws(CanvasError) -> JSONValue
  {
    switch name {
    case "add":
      let layer = try CanvasDecoding.name(arguments["layer"], what: "the layer")
      let shapes = try CanvasDecoding.shapes(arguments["shapes"])

      try stage(caller, bytes: Self.bytes(of: shapes) + layer.utf8.count) { scene in
        for shape in shapes { try scene.add(shape, toLayer: layer) }
      }

    case "update":
      let shapes = try CanvasDecoding.shapes(arguments["shapes"])

      try stage(caller, bytes: Self.bytes(of: shapes)) { scene in
        for shape in shapes { try scene.update(shape) }
      }

    case "remove":
      let ids = try CanvasDecoding.names(arguments["ids"], what: "an id to remove")

      try stage(caller, bytes: ids.reduce(0) { $0 + $1.utf8.count + 4 }) { scene in
        try scene.remove(ids)
      }

    case "replace-layer":
      let layer = try CanvasDecoding.name(arguments["layer"], what: "the layer")
      let shapes = try CanvasDecoding.shapes(arguments["shapes"])

      try stage(caller, bytes: Self.bytes(of: shapes) + layer.utf8.count) { scene in
        try scene.replaceLayer(layer, with: shapes)
      }

    case "set-extent":
      let size = CanvasSize(
        width: CanvasDecoding.number(arguments["width"]) ?? 1,
        height: CanvasDecoding.number(arguments["height"]) ?? 1)

      try stage(caller, bytes: Self.fixedBytes) { scene in scene.setExtent(size) }

    case "set-background":
      guard let color = try CanvasDecoding.color(arguments["color"]) else {
        throw CanvasError("the background names no color")
      }

      try stage(caller, bytes: Self.fixedBytes) { scene in scene.setBackground(color) }

    case "set-layer-order":
      let layers = try CanvasDecoding.names(arguments["layers"], what: "a layer")

      try stage(caller, bytes: layers.reduce(0) { $0 + $1.utf8.count + 4 }) { scene in
        try scene.setLayerOrder(layers)
      }

    case "clear":
      try board.stage(caller, bytes: 0, resetsStaging: true) { scene in scene = CanvasScene() }

    case "commit":
      let revision = try board.commit(caller)

      clicks.owned(by: caller)
      undoManager.removeAllActions()
      refresh()

      return .object([
        "revision": .number(Double(revision)),
        "shapes": .number(Double(board.scene.shapeCount)),
      ])

    case "status":
      try board.admit(caller)

      return status(for: caller)

    default:
      throw CanvasError("the canvas has no command \"\(name)\"")
    }

    return .object(["staged-bytes": .number(Double(board.stagedBytes(of: caller)))])
  }

  private func stage(
    _ caller: AppletCaller, bytes: Int, _ change: (inout CanvasScene) throws -> Void
  ) throws(CanvasError) {
    try board.stage(caller, bytes: bytes, change)
  }

  /// What a read reports. It names no other program: only whether the caller owns the scene, and
  /// whether the scene is from an earlier run.
  private func status(for caller: AppletCaller) -> JSONValue {
    let staged = board.stagedScene(of: caller)

    return .object([
      "revision": .number(Double(board.revision)),
      "shapes": .number(Double(board.scene.shapeCount)),
      "layers": .array(board.scene.layerOrder.map(JSONValue.string)),
      "extent": .object([
        "width": .number(board.scene.extent.width), "height": .number(board.scene.extent.height),
      ]),
      "owned": .bool(board.clickRecipient == caller),
      "earlier-run": .bool(board.showsEarlierRun),
      "staged": .bool(board.hasStaged(caller)),
      "staged-shapes": .number(Double(staged.shapeCount)),
      "staged-bytes": .number(Double(board.stagedBytes(of: caller))),
    ])
  }

  /// What a change that names no shape adds to a staging: its extent, background, or order.
  private static let fixedBytes = 32

  private static func bytes(of shapes: [CanvasShape]) -> Int {
    shapes.reduce(0) { $0 + CanvasScene.encodedSize(of: $1) }
  }
}
