import AppKit
import AppletKit
import ExecDriver
import ExecTestSupport
import PaneModel
import XCTest

@testable import CanvasApplet
@testable import WindowKit

/// A canvas pane with a real exec driver, in a real window.
///
/// These prove that a driver draws on its own canvas through the exec wire, that its run's end marks
/// the scene as from an earlier run, that a Restart's first commit replaces it whole, that a click on
/// the driver's scene reaches it as an event over the exec wire, and that a driver's command over the
/// canvas's bound is refused as that one request while the driver goes on. They cannot prove what
/// the pane looks like on screen. `CanvasUITests` checks that.
@MainActor
final class CanvasWindowTests: XCTestCase {
  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) async {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out waiting until \(what)", file: file, line: line)
      }

      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func hasEnded(_ controller: MainWindowController, _ pane: NodeID) -> Bool {
    if case .ended? = controller.execAttachments[pane]?.state { return true }
    return false
  }

  private func rect(_ id: String, x: Int) -> String {
    #"{"type":"rect","id":"\#(id)","origin":{"x":\#(x),"y":10},"size":{"width":40,"height":30}}"#
  }

  private func add(_ shapes: [String], layer: String = "nodes") -> String {
    #"{"name":"add","arguments":{"layer":"\#(layer)","shapes":[\#(shapes.joined(separator: ","))]}}"#
  }

  private let commit = #"{"name":"commit","arguments":{}}"#

  /// Writes a driver script of one message per line, so a long message stays off the launch's argv.
  private func script(_ fixture: ExecPaneFixture, _ lines: [String]) throws -> ExecDeclaration {
    let file = fixture.scratch.appendingPathComponent("canvas-\(UUID().uuidString).jsonl")

    try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)

    return try ExecDeclaration(
      arguments: ExecTestDriver.arguments(
        "script-from-file", type: CanvasSchema.typeID, [file.path]),
      directory: nil, environmentKeys: [])
  }

  private func canvasPane(_ fixture: ExecPaneFixture) throws -> (
    MainWindowController, NodeID, CanvasApplet
  ) {
    let canvas = CanvasApplet()

    fixture.nextApplet = { canvas }

    let controller = try fixture.openWindow()
    let pane = controller.focusedPane

    XCTAssertTrue(controller.paneArea.applet(for: pane) === canvas)

    return (controller, pane, canvas)
  }

  /// Catches a driver that cannot draw on its own canvas, a run whose end leaves its scene live and
  /// taking clicks, and a Restart that inherits the earlier run's ids. The restarted run adds an id
  /// the earlier scene holds, and its first commit replaces the scene whole.
  func testADriverDrawsAndARestartReplacesTheEarlierRunsScene() async throws {
    let fixture = try makeFixture()
    let (controller, pane, canvas) = try canvasPane(fixture)
    let authority = fixture.windows.launchAuthority

    try controller.declareExecDriver(
      script(fixture, [add([rect("a", x: 10), rect("b", x: 80)]), commit]), for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the driver commits") { canvas.board.revision == 1 }

    XCTAssertEqual(canvas.board.scene.drawOrder.map(\.id), ["a", "b"])
    XCTAssertFalse(canvas.board.showsEarlierRun)

    let firstRun = try XCTUnwrap(controller.execAttachments[pane]?.ownGrant)

    XCTAssertEqual(canvas.board.clickRecipient, firstRun)

    controller.execAttachments[pane]?.channel?.close()

    await waitUntil("the run ends") { self.hasEnded(controller, pane) }

    XCTAssertTrue(canvas.board.showsEarlierRun, "the ended run's scene was not marked")
    XCTAssertNil(canvas.board.clickRecipient, "the ended run's scene still takes clicks")
    XCTAssertEqual(canvas.board.scene.shapeCount, 2, "the run's end blanked the pane")

    try controller.declareExecDriver(
      script(fixture, [add([rect("a", x: 200)]), commit]), for: pane)
    await controller.runSettled(pane)

    await waitUntil("the restarted run commits") { canvas.board.revision == 2 }

    XCTAssertEqual(canvas.board.scene.drawOrder.map(\.id), ["a"])
    XCTAssertFalse(canvas.board.showsEarlierRun)
    XCTAssertNotEqual(canvas.board.clickRecipient, firstRun)
  }

  /// Catches a canvas that pops out of its window with its driver's run still its owner, so the
  /// destination's next run is refused for good. The pop-out ends the run, and the canvas, now in
  /// the other window, hears its grant end and marks its scene as from an earlier run.
  func testPoppingOutACanvasEndsItsRunsOwnership() async throws {
    let fixture = try makeFixture()
    let (controller, pane, canvas) = try canvasPane(fixture)
    let authority = fixture.windows.launchAuthority

    // A window's only pane cannot pop out.
    controller.openPane(.terminalShell, axis: .row)

    try controller.declareExecDriver(script(fixture, [add([rect("a", x: 10)]), commit]), for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the driver commits") { canvas.board.revision == 1 }

    controller.popOutPane(pane)

    let destination = try XCTUnwrap(fixture.windows.controllers.last)

    XCTAssertTrue(destination.paneArea.applet(for: pane) === canvas)
    XCTAssertTrue(canvas.board.showsEarlierRun, "the moved canvas still names the ended run")
    XCTAssertNil(canvas.board.clickRecipient)
  }

  /// Catches a revoke that leaves a driver's staged changes on its own canvas, and one that marks
  /// the live run's scene as from an earlier run. The revoked driver keeps its pane. What it staged
  /// is gone, its committed scene stays live and takes clicks, and its next command hears of the
  /// revoke, which the applet's tests prove.
  func testARevokeDiscardsADriversStagedChangesAndKeepsItsSceneLive() async throws {
    let fixture = try makeFixture()
    let (controller, pane, canvas) = try canvasPane(fixture)
    let authority = fixture.windows.launchAuthority

    try controller.declareExecDriver(
      script(fixture, [add([rect("a", x: 10)]), commit, add([rect("b", x: 80)])]), for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)
    await controller.settleRun(pane)

    let grant = try XCTUnwrap(controller.execAttachments[pane]?.ownGrant)

    await waitUntil("the driver commits, then stages") {
      canvas.board.revision == 1 && canvas.board.hasStaged(grant)
    }

    controller.execAttachments[pane]?.capturePower = true
    controller.revokeController(pane)

    XCTAssertFalse(canvas.board.hasStaged(grant), "the revoke left the driver's staged changes")
    XCTAssertFalse(canvas.board.showsEarlierRun, "the live run's scene was marked as ended")
    XCTAssertEqual(canvas.board.clickRecipient, grant, "the live run's scene stopped taking clicks")
    XCTAssertEqual(canvas.board.scene.drawOrder.map(\.id), ["a"])
  }

  /// Catches a click that never reaches the driver over the exec wire, one whose event the channel
  /// drops for not fitting its schema, and one that carries no position, revision, or shape. The
  /// driver redraws on the click, as a program that answers clicks does.
  func testAClickOnAShapeReachesTheDriverAsAnEventAndItRedraws() async throws {
    let fixture = try makeFixture()
    let (controller, pane, canvas) = try canvasPane(fixture)
    let authority = fixture.windows.launchAuthority
    let clickable =
      #"{"type":"rect","id":"a","origin":{"x":10,"y":10},"size":{"width":40,"height":30},"#
      + #""style":{"clickable":true}}"#
    let marker =
      #"{"on-click":"a","name":"add","arguments":{"layer":"marks","shapes":["#
      + rect("marker", x: 200) + "]}}"
    let redraw = #"{"on-click":"a","name":"commit","arguments":{}}"#

    try controller.declareExecDriver(
      script(fixture, [add([clickable]), commit, marker, redraw]), for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the driver commits") { canvas.board.revision == 1 }

    let point = CGPoint(x: 30, y: 25).applying(canvas.canvas.sceneTransform)

    canvas.deliverClick(atViewPoint: point)

    await waitUntil("the driver redraws on the click") { canvas.board.revision == 2 }

    // The driver logs the click on stderr and redraws on stdout. The app reads the two pipes apart,
    // so the redraw can land before the log does.
    await waitUntil("the driver logs the click") {
      controller.statusCenter.history.contains { $0.text.hasPrefix("event data:") }
    }

    XCTAssertEqual(canvas.board.scene.drawOrder.map(\.id), ["a", "marker"])

    let history = controller.statusCenter.history.map(\.text)
    let data = try XCTUnwrap(history.first { $0.hasPrefix("event data:") }, "\(history)")

    XCTAssertTrue(history.contains("got event click"), "\(history)")
    XCTAssertTrue(data.contains(#""shape":"a""#), data)
    XCTAssertTrue(data.contains(#""revision":1"#), data)
    XCTAssertTrue(data.contains(#""x":"#) && data.contains(#""y":"#), data)

    let grant = try XCTUnwrap(controller.execAttachments[pane]?.ownGrant)
    let sent = try XCTUnwrap(canvas.clicks.queue(of: grant)?.read(after: 0).clicks.first)

    XCTAssertEqual(sent.x, 30, accuracy: 0.01)
    XCTAssertEqual(sent.y, 25, accuracy: 0.01)
  }

  /// Catches a driver's export that does not reach it over the exec wire, whose chunks do not line
  /// up, or whose file differs from the user's. Three text shapes of 2,048 lines each make a file
  /// past one driver chunk of 512 KiB, so the driver reads it in more than one. The driver joins the
  /// chunks and writes them to a file, which matches the user's Export as SVG byte for byte.
  func testADriverExportsItsSceneInChunksAsTheUsersExportWritesIt() async throws {
    let fixture = try makeFixture()
    let (controller, pane, canvas) = try canvasPane(fixture)
    let authority = fixture.windows.launchAuthority
    let lines = String(repeating: #"x\n"#, count: 2048)
    let shapes = (0..<3).map { index in
      #"{"type":"text","id":"t\#(index)","anchor":{"x":10,"y":20},"text":"\#(lines)"}"#
    }
    let messages = fixture.scratch.appendingPathComponent("export-\(UUID().uuidString).jsonl")
    let written = fixture.scratch.appendingPathComponent("program-\(UUID().uuidString).svg")
    let userFile = fixture.scratch.appendingPathComponent("user-\(UUID().uuidString).svg")

    try [add(shapes), commit].joined(separator: "\n").write(
      to: messages, atomically: true, encoding: .utf8)
    try controller.declareExecDriver(
      ExecDeclaration(
        arguments: ExecTestDriver.arguments(
          "canvas-export", type: CanvasSchema.typeID, [messages.path, written.path]),
        directory: nil, environmentKeys: []), for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    // The driver logs after it writes the file, so its log line says the file is whole.
    await waitUntil("the driver writes its export", timeout: 30) {
      controller.statusCenter.history.contains { $0.text.hasPrefix("exported ") }
    }

    let program = try Data(contentsOf: written)

    canvas.exporting.choose = { _, _ in SavePanelChoice(url: userFile, contentType: .svg) }
    await canvas.exportSVG()

    let user = try Data(contentsOf: userFile)

    XCTAssertGreaterThan(user.count, ResultLimits.live.driverChunkBytes)
    XCTAssertEqual(program, user, "the driver's export is not the user's file")

    let history = controller.statusCenter.history.map(\.text)
    let chunk = ResultLimits.live.driverChunkBytes

    XCTAssertTrue(
      history.contains("exported \(user.count) bytes in 2 chunks at 0 \(chunk) \(user.count)"),
      "\(history)")
    XCTAssertTrue(history.contains("got event export-finished"), "\(history)")
  }

  /// Catches a driver's canvas command over the bound that runs, that is cut to fit, or that ends
  /// the driver. It fits one exec frame, and is refused as that one request with an error that
  /// names the bound. The driver's next add and commit land.
  func testADriversCommandOverTheCanvasBoundIsRefusedAndTheDriverGoesOn() async throws {
    let fixture = try makeFixture()
    let (controller, pane, canvas) = try canvasPane(fixture)
    let authority = fixture.windows.launchAuthority
    let text = String(repeating: "x", count: CanvasSchema.maxTextBytes)
    let big = (0..<40).map { index in
      #"{"type":"text","id":"t\#(index)","anchor":{"x":0,"y":0},"text":"\#(text)"}"#
    }

    XCTAssertLessThan(add(big).utf8.count, ExecProtocol.maxFrameBytes)
    XCTAssertGreaterThan(add(big).utf8.count, CanvasSchema.maxDriverArgumentBytes)

    try controller.declareExecDriver(
      script(fixture, [add(big), add([rect("after", x: 10)]), commit]), for: pane)
    await controller.runSettled(pane)
    authority.decide(try XCTUnwrap(authority.requests.first?.id), .allowInPane)

    await waitUntil("the driver commits after the refusal") { canvas.board.revision == 1 }

    // The driver sends every line before it reads an answer, and logs the refusal on stderr when it
    // does. So the commit can land before the refusal's log.
    await waitUntil("the driver logs the refusal") {
      controller.statusCenter.history.contains { $0.text.hasPrefix("error message:") }
    }

    XCTAssertEqual(canvas.board.scene.drawOrder.map(\.id), ["after"])
    XCTAssertFalse(hasEnded(controller, pane), "the refusal ended the driver")

    let history = controller.statusCenter.history.map(\.text)

    XCTAssertTrue(history.contains("got error bad-argument"), "\(history)")
    XCTAssertTrue(
      history.contains {
        $0.hasPrefix("error message:")
          && $0.contains("\(CanvasSchema.maxDriverArgumentBytes) bytes")
      }, "\(history)")
  }
}
