import Foundation

/// The names the system gives its Trash folders. `.Trash` is the user's own and iCloud Drive's, and
/// `.Trashes` is every other volume's. Both the helper and uniterm look for them in a path, which
/// needs no call, and no right to look into the folder.
public enum TrashNames {
  private static let names: Set<String> = [".Trash", ".Trashes"]

  public static func holds(_ components: [String]) -> Bool {
    components.contains(where: names.contains)
  }
}
