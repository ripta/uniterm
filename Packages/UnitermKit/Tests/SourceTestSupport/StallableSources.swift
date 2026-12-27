import Foundation

/// A resolver over this Mac's disk that checks nothing until `recover`, as one does over a drive
/// that stopped answering.
public final class StallableSources: @unchecked Sendable {
  private let lock = NSLock()
  private var isStalled = true
  private var asks: [SourceAsk] = []

  public init() {}

  public func recover() {
    lock.withLock { isStalled = false }
  }

  /// True once a lookup said that the user asked once more.
  public var wasAskedAgain: Bool {
    lock.withLock { asks.contains { $0.again } }
  }

  public var resolver: SourceResolver {
    let real = SourceLookups.testing()

    return SourceResolver(
      lookups: SourceLookups(
        look: { path, ask in
          let stalled = self.lock.withLock {
            self.asks.append(ask)

            return self.isStalled
          }

          if stalled { return .unchecked("The drive did not answer.") }

          return await real.look(path, ask)
        },
        follow: real.follow, make: real.make, watching: real.watching, folders: real.folders))
  }
}

/// A file that was moved after its bookmark was stored, in a folder of its own. The caller removes
/// the folder.
public struct MovedFile {
  public let folder: URL

  /// The stored path, where nothing is now.
  public let path: String

  /// Where the file is, with every link on the way followed.
  public let movedTo: String

  public let bookmark: Data

  public init(named name: String, contents: Data) throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("uniterm-moved-\(UUID().uuidString)")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let old = folder.appendingPathComponent(name)
    let new = folder.appendingPathComponent("moved-" + name)

    try contents.write(to: old)
    bookmark = try old.bookmarkData()
    try FileManager.default.moveItem(at: old, to: new)

    guard let real = realpath(new.path, nil) else { throw CocoaError(.fileNoSuchFile) }

    defer { free(real) }

    self.folder = folder
    path = old.path
    movedTo = String(cString: real)
  }
}
