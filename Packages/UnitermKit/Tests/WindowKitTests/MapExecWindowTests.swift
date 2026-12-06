import AppKit
import AppletKit
import ExecTestSupport
import PaneModel
import ScriptHost
import ScriptWire
import XCTest

@testable import MapViewerApplet
@testable import WindowKit

/// Real windows whose panes hold a real map, a real driver process, and the window side of the host
/// API. The package tests of the map prove each command. These prove the path from a driver's
/// stdout, or a script's call, to the map's layers, and that a driver or caller written for another
/// schema version never reaches them.
@MainActor
final class MapExecWindowTests: XCTestCase {
  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func mapPane(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController
  ) throws -> (pane: NodeID, map: MapViewerApplet) {
    fixture.nextIsMap = true
    controller.openPane(.terminalShell, axis: .row)

    let pane = controller.focusedPane

    return (pane, try XCTUnwrap(controller.paneArea.applet(for: pane) as? MapViewerApplet))
  }

  /// Catches a driven map that shows the authority marker. The driver commands its own pane
  /// through its attached channel, and no connection is acting for it, so the map's one tab carries
  /// no marker whether the pane is disconnected or remote-controlled.
  func testADrivenMapCarriesNoAuthorityMarker() throws {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }

    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    XCTAssertNil(map.publishedTabs.first.markers[.authority])

    controller.enableRemoteControl(pane)

    XCTAssertEqual(controller.paneAuthority(for: pane).owners, [])
    XCTAssertNil(map.publishedTabs.first.markers[.authority])
  }

  /// Catches a real map pane that shows only one of its two markers when a granted owner can
  /// address it and a driver is attached. Its one tab carries both in kind order, and the window
  /// draws both beside the badge.
  func testARealMapCarriesTheAuthorityMarkerAndTheChipInOrder() throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    controller.enableRemoteControl(pane)
    map.authorityDidChange(
      PaneAuthority(owners: [AppletCaller(grant: "connection 9")], drivers: ["perl (driver)"]))

    XCTAssertEqual(map.publishedTabs.first.markers.ordered.map(\.kind), [.authority, .chip])
    XCTAssertEqual(
      controller.paneArea.paneView(for: pane)?.paneMarkers.map(\.kind), [.authority, .chip])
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

  private func pin(_ id: String, _ latitude: Double, _ longitude: Double) -> String {
    #"{"id":"\#(id)","coordinate":{"latitude":\#(latitude),"longitude":\#(longitude)},"label":"Pin \#(id)"}"#
  }

  private func run(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, _ pane: NodeID,
    mode: String = "script", schema: String = "0.0", _ messages: [String]
  ) throws {
    try controller.declareExecDriver(
      ExecDeclaration(
        arguments: ExecTestDriver.arguments(mode, type: "map-viewer", schema: schema, messages),
        directory: nil, environmentKeys: []),
      for: pane)
    controller.runExecDriver(pane)
    fixture.windows.launchAuthority.decide(
      try XCTUnwrap(fixture.windows.launchAuthority.requests.first?.id), .allowOnce)
  }

  /// Catches a driver whose stdout never reaches the map's document, a map that asks to be confirmed
  /// on close while its driver runs, and a remote caller that reaches a different map. The driver
  /// replaces its pins under a prefix with set-pins, a script run again replaces its own, and a
  /// remote add-pin lands in the same document through the same dispatch. The pins are unsaved
  /// work, so closing the pane asks.
  func testADriverPlacesPinsAndARemoteCallerReachesTheSameMap() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)
    let layer =
      #"{"name":"set-pins","arguments":{"prefix":"trucks","pins":[\#(pin("trucks/a", 1, 2)),\#(pin("trucks/b", 3, 4))]}}"#
    let rerun =
      #"{"name":"set-pins","arguments":{"prefix":"trucks","pins":[\#(pin("trucks/c", 5, 6))]}}"#
    let add = #"{"name":"add-pin","arguments":\#(pin("drones/d", 7, 8))}"#

    try run(fixture, controller, pane, [layer, add, rerun])

    await waitUntil("the driver finishes its commands") {
      map.storedPinIDs == ["drones/d", "trucks/c"]
    }

    XCTAssertFalse(map.isRunningSomething, "closing a map with a driver asks nothing")
    XCTAssertNotNil(map.unsavedWork, "a driver's pins are unsaved work")
    XCTAssertEqual(controller.control(of: pane).driver, .exec)

    do {
      _ = try await fixture.command(
        controller, pane, "clear-pins", #"{"prefix":"trucks"}"#, type: "map-viewer",
        version: ScriptSchemaVersion(major: 0))
      XCTFail("a disconnected pane took a remote command")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
    }

    controller.enableRemoteControl(pane)

    let reply = try await fixture.command(
      controller, pane, "add-pin",
      #"{"id":"trucks/e","coordinate":{"latitude":9,"longitude":10}}"#, type: "map-viewer",
      version: ScriptSchemaVersion(major: 0))

    XCTAssertEqual(reply, .record(["created": .bool(true)]))
    XCTAssertEqual(Set(map.storedPinIDs), ["trucks/c", "trucks/e", "drones/d"])

    for version in [
      ScriptSchemaVersion(major: 1), ScriptSchemaVersion(major: 0, minor: 1),
      ScriptSchemaVersion(major: 2),
    ] {
      do {
        _ = try await fixture.command(
          controller, pane, "clear-pins", #"{"prefix":"trucks"}"#, type: "map-viewer",
          version: version)
        XCTFail("\(version) ran")
      } catch let error as ScriptCallError {
        XCTAssertEqual(error.kind, .unsupported)
      }
    }

    XCTAssertEqual(Set(map.storedPinIDs), ["trucks/c", "trucks/e", "drones/d"])

    do {
      _ = try await fixture.command(
        controller, pane, "clear", "{}", type: "map-viewer",
        version: ScriptSchemaVersion(major: 0))
      XCTFail("a retired command ran")
    } catch let error as ScriptCallError {
      XCTAssertTrue(error.text.contains("clear-pins"), error.text)
    }

    XCTAssertEqual(Set(map.storedPinIDs), ["trucks/c", "trucks/e", "drones/d"])
  }

  /// Catches a driver reaching the document of a map that shows a user's file. An exec driver holds
  /// no read grant, so its add-pin is refused and the document stays as the file was. A command
  /// the gate does not cover, sent after it, still runs, which proves the refused one was
  /// delivered first.
  func testADriverWithNoReadGrantCannotEditAMapThatShowsAFile() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-map-driver-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }

    let file = folder.appendingPathComponent("places.geojson")

    try Data(#"{"type":"FeatureCollection","features":[]}"#.utf8).write(to: file)
    map.replaceSource(with: file, startDirectory: folder.path)
    await map.opening?.value

    let before = map.document
    let region =
      #"{"name":"set-region","arguments":{"center":{"latitude":10,"longitude":10},"span":{"latitude-delta":1,"longitude-delta":1}}}"#

    try run(
      fixture, controller, pane,
      [#"{"name":"add-pin","arguments":\#(pin("trucks/x", 1, 2))}"#, region])

    await waitUntil("the driver's later command runs") { map.record.region != nil }

    XCTAssertEqual(map.document, before)
    XCTAssertNil(map.unsavedWork)
  }

  /// Catches a driver written for another schema version, or one that refuses the app's hello,
  /// that still places a pin. Each driver sends an add that must never land.
  func testADriverOnAnotherSchemaOrOneThatRefusesTheAppPlacesNothing() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let add = #"{"name":"add-pin","arguments":\#(pin("x/1", 1, 2))}"#

    let cases: [(mode: String, schema: String, needle: String)] = [
      ("script", "2.0", "schema version 2.0"),
      ("script", "1.0", "schema version 1.0"),
      ("script", "0.1", "schema version 0.1"),
      ("refuse", "0.0", "needs exec protocol 9"),
    ]

    for (mode, schema, needle) in cases {
      let (pane, map) = try mapPane(fixture, controller)

      try run(fixture, controller, pane, mode: mode, schema: schema, [add])

      await waitUntil("\(mode) \(schema) ends") {
        if case .ended? = controller.execAttachments[pane]?.state { return true }
        return false
      }

      // The channel refuses the hello and ends before it ever connects. It handles a command only
      // while connected, and the end is final, so nothing after the end can reach the map.
      XCTAssertNil(map.document, "\(mode) \(schema) placed a pin")

      if case .ended(let why)? = controller.execAttachments[pane]?.state {
        XCTAssertTrue(why.contains(needle), "\(mode) \(schema): \(why)")
      }
    }
  }

  /// Catches a script call past the argument bound that reaches the map. The wire cuts a call at
  /// 32 KiB, so a full command of ordinary pins arrives as text that is not JSON, and the window
  /// refuses it before the map sees a command.
  func testAScriptCallPastTheArgumentBoundIsRefusedBeforeTheMap() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    controller.enableRemoteControl(pane)

    let cut = String(
      #"{"prefix":"big","pins":["#
        + (0..<2_000).map { pin("big/p\($0)", 1, 2) }.joined(separator: ",") + "]}"
    )
    .prefix(ScriptProtocol.maxCommandArgumentBytes)

    do {
      _ = try await fixture.command(
        controller, pane, "set-pins", String(cut), type: "map-viewer",
        version: ScriptSchemaVersion(major: 0))
      XCTFail("a cut call ran")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .badArgument)
    }

    XCTAssertNil(map.document)
  }
}

extension MapViewerApplet {
  /// The stored IDs of the document's features, sorted.
  fileprivate var storedPinIDs: [String] {
    guard let document,
      let root = try? JSONSerialization.jsonObject(with: document) as? [String: Any],
      let features = root["features"] as? [[String: Any]]
    else { return [] }

    return features.compactMap { ($0["properties"] as? [String: Any])?["uniterm:id"] as? String }
      .sorted()
  }
}
