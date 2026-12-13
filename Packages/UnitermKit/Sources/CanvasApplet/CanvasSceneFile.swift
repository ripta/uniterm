import AppletKit
import CanvasModel
import Foundation

/// Why a scene file could not be read. The reason is a sentence tail that names what was wrong.
struct CanvasSceneFileError: Error, Equatable, Sendable {
  let reason: String

  init(_ reason: String) {
    self.reason = reason
  }
}

/// The JSON a canvas keeps its committed scene in, beside the layout.
///
/// The top level is `{"version": 2, "extent": {...}, "background": "...", "layers": [...]}`. Each
/// layer has its name and its shapes in the order they draw, and the layers come in the order the
/// scene draws them, an empty layer included. A shape is written as a program sends it to `add`,
/// with the fields its type takes. A shape fitted to its label also keeps the size it was fitted
/// to, so the file reads back as the scene that was committed.
///
/// Reading checks a file as hard as a program's commands are checked: each shape through the
/// canvas schema and the decoding a command takes, then the whole scene through the commit's own
/// check. A file that fails any of these is unreadable as a whole, so a hand edit or a damaged file
/// never loads as half a scene. A member this version does not write makes it unreadable too.
///
/// A fitted shape is refit with this build's fonts once the scene has passed the check, since the
/// size it kept reflects the fonts of the build that fitted it. The check runs first, so a refit
/// never makes a file this build wrote unreadable.
enum CanvasSceneFile {
  /// The format version, which follows the canvas description's version. A file's name carries
  /// it, so a format change writes a new name and an older build never overwrites a newer file.
  static let version = CanvasDescription.currentVersion

  /// The most bytes a scene file may hold. A scene at the scene bound writes well under it.
  static let maxBytes = 16 << 20

  private static let topMembers: Set<String> = ["version", "extent", "background", "layers"]
  private static let layerMembers: Set<String> = ["name", "shapes"]

  // MARK: Writing

  static func encode(_ scene: CanvasScene) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

    return try encoder.encode(value(of: scene))
  }

  /// The scene as the file's JSON value.
  static func value(of scene: CanvasScene) -> JSONValue {
    var top: [String: JSONValue] = [
      "version": .number(Double(version)),
      "extent": size(scene.extent),
      "layers": .array(
        scene.layerOrder.map { name in
          .object([
            "name": .string(name),
            "shapes": .array(scene.shapes(inLayer: name).map(CanvasWireShape.value)),
          ])
        }),
    ]

    if let background = scene.background { top["background"] = .string(background.spelling) }

    return .object(top)
  }

  private static func size(_ size: CanvasSize) -> JSONValue {
    .object(["width": .number(size.width), "height": .number(size.height)])
  }

  // MARK: Reading

  /// Reads a file's bytes back into the scene they hold. Fitted shapes are refit with `measure`.
  static func decode(_ data: Data, measure: any CanvasTextMeasuring) throws(CanvasSceneFileError)
    -> CanvasScene
  {
    guard data.count <= maxBytes else {
      throw CanvasSceneFileError(
        "it is \(data.count) bytes, and the most a scene file holds is \(maxBytes)")
    }

    let value: JSONValue

    do {
      value = try JSONDecoder().decode(JSONValue.self, from: data)
    } catch {
      throw CanvasSceneFileError("it is not JSON")
    }

    return try decode(value, measure: measure)
  }

  static func decode(_ value: JSONValue, measure: any CanvasTextMeasuring)
    throws(CanvasSceneFileError) -> CanvasScene
  {
    guard case .object(let top) = value else { throw CanvasSceneFileError("it is not an object") }

    if let unknown = top.keys.sorted().first(where: { !topMembers.contains($0) }) {
      throw CanvasSceneFileError(
        "it has the member \"\(unknown)\", which this build does not write")
    }

    guard case .number(let found)? = top["version"] else {
      throw CanvasSceneFileError("it has no version")
    }

    guard found == Double(version) else {
      throw CanvasSceneFileError(
        found > Double(version)
          ? "it holds format version \(found.formatted()), which is newer than this build reads"
          : "it holds format version \(found.formatted()), and its name says \(version)")
    }

    var scene = CanvasScene()

    scene.setExtent(try extent(top["extent"]))

    if let background = top["background"] {
      guard case .string(let spelling) = background, spelling.utf8.count <= 16 else {
        throw CanvasSceneFileError("its background is not a color")
      }

      do throws(CanvasError) {
        scene.setBackground(try CanvasColor(spelling: spelling))
      } catch {
        throw CanvasSceneFileError("its background is not a color: \(error.message)")
      }
    }

    guard case .array(let layers)? = top["layers"] else {
      throw CanvasSceneFileError("it has no list of layers")
    }

    var order: [String] = []

    do throws(CanvasError) {
      for layer in layers {
        let (name, shapes) = try self.layer(layer, measure: measure)

        order.append(name)

        for shape in shapes { try scene.add(shape, toLayer: name) }
      }

      try scene.setLayerOrder(order)
      try scene.checkCommittable()
    } catch {
      throw CanvasSceneFileError(error.message)
    }

    return refittingFittedShapes(scene, measure: measure)
  }

  private static func extent(_ value: JSONValue?) throws(CanvasSceneFileError) -> CanvasSize {
    let bound = AppletValueSchema.number(minimum: 1, maximum: CanvasSchema.maxCoordinate)
    let schema = AppletValueSchema.object(
      AppletObjectSchema(["width": .init(bound), "height": .init(bound)]))

    guard let value else { throw CanvasSceneFileError("it has no extent") }

    do throws(AppletCommandError) {
      try schema.validate(value, at: "its extent")
    } catch {
      throw CanvasSceneFileError(error.message)
    }

    return CanvasSize(
      width: CanvasDecoding.number(value.member("width")) ?? 1,
      height: CanvasDecoding.number(value.member("height")) ?? 1)
  }

  /// One layer's name and its shapes, each checked as a program's shape is.
  private static func layer(_ value: JSONValue, measure: any CanvasTextMeasuring)
    throws(CanvasError) -> (String, [CanvasShape])
  {
    guard case .object(let fields) = value else { throw CanvasError("a layer is not an object") }

    if let unknown = fields.keys.sorted().first(where: { !layerMembers.contains($0) }) {
      throw CanvasError("a layer has the member \"\(unknown)\", which this build does not write")
    }

    guard case .string(let name)? = fields["name"], !name.isEmpty,
      name.utf8.count <= CanvasSchema.maxLayerBytes
    else {
      throw CanvasError(
        "a layer's name is missing, empty, or longer than \(CanvasSchema.maxLayerBytes) bytes")
    }

    guard case .array(let elements)? = fields["shapes"] else {
      throw CanvasError("the layer \"\(name)\" has no list of shapes")
    }

    var shapes: [CanvasShape] = []

    for element in elements {
      do throws(AppletCommandError) {
        try CanvasSchema.shapeSchema.validate(element, at: "a shape in the layer \"\(name)\"")
      } catch {
        throw CanvasError(error.message)
      }

      guard case .object(let shape) = element else { continue }

      shapes.append(try CanvasDecoding.shape(shape, measure: measure, keepsSizes: true))
    }

    return (name, shapes)
  }

  /// The scene with each shape fitted to its label sized again with `measure`, in its place.
  static func refittingFittedShapes(_ scene: CanvasScene, measure: any CanvasTextMeasuring)
    -> CanvasScene
  {
    var refit = scene

    for shape in scene.drawOrder {
      guard let label = shape.label, label.fit else { continue }

      var fitted = shape
      fitted.geometry = shape.geometry.fitted(to: label, measure: measure)

      guard fitted != shape else { continue }

      try? refit.update(fitted)
    }

    return refit
  }
}

extension JSONValue {
  fileprivate func member(_ key: String) -> JSONValue? {
    guard case .object(let fields) = self else { return nil }

    return fields[key]
  }
}
