import Foundation

/// The one way a package test reaches a file of the repo.
///
/// CI chooses which tests a change runs, and it reads the paths passed here from the source. So each
/// path is a literal relative to the repo root, and a change to the file or folder it names runs the
/// tests that declare it. A call in a test support target counts for every test target that depends on
/// that target. `make check` fails when a test builds a repo path any other way.
public enum RepoFile {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  /// One file.
  public static func file(_ path: StaticString) -> URL {
    root.appending(path: "\(path)", directoryHint: .notDirectory)
  }

  /// A folder the test lists, or reads files under. A change to any file below it counts.
  public static func folder(_ path: StaticString) -> URL {
    root.appending(path: "\(path)", directoryHint: .isDirectory)
  }

  /// Files that a build or a fetch makes, which the repo does not hold. `inputs` names what they are
  /// made from, and a change to one of those counts.
  public static func generated(_ path: StaticString, from inputs: [StaticString]) -> URL {
    root.appending(path: "\(path)")
  }
}
