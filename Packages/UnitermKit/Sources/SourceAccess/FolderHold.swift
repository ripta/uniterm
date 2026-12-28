import Foundation
import LookupWire

/// The rule a live run holds one of its folders to.
///
/// A part of the folder's path that was a link when the user was asked is followed wherever it
/// leads. Every other part may not be a link.
public struct FolderHold: Hashable, Sendable {
  /// The written paths that end in a link the user approved.
  public var links: Set<String>

  /// The approved folder above this one, when it was reached through a link and left the protected
  /// places below where it leads out. Nil when there is no such folder, or nothing to leave out.
  public var below: String?

  public init(links: Set<String>, below: String? = nil) {
    self.links = links
    self.below = below
  }

  /// What a run holds a folder to when the user was just shown it, or nil when it was not checked.
  public static func shown(_ found: FolderResolution?) -> FolderHold? {
    found?.links.map { FolderHold(links: Set($0.map(\.path))) }
  }

  /// Whether `folder` still leads only where `hold` may take it, by what was `found` of it and of
  /// the folder above. A folder that is not there leads nowhere else. One that could not be checked
  /// does not hold, since nothing is known of it.
  ///
  /// `protected` also refuses a folder that now lies in a protected place below where the folder
  /// above leads. Pass nil for a power that leaves nothing out.
  public static func holds(
    _ folder: String, to hold: FolderHold, found: [String: FolderResolution],
    leavingOut protected: ProtectedLocations?
  ) -> Bool {
    guard let answer = found[folder], let links = answer.links,
      links.allSatisfy({ hold.links.contains($0.path) })
    else { return false }

    guard let below = hold.below, let protected, case .real(let real, _, _, _) = answer else {
      return true
    }

    guard case .real(let target, _, _, _)? = found[below],
      let base = PathComparison.plainComponents(of: target),
      let names = PathComparison.plainComponents(of: real)
    else { return false }

    return protected.place(holding: names, strictlyInside: base) == nil
  }
}

extension PathComparison {
  /// Whether the system's names for a folder are the written ones. The data volume's folders have
  /// two spellings, and a volume that does not tell case apart may name a file in another case
  /// than it was asked for.
  public func isSamePath(_ real: [String], _ written: [String]) -> Bool {
    func unprefixed(_ names: [String]) -> [String] {
      MountPaths.unprefixed(names.map { Data($0.utf8) }).map { String(decoding: $0, as: UTF8.self) }
    }

    let real = unprefixed(real)
    let written = unprefixed(written)

    return real.count == written.count && isInside(real, written)
  }
}
