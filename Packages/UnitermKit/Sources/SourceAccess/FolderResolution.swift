/// Where a folder leads, as whatever looks folders up found it.
///
/// An approval is judged by real paths. A folder that could not be checked, or whose real path is
/// not text, was not judged, and its written path must never stand in for a real one in a grant or in
/// a remembered approval.
///
/// A folder that is gone or refused was checked, and there is nothing to judge. A caller may keep such
/// a folder as written, as a live run's read folders do.
public enum FolderResolution: Sendable, Equatable {
  /// What is there, with every link followed, how its volume tells names apart, and which parts
  /// of the written path were links.
  ///
  /// `links` is nil when the lookup did not look for them, so nothing that judges links takes such
  /// an answer for one with none.
  case real(path: String, comparison: PathComparison, isFolder: Bool, links: [LinkPart]? = [])

  /// The file system says that nothing is there, or refuses the path, no part of the path is a
  /// link, and no part went unseen.
  case gone

  /// Nothing is at the end of the path, or it is refused, and some part is a link or some part was
  /// not reached. `unreached` is the written path of the first part that nothing was seen at, or nil
  /// when something stood at every part.
  case missing(links: [LinkPart], unreached: String? = nil)

  /// Something is there, and its real path is not valid UTF-8, so no text names it.
  case notUTF8

  /// It could not be checked, so nothing may be concluded. The text says why, and names no path.
  case unchecked(String)

  /// It could not be checked, because a link on its path could not be followed. Every part up to
  /// that link was seen. `links` holds the links among them, with that one last and no target.
  /// It is unchecked in every way but one: an approval of that link still admits a run.
  case unfollowed(String, links: [LinkPart])

  /// What each folder leads to, by the folder as written. Every folder is asked at once, so one
  /// on a drive that does not answer delays no question about another.
  public static func of(
    _ folders: some Sequence<String>, using resolve: @escaping FolderResolving
  ) async -> [String: FolderResolution] {
    await withTaskGroup(of: (String, FolderResolution).self) { group in
      for folder in Set(folders) {
        group.addTask { (folder, await resolve(folder)) }
      }

      var found: [String: FolderResolution] = [:]

      for await (folder, resolution) in group { found[folder] = resolution }

      return found
    }
  }

  /// The real path, when there is one.
  public var realPath: String? {
    if case .real(let path, _, _, _) = self { path } else { nil }
  }

  /// The parts of the written path that are links, or nil when it was not checked.
  public var links: [LinkPart]? {
    switch self {
    case .real(_, _, _, let links): links
    case .missing(let links, _): links
    case .gone: []
    case .notUTF8, .unchecked, .unfollowed: nil
    }
  }

  /// The written path of the first part that nothing was seen at, when the walk stopped early.
  public var unreached: String? {
    if case .missing(_, let unreached) = self { unreached } else { nil }
  }

  /// True when nothing is known of where the folder leads.
  public var isUnchecked: Bool {
    switch self {
    case .real, .gone, .missing: false
    case .notUTF8, .unchecked, .unfollowed: true
    }
  }

  public static let notUTF8Reason = "Its real path is not valid UTF-8."

  public static let notConnectedReason = "Nothing here can look folders up."
}

/// Looks up where one folder leads, without holding up the caller's thread. A cancelled caller
/// withdraws the lookup.
public typealias FolderResolving = @Sendable (String) async -> FolderResolution

/// Where a list of folders leads.
public struct ResolvedFolders: Sendable, Equatable {
  /// The real path of each folder that has one, by the folder as written.
  public var real: [String: String] = [:]

  /// Why each folder that could not be checked was not, by the folder as written.
  public var unchecked: [String: String] = [:]

  public init() {}

  public init(_ found: [String: FolderResolution]) {
    for (folder, resolution) in found {
      switch resolution {
      case .real(let path, _, _, _): real[folder] = path
      case .gone, .missing: break
      case .notUTF8: unchecked[folder] = FolderResolution.notUTF8Reason
      case .unchecked(let reason), .unfollowed(let reason, _): unchecked[folder] = reason
      }
    }
  }

  public static func of(
    _ folders: some Sequence<String>, using resolve: @escaping FolderResolving
  ) async -> ResolvedFolders {
    ResolvedFolders(await FolderResolution.of(folders, using: resolve))
  }
}

extension ProtectedLocations {
  /// The places, with those under where the home folder leads. Nil when the home folder could not
  /// be checked, since a protected place under its real path would then go unnoticed.
  public func looked(using resolve: FolderResolving) async -> ProtectedLocations? {
    let found = await resolve(home)

    guard !found.isUnchecked else { return nil }

    return found.realPath.map { adding(resolvedHome: $0) } ?? self
  }
}
