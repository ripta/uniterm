import AppKit
import AppletKit
import AppletTestSupport
import Darwin
import ImageTestSupport
import ImageViewerModel
import LookupWire
import SourceAccess
import SourceTestSupport
import Synchronization
import XCTest

@testable import ImageViewerApplet

/// This Mac's folders, with the members a test names made to hang or to go unanswered.
final class Faults: Sendable {
  private struct State {
    var unchecked: Set<String> = []
    var held: [String: LookupGate] = [:]
    var replaced = false
    var lists = 0
    var uncheckedPaths: Set<String> = []
    var uncheckedLists = false
    var opens: [String] = []
    var askedAgain = false
    var background: [String] = []
    var heldPaths: [String: LookupGate] = [:]
    var heldLists: LookupGate?
    var listsThatAnswer = Int.max
  }

  private let state = Mutex(State())

  var opens: [String] { state.withLock { $0.opens } }
  var askedAgain: Bool { state.withLock { $0.askedAgain } }
  var lists: Int { state.withLock { $0.lists } }

  /// The members asked for behind what somebody waits for.
  var background: [String] { state.withLock { $0.background } }

  func holdPath(_ path: String, at gate: LookupGate) {
    state.withLock { $0.heldPaths[path] = gate }
  }

  func holdLists(at gate: LookupGate) {
    state.withLock { $0.heldLists = gate }
  }

  /// Every listing past the first `count` goes unanswered.
  func answerOnlyLists(_ count: Int) {
    state.withLock { $0.listsThatAnswer = count }
  }

  func heal() {
    state.withLock {
      $0.heldLists = nil
      $0.listsThatAnswer = Int.max
      $0.replaced = false
      $0.unchecked = []
      $0.uncheckedPaths = []
      $0.uncheckedLists = false
    }
  }

  func replaceEveryFolder() {
    state.withLock { $0.replaced = true }
  }

  func uncheckedPaths(_ paths: String...) {
    state.withLock { $0.uncheckedPaths = Set(paths) }
  }

  func uncheckedLists(_ isOn: Bool) {
    state.withLock { $0.uncheckedLists = isOn }
  }

  func unchecked(_ names: String...) {
    state.withLock { $0.unchecked = Set(names) }
  }

  func hold(_ name: String, at gate: LookupGate) {
    state.withLock { $0.held[name] = gate }
  }

  var sources: SourceResolver {
    var lookups = SourceLookups.testing()
    let real = lookups.folders

    lookups.folders.openMember = { folder, name, ask in
      let (isUnchecked, isReplaced, gate) = self.state.withLock { state in
        state.opens.append(name)

        if ask.isRenewal { state.background.append(name) }

        if ask.again { state.askedAgain = true }

        return (state.unchecked.contains(name), state.replaced, state.held[name])
      }

      if let gate { await gate.wait() }

      if isUnchecked {
        return .failure(
          .access(.unchecked(path: folder.path + "/" + name, reason: "The drive did not answer.")))
      }

      if isReplaced { return .failure(.replaced) }

      return await real.openMember(folder, name, ask)
    }

    lookups.folders.open = { path, ask in
      if let gate = self.state.withLock({ $0.heldPaths[path] }) { await gate.wait() }

      if self.state.withLock({ $0.uncheckedPaths.contains(path) }) {
        return .failure(.unchecked(path: path, reason: "The drive did not answer."))
      }

      return await real.open(path, ask)
    }

    lookups.folders.list = { folder, followsLinks, ask in
      let (isUnchecked, gate) = self.state.withLock { state in
        state.lists += 1

        return (state.uncheckedLists || state.lists > state.listsThatAnswer, state.heldLists)
      }

      guard !isUnchecked else {
        return AsyncStream {
          $0.yield(
            .failed(
              .access(.unchecked(path: folder.path, reason: "The drive did not answer."))))
          $0.finish()
        }
      }

      guard let gate else { return real.list(folder, followsLinks, ask) }

      return AsyncStream { continuation in
        let task = Task {
          await gate.wait()

          for await read in real.list(folder, followsLinks, ask) { continuation.yield(read) }

          continuation.finish()
        }

        continuation.onTermination = { _ in task.cancel() }
      }
    }

    return SourceResolver(lookups: lookups)
  }
}

/// Stepping through a folder whose drive does not answer, or whose folder changed, against a real
/// image helper.
@MainActor
final class ImageLookupStepTests: XCTestCase {
  private var folder: URL!
  private var panes: PaneFactory!
  private let faults = Faults()

  override func setUp() async throws {
    let made = try ImageFixtures.makeFolder()
    let real = try XCTUnwrap(realpath(made.path, nil).map { String(cString: $0) })

    folder = URL(fileURLWithPath: real, isDirectory: true)
    panes = PaneFactory(folder: folder)
  }

  override func tearDown() async throws {
    panes.closeAll()

    try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
  }

  private func write(_ names: String..., in directory: URL? = nil) throws {
    for name in names {
      try ImageFixtures.write(ImageFixtures.png(), named: name, in: directory ?? folder)
    }
  }

  /// A tab showing the first image of the folder, listed, with no prefetch to answer for a step.
  private func open(
    sleeper: ManualSleeper? = nil, prefetches: Bool = false,
    prefetching opener: (
      @Sendable (OpenedFolder, String) async -> Result<OpenedImageFile, FolderFailure>
    )? =
      nil
  ) async throws -> (ImageTab, RecordingHost) {
    let pane = panes.makePane(sleeper: sleeper, sources: faults.sources)
    let (tab, host) = panes.prepare(pane)

    if let opener {
      tab.prefetchOpener = opener
    } else if !prefetches {
      tab.prefetchOpener = { _, name in .failure(.access(.missing(path: name))) }
    }

    try tab.replaceSource(with: folder, startDirectory: folder.path)

    let ready = await Harness.eventually {
      tab.phase == .showing && tab.committedName == "a.png" && tab.listing.isComplete
    }
    XCTAssertTrue(ready, "\(tab.phase)")

    return (tab, host)
  }

  private func shows(_ tab: ImageTab, _ name: String) async -> Bool {
    await Harness.eventually { tab.phase == .showing && tab.committedName == name }
  }

  private func notices(_ tab: ImageTab) async -> Bool {
    await Harness.eventually { tab.content.noticeText != nil }
  }

  private func texts(_ host: RecordingHost) -> [String] {
    host.sent.map(\.text)
  }

  /// Catches an image that could not be checked treated as one that was deleted: skipped, taken out
  /// of the listing, or shown as an empty pane. The user can step on, back, and try again.
  func testAStepThatCouldNotBeCheckedKeepsTheImageAndSkipsNothing() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, host) = try await open()

    faults.unchecked("b.png")
    tab.step(.next)

    let noticed = await notices(tab)
    XCTAssertTrue(noticed)
    XCTAssertEqual(
      tab.content.noticeText,
      "\u{201C}b.png\u{201D} could not be checked. The drive did not answer.")
    XCTAssertTrue(tab.content.showsImage)
    XCTAssertEqual(tab.committedName, "a.png")
    XCTAssertEqual(tab.record.current, "a.png")
    XCTAssertEqual(tab.listing.current?.name, "b.png")
    XCTAssertEqual(tab.listing.count, 3)
    XCTAssertFalse(texts(host).contains { $0.contains("skipped") })

    // The pane asks again for a selected image it does not show, as when its scan ends.
    tab.pump()
    XCTAssertNil(tab.navTask, "it was asked for again without the user")
    XCTAssertEqual(faults.opens.filter { $0 == "b.png" }.count, 1, "it was not asked for again")

    tab.step(.next)

    let on = await shows(tab, "c.png")
    XCTAssertTrue(on)
    XCTAssertNil(tab.content.noticeText)

    tab.step(.previous)

    let again = await notices(tab)
    XCTAssertTrue(again)

    tab.step(.previous)

    let back = await shows(tab, "a.png")
    XCTAssertTrue(back)
    XCTAssertNil(tab.content.noticeText)
    XCTAssertFalse(faults.askedAgain)

    tab.step(.next)

    let third = await notices(tab)
    XCTAssertTrue(third)

    faults.unchecked()
    tab.content.onRetry?()

    let tried = await shows(tab, "b.png")
    XCTAssertTrue(tried)
    XCTAssertNil(tab.content.noticeText)
    XCTAssertTrue(faults.askedAgain, "Try Again did not say that the user asked")
  }

  /// Catches a slideshow that passes over an image that could not be checked.
  func testASlideshowStopsAtAnImageThatCouldNotBeChecked() async throws {
    try write("a.png", "b.png", "c.png")

    let sleeper = ManualSleeper()
    let (tab, _) = try await open(sleeper: sleeper)

    faults.unchecked("b.png")
    tab.startSlideshow()

    let waiting = await Harness.eventually { sleeper.waitingCount == 1 }
    XCTAssertTrue(waiting)

    sleeper.tick()

    let noticed = await notices(tab)
    XCTAssertTrue(noticed)
    XCTAssertFalse(tab.isPlaying)
    XCTAssertEqual(tab.committedName, "a.png")
  }

  /// Catches lookups that pile up under a held key, and an open that hangs holding back every later
  /// step. Each step withdraws the open of the one before, and stepping back keeps the shown image.
  func testAStepWithdrawsTheOpenItSupersedes() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, _) = try await open()
    let gate = LookupGate()

    faults.hold("b.png", at: gate)
    tab.step(.next)

    let held = await reached(gate)
    XCTAssertTrue(held)

    tab.step(.previous)

    let withdrawn = await reached(gate, withdrawn: true)
    XCTAssertTrue(withdrawn)
    XCTAssertNil(tab.loadingName)
    XCTAssertEqual(tab.record.current, "a.png")
    XCTAssertEqual(tab.committedName, "a.png")

    tab.step(.next)
    tab.step(.next)

    let on = await shows(tab, "c.png")
    XCTAssertTrue(on)

    let all = await Harness.eventually(seconds: 5) { tab.navTask == nil }
    XCTAssertTrue(all)

    for _ in 0..<10_000 where await gate.withdrawn < 2 { await Task.yield() }

    let count = await gate.withdrawn
    XCTAssertEqual(count, 2)

    // What a withdrawn open still answered with is closed.
    let closed = await Harness.eventually {
      self.descriptors(under: self.folder.path).allSatisfy { $0 == self.folder.path + "/c.png" }
    }
    XCTAssertTrue(closed, "\(descriptors(under: folder.path))")
  }

  /// Catches a step into a folder that was renamed reading nothing, or losing the source. The folder
  /// is found by its bookmark, listed again, and the image asked for is shown.
  func testAStepAfterTheFolderWasRenamedFindsTheFolderAgain() async throws {
    try write("a.png", "b.png")

    let (tab, host) = try await open()
    let moved = folder.deletingLastPathComponent().appendingPathComponent("renamed")

    try FileManager.default.moveItem(at: folder, to: moved)
    tab.step(.next)

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown, "\(tab.phase)")
    XCTAssertEqual(tab.record.path, moved.path)
    XCTAssertTrue(texts(host).contains { $0.contains("moved or replaced, so it was listed again") })
  }

  /// Catches a step that reads an image out of another folder that took the listed one's path,
  /// while the listing still names the first folder's images.
  func testAStepAfterTheFolderWasReplacedListsTheFolderThatIsThereNow() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, host) = try await open()
    let moved = folder.deletingLastPathComponent().appendingPathComponent("away")

    try FileManager.default.moveItem(at: folder, to: moved)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try write("a.png", "b.png", in: folder)

    tab.step(.next)

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown, "\(tab.phase)")
    XCTAssertEqual(tab.listing.images.map(\.name), ["a.png", "b.png"])
    XCTAssertEqual(tab.record.path, folder.path)
    XCTAssertTrue(texts(host).contains { $0.contains("moved or replaced, so it was listed again") })
  }

  /// Catches a slideshow that steps over an image whose open is still under way, which would pass
  /// every image of a slow drive by unseen.
  func testASlideshowWaitsForTheOpenInFlight() async throws {
    try write("a.png", "b.png", "c.png")

    let sleeper = ManualSleeper()
    let (tab, _) = try await open(sleeper: sleeper)
    let gate = LookupGate()

    faults.hold("b.png", at: gate)
    tab.startSlideshow()

    for _ in 0..<2 {
      let waiting = await Harness.eventually { sleeper.waitingCount == 1 }
      XCTAssertTrue(waiting)

      sleeper.tick()

      let held = await reached(gate)
      XCTAssertTrue(held)
    }

    let waiting = await Harness.eventually { sleeper.waitingCount == 1 }
    XCTAssertTrue(waiting)
    XCTAssertEqual(tab.listing.current?.name, "b.png")
    XCTAssertFalse(faults.opens.contains("c.png"))

    await gate.release()

    let shown = await shows(tab, "b.png")
    XCTAssertTrue(shown)
  }

  /// Catches a folder that never holds still being listed again and again.
  func testAFolderReplacedAgainIsReportedAndNotListedAgain() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, host) = try await open()
    let listed = faults.lists

    faults.replaceEveryFolder()
    tab.step(.next)

    let reported = await Harness.eventually {
      self.texts(host).contains { $0.contains("no other image of it can be shown") }
    }
    XCTAssertTrue(reported, "\(texts(host))")
    XCTAssertEqual(faults.lists, listed + 1)
    XCTAssertEqual(tab.committedName, "a.png")
    XCTAssertEqual(tab.phase, .showing)
  }

  /// Catches a folder a program named being found again by its path, which would widen what the
  /// program may read.
  func testAScopedFolderThatWasReplacedIsNotFoundAgain() async throws {
    try write("a.png", "b.png")

    let (tab, host) = try await open()
    let opened = try ScopedOpen.open(path: folder.path, in: ReadScope(directories: [folder.path]))
      .get()

    tab.folder = try XCTUnwrap(
      OpenedFolder(scoped: opened, path: folder.path, access: faults.sources.folders))

    let listed = faults.lists
    let moved = folder.deletingLastPathComponent().appendingPathComponent("away")

    try FileManager.default.moveItem(at: folder, to: moved)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try write("a.png", "b.png")

    tab.step(.next)

    let reported = await Harness.eventually {
      self.texts(host).contains { $0.contains("no other image of it can be shown") }
    }
    XCTAssertTrue(reported, "\(texts(host))")
    XCTAssertEqual(faults.lists, listed)
    XCTAssertEqual(tab.committedName, "a.png")
  }

  /// Catches a folder that could not be checked put down to macOS protecting it.
  func testAFolderThatCouldNotBeCheckedSaysSo() async throws {
    try write("a.png", "b.png")

    let pane = panes.makePane(sources: faults.sources)
    let (tab, host) = panes.prepare(pane)

    faults.uncheckedPaths(folder.path)

    let file = folder.appendingPathComponent("a.png")

    try tab.replaceSource(with: file, startDirectory: folder.path)

    let shown = await shows(tab, "a.png")
    XCTAssertTrue(shown, "\(tab.phase)")
    XCTAssertTrue(
      texts(host).contains { $0.hasSuffix("It could not be checked. The drive did not answer.") },
      "\(texts(host))")
  }

  /// Catches a listing that did not answer leaving no way to ask again.
  func testAListingThatCouldNotBeCheckedOffersATry() async throws {
    try write("a.png")

    let pane = panes.makePane(sources: faults.sources)
    let (tab, _) = panes.prepare(pane)

    faults.uncheckedLists(true)
    try tab.replaceSource(with: folder, startDirectory: folder.path)

    let refused = await Harness.eventually {
      if case .problem(let message) = tab.phase { return message.offersRetry }

      return false
    }
    XCTAssertTrue(refused, "\(tab.phase)")

    faults.uncheckedLists(false)
    tab.retry(atUsersWord: true)

    let shown = await shows(tab, "a.png")
    XCTAssertTrue(shown, "\(tab.phase)")
  }

  /// Catches more descriptors than the image on screen needs held for a tab: one for its folder,
  /// or one for each image it has stepped past.
  func testAnImageTabHoldsOneDescriptorOfItsFolder() async throws {
    try write("a.png", "b.png", "c.png")

    let (tab, _) = try await open(prefetches: true)

    for name in ["b.png", "c.png"] {
      tab.step(.next)

      let shown = await shows(tab, name)
      XCTAssertTrue(shown)
    }

    let settled = await Harness.eventually {
      let held = self.descriptors(under: self.folder.path)

      return held.count <= 1 && held.allSatisfy { $0 == self.folder.path + "/c.png" }
    }
    XCTAssertTrue(settled, "\(descriptors(under: folder.path))")
  }

  /// The paths of the descriptors this process holds at or under `path`.
  private func descriptors(under path: String) -> [String] {
    (0..<getdtablesize()).compactMap { descriptor in
      var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))

      guard fcntl(descriptor, F_GETPATH, &name) == 0 else { return nil }

      let found = String(
        decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)

      return found == path || found.hasPrefix(path + "/") ? found : nil
    }
  }
}
