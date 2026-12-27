import AppKit
import AppletKit
import AtomicFile
import CanvasModel
import Foundation
import Theme

/// Builds a scene's SVG under a byte bound, off the main thread, for a program's export. A test
/// replaces it to hold a build open.
typealias CanvasSVGBuild =
  @Sendable (_ scene: CanvasScene, _ appearance: ThemeFlavor, _ maxBytes: Int) async -> Result<
    Data, CanvasSVGError
  >

enum CanvasSVGBuilds {
  /// Builds with the fonts the pane draws with. `onBuild` runs where the file is built, so a test
  /// can see that it is not the main thread.
  static func live(onBuild: (@Sendable () -> Void)?) -> CanvasSVGBuild {
    { scene, appearance, maxBytes in
      await build(scene, appearance: appearance, maxBytes: maxBytes, onBuild: onBuild)
    }
  }

  /// Runs in the calling task, so cancelling that task stops the build before its next shape.
  @concurrent
  private static func build(
    _ scene: CanvasScene, appearance: ThemeFlavor, maxBytes: Int,
    onBuild: (@Sendable () -> Void)?
  ) async -> Result<Data, CanvasSVGError> {
    onBuild?()

    do throws(CanvasSVGError) {
      return .success(
        try CanvasSVG.render(
          scene, appearance: appearance, measure: CanvasFonts(), maxBytes: maxBytes))
    } catch {
      return .failure(error)
    }
  }

  /// Streams a scene's SVG into a file beside `url`, then swaps it in, with no bound on its size.
  /// It runs on a dispatch queue, not on Swift's cooperative pool, so a write parked on a slow disk
  /// holds no pool thread. Cancelling the calling task stops the stream at its next element, and
  /// the temporary file goes, so the target is left as it was.
  static func writeFile(
    _ scene: CanvasScene, appearance: ThemeFlavor, to url: URL,
    over expected: FileReplacement.Expected,
    measure: @escaping @Sendable () -> any CanvasTextMeasuring, onBuild: (@Sendable () -> Void)?
  ) async -> Result<Void, CanvasSVGError> {
    let stop = CanvasExportStop()

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          onBuild?()

          continuation.resume(
            returning: writeSynchronously(
              scene, appearance: appearance, to: url, over: expected, measure: measure(),
              stop: stop))
        }
      }
    } onCancel: {
      stop.stop()
    }
  }

  private static func writeSynchronously(
    _ scene: CanvasScene, appearance: ThemeFlavor, to url: URL,
    over expected: FileReplacement.Expected,
    measure: any CanvasTextMeasuring, stop: CanvasExportStop
  ) -> Result<Void, CanvasSVGError> {
    var failure: CanvasSVGError?

    let written = FileReplacement.writeSynchronously(to: url, over: expected) { handle in
      var output: any CanvasSVGOutput = CanvasSVGFileStream(handle: handle, stop: stop)

      do throws(CanvasSVGError) {
        try CanvasSVG.render(scene, appearance: appearance, measure: measure, into: &output)
      } catch {
        failure = error
        throw error
      }
    }

    switch written {
    case .success: return .success(())
    case .failure(let error as FileReplacement.TargetChanged):
      return .failure(.targetChanged(error.localizedDescription))

    case .failure(let error): return .failure(failure ?? .writeFailed(error.localizedDescription))
    }
  }
}

/// Tells a stream running on a dispatch queue that its task was cancelled. The queue's thread has
/// no task of its own to ask.
final class CanvasExportStop: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false

  func stop() {
    lock.withLock { stopped = true }
  }

  var isStopped: Bool { lock.withLock { stopped } }
}

/// An SVG streamed to a file. It keeps at most about `flushBytes` before it writes them, so a file
/// of any size takes little memory.
struct CanvasSVGFileStream: CanvasSVGOutput {
  static let flushBytes = 1 << 16

  let handle: FileHandle
  let stop: CanvasExportStop

  /// The bytes not yet written.
  private(set) var pending = Data()

  /// The most bytes it ever held at once, so a test can see the file was never held whole.
  private(set) var peakPending = 0

  /// The bytes written so far.
  private(set) var written = 0

  init(handle: FileHandle, stop: CanvasExportStop) {
    self.handle = handle
    self.stop = stop
    pending.reserveCapacity(Self.flushBytes * 2)
  }

  mutating func append(_ text: String) throws(CanvasSVGError) {
    guard !stop.isStopped else { throw .cancelled }

    pending.append(contentsOf: text.utf8)
    peakPending = max(peakPending, pending.count)

    if pending.count >= Self.flushBytes { try flush() }
  }

  mutating func finish(_ text: String) throws(CanvasSVGError) {
    guard !stop.isStopped else { throw .cancelled }

    pending.append(contentsOf: text.utf8)
    peakPending = max(peakPending, pending.count)

    try flush()
  }

  private mutating func flush() throws(CanvasSVGError) {
    do {
      try handle.write(contentsOf: pending)
    } catch {
      throw .writeFailed(error.localizedDescription)
    }

    written += pending.count
    pending.removeAll(keepingCapacity: true)
  }
}

/// What the user's Export as SVG keeps: the export in flight, and the hooks a test replaces.
@MainActor
struct CanvasExporting {
  /// The export that runs now, from the panel to the end of the write. One runs at a time.
  var inFlight: Task<Void, Never>?

  /// Asks where the file goes.
  var choose: SavePicker

  /// Makes the measure the file is laid out with, on the thread that streams it. A test passes one
  /// that holds the stream open.
  var measure: @Sendable () -> any CanvasTextMeasuring = { CanvasFonts() }

  /// Where the panel starts: the desktop, as for a screenshot, or home when there is none.
  var folder: URL =
    FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    ?? FileManager.default.homeDirectoryForCurrentUser
}

/// The SVG exports programs read under handles.
///
/// `export-svg` snapshots the committed scene and answers at once with a handle, which is its
/// effect. The file builds off the main thread into a result slot, and `read-result` reads it a
/// chunk at a time. A read of a file still building waits for it, which ADR-11 allows for a command
/// with no effect. The owner's driver also hears `export-finished` as the build ends, as ADR-11
/// asks of a result kept under a handle. A script hears no events, so it reads, and waits.
///
/// A slot belongs to one grant and one kind of caller, and the store's caps hold: 16 handles on
/// the pane, and the per-result and per-run byte bounds, in the window's shared budget. A handle
/// ends on discard, when its grant ends, when its program is revoked, and when the pane closes.
/// Each end cancels the build, and fails every read waiting on it, so a caller that waited learns
/// that nothing was read.
@MainActor
final class CanvasExports {
  /// The most reads one handle holds while its file builds.
  static let maxWaiters = 16

  let results: ResultStore

  private struct Build {
    let owner: AppletCaller
    let task: Task<Void, Never>
  }

  private struct Waiter {
    let serial: Int
    let owner: AppletCaller?
    let kind: AppletCallerKind
    let offset: Int
    let reply: PendingReply
  }

  private var builds: [String: Build] = [:]
  private var waiters: [String: [Waiter]] = [:]
  private var nextWaiter = 0

  /// Called as a file finishes building, with its owner, its handle, and its size, or nil when the
  /// export failed. The applet sends the owner's driver the `export-finished` event from it.
  var onFinish: (@MainActor (AppletCaller, String, Int?) -> Void)?

  init(limits: ResultLimits) {
    results = ResultStore(limits: limits)
  }

  /// The most bytes a program's export may be: the canvas's bound, or the store's per-result bound
  /// when that is smaller.
  var maxBytes: Int { min(CanvasLimits.maxExportBytes, results.limits.bytesPerResult) }

  /// True while a read of one of `owner`'s handles waits.
  func isWaiting(_ owner: AppletCaller) -> Bool {
    waiters.values.contains { $0.contains { $0.owner == owner } }
  }

  /// True while a file builds.
  var isBuilding: Bool { !builds.isEmpty }

  // MARK: Beginning and ending

  /// Takes a handle for `owner` and starts building `scene`'s file. Refused with `busy` when the
  /// pane holds its most handles.
  ///
  /// The build may hold up to `maxBytes`, so the handle holds that much back from the grant's run
  /// budget until the file is done, when the store settles it to the file's size. A reservation the
  /// budget cannot take is refused with `busy` before any build starts, so builds in flight never
  /// take the budget twice over.
  func begin(
    owner: AppletCaller, tab: AppletTabID, kind: AppletCallerKind, scene: CanvasScene,
    appearance: ThemeFlavor, build: @escaping CanvasSVGBuild
  ) throws(AppletCommandError) -> String {
    let maxBytes = maxBytes
    let handle = try results.reserve(owner: owner, tab: tab, kind: kind, holding: maxBytes)

    let task = Task { [weak self] in
      let outcome = await build(scene, appearance, maxBytes)

      guard !Task.isCancelled else { return }

      self?.finish(handle, with: outcome)
    }

    builds[handle] = Build(owner: owner, task: task)

    return handle
  }

  /// Frees a handle the grant holds. Its build stops, and its waiting reads fail.
  func discard(_ handle: String, by owner: AppletCaller?) throws(AppletCommandError) {
    try results.discard(handle, by: owner)

    builds.removeValue(forKey: handle)?.task.cancel()
    failWaiters(of: handle, AppletCommandError(.notFound, "the result was discarded"))
  }

  /// `owner`'s grant ended or was revoked. Its handles go, their builds stop, and every read it
  /// has waiting fails with `error`.
  func end(_ owner: AppletCaller, _ error: AppletCommandError) {
    results.end(owner: owner)

    for (handle, build) in builds where build.owner == owner {
      build.task.cancel()
      builds[handle] = nil
    }

    for handle in waiters.keys {
      let (theirs, others) = (waiters[handle] ?? []).partitioned { $0.owner == owner }

      waiters[handle] = others.isEmpty ? nil : others

      for waiter in theirs { waiter.reply.fail(error) }
    }
  }

  /// The pane closed. Every handle goes, every build stops, and every waiting read fails.
  func closeAll() {
    results.removeAll()

    for build in builds.values { build.task.cancel() }

    builds = [:]

    let all = waiters.values.flatMap { $0 }

    waiters = [:]

    for waiter in all { waiter.reply.fail(AppletCommandError(.notFound, "the pane closed")) }
  }

  private func finish(_ handle: String, with outcome: Result<Data, CanvasSVGError>) {
    guard let build = builds.removeValue(forKey: handle), results.holds(handle) else { return }

    switch outcome {
    case .success(let data):
      results.complete(handle, with: data)

    case .failure(let error):
      results.fail(handle, with: .object(["message": .string(error.message)]))
    }

    onFinish?(build.owner, handle, results.size(of: handle))

    for waiter in waiters.removeValue(forKey: handle) ?? [] {
      do {
        waiter.reply.complete(
          try Self.answer(
            results.read(handle, by: waiter.owner, kind: waiter.kind, offset: waiter.offset),
            size: results.size(of: handle)))
      } catch {
        waiter.reply.fail(error)
      }
    }
  }

  private func failWaiters(of handle: String, _ error: AppletCommandError) {
    for waiter in waiters.removeValue(forKey: handle) ?? [] { waiter.reply.fail(error) }
  }

  // MARK: Reading

  /// Answers a read of one chunk. A file still building holds the read until it finishes.
  func read(_ handle: String, by owner: AppletCaller?, kind: AppletCallerKind, offset: Int)
    throws(AppletCommandError) -> AppletCommandReply
  {
    let read = try results.read(handle, by: owner, kind: kind, offset: offset)

    guard case .pending = read else {
      return .immediateWithBytes(Self.answer(read, size: results.size(of: handle)))
    }

    guard (waiters[handle]?.count ?? 0) < Self.maxWaiters else {
      throw AppletCommandError(
        .busy, "\(Self.maxWaiters) reads already wait for this export. Try again")
    }

    nextWaiter += 1

    let serial = nextWaiter
    let reply = PendingReply()

    waiters[handle, default: []].append(
      Waiter(serial: serial, owner: owner, kind: kind, offset: offset, reply: reply))

    reply.onCancel = { [weak self] in
      self?.waiters[handle]?.removeAll { $0.serial == serial }
    }

    return .pending(reply)
  }

  /// A finished read as a reply. A chunk carries its offset, the file's whole size, and its bytes
  /// as `data`. A failed export carries its error.
  private static func answer(_ read: ResultRead, size: Int?) -> AppletReply {
    switch read {
    case .pending:
      return AppletReply(.object(["pending": .bool(true)]))

    case .failed(let error):
      return AppletReply(.object(["error": error]))

    case .chunk(let data, let offset):
      return AppletReply(
        .object(["offset": .number(Double(offset)), "total": .number(Double(size ?? 0))]),
        bytes: ["data": data])
    }
  }
}

extension Array {
  /// The elements that match, and the rest, each in order.
  fileprivate func partitioned(by matches: (Element) -> Bool) -> ([Element], [Element]) {
    var yes: [Element] = []
    var no: [Element] = []

    for element in self {
      if matches(element) { yes.append(element) } else { no.append(element) }
    }

    return (yes, no)
  }
}
