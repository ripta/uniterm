import CJanet
import Foundation
import XCTest

/// The cost of the diagram module's layered layout. A 200-node, 300-edge graph lays out in the
/// shim under the default sandbox, against the stand-in canvas of `ScriptCanvasJanetTests`. It
/// prints the time and the peak bytes the VM held, beside the same graph drawn with no layout and a
/// run that only makes a diagram. The layout's own memory is its peak less the drawn graph's.
///
/// The time is against the stand-in, so it leaves out the real canvas's round trips. The time spent
/// inside the stand-in prints too, so the script's own share shows.
///
/// It asserts counts only, never times or bytes. It runs only with UNITERM_CANVAS_LAYOUT_COST set,
/// as `make canvas-layout-cost` sets it.
final class CanvasLayoutCostTests: XCTestCase {
  private typealias Host = ScriptCanvasJanetTests.Host

  private struct Sample {
    var wallSeconds: Double
    var scriptSeconds: Double
    var janetSeconds: Double
    var peakBytes: Double
    var waypoints: Double
    var stagedBytes: Double
  }

  func testLayoutOf200NodesAnd300EdgesPrintsTimeAndPeakMemory() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["UNITERM_CANVAS_LAYOUT_COST"] != nil,
      "set UNITERM_CANVAS_LAYOUT_COST, as make canvas-layout-cost does")

    let graph = ScriptCanvasJanetTests.graphScript(nodes: 200, edges: 300)
    let started = "(def started (os/clock :monotonic))\n"
    let report =
      "(uniterm/send-command \"pane-1\" :canvas [0 0] :report "
      + "{:seconds (- (os/clock :monotonic) started)})\n"
    let runs: [(name: String, script: String, shapes: Int)] = [
      ("empty", "(def d (canvas/diagram \"pane-1\"))\n", 0),
      ("drawn", graph + started + "(canvas/graph d nodes edges)\n" + report, 500),
      (
        "laid out",
        graph + started
          + "(canvas/batch d (fn [] (canvas/graph d nodes edges) (canvas/layout d)))\n" + report,
        500
      ),
    ]

    print(
      "canvas layout cost: C optimized \(uniterm_janet_optimized() != 0 ? "yes" : "no"), "
        + "Janet \(String(cString: uniterm_janet_version()))")

    var peaks: [String: Double] = [:]

    for run in runs {
      var samples: [Sample] = []

      for _ in 0..<5 {
        let host = Host()

        uniterm_janet_reset_peak_bytes()

        let base = uniterm_janet_live_bytes()
        let start = DispatchTime.now().uptimeNanoseconds
        let outcome = ScriptCanvasJanetTests.runScript(run.script, host: host)
        let wall = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9

        XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
        XCTAssertEqual(host.canvas.committed.count, run.shapes, run.name)

        if run.shapes > 0 {
          XCTAssertEqual(host.canvas.commands.filter { $0 == "commit" }.count, 1, run.name)
        }

        let staged = host.canvas.sent.filter { ["add", "update", "remove"].contains($0.command) }
        let waypoints = host.canvas.committed.reduce(0) {
          $0 + ($1.shape["waypoints"] as? [Any] ?? []).count
        }

        samples.append(
          Sample(
            wallSeconds: wall,
            scriptSeconds: host.canvas.reports.last?["seconds"] as? Double ?? 0,
            janetSeconds: wall - host.standInSeconds,
            peakBytes: Double(uniterm_janet_peak_bytes() - base),
            waypoints: Double(waypoints),
            stagedBytes: Double(staged.reduce(0) { $0 + $1.bytes })))
      }

      peaks[run.name] = Self.spread(samples.map(\.peakBytes)).median

      print("canvas layout cost: \(run.name)")
      Self.line("wall seconds", samples.map(\.wallSeconds))
      Self.line("script seconds by os/clock", samples.map(\.scriptSeconds))
      Self.line("wall seconds less the stand-in", samples.map(\.janetSeconds))
      Self.line("peak bytes", samples.map(\.peakBytes))
      Self.line("waypoints", samples.map(\.waypoints))
      Self.line("staged bytes", samples.map(\.stagedBytes))
    }

    if let laid = peaks["laid out"], let drawn = peaks["drawn"], let empty = peaks["empty"] {
      print(
        "canvas layout cost: median peak over the drawn graph \(Int(laid - drawn)) bytes, "
          + "drawn graph over an empty run \(Int(drawn - empty)) bytes")
    }
  }

  private static func spread(_ values: [Double]) -> (min: Double, median: Double, max: Double) {
    let sorted = values.sorted()

    return (sorted.first ?? 0, sorted[sorted.count / 2], sorted.last ?? 0)
  }

  private static func line(_ name: String, _ values: [Double]) {
    let (least, median, most) = spread(values)

    print(
      "  \(name): min \(String(format: "%.4f", least)) median \(String(format: "%.4f", median)) "
        + "max \(String(format: "%.4f", most))")
  }
}
