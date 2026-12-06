import Foundation
import ThemeCore

/// Where one pin sits in a document, as a command or an editor names it.
public enum PinAddress: Sendable, Equatable {
  /// The pin's stored `uniterm:id`. It addresses a pin only while exactly one pin holds the value.
  /// A MultiPoint feature's `uniterm:id` gives its members no stored address.
  case stored(String)

  /// The pin's file position, as `GeoFileLayerBuilder` gives it, with the coordinate the caller
  /// expects there. A coordinate that does not match is refused, never applied to another pin.
  case position(String, GeoCoordinate)
}

/// A field a patch may leave as it is.
public enum PinField<Value: Sendable & Equatable>: Sendable, Equatable {
  /// The pin keeps its current value.
  case keep

  /// The pin takes the value, or the default when the value is nil.
  case set(Value?)
}

/// What a patch changes on one pin. A field it does not name keeps the pin's current value, and
/// every property the patcher does not know stays byte for byte.
public struct PinPatch: Sendable, Equatable {
  public var coordinate: GeoCoordinate?
  public var label: PinField<String>
  public var accent: PinField<ThemeToken>
  public var glyph: PinField<PinGlyph>

  /// A new stored `uniterm:id` for the pin. Nil writes none and leaves the current one.
  public var storedID: String?

  public init(
    coordinate: GeoCoordinate? = nil, label: PinField<String> = .keep,
    accent: PinField<ThemeToken> = .keep, glyph: PinField<PinGlyph> = .keep,
    storedID: String? = nil
  ) {
    self.coordinate = coordinate
    self.label = label
    self.accent = accent
    self.glyph = glyph
    self.storedID = storedID
  }
}

/// One change to a file's pins.
public enum PinEdit: Sendable, Equatable {
  /// Gives the pin `old` the coordinate, label, accent, and glyph of `new`. Both carry the same ID.
  case update(old: GeoPin, new: GeoPin)

  case remove(GeoPin)

  /// Adds a pin. Its ID is ignored, since the file's order gives the new pin its ID.
  case add(GeoPin)

  /// Changes the pin at an address.
  case patch(PinAddress, PinPatch)

  /// Removes the pin at an address.
  case delete(PinAddress)

  /// Gives the pin that holds the stored ID the patch. When no pin holds it, adds one that does,
  /// and the patch must carry a coordinate. An ID that more than one pin holds is refused, since a
  /// new holder would make a second one.
  case place(id: String, PinPatch)
}

/// Why an edit could not be made. The text is shown to the user.
public enum PinEditError: Error, Equatable, Sendable, LocalizedError {
  /// No pin in the document has this ID, as when the file changed since the pins were read.
  case notFound(String)

  /// The pin sits where the map cannot change it without rewriting shapes it does not show.
  case notEditable(String)

  /// More than one pin holds this stored ID, or the one that does has no stored address.
  case idNotUnique(String)

  /// The edit carries a coordinate that is not a finite number.
  case invalidCoordinate

  /// A new pin needs a coordinate.
  case missingCoordinate

  /// The document is not JSON the patcher can read.
  case unreadable(JSONSpanError)

  public var errorDescription: String? {
    switch self {
    case .notFound:
      return "That pin is no longer in the file. Reopen the file and try again."

    case .notEditable:
      return
        "That pin is part of a geometry collection. The map changes only Point and MultiPoint "
        + "shapes, so edit this one in another program."

    case .idNotUnique:
      return "More than one pin in the file holds that ID, so it names no single pin."

    case .invalidCoordinate:
      return "A coordinate must be a finite number."

    case .missingCoordinate:
      return "A new pin needs a coordinate."

    case .unreadable(let error):
      return "The file could not be read for editing: \(error.reason) at byte \(error.offset)."
    }
  }
}

/// Applies pin edits to a GeoJSON document's bytes, and leaves every other byte as it was.
///
/// The map reads a file through `MKGeoJSONDecoder`, which keeps no formatting and drops what it
/// does not show. A save written from that would lose lines, polygons, unknown properties, and the
/// author's layout. The patcher works on the file's own bytes instead. It finds the feature a pin
/// came from by the pin ID rule in `GeoFileLayerBuilder`, and replaces only the values the edit
/// changes.
///
/// The rules, by edit:
///
/// - Moving a Point rewrites its coordinates array. Moving a member of a MultiPoint rewrites that
///   member only. An altitude, or any value past the second, is kept.
/// - Changing a label replaces the first non-blank of `name`, `title`, and `label`, or adds `name`.
///   A blank label removes it, so the pin shows its coordinate.
/// - Changing an accent or a glyph sets `uniterm:accent` or `uniterm:glyph`, which win over the
///   simplestyle keys. Choosing the default removes the key. A `marker-color` or `marker-symbol`
///   then applies again.
/// - Restyling a member of a MultiPoint with more than one member moves it out to a Point feature
///   of its own, with a copy of the properties, appended to the collection.
/// - Removing a Point, or the last member of a MultiPoint, removes the feature. Removing another
///   member removes it from the MultiPoint.
/// - Adding appends a Point feature to the collection.
///
/// A document whose top level is one Feature or one bare geometry is first wrapped in a
/// FeatureCollection, with the original bytes inside it unchanged. A pin in a geometry
/// collection cannot be changed, since its feature's other shapes would have to be rewritten.
public enum GeoJSONPatcher {
  /// What a new file starts as.
  public static let emptyDocument = Data(
    "{\n  \"type\": \"FeatureCollection\",\n  \"features\": [\n  ]\n}\n".utf8)

  public static func apply(_ edit: PinEdit, to data: Data) throws -> Data {
    guard edit.hasFiniteCoordinates else { throw PinEditError.invalidCoordinate }

    do {
      let (bytes, root) = try wrappedInCollection([UInt8](data))
      let document = try Collection(bytes, root: root)
      let changes = try document.changes(for: edit)

      return Data(replacing(changes, in: bytes))
    } catch let error as JSONSpanError {
      throw PinEditError.unreadable(error)
    }
  }

  // MARK: Changes

  /// A run of bytes to replace. An empty range inserts.
  struct Change {
    let range: Range<Int>
    let text: [UInt8]
  }

  static func replacing(_ changes: [Change], in bytes: [UInt8]) -> [UInt8] {
    var result = bytes

    for change in changes.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
      result.replaceSubrange(change.range, with: change.text)
    }

    return result
  }

  /// The top object of a document, as one pass over it found it.
  struct Root {
    let members: [JSONMember]
    let features: [Range<Int>]?
  }

  /// The document with a FeatureCollection at its top, and any text around the top value kept. The
  /// top object comes back when the document needed no wrapping, so the caller does not read it
  /// twice.
  static func wrappedInCollection(_ bytes: [UInt8]) throws -> ([UInt8], Root?) {
    let spans = JSONSpans(bytes)
    let (root, members, features) = try spans.rootMembers(splitting: "features")
    let type = members.first { $0.key == "type" }.flatMap { spans.stringValue($0.valueSpan) }

    if type == "FeatureCollection" { return (bytes, Root(members: members, features: features)) }

    var feature = Array(bytes[root])

    if type != "Feature" {
      feature =
        Array(#"{"type": "Feature", "properties": null, "geometry": "#.utf8) + feature + [0x7D]
    }

    let wrapped =
      Array(#"{"type": "FeatureCollection", "features": ["#.utf8) + feature + [0x5D, 0x7D]

    return (Array(bytes[..<root.lowerBound]) + wrapped + Array(bytes[root.upperBound...]), nil)
  }

  // MARK: Reading the collection

  /// Where a FeatureCollection's features sit.
  struct Collection {
    let spans: JSONSpans
    let featuresSpan: Range<Int>
    let features: [Range<Int>]

    init(_ bytes: [UInt8], root: Root? = nil) throws {
      spans = JSONSpans(bytes)

      let found: Root

      if let root {
        found = root
      } else {
        let parsed = try spans.rootMembers(splitting: "features")

        found = Root(members: parsed.members, features: parsed.elements)
      }

      guard let member = found.members.first(where: { $0.key == "features" }) else {
        throw JSONSpanError(offset: 0, reason: "the collection has no features")
      }

      featuresSpan = member.valueSpan
      features = try found.features ?? spans.elements(of: featuresSpan)
    }

    func changes(for edit: PinEdit) throws -> [Change] {
      switch edit {
      case .add(let pin):
        return [append(Writer.feature(pin, properties: Writer.properties(for: pin)))]

      case .remove(let pin):
        return remove(try locate(pin))

      case .update(let old, let new):
        return try update(try locate(old), old: old, new: new, storedID: nil)

      case .patch(let address, let patch):
        return try self.patch(try resolve(address), patch)

      case .delete(let address):
        return remove(try resolve(address))

      case .place(let id, let patch):
        return try place(id, patch)
      }
    }

    private func remove(_ point: Point) -> [Change] {
      if point.memberCount <= 1 {
        return [cut(element: point.ordinal, of: features, in: featuresSpan)]
      }

      return [cut(element: point.index, of: point.coordinates, in: point.coordinatesSpan)]
    }

    private func patch(_ point: Point, _ patch: PinPatch) throws -> [Change] {
      if let id = patch.storedID {
        let holders = try holders(of: id)

        guard holders.total == 0 || (holders.total == 1 && holders.only == point.ordinal) else {
          throw PinEditError.idNotUnique(id)
        }
      }

      let old = try currentPin(at: point)
      let new = Self.merged(old, with: patch)

      return try update(point, old: old, new: new, storedID: patch.storedID)
    }

    private func place(_ id: String, _ patch: PinPatch) throws -> [Change] {
      let holders = try holders(of: id)

      if holders.total == 0 {
        guard let coordinate = patch.coordinate else { throw PinEditError.missingCoordinate }

        let pin = Self.merged(GeoPin(id: "", coordinate: coordinate, label: ""), with: patch)

        return [append(Writer.feature(pin, properties: Writer.properties(for: pin, storedID: id)))]
      }

      guard holders.total == 1, let ordinal = holders.only else {
        throw PinEditError.idNotUnique(id)
      }

      let point = try locate("\(ordinal):0")

      guard !point.isMulti else { throw PinEditError.idNotUnique(id) }

      var change = patch
      change.storedID = nil

      return try self.patch(point, change)
    }

    /// `old` with the fields of `patch` applied. A pin with no label of its own shows its
    /// coordinate, so a move carries that along.
    static func merged(_ old: GeoPin, with patch: PinPatch) -> GeoPin {
      let coordinate = patch.coordinate ?? old.coordinate
      let label: String

      switch patch.label {
      case .keep:
        label = ownLabel(old).isEmpty ? GeoFileLayerBuilder.coordinateText(coordinate) : old.label

      case .set(let text):
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        label = trimmed.isEmpty ? GeoFileLayerBuilder.coordinateText(coordinate) : trimmed
      }

      return GeoPin(
        id: old.id, coordinate: coordinate, label: label,
        accent: patch.accent.applied(to: old.accent), glyph: patch.glyph.applied(to: old.glyph))
    }

    /// The pin as the file holds it now, read the way the reader reads a feature.
    func currentPin(at point: Point) throws -> GeoPin {
      let id = "\(point.ordinal):\(point.index)"
      let coordinate = try coordinate(of: point)
      let json = point.properties.map { Data(spans.bytes[$0]) }
      let properties = GeoFileLayerBuilder.properties(of: json)
      var unusable = 0

      return GeoPin(
        id: id, coordinate: coordinate,
        label: GeoFileLayerBuilder.label(from: properties)
          ?? GeoFileLayerBuilder.coordinateText(coordinate),
        accent: GeoFileLayerBuilder.accent(from: properties, unusable: &unusable),
        glyph: GeoFileLayerBuilder.glyph(from: properties, unusable: &unusable))
    }

    func coordinate(of point: Point) throws -> GeoCoordinate {
      let parts = try spans.elements(of: point.coordinates[point.index])
      let numbers = parts.prefix(2).compactMap {
        Double(String(decoding: spans.bytes[$0], as: UTF8.self))
      }

      guard numbers.count == 2 else {
        throw PinEditError.notFound("\(point.ordinal):\(point.index)")
      }

      return GeoCoordinate(latitude: numbers[1], longitude: numbers[0])
    }

    private func update(_ point: Point, old: GeoPin, new: GeoPin, storedID: String?) throws
      -> [Change]
    {
      let moved = old.coordinate != new.coordinate
      let restyled =
        Self.ownLabel(old) != Self.ownLabel(new) || old.accent != new.accent
        || old.glyph != new.glyph || storedID != nil

      if restyled, point.memberCount > 1 {
        let properties = try point.properties.map {
          try restyledObject($0, old: old, new: new, storedID: storedID, splitting: true)
        }

        return [
          cut(element: point.index, of: point.coordinates, in: point.coordinatesSpan),
          append(
            Writer.feature(
              new, properties: properties ?? Writer.properties(for: new, storedID: storedID))),
        ]
      }

      var changes: [Change] = []

      if moved {
        let target =
          point.memberCount == 1 && !point.isMulti
          ? point.coordinatesSpan : point.coordinates[point.index]
        changes.append(
          Change(range: target, text: try coordinateText(new.coordinate, replacing: target)))
      }

      if restyled {
        if let properties = point.properties {
          changes += try restyle(properties, old: old, new: new, storedID: storedID)
        } else if let null = point.nullProperties {
          changes.append(
            Change(range: null, text: Writer.properties(for: new, storedID: storedID)))
        } else {
          changes.append(
            insertMember(
              "properties", Writer.properties(for: new, storedID: storedID), into: point.feature))
        }
      }

      return changes
    }

    // MARK: Locating a pin

    struct Point {
      let ordinal: Int
      let index: Int
      let feature: Range<Int>
      let isMulti: Bool
      let coordinatesSpan: Range<Int>
      let coordinates: [Range<Int>]
      let properties: Range<Int>?
      let nullProperties: Range<Int>?

      var memberCount: Int { isMulti ? coordinates.count : 1 }
    }

    /// A pin's label as the file sets it. A pin with no label shows its coordinate, which moves with
    /// it, so a move never reads as a label change.
    static func ownLabel(_ pin: GeoPin) -> String {
      let label = pin.label.trimmingCharacters(in: .whitespacesAndNewlines)

      return label == GeoFileLayerBuilder.coordinateText(pin.coordinate) ? "" : label
    }

    /// The far a stored coordinate may sit from the pin's and still be that pin. MapKit's decoder
    /// and this reader can differ in the last bits of a number.
    static let coordinateTolerance = 1e-7

    func resolve(_ address: PinAddress) throws -> Point {
      switch address {
      case .position(let id, let coordinate):
        return try locate(id: id, expecting: coordinate)

      case .stored(let id):
        let holders = try holders(of: id)

        guard holders.total == 1, let ordinal = holders.only else {
          throw holders.total == 0 ? PinEditError.notFound(id) : PinEditError.idNotUnique(id)
        }

        let point = try locate("\(ordinal):0")

        guard !point.isMulti else { throw PinEditError.idNotUnique(id) }

        return point
      }
    }

    /// Finds the pin's point by its ID, and refuses it when the point there is not at the pin's
    /// coordinate. An editor or a list row held across an undo or a reload names a pin by an ID
    /// that may now belong to another pin.
    func locate(_ pin: GeoPin) throws -> Point {
      try locate(id: pin.id, expecting: pin.coordinate)
    }

    func locate(id: String, expecting coordinate: GeoCoordinate) throws -> Point {
      let point = try locate(id)
      let found = try self.coordinate(of: point)

      guard abs(found.longitude - coordinate.longitude) <= Self.coordinateTolerance,
        abs(found.latitude - coordinate.latitude) <= Self.coordinateTolerance
      else { throw PinEditError.notFound(id) }

      return point
    }

    /// The pins that hold a stored ID. A feature with no geometry holds no pin, and a MultiPoint
    /// feature holds one per member.
    struct Holders {
      var total = 0

      /// The ordinal of the one feature that holds it, when a single feature does.
      var only: Int?
    }

    /// Counts the pins that hold `id`, in one pass that decodes no key. A feature whose shape the
    /// reader shows no pin for holds none, so a LineString or Polygon with the ID blocks nothing.
    /// A GeometryCollection holds one, since the reader shows the points inside it.
    func holders(of id: String) throws -> Holders {
      let wanted = Array(id.utf8)
      let propertiesKey = Array("properties".utf8)
      let storedKey = Array(GeoFileLayerBuilder.idKey.utf8)
      var result = Holders()

      for (ordinal, feature) in features.enumerated() {
        guard let properties = try spans.value(named: propertiesKey, in: feature),
          spans.bytes[properties.lowerBound] == 0x7B,
          let stored = try spans.value(named: storedKey, in: properties),
          spans.bytes[stored.lowerBound] == 0x22,
          spans.isString(stored, equalTo: wanted)
        else { continue }

        guard let geometry = try spans.value(named: "geometry", in: feature),
          !spans.isNull(geometry),
          let type = try spans.value(named: "type", in: geometry).flatMap(spans.stringValue)
        else { continue }

        var pins = 1

        switch type {
        case "Point", "GeometryCollection":
          break

        case "MultiPoint":
          guard let coordinates = try spans.value(named: "coordinates", in: geometry) else {
            continue
          }

          pins = try spans.elements(of: coordinates).count

        default:
          continue
        }

        guard pins > 0 else { continue }

        result.only = result.total == 0 ? ordinal : nil
        result.total += pins
      }

      return result
    }

    func locate(_ id: String) throws -> Point {
      let parts = id.split(separator: ":")

      guard parts.count == 2, let ordinal = Int(parts[0]), let index = Int(parts[1]),
        features.indices.contains(ordinal)
      else { throw PinEditError.notFound(id) }

      let feature = features[ordinal]
      let members = try spans.members(of: feature)

      guard let geometry = members.first(where: { $0.key == "geometry" })?.valueSpan,
        !spans.isNull(geometry)
      else { throw PinEditError.notFound(id) }

      let shape = try spans.members(of: geometry)
      let type = shape.first { $0.key == "type" }.flatMap { spans.stringValue($0.valueSpan) }

      guard let coordinatesSpan = shape.first(where: { $0.key == "coordinates" })?.valueSpan else {
        throw PinEditError.notEditable(id)
      }

      let isMulti: Bool

      switch type {
      case "Point": isMulti = false
      case "MultiPoint": isMulti = true
      default: throw PinEditError.notEditable(id)
      }

      let coordinates = isMulti ? try spans.elements(of: coordinatesSpan) : [coordinatesSpan]

      guard coordinates.indices.contains(index) else { throw PinEditError.notFound(id) }

      let property = members.first { $0.key == "properties" }?.valueSpan
      let isObject = property.map { spans.bytes[$0.lowerBound] == 0x7B } ?? false

      return Point(
        ordinal: ordinal, index: index, feature: feature, isMulti: isMulti,
        coordinatesSpan: coordinatesSpan, coordinates: coordinates,
        properties: isObject ? property : nil,
        nullProperties: property.flatMap { spans.isNull($0) ? $0 : nil })
    }

    // MARK: Arrays

    /// Appends `text` to the features array, separated as its last two elements are.
    func append(_ text: [UInt8]) -> Change {
      let bytes = spans.bytes

      guard let last = features.last else {
        let inner = Array(bytes[(featuresSpan.lowerBound + 1)..<(featuresSpan.upperBound - 1)])

        guard let newline = inner.lastIndex(of: 0x0A) else {
          return Change(
            range: (featuresSpan.lowerBound + 1)..<(featuresSpan.lowerBound + 1), text: text)
        }

        let closing = Array(inner[(newline + 1)...])

        return Change(
          range: (featuresSpan.lowerBound + 1)..<(featuresSpan.lowerBound + 1),
          text: [0x0A] + closing + Array("  ".utf8) + text)
      }

      let separator: [UInt8]

      if features.count > 1 {
        separator = Array(bytes[features[features.count - 2].upperBound..<last.lowerBound])
      } else {
        separator = [0x2C] + Array(bytes[(featuresSpan.lowerBound + 1)..<last.lowerBound])
      }

      return Change(range: last.upperBound..<last.upperBound, text: separator + text)
    }

    /// Removes one element of an array, with the comma and space that set it apart.
    func cut(element index: Int, of elements: [Range<Int>], in span: Range<Int>) -> Change {
      let element = elements[index]

      if index + 1 < elements.count {
        return Change(range: element.lowerBound..<elements[index + 1].lowerBound, text: [])
      }

      if index > 0 {
        return Change(range: elements[index - 1].upperBound..<element.upperBound, text: [])
      }

      return Change(range: element, text: [])
    }

    // MARK: Coordinates

    /// The text for `coordinate` in place of the coordinate array at `target`, keeping an
    /// altitude and the array's own separator.
    func coordinateText(_ coordinate: GeoCoordinate, replacing target: Range<Int>) throws -> [UInt8]
    {
      let parts = try spans.elements(of: target)
      let bytes = spans.bytes
      let separator =
        parts.count > 1 ? Array(bytes[parts[0].upperBound..<parts[1].lowerBound]) : Array(", ".utf8)
      let rest = parts.dropFirst(2).map { Array(bytes[$0]) }
      let values = [Writer.number(coordinate.longitude), Writer.number(coordinate.latitude)] + rest

      return [0x5B] + Array(values.joined(separator: separator)) + [0x5D]
    }

    // MARK: Properties

    /// The property changes `old` to `new` needs, made in place when they only replace values.
    func restyle(_ span: Range<Int>, old: GeoPin, new: GeoPin, storedID: String?) throws
      -> [Change]
    {
      let members = try spans.members(of: span)
      let plan = try plan(members: members, old: old, new: new, storedID: storedID)

      if plan.removals.isEmpty, plan.insertions.isEmpty {
        return plan.replacements.map { Change(range: $0.key, text: $0.value) }
      }

      return [
        Change(
          range: span,
          text: try restyledObject(span, old: old, new: new, storedID: storedID, splitting: false))
      ]
    }

    /// The whole properties object at `span`, rewritten for `new`. Members the edit does not touch
    /// keep their bytes, and the object keeps its own separators. A copy for a pin split off a
    /// MultiPoint drops the stored ID, which stays with the feature it came from.
    func restyledObject(
      _ span: Range<Int>, old: GeoPin, new: GeoPin, storedID: String?, splitting: Bool
    ) throws -> [UInt8] {
      let members = try spans.members(of: span)
      var plan = try plan(members: members, old: old, new: new, storedID: storedID)

      if splitting, storedID == nil { plan.removals.insert(GeoFileLayerBuilder.idKey) }

      let bytes = spans.bytes

      var texts: [[UInt8]] = []
      var colon = Array(": ".utf8)

      if let first = members.first {
        colon = Array(bytes[first.keySpan.upperBound..<first.valueSpan.lowerBound])
      }

      for member in members where !plan.removals.contains(member.key) {
        let value = plan.replacements[member.valueSpan] ?? Array(bytes[member.valueSpan])
        texts.append(Array(bytes[member.keySpan.lowerBound..<member.valueSpan.lowerBound]) + value)
      }

      for (key, value) in plan.insertions {
        texts.append(Writer.string(key) + colon + value)
      }

      var separator = Array(", ".utf8)
      var opening: [UInt8] = []
      var closing: [UInt8] = []

      if members.count > 1 {
        separator = Array(bytes[members[0].valueSpan.upperBound..<members[1].keySpan.lowerBound])
      }

      if let first = members.first, let last = members.last {
        opening = Array(bytes[(span.lowerBound + 1)..<first.keySpan.lowerBound])
        closing = Array(bytes[last.valueSpan.upperBound..<(span.upperBound - 1)])

        if members.count == 1, opening.contains(0x0A) {
          separator = [0x2C] + opening
        }
      }

      return [0x7B] + opening + Array(texts.joined(separator: separator)) + closing + [0x7D]
    }

    struct Plan {
      var replacements: [Range<Int>: [UInt8]] = [:]
      var removals: Set<String> = []
      var insertions: [(String, [UInt8])] = []
    }

    func plan(members: [JSONMember], old: GeoPin, new: GeoPin, storedID: String?) throws -> Plan {
      var plan = Plan()

      if Collection.ownLabel(old) != Collection.ownLabel(new) {
        let label = Collection.ownLabel(new)
        let current = GeoFileLayerBuilder.labelKeys.lazy.compactMap { key in
          members.first { member in
            member.key == key
              && spans.stringValue(member.valueSpan).map {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              } == true
          }
        }.first

        if label.isEmpty || label == GeoFileLayerBuilder.coordinateText(new.coordinate) {
          if let current { plan.removals.insert(current.key) }
        } else if let current {
          plan.replacements[current.valueSpan] = Writer.string(label)
        } else {
          plan.insertions.append(("name", Writer.string(label)))
        }
      }

      if old.accent != new.accent {
        set(GeoFileLayerBuilder.accentKey, to: new.accent.map { Writer.string($0.rawValue) })
      }

      if old.glyph != new.glyph {
        set(GeoFileLayerBuilder.glyphKey, to: new.glyph.map { Writer.string($0.text) })
      }

      if let storedID {
        set(GeoFileLayerBuilder.idKey, to: Writer.string(storedID))
      }

      func set(_ key: String, to value: [UInt8]?) {
        let member = members.first { $0.key == key }

        switch (member, value) {
        case (let member?, let value?): plan.replacements[member.valueSpan] = value
        case (let member?, nil): plan.removals.insert(member.key)
        case (nil, let value?): plan.insertions.append((key, value))
        case (nil, nil): break
        }
      }

      return plan
    }

    /// Adds a member at the front of an object, so a feature with no properties gains them.
    func insertMember(_ key: String, _ value: [UInt8], into object: Range<Int>) -> Change {
      let at = object.lowerBound + 1
      let isEmpty = spans.skipWhitespace(from: at) == object.upperBound - 1
      let text = Writer.string(key) + Array(": ".utf8) + value + (isEmpty ? [] : Array(", ".utf8))

      return Change(range: at..<at, text: text)
    }
  }

  // MARK: Writing

  /// The text of the values the patcher writes.
  enum Writer {
    static func number(_ value: Double) -> [UInt8] {
      Array(String(describing: value).utf8)
    }

    static func string(_ text: String) -> [UInt8] {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.withoutEscapingSlashes]

      return [UInt8]((try? encoder.encode(text)) ?? Data("\"\"".utf8))
    }

    /// A properties object holding only what `pin` sets, and the stored ID when there is one.
    static func properties(for pin: GeoPin, storedID: String? = nil) -> [UInt8] {
      var members: [[UInt8]] = []

      if let storedID {
        members.append(string(GeoFileLayerBuilder.idKey) + Array(": ".utf8) + string(storedID))
      }

      let label = pin.label.trimmingCharacters(in: .whitespacesAndNewlines)

      if !label.isEmpty, label != GeoFileLayerBuilder.coordinateText(pin.coordinate) {
        members.append(string("name") + Array(": ".utf8) + string(label))
      }

      if let accent = pin.accent {
        members.append(
          string(GeoFileLayerBuilder.accentKey) + Array(": ".utf8) + string(accent.rawValue))
      }

      if let glyph = pin.glyph {
        members.append(
          string(GeoFileLayerBuilder.glyphKey) + Array(": ".utf8) + string(glyph.text))
      }

      return [0x7B] + Array(members.joined(separator: Array(", ".utf8))) + [0x7D]
    }

    static func feature(_ pin: GeoPin, properties: [UInt8]) -> [UInt8] {
      let coordinates =
        [0x5B] + number(pin.coordinate.longitude) + Array(", ".utf8)
        + number(pin.coordinate.latitude)
        + [0x5D]

      return Array(#"{"type": "Feature", "properties": "#.utf8) + properties
        + Array(#", "geometry": {"type": "Point", "coordinates": "#.utf8) + coordinates
        + Array("}}".utf8)
    }
  }
}

extension GeoJSONPatcher {
  /// The ordinals of the features whose pins the patcher can change: those whose geometry is a
  /// Point or a MultiPoint. A pin in a geometry collection is shown, and cannot be edited.
  public static func editableOrdinals(in data: Data) -> Set<Int> {
    guard let (bytes, root) = try? wrappedInCollection([UInt8](data)),
      let document = try? Collection(bytes, root: root)
    else { return [] }

    let spans = document.spans
    var ordinals = Set<Int>()

    for (ordinal, feature) in document.features.enumerated() {
      guard let geometry = try? spans.value(named: "geometry", in: feature),
        !spans.isNull(geometry),
        let shape = try? spans.value(named: "coordinates", in: geometry),
        let type = (try? spans.value(named: "type", in: geometry)).flatMap(spans.stringValue)
      else { continue }

      if type == "Point" {
        ordinals.insert(ordinal)
      } else if type == "MultiPoint", let members = try? spans.elements(of: shape),
        !members.isEmpty
      {
        ordinals.insert(ordinal)
      }
    }

    return ordinals
  }
}

extension PinField {
  /// The value the field gives a pin that holds `current`.
  func applied(to current: Value?) -> Value? {
    switch self {
    case .keep: return current
    case .set(let value): return value
    }
  }
}

extension PinEdit {
  /// False when any coordinate the edit would write is not a finite number. The writer prints a
  /// non-finite value as text no JSON reader takes.
  var hasFiniteCoordinates: Bool {
    switch self {
    case .update(_, let new): return new.coordinate.isFinite
    case .add(let pin): return pin.coordinate.isFinite
    case .patch(_, let patch), .place(_, let patch): return patch.coordinate?.isFinite ?? true
    case .remove, .delete: return true
    }
  }
}

extension GeoCoordinate {
  fileprivate var isFinite: Bool { latitude.isFinite && longitude.isFinite }
}
