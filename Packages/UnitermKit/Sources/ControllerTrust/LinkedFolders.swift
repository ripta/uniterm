import ControllerPackage
import SourceAccess

/// What an approval, and a run it admits, record of the folders a permission names.
extension ControllerPermission {
  /// The folders whose links an approval records: a read scope's, and a host launch's. An input
  /// folder is compared by its real path, so it records none.
  public var linkedFolders: [String] {
    switch kind {
    case .pathRead(let scope): scope.directories
    case .hostLaunch(let scope): [scope.directory]
    default: []
    }
  }

  /// The permission as an approval keeps it, when `shown` is what the user was shown of its
  /// folders. A folder that could not be checked records nothing.
  public func recordingFolders(_ shown: [String: FolderResolution]) -> ControllerPermission {
    let links = linkedFolders.reduce(into: [String: Set<String>]()) { links, folder in
      links[folder] = shown[folder]?.links.map { Set($0.map(\.path)) }
    }

    switch kind {
    case .pathRead(let scope):
      return ControllerPermission(.pathRead(scope.approved(links: links)), edition: edition)

    case .hostLaunch(var scope):
      scope.approvedLinks = links[scope.directory]

      return ControllerPermission(.hostLaunch(scope), edition: edition)

    default:
      return self
    }
  }

  /// The permission as a run holds it, with what each folder is held to.
  public func following(_ followed: [String: FolderHold]) -> ControllerPermission {
    switch kind {
    case .pathRead(let scope):
      return ControllerPermission(.pathRead(scope.following(followed)), edition: edition)

    case .hostLaunch(var scope):
      scope.followed = followed[scope.directory]

      return ControllerPermission(.hostLaunch(scope), edition: edition)

    default:
      return self
    }
  }

  /// The permission as a run the user just allowed holds it, by what the sheet was shown with.
  /// `recorded` is what an approval saved with this answer holds. A part that the sheet's lookup
  /// never reached is held to what was recorded of it there.
  public func followingAsShown(
    _ shown: [String: FolderResolution], recorded: Set<ControllerPermission> = []
  ) -> ControllerPermission {
    following(
      linkedFolders.reduce(into: [String: FolderHold]()) { followed, folder in
        guard var hold = FolderHold.shown(shown[folder]) else { return }

        hold.links.formUnion(
          unreachedLinks(of: folder, from: shown[folder]?.unreached, in: recorded))
        followed[folder] = hold
      })
  }

  /// The parts of `folder`, at `unreached` and below, that an approval of this kind in `approved`
  /// records as links.
  private func unreachedLinks(
    of folder: String, from unreached: String?, in approved: Set<ControllerPermission>,
    protected: ProtectedLocations = .current
  ) -> Set<String> {
    guard let unreached else { return [] }

    // Only a record that covers the folder says anything of its parts: that of an approved folder
    // it lies in, or its own. A launch folder has one record, whatever the launch starts.
    var records = FolderCoverage.holders(
      of: folder, for: self, in: approved, protected: protected
    )
    .compactMap(\.links)

    records += approved.compactMap { held -> Set<String>? in
      guard held.edition == edition, case .hostLaunch = kind, case .hostLaunch(let own) = held.kind,
        own.directory == folder
      else { return nil }

      return own.approvedLinks
    }

    return records.reduce(into: Set<String>()) { links, record in
      links.formUnion(record.filter { $0 == unreached || $0.hasPrefix(unreached + "/") })
    }
  }

  /// The permission with the links that `held` records at parts its own lookup never reached.
  func keepingLinks(
    in held: Set<ControllerPermission>, unreached: [String: String], protected: ProtectedLocations
  ) -> ControllerPermission {
    let kept = linkedFolders.reduce(into: [String: Set<String>]()) { kept, folder in
      let links = unreachedLinks(
        of: folder, from: unreached[folder], in: held, protected: protected)

      if !links.isEmpty { kept[folder] = links }
    }

    guard !kept.isEmpty else { return self }

    switch kind {
    case .pathRead(let scope):
      let links = scope.approvedLinks.merging(kept) { $0.union($1) }

      return ControllerPermission(.pathRead(scope.approved(links: links)), edition: edition)

    case .hostLaunch(var scope):
      scope.approvedLinks?.formUnion(kept[scope.directory] ?? [])

      return ControllerPermission(.hostLaunch(scope), edition: edition)

    default:
      return self
    }
  }
}

/// What an approval recorded of a part of a path that is a link now.
public enum PartBefore: Hashable, Sendable, Comparable {
  /// It covered the part, and found no link there.
  case real

  /// It recorded nothing of the part, which is below the approved folder. The part may always have
  /// been a link.
  case unrecorded
}

/// Why a folder that an approval names by its path is asked about again.
public enum FolderAskedAgain: Hashable, Sendable, Comparable {
  /// The approval was saved before uniterm recorded which parts of a path were links.
  case unrecorded

  /// A part of the folder's path is a link that the approval does not record. This is the one
  /// reason that names a link and where it leads, so the sheet says it of that link no other way.
  case linked(folder: String, link: LinkPart, before: PartBefore)

  /// The folder now lies in a protected place below where an approved link leads, which the
  /// approval of the folder above it left out.
  case protectedBelow(folder: String, approved: String, to: String)

  /// The home folder could not be checked, so nothing says which places below an approved link are
  /// protected.
  case homeUnchecked(folder: String, approved: String)

  /// `path` could not be seen, so nothing says whether the approval still reaches `folder`.
  case unseen(path: String, folder: String)
}

/// Which folders of a request an approval still reaches, once the links on their paths are looked
/// at. The request is already covered as it is written. This is the second half of the check.
public struct FolderCoverage: Sendable, Equatable {
  /// The permissions the approval reaches, as a run it admits holds them.
  public var grant: Set<ControllerPermission> = []

  /// The permissions with a folder the approval does not reach.
  public var uncovered: [ControllerPermission] = []

  /// Why, for each folder an approval holds as written and does not reach.
  public var reasons: Set<FolderAskedAgain> = []

  /// The folders needed looked up to judge `requested` against `approved`: each one asked for, and
  /// each approved folder above one that was reached through a link.
  public static func folders(
    of requested: Set<ControllerPermission>, approvedBy approved: Set<ControllerPermission>,
    protected: ProtectedLocations = .current
  ) -> Set<String> {
    var wanted: Set<String> = []

    for permission in requested {
      for folder in permission.linkedFolders {
        wanted.insert(folder)

        for holder in holders(of: folder, for: permission, in: approved, protected: protected)
        where holder.links?.isEmpty == false {
          wanted.insert(holder.folder)
        }
      }
    }

    return wanted
  }

  /// Judges the folders of `requested`. A permission with a folder that nothing in `approved` holds
  /// as written is uncovered, with no reason for that folder. Each folder is judged by itself, since
  /// one permission holds many. `found` holds what was looked up of the `folders`. `places` is the
  /// protected places with the home folder's links resolved, or nil when home could not be checked.
  public static func of(
    _ requested: Set<ControllerPermission>, approvedBy approved: Set<ControllerPermission>,
    found: [String: FolderResolution], places: ProtectedLocations?,
    protected: ProtectedLocations = .current
  ) -> FolderCoverage {
    var coverage = FolderCoverage()

    for permission in requested {
      var followed: [String: FolderHold] = [:]
      var isReached = true

      for folder in permission.linkedFolders {
        let holders = holders(of: folder, for: permission, in: approved, protected: protected)
        let leavesOut = permission.kindName == "path-read"

        // The holder with the most links is tried first, so a folder two approvals hold is
        // followed as far as either says.
        let most = holders.sorted { ($0.links?.count ?? -1) > ($1.links?.count ?? -1) }
        let answer = found[folder]
        let through = most.lazy.compactMap { holder -> FolderHold? in
          guard let links = holder.links else { return nil }

          let below = leavesOut && holder.folder != folder && !links.isEmpty

          // With the home folder unchecked, nothing says which places lie below a link's target.
          if below, places == nil { return nil }

          let hold = FolderHold(links: links, below: below ? holder.folder : nil)

          // A drive that is silent behind a link asks nothing new when that link and every one
          // before it were approved. The run is held to the approval, and each open looks again,
          // the protected places below the link included.
          if case .unfollowed(_, let seen)? = answer {
            return seen.allSatisfy { links.contains($0.path) } ? hold : nil
          }

          return FolderHold.holds(folder, to: hold, found: found, leavingOut: places) ? hold : nil
        }.first

        if let through {
          followed[folder] = through

          continue
        }

        isReached = false

        if let nearest = most.first {
          coverage.reasons.formUnion(
            reasons(
              for: folder, held: nearest, found: found, leavesOut: leavesOut, places: places))
        }
      }

      if isReached {
        coverage.grant.insert(permission.following(followed))
      } else {
        coverage.uncovered.append(permission)
      }
    }

    coverage.uncovered.sort()

    return coverage
  }

  /// Why the approved folder that says the most of `folder` does not reach it.
  private static func reasons(
    for folder: String, held holder: (folder: String, links: Set<String>?),
    found: [String: FolderResolution], leavesOut: Bool, places: ProtectedLocations?
  ) -> [FolderAskedAgain] {
    guard let links = holder.links else { return [.unrecorded] }

    let unseen = FolderAskedAgain.unseen(path: folder, folder: folder)

    guard let answer = found[folder], let parts = answer.links else { return [unseen] }

    let new = parts.filter { !links.contains($0.path) }

    if !new.isEmpty {
      // The record covers the parts down to the approved folder, and nothing below it.
      let below = holder.folder == "/" ? "/" : holder.folder + "/"

      return new.map { link in
        .linked(
          folder: folder, link: link, before: link.path.hasPrefix(below) ? .unrecorded : .real)
      }
    }

    guard leavesOut, holder.folder != folder else { return [unseen] }

    guard places != nil else { return [.homeUnchecked(folder: folder, approved: holder.folder)] }

    guard case .real(let real, _, _, _) = answer else { return [unseen] }

    guard found[holder.folder]?.realPath != nil else {
      return [.unseen(path: holder.folder, folder: folder)]
    }

    return [.protectedBelow(folder: folder, approved: holder.folder, to: real)]
  }

  /// The approved folders that hold `folder` as it is written, each with what was recorded of it.
  fileprivate static func holders(
    of folder: String, for wanted: ControllerPermission, in approved: Set<ControllerPermission>,
    protected: ProtectedLocations
  ) -> [(folder: String, links: Set<String>?)] {
    var holders: [(folder: String, links: Set<String>?)] = []

    for held in approved where held.edition == wanted.edition {
      switch (wanted.kind, held.kind) {
      case (.pathRead, .pathRead(let scope)):
        guard let one = try? ReadScope(approved: [folder]) else { continue }

        for directory in scope.directories {
          guard let alone = try? ReadScope(approved: [directory]),
            one.isCovered(by: alone, protected: protected)
          else { continue }

          holders.append((directory, scope.approvedLinks[directory]))
        }

      case (.hostLaunch(let launch), .hostLaunch(let scope)):
        guard launch.executable == scope.executable, scope.allows(directory: folder),
          Set(launch.environmentKeys).isSubset(of: Set(scope.environmentKeys))
        else { continue }

        holders.append((scope.directory, scope.approvedLinks))

      default:
        continue
      }
    }

    return holders
  }
}
