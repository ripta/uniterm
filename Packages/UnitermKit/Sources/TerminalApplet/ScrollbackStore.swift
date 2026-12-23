import Foundation
import TerminalSurface
import os

/// Keeps terminal tabs' scrollback from a quit to the next launch.
///
/// Each tab's text is one file, named by an ID that the tab's description holds. A tab with command
/// marks has a second file under the same ID, `<ID>.marks.txt`, whose name the stale sweep of older
/// builds also covers. A restore reads the files and deletes them, so the text is on disk only
/// between a quit and the launch after it. The folder and the files are private to the user.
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

  private static let log = Logger(subsystem: "dev.uniterm.app", category: "terminal")

  /// Names each file a writer makes. A test sets it to know the name.
  var makeID: @Sendable () -> String = { UUID().uuidString }

  public init(directory: URL) {
    self.directory = directory
  }

  /// Writes one tab's scrollback and returns its ID. It also deletes stale files. A caller with
  /// several to save takes a `writer()`, so the folder is set up and swept once for all of them.
  public func write(_ scrollback: TerminalScrollback) throws -> String {
    try writer().write(scrollback)
  }

  /// A writer for the texts of one save, such as one quit.
  public func writer() -> Writer {
    Writer(store: self)
  }

  /// Writes the texts of one save. Its first write makes the folder private and deletes stale
  /// files. Later writes only add their file, so a save of many tabs lists the folder once. A
  /// writer that is never asked to write touches nothing.
  ///
  /// Each text is at most `ScrollbackText.limit` bytes when it comes from a session, and each marks
  /// file at most `ScrollbackMarks.limit`, so each write has a known size.
  public final class Writer {
    private let store: ScrollbackStore
    private var isReady = false

    fileprivate init(store: ScrollbackStore) {
      self.store = store
    }

    /// Writes one text, then its commands when it has any, and returns their ID. A text that cannot
    /// be written throws, and no marks are written. Marks that cannot be written are only logged,
    /// since the text alone still restores.
    public func write(_ scrollback: TerminalScrollback) throws -> String {
      if !isReady {
        try store.prepareFolder()
        isReady = true
      }

      let id = store.makeID()

      try store.write(Data(scrollback.text.utf8), to: store.url(for: id))

      do {
        if let marks = try ScrollbackMarks.encoded(for: scrollback) {
          try store.write(marks, to: store.marksURL(for: id))
        }
      } catch {
        ScrollbackStore.log.error(
          "a tab's command marks were not saved: \(String(describing: error))")
      }

      return id
    }
  }

  private func write(_ data: Data, to file: URL) throws {
    try data.write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }

  private func prepareFolder() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)

    removeStaleFiles()
  }

  /// Reads the text with this ID, and its commands, and leaves the files in place. Nil when the ID
  /// is not one this store makes, or the text's file is gone. An ID comes from a layout file, so it
  /// never names a path.
  ///
  /// A restore step reads with this, since a step must have no effect but the read.
  public func peek(_ id: String) -> TerminalScrollback? {
    guard UUID(uuidString: id)?.uuidString == id else { return nil }

    guard let data = try? Data(contentsOf: url(for: id)) else { return nil }

    let text = String(decoding: data, as: UTF8.self)

    return TerminalScrollback(
      text: text, commands: commands(of: id, textBytes: data.count, text: text))
  }

  private func commands(of id: String, textBytes: Int, text: String) -> [TerminalSavedCommand] {
    let file = marksURL(for: id)
    let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int

    guard let size, size <= ScrollbackMarks.limit, let data = try? Data(contentsOf: file) else {
      return []
    }

    return ScrollbackMarks.commands(in: data, textBytes: textBytes, text: text)
  }

  /// Reads the text with this ID as `peek` does, and deletes its files.
  public func take(_ id: String) -> TerminalScrollback? {
    defer { remove(id) }

    return peek(id)
  }

  /// Deletes the files with this ID, if there are any.
  public func remove(_ id: String) {
    guard UUID(uuidString: id)?.uuidString == id else { return }

    try? FileManager.default.removeItem(at: url(for: id))
    try? FileManager.default.removeItem(at: marksURL(for: id))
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

  func url(for id: String) -> URL {
    directory.appending(path: "\(id).txt")
  }

  func marksURL(for id: String) -> URL {
    directory.appending(path: "\(id).marks.txt")
  }
}
