import Foundation
import ScriptWire
import StatusKit
import XCTest

@testable import WindowKit

/// The wire limits that bound one command, and the budget text in `docs/scripting.md`. A change to
/// either side shows here. They cannot prove the docs' sentences are true, which a reviewer reads.
final class ProgramBudgetDocsTests: XCTestCase {
  private func budgetDocs() throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let whole = try String(
      contentsOf: root.appendingPathComponent("docs/scripting.md"), encoding: .utf8)
    let start = try XCTUnwrap(whole.range(of: "\n## Budgets\n"), "the section is gone")
    let rest = whole[start.upperBound...]

    return String(rest[..<(rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex)])
  }

  /// Catches a wire limit that changes while the budget leans on it. One command spends one turn,
  /// so the size of a command is bounded by these two limits alone.
  func testTheWireLimitsThatBoundOneCommandArePinned() {
    XCTAssertEqual(OpenBegin.maxPaths, 256)
    XCTAssertEqual(LayoutRequest.maxLeaves, 16)
  }

  /// Catches docs that name a different limit than the code, or a refusal that reads otherwise.
  func testTheDocsNameTheLimitsTheKindsAndTheRefusals() throws {
    let docs = try budgetDocs()

    XCTAssertTrue(docs.contains("at most \(OpenBegin.maxPaths) paths"), "the path limit")
    XCTAssertTrue(docs.contains("at most \(LayoutRequest.maxLeaves) panes"), "the pane limit")
    XCTAssertTrue(docs.contains("`rate-limited`"))
    XCTAssertTrue(docs.contains("exits 80"))

    for kind in ProgramBudgetKind.allCases {
      XCTAssertTrue(docs.contains("`\(kind.rawValue)`"), "\(kind) is not named")
    }

    XCTAssertTrue(docs.contains(ProgramBudgetKind.keyboard.refusalText), "the refusal text")

    let sources: [ProgramBudgetSource] = [
      ProgramBudgetSource(key: "k", name: "deploy", window: nil, pane: nil),
      ProgramBudgetSource(
        key: "k", name: "Terminal session in Pane 3", window: nil, pane: 3, style: .openAllowance),
      ProgramBudgetSource(key: "k", name: "Launcher", window: nil, pane: nil, style: .sendingApp),
    ]
    let flat = docs.replacingOccurrences(of: "\n> ", with: " ")

    for source in sources {
      XCTAssertTrue(
        flat.contains(source.limitLine(for: source.name == "deploy" ? .keyboard : .opening)),
        source.name)
    }
  }
}
