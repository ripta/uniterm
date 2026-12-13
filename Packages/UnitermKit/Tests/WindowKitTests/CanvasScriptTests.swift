import AppKit
import AppletKit
import Foundation
import ScriptHost
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import CanvasApplet
@testable import WindowKit

/// A real Janet script in a real helper process waits for a click on a real canvas, over the real
/// listener and host. The canvas's own tests prove `next-clicks` through the dispatcher. This is the
/// path a script takes, including the script wire, the held reply, and the Janet reply reader.
@MainActor
final class CanvasScriptTests: XCTestCase {
  /// Lays out a canvas beside the script's pane, draws a clickable box, commits, and waits for the
  /// user's next click. It prints the click's shape and revision, the cursor, and the drops.
  static let script = """
    (import uniterm)

    (def me (get (uniterm/list-windows) 0))
    (def layout
      (uniterm/request-layout
        (me :pane-id)
        {:split :row
         :children [{:pane-id (me :pane-id)}
                    {:open :canvas :control :remote-controlled}]}))

    (def [_ placed] (layout :panes))
    (def canvas (placed :tab-id))

    (defn send [name arguments]
      (def [ok result] (protect (uniterm/send-command canvas :canvas [0 0] name arguments)))

      (unless ok
        (error (if (struct? result)
                 (string name " failed: " (get result :kind) ": " (get result :message))
                 (string name " failed: " result))))

      result)

    (send :add {:layer "nodes"
                :shapes [{:type "rect" :id "box" :origin {:x 10 :y 10}
                          :size {:width 40 :height 30} :style {:clickable true}}]})
    (send :commit {})

    (def got (send :next-clicks {:timeout-ms 20000}))
    (def click (get (got :clicks) 0))

    (print (click :shape) " " (click :revision) " " (got :cursor) " " (got :dropped))
    """

  /// Catches any break on the path from a canvas click to a waiting script: the held reply, the
  /// script wire, and the reply reader in the Janet shim. The script waits before the click, so
  /// the reply it reads is the one the click completed.
  func testAScriptWaitsForAClickAndGetsIt() async throws {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let socketDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("cv-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: socketDirectory, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: socketDirectory) }

    let center = StatusCenter()
    let host = ScriptHost(
      listener: try ScriptListener.startWithoutCommandIdentityForTests(directory: socketDirectory),
      issueProducer: { center.requestProducer(for: $0) },
      windows: fixture.scripting)

    host.start()
    addTeardownBlock { @MainActor in host.stop() }
    fixture.windows.wireControllers(to: host)

    fixture.nextIsFake = true

    let controller = try fixture.openWindow()
    let sourcePane = controller.focusedPane

    fixture.nextIsFake = false
    controller.enableRemoteControl(sourcePane)
    TestSessionRoot.record(in: host, window: controller.scriptWindowID, pane: sourcePane)

    // The layout's canvas pane is this applet, so the test can click it.
    let canvas = CanvasApplet()

    fixture.nextApplet = { canvas }

    let file = fixture.scratch.appendingPathComponent("clicks.janet")
    try Data(Self.script.utf8).write(to: file)

    let socket = host.instanceAddress
    let run = Task { try await PresentationTests.run(script: file, socket: socket) }
    let deadline = Date().addingTimeInterval(30)

    while Date() < deadline, canvas.board.revision != 1 || canvas.clicks.waitCount != 1 {
      try await Task.sleep(for: .milliseconds(10))
    }

    guard canvas.clicks.waitCount == 1 else {
      run.cancel()

      let (status, output, errors) = try await run.value

      return XCTFail("the script never waited for a click: \(status) \(output) \(errors)")
    }

    canvas.deliverClick(atViewPoint: CGPoint(x: 30, y: 25).applying(canvas.canvas.sceneTransform))

    let (status, output, errors) = try await run.value

    XCTAssertEqual(status, 0, errors)
    XCTAssertEqual(output, "box 1 1 0\n", errors)
  }
}
