import AtomicFile
import BrowserModel
import Darwin
import Foundation

/// The catalog's files, and the only code that touches them. Every call is a file operation, so
/// each runs on this actor and never on the main thread.
///
/// A write goes through `AtomicFile`, so a crash leaves the old file or the new one. The source
/// bytes are written before the catalog names them, and a source is removed only after the catalog
/// stops naming it, so a crash in between leaves a file nothing names and never a name with no file.
///
/// A write reads the file again under a lock, and applies one change to what it read. The catalog
/// in memory is a snapshot from launch, so a write that replaced the file from it would erase what
/// another build added since.
actor ContentBlockingStorage {
  let directory: URL

  init(directory: URL) {
    self.directory = directory
  }

  nonisolated var catalogFile: URL { directory.appending(path: "catalog.json") }
  nonisolated var sourceFolder: URL {
    directory.appending(path: "Sources", directoryHint: .isDirectory)
  }

  /// Where WebKit keeps the compiled lists. The browser's own store, so the lists never mix with
  /// another viewer's.
  nonisolated var compiledFolder: URL {
    directory.appending(path: "Compiled", directoryHint: .isDirectory)
  }

  func readCatalog() throws(ContentBlockingError) -> Data? {
    try Self.readBounded(catalogFile, maxBytes: ContentBlockingBounds.maxCatalogBytes)
  }

  func readSource(_ source: ContentBlockingSource) throws(ContentBlockingError) -> Data {
    let url = sourceFolder.appending(path: source.sourceFileName)

    guard let data = try Self.readBounded(url, maxBytes: ContentBlockingBounds.maxListBytes) else {
      throw .unreadable("the saved copy of \(source.name) is missing")
    }

    return data
  }

  /// One change to the catalog. A change is applied to the file as it is when the lock is held, so
  /// another instance's entries survive it.
  enum Change: Sendable {
    case add(
      ContentBlockingSource, data: Data,
      reserve: ContentBlockingCatalogDocument.Reserve = .none)
    case remove(UUID)
  }

  nonisolated var lockFile: URL { directory.appending(path: "catalog.lock") }

  /// Applies `change` to the catalog file as another instance may have left it. It takes an
  /// exclusive lock, reads the file again, applies the one change, and writes the result, so two
  /// builds that run at once never overwrite each other's entries. A source's bytes are written
  /// before the catalog names them.
  ///
  /// The wait for the lock is bounded and never blocks a thread. A catalog that a newer build wrote
  /// is refused, and so is one that no longer reads.
  func apply(_ change: Change) async throws(ContentBlockingError) {
    do {
      try FileManager.default.createDirectory(
        at: sourceFolder, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch {
      throw .writeFailed(String(describing: error))
    }

    let descriptor = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)

    guard descriptor >= 0 else {
      throw .writeFailed("cannot open the catalog lock: \(String(cString: strerror(errno)))")
    }

    defer { close(descriptor) }

    var attempts = 0

    while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK || errno == EINTR, attempts < Self.lockAttempts else {
        throw .writeFailed("another uniterm is changing the catalog")
      }

      attempts += 1

      try? await Task.sleep(for: .milliseconds(50))
    }

    defer { flock(descriptor, LOCK_UN) }

    try applyLocked(change)
  }

  private static let lockAttempts = 100

  private func applyLocked(_ change: Change) throws(ContentBlockingError) {
    var document = ContentBlockingCatalogDocument()

    if let current = try Self.readBounded(
      catalogFile, maxBytes: ContentBlockingBounds.maxCatalogBytes)
    {
      switch ContentBlockingCatalogDocument.parse(current) {
      case .document(let found): document = found
      case .newer: throw .storedByNewerBuild
      case .unreadable: throw .unreadable("the saved catalog changed and cannot be read")
      }
    }

    do {
      switch change {
      case .add(let source, let data, let reserve):
        guard !document.sources.contains(where: { $0.id == source.id }) else { return }

        try document.checkRoom(adding: data.count, reserve: reserve)

        try AtomicFile.write(data, to: sourceFolder.appending(path: source.sourceFileName))

        document.items.append(.source(source))

      case .remove(let id):
        guard
          let index = document.items.firstIndex(where: {
            if case .source(let source) = $0 { return source.id == id }

            return false
          })
        else { return }

        document.items.remove(at: index)
      }

      try AtomicFile.write(document.encoded(), to: catalogFile)
    } catch let error as ContentBlockingError {
      throw error
    } catch {
      throw .writeFailed(String(describing: error))
    }
  }

  func removeSource(named name: String) {
    try? FileManager.default.removeItem(at: sourceFolder.appending(path: name))
  }

  /// Moves a catalog file this build cannot read out of the way, so the next write does not
  /// replace what it holds. The file stays on disk, named for the time it was set aside.
  func setCatalogAside(at stamp: Int) {
    let aside = directory.appending(path: "catalog.unreadable-\(stamp).json")

    try? FileManager.default.moveItem(at: catalogFile, to: aside)
  }

  /// Reads at most one byte past `maxBytes`, so a huge file is refused without being read. It
  /// reads a regular file only, and never waits on a FIFO or a device in a file's place. A
  /// missing file answers nil.
  static func readBounded(_ url: URL, maxBytes: Int) throws(ContentBlockingError) -> Data? {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)

    guard descriptor >= 0 else {
      if errno == ENOENT { return nil }

      throw .unreadable("\(url.lastPathComponent): \(String(cString: strerror(errno)))")
    }

    defer { close(descriptor) }

    var info = stat()

    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw .unreadable("\(url.lastPathComponent) is not a regular file")
    }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    while data.count <= maxBytes {
      let count = Darwin.read(descriptor, &buffer, buffer.count)

      if count < 0, errno == EINTR { continue }

      guard count >= 0 else {
        throw .unreadable("\(url.lastPathComponent): \(String(cString: strerror(errno)))")
      }

      if count == 0 { break }

      data.append(contentsOf: buffer[0..<count])
    }

    guard data.count <= maxBytes else { throw .tooLarge(bytes: data.count) }

    return data
  }
}
