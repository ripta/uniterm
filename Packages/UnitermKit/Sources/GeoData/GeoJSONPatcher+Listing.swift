import Foundation

/// One pin as a listing reports it: the address a program passes back to an edit, and what a
/// person sees on the pin.
public struct ListedPin: Sendable, Equatable {
  /// The reader's pin ID, `ordinal:index`. It is the position the patcher addresses.
  public let position: String

  /// The stored `uniterm:id` when it alone names the pin: a Point whose ID no other pin holds and
  /// that passes the shape every program-written ID passes. Nil sends the caller to `position`.
  public let storedID: String?

  public let coordinate: GeoCoordinate
  public let label: String

  /// False for a pin the patcher refuses to rewrite, such as a point inside a geometry collection.
  public let editable: Bool

  public init(
    position: String, storedID: String?, coordinate: GeoCoordinate, label: String, editable: Bool
  ) {
    self.position = position
    self.storedID = storedID
    self.coordinate = coordinate
    self.label = label
    self.editable = editable
  }
}

/// What the patcher can address in one document, found in one pass that decodes no coordinate and
/// no label. The map computes it beside every read, so a pin the user selects can be named by the
/// same address a listing gives.
public struct PinAddressIndex: Sendable, Equatable {
  /// The ordinals of the features whose pins the patcher can change.
  public let editable: Set<Int>

  /// The stored ID of each feature that is one Point, holds an ID no other pin holds, and passes
  /// the shape of a program-written ID. Such a pin is named by its ID alone.
  public let uniqueIDs: [Int: String]

  public init(editable: Set<Int>, uniqueIDs: [Int: String]) {
    self.editable = editable
    self.uniqueIDs = uniqueIDs
  }

  public static let empty = PinAddressIndex(editable: [], uniqueIDs: [:])
}

extension GeoJSONPatcher {
  /// The most UTF-8 bytes of a label a listing carries. A longer one is cut at a character, so a
  /// reply's size never depends on the file's longest label.
  public static let maxListedLabelBytes = 1_024

  /// What one feature holds, as far as addressing goes.
  struct FeatureScan {
    enum Shape {
      case point
      case multiPoint
      case collection
    }

    let ordinal: Int
    let shape: Shape
    let geometry: Range<Int>

    /// How many pins the feature holds for the purpose of counting who holds an ID. A MultiPoint
    /// holds one per member, and a geometry collection holds one.
    let held: Int

    let editable: Bool
    let storedID: String?
    let feature: Range<Int>
  }

  /// Scans the features of `bytes` that hold a pin. A feature the scan cannot read is skipped, as
  /// the reader would show no pin for it.
  static func scan(_ document: Collection) throws -> [FeatureScan] {
    let spans = document.spans
    let propertiesKey = Array("properties".utf8)
    let storedKey = Array(GeoFileLayerBuilder.idKey.utf8)
    var found: [FeatureScan] = []

    for (ordinal, feature) in document.features.enumerated() {
      if ordinal % 256 == 255 { try Task.checkCancellation() }

      guard let geometry = try? spans.value(named: "geometry", in: feature),
        !spans.isNull(geometry),
        let type = (try? spans.value(named: "type", in: geometry)).flatMap(spans.stringValue)
      else { continue }

      let shape: FeatureScan.Shape
      let held: Int
      let editable: Bool

      switch type {
      case "Point":
        let coordinates = try? spans.value(named: "coordinates", in: geometry)

        shape = .point
        held = 1
        editable = coordinates != nil

      case "MultiPoint":
        guard let coordinates = try? spans.value(named: "coordinates", in: geometry),
          let members = try? spans.elements(of: coordinates), !members.isEmpty
        else { continue }

        shape = .multiPoint
        held = members.count
        editable = true

      case "GeometryCollection":
        shape = .collection
        held = 1
        editable = false

      default:
        continue
      }

      var stored: String?

      if let properties = try? spans.value(named: propertiesKey, in: feature),
        spans.bytes[properties.lowerBound] == 0x7B,
        let value = try? spans.value(named: storedKey, in: properties),
        spans.bytes[value.lowerBound] == 0x22
      {
        stored = spans.stringValue(value)
      }

      found.append(
        FeatureScan(
          ordinal: ordinal, shape: shape, geometry: geometry, held: held, editable: editable,
          storedID: stored, feature: feature))
    }

    return found
  }

  /// The pins that hold each stored ID, counted as `holders(of:)` counts them.
  private static func holderCounts(_ scans: [FeatureScan]) -> [String: Int] {
    var counts: [String: Int] = [:]

    for scan in scans {
      if let id = scan.storedID { counts[id, default: 0] += scan.held }
    }

    return counts
  }

  /// The stored ID that names a feature's pin alone, or nil.
  private static func uniqueID(of scan: FeatureScan, counts: [String: Int]) -> String? {
    guard scan.shape == .point, let id = scan.storedID, counts[id] == 1,
      (try? CommandPins.pinID(id)) == id
    else { return nil }

    return id
  }

  /// The addresses the patcher takes in a document. An unreadable document has none.
  public static func addressIndex(in data: Data) -> PinAddressIndex {
    guard let (bytes, root) = try? wrappedInCollection([UInt8](data)),
      let document = try? Collection(bytes, root: root),
      let scans = try? scan(document)
    else { return .empty }

    let counts = holderCounts(scans)
    var editable = Set<Int>()
    var unique: [Int: String] = [:]

    for scan in scans {
      if scan.editable { editable.insert(scan.ordinal) }

      if let id = uniqueID(of: scan, counts: counts) { unique[scan.ordinal] = id }
    }

    return PinAddressIndex(editable: editable, uniqueIDs: unique)
  }

  /// Every pin the reader shows for a document, in file order, with the address that edits it. A
  /// point the reader skips as off the globe is still counted in its feature's index, so the
  /// positions match the reader's IDs. Unlike the reader, the listing has no point bound.
  ///
  /// The scan checks for cancellation, so a listing nobody waits for stops.
  public static func listing(of data: Data) throws -> [ListedPin] {
    let (bytes, root) = try wrappedInCollection([UInt8](data))
    let document = try Collection(bytes, root: root)
    let scans = try scan(document)
    let counts = holderCounts(scans)
    let spans = document.spans
    var pins: [ListedPin] = []

    for (position, scan) in scans.enumerated() {
      if position % 256 == 255 { try Task.checkCancellation() }

      let points = try listedPoints(in: scan.geometry, spans: spans)

      guard !points.isEmpty else { continue }

      let label = listedLabel(of: scan.feature, spans: spans)
      let storedID = uniqueID(of: scan, counts: counts)

      for (index, coordinate) in points {
        pins.append(
          ListedPin(
            position: "\(scan.ordinal):\(index)", storedID: storedID, coordinate: coordinate,
            label: label ?? GeoFileLayerBuilder.coordinateText(coordinate),
            editable: scan.editable))
      }
    }

    return pins
  }

  /// The points of one geometry that sit on the globe, each with the index the reader gives it.
  /// The index counts every point of the feature in file order, the ones off the globe included.
  private static func listedPoints(in geometry: Range<Int>, spans: JSONSpans) throws -> [(
    Int, GeoCoordinate
  )] {
    var found: [(Int, GeoCoordinate)] = []
    var index = 0

    try collectPoints(in: geometry, spans: spans, index: &index, into: &found, depth: 0)

    return found
  }

  private static func collectPoints(
    in geometry: Range<Int>, spans: JSONSpans, index: inout Int,
    into found: inout [(Int, GeoCoordinate)],
    depth: Int
  ) throws {
    guard depth < 16,
      let type = (try? spans.value(named: "type", in: geometry)).flatMap(spans.stringValue)
    else { return }

    switch type {
    case "Point":
      guard let coordinates = try spans.value(named: "coordinates", in: geometry) else { return }

      if let coordinate = Self.coordinate(at: coordinates, spans: spans) {
        found.append((index, coordinate))
      }

      index += 1

    case "MultiPoint":
      guard let coordinates = try spans.value(named: "coordinates", in: geometry) else { return }

      for member in try spans.elements(of: coordinates) {
        if let coordinate = Self.coordinate(at: member, spans: spans) {
          found.append((index, coordinate))
        }

        index += 1
      }

    case "GeometryCollection":
      guard let members = try spans.value(named: "geometries", in: geometry),
        spans.bytes[members.lowerBound] == 0x5B
      else { return }

      for member in try spans.elements(of: members) where spans.bytes[member.lowerBound] == 0x7B {
        try collectPoints(
          in: member, spans: spans, index: &index, into: &found, depth: depth + 1)
      }

    default:
      return
    }
  }

  /// The coordinate a position array holds, or nil when it is not a pair of numbers on the globe.
  private static func coordinate(at span: Range<Int>, spans: JSONSpans) -> GeoCoordinate? {
    guard spans.bytes[span.lowerBound] == 0x5B, let parts = try? spans.elements(of: span),
      parts.count >= 2,
      let longitude = Double(String(decoding: spans.bytes[parts[0]], as: UTF8.self)),
      let latitude = Double(String(decoding: spans.bytes[parts[1]], as: UTF8.self))
    else { return nil }

    let coordinate = GeoCoordinate(latitude: latitude, longitude: longitude)

    return GeoFileLayerBuilder.isOnTheGlobe(coordinate) ? coordinate : nil
  }

  /// The label the reader gives a feature's pins, cut for a listing. Nil when the properties name
  /// none, so each pin shows its own coordinate.
  private static func listedLabel(of feature: Range<Int>, spans: JSONSpans) -> String? {
    guard let properties = try? spans.value(named: "properties", in: feature),
      spans.bytes[properties.lowerBound] == 0x7B,
      let label = GeoFileLayerBuilder.label(
        from: GeoFileLayerBuilder.properties(of: Data(spans.bytes[properties])))
    else { return nil }

    return cut(label, toBytes: maxListedLabelBytes)
  }

  /// `text` cut to at most `limit` UTF-8 bytes, at a character boundary.
  static func cut(_ text: String, toBytes limit: Int) -> String {
    guard text.utf8.count > limit else { return text }

    var bytes = 0
    var kept = text.startIndex

    for index in text.indices {
      let next = text.index(after: index)
      let size = text[index..<next].utf8.count

      guard bytes + size <= limit else { break }

      bytes += size
      kept = next
    }

    return String(text[..<kept])
  }
}

/// How a listing divides into pages so each page fits the smallest reply a caller can take.
public enum ListedPinPaging {
  /// The most entries in one page, under the array and value limits of every transport.
  public static let maxEntries = 1_024

  /// What the entries of one page may add up to. The smallest reply is a script's, which holds
  /// 63 KiB, so a page leaves room for its envelope and for the encoding's own overhead.
  public static let pageBudgetBytes = 56 * 1_024

  /// What an entry costs beyond its text. It covers the record keys, the nested coordinate and
  /// address records, and every length prefix, with the numbers at their widest.
  public static let fixedEntryBytes = 256

  public static func cost(of pin: ListedPin) -> Int {
    fixedEntryBytes + pin.label.utf8.count + pin.position.utf8.count
      + (pin.storedID?.utf8.count ?? 0)
  }

  /// The pins of the page that starts at `offset`. A page always holds at least one pin, and an
  /// offset at or past the end holds none.
  public static func page(
    of pins: [ListedPin], from offset: Int, budget: Int = pageBudgetBytes,
    maxCount: Int = maxEntries
  ) -> Range<Int> {
    guard offset >= 0, offset < pins.count else { return pins.count..<pins.count }

    var end = offset
    var used = 0

    while end < pins.count, end - offset < maxCount {
      let next = cost(of: pins[end])

      if end > offset, used + next > budget { break }

      used += next
      end += 1
    }

    return offset..<end
  }
}
