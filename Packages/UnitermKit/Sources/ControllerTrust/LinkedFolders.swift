import ControllerPackage
import SourceAccess

/// What an approval, and a run it admits, record of the folders a permission names.
extension ControllerPermission {
  /// The folders whose links an approval records, as they are written: a read scope's, a host
  /// launch's, and an input file's.
  public var linkedFolders: [String] {
    switch kind {
    case .pathRead(let scope): scope.directories
    case .hostLaunch(let scope): [scope.directory]
    case .inputFolder(let scope): [scope.folder]
    default: []
    }
  }

  /// True for a power that leaves out the protected places a folder holds, so that a folder below
  /// an approved link can fall outside it by where the link leads. A launched program holds its
  /// own grants, and leaves nothing out.
  var leavesOutProtectedPlaces: Bool {
    switch kind {
    case .pathRead, .inputFolder: true
    default: false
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

    case .inputFolder(var scope):
      scope.approvedLinks = links[scope.folder]

      return ControllerPermission(.inputFolder(scope), edition: edition)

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

    case .inputFolder(var scope):
      scope.followed = followed[scope.folder]

      return ControllerPermission(.inputFolder(scope), edition: edition)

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
      guard held.edition == edition else { return nil }

      switch (kind, held.kind) {
      case (.hostLaunch, .hostLaunch(let own)):
        return own.directory == folder ? own.approvedLinks : nil

      case (.inputFolder, .inputFolder(let own)):
        return own.folder == folder ? own.approvedLinks : nil

      default:
        return nil
      }
    }

    let part = PathComparison.plainComponents(of: unreached)

    return records.reduce(into: Set<String>()) { links, record in
      links.formUnion(
        record.filter { link in
          guard let part, let names = PathComparison.plainComponents(of: link) else { return false }

          return PathComparison.exact.isInside(names, part)
        })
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

    case .inputFolder(var scope):
      scope.approvedLinks?.formUnion(kept[scope.folder] ?? [])

      return ControllerPermission(.inputFolder(scope), edition: edition)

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

  /// The permissions in `grant` that the approval reaches by where an approved folder leads, and
  /// not by how it was written. A check of the written paths alone calls these uncovered.
  public var reachedByRealPath: Set<ControllerPermission> = []

  /// The folders needed looked up to judge `requested` against `approved`: each one asked for, and
  /// each approved folder above one that was reached through a link. When nothing holds a folder as
  /// written through a link, the folders approved through links are needed too, since one may lead
  /// to it. `drivers` says that the request is a driver's.
  public static func folders(
    of requested: Set<ControllerPermission>, approvedBy approved: Set<ControllerPermission>,
    protected: ProtectedLocations = .current, drivers: Bool = false
  ) -> Set<String> {
    var wanted: Set<String> = []

    for permission in requested {
      for folder in permission.linkedFolders {
        wanted.insert(folder)

        let linked = holders(of: folder, for: permission, in: approved, protected: protected)
          .filter { $0.links?.isEmpty == false }

        wanted.formUnion(linked.map(\.folder))

        if linked.isEmpty, reachesByRealPath(permission, drivers: drivers) {
          wanted.formUnion(
            approvedFolders(for: permission, in: approved, protected: protected)
              .filter { $0.links?.isEmpty == false }.map(\.folder))
        }
      }
    }

    return wanted
  }

  /// Whether an approval may reach a folder of `permission` by where an approved folder leads. An
  /// input file is read by where its folder is, and a driver starts in a folder's real path and
  /// names real paths.
  private static func reachesByRealPath(_ permission: ControllerPermission, drivers: Bool) -> Bool {
    switch permission.kind {
    case .inputFolder: true
    case .pathRead: drivers
    default: false
    }
  }

  /// Judges the folders of `requested`. A permission with a folder that nothing in `approved` holds
  /// as written is uncovered, with no reason for that folder. Each folder is judged by itself, since
  /// one permission holds many. `found` holds what was looked up of the `folders`. `places` is the
  /// protected places with the home folder's links resolved, or nil when home could not be checked.
  public static func of(
    _ requested: Set<ControllerPermission>, approvedBy approved: Set<ControllerPermission>,
    found: [String: FolderResolution], places: ProtectedLocations?,
    protected: ProtectedLocations = .current, drivers: Bool = false
  ) -> FolderCoverage {
    var coverage = FolderCoverage()

    for permission in requested {
      var followed: [String: FolderHold] = [:]
      var isReached = true
      var byRealPath = false

      for folder in permission.linkedFolders {
        let holders = holders(of: folder, for: permission, in: approved, protected: protected)
        let leavesOut = permission.leavesOutProtectedPlaces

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

        if reachesByRealPath(permission, drivers: drivers),
          isInApprovedPlace(
            folder, for: permission, approved: approved, found: found, places: places,
            protected: protected)
        {
          // The run is held to the real folder, so a link that comes to stand on its path is
          // not followed.
          followed[folder] = FolderHold(links: [])
          byRealPath = true

          continue
        }

        isReached = false

        if let nearest = most.first {
          coverage.reasons.formUnion(
            reasons(
              for: folder, held: nearest, found: found, leavesOut: leavesOut, places: places))
        } else if reachesByRealPath(permission, drivers: drivers),
          savedBeforeLinks(
            folder, for: permission, approved: approved, found: found, protected: protected)
        {
          coverage.reasons.insert(.unrecorded)
        }
      }

      if isReached {
        let held = permission.following(followed)

        coverage.grant.insert(held)

        if byRealPath { coverage.reachedByRealPath.insert(permission) }
      } else {
        coverage.uncovered.append(permission)
      }
    }

    coverage.uncovered.sort()

    return coverage
  }

  /// Whether `folder`, whose path holds no link, lies inside where an approved folder leads now,
  /// outside the protected places. The approved folder's own path must hold no link that its
  /// approval does not record.
  private static func isInApprovedPlace(
    _ folder: String, for wanted: ControllerPermission, approved: Set<ControllerPermission>,
    found: [String: FolderResolution], places: ProtectedLocations?, protected: ProtectedLocations
  ) -> Bool {
    guard let places, case .real(let real, _, _, let links)? = found[folder], links == [],
      let names = PathComparison.plainComponents(of: real),
      let written = PathComparison.plainComponents(of: folder)
    else { return false }

    return approvedFolders(for: wanted, in: approved, protected: protected).contains { holder in
      guard let links = holder.links,
        FolderHold.holds(
          holder.folder, to: FolderHold(links: links), found: found, leavingOut: nil),
        let target = found[holder.folder]?.realPath,
        let base = PathComparison.plainComponents(of: target),
        PathComparison.exact.isInside(names, base)
      else { return false }

      return places.place(holding: names, strictlyInside: base) == nil
        && places.place(holding: written, strictlyInside: base) == nil
    }
  }

  /// Whether an approval saved before links were recorded holds where `folder` leads. Such an
  /// approval names real paths, so a folder written through a link is not held as written.
  private static func savedBeforeLinks(
    _ folder: String, for wanted: ControllerPermission, approved: Set<ControllerPermission>,
    found: [String: FolderResolution], protected: ProtectedLocations
  ) -> Bool {
    var real = found[folder]?.realPath

    if case .inputFolder(let scope) = wanted.kind { real = scope.canonical ?? real }

    guard let real, let names = PathComparison.plainComponents(of: real) else { return false }

    return approvedFolders(for: wanted, in: approved, protected: protected).contains { holder in
      guard holder.links == nil, let base = PathComparison.plainComponents(of: holder.folder)
      else { return false }

      return PathComparison.exact.isInside(names, base)
        && protected.place(holding: names, strictlyInside: base) == nil
    }
  }

  /// Every folder an approval of the kind of `wanted` names, each with what was recorded of it. An
  /// input folder with a name this build does not know among its exclusions covers nothing.
  private static func approvedFolders(
    for wanted: ControllerPermission, in approved: Set<ControllerPermission>,
    protected: ProtectedLocations
  ) -> [(folder: String, links: Set<String>?)] {
    approved.sorted().flatMap { held -> [(folder: String, links: Set<String>?)] in
      guard held.edition == wanted.edition else { return [] }

      switch (wanted.kind, held.kind) {
      case (.pathRead, .pathRead(let scope)):
        return scope.directories.map { ($0, scope.approvedLinks[$0]) }

      case (.inputFolder, .inputFolder(let scope)) where scope.isKnown(by: protected):
        return [(scope.folder, scope.approvedLinks)]

      default:
        return []
      }
    }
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
      let approved = PathComparison.plainComponents(of: holder.folder)

      return new.map { link in
        var isBelow = false

        if let approved, let names = PathComparison.plainComponents(of: link.path) {
          isBelow = names.count > approved.count && PathComparison.exact.isInside(names, approved)
        }

        return .linked(folder: folder, link: link, before: isBelow ? .unrecorded : .real)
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

      case (.inputFolder(let asked), .inputFolder(let scope)):
        // The links are recorded by their spelling, so an approval that holds some is matched
        // letter for letter.
        guard folder == asked.folder,
          InputFolder.isCovered(
            asked, by: scope, protected: protected,
            comparison: scope.approvedLinks?.isEmpty == false ? .exact : nil)
        else { continue }

        holders.append((scope.folder, scope.approvedLinks))

      default:
        continue
      }
    }

    return holders
  }
}
