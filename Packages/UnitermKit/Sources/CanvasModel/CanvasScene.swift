import Foundation

/// The bounds on what a program may build. Each refusal names its bound.
public enum CanvasLimits {
  /// The most bytes the scene a commit produces may take, as its shapes encode.
  public static let maxSceneBytes = 4 << 20

  /// The most shapes the scene a commit produces may hold, connectors included.
  public static let maxShapes = 20_000

  /// The most bytes of changes one program may stage before it commits them.
  public static let maxStagedBytes = 1 << 20

  /// The extent of a fresh canvas, until a program declares one.
  public static let defaultExtent = CanvasSize(width: 800, height: 600)

  /// The most clicks a program's queue holds before the oldest goes.
  public static let maxQueuedClicks = 64

  /// The most clicks one `next-clicks` reply carries.
  public static let maxClicksPerReply = 64

  /// The most bytes a program's SVG export may be.
  ///
  /// It equals the most one result a program reads under a handle may keep. The scene bounds do not
  /// bound the file, since escaping and lines of text grow it past the scene's own bytes. The
  /// user's export has no such bound: it streams the file to disk, so it holds little in memory.
  public static let maxExportBytes = 16 << 20
}

/// A kept scene: shapes in named layers, the extent they are drawn in, and the background behind
/// them.
///
/// Shape ids are unique across the whole scene. Z-order is insertion order within a layer, and the
/// layers draw in `layerOrder`. A change that fails throws and leaves the scene as it was.
public struct CanvasScene: Equatable, Sendable {
  public private(set) var extent = CanvasLimits.defaultExtent

  /// The background a program declared, or nil for the theme's `base`.
  public private(set) var background: CanvasColor?

  /// The layers in the order they draw, first at the bottom.
  public private(set) var layerOrder: [String] = []

  private var members: [String: [String]] = [:]
  private var shapesByID: [String: CanvasShape] = [:]
  private var layerByID: [String: String] = [:]
  private var bytesByID: [String: Int] = [:]

  /// A close measure of the scene's encoded size: each shape as JSON, plus each layer's name.
  public private(set) var encodedBytes = CanvasScene.baseBytes

  /// What the extent and the background take beside the shapes and layers.
  private static let baseBytes = 64

  public init() {}

  public var shapeCount: Int { shapesByID.count }

  /// True for the scene a fresh canvas holds: no layer, the default extent, and no background.
  public var isFresh: Bool {
    layerOrder.isEmpty && extent == CanvasLimits.defaultExtent && background == nil
  }

  public func shape(_ id: String) -> CanvasShape? { shapesByID[id] }

  public func layer(of id: String) -> String? { layerByID[id] }

  public func shapes(inLayer name: String) -> [CanvasShape] {
    (members[name] ?? []).compactMap { shapesByID[$0] }
  }

  /// Every shape in the order it draws: the layers in order, and each layer's shapes in the order
  /// they were added.
  public var drawOrder: [CanvasShape] {
    layerOrder.flatMap { shapes(inLayer: $0) }
  }

  // MARK: Changes

  /// Adds a shape on top of a layer, which is made when it does not exist. An id the scene holds
  /// is refused.
  public mutating func add(_ shape: CanvasShape, toLayer layer: String) throws(CanvasError) {
    guard shapesByID[shape.id] == nil else {
      throw CanvasError(
        "the scene already holds the id \"\(shape.id)\". Update it, or remove it first")
    }

    makeLayer(layer)

    let bytes = Self.encodedSize(of: shape)

    shapesByID[shape.id] = shape
    layerByID[shape.id] = layer
    bytesByID[shape.id] = bytes
    members[layer, default: []].append(shape.id)
    encodedBytes += bytes
  }

  /// Replaces the shape with the same id, in its place in its layer. An id the scene lacks is
  /// refused.
  public mutating func update(_ shape: CanvasShape) throws(CanvasError) {
    guard shapesByID[shape.id] != nil, let old = bytesByID[shape.id] else {
      throw CanvasError("the scene holds no id \"\(shape.id)\" to update")
    }

    let bytes = Self.encodedSize(of: shape)

    shapesByID[shape.id] = shape
    bytesByID[shape.id] = bytes
    encodedBytes += bytes - old
  }

  /// Removes the shape with this id. An id the scene lacks is refused.
  public mutating func remove(_ id: String) throws(CanvasError) {
    guard shapesByID.removeValue(forKey: id) != nil, let layer = layerByID.removeValue(forKey: id)
    else { throw CanvasError("the scene holds no id \"\(id)\" to remove") }

    members[layer]?.removeAll { $0 == id }
    encodedBytes -= bytesByID.removeValue(forKey: id) ?? 0
  }

  /// Removes the shapes with these ids, each layer they sit in filtered once, so a long list on a
  /// large layer costs one pass per layer. An id the scene lacks, or one the list repeats, is
  /// refused, and nothing is removed.
  public mutating func remove(_ ids: [String]) throws(CanvasError) {
    var gone = Set<String>()

    for id in ids {
      guard shapesByID[id] != nil else {
        throw CanvasError("the scene holds no id \"\(id)\" to remove")
      }

      guard gone.insert(id).inserted else {
        throw CanvasError("the ids to remove name \"\(id)\" twice")
      }
    }

    var layers = Set<String>()

    for id in gone {
      shapesByID.removeValue(forKey: id)

      if let layer = layerByID.removeValue(forKey: id) { layers.insert(layer) }

      encodedBytes -= bytesByID.removeValue(forKey: id) ?? 0
    }

    for layer in layers { members[layer]?.removeAll { gone.contains($0) } }
  }

  /// Empties a layer and adds `shapes` to it in order. The layer keeps its place among the layers,
  /// and is made when it does not exist. An id that another layer holds, or that the list repeats,
  /// is refused.
  public mutating func replaceLayer(_ layer: String, with shapes: [CanvasShape])
    throws(CanvasError)
  {
    // The layer empties in one step, so a large layer costs one pass, not a scan per shape.
    for id in members[layer] ?? [] {
      shapesByID.removeValue(forKey: id)
      layerByID.removeValue(forKey: id)
      encodedBytes -= bytesByID.removeValue(forKey: id) ?? 0
    }

    if members[layer] != nil { members[layer] = [] }

    makeLayer(layer)

    for shape in shapes { try add(shape, toLayer: layer) }
  }

  public mutating func setExtent(_ size: CanvasSize) {
    extent = size
  }

  public mutating func setBackground(_ color: CanvasColor) {
    background = color
  }

  /// States the order the layers draw in, first at the bottom. It names every layer the scene
  /// holds, once, and may name new ones, which start empty.
  public mutating func setLayerOrder(_ order: [String]) throws(CanvasError) {
    var seen = Set<String>()

    for name in order where !seen.insert(name).inserted {
      throw CanvasError("the layer order names \"\(name)\" twice")
    }

    let missing = layerOrder.filter { !seen.contains($0) }

    guard missing.isEmpty else {
      throw CanvasError(
        "the layer order leaves out \(missing.map { "\"\($0)\"" }.joined(separator: ", ")). It "
          + "names every layer the scene holds")
    }

    for name in order where members[name] == nil {
      members[name] = []
      encodedBytes += Self.layerBytes(name)
    }

    layerOrder = order
  }

  private mutating func makeLayer(_ name: String) {
    guard members[name] == nil else { return }

    members[name] = []
    layerOrder.append(name)
    encodedBytes += Self.layerBytes(name)
  }

  private static func layerBytes(_ name: String) -> Int { name.utf8.count + 8 }

  /// The bytes one shape takes as JSON. The scene bound and the staging bound both count it.
  public static func encodedSize(of shape: CanvasShape) -> Int {
    (try? JSONEncoder().encode(shape).count) ?? 0
  }

  // MARK: Commit

  /// Throws when the scene may not be committed: past a bound, with a connector that names a shape
  /// the scene lacks or names another connector, or with a literal color and no literal
  /// background. It checks the scene as a whole, so the order of the changes that made it is free.
  public func checkCommittable() throws(CanvasError) {
    guard shapeCount <= CanvasLimits.maxShapes else {
      throw CanvasError(
        "the scene would hold \(shapeCount) shapes, and the most a canvas holds is "
          + "\(CanvasLimits.maxShapes). Nothing was committed")
    }

    guard encodedBytes <= CanvasLimits.maxSceneBytes else {
      throw CanvasError(
        "the scene would be \(encodedBytes) bytes, and the most a canvas holds is "
          + "\(CanvasLimits.maxSceneBytes) bytes. Nothing was committed")
    }

    for shape in drawOrder {
      guard case .connector(let from, let to, _, _, _) = shape.geometry else { continue }

      for end in [from, to] {
        guard let joined = shapesByID[end] else {
          throw CanvasError(
            "the connector \"\(shape.id)\" names the shape \"\(end)\", which the scene does not "
              + "hold. Remove the connector too, or keep the shape. Nothing was committed")
        }

        guard !joined.geometry.isConnector else {
          throw CanvasError(
            "the connector \"\(shape.id)\" names \"\(end)\", which is a connector. A connector "
              + "joins shapes that are not connectors. Nothing was committed")
        }
      }
    }

    guard background?.isLiteral != true else { return }

    for shape in drawOrder {
      if let literal = shape.colors.first(where: \.isLiteral) {
        throw CanvasError(
          "the shape \"\(shape.id)\" uses the literal color \(literal.spelling), and the scene "
            + "declares no literal background, so the color could vanish against the pane. "
            + "Declare one with set-background, or use a theme token. Nothing was committed")
      }
    }
  }
}
