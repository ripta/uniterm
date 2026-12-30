import Foundation

/// The stored IDs a scoped edit reaches: every ID that starts with a prefix and a slash.
///
/// A prefix matches only at a `/` boundary, so `trucks` reaches `trucks/7` and never `trucks2/7`. An
/// ID equal to the prefix, with or without its slash, is not in the scope. Bytes are compared as
/// bytes, since `String` equality treats canonically equivalent text as one value and a stored ID
/// is matched exactly everywhere else.
public struct PinIDScope: Sendable, Equatable {
  /// The prefix with its closing slash.
  public let scope: String

  let bytes: [UInt8]

  /// Nil for an empty prefix, a bare slash, or one longer than `CommandPinLimits.maxPrefixBytes`
  /// as written. The longest scope is then one byte under the ID bound, so an ID can be longer.
  public init?(prefix: String) {
    guard !prefix.isEmpty, !prefix.utf8.elementsEqual("/".utf8),
      prefix.utf8.count <= CommandPinLimits.maxPrefixBytes
    else { return nil }

    let text = prefix.utf8.last == 0x2F ? prefix : prefix + "/"

    scope = text
    bytes = Array(text.utf8)
  }

  func matches(_ id: [UInt8]) -> Bool {
    id.count > bytes.count && id.starts(with: bytes)
  }

  public func matches(_ id: String) -> Bool {
    matches(Array(id.utf8))
  }
}

extension GeoJSONPatcher.Collection {
  /// A feature that holds pins and a stored ID in a scope.
  struct ScopeMember {
    let ordinal: Int
    let id: [UInt8]
    let name: String
    let isSinglePoint: Bool
  }

  /// The features of `scope`, in file order. Only a feature that holds at least one pin is in the
  /// set, so a LineString that carries a matching ID is outside it, as it is outside every stored
  /// address.
  func members(in scope: PinIDScope) throws -> [ScopeMember] {
    let propertiesKey = Array("properties".utf8)
    let storedKey = Array(GeoFileLayerBuilder.idKey.utf8)
    var found: [ScopeMember] = []

    for (ordinal, feature) in features.enumerated() {
      guard let properties = try spans.value(named: propertiesKey, in: feature),
        spans.bytes[properties.lowerBound] == 0x7B,
        let stored = try spans.value(named: storedKey, in: properties),
        spans.bytes[stored.lowerBound] == 0x22,
        let id = spans.stringValue(stored)
      else { continue }

      let bytes = Array(id.utf8)

      guard scope.matches(bytes), let held = try holding(feature) else { continue }

      found.append(
        ScopeMember(ordinal: ordinal, id: bytes, name: id, isSinglePoint: held.isPoint))
    }

    return found
  }

  /// The plan for a scoped edit. `listed` nil removes every pin of the scope.
  ///
  /// Only features that hold a pin are in the scope. When any of them is not a single Point, the
  /// whole edit is refused before any change: the patcher cannot remove or patch a MultiPoint's
  /// member or a GeometryCollection's point without rewriting shapes it does not own, and a partial
  /// edit would leave the document half replaced. Every Point of the scope that the list does not
  /// name is removed, duplicates of one ID included. A listed ID that more than one Point holds is
  /// refused, so the edit never leaves a second holder of an ID it wrote.
  func scoped(_ scope: PinIDScope, setting listed: [ScopedPin]?) throws -> GeoJSONPatcher.EditPlan {
    var wanted: [[UInt8]: PinPatch] = [:]
    var order: [(name: String, key: [UInt8])] = []

    for pin in listed ?? [] {
      let key = Array(pin.id.utf8)

      guard scope.matches(key) else { throw PinEditError.outsideScope(pin.id) }

      guard wanted.updateValue(pin.patch, forKey: key) == nil else {
        throw PinEditError.idNotUnique(pin.id)
      }

      order.append((pin.id, key))
    }

    let members = try members(in: scope)

    if let odd = members.first(where: { !$0.isSinglePoint }) {
      throw PinEditError.notEditable(odd.name)
    }

    var holders: [[UInt8]: [Int]] = [:]
    var cuts: [Int] = []

    for member in members {
      holders[member.id, default: []].append(member.ordinal)

      if wanted[member.id] == nil { cuts.append(member.ordinal) }
    }

    var plan = GeoJSONPatcher.EditPlan(changes: [])
    var appended: [[UInt8]] = []

    for (name, key) in order {
      let patch = wanted[key] ?? PinPatch()
      let ordinals = holders[key] ?? []

      if ordinals.count > 1 { throw PinEditError.idNotUnique(name) }

      if let ordinal = ordinals.first {
        let changes = try self.patch(try locate("\(ordinal):0"), patch).changes

        if !changes.isEmpty {
          plan.changes += changes
          plan.changed += 1
        }

        if patch.coordinate != nil { plan.shownOverrides[ordinal] = 1 }
      } else {
        guard let coordinate = patch.coordinate else { throw PinEditError.missingCoordinate }

        let pin = Self.merged(GeoPin(id: "", coordinate: coordinate, label: ""), with: patch)

        appended.append(
          GeoJSONPatcher.Writer.feature(
            pin, properties: GeoJSONPatcher.Writer.properties(for: pin, storedID: name)))
      }
    }

    plan.removed = cuts.count
    plan.removedOrdinals = Set(cuts)
    plan.added = appended.count

    // A listed pin that is patched is a single Point, which stays where it is. Only the cuts move
    // the pins after them.
    var steps: [PinMoves.Step] = []

    if !cuts.isEmpty { steps.append(.removeFeatures(cuts)) }

    if !appended.isEmpty { steps.append(.appendFeatures(from: features.count - cuts.count)) }

    plan.moves = PinMoves(steps: steps)
    plan.changes += cutChanges(cuts, appending: appended)

    try Self.requireDisjoint(plan.changes)

    return plan
  }

  /// The changes that remove the features at `ordinals`, and add `appended` after the rest.
  ///
  /// Neighbouring cuts merge into one range, so the comma that sets one feature apart is removed
  /// once. A run that reaches the last feature starts at the end of the feature before it. New
  /// features then go into that run's replacement, since the insertion point they would use is
  /// inside the range.
  private func cutChanges(_ ordinals: [Int], appending appended: [[UInt8]])
    -> [GeoJSONPatcher.Change]
  {
    var changes: [GeoJSONPatcher.Change] = []
    var runs: [ClosedRange<Int>] = []

    for ordinal in ordinals {
      if let last = runs.last, last.upperBound + 1 == ordinal {
        runs[runs.count - 1] = last.lowerBound...ordinal
      } else {
        runs.append(ordinal...ordinal)
      }
    }

    let separator = appendSeparator()
    let joined = Array(appended.joined(separator: separator))
    var pending = !appended.isEmpty

    for run in runs {
      let first = features[run.lowerBound]
      let last = features[run.upperBound]

      if run.upperBound + 1 < features.count {
        changes.append(
          GeoJSONPatcher.Change(
            range: first.lowerBound..<features[run.upperBound + 1].lowerBound, text: []))

        continue
      }

      if run.lowerBound > 0 {
        let before = features[run.lowerBound - 1]

        changes.append(
          GeoJSONPatcher.Change(
            range: before.upperBound..<last.upperBound, text: pending ? separator + joined : [],
            appendsFeature: pending))
      } else {
        changes.append(
          GeoJSONPatcher.Change(
            range: first.lowerBound..<last.upperBound, text: pending ? joined : [],
            appendsFeature: pending))
      }

      pending = false
    }

    if pending { changes.append(append(joined)) }

    return changes
  }

  /// Refuses changes whose ranges overlap, which the replacement could not apply in any order.
  private static func requireDisjoint(_ changes: [GeoJSONPatcher.Change]) throws {
    let ordered = changes.sorted {
      ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound)
    }

    for (earlier, later) in zip(ordered, ordered.dropFirst())
    where later.range.lowerBound < earlier.range.upperBound {
      throw PinEditError.unreadable(
        JSONSpanError(offset: later.range.lowerBound, reason: "two changes overlap"))
    }
  }

  // MARK: Shown points

  /// How many points the map shows before the edit's added pins, counted the way the reader counts
  /// and stopping once the count reaches `limit`.
  ///
  /// The reader walks the features in order, counts a point only on the globe, and stops at its
  /// point bound. An added pin goes last, so it shows only while this count is under the bound. The
  /// walk stops at `limit` points, so the cost stays bounded however large the document is.
  func shownPoints(upTo limit: Int, skipping: Set<Int>, overrides: [Int: Int]) -> Int {
    var count = 0

    for (ordinal, feature) in features.enumerated() {
      guard count < limit else { break }

      if skipping.contains(ordinal) { continue }

      if let shown = overrides[ordinal] {
        count += shown
        continue
      }

      guard let geometry = (try? spans.value(named: "geometry", in: feature)) ?? nil,
        !spans.isNull(geometry)
      else { continue }

      count += shown(in: geometry)
    }

    return min(count, limit)
  }

  private func shown(in geometry: Range<Int>) -> Int {
    guard spans.bytes[geometry.lowerBound] == 0x7B,
      let type = ((try? spans.value(named: "type", in: geometry)) ?? nil).flatMap(spans.stringValue)
    else { return 0 }

    switch type {
    case "Point":
      guard let coordinates = (try? spans.value(named: "coordinates", in: geometry)) ?? nil else {
        return 0
      }

      return isOnTheGlobe(coordinates) ? 1 : 0

    case "MultiPoint":
      guard let coordinates = (try? spans.value(named: "coordinates", in: geometry)) ?? nil,
        let members = try? spans.elements(of: coordinates)
      else { return 0 }

      return members.count { isOnTheGlobe($0) }

    case "GeometryCollection":
      guard let geometries = (try? spans.value(named: "geometries", in: geometry)) ?? nil,
        let members = try? spans.elements(of: geometries)
      else { return 0 }

      return members.reduce(0) { $0 + shown(in: $1) }

    default:
      return 0
    }
  }

  private func isOnTheGlobe(_ coordinates: Range<Int>) -> Bool {
    guard let parts = try? spans.elements(of: coordinates), parts.count >= 2,
      let longitude = Double(String(decoding: spans.bytes[parts[0]], as: UTF8.self)),
      let latitude = Double(String(decoding: spans.bytes[parts[1]], as: UTF8.self))
    else { return false }

    return GeoFileLayerBuilder.isOnTheGlobe(
      GeoCoordinate(latitude: latitude, longitude: longitude))
  }
}
