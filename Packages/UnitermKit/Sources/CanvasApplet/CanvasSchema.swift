import AppletKit
import CanvasModel
import ExecDriver

/// The canvas's command schema.
///
/// It crosses the exec wire to drivers built apart from uniterm, so it is an external version at
/// 0.0. A change lands in place, and a driver's message is read with its old meaning or refused by
/// name. A shape type or a field this build does not know is refused by name through the tagged
/// schema case, never ignored.
public enum CanvasSchema {
  public nonisolated static let typeID = "canvas"

  /// The most bytes one exec driver's canvas command may carry as arguments: an eighth of the exec
  /// wire's frame, as for the clipboard. A command at the bound fits one frame with the rest of its
  /// message, however its strings are escaped. A command over it is refused as that one request,
  /// and the driver goes on.
  public nonisolated static let maxDriverArgumentBytes = ExecProtocol.maxFrameBytes / 8

  /// The longest shape id and layer name, in UTF-8 bytes.
  public nonisolated static let maxIDBytes = 128
  public nonisolated static let maxLayerBytes = 64

  /// The most shapes, ids, or layers one command may list.
  public nonisolated static let maxListed = 4096

  /// The longest text a text shape draws, in UTF-8 bytes.
  public nonisolated static let maxTextBytes = 4096

  /// The most segments of one path, and waypoints of one connector.
  public nonisolated static let maxSegments = 4096
  public nonisolated static let maxWaypoints = 256

  /// How far a coordinate may reach from the origin, in scene units.
  public nonisolated static let maxCoordinate = 10_000_000.0

  private nonisolated static let coordinate = AppletValueSchema.number(
    minimum: -maxCoordinate, maximum: maxCoordinate)

  private nonisolated static let length = AppletValueSchema.number(
    minimum: 0, maximum: maxCoordinate)

  private nonisolated static let point = AppletValueSchema.object(
    AppletObjectSchema(["x": .init(coordinate), "y": .init(coordinate)]))

  private nonisolated static let color = AppletValueSchema.string(maxBytes: 16)

  private nonisolated static let style = AppletValueSchema.object(
    AppletObjectSchema([
      "stroke": .init(color, required: false),
      "stroke-width": .init(.number(minimum: 0, maximum: 1000), required: false),
      "dash": .init(.array(of: .number(minimum: 0, maximum: 1000), maxCount: 16), required: false),
      "fill": .init(color, required: false),
      "opacity": .init(.number(minimum: 0, maximum: 1), required: false),
      "clickable": .init(.boolean, required: false),
    ]))

  private nonisolated static let font = AppletValueSchema.object(
    AppletObjectSchema([
      "size": .init(.number(minimum: 1, maximum: 1000)),
      "weight": .init(.choice(CanvasFontWeight.allCases.map(\.rawValue)), required: false),
      "family": .init(.choice(CanvasFontFamily.allCases.map(\.rawValue)), required: false),
    ]))

  /// A rectangle's, circle's, or ellipse's label, which draws inside it. With `fit` set to true the
  /// shape sizes itself to the label, and takes no size of its own.
  private nonisolated static let insideLabel = AppletValueSchema.object(
    AppletObjectSchema([
      "text": .init(.string(maxBytes: maxTextBytes)),
      "font": .init(font, required: false),
      "align": .init(.choice(CanvasTextAlign.allCases.map(\.rawValue)), required: false),
      "padding": .init(.number(minimum: 0, maximum: 1000), required: false),
      "fit": .init(.boolean, required: false),
    ]))

  /// A line's, open path's, or connector's label, which draws along it. It has no alignment and no
  /// fit, so either field is refused by name.
  private nonisolated static let alongLabel = AppletValueSchema.object(
    AppletObjectSchema([
      "text": .init(.string(maxBytes: maxTextBytes)),
      "font": .init(font, required: false),
      "padding": .init(.number(minimum: 0, maximum: 1000), required: false),
      "fraction": .init(.number(minimum: 0, maximum: 1), required: false),
      "offset": .init(coordinate, required: false),
      "background": .init(color, required: false),
    ]))

  private nonisolated static let marker = AppletValueSchema.choice(
    CanvasMarker.allCases.map(\.rawValue))

  private nonisolated static let id = AppletValueSchema.string(maxBytes: maxIDBytes)

  private nonisolated static func shape(_ fields: [String: AppletObjectSchema.Field])
    -> AppletObjectSchema
  {
    AppletObjectSchema(
      fields.merging(["id": .init(id), "style": .init(style, required: false)]) { own, _ in own })
  }

  /// A path's steps, each named by its `type`.
  private nonisolated static let segment = AppletValueSchema.tagged(
    field: "type",
    cases: [
      "move": AppletObjectSchema(["to": .init(point)]),
      "line": AppletObjectSchema(["to": .init(point)]),
      "quad": AppletObjectSchema(["control": .init(point), "to": .init(point)]),
      "cubic": AppletObjectSchema([
        "control-1": .init(point), "control-2": .init(point), "to": .init(point),
      ]),
      "close": AppletObjectSchema(),
    ])

  /// One shape, named by its `type`. Each type takes the geometry that fits it, and nothing else.
  ///
  /// A rectangle's size and a circle's or ellipse's radii are optional in the schema, since a shape
  /// fitted to its label takes none. Decoding refuses by name a shape that has neither, or both.
  public nonisolated static let shapeSchema = AppletValueSchema.tagged(
    field: "type",
    cases: [
      "line": shape([
        "from": .init(point), "to": .init(point), "label": .init(alongLabel, required: false),
      ]),
      "rect": shape([
        "origin": .init(point),
        "size": .init(
          .object(AppletObjectSchema(["width": .init(length), "height": .init(length)])),
          required: false),
        "corner-radius": .init(length, required: false),
        "label": .init(insideLabel, required: false),
      ]),
      "circle": shape([
        "center": .init(point), "radius": .init(length, required: false),
        "label": .init(insideLabel, required: false),
      ]),
      "ellipse": shape([
        "center": .init(point), "radius-x": .init(length, required: false),
        "radius-y": .init(length, required: false),
        "label": .init(insideLabel, required: false),
      ]),
      "path": shape([
        "segments": .init(.array(of: segment, maxCount: maxSegments)),
        "label": .init(alongLabel, required: false),
      ]),
      "text": shape([
        "anchor": .init(point), "text": .init(.string(maxBytes: maxTextBytes)),
        "font": .init(font, required: false),
        "align": .init(.choice(CanvasTextAlign.allCases.map(\.rawValue)), required: false),
      ]),
      "connector": shape([
        "from": .init(id), "to": .init(id),
        "waypoints": .init(.array(of: point, maxCount: maxWaypoints), required: false),
        "start-marker": .init(marker, required: false),
        "end-marker": .init(marker, required: false),
        "label": .init(alongLabel, required: false),
      ]),
    ])

  private nonisolated static let shapes = AppletValueSchema.array(
    of: shapeSchema, maxCount: maxListed)
  private nonisolated static let layer = AppletValueSchema.string(maxBytes: maxLayerBytes)

  private nonisolated static let exampleShape: JSONValue = .object([
    "type": .string("rect"), "id": .string("box-1"),
    "origin": .object(["x": .number(40), "y": .number(40)]),
    "size": .object(["width": .number(160), "height": .number(80)]),
    "corner-radius": .number(8),
    "style": .object(["stroke": .string("blue"), "fill": .string("surface0")]),
  ])

  public nonisolated static let schema = AppletCommandSchema(
    appletType: typeID, version: AppletSchemaVersion(0, 0),
    commands: [
      AppletMessageSchema(
        name: "add",
        summary:
          "Stages shapes on top of a layer, which is made when it does not exist. An id the "
          + "staged scene holds is an error.",
        arguments: AppletObjectSchema(["layer": .init(layer), "shapes": .init(shapes)]),
        example: .object(["layer": .string("nodes"), "shapes": .array([exampleShape])])),
      AppletMessageSchema(
        name: "update",
        summary:
          "Stages new definitions of shapes by id, each in its place in its layer. An id the "
          + "staged scene lacks is an error.",
        arguments: AppletObjectSchema(["shapes": .init(shapes)]),
        example: .object(["shapes": .array([exampleShape])])),
      AppletMessageSchema(
        name: "remove", summary: "Stages the removal of shapes by id.",
        arguments: AppletObjectSchema(["ids": .init(.array(of: id, maxCount: maxListed))]),
        example: .object(["ids": .array([.string("box-1")])])),
      AppletMessageSchema(
        name: "replace-layer",
        summary: "Stages a layer emptied and filled with these shapes, in its place among layers.",
        arguments: AppletObjectSchema(["layer": .init(layer), "shapes": .init(shapes)]),
        example: .object(["layer": .string("nodes"), "shapes": .array([exampleShape])])),
      AppletMessageSchema(
        name: "set-extent",
        summary:
          "Stages the scene's extent: its width and height, with the origin at the top left and "
          + "y growing down. The view fits it to the pane and keeps its aspect ratio.",
        arguments: AppletObjectSchema([
          "width": .init(.number(minimum: 1, maximum: maxCoordinate)),
          "height": .init(.number(minimum: 1, maximum: maxCoordinate)),
        ]),
        example: .object(["width": .number(800), "height": .number(600)])),
      AppletMessageSchema(
        name: "set-background",
        summary:
          "Stages the scene's background: a theme token, or a literal #rrggbb that literal "
          + "colors need.",
        arguments: AppletObjectSchema(["color": .init(color)]),
        example: .object(["color": .string("#ffffff")])),
      AppletMessageSchema(
        name: "set-layer-order",
        summary:
          "Stages the order the layers draw in, first at the bottom. It names every layer, and may "
          + "name new ones.",
        arguments: AppletObjectSchema(["layers": .init(.array(of: layer, maxCount: maxListed))]),
        example: .object(["layers": .array([.string("edges"), .string("nodes")])])),
      AppletMessageSchema(
        name: "clear",
        summary: "Stages the removal of every shape and layer, back to a fresh canvas."),
      AppletMessageSchema(
        name: "commit",
        summary:
          "Shows the staged changes at once, as one revision. It answers with the revision."),
      AppletMessageSchema(
        name: "status",
        summary:
          "Reports the revision, the shapes, and whether this program owns the scene. It changes "
          + "nothing."),
      AppletMessageSchema(
        name: "measure-text",
        summary:
          "Measures strings as the canvas draws them, each in its font, the label's default when "
          + "it names none, and broken into lines at an optional wrap width. It answers at once "
          + "with each string's width, height, first baseline from the top, and line count in "
          + "scene units, and the text of each line, in the order asked. It changes nothing.",
        arguments: AppletObjectSchema([
          "strings": .init(.array(of: measuredString, maxCount: maxMeasured))
        ]),
        example: .object([
          "strings": .array([
            .object(["text": .string("Start")]),
            .object([
              "text": .string("A longer label that wraps"),
              "font": .object(["size": .number(12), "weight": .string("bold")]),
              "wrap-width": .number(80),
            ]),
          ])
        ])),
      AppletMessageSchema(
        name: "bounds",
        summary:
          "Answers with each shape's box in scene units, as the scene this program would commit "
          + "draws it, staged shapes and fitted sizes included. A shape with a label along it also "
          + "has the label's box. An id that scene lacks is an error. It changes nothing.",
        arguments: AppletObjectSchema(["ids": .init(.array(of: id, maxCount: maxBoundsIDs))]),
        example: .object(["ids": .array([.string("box-1")])])),
      AppletMessageSchema(
        name: "next-clicks",
        summary:
          "Answers with the user's clicks after a cursor, the new cursor, and how many clicks were "
          + "dropped before they were read. Only the program whose commit made the scene gets its "
          + "clicks. With no cursor, or cursor 0, it reads from the oldest click kept since this "
          + "program's first commit. It answers at once when a click is waiting, and otherwise "
          + "after the timeout. Pass back the cursor each reply returns, since a read without one "
          + "repeats every click kept. It changes nothing.",
        arguments: AppletObjectSchema([
          "cursor": .init(.integer(minimum: 0, maximum: 9_007_199_254_740_991), required: false),
          "timeout-ms": .init(
            .integer(minimum: 0, maximum: maxClickWaitMilliseconds), required: false),
        ]),
        example: .object(["cursor": .number(0), "timeout-ms": .number(10_000)]), mayWait: true,
        replyNeedsNoReadGrant: true),
      AppletMessageSchema(
        name: "export-svg",
        summary:
          "Snapshots the scene the pane shows and answers at once with a handle. The SVG file "
          + "builds from that snapshot. It is the file the user's Export as SVG writes. A driver "
          + "hears export-finished once it is built. Read it with read-result, which waits for the "
          + "build, and free it with discard-result. Only the program whose commit "
          + "made the scene may export it. A file past 16 MiB reads as an error that names the "
          + "bound. The pane holds 16 handles at most. A handle ends when the run ends, when the "
          + "program is revoked, and when the pane closes."),
      AppletMessageSchema(
        name: "read-result",
        summary:
          "Reads one chunk of an export's SVG file under its handle, from a byte offset. It "
          + "answers with the bytes as data, the offset, and the file's total size. A chunk holds "
          + "at most the ceiling for the caller, so the next offset is the offset plus the bytes "
          + "returned, and a read at the total answers with no bytes. A file still building holds "
          + "the read until it finishes. An export that failed answers with its error. A read "
          + "keeps the file, so a chunk may be read again. A script reads the bytes as a string, "
          + "and an exec driver reads them as base64. It changes nothing.",
        arguments: AppletObjectSchema([
          "handle": .init(.string(maxBytes: 32)),
          "offset": .init(.integer(minimum: 0, maximum: 1 << 40), required: false),
        ]),
        example: .object(["handle": .string("h1"), "offset": .number(0)]), mayWait: true,
        replyNeedsNoReadGrant: true),
      AppletMessageSchema(
        name: "discard-result",
        summary: "Frees the export kept under a handle, which frees one of the pane's handles.",
        arguments: AppletObjectSchema(["handle": .init(.string(maxBytes: 32))]),
        example: .object(["handle": .string("h1")])),
    ],
    events: [
      AppletMessageSchema(
        name: "click",
        summary:
          "The user clicked the scene this driver's commit made: the point in the scene's own "
          + "coordinates, the revision it hit, and the id of the topmost clickable shape there. A "
          + "click that hit no clickable shape has no shape.",
        arguments: AppletObjectSchema([
          "x": .init(coordinate), "y": .init(coordinate),
          "revision": .init(.integer(minimum: 0, maximum: 9_007_199_254_740_991)),
          "shape": .init(id, required: false),
        ]),
        example: .object([
          "x": .number(120), "y": .number(80), "revision": .number(3), "shape": .string("box-1"),
        ])),
      AppletMessageSchema(
        name: "export-finished",
        summary:
          "An export this driver started finished building: its handle, the file's size in bytes, "
          + "and whether it failed, as for a file past the bound. Read it with read-result.",
        arguments: AppletObjectSchema([
          "handle": .init(.string(maxBytes: 32)),
          "size": .init(.integer(minimum: 0, maximum: 1 << 40)),
          "error": .init(.boolean),
        ]),
        example: .object([
          "handle": .string("h1"), "size": .number(20_480), "error": .bool(false),
        ])),
    ], maxDriverArgumentBytes: maxDriverArgumentBytes)

  /// The longest a `next-clicks` call may wait.
  public nonisolated static let maxClickWaitMilliseconds = 30_000

  /// The most strings one `measure-text` call measures.
  public nonisolated static let maxMeasured = 256

  /// The most ids one `bounds` call asks about.
  public nonisolated static let maxBoundsIDs = 1024

  /// One string `measure-text` measures: its text, an optional font, and an optional width to wrap
  /// it at. A wrap width under one scene unit has no line to break into.
  private nonisolated static let measuredString = AppletValueSchema.object(
    AppletObjectSchema([
      "text": .init(.string(maxBytes: maxTextBytes)),
      "font": .init(font, required: false),
      "wrap-width": .init(.number(minimum: 1, maximum: maxCoordinate), required: false),
    ]))
}
