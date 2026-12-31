import Foundation

/// One lock for each file this process is writing, so no other write of this process comes between
/// a write's comparison and its replacement.
///
/// A file is keyed by its folder's identity and its entry name, links followed and case folded, so
/// two spellings of one file share a lock. Folding also makes two names that differ only in case
/// share one on a volume that keeps them apart, which costs a turn and nothing else. A write stuck
/// on a mount that never answers holds only its own file's lock. An entry goes once no write holds
/// or waits for it.
///
/// Its callers block, so none may be on the main thread or on Swift's cooperative pool.
final class TargetLocks: @unchecked Sendable {
  static let shared = TargetLocks()

  struct Target: Hashable {
    var device: Int64 = 0
    var folder: UInt64 = 0
    var name: String
  }

  private final class Entry {
    let lock = NSLock()
    var users = 0
  }

  private let table = NSLock()
  private var entries: [Target: Entry] = [:]

  var count: Int { table.withLock { entries.count } }

  /// Runs `body` while no other caller runs one for the file at `url`. `waiting` is called first
  /// when another does.
  func holding<T>(_ url: URL, waiting: () -> Void, _ body: () throws -> T) rethrows -> T {
    let target = Self.target(of: url)
    let entry = table.withLock {
      let entry = entries[target] ?? Entry()

      entry.users += 1
      entries[target] = entry

      return entry
    }

    defer {
      table.withLock {
        entry.users -= 1

        if entry.users == 0 { entries[target] = nil }
      }
    }

    if !entry.lock.try() {
      waiting()
      entry.lock.lock()
    }

    defer { entry.lock.unlock() }

    return try body()
  }

  /// The file system is asked outside the table's lock, since it may never answer.
  ///
  /// The entry name comes from `url` as given, and changes only by reading a link. A name the system
  /// reports for a file being swapped can be the staged file's, which would give the writer a lock
  /// of its own.
  static func target(of url: URL) -> Target {
    let path = AtomicFile.followingLinks(
      url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path)
    let (folder, name) = AtomicFile.split(path)
    var status = stat()

    guard stat(folder, &status) == 0 else { return Target(name: folded(path)) }

    return Target(
      device: Int64(status.st_dev), folder: UInt64(status.st_ino), name: folded(name))
  }

  private static func folded(_ name: String) -> String {
    name.folding(options: .caseInsensitive, locale: nil)
  }
}
