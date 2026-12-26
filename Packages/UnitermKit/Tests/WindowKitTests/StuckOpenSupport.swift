import AppKit
import AppletKit
import FileRouting
import LookupPool
import LookupTestSupport
import LookupWire
import SourceAccess
import XCTest

@testable import WindowKit

/// A drive that answers only when told to. Every open below it waits until then. An answer is the
/// facts of a real file of the same name on the healthy disk, or a failure the test sets.
final class SlowDrive: @unchecked Sendable {
  private let condition = NSCondition()
  private var isBack = false
  private var answering: Set<String> = []
  private var seen: [String] = []
  private var failures: [Int32] = []

  let mount = "/Volumes/slow"
  let backing: URL

  init(backing: URL) {
    self.backing = backing
  }

  var opened: [String] { condition.withLock { seen } }

  /// Makes the next opens fail with these codes, one each, before any answers with a file.
  func fail(with codes: [Int32]) {
    condition.withLock { failures = codes }
  }

  func open(_ path: String) -> Result<FakeOpened, LookupFailure> {
    condition.lock()
    defer { condition.unlock() }

    seen.append(path)

    let name = (path as NSString).lastPathComponent

    while !isBack, !answering.contains(name) { condition.wait() }

    if !failures.isEmpty { return .failure(.posix(failures.removeFirst())) }

    return FakeOpened.file(
      backing.appendingPathComponent(name).path, contentType: "public.plain-text")
  }

  /// Answers for one file ahead of the rest, for a test whose outcome follows the order of the
  /// answers.
  func answer(_ name: String) {
    condition.withLock {
      answering.insert(name)
      condition.broadcast()
    }
  }

  func comeBack() {
    condition.withLock {
      isBack = true
      condition.broadcast()
    }
  }
}

/// How many looks have answered, so a test's patience runs out only once the healthy ones have.
final class LookCount: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }

  func add() {
    lock.withLock { count += 1 }
  }
}

final class LookFlags: @unchecked Sendable {
  private let lock = NSLock()
  private var flags: [Bool] = []

  var value: [Bool] { lock.withLock { flags } }

  func add(_ flag: Bool) {
    lock.withLock { flags.append(flag) }
  }
}

/// The files whose look was withdrawn before it answered.
final class CancelledLooks: @unchecked Sendable {
  private let lock = NSLock()
  private var names: [String] = []

  var value: [String] { lock.withLock { names } }

  func add(_ name: String) {
    lock.withLock { names.append(name) }
  }
}

/// The read of a file whose type has a preparation. It waits while `isHeld`, as a slow drive would.
final class SlowRead: @unchecked Sendable {
  private let condition = NSCondition()
  private var held = false
  private var names: [String] = []

  /// Whether the read has a question to ask before its pane opens.
  var asks = false

  var started: [String] { condition.withLock { names } }

  func hold() {
    condition.withLock { held = true }
  }

  func release() {
    condition.withLock {
      held = false
      condition.broadcast()
    }
  }

  func read(_ file: URL) -> PreparedSource {
    condition.lock()
    defer { condition.unlock() }

    names.append(file.lastPathComponent)

    while held { condition.wait() }

    let question =
      asks
      ? OpenQuestion(
        title: "Open \(file.lastPathComponent)?", detail: "asks.", confirmTitle: "Open")
      : nil

    return PreparedSource(payload: 0, question: question)
  }
}

/// Windows and a router whose files are looked at by the real pool and a fake helper. The slow
/// drive is a mount of its own, so it has its own helper, as a network share does.
@MainActor
final class StuckFixture {
  let routing: RoutingFixture
  let slow: SlowDrive
  let pool: LookupPool
  let answered = LookCount()

  /// Whether each look was asked for again by the user, in order.
  let askedAgain = LookFlags()

  /// How many looks answer before the patience runs out.
  var healthy = 0

  /// Keeps the patience from running out while it is true.
  var holdsPatience = false

  /// Keeps late failures gathering while it is true.
  var holdsGathering = false

  let cancelled = CancelledLooks()

  /// What the chooser does when two applets claim a file.
  var choose: @MainActor () -> String? = { "viewer" }

  /// The seconds since the user last pressed a key, and the clock.
  var secondsSinceKey: TimeInterval = 1000
  var clock: TimeInterval = 0

  let reading = SlowRead()

  /// The titles of the prepared questions that were asked.
  private(set) var asked: [String] = []

  private(set) var opener: RoutedOpener!

  /// With `ambiguous`, two applets claim plain text, and the router asks `choose`.
  /// With `prepares`, a file is read through `reading` before its pane opens.
  init(
    ambiguous: Bool = false, prepares: Bool = false,
    confirmBatch: @escaping CloseConfirmer = { _, _ in true }
  ) throws {
    let routing = try RoutingFixture()
    let slow = SlowDrive(backing: routing.directory)
    self.routing = routing
    self.slow = slow

    let fake = FakeLookups(
      list: { _, _, _ in 0 },
      open: { path in
        path.hasPrefix(slow.mount + "/")
          ? slow.open(path) : FakeOpened.file(path, contentType: "public.plain-text")
      })

    pool = LookupPool(
      starter: fake,
      mounts: {
        [
          MountedVolume(
            mountPoint: Data("/".utf8), source: Data("disk".utf8), fileSystemType: "apfs",
            identifier: 1, isLocal: true),
          MountedVolume(
            mountPoint: Data(slow.mount.utf8), source: Data("server:/share".utf8),
            fileSystemType: "nfs", identifier: 2, isLocal: false),
        ]
      })

    let box = routing.box
    let real = HelperFileLooker.looker(over: pool)
    let answered = answered

    let cancelled = cancelled
    let typeIDs = ambiguous ? ["viewer", "other"] : ["viewer"]
    let factory: AppletSourceFactory = { source, start in
      box.entries.append((source.url, start))

      let applet = FakeApplet()
      applet.currentDirectory = start
      box.made.append(applet)
      return applet
    }

    let reading = reading
    let preparation = AppletSourcePreparation(
      prepare: { file, _ in .success(reading.read(file)) },
      make: { _, file, start in try factory(SourceFile(file), start) })

    opener = RoutedOpener(
      windows: routing.windows,
      declarations: typeIDs.map {
        AppletTypeDeclaration(
          typeID: $0, displayName: $0, symbolName: "doc.text",
          opens: [OpenedType("public.plain-text", rank: .owner)])
      },
      factories: Dictionary(uniqueKeysWithValues: typeIDs.map { ($0, factory) }),
      look: { [askedAgain] file, again in
        askedAgain.add(again)

        let found = await real(file, again)

        if Task.isCancelled { cancelled.add(file.lastPathComponent) }

        answered.add()

        return found
      },
      patience: { [weak self] in
        while !Task.isCancelled {
          let enough = await self?.isPatienceOver ?? true

          try? await Task.sleep(for: .milliseconds(20))

          if enough { return }
        }
      },
      gather: { [weak self] in
        while !Task.isCancelled {
          let held = await self?.holdsGathering ?? false

          try? await Task.sleep(for: .milliseconds(20))

          if !held { return }
        }
      },
      now: { [weak self] in self?.clock ?? 0 },
      secondsSinceKey: { [weak self] in self?.secondsSinceKey ?? 0 },
      preparations: prepares ? ["viewer": preparation] : [:],
      store: SavedChoiceStore(defaults: routing.defaults),
      chooser: { [weak self] _ in self?.choose() }, confirmBatch: confirmBatch,
      confirmPrepared: { [weak self] question, _ in
        self?.asked.append(question.title)
        return true
      },
      // Routing reads no path itself. Were it to, a read of the slow drive would hang here as it
      // does there, on whatever thread made it.
      pathKind: { file in
        if file.path.hasPrefix(slow.mount + "/") { _ = slow.open(file.path) }

        return PathInspector.kind(of: file)
      })
  }

  private var isPatienceOver: Bool { !holdsPatience && answered.value >= healthy }

  func cleanUp() {
    reading.release()
    slow.comeBack()
    pool.endAll()
    routing.cleanUp()
  }

  var opened: [String] { routing.box.entries.map(\.file.lastPathComponent) }

  var controllers: [MainWindowController] { routing.windows.controllers }

  /// A file on the slow drive. It is there on the healthy disk too, which its answer reads.
  func stuck(_ name: String) throws -> URL {
    _ = try routing.textFile(name)

    return URL(fileURLWithPath: slow.mount + "/" + name)
  }
}
