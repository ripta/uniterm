import Darwin
import Foundation

/// The numbered copies a store keeps of a file it set aside, named `<base>.kept-N.json`. Nothing
/// here deletes a copy, and no copy ever replaces another.
///
/// Builds that pruned their copies named them `<base>.aside-N.json`, and such a build deletes all
/// but its newest five of those. It counts only names of that older form, so a copy under the new
/// name is safe from it. A store that has copies of the older form renames them under its lock,
/// before it keeps a new one.
///
/// A new copy is numbered above every index of either form, and numbering never replaces a copy.
/// So the order of the numbers is the order the copies were made, except for an older copy whose
/// rename failed and was retried later. It lands above the copies kept in between.
///
/// The caller serializes calls, under the lock it holds on the folder.
public struct KeptCopies: Sendable {
  public let directory: URL
  public let base: String

  public init(directory: URL, base: String) {
    self.directory = directory
    self.base = base
  }

  private var prefix: String { "\(base).kept-" }
  private var olderPrefix: String { "\(base).aside-" }
  private static let suffix = ".json"

  /// The copies under the new name, oldest first.
  public var files: [URL] { entries(prefix).map(\.url) }

  /// Every copy under either name, the new form first, each oldest first. Unlike `files`, it throws
  /// when the folder cannot be listed, so a caller that must see every copy never takes an empty
  /// list for none.
  public func allCopies() throws -> [URL] {
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)

    return (entries(prefix, in: names) + entries(olderPrefix, in: names)).map(\.url)
  }

  /// Moves `source` in as the newest copy and returns where it went. Throws when it cannot move,
  /// and leaves `source` where it was.
  public func keep(_ source: URL) throws(AtomicFileError) -> URL {
    let kept = try moveIn(source, from: nextIndex()).get()

    AtomicFile.syncDirectory(directory)

    return kept.url
  }

  /// Renames every copy of the older form to the new form, oldest first. A copy that cannot move
  /// stays as it is, and the caller's next call tries it again.
  public func renameOlderCopies() {
    let older = entries(olderPrefix)

    guard !older.isEmpty else { return }

    var next = nextIndex()
    var moved = false

    for entry in older {
      if case .success(let renamed) = moveIn(entry.url, from: next) {
        next = renamed.index < Int.max ? renamed.index + 1 : 1
        moved = true
      }
    }

    if moved { AtomicFile.syncDirectory(directory) }
  }

  /// The index above every copy of either form. A damaged name at the top of `Int` leaves no room
  /// above it, so the search then starts from 1 and takes the first free name.
  private func nextIndex() -> Int {
    let highest = (entries(prefix) + entries(olderPrefix)).map(\.index).max() ?? 0

    return highest < Int.max ? max(highest, 0) + 1 : 1
  }

  /// Renames `source` to the first free new-form name at or above `start`. A name that is taken is
  /// never replaced: the rename refuses it, and the next index is tried.
  private func moveIn(
    _ source: URL, from start: Int
  ) -> Result<(index: Int, url: URL), AtomicFileError> {
    var index = start

    while true {
      let target = directory.appendingPathComponent("\(prefix)\(index)\(Self.suffix)")
      let code = Self.renameExclusive(source, to: target)

      guard code == EEXIST else {
        return code == 0
          ? .success((index, target)) : .failure(AtomicFileError(path: source.path, code: code))
      }

      guard index < Int.max else {
        return .failure(AtomicFileError(path: source.path, code: EEXIST))
      }

      index += 1
    }
  }

  /// Renames `source` to `target` unless `target` exists. Returns 0, or the `errno` it failed with.
  ///
  /// A file system without `RENAME_EXCL` gets a look and then a plain rename. That is safe only
  /// because every caller holds the folder's lock, so nothing it serializes can make the name
  /// between the look and the rename.
  static func renameExclusive(_ source: URL, to target: URL) -> Int32 {
    source.withUnsafeFileSystemRepresentation { from in
      target.withUnsafeFileSystemRepresentation { to in
        guard let from, let to else { return EINVAL }

        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return 0 }

        guard errno == ENOTSUP else { return errno }

        var info = stat()

        if lstat(to, &info) == 0 { return EEXIST }

        return rename(from, to) == 0 ? 0 : errno
      }
    }
  }

  /// The names of one form in the folder, by index. A folder that cannot be listed has none.
  private func entries(_ prefix: String) -> [(index: Int, url: URL)] {
    entries(
      prefix, in: (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
  }

  /// The names of one form among `names`, by index. The rule is the one the pruning builds used:
  /// the prefix, the suffix, and an `Int` between them.
  private func entries(_ prefix: String, in names: [String]) -> [(index: Int, url: URL)] {
    names.compactMap { name in
      guard name.hasPrefix(prefix), name.hasSuffix(Self.suffix) else { return nil }

      let digits = name.dropFirst(prefix.count).dropLast(Self.suffix.count)

      guard let index = Int(digits) else { return nil }

      return (index, directory.appendingPathComponent(name))
    }.sorted { $0.index < $1.index }
  }
}
