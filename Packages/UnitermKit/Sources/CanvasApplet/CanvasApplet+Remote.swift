import AppletKit
import CanvasModel
import CoreGraphics

extension CanvasApplet {
  /// Runs one drawing command. Every command but `commit`, the reads, and the export commands
  /// stages: it changes the scene the caller's next commit produces and nothing the pane shows. The
  /// reads are `status`, `measure-text`, `bounds`, `next-clicks`, and `read-result`, and they change
  /// nothing. `export-svg` takes a handle and `discard-result` frees one. A command that throws
  /// stages nothing.
  ///
  /// A command must come under a grant, since the scene's owner is a grant. A program's command
  /// after the user cleared the canvas under it, or revoked it, fails once, whatever the command, so
  /// the program learns its staged changes are gone. A `next-clicks` and the export commands hear
  /// it too, before they act.
  public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard let caller = command.caller else {
      throw AppletCommandError(
        .refused, "the canvas takes drawing commands only from a program that holds a grant")
    }

    do throws(CanvasError) {
      if Self.handOff.contains(command.name) {
        try board.admit(caller)
      } else {
        return .immediate(try run(command.name, command.arguments, for: caller))
      }
    } catch {
      throw AppletCommandError(error.kind == .refused ? .refused : .badArgument, error.message)
    }

    switch command.name {
    case "export-svg": return try exportForProgram(command, caller: caller)
    case "read-result": return try readExport(command)
    case "discard-result": return try discardExport(command)
    default: return try nextClicks(command.arguments, for: caller)
    }
  }

  /// The commands that answer with something other than an immediate value, or that act on a
  /// handle. Each hears a user's clear or a revoke before it runs.
  private static let handOff: Set<String> = [
    "next-clicks", "export-svg", "read-result", "discard-result",
  ]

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
      let shapes = try decodeShapes(arguments["shapes"])

      try stage(caller, bytes: Self.bytes(of: shapes) + layer.utf8.count) { scene in
        for shape in shapes { try scene.add(shape, toLayer: layer) }
      }

    case "update":
      let shapes = try decodeShapes(arguments["shapes"])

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
      let shapes = try decodeShapes(arguments["shapes"])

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
      sceneDidChange()

      return .object([
        "revision": .number(Double(revision)),
        "shapes": .number(Double(board.scene.shapeCount)),
      ])

    case "status":
      try board.admit(caller)

      return status(for: caller)

    case "measure-text":
      try board.admit(caller)

      return measureText(arguments["strings"])

    case "bounds":
      try board.admit(caller)

      let ids = try CanvasDecoding.names(arguments["ids"], what: "an id")

      return try bounds(of: ids, in: board.stagedScene(of: caller))

    default:
      throw CanvasError("the canvas has no command \"\(name)\"")
    }

    return .object(["staged-bytes": .number(Double(board.stagedBytes(of: caller)))])
  }

  /// Decodes shapes with the fonts the pane draws with, so a fitted shape holds the label it draws.
  private func decodeShapes(_ value: JSONValue?) throws(CanvasError) -> [CanvasShape] {
    try CanvasDecoding.shapes(value, measure: CanvasFonts())
  }

  /// Each string's size as the pane draws it, in the order asked, with the lines it breaks into.
  /// Each line is a slice of the string, trimmed as the layout trims it, so a program can draw the
  /// lines it was measured at.
  private func measureText(_ value: JSONValue?) -> JSONValue {
    guard case .array(let elements)? = value else { return .object(["sizes": .array([])]) }

    let measure = CanvasFonts()

    let sizes = elements.map { element -> JSONValue in
      guard case .object(let fields) = element else { return .null }

      let block = measure.layout(
        of: CanvasDecoding.string(fields["text"]) ?? "",
        font: CanvasDecoding.font(fields["font"]),
        wrapWidth: CanvasDecoding.number(fields["wrap-width"]))

      return .object([
        "width": .number(block.width), "height": .number(block.height),
        "baseline": .number(block.baseline(ofLine: 0)),
        "lines": .number(Double(block.lines.count)),
        "line-texts": .array(block.lines.map { .string($0.text) }),
      ])
    }

    return .object(["sizes": .array(sizes)])
  }

  /// Each shape's box in `scene`, and its label's box when the label sits along it. An id the scene
  /// lacks, a connector whose route cannot be drawn, and a shape with no box to report are refused
  /// by name, so a reply never carries a number that is not finite.
  private func bounds(of ids: [String], in scene: CanvasScene) throws(CanvasError) -> JSONValue {
    let measure = CanvasFonts()
    var answers: [JSONValue] = []

    for id in ids {
      guard let shape = scene.shape(id) else {
        throw CanvasError(
          "the scene this program would commit holds no id \"\(id)\". Nothing was read")
      }

      if case .connector(let from, let to, _, _, _) = shape.geometry {
        for end in [from, to] {
          guard let joined = scene.shape(end) else {
            throw CanvasError(
              "the connector \"\(id)\" names the shape \"\(end)\", which the scene this program "
                + "would commit does not hold, so it has no route. Nothing was read")
          }

          guard !joined.geometry.isConnector else {
            throw CanvasError(
              "the connector \"\(id)\" names \"\(end)\", which is a connector, so it has no "
                + "route. Nothing was read")
          }
        }
      }

      let box = shape.bounds(in: scene, measure: measure)

      guard let value = Self.boxValue(box) else {
        throw CanvasError("the shape \"\(id)\" draws nothing, so it has no box. Nothing was read")
      }

      var fields: [String: JSONValue] = ["id": .string(id)]

      if case .object(let edges) = value { fields.merge(edges) { $1 } }

      if !shape.labelsInside,
        let placement = shape.labelPlacement(in: scene, measure: measure),
        let label = Self.boxValue(placement.box)
      {
        fields["label"] = label
      }

      answers.append(.object(fields))
    }

    return .object(["bounds": .array(answers)])
  }

  /// A box as its origin and size, or nil when it is null or not finite.
  private static func boxValue(_ box: CGRect) -> JSONValue? {
    let numbers = [box.minX, box.minY, box.width, box.height].map(Double.init)

    guard !box.isNull, numbers.allSatisfy(\.isFinite) else { return nil }

    return .object([
      "x": .number(numbers[0]), "y": .number(numbers[1]), "width": .number(numbers[2]),
      "height": .number(numbers[3]),
    ])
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
