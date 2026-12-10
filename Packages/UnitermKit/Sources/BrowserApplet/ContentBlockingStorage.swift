import AtomicFile
import BrowserModel
import Darwin
import Foundation
import ListWire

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
      ContentBlockingSource, data: Data, companions: [Companion] = [],
      reserve: ContentBlockingCatalogDocument.Reserve = .none)
    case remove(UUID)

    /// A new subscription. A second one for the same address is refused.
    case subscribe(
      ContentBlockingSource, data: Data, companions: [Companion] = [],
      reserve: ContentBlockingCatalogDocument.Reserve = .none)

    /// A replacement for the accepted version `expecting` names. It never adds a removed
    /// subscription back, and it never replaces a version it did not expect. For a source made
    /// from filter text, `expectingText` names the accepted text too, so a replacement made from
    /// a text that another change has since replaced is refused.
    case replace(
      ContentBlockingSource, data: Data, companions: [Companion] = [], expecting: String,
      expectingText: String? = nil, reserve: ContentBlockingCatalogDocument.Reserve = .none)

    /// The fields of one attempt. The validators apply only to the version `expecting` names.
    case note(UUID, expecting: String, Note)
  }

  /// A file written beside the source's rules: the filter text and the report of its conversion.
  struct Companion: Equatable, Sendable {
    let name: String
    let data: Data
  }

  /// What a change did. `gone` and `superseded` wrote nothing.
  enum Applied: Equatable, Sendable {
    case applied
    case gone
    case superseded
    case duplicate
  }

  /// How an attempt changes a subscription's record. The record's source bytes, hash, and counts
  /// never change here.
  struct Note: Equatable, Sendable {
    enum ErrorChange: Equatable, Sendable {
      case keep
      case set(String)
      case clear
    }

    enum ConversionChange: Equatable, Sendable {
      case keep

      /// A text was refused or failed to convert. The accepted text stays.
      case problem(String, attempted: Int)

      /// The accepted text was confirmed or replaced, so no problem stays.
      case clear(attempted: Int)
    }

    var checked: Int?
    var failures: Int
    var retry: Int?
    var error: ErrorChange = .keep
    var updated: Int?
    var validators: SubscriptionValidators?

    /// How the attempt changes the conversion record of a source made from filter text.
    var conversion: ConversionChange = .keep

    func applied(to subscription: ContentBlockingSubscription, matches: Bool)
      -> ContentBlockingSubscription
    {
      var result = subscription

      result.checked = checked
      result.failures = failures
      result.retry = retry

      switch error {
      case .keep: break
      case .set(let message): result.error = message
      case .clear: result.error = nil
      }

      if let updated { result.updated = updated }

      if matches, let validators {
        result.etag = validators.etag
        result.modified = validators.modified
      }

      return result
    }

    func applied(to conversion: ContentBlockingConversion?, matches: Bool)
      -> ContentBlockingConversion?
    {
      guard var result = conversion, matches else { return conversion }

      switch self.conversion {
      case .keep:
        break

      case .problem(let message, let attempted):
        result.problem = message
        result.attempted = attempted

      case .clear(let attempted):
        result.problem = nil
        result.attempted = attempted
      }

      return result
    }
  }

  nonisolated var lockFile: URL { directory.appending(path: "catalog.lock") }

  /// Applies `change` to the catalog file as another instance may have left it. It takes an
  /// exclusive lock, reads the file again, applies the one change, and writes the result, so two
  /// builds that run at once never overwrite each other's entries. A source's bytes are written
  /// before the catalog names them.
  ///
  /// The wait for the lock is bounded and never blocks a thread. A catalog that a newer build wrote
  /// is refused, and so is one that no longer reads.
  @discardableResult
  func apply(_ change: Change) async throws(ContentBlockingError) -> Applied {
    try await locked { () throws(ContentBlockingError) -> Applied in try self.applyLocked(change) }
  }

  /// Removes every file in the source folder that the catalog and `keeping` do not name, and every
  /// temp file a killed write left, which `AtomicFile` marks in its name. A temp file seen here
  /// cannot belong to a write in progress. Every write to this folder happens inside `apply`, which
  /// holds the same lock as the sweep, so a write is finished or not begun when the sweep looks. A catalog
  /// that a newer build wrote, or one that does not read, is left alone. While the catalog holds
  /// an entry this build cannot read, only a file of a subscription this build knows is removed,
  /// since the unread entry may name any other.
  @discardableResult
  func sweep(keeping extra: Set<String>) async throws(ContentBlockingError) -> [String] {
    try await locked { () throws(ContentBlockingError) -> [String] in
      try self.sweepLocked(keeping: extra)
    }
  }

  private func locked<T>(
    _ body: () throws(ContentBlockingError) -> T
  ) async throws(ContentBlockingError) -> T {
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

    return try body()
  }

  private static let lockAttempts = 100

  private func currentDocument() throws(ContentBlockingError) -> ContentBlockingCatalogDocument {
    guard
      let current = try Self.readBounded(
        catalogFile, maxBytes: ContentBlockingBounds.maxCatalogBytes)
    else { return ContentBlockingCatalogDocument() }

    switch ContentBlockingCatalogDocument.parse(current) {
    case .document(let found): return found
    case .newer: throw .storedByNewerBuild
    case .unreadable: throw .unreadable("the saved catalog changed and cannot be read")
    }
  }

  /// The size of every file in the source folder that `named` does not hold.
  private func orphanBytes(excluding named: Set<String>) -> Int {
    let urls =
      (try? FileManager.default.contentsOfDirectory(
        at: sourceFolder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])) ?? []

    return urls.reduce(0) { total, url in
      guard !named.contains(url.lastPathComponent),
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
        values.isRegularFile == true
      else { return total }

      return total + (values.fileSize ?? 0)
    }
  }

  private func applyLocked(_ change: Change) throws(ContentBlockingError) -> Applied {
    var document = try currentDocument()

    func index(of id: UUID) -> Int? {
      document.items.firstIndex {
        if case .source(let source) = $0 { return source.id == id }

        return false
      }
    }

    func held(at index: Int) -> ContentBlockingSource? {
      if case .source(let source) = document.items[index] { return source }

      return nil
    }

    do {
      switch change {
      case .add(let source, let data, let companions, let reserve):
        guard !document.sources.contains(where: { $0.id == source.id }) else { return .applied }

        let named = Set(document.sources.flatMap(\.fileNames))

        try document.checkRoom(
          adding: data.count + companions.reduce(0) { $0 + $1.data.count }, reserve: reserve,
          orphanBytes: orphanBytes(excluding: named))

        try write(data, companions, for: source)

        document.items.append(.source(source))

      case .subscribe(let source, let data, let companions, let reserve):
        guard !document.sources.contains(where: { $0.id == source.id }) else { return .applied }

        guard
          !document.sources.contains(where: {
            $0.subscription != nil && $0.subscription?.url == source.subscription?.url
          })
        else { return .duplicate }

        let named = Set(document.sources.flatMap(\.fileNames))

        try document.checkRoom(
          adding: data.count + companions.reduce(0) { $0 + $1.data.count }, reserve: reserve,
          orphanBytes: orphanBytes(excluding: named.union(source.fileNames)))

        try write(data, companions, for: source)

        document.items.append(.source(source))

      case .replace(
        let source, let data, let companions, let expecting, let expectingText, let reserve):
        guard let at = index(of: source.id), let current = held(at: at) else { return .gone }

        guard current.hash == expecting, current.subscription != nil || current.conversion != nil,
          current.conversion?.textHash == expectingText
        else { return .superseded }

        let named = Set(document.sources.flatMap(\.fileNames))

        try document.checkRoom(
          adding: data.count + companions.reduce(0) { $0 + $1.data.count }, reserve: reserve,
          orphanBytes: orphanBytes(excluding: named.union(source.fileNames)), replacing: true)

        try write(data, companions, for: source)

        document.items[at] = .source(source)

      case .note(let id, let expecting, let note):
        guard let at = index(of: id), var source = held(at: at),
          source.subscription != nil || source.conversion != nil
        else { return .gone }

        if let subscription = source.subscription {
          source.subscription = note.applied(
            to: subscription, matches: source.hash == expecting)
        }

        source.conversion = note.applied(
          to: source.conversion, matches: source.hash == expecting)

        document.items[at] = .source(source)

      case .remove(let id):
        guard let at = index(of: id) else { return .applied }

        document.items.remove(at: at)
      }

      try AtomicFile.write(document.encoded(), to: catalogFile)

      return .applied
    } catch let error as ContentBlockingError {
      throw error
    } catch {
      throw .writeFailed(String(describing: error))
    }
  }

  private func write(
    _ data: Data, _ companions: [Companion], for source: ContentBlockingSource
  ) throws {
    try AtomicFile.write(data, to: sourceFolder.appending(path: source.sourceFileName))

    for companion in companions {
      try AtomicFile.write(companion.data, to: sourceFolder.appending(path: companion.name))
    }
  }

  private func sweepLocked(keeping extra: Set<String>) throws(ContentBlockingError) -> [String] {
    let document = try currentDocument()
    let named = Set(document.sources.flatMap(\.fileNames)).union(extra)

    let known = Set(
      document.sources.filter { $0.subscription != nil || $0.conversion != nil }.map {
        $0.id.uuidString.lowercased()
      })

    let urls =
      (try? FileManager.default.contentsOfDirectory(
        at: sourceFolder, includingPropertiesForKeys: [.isRegularFileKey])) ?? []

    var removed: [String] = []

    for url in urls {
      let name = url.lastPathComponent

      let owned = [".json", ".txt", ".report"].contains { name.hasSuffix($0) }

      guard owned || name.contains(AtomicFile.tempMarker), !named.contains(name),
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
      else { continue }

      if document.unreadableCount > 0, !known.contains(where: { name.hasPrefix($0) }) { continue }

      if (try? FileManager.default.removeItem(at: url)) != nil { removed.append(name) }
    }

    return removed.sorted()
  }

  func removeSource(named name: String) {
    try? FileManager.default.removeItem(at: sourceFolder.appending(path: name))
  }

  func removeFiles(of source: ContentBlockingSource) {
    for name in source.fileNames { removeSource(named: name) }
  }

  /// The filter text kept for a source made from filter text.
  func readText(_ source: ContentBlockingSource) throws(ContentBlockingError) -> Data {
    guard let name = source.textFileName,
      let data = try Self.readBounded(
        sourceFolder.appending(path: name), maxBytes: ContentBlockingBounds.maxListBytes)
    else { throw .unreadable("the saved text of \(source.name) is missing") }

    return data
  }

  /// The report of a source's conversion. A missing or unreadable report is nil, since the manager
  /// can show the source with no report.
  func readReport(_ source: ContentBlockingSource) -> Data? {
    guard let name = source.reportFileName else { return nil }

    return try? Self.readBounded(
      sourceFolder.appending(path: name), maxBytes: ListProtocol.maxReportBytes)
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
