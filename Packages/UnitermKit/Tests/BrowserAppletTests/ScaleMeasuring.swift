import BrowserModel
import XCTest

/// What the browser's scale tests share. They time work, print milliseconds, and assert counts.
/// Each runs only when its own environment variable is set.
protocol ScaleMeasuring: XCTestCase {}

extension ScaleMeasuring {
  func requireCostGate(_ variable: String) throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment[variable] != nil, "set \(variable) to measure")
  }

  /// A 50-byte URL and a 25-character title, the shape the proposal's first measurement used.
  func records(_ count: Int) -> [BrowserDescription.Tab] {
    (0..<count).map {
      .init(
        url: "https://example.test/page/" + String(format: "%024d", $0),
        title: "Tab title number " + String(format: "%08d", $0))
    }
  }

  func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000
      + Double(duration.components.attoseconds) / 1_000_000_000_000_000
  }

  func time(_ work: () -> Void) -> Double {
    milliseconds(ContinuousClock().measure(work))
  }

  /// The smallest of several runs of work that repeats with the same result.
  func fastest(_ runs: Int = 5, _ work: () -> Void) -> Double {
    (0..<runs).map { _ in time(work) }.min() ?? 0
  }

  func format(_ value: Double) -> String {
    String(format: "%.3f", value)
  }
}
