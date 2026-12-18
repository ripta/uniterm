import AppletKit
import AtomicFile
import CanvasModel
import Darwin
import Foundation
import LayoutKit

/// Why a scene file was not written.
enum CanvasSidecarError: Error, Equatable, CustomStringConvertible {
  /// A name the canvas made for its first file is already taken on disk. Nothing replaced it.
  case nameTaken(String)

  var description: String {
    switch self {
    case .nameTaken(let name):
      return "a file named \(name) is already there, and the canvas never replaces a file it did "
        + "not write"
    }
  }
}

/// The files canvases keep their committed scenes in: `canvas/<UUID>.v<version>.json` beside the
/// layout file, one for each canvas that has drawn, with the folder private to the user.
///
/// One store serves the app. Only the instance that holds the layout lock writes, from the moment
/// the lock is taken until quit has finished every write. A second instance reads, and writes
/// nothing. Every read and write runs off the main thread.
///
/// A canvas names no file until its scene first changes in an instance that writes. Its
/// description then names the file by a UUID the canvas made, which no other pane or window can
/// reuse. A file's format version is in its name and follows the description's version, so an
/// older build never overwrites a newer build's file. A file this build cannot read is never
/// written. A name made fresh that is already taken is never written either. The canvas makes
/// another name instead.
///
/// It is also the canvas's maintenance hook. It turns writes on when the lock is taken, finishes
/// them at quit, and runs the tidy that removes the files no layout names.
public final class CanvasSidecars: AppletMaintenance, @unchecked Sendable {
  public let typeID = CanvasSchema.typeID

  /// The layout folder, or nil when the app has none. A store with none reads every named file as
  /// unreadable, and writes nothing.
  public let directory: URL?

  /// The folder the files sit in.
  let folder: URL?

  /// Times each canvas's writes, as the layout saver's timing does. A test fires it by hand.
  let scheduler: LayoutScheduler

  /// Called on the thread of each read and each write, with true for a write. A test uses it to
  /// see that neither runs on the main thread.
  let observe: (@Sendable (_ isWrite: Bool) -> Void)?

  /// Makes the ID of a canvas's first file. A test passes IDs it chose.
  let makeID: @Sendable () -> UUID

  /// The writers of every canvas that has written in this launch, by file.
  let writers = CanvasSidecarWriters()

  private let lock = NSLock()
  private var writesEnabled = false

  /// The IDs this process holds a writer for, or wrote this run. The tidy never removes their files.
  private var protected: Set<UUID> = []

  /// The fresh names this run found already taken. None is ever written.
  private var taken: Set<UUID> = []

  /// A store that writes nothing and has no folder. A canvas built without one keeps its scene in
  /// memory alone.
  public static let disabled = CanvasSidecars(directory: nil)

  public init(
    directory: URL?, scheduler: @escaping LayoutScheduler = LayoutSaver.defaultScheduler,
    observe: (@Sendable (_ isWrite: Bool) -> Void)? = nil,
    makeID: @escaping @Sendable () -> UUID = { UUID() }
  ) {
    self.directory = directory
    self.folder = directory?.appendingPathComponent("canvas", isDirectory: true)
    self.scheduler = scheduler
    self.observe = observe
    self.makeID = makeID
  }

  /// True while this instance may write.
  public var canWrite: Bool {
    lock.lock()
    defer { lock.unlock() }

    return writesEnabled
  }

  private func isTaken(_ id: UUID) -> Bool {
    lock.lock()
    defer { lock.unlock() }

    return taken.contains(id)
  }

  private func noteTaken(_ id: UUID) {
    lock.lock()
    taken.insert(id)
    lock.unlock()
  }

  /// Keeps the tidy away from this ID's files for the rest of the run.
  func protect(_ id: UUID) {
    lock.lock()
    protected.insert(id)
    lock.unlock()
  }

  /// Runs `remove` unless the ID is protected, under the lock that guards the set.
  func unlessProtected(_ id: UUID, _ remove: () -> Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }

    return protected.contains(id) ? false : remove()
  }

  // MARK: Names

  /// The file a scene of this ID is kept in, at this build's format version.
  func fileURL(_ id: UUID) -> URL? {
    folder?.appendingPathComponent(Self.fileName(id, version: CanvasSceneFile.version))
  }

  static func fileName(_ id: UUID, version: Int) -> String {
    "\(id.uuidString).v\(version).json"
  }

  /// The ID and format version a file's name holds, or nil for a name of any other form. The form
  /// is the UUID, `.v`, the version's digits, and `.json`, and nothing else.
  static func parseName(_ name: String) -> (id: UUID, version: Int)? {
    guard name.hasSuffix(".json") else { return nil }

    let stem = name.dropLast(".json".count)

    guard let marker = stem.range(of: ".v", options: .backwards) else { return nil }

    let idText = stem[..<marker.lowerBound]
    let digits = stem[marker.upperBound...]

    guard idText.count == 36, !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
      let version = Int(digits), let id = UUID(uuidString: String(idText))
    else { return nil }

    return (id, version)
  }

  // MARK: Reading

  enum Read: Equatable, Sendable {
    case scene(CanvasScene)

    /// No file of this build's version is there, and none of a newer one.
    case missing

    /// A file is there, and this build cannot read it.
    case unreadable(String)
  }

  /// Reads the scene of this ID, and refits its fitted shapes with `measure`. A file past the size
  /// bound is never read whole. A newer build's file for the ID, with none of this build's version
  /// beside it, is unreadable, so the canvas keeps it and takes no drawing.
  func read(_ id: UUID, measure: any CanvasTextMeasuring) -> Read {
    observe?(false)
    MainThreadDecodeProbe.record()

    guard let url = fileURL(id) else { return .unreadable("the layout folder is not available") }

    let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)

    guard descriptor >= 0 else {
      let code = errno

      guard code == ENOENT else {
        return .unreadable("it could not be opened: \(String(cString: strerror(code)))")
      }

      if let newer = newestVersion(of: id), newer > CanvasSceneFile.version {
        return .unreadable("a newer build wrote it, at format version \(newer)")
      }

      return .missing
    }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()

    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      return .unreadable("it is not a plain file")
    }

    guard info.st_size <= CanvasSceneFile.maxBytes else {
      return .unreadable(
        "it is \(info.st_size) bytes, and the most a scene file holds is "
          + "\(CanvasSceneFile.maxBytes)")
    }

    let data: Data

    do {
      data = try handle.read(upToCount: CanvasSceneFile.maxBytes + 1) ?? Data()
    } catch {
      return .unreadable("it could not be read: \(error.localizedDescription)")
    }

    do throws(CanvasSceneFileError) {
      return .scene(try CanvasSceneFile.decode(data, measure: measure))
    } catch {
      return .unreadable(error.reason)
    }
  }

  /// The highest format version of any file the folder holds for this ID.
  private func newestVersion(of id: UUID) -> Int? {
    guard let folder,
      let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
    else { return nil }

    return names.compactMap { name in
      guard let parsed = Self.parseName(name), parsed.id == id else { return nil }

      return parsed.version
    }.max()
  }

  // MARK: Writing

  /// Writes a scene, on a writer's queue. It writes nothing while this instance may not write. A
  /// name the canvas made fresh that is already taken is refused, so nothing replaces it. Once
  /// refused, the name stays refused for the run, so a closed canvas that undo reopens under it
  /// never writes it either.
  func write(_ scene: CanvasScene, id: UUID, claim: CanvasSidecarClaim) throws {
    guard canWrite, let folder, let url = fileURL(id) else { return }

    observe?(true)

    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch {
      throw AtomicFileError(
        path: folder.path, code: Int32(truncatingIfNeeded: (error as NSError).code))
    }

    guard chmod(folder.path, 0o700) == 0 else {
      throw AtomicFileError(path: folder.path, code: errno)
    }

    if claim.isFresh || isTaken(id) {
      var info = stat()

      guard lstat(url.path, &info) != 0 else {
        noteTaken(id)
        throw CanvasSidecarError.nameTaken(url.lastPathComponent)
      }
    }

    try AtomicFile.write(try CanvasSceneFile.encode(scene), to: url)

    claim.wrote()
  }

  // MARK: Maintenance

  /// Turns writes on when the folder is the one this store keeps its files beside.
  public func launchWillRestore(directory: URL) {
    guard directory.standardizedFileURL == self.directory?.standardizedFileURL else { return }

    lock.lock()
    writesEnabled = true
    lock.unlock()
  }

  public func run(_ context: AppletMaintenanceContext) {
    guard let folder else { return }

    CanvasSidecarSweep.run(
      context, folder: folder, unlessProtected: { id, remove in unlessProtected(id, remove) })
  }

  public func finishWrites() {
    MainActor.assumeIsolated { writers.finishAll() }
  }

  public func disableWrites() {
    lock.lock()
    writesEnabled = false
    lock.unlock()
  }
}

/// Whether a writer's name was made fresh and has not been written yet. Only the writer's queue
/// changes it after the writer is made.
final class CanvasSidecarClaim: @unchecked Sendable {
  private let lock = NSLock()
  private var fresh: Bool

  init(fresh: Bool) {
    self.fresh = fresh
  }

  var isFresh: Bool {
    lock.lock()
    defer { lock.unlock() }

    return fresh
  }

  func wrote() {
    lock.lock()
    fresh = false
    lock.unlock()
  }
}

/// The writer of one scene file. A canvas that closes hands its writer back, and its last write
/// still runs. A canvas that undo reopens under the same file takes the same writer again, so two
/// writes of one file never run at once.
@MainActor
final class CanvasSidecarWriter {
  let id: UUID
  let claim: CanvasSidecarClaim

  /// The scene the next write takes.
  private(set) var scene = CanvasScene()

  /// Where a write's failure goes: the canvas that holds the writer now.
  var onFailure: (@MainActor (any Error) -> Void)?

  /// True while a canvas holds the writer.
  var isHeld = false

  private(set) var saver: DebouncedSaver<CanvasScene>!

  init(id: UUID, fresh: Bool, sidecars: CanvasSidecars) {
    self.id = id
    claim = CanvasSidecarClaim(fresh: fresh)

    let claim = claim

    saver = DebouncedSaver(
      scheduler: sidecars.scheduler,
      snapshot: { [unowned self] in self.scene },
      write: { scene in try sidecars.write(scene, id: id, claim: claim) },
      onFailure: { [weak self] error in self?.onFailure?(error) })
    saver.enable()
  }

  /// The scene changed. It is written once the changes stop for a moment.
  func changed(_ scene: CanvasScene) {
    self.scene = scene
    saver.layoutDidChange()
  }

  /// Starts the pending write now. With `retryingFailure`, a scene whose last write failed is
  /// written again too, though nothing changed since.
  func flush(retryingFailure: Bool = false) {
    if saver.hasPendingSave || (retryingFailure && saver.newestWriteFailed) { saver.saveNow() }
  }

  /// True while the writer has nothing pending, running, or waiting.
  var isIdle: Bool { !saver.hasPendingSave && !saver.isWriting }
}

/// Every writer of this launch, by file.
@MainActor
final class CanvasSidecarWriters {
  private var byID: [UUID: CanvasSidecarWriter] = [:]

  nonisolated init() {}

  /// The writer of this file: the one a closed canvas handed back, or a new one. A writer no canvas
  /// holds and that has finished its writes is dropped first.
  func writer(for id: UUID, fresh: Bool, sidecars: CanvasSidecars) -> CanvasSidecarWriter {
    byID = byID.filter { $0.value.isHeld || !$0.value.isIdle }

    if let writer = byID[id] { return writer }

    let writer = CanvasSidecarWriter(id: id, fresh: fresh, sidecars: sidecars)

    sidecars.protect(id)
    byID[id] = writer
    return writer
  }

  /// Starts every pending write, writes again once each scene whose last write failed, and waits
  /// for every write to end.
  ///
  /// A write whose fresh name was taken makes its canvas take a new name and a new writer, which
  /// the next round writes. A canvas takes at most `CanvasApplet.maxFreshNames` names, so the
  /// rounds are bounded.
  func finishAll() {
    var retryingFailure = true

    for _ in 0...CanvasApplet.maxFreshNames {
      let writers = Array(byID.values)

      for writer in writers { writer.flush(retryingFailure: retryingFailure) }

      retryingFailure = false

      for writer in writers { writer.saver.waitForWrites() }

      guard byID.values.contains(where: { $0.saver.hasPendingSave }) else { return }
    }
  }

  /// Waits for every write started so far, and starts none.
  func waitForWrites() {
    for writer in byID.values { writer.saver.waitForWrites() }
  }
}
