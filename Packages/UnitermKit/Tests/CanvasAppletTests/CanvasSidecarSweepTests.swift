import AppletKit
import CanvasModel
import Foundation
import LayoutKit
import XCTest

@testable import CanvasApplet

/// The tidy that removes scene files no layout names, over a real layout folder and the real scan.
/// Each case that must keep a file proves it on disk.
final class CanvasSidecarSweepTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-canvas-sweep-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private var folder: URL { directory.appendingPathComponent("canvas", isDirectory: true) }

  private let anHourAgo = Date(timeIntervalSinceNow: -3600)

  /// Plants a scene file, written an hour before the launch unless `at` says otherwise.
  @discardableResult
  private func plantFile(_ id: UUID, version: Int = 2, at date: Date? = nil) throws -> URL {
    let url = folder.appendingPathComponent("\(id.uuidString).v\(version).json")

    try Data("{}".utf8).write(to: url)
    try FileManager.default.setAttributes(
      [.modificationDate: date ?? anHourAgo], ofItemAtPath: url.path)

    return url
  }

  private func plantOther(_ name: String) throws -> URL {
    let url = folder.appendingPathComponent(name)

    try Data("other".utf8).write(to: url)
    try FileManager.default.setAttributes([.modificationDate: anHourAgo], ofItemAtPath: url.path)

    return url
  }

  /// A layout file's text with one window whose tree is `tree`.
  private func layout(_ tree: String, version: Int = 6) -> String {
    #"{"version":\#(version),"windows":[{"frame":{"x":0,"y":0,"width":900,"height":600},"#
      + #""highWaterMark":9,"tree":\#(tree)}]}"#
  }

  private func canvasPane(_ id: Int, names sidecar: UUID?) -> String {
    let payload = sidecar.map { #"{"sidecar":"\#($0.uuidString)"}"# } ?? "{}"

    return #"{"kind":"pane","id":\#(id),"applet":{"type":"canvas","version":2,"payload":"#
      + payload + "}}"
  }

  private func pane(_ id: Int) -> String {
    #"{"kind":"pane","id":\#(id),"applet":{"type":"terminal","version":1,"payload":{}}}"#
  }

  private func split(_ id: Int, _ children: String...) -> String {
    #"{"kind":"split","id":\#(id),"axis":"row","children":["#
      + children.map { #"{"weight":0.5,"node":\#($0)}"# }.joined(separator: ",") + "]}"
  }

  private func write(_ text: String, as name: String = "layout.json") throws {
    try Data(text.utf8).write(to: directory.appendingPathComponent(name))
  }

  private func sweep(_ phase: AppletMaintenancePhase = .launch(startedAt: Date())) -> [String] {
    let directory = directory!
    let context = AppletMaintenanceContext(
      directory: directory, phase: phase,
      descriptions: { LayoutDescriptionScan.scan(directory: directory, type: $0) })

    return CanvasSidecarSweep.run(context, folder: folder)
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  // MARK: What stays

  /// Catches a tidy that counts only some layouts. A file the current layout names, one a kept-N
  /// copy names, and one an older build's aside-N copy names all stay, at launch and at quit. A
  /// file no layout names goes.
  func testAFileAnyLayoutNamesStaysAndAnUnnamedOneGoes() throws {
    let current = UUID()
    let kept = UUID()
    let aside = UUID()
    let unnamed = UUID()

    try write(layout(split(3, canvasPane(1, names: current), pane(2))))
    try write(layout(canvasPane(1, names: kept)), as: "layout.kept-4.json")
    try write(layout(canvasPane(1, names: aside), version: 5), as: "layout.aside-2.json")

    let files = try [current, kept, aside].map { try plantFile($0) }
    let gone = try plantFile(unnamed)

    XCTAssertEqual(sweep(), [gone.lastPathComponent])
    XCTAssertTrue(files.allSatisfy(exists))
    XCTAssertFalse(exists(gone))

    let goneAtQuit = try plantFile(UUID())

    XCTAssertEqual(sweep(.quit), [goneAtQuit.lastPathComponent])
    XCTAssertTrue(files.allSatisfy(exists))
  }

  /// Catches a tidy that deletes a cleared canvas's file. A cleared canvas still names its file, so
  /// the file stays.
  func testAClearedCanvasKeepsItsFile() throws {
    let id = UUID()
    let url = folder.appendingPathComponent("\(id.uuidString).v2.json")

    try CanvasSceneFile.encode(CanvasScene()).write(to: url)
    try FileManager.default.setAttributes([.modificationDate: anHourAgo], ofItemAtPath: url.path)
    try write(layout(canvasPane(1, names: id)))

    XCTAssertEqual(sweep(.quit), [])
    XCTAssertTrue(exists(url))
  }

  /// Catches a tidy that deletes another build's file for a canvas a layout names. Every version
  /// of a named ID stays.
  func testEveryVersionOfANamedIDStays() throws {
    let id = UUID()

    try write(layout(canvasPane(1, names: id)))

    let files = try [1, 2, 3, 17].map { try plantFile(id, version: $0) }

    XCTAssertEqual(sweep(), [])
    XCTAssertTrue(files.allSatisfy(exists))
  }

  /// Catches a tidy that deletes a newer build's file it cannot read. An unnamed file of a version
  /// past this build's stays, and an unnamed one this build reads goes.
  func testAnUnnamedFileOfANewerVersionStays() throws {
    try write(layout(pane(1)))

    let newer = try plantFile(UUID(), version: CanvasSceneFile.version + 1)
    let older = try plantFile(UUID(), version: 1)
    let current = try plantFile(UUID())

    XCTAssertEqual(
      Set(sweep(.quit)), Set([older.lastPathComponent, current.lastPathComponent]))
    XCTAssertTrue(exists(newer))
  }

  /// Catches a tidy that keeps removing after it was stopped, as a quit stops the launch's tidy.
  /// A stopped tidy removes nothing, and the same tidy unstopped removes the file.
  func testAStoppedTidyRemovesNothing() throws {
    try write(layout(pane(1)))

    let unnamed = try plantFile(UUID())
    let directory = directory!
    let stop = AppletMaintenanceStop()

    stop.stop()

    let stopped = AppletMaintenanceContext(
      directory: directory, phase: .quit, stop: stop,
      descriptions: { LayoutDescriptionScan.scan(directory: directory, type: $0) })

    XCTAssertEqual(CanvasSidecarSweep.run(stopped, folder: folder), [])
    XCTAssertTrue(exists(unnamed))
    XCTAssertEqual(sweep(.quit), [unnamed.lastPathComponent])
  }

  /// Catches a tidy that removes the file of an ID this process holds a writer for, which a clock
  /// that moved or a write renaming a new file in between could expose. The store's own tidy keeps
  /// such a file, though no layout names it, and removes an unnamed one it holds no writer for.
  @MainActor
  func testATidyNeverRemovesAFileThisProcessHoldsAWriterFor() throws {
    try write(layout(pane(1)))

    let held = UUID()
    let heldFile = try plantFile(held)
    let other = try plantFile(UUID())
    let sidecars = CanvasSidecars(directory: directory)

    sidecars.launchWillRestore(directory: directory)
    _ = sidecars.writers.writer(for: held, fresh: false, sidecars: sidecars)

    let directory = directory!

    sidecars.run(
      AppletMaintenanceContext(
        directory: directory, phase: .quit,
        descriptions: { LayoutDescriptionScan.scan(directory: directory, type: $0) }))

    XCTAssertTrue(exists(heldFile))
    XCTAssertFalse(exists(other))
  }

  /// Catches a quit tidy on the main thread that lists a folder of any size. A folder past the
  /// quit's bound keeps every file until a launch tidies it.
  func testTheQuitTidyLeavesAFolderPastItsBoundAlone() throws {
    try write(layout(pane(1)))

    for _ in 0...CanvasSidecarSweep.maxQuitEntries { try plantFile(UUID()) }

    XCTAssertEqual(sweep(.quit), [])
    XCTAssertEqual(sweep().count, CanvasSidecarSweep.maxQuitEntries + 1)
  }

  /// Catches a tidy that deletes names it does not own. Only the scene file's own form goes.
  func testOtherNamesAreNeverTouched() throws {
    try write(layout(pane(1)))

    let id = UUID().uuidString
    let others = try [
      "notes.txt", "\(id).json", "\(id).v2.json.bak", "\(id).v.json", "\(id).vx.json",
      "not-a-uuid.v2.json", "\(id.lowercased()).v2.jsonx", ".DS_Store",
      "\(id).v2.json.tmp-abc",
    ].map(plantOther)

    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent("\(UUID().uuidString).v2.json"),
      withIntermediateDirectories: true)

    XCTAssertEqual(sweep(), [])
    XCTAssertEqual(sweep(.quit), [])
    XCTAssertTrue(others.allSatisfy(exists))
  }

  /// Catches a launch tidy that removes a file a pane of this launch wrote before the layout named
  /// it. A file newer than the launch stays at launch, and goes at quit when still unnamed.
  func testTheLaunchTidySparesFilesNewerThanTheLaunch() throws {
    try write(layout(pane(1)))

    let started = Date(timeIntervalSinceNow: -60)
    let newer = try plantFile(UUID(), at: Date())

    XCTAssertEqual(sweep(.launch(startedAt: started)), [])
    XCTAssertTrue(exists(newer))
    XCTAssertEqual(sweep(.quit), [newer.lastPathComponent])
  }

  /// Catches temporary files a crash left that pile up, and a tidy that removes a write in flight.
  /// The launch removes an old temporary file of another process, and keeps this process's own and
  /// a new one. The quit removes none.
  func testTheLaunchRemovesOnlyOldTemporaryFilesOfOtherProcesses() throws {
    try write(layout(pane(1)))

    let base = "\(UUID().uuidString).v2.json"
    let stale = try plantOther("\(base).tmp-1")
    let own = try plantOther("\(base).tmp-\(getpid())")

    XCTAssertEqual(sweep(.quit), [])
    XCTAssertTrue(exists(stale))
    XCTAssertEqual(sweep(), [stale.lastPathComponent])
    XCTAssertTrue(exists(own))
  }

  /// Catches a tidy that makes the folder it tidies.
  func testATidyWithNoFolderMakesNothing() throws {
    try FileManager.default.removeItem(at: folder)
    try write(layout(pane(1)))

    XCTAssertEqual(sweep(), [])
    XCTAssertEqual(sweep(.quit), [])
    XCTAssertFalse(exists(folder))
  }

  // MARK: Nothing goes

  /// Catches a tidy that trusts a partial read. Each case leaves some layout or some canvas
  /// description unread, so the unnamed file must stay through both tidies.
  func testNothingGoesWhenAnyLayoutOrCanvasDescriptionCannotBeRead() throws {
    let named = UUID()
    let good = canvasPane(1, names: named)

    let cases: [(String, [(String, String)])] = [
      ("an unreadable current layout", [("layout.json", "{not json")]),
      ("an unreadable kept copy", [("layout.json", layout(good)), ("layout.kept-1.json", "{")]),
      ("a newer schema", [("layout.json", layout(good, version: 99))]),
      (
        "a newer kept copy",
        [("layout.json", layout(good)), ("layout.kept-2.json", layout(good, version: 7))]
      ),
      (
        "a kept window",
        [
          (
            "layout.json",
            #"{"version":6,"windows":[{"tree":\#(good),"highWaterMark":1,"tabs":[]}]}"#
          )
        ]
      ),
      (
        "a kept node",
        [("layout.json", layout(split(3, good, #"{"kind":"stack","id":2,"panes":[]}"#)))]
      ),
      (
        "a node with a member this build keeps unread",
        [
          (
            "layout.json",
            layout(
              #"{"kind":"pane","id":1,"applet":{"type":"canvas","version":2,"payload":{}},"pinned":true}"#
            )
          )
        ]
      ),
      (
        "a top-level member this build keeps unread",
        [("layout.json", #"{"version":6,"windows":[],"held":[\#(good)]}"#)]
      ),
      (
        "a newer canvas description",
        [
          (
            "layout.json",
            layout(
              #"{"kind":"pane","id":1,"applet":{"type":"canvas","version":3,"payload":{}}}"#)
          )
        ]
      ),
      (
        "a malformed canvas payload",
        [
          (
            "layout.json",
            layout(
              #"{"kind":"pane","id":1,"applet":{"type":"canvas","version":2,"#
                + #""payload":{"sidecar":"nope"}}}"#)
          )
        ]
      ),
      (
        "a version 2 canvas payload with more",
        [
          (
            "layout.json",
            layout(
              #"{"kind":"pane","id":1,"applet":{"type":"canvas","version":2,"#
                + #""payload":{"sidecar":"\#(named.uuidString)","more":1}}}"#)
          )
        ]
      ),
      (
        "a pane with no type",
        [("layout.json", layout(#"{"kind":"pane","id":1,"applet":{"version":1,"payload":{}}}"#))]
      ),
    ]

    for (what, files) in cases {
      for name in try FileManager.default.contentsOfDirectory(atPath: directory.path)
      where name.hasPrefix("layout") {
        try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
      }

      for (name, text) in files { try write(text, as: name) }

      let unnamed = try plantFile(UUID())

      XCTAssertEqual(sweep(), [], what)
      XCTAssertEqual(sweep(.quit), [], what)
      XCTAssertTrue(exists(unnamed), what)
    }
  }
}
