import AppKit
import AppletKit
import CanvasModel
import Foundation
import LayoutKit
import PaneModel
import XCTest

@testable import CanvasApplet
@testable import WindowKit

/// A maintenance hook that records each call, and what it saw on disk at that moment.
final class RecordingMaintenance: AppletMaintenance, @unchecked Sendable {
  let typeID = "fake"

  private let lock = NSLock()
  private var recorded: [String] = []

  /// Called inside `finishWrites`, `run`, and `disableWrites`, so a test can look at the disk and
  /// the lock as each runs.
  var onCall: (@Sendable (String) -> Void)?

  var log: [String] {
    lock.lock()
    defer { lock.unlock() }

    return recorded
  }

  private func record(_ entry: String) {
    lock.lock()
    recorded.append(entry)
    lock.unlock()

    onCall?(entry)
  }

  func launchWillRestore(directory: URL) { record("will-restore") }

  func run(_ context: AppletMaintenanceContext) {
    switch context.phase {
    case .launch: record("tidy-launch")
    case .quit: record("tidy-quit")
    }
  }

  func finishWrites() { record("finish-writes") }

  func disableWrites() { record("disable-writes") }
}

/// What the hook saw at one call: the layout file's text, and whether the lock was still held.
final class DiskWitness: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [String: (layout: String, locked: Bool)] = [:]

  subscript(entry: String) -> (layout: String, locked: Bool)? {
    lock.lock()
    defer { lock.unlock() }

    return seen[entry]
  }

  func note(_ entry: String, layout: String, locked: Bool) {
    lock.lock()
    seen[entry] = (layout, locked)
    lock.unlock()
  }
}

@MainActor
final class LayoutMaintenanceTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-maintenance-test-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private var layoutFile: URL { directory.appendingPathComponent("layout.json") }

  private func fixture(
    restorers: [AppletRestoration] = [], maintenance: [any AppletMaintenance] = [],
    readHold: @escaping @Sendable () -> Void = {}
  ) -> LaunchFixture {
    let fixture = LaunchFixture(
      directory: directory, restorers: restorers, maintenance: maintenance, readHold: readHold)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func witness(_ hook: RecordingMaintenance, store: LayoutStore) -> DiskWitness {
    let witness = DiskWitness()
    let file = layoutFile

    hook.onCall = { entry in
      let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""

      witness.note(entry, layout: text, locked: store.isWriter)
    }

    return witness
  }

  // MARK: Quit order

  /// Catches a quit that tidies before the final layout save, that lets the lock go before the
  /// hooks finish, or that skips the writes. The applets hear of the quit, the layout reaches the
  /// disk with what an applet saved at quit, the hooks finish their writes, the tidy runs, the hooks
  /// stop writing, and only then does the lock go.
  func testQuitSavesTheLayoutThenFinishesWritesThenTidiesThenLetsTheLockGo() async throws {
    let hook = RecordingMaintenance()
    let first = fixture(maintenance: [hook])
    let seen = witness(hook, store: first.store)

    _ = try await first.launched()
    first.persistence.waitForTidy()

    let applet = try XCTUnwrap(first.first.paneArea.applets.first as? FakeApplet)
    applet.titleAtQuit = "saved at quit"

    first.persistence.saveForQuit()

    XCTAssertEqual(
      hook.log, ["will-restore", "tidy-launch", "finish-writes", "tidy-quit", "disable-writes"])
    XCTAssertEqual(applet.willQuitCount, 1)
    XCTAssertTrue(
      seen["finish-writes"]?.layout.contains("saved at quit") == true,
      "the writes finished before the final layout save")
    XCTAssertTrue(seen["tidy-quit"]?.layout.contains("saved at quit") == true)
    XCTAssertEqual(seen["finish-writes"]?.locked, true)
    XCTAssertEqual(seen["tidy-quit"]?.locked, true)
    XCTAssertEqual(seen["disable-writes"]?.locked, true, "the lock went before writes stopped")
    XCTAssertFalse(first.store.isWriter)
  }

  /// Catches a quit tidy that trusts a layout file whose final save failed. That file may name too
  /// few files, and the tidy would remove a live pane's. The writes still finish before the lock
  /// goes. The save fails because a folder sits where the layout file goes.
  func testAFailedFinalSaveSkipsTheQuitTidyButStillFinishesWrites() async throws {
    let hook = RecordingMaintenance()
    let first = fixture(maintenance: [hook])

    _ = try await first.launched()
    first.persistence.waitForTidy()

    try? FileManager.default.removeItem(at: layoutFile)
    try FileManager.default.createDirectory(at: layoutFile, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: layoutFile.appendingPathComponent("blocker"))

    first.persistence.saveForQuit()

    XCTAssertEqual(hook.log, ["will-restore", "tidy-launch", "finish-writes", "disable-writes"])
  }

  /// Catches a second instance that writes or tidies files beside a layout another instance owns.
  func testASecondInstanceRunsNoHook() async throws {
    let first = fixture()
    _ = try await first.launched()

    let hook = RecordingMaintenance()
    let second = fixture(maintenance: [hook])
    let outcome = try await second.launched()

    XCTAssertEqual(outcome, .secondInstance)

    second.persistence.saveForQuit()
    first.persistence.saveForQuit()

    XCTAssertEqual(hook.log, [])
  }

  /// Catches a launch that lets the lock go and leaves writes on. A quit during the read ends the
  /// launch with the lock released, so the hooks must stop writing, and nothing is tidied.
  func testAQuitDuringTheReadStopsWritesAndTidiesNothing() async throws {
    let hook = RecordingMaintenance()
    let arrived = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let first = fixture(
      maintenance: [hook],
      readHold: {
        arrived.signal()
        _ = release.wait(timeout: .now() + 30)
      })

    let ended = expectation(description: "the launch ended")
    var end: LayoutPersistence.LaunchEnd?

    first.persistence.launch { result in
      end = result
      ended.fulfill()
    }

    XCTAssertEqual(arrived.wait(timeout: .now() + 30), .success)
    XCTAssertEqual(first.persistence.requestQuit {}, .holding)
    release.signal()

    await fulfillment(of: [ended], timeout: 60)

    guard case .quit? = end else { return XCTFail("the launch did not end on the quit") }

    XCTAssertEqual(hook.log, ["will-restore", "disable-writes"])
    XCTAssertFalse(first.store.isWriter)
  }

  // MARK: Canvases across launches

  private func canvasFixture(_ sidecars: CanvasSidecars) -> LaunchFixture {
    fixture(restorers: [CanvasApplet.restoration(sidecars: sidecars)], maintenance: [sidecars])
  }

  private func plantCanvas(id: UUID, scene: CanvasScene) throws {
    try FileManager.default.createDirectory(
      at: directory.appendingPathComponent("canvas"), withIntermediateDirectories: true)
    try CanvasSceneFile.encode(scene).write(
      to: directory.appendingPathComponent("canvas/\(id.uuidString).v2.json"))
    try LayoutCodec.encode(
      SavedLayout(windows: [
        savedWindow(
          tree: .pane(
            id: NodeID(rawValue: 1),
            applet: CanvasDescription.description(sidecar: id).withoutUndoState),
          mark: 1)
      ])
    ).write(to: layoutFile)
  }

  private func scene(_ ids: String...) throws -> CanvasScene {
    var scene = CanvasScene()

    for id in ids {
      try scene.add(
        CanvasShape(
          id: id,
          geometry: .rect(
            origin: CanvasPoint(x: 1, y: 2), size: CanvasSize(width: 30, height: 20),
            cornerRadius: 0)),
        toLayer: "nodes")
    }

    return scene
  }

  /// Catches a relaunch that loses the scene, that reads it on the main thread, or that shows it as
  /// live. The scene file comes back marked as from an earlier run, and the read decodes nothing on
  /// the main thread.
  func testARelaunchRestoresTheSceneFromItsFileOffTheMainThread() async throws {
    let id = UUID()
    let planted = try scene("a", "b")

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try plantCanvas(id: id, scene: planted)

    MainThreadDecodeProbe.reset()

    let sidecars = CanvasSidecars(directory: directory)
    let launch = canvasFixture(sidecars)
    _ = try await launch.launched()

    let canvas = try XCTUnwrap(launch.first.paneArea.applets.first as? CanvasApplet)

    XCTAssertEqual(canvas.board.scene, planted)
    XCTAssertTrue(canvas.board.showsEarlierRun)
    XCTAssertEqual(canvas.sidecarID, id)
    XCTAssertEqual(MainThreadDecodeProbe.count, 0, "a decode ran on the main thread")

    launch.persistence.saveForQuit()
  }

  /// Catches an older build that drops or rewrites a newer canvas and its file. A build that reads
  /// canvases only up to version 1 keeps the version 2 description as bytes, and its launch, quit,
  /// and tidies leave the scene file byte for byte. The current build then shows the scene again.
  func testAnOlderBuildKeepsANewerCanvasAndItsFileByteForByte() async throws {
    let id = UUID()
    let planted = try scene("kept")
    let file = directory.appendingPathComponent("canvas/\(id.uuidString).v2.json")

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try plantCanvas(id: id, scene: planted)

    let fileBytes = try Data(contentsOf: file)

    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)

    // The older build: its canvas reads version 1 alone, and its sweep is this build's.
    let olderSidecars = CanvasSidecars(directory: directory)
    let older = fixture(
      restorers: [
        AppletRestoration(
          typeID: "canvas",
          step: { description -> Int in
            guard description.version <= 1 else {
              throw AppletRestoreError.newerVersion(found: description.version, supported: 1)
            }

            return 0
          },
          build: { _ in CanvasApplet() })
      ], maintenance: [olderSidecars])

    _ = try await older.launched()
    older.persistence.waitForTidy()
    older.persistence.saveForQuit()

    XCTAssertEqual(try Data(contentsOf: file), fileBytes)

    let layout = try LayoutCodec.decode(Data(contentsOf: layoutFile))
    guard case .pane(_, let applet, _) = layout.windows.first?.tree else {
      return XCTFail("the pane was not kept")
    }
    XCTAssertEqual(applet.version, 2)
    XCTAssertEqual(applet.payload, .object(["sidecar": .string(id.uuidString)]))

    let sidecars = CanvasSidecars(directory: directory)
    let current = canvasFixture(sidecars)
    _ = try await current.launched()
    current.persistence.waitForTidy()

    let canvas = try XCTUnwrap(current.first.paneArea.applets.first as? CanvasApplet)
    XCTAssertEqual(canvas.board.scene, planted)

    current.persistence.saveForQuit()
    XCTAssertEqual(try Data(contentsOf: file), fileBytes)
  }

  /// Catches a tidy that removes a live canvas's file, or one that leaves a closed canvas's file
  /// behind forever. A restored canvas keeps its file through the launch and quit tidies. A file no
  /// layout names, written before the launch, goes at launch.
  func testTheTidiesKeepANamedFileAndRemoveAnUnnamedOne() async throws {
    let id = UUID()
    let orphan = directory.appendingPathComponent("canvas/\(UUID().uuidString).v2.json")
    let named = directory.appendingPathComponent("canvas/\(id.uuidString).v2.json")

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try plantCanvas(id: id, scene: try scene("a"))
    try CanvasSceneFile.encode(try scene("b")).write(to: orphan)

    for file in [orphan, named] {
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
    }

    let sidecars = CanvasSidecars(directory: directory)
    let launch = canvasFixture(sidecars)
    _ = try await launch.launched()
    launch.persistence.waitForTidy()

    XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: named.path))

    launch.persistence.saveForQuit()

    XCTAssertTrue(FileManager.default.fileExists(atPath: named.path))
  }

  /// Catches a canvas that writes its file before the layout names it, or that a crash would leave
  /// unnamed. A user's clear on a restored canvas writes the empty scene under its name, never by
  /// removing the file, and the quit leaves the file named.
  func testAClearedCanvasKeepsItsFileAcrossTheQuit() async throws {
    let id = UUID()
    let named = directory.appendingPathComponent("canvas/\(id.uuidString).v2.json")

    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try plantCanvas(id: id, scene: try scene("a"))

    let sidecars = CanvasSidecars(directory: directory)
    let launch = canvasFixture(sidecars)
    _ = try await launch.launched()
    launch.persistence.waitForTidy()

    let canvas = try XCTUnwrap(launch.first.paneArea.applets.first as? CanvasApplet)
    canvas.clearCanvas()

    launch.persistence.saveForQuit()

    let read = sidecars.read(id, measure: CanvasFixedMeasure())
    XCTAssertEqual(read, .scene(CanvasScene()))
    XCTAssertTrue(FileManager.default.fileExists(atPath: named.path))
    XCTAssertFalse(sidecars.canWrite, "writes stayed on after the quit")
  }

  /// Catches a quit sweep that removes the file of a canvas that drew for the first time in this
  /// launch. The canvas makes its name on the commit, and the quit comes before any layout save
  /// fired. The final save names the file, the quit sweep keeps it while it removes a file no
  /// layout names, and the next launch shows the scene.
  func testAFileNamedThisLaunchSurvivesTheQuitSweepAndComesBack() async throws {
    try FileManager.default.createDirectory(
      at: directory.appendingPathComponent("canvas"), withIntermediateDirectories: true)
    try LayoutCodec.encode(
      SavedLayout(windows: [
        savedWindow(
          tree: .pane(
            id: NodeID(rawValue: 1),
            applet: CanvasDescription.description(sidecar: nil).withoutUndoState),
          mark: 1)
      ])
    ).write(to: layoutFile)

    let sidecars = CanvasSidecars(directory: directory)
    let first = canvasFixture(sidecars)
    _ = try await first.launched()
    first.persistence.waitForTidy()

    let unnamed = directory.appendingPathComponent("canvas/\(UUID().uuidString).v2.json")
    try CanvasSceneFile.encode(try scene("stray")).write(to: unnamed)

    let canvas = try XCTUnwrap(first.first.paneArea.applets.first as? CanvasApplet)
    let caller = AppletCaller(grant: "driver 1")

    // The commit path's own steps: the board commits, the view refreshes, and the scene file hears.
    try canvas.board.stage(caller, bytes: 64) { scene in
      try scene.add(
        CanvasShape(
          id: "drawn",
          geometry: .rect(
            origin: CanvasPoint(x: 1, y: 2), size: CanvasSize(width: 30, height: 20),
            cornerRadius: 0)),
        toLayer: "nodes")
    }
    _ = try canvas.board.commit(caller)
    canvas.refresh()
    canvas.sceneDidChange()

    let id = try XCTUnwrap(canvas.sidecarID)
    let drawn = canvas.board.scene

    first.persistence.saveForQuit()

    let saved = try LayoutCodec.decode(Data(contentsOf: layoutFile))
    guard case .pane(_, let applet, _) = saved.windows.first?.tree else {
      return XCTFail("the canvas pane was not saved")
    }

    XCTAssertEqual(applet.payload, .object(["sidecar": .string(id.uuidString)]))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: directory.appendingPathComponent("canvas/\(id.uuidString).v2.json").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: unnamed.path), "the quit sweep never ran")

    let second = canvasFixture(CanvasSidecars(directory: directory))
    _ = try await second.launched()

    let restored = try XCTUnwrap(second.first.paneArea.applets.first as? CanvasApplet)
    XCTAssertEqual(restored.board.scene, drawn)
    XCTAssertTrue(restored.board.showsEarlierRun)

    second.persistence.saveForQuit()
  }

  /// Catches a quit that waits on the main thread for a scan of every kept-aside copy, which only
  /// grow. Past the quit's bound of layout files, the quit's tidy reads none of them and removes
  /// nothing. The launch's tidy, off the main thread, read them all.
  func testPastTheQuitBoundTheQuitTidyScansNothingAndRemovesNothing() async throws {
    try FileManager.default.createDirectory(
      at: directory.appendingPathComponent("canvas"), withIntermediateDirectories: true)

    for index in 1...LayoutDescriptionScan.Limit.quit.maxFiles {
      try LayoutCodec.encode(
        SavedLayout(windows: [
          savedWindow(
            tree: .pane(
              id: NodeID(rawValue: 1),
              applet: CanvasDescription.description(sidecar: UUID()).withoutUndoState),
            mark: 1)
        ])
      ).write(to: directory.appendingPathComponent("layout.kept-\(index).json"))
    }

    let sidecars = CanvasSidecars(directory: directory)
    let launch = canvasFixture(sidecars)

    LayoutDescriptionScan.resetPayloadDecodes()

    _ = try await launch.launched()
    launch.persistence.waitForTidy()

    XCTAssertEqual(
      LayoutDescriptionScan.payloadDecodes, LayoutDescriptionScan.Limit.quit.maxFiles,
      "the launch's tidy did not read every copy")

    let unnamed = directory.appendingPathComponent("canvas/\(UUID().uuidString).v2.json")
    try CanvasSceneFile.encode(try scene("stray")).write(to: unnamed)

    LayoutDescriptionScan.resetPayloadDecodes()
    launch.persistence.saveForQuit()

    XCTAssertEqual(LayoutDescriptionScan.payloadDecodes, 0, "the quit scanned past its bound")
    XCTAssertTrue(FileManager.default.fileExists(atPath: unnamed.path))
  }

  /// Catches a second instance that writes a scene file. Its canvas keeps its scene in memory, and
  /// no file appears.
  func testASecondInstanceWritesNoSceneFile() async throws {
    let first = fixture()
    _ = try await first.launched()

    let sidecars = CanvasSidecars(directory: directory)
    let second = canvasFixture(sidecars)
    _ = try await second.launched()

    let canvas = CanvasApplet(sidecars: sidecars)
    canvas.sceneDidChange()

    XCTAssertFalse(sidecars.canWrite)
    XCTAssertNil(canvas.sidecarID)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: directory.appendingPathComponent("canvas").path))

    second.persistence.saveForQuit()
    first.persistence.saveForQuit()
  }
}
