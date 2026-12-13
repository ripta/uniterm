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

/// A real Janet script in a real helper process waits for a click on a real canvas, and measures
/// text on one, over the real listener and host. The canvas's own tests prove `next-clicks` and
/// `measure-text` through the dispatcher. This is the path a script takes, including the script
/// wire, the held reply, and the Janet reply reader.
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

  /// Lays out a canvas beside the script's pane and measures three strings: a short one, a longer
  /// one, and the longer one wrapped narrower than itself. It prints whether the longer one
  /// measures wider, and the wrapped one's line count. Font sizes hang on the machine, so it prints
  /// relations, not widths.
  static let measureScript = """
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

    (def got
      (uniterm/send-command canvas :canvas [0 0] :measure-text
        {:strings [{:text "ab"}
                   {:text "ab ab ab ab"}
                   {:text "ab ab ab ab" :wrap-width 30}]}))
    (def [short long wrapped] (got :sizes))

    (print (> (long :width) (short :width)) " " (> (wrapped :lines) 1))
    """

  /// Lays out a canvas beside the script's pane, draws a text shape of 2,048 lines, commits, and
  /// exports it. It reads the SVG a chunk at a time until a read answers with no bytes. It prints
  /// the size it joined, whether that took more than one chunk, and whether the file starts with
  /// `<svg`.
  static let exportScript = """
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
      (uniterm/send-command canvas :canvas [0 0] name arguments))

    (send :add {:layer "n"
                :shapes [{:type "text" :id "t" :anchor {:x 10 :y 20}
                          :text (string/repeat "x\\n" 2048)}]})
    (send :commit {})

    (def handle ((send :export-svg {}) :handle))
    (def out @"")
    (var chunks 0)
    (var done false)

    (while (not done)
      (def data ((send :read-result {:handle handle :offset (length out)}) :data))

      (if (zero? (length data))
        (set done true)
        (do
          (buffer/push out data)
          (++ chunks))))

    (print (length out) " " (> chunks 1) " " (string/has-prefix? "<svg " out))
    """

  /// Catches any break on the path from a script's export to the bytes it reads: the handle, the
  /// held read, the bytes a reply carries to a script, and the Janet reply reader. The size the
  /// script joined matches the user's Export as SVG of the same canvas.
  func testAScriptExportsTheSceneAndReadsItInChunks() async throws {
    let (canvas, run) = try startScript(Self.exportScript, named: "export.janet")
    let (status, output, errors) = try await run.value
    let userFile = FileManager.default.temporaryDirectory
      .appendingPathComponent("canvas-script-\(UUID().uuidString).svg")

    addTeardownBlock { try? FileManager.default.removeItem(at: userFile) }

    XCTAssertEqual(status, 0, errors)

    canvas.exporting.choose = { _, _ in SavePanelChoice(url: userFile, contentType: .svg) }
    await canvas.exportSVG()

    let user = try Data(contentsOf: userFile)

    XCTAssertEqual(output, "\(user.count) true true\n", errors)
  }

  /// Catches any break on the path from a script's `measure-text` to its reply: the script wire,
  /// the immediate reply, and the Janet reply reader. The canvas's own tests prove the sizes.
  func testAScriptMeasuresText() async throws {
    let (_, run) = try startScript(Self.measureScript, named: "measure.janet")
    let (status, output, errors) = try await run.value

    XCTAssertEqual(status, 0, errors)
    XCTAssertEqual(output, "true true\n", errors)
  }

  /// Starts a host and a window with a scripting pane, and runs `script` in a real helper. The
  /// layout's canvas pane is the returned applet, so a test can act on it.
  private func startScript(_ script: String, named name: String) throws -> (
    CanvasApplet, Task<(Int32, String, String), any Error>
  ) {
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

    let canvas = CanvasApplet()

    fixture.nextApplet = { canvas }

    let file = fixture.scratch.appendingPathComponent(name)
    try Data(script.utf8).write(to: file)

    let socket = host.instanceAddress

    return (canvas, Task { try await PresentationTests.run(script: file, socket: socket) })
  }

  /// Catches any break on the path from a canvas click to a waiting script: the held reply, the
  /// script wire, and the reply reader in the Janet shim. The script waits before the click, so
  /// the reply it reads is the one the click completed.
  func testAScriptWaitsForAClickAndGetsIt() async throws {
    let (canvas, run) = try startScript(Self.script, named: "clicks.janet")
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
