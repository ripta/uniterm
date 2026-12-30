import Foundation

/// Where an edit left each pin of the file layer.
///
/// A pin's ID is its place in the file: the ordinal of its feature, then its index among the
/// feature's points. An edit that removes a feature gives every later pin a new ID, so an ID kept
/// across the edit names another pin. The moves say which ID the same pin has afterwards.
///
/// Moves describe one document becoming another. They say nothing about a document that changed any
/// other way, such as a file read again from disk.
public struct PinMoves: Sendable, Equatable {
  /// One change to the places. Each has an inverse, so an undo can walk the moves backwards.
  enum Step: Sendable, Equatable {
    /// Features leave. The ordinals are ascending, as they were before the step.
    case removeFeatures([Int])

    /// Features come back. The ordinals are ascending, as they are after the step.
    case insertFeatures([Int])

    /// A MultiPoint loses the member at `index`.
    case removeMember(feature: Int, index: Int)

    /// A MultiPoint gains a member at `index`.
    case insertMember(feature: Int, index: Int)

    /// A MultiPoint's member at `index` becomes the one point of a new last feature, `to`.
    case splitMember(feature: Int, index: Int, to: Int)

    /// The one point of the last feature, `from`, goes back into a MultiPoint at `index`.
    case joinMember(feature: Int, index: Int, from: Int)

    /// New features follow the others, from the ordinal `from`. No pin moves.
    case appendFeatures(from: Int)

    /// The features from the ordinal `from` on leave.
    case dropFeatures(from: Int)

    var inverse: Step {
      switch self {
      case .removeFeatures(let ordinals): .insertFeatures(ordinals)
      case .insertFeatures(let ordinals): .removeFeatures(ordinals)
      case .removeMember(let feature, let index): .insertMember(feature: feature, index: index)
      case .insertMember(let feature, let index): .removeMember(feature: feature, index: index)
      case .splitMember(let feature, let index, let to):
        .joinMember(feature: feature, index: index, from: to)
      case .joinMember(let feature, let index, let from):
        .splitMember(feature: feature, index: index, to: from)
      case .appendFeatures(let from): .dropFeatures(from: from)
      case .dropFeatures(let from): .appendFeatures(from: from)
      }
    }

    /// The place the pin at `place` has after the step, or nil when the step removes it.
    func moved(_ place: (ordinal: Int, index: Int)) -> (ordinal: Int, index: Int)? {
      var (ordinal, index) = place

      switch self {
      case .removeFeatures(let ordinals):
        guard !ordinals.contains(ordinal) else { return nil }

        ordinal -= ordinals.count { $0 < ordinal }

      case .insertFeatures(let ordinals):
        for inserted in ordinals where ordinal >= inserted { ordinal += 1 }

      case .removeMember(let feature, let removed):
        guard ordinal == feature else { break }

        if index == removed { return nil }

        if index > removed { index -= 1 }

      case .insertMember(let feature, let inserted):
        if ordinal == feature, index >= inserted { index += 1 }

      case .splitMember(let feature, let split, let to):
        guard ordinal == feature else { break }

        if index == split { return (to, 0) }

        if index > split { index -= 1 }

      case .joinMember(let feature, let joined, let from):
        if ordinal == from { return (feature, joined) }

        if ordinal == feature, index >= joined { index += 1 }

      case .appendFeatures:
        break

      case .dropFeatures(let from):
        if ordinal >= from { return nil }
      }

      return (ordinal, index)
    }
  }

  var steps: [Step]

  /// The moves of an edit that leaves every pin where it was.
  public static let none = PinMoves(steps: [])

  /// The ID the pin `id` has after the edit, or nil when the edit removed the pin.
  ///
  /// An ID that names no place in a file comes back as it is. A pin of another layer has such an
  /// ID, and no edit to the file moves it.
  public func newID(for id: String) -> String? {
    let parts = id.split(separator: ":")

    guard parts.count == 2, let ordinal = Int(parts[0]), let index = Int(parts[1]) else {
      return id
    }

    var place = (ordinal: ordinal, index: index)

    for step in steps {
      guard let next = step.moved(place) else { return nil }

      place = next
    }

    return "\(place.ordinal):\(place.index)"
  }

  /// The moves that undo these: from the document after the edit back to the one before it.
  public var inverse: PinMoves {
    PinMoves(steps: steps.reversed().map(\.inverse))
  }

  /// These moves, then `next`, as two edits one after the other make.
  public func then(_ next: PinMoves) -> PinMoves {
    PinMoves(steps: steps + next.steps)
  }
}
