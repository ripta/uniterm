import AppletKit
import Foundation
import PaneModel
import XCTest

@testable import LayoutKit

/// The scan a tidy reads before it removes an applet's files beside the layout.
final class LayoutDescriptionScanTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-scan-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func canvas(_ id: UInt64, _ name: String) -> SavedNode {
    .pane(
      id: NodeID(rawValue: id),
      applet: AppletDescription(
        type: "canvas", version: 2, payload: .object(["sidecar": .string(name)])))
  }

  private func browser(_ id: UInt64, tabs: Int) -> SavedNode {
    .pane(
      id: NodeID(rawValue: id),
      applet: AppletDescription(
        type: "browser", version: 4,
        payload: .object([
          "tabs": .array(
            (0..<tabs).map { .object(["url": .string("https://example.com/\($0)")]) })
        ])))
  }

  private func plant(_ layout: SavedLayout, as name: String = "layout.json") throws {
    try LayoutCodec.encode(layout).write(to: directory.appendingPathComponent(name))
  }

  private func window(_ tree: SavedNode) -> SavedWindow {
    SavedWindow(
      frame: CGRect(x: 0, y: 0, width: 900, height: 600), screen: nil, tree: tree,
      focusedPane: nil, highWaterMark: 20)
  }

  /// Catches a walk that misses a pane inside a split or a group, in a second window, or in a
  /// kept-aside copy. Every canvas description comes back, and no other type's.
  func testTheScanFindsEveryDescriptionOfItsTypeInEveryLayoutFile() throws {
    try plant(
      SavedLayout(windows: [
        window(
          .split(
            id: NodeID(rawValue: 9), axis: .row,
            children: [
              SavedChild(node: canvas(1, "a"), weight: 0.5),
              SavedChild(
                node: .group(
                  id: NodeID(rawValue: 8), source: nil, members: [NodeID(rawValue: 2)],
                  node: canvas(2, "b")), weight: 0.5),
            ])),
        window(browser(3, tabs: 2)),
      ]))
    try plant(SavedLayout(windows: [window(canvas(1, "c"))]), as: "layout.kept-1.json")

    guard
      case .complete(let found) = LayoutDescriptionScan.scan(directory: directory, type: "canvas")
    else { return XCTFail("the scan was incomplete") }

    XCTAssertEqual(found.count, 3)

    for name in ["a", "b", "c"] {
      XCTAssertTrue(found.contains { $0.payload == .object(["sidecar": .string(name)]) }, name)
    }
    XCTAssertTrue(found.allSatisfy { $0.version == 2 })
  }

  /// Catches a scan that decodes every applet's payload into values. Only the canvas payloads are
  /// decoded. The system parser's check that each file is JSON still reads every payload, so this
  /// proves no decode, not that a large browser payload costs nothing.
  func testTheScanDecodesNoOtherAppletsPayload() throws {
    try plant(
      SavedLayout(windows: [
        window(
          .split(
            id: NodeID(rawValue: 9), axis: .row,
            children: [
              SavedChild(node: browser(1, tabs: 20_000), weight: 0.5),
              SavedChild(node: canvas(2, "a"), weight: 0.5),
            ]))
      ]))

    LayoutDescriptionScan.resetPayloadDecodes()

    _ = LayoutDescriptionScan.scan(directory: directory, type: "canvas")

    XCTAssertEqual(LayoutDescriptionScan.payloadDecodes, 1)
  }

  /// Catches a scan that says complete where the layout reader keeps something unread, which could
  /// hide a description from the tidy. Wherever the scan is complete, the reader finds the same
  /// descriptions of the type and keeps no window or node as bytes.
  func testACompleteScanAgreesWithTheLayoutReader() throws {
    let documents = [
      #"{"version":6,"windows":[{"highWaterMark":3,"tree":{"kind":"pane","id":1,"applet":{"type":"canvas","version":2,"payload":{}}}}]}"#,
      #"{"version":1,"windows":[{"highWaterMark":3,"tree":{"kind":"pane","id":1,"applet":{"type":"canvas","version":1,"payload":{}}}}]}"#,
      #"{"version":6,"windows":[{"highWaterMark":3,"tree":{"kind":"stack","id":1}}]}"#,
      #"{"version":6,"windows":[{"highWaterMark":3,"tabs":1,"tree":{"kind":"pane","id":1,"applet":{"type":"x","version":1,"payload":1}}}]}"#,
      #"{"version":6,"windows":[],"extra":{}}"#,
      #"{"version":6,"windows":[{"highWaterMark":3,"tree":{"kind":"split","id":4,"axis":"row","children":[{"weight":1,"node":{"kind":"pane","id":1,"applet":{"type":"canvas","version":2,"payload":{"sidecar":"x"}}}},{"weight":1,"node":{"kind":"pane","id":2,"applet":{"type":"t","version":1,"payload":{}}}}]}}]}"#,
    ]

    for document in documents {
      let data = Data(document.utf8)
      let scan: [SavedDescriptionPayload]

      do {
        scan = try LayoutDescriptionScan.descriptions(
          in: data, type: "canvas", migrations: .standard)
      } catch {
        continue
      }

      let layout = try LayoutCodec.decode(data)
      let read = layout.windows.flatMap { descriptions(in: $0.tree) }

      XCTAssertEqual(layout.windows.count, layout.entries.count, document)
      XCTAssertTrue(layout.keptMembers.isEmpty, document)
      XCTAssertFalse(layout.windows.contains { $0.tree.holdsKeptNode }, document)
      XCTAssertEqual(read, scan, document)
    }
  }

  private func descriptions(in node: SavedNode) -> [SavedDescriptionPayload] {
    switch node {
    case .pane(_, let applet, _):
      return applet.type == "canvas"
        ? [SavedDescriptionPayload(version: applet.version, payload: applet.payload)] : []

    case .split(_, _, let children): return children.flatMap { descriptions(in: $0.node) }
    case .group(_, _, _, _, let inner): return descriptions(in: inner)
    case .kept: return []
    }
  }

  /// Catches a bounded scan that reads past its bound. A folder with more files than the limit, and
  /// one whose files hold more bytes than it, each answer incomplete with no payload decoded. Within
  /// the limit the same folder reads complete.
  func testABoundedScanPastItsLimitReadsNothing() throws {
    for index in 1...3 {
      try plant(
        SavedLayout(windows: [window(canvas(1, "c\(index)"))]), as: "layout.kept-\(index).json")
    }

    let size = try Data(contentsOf: directory.appendingPathComponent("layout.kept-1.json")).count

    for limit in [
      LayoutDescriptionScan.Limit(maxFiles: 2, maxBytes: 1 << 20),
      LayoutDescriptionScan.Limit(maxFiles: 10, maxBytes: size * 3 - 1),
    ] {
      LayoutDescriptionScan.resetPayloadDecodes()

      guard
        case .incomplete = LayoutDescriptionScan.scan(
          directory: directory, type: "canvas", limit: limit)
      else { return XCTFail("a scan past \(limit) read as complete") }

      XCTAssertEqual(LayoutDescriptionScan.payloadDecodes, 0, "\(limit)")
    }

    guard
      case .complete(let found) = LayoutDescriptionScan.scan(
        directory: directory, type: "canvas",
        limit: LayoutDescriptionScan.Limit(maxFiles: 3, maxBytes: size * 3))
    else { return XCTFail("a scan within its limit was incomplete") }

    XCTAssertEqual(found.count, 3)
    XCTAssertEqual(LayoutDescriptionScan.Limit.quit, .init(maxFiles: 64, maxBytes: 32 << 20))
  }

  /// Catches a scan that reads a folder with no layout as incomplete forever, or one that reads a
  /// file it cannot parse as complete.
  func testAFolderWithNoLayoutIsCompleteAndAnUnparsableOneIsNot() throws {
    XCTAssertEqual(
      LayoutDescriptionScan.scan(directory: directory, type: "canvas"), .complete([]))

    try Data("{\"version\":6,\"windows\":[".utf8).write(
      to: directory.appendingPathComponent("layout.kept-3.json"))

    guard case .incomplete = LayoutDescriptionScan.scan(directory: directory, type: "canvas")
    else { return XCTFail("a damaged kept copy read as complete") }
  }
}
