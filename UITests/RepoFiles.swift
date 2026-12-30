import Foundation

/// The one way a UI test reaches a file of the repo.
///
/// CI chooses which UI classes a change runs, and it reads the paths passed here from the source. So
/// each path is a literal relative to the repo root, and a change to the file it names runs the classes
/// that reach the declaration. `make check` fails when a test builds a repo path any other way.
///
/// The package tests have their own copy of this helper, since this bundle links no package product.
enum RepoFile {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()

  /// One file.
  static func file(_ path: StaticString) -> URL {
    root.appendingPathComponent("\(path)", isDirectory: false)
  }
}
