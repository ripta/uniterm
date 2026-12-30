import Foundation

/// The places macOS guards with a privacy prompt or a mount, and that a read scope never covers
/// by containing them. This is the one list. A scope names a protected location to cover it.
///
/// A scope of `~` reaches everything under it except these. A request for `~/Documents/x` is not
/// covered by an approved `~`, so it asks. Nothing outside a scope is ever opened, so a path that
/// only a protected location holds cannot raise a prompt under uniterm's name.
public struct ProtectedLocations: Sendable, Equatable {
  /// One protected place and how a person calls it.
  public struct Entry: Sendable, Equatable {
    /// What a stored approval records to say the place was left out. It is lowercase letters,
    /// digits, and `-`. A name is never reused, and an entry whose extent changes takes a new one,
    /// so a recorded name never stands for more than the sheet showed. The list's test pins each
    /// name to its extent.
    public let name: String

    /// The absolute path, or nil for a place found by name, such as a Photos library.
    public let path: String?
    public let label: String
  }

  /// The name of the Photos library entry, which a path does not find.
  public static let photosLibraryName = "photos-library"

  /// The suffix of a Photos library package, wherever it sits.
  public static let photosLibrarySuffix = ".photoslibrary"

  public private(set) var home: String
  public private(set) var entries: [Entry]

  /// The protected places under `home`, and the volumes and mount points outside it. `/net` and
  /// `/home` are automount points, which `/Network` and `/Volumes` stand beside.
  public init(home: String) {
    self.home = home

    entries = [
      Entry(name: "documents", path: home + "/Documents", label: "Documents"),
      Entry(name: "desktop", path: home + "/Desktop", label: "Desktop"),
      Entry(name: "downloads", path: home + "/Downloads", label: "Downloads"),
      Entry(name: "icloud-drive", path: home + "/Library/Mobile Documents", label: "iCloud Drive"),
      Entry(
        name: "containers", path: home + "/Library/Containers", label: "other apps' containers"),
      Entry(
        name: "group-containers", path: home + "/Library/Group Containers",
        label: "other apps' containers"),
      Entry(name: "volumes", path: "/Volumes", label: "removable and network volumes"),
      Entry(name: "network", path: "/Network", label: "removable and network volumes"),
      Entry(name: "net", path: "/net", label: "removable and network volumes"),
      Entry(name: "home-automount", path: "/home", label: "removable and network volumes"),
      Entry(name: Self.photosLibraryName, path: nil, label: "the Photos library"),
    ]
  }

  /// The same places, and the places under the home folder with its links resolved. A walk works
  /// with resolved paths, so a home folder reached through a link must be named in both forms.
  public func resolvingLinks() -> ProtectedLocations {
    guard let resolved = RealPath.of(home).value else { return self }

    return adding(resolvedHome: resolved)
  }

  /// The same places, and those under `resolved`, which is where the home folder leads. A caller
  /// that asked a lookup helper where that is passes it here, and reads no disk.
  package func adding(resolvedHome resolved: String) -> ProtectedLocations {
    guard resolved != home else { return self }

    var result = ProtectedLocations(home: resolved)

    result.home = home

    // Every place lies inside the root, so a home that leads there adds none.
    let folder = PathComparison.plainComponents(of: resolved) ?? []
    let below = result.entries.filter { entry in
      guard !folder.isEmpty, let names = entry.path.flatMap(PathComparison.plainComponents(of:))
      else { return false }

      return names.count > folder.count && PathComparison.exact.isInside(names, folder)
    }

    result.entries = entries + below

    return result
  }

  /// The places of the current user.
  public static var current: ProtectedLocations {
    ProtectedLocations(home: NSHomeDirectory())
  }

  /// The shortest protected place that holds `path`, as the names leading to it, when that place
  /// lies strictly inside `directory`. A scope directory leaves such a place out. A place that is
  /// `directory` or holds it is not strictly inside, so a scope naming a protected place covers
  /// it.
  public func place(
    holding path: [String], strictlyInside directory: [String]
  ) -> [String]? {
    // The fold is applied whatever the volume's own rule. A case-sensitive scope volume can still
    // hold a name that another volume, or a later rename, would equate with a protected place.
    let folding = PathComparison.alwaysFolding

    guard path.count > directory.count, folding.isInside(path, directory) else { return nil }

    var shortest: [String]?

    for entry in entries {
      guard let text = entry.path, let names = PathComparison.plainComponents(of: text),
        names.count > directory.count, folding.isInside(names, directory),
        folding.isInside(path, names)
      else { continue }

      if names.count < (shortest?.count ?? Int.max) { shortest = names }
    }

    for index in directory.count..<path.count {
      guard PathComparison.folded(path[index]).hasSuffix(Self.photosLibrarySuffix) else {
        continue
      }

      let names = Array(path[0...index])

      if names.count < (shortest?.count ?? Int.max) { shortest = names }

      break
    }

    return shortest
  }

  /// The names of every place the build lists. A recorded name outside this set is one that this
  /// build does not know.
  public var knownNames: Set<String> { Set(entries.map(\.name)) }

  /// The names of the protected places a scope on `directory` leaves out: each path place strictly
  /// inside it, and the Photos library, which can sit anywhere below a folder. These are what a
  /// remembered folder records, so a later build can tell that it would cover more than the sheet
  /// showed.
  public func names(strictlyInside directory: [String]) -> [String] {
    var found = Set<String>()

    for entry in entries {
      guard let text = entry.path else {
        found.insert(entry.name)

        continue
      }

      guard let names = PathComparison.plainComponents(of: text), names.count > directory.count,
        PathComparison.alwaysFolding.isInside(names, directory)
      else { continue }

      found.insert(entry.name)
    }

    return found.sorted()
  }

  /// Every protected place a scope directory lies in or names, by label. These are the places the
  /// directory covers by being one of them, or by sitting inside one.
  public func labels(lyingIn directory: [String], using comparison: PathComparison) -> [String] {
    var found: [String] = []

    for entry in entries {
      guard let text = entry.path, let names = PathComparison.plainComponents(of: text),
        comparison.isInside(directory, names)
      else { continue }

      found.append(entry.label)
    }

    if directory.contains(where: { PathComparison.folded($0).hasSuffix(Self.photosLibrarySuffix) })
    {
      found.append("the Photos library")
    }

    return found
  }

  /// Every protected place a scope directory contains and so leaves out, by label.
  public func labels(leftOutOf directory: [String], using comparison: PathComparison) -> [String] {
    var found: [String] = []

    for entry in entries {
      guard let text = entry.path, let names = PathComparison.plainComponents(of: text),
        names.count > directory.count, comparison.isInside(names, directory)
      else { continue }

      found.append(entry.label)
    }

    // A Photos library is a package that usually sits in Pictures, and it can sit anywhere below a
    // folder. A folder that holds Pictures is where one is likely to be left out.
    if let pictures = PathComparison.plainComponents(of: home + "/Pictures"),
      comparison.isInside(pictures, directory)
    {
      found.append("the Photos library")
    }

    return found
  }
}
