import Foundation

/// Tells whether a file is in a Trash: the user's own, a volume's, or iCloud Drive's.
public enum TrashLocation {
  /// The names the system gives its Trash folders. `.Trash` is the user's own and iCloud Drive's,
  /// and `.Trashes` is every other volume's.
  private static let names: Set<String> = [".Trash", ".Trashes"]

  /// Whether `url` is inside a Trash. It touches the disk, so callers run it off the main thread.
  ///
  /// The name is looked at first. It answers for a Trash the process may not read, and for a file
  /// that is no longer there. The system is then asked, which knows a Trash by any other name.
  public static func holds(_ url: URL) -> Bool {
    if url.pathComponents.contains(where: names.contains) { return true }

    var relationship = FileManager.URLRelationship.other

    do {
      try FileManager.default.getRelationship(
        &relationship, of: .trashDirectory, in: [], toItemAt: url)
    } catch {
      return false
    }

    return relationship == .contains
  }
}
