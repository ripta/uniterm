import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import HelperHost
import ImageTestSupport
import ImageViewerModel
import ImageWire
import SourceTestSupport
import UniformTypeIdentifiers
import XCTest

@testable import ImageViewerApplet

/// Settings that point a client at the unsandboxed helper SwiftPM builds beside the tests. The
/// times are short so a limit is reached in a fraction of a second. The helper is a real process,
/// so a wait for its events polls, since nothing else says when another process has answered.
///
/// Probes wait for the helper's first frame. A freshly started helper on a loaded machine can take
/// longer than the short pong grace to send its hello, and the watchdog would then end it as
/// unresponsive before any decode began. The helper sends its hello before it reads a request, so
/// every fault a test injects still comes after probes start.
@MainActor
enum Harness {
  static func settings(
    location: HelperLocation? = nil, timeBound: Duration = .seconds(10),
    footprintCap: Int = ImageHelperPolicy.perHelperCap, maxImageBytes: Int = 512 << 20
  ) -> HelperSettings {
    var made = HelperSettings(
      location: location ?? HelperLocation(url: ImageFixtures.packageHelper()),
      timeBound: timeBound, probeInterval: .milliseconds(40), pongGrace: .milliseconds(500),
      footprintCap: footprintCap, maxImageBytes: maxImageBytes)

    made.holdsProbesUntilFirstFrame = true

    return made
  }

  /// Polls until `condition` holds or `seconds` pass. Returns whether it held.
  static func eventually(
    seconds: Double = 20, _ condition: @MainActor () -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)

    while ContinuousClock.now < deadline {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(10))
    }

    return condition()
  }

  /// Settings for a script that stands in for a helper. The script waits `startDelay` seconds,
  /// writes `frame` to the socket, and then waits. A delay stands for a shell that is slow to start
  /// on a loaded machine.
  ///
  /// A script cannot answer a ping. Probes wait for its first frame, as `settings` makes them, so a
  /// slow shell is not ended as unresponsive before the frame under test arrives.
  static func standIn(writing octal: String, startDelay: Double = 0) throws -> HelperSettings {
    let path = NSTemporaryDirectory() + "uniterm-fake-helper-\(UUID().uuidString)"
    let script = "#!/bin/sh\nsleep \(startDelay)\nprintf '\(octal)' >&3\nexec /bin/sleep 30\n"

    try script.write(toFile: path, atomically: true, encoding: .utf8)
    chmod(path, 0o755)

    return Self.settings(location: HelperLocation(url: URL(fileURLWithPath: path)))
  }
}

/// Collects a client's events in order.
@MainActor
final class EventLog {
  private(set) var events: [HelperEvent] = []

  private var waiters:
    [(predicate: (HelperEvent) -> Bool, resume: CheckedContinuation<Void, Never>)] =
      []

  init(_ client: ImageHelperClient) {
    client.onEvent = { [weak self] event in
      guard let self else { return }

      events.append(event)

      let ready = waiters.filter { $0.predicate(event) }

      waiters.removeAll { $0.predicate(event) }

      for waiter in ready { waiter.resume.resume() }
    }
  }

  /// Returns once an event the log already holds, or the next to arrive, satisfies `predicate`. It
  /// waits on the event itself, so no poll and no time bound stand between the helper and the test.
  func until(_ predicate: @escaping (HelperEvent) -> Bool) async {
    if events.contains(where: predicate) { return }

    await withCheckedContinuation { waiters.append((predicate, $0)) }
  }

  func first<T>(_ match: (HelperEvent) -> T?) -> T? {
    for event in events {
      if let found = match(event) { return found }
    }

    return nil
  }

  var ended: HelperEnd? {
    first { if case .ended(let end, _) = $0 { return end } else { return nil } }
  }

  var opened: SourceInfo? {
    first { if case .opened(let info) = $0 { return info } else { return nil } }
  }

  var images: [ImageHeader] {
    events.compactMap {
      if case .image(_, let header, _) = $0 { return header } else { return nil }
    }
  }
}

/// A scratch folder and a file opened from it, for a test that talks to a client directly.
@MainActor
func openedFile(_ data: Data, named name: String = "a.png", in folder: URL) throws
  -> OpenedImageFile
{
  let url = try ImageFixtures.write(data, named: name, in: folder)

  guard case .success(.file(let file)) = SourceOpener.open(path: url.path) else {
    throw XCTSkip("the fixture did not open")
  }

  return file
}

/// Waits for `condition` and fails the test with `message` when it never holds.
@MainActor
func expectEventually(
  _ message: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line,
  _ condition: @MainActor () -> Bool
) async {
  let held = await Harness.eventually(condition)

  XCTAssertTrue(held, message(), file: file, line: line)
}

/// A slideshow clock that waits until a test calls `tick`. The slideshow's own sleep suspends here,
/// so a test advances time by hand and never waits in real time.
@MainActor
final class ManualSleeper {
  private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

  /// The durations the slideshow asked to wait, oldest first.
  private(set) var requested: [Duration] = []

  var waitingCount: Int { waiters.count }

  func sleep(_ duration: Duration) async throws {
    requested.append(duration)

    let id = UUID()

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
        if Task.isCancelled {
          waiter.resume(throwing: CancellationError())
          return
        }

        waiters[id] = waiter
      }
    } onCancel: {
      Task { @MainActor in
        self.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
      }
    }
  }

  /// Ends every wait in progress, as five seconds passing would.
  func tick() {
    let ready = waiters

    waiters = [:]

    for waiter in ready.values { waiter.resume() }
  }
}

/// Builds panes for the tests that step through folders. It keeps them so each one is closed.
@MainActor
final class PaneFactory {
  let folder: URL
  private(set) var applets: [ImageViewerApplet] = []

  /// The hosts the panes talk to. A pane holds its host weakly, so the factory keeps them.
  private var hosts: [RecordingHost] = []

  init(folder: URL) {
    self.folder = folder
  }

  func closeAll() {
    for applet in applets { applet.close() }
  }

  func make(
    settings: HelperSettings? = nil, scanPace: ScanPace = ScanPace(),
    sleeper: ManualSleeper? = nil, startDirectory: String? = nil,
    helperBudget: ImageHelperBudget = ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
    bitmapBudget: ImageBitmapBudget = ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20)
  ) -> (ImageTab, RecordingHost) {
    let pane = makePane(
      settings: settings, scanPace: scanPace, sleeper: sleeper, startDirectory: startDirectory,
      helperBudget: helperBudget, bitmapBudget: bitmapBudget)

    return prepare(pane)
  }

  /// A pane, for the tests that name the pane's own members. `make` returns its selected tab.
  func makePane(
    settings: HelperSettings? = nil, scanPace: ScanPace = ScanPace(),
    sleeper: ManualSleeper? = nil, startDirectory: String? = nil,
    helperBudget: ImageHelperBudget = ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
    bitmapBudget: ImageBitmapBudget = ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20),
    sources: SourceResolver = .testing()
  ) -> ImageViewerApplet {
    ImageViewerApplet(
      startDirectory: startDirectory ?? folder.path, settings: settings ?? Harness.settings(),
      helperBudget: helperBudget, bitmapBudget: bitmapBudget, scanPace: scanPace,
      slideshowSleep: Self.sleep(sleeper), directories: DirectoryResolver.testing(),
      sources: sources)
  }

  func restored(
    _ record: ImageViewerDescription, scanPace: ScanPace = ScanPace(),
    sleeper: ManualSleeper? = nil
  ) throws -> (ImageTab, RecordingHost) {
    let pane = try ImageViewerApplet(
      restoring: record.appletDescription(), settings: Harness.settings(),
      helperBudget: ImageHelperBudget(limit: 8 << 30, floor: 1 << 30),
      bitmapBudget: ImageBitmapBudget(limit: 1 << 30, floor: 256 << 20), scanPace: scanPace,
      slideshowSleep: Self.sleep(sleeper), directories: DirectoryResolver.testing(),
      sources: .testing())

    return prepare(pane)
  }

  private static func sleep(_ sleeper: ManualSleeper?) -> SlideshowSleep {
    guard let sleeper else { return ImageTab.realSleep }

    return { try await sleeper.sleep($0) }
  }

  /// Gives the pane a host and a size, and returns its selected tab.
  func prepare(_ pane: ImageViewerApplet) -> (ImageTab, RecordingHost) {
    let host = RecordingHost()

    pane.host = host
    pane.view.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
    pane.view.layoutSubtreeIfNeeded()
    applets.append(pane)
    hosts.append(host)
    PaneKeeper.keep(pane)

    return (pane.selected, host)
  }
}

/// Holds the panes whose tabs the older tests drive alone. A tab keeps its pane weakly, so a test
/// that holds only the tab would otherwise lose the pane at once.
@MainActor
enum PaneKeeper {
  private static var panes: [ImageViewerApplet] = []

  static func keep(_ pane: ImageViewerApplet) { panes.append(pane) }

  static func release(_ pane: ImageViewerApplet) { panes.removeAll { $0 === pane } }
}

/// A tab as the older tests name it: they drive one tab of a pane, and reach the pane through these.
extension ImageTab {
  var applet: ImageViewerApplet { pane! }

  func close() {
    guard let pane else { return }

    pane.close()
    PaneKeeper.release(pane)
  }

  func describe() -> AppletDescription { pane!.describe() }

  var view: NSView { pane!.view }

  var publishedTabs: AppletTabList { pane!.publishedTabs }

  var segments: [AppletSegment] { pane!.segments }

  var events: AppletEventOutlet { pane!.events }

  func inspectionSections() -> [AppletInspectionSection] { pane!.inspectionSections() }

  func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection] {
    pane!.inspectionSections(of: tab)
  }

  func replaceSource(with file: URL, startDirectory: String) throws {
    try pane!.replaceSource(with: file, startDirectory: startDirectory)
  }

  func replaceSource(withDropped file: URL) -> Task<Void, Never> {
    pane!.replaceSource(withDropped: file)
  }

  func replaceSource(withChosen file: URL) async throws {
    try await pane!.replaceSource(withChosen: file)
  }

  @discardableResult
  func replaceSource(withSent file: URL, startDirectory: String) throws -> AsideLoad {
    try pane!.replaceSource(withSent: file, startDirectory: startDirectory)
  }

  var runningLabels: [String] { pane!.runningLabels }

  var programTabOpenRefusal: String { pane!.programTabOpenRefusal }

  var sourceSwap: SourceSwap { pane!.sourceSwap }

  var commandSchema: AppletCommandSchema { pane!.commandSchema }

  var isRunningSomething: Bool { pane!.isRunningSomething }

  var openPanelContentTypes: [UTType]? { pane!.openPanelContentTypes }

  func handleDrop(_ urls: [URL]) -> Bool { pane!.handleDrop(urls) }

  func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply {
    try pane!.perform(command)
  }
}

/// Holds an async operation until a test lets it go.
actor OpenGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    if isOpen { return }

    await withCheckedContinuation { waiters.append($0) }
  }

  func release() {
    isOpen = true

    for waiter in waiters { waiter.resume() }

    waiters = []
  }
}

/// Holds a folder scan's thread between batches until a test lets it go.
///
/// The scan runs on Swift's cooperative pool, which has one thread for each core. So `release` must
/// not need that pool. A hold that waited for a `Task` to end it could never end once held scans had
/// every thread, and each later test in the process then timed out.
final class ScanHold: Sendable {
  private let turnstile = DispatchSemaphore(value: 0)

  func hold() {
    turnstile.wait()
    turnstile.signal()
  }

  func release() { turnstile.signal() }
}
