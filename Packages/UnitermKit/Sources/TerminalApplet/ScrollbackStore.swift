import Foundation
import os

/// Keeps terminal tabs' scrollback from a quit to the next launch.
///
/// Each tab's text is one file, named by an ID that the tab's description holds. A restore reads
/// the file and deletes it, so the text is on disk only between a quit and the launch after it.
/// The folder and the files are private to the user.
public struct ScrollbackStore: Sendable {
  public let directory: URL

  /// A file this old was left by a quit whose layout never came back, such as one set aside.
  static let staleAge: TimeInterval = 30 * 24 * 60 * 60

  /// How many times the store listed its folder for stale files. A test reads it to show a quit
  /// lists the folder once, however many tabs it saves.
  final class Sweeps: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)

    var value: Int { count.withLock { $0 } }

    func note() { count.withLock { $0 += 1 } }
  }

  let sweeps = Sweeps()

  public init(directory: URL) {
    self.directory = directory
  }

  /// Writes one tab's text and returns its ID. It also deletes stale files. A caller with several
  /// texts to save takes a `writer()`, so the folder is set up and swept once for all of them.
  public func write(_ text: String) throws -> String {
    try writer().write(text)
  }

  /// A writer for the texts of one save, such as one quit.
  public func writer() -> Writer {
    Writer(store: self)
  }

  /// Writes the texts of one save. Its first write makes the folder private and deletes stale
  /// files. Later writes only add their file, so a save of many tabs lists the folder once. A
  /// writer that is never asked to write touches nothing.
  ///
  /// Each text is at most `ScrollbackText.limit` bytes when it comes from a session, so each write
  /// has a known size.
  public final class Writer {
    private let store: ScrollbackStore
    private var isReady = false

    fileprivate init(store: ScrollbackStore) {
      self.store = store
    }

    /// Writes one text and returns its ID.
    public func write(_ text: String) throws -> String {
      if !isReady {
        try store.prepareFolder()
        isReady = true
      }

      let id = UUID().uuidString
      let file = store.url(for: id)

      try Data(text.utf8).write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

      return id
    }
  }

  private func prepareFolder() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

    removeStaleFiles()
  }

  /// Reads the text with this ID and leaves its file in place. Nil when the ID is not one this
  /// store makes, or the file is gone. An ID comes from a layout file, so it never names a path.
  ///
  /// A restore step reads with this, since a step must have no effect but the read.
  public func peek(_ id: String) -> String? {
    guard UUID(uuidString: id)?.uuidString == id else { return nil }

    guard let data = try? Data(contentsOf: url(for: id)) else { return nil }

    return String(decoding: data, as: UTF8.self)
  }

  /// Reads the text with this ID and deletes its file. Nil when the ID is not one this store makes,
  /// or the file is gone.
  public func take(_ id: String) -> String? {
    defer { remove(id) }

    return peek(id)
  }

  /// Deletes the file with this ID, if there is one.
  public func remove(_ id: String) {
    guard UUID(uuidString: id)?.uuidString == id else { return }

    try? FileManager.default.removeItem(at: url(for: id))
  }

  func removeStaleFiles(now: Date = Date()) {
    sweeps.note()

    let manager = FileManager.default
    let names = (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []

    for name in names where name.hasSuffix(".txt") {
      let file = directory.appending(path: name)
      let modified = (try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date

      if let modified, now.timeIntervalSince(modified) > Self.staleAge {
        try? manager.removeItem(at: file)
      }
    }
  }

  fileprivate func url(for id: String) -> URL {
    directory.appending(path: "\(id).txt")
  }
}
