/// Where a folder leads, as whatever looks folders up found it.
///
/// An approval is judged by real paths. A folder that could not be checked, or whose real path is
/// not text, was not judged, and its written path must never stand in for a real one in a grant or in
/// a remembered approval.
///
/// A folder that is gone or refused was checked, and there is nothing to judge. A caller may keep such
/// a folder as written, as a live run's read folders do.
public enum FolderResolution: Sendable, Equatable {
  /// What is there, with every link followed, and how its volume tells names apart.
  case real(path: String, comparison: PathComparison, isFolder: Bool)

  /// The file system says that nothing is there, or refuses the path.
  case gone

  /// Something is there, and its real path is not valid UTF-8, so no text names it.
  case notUTF8

  /// It could not be checked, so nothing may be concluded. The text says why, and names no path.
  case unchecked(String)

  /// The real path, when there is one.
  public var realPath: String? {
    if case .real(let path, _, _) = self { path } else { nil }
  }

  /// True when nothing is known of where the folder leads.
  public var isUnchecked: Bool {
    switch self {
    case .real, .gone: false
    case .notUTF8, .unchecked: true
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

  /// Asks about every folder at once, so one on a drive that does not answer delays no question
  /// about another.
  public static func of(
    _ folders: some Sequence<String>, using resolve: @escaping FolderResolving
  ) async -> ResolvedFolders {
    await withTaskGroup(of: (String, FolderResolution).self) { group in
      for folder in Set(folders) {
        group.addTask { (folder, await resolve(folder)) }
      }

      var found = ResolvedFolders()

      for await (folder, resolution) in group {
        switch resolution {
        case .real(let path, _, _): found.real[folder] = path
        case .gone: break
        case .notUTF8: found.unchecked[folder] = FolderResolution.notUTF8Reason
        case .unchecked(let reason): found.unchecked[folder] = reason
        }
      }

      return found
    }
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
