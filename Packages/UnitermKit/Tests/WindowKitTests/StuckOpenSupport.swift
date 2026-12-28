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

  /// The one file whose read is held, or nil to hold every read.
  var holdsOnly: String?

  private var freed: Set<String> = []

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

  /// Lets one file's read end while the others stay held.
  func release(_ name: String) {
    condition.withLock {
      _ = freed.insert(name)
      condition.broadcast()
    }
  }

  private var withdrawn: [String] = []

  /// The files whose read was told, once it went on, that nobody wants it any more.
  var toldCancelled: [String] { condition.withLock { withdrawn } }

  func read(_ file: URL, isCancelled: () -> Bool) -> PreparedSource {
    condition.lock()
    defer { condition.unlock() }

    names.append(file.lastPathComponent)

    while held, !freed.contains(file.lastPathComponent),
      holdsOnly == nil || holdsOnly == file.lastPathComponent
    {
      condition.wait()
    }

    if isCancelled() { withdrawn.append(file.lastPathComponent) }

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

  /// What each applet was made from, in order, kept only while `keepsSources` is true. A kept one
  /// holds its checked file open.
  private(set) var sources: [SourceFile] = []
  var keepsSources = false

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

  /// The turns a preparation's read takes, apart from every other test's.
  let reads: DriveReads

  /// The titles of the prepared questions that were asked.
  private(set) var asked: [String] = []

  /// What a prepared question is answered with.
  var agrees = true

  /// Keeps each prepared question up this long, so two that overlap are seen.
  var questionStaysUp = Duration.zero

  /// The most prepared questions that were up at once.
  private(set) var mostQuestionsUp = 0
  private var questionsUp = 0

  /// How many waits for patience may run out. A later one never does, so a test can let one read
  /// wait in the banner and the next one answer in time.
  var expiringPatiences = Int.max
  private(set) var patiences = 0

  /// The waits for patience that never run out, by their count, so a test picks which reads wait in
  /// the banner.
  var lastingPatiences: Set<Int> = []

  /// The wait for patience, by its count, from which the patience is held, so a test can act while
  /// one read is still awaited.
  var holdsPatienceAt: Int?

  /// Runs as a prepared question goes up.
  var asking: (String) -> Void = { _ in }

  /// The question that stays up until this is cleared.
  var holdsQuestion: String?

  /// The window that wears a real sheet while a prepared question is up, when a test names one.
  var sheetWindow: NSWindow?

  private(set) var opener: RoutedOpener!

  /// With `ambiguous`, two applets claim plain text, and the router asks `choose`.
  /// With `prepares`, a file is read through `reading` before its pane opens.
  init(
    ambiguous: Bool = false, prepares: Bool = false, namesDrive: Bool = false,
    confirmBatch: @escaping CloseConfirmer = { _, _ in true }
  ) throws {
    let routing = try RoutingFixture()
    let slow = SlowDrive(backing: routing.directory)
    self.routing = routing
    self.slow = slow

    // The reads know the slow drive by name only where a test asks, since a test that holds a
    // drive's places holds those of the real device.
    let share = MountedVolume(
      mountPoint: Data(slow.mount.utf8), source: Data("server:/share".utf8),
      fileSystemType: "nfs", identifier: 2, isLocal: false)
    reads = namesDrive ? DriveReads(volumes: { [share] }) : DriveReads()

    let fake = FakeLookups(
      list: { _, _, _ in 0 },
      info: { path, _ in
        var found = stat()

        // A file that may not be read still has a kind and a type, as the real helper reports them.
        guard stat(path, &found) == 0, found.st_mode & S_IFMT == S_IFREG, access(path, R_OK) != 0
        else { return .success(FakeLookups.folder(path)) }

        return .success(FakeLookups.found(path, .regularFile, contentType: "public.plain-text"))
      },
      open: { path in
        path.hasPrefix(slow.mount + "/")
          ? slow.open(path)
          : FakeOpened.file(
            path, contentType: path.hasSuffix(".png") ? "public.png" : "public.plain-text")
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
    let factory: AppletSourceFactory = { [weak self] source, start in
      if self?.keepsSources == true { self?.sources.append(source) }
      box.entries.append((source.url, start))

      let applet = FakeApplet()
      applet.currentDirectory = start
      box.made.append(applet)
      return applet
    }

    let reading = reading
    let preparation = AppletSourcePreparation(
      prepare: { file, _, _, isCancelled in
        .success(reading.read(file, isCancelled: isCancelled))
      },
      make: { _, file, start in try factory(SourceFile(file), start) })

    opener = RoutedOpener(
      windows: routing.windows,
      declarations: typeIDs.map {
        AppletTypeDeclaration(
          typeID: $0, displayName: $0, symbolName: "doc.text",
          opens: [OpenedType("public.plain-text", rank: .owner)])
      } + [
        // A picture is read by no preparation, so it is never queued behind a slow read.
        AppletTypeDeclaration(
          typeID: "picture", displayName: "picture", symbolName: "photo",
          opens: [OpenedType("public.png", rank: .owner)])
      ],
      factories: Dictionary(
        uniqueKeysWithValues: (typeIDs + ["picture"]).map { ($0, factory) }),
      look: { [askedAgain] file, again in
        askedAgain.add(again)

        let found = await real(file, again)

        if Task.isCancelled { cancelled.add(file.lastPathComponent) }

        answered.add()

        return found
      },
      lookShown: HelperFileLooker.shown(over: pool),
      patience: { [weak self] in
        if await self?.startsAPatienceThatStays == true {
          try? await Task.sleep(for: .seconds(3600))
          return
        }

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
        await self?.ask(question.title) ?? false
      }, reads: reads)
  }

  private var startsAPatienceThatStays: Bool {
    patiences += 1

    if patiences == holdsPatienceAt { holdsPatience = true }

    return patiences > expiringPatiences || lastingPatiences.contains(patiences)
  }

  private func ask(_ title: String) async -> Bool {
    asked.append(title)
    questionsUp += 1
    mostQuestionsUp = max(mostQuestionsUp, questionsUp)

    let sheet = sheetWindow.map { window in
      let sheet = NSWindow()
      window.beginSheet(sheet, completionHandler: nil)
      return (window, sheet)
    }
    asking(title)

    try? await Task.sleep(for: questionStaysUp)

    while holdsQuestion == title {
      try? await Task.sleep(for: .milliseconds(10))
    }

    if let (window, sheet) = sheet { window.endSheet(sheet) }

    questionsUp -= 1

    return agrees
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
