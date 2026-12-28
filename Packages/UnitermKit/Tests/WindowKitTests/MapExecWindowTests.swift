import AppKit
import AppletKit
import ExecDriver
import ExecTestSupport
import GeoData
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
/// Holds a listing's build until a test opens it, and says when the build began.
private final class BuildGate: @unchecked Sendable {
  private let lock = NSLock()
  private var entered = false
  private var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  var hasEntered: Bool { lock.withLock { entered } }

  func hold() async {
    await withCheckedContinuation { continuation in
      lock.lock()
      entered = true

      if isOpen {
        lock.unlock()
        continuation.resume()
      } else {
        waiting.append(continuation)
        lock.unlock()
      }
    }
  }

  func open() {
    lock.lock()
    isOpen = true

    let all = waiting

    waiting = []
    lock.unlock()

    for continuation in all { continuation.resume() }
  }
}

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

    fixture.adopt(controller, pane, as: fixture.caller(controller, pane))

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

    let owner = AppletCaller(grant: "connection 9")

    map.tabOwners.set(owner, for: map.publishedTabs.first.id)
    map.authorityDidChange(PaneAuthority(owners: [owner], drivers: ["perl (driver)"]))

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
  ) async throws {
    try controller.declareExecDriver(
      ExecDeclaration(
        arguments: ExecTestDriver.arguments(mode, type: "map-viewer", schema: schema, messages),
        directory: nil, environmentKeys: []),
      for: pane)
    await controller.runSettled(pane)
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

    try await run(fixture, controller, pane, [layer, add, rerun])

    await waitUntil("the driver finishes its commands") {
      map.storedPinIDs == ["drones/d", "trucks/c"]
    }

    XCTAssertFalse(map.isRunningSomething, "closing a map with a driver asks nothing")
    XCTAssertFalse(map.unsavedWork.isEmpty, "a driver's pins are unsaved work")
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

    XCTAssertEqual(
      reply,
      .record([
        "created": .bool(true),
        "window-id": .string(fixture.windows.windowIdentity(controller.scriptWindowID)),
        "pane-id": .string(fixture.windows.paneIdentity(pane, in: controller.scriptWindowID)),
        "tab-id": .string(
          fixture.windows.placeIdentities.tab(
            map.publishedTabs.selected, in: pane, of: controller.scriptWindowID)),
      ]), "a reply names the tab it acted on")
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

    try await run(
      fixture, controller, pane,
      [#"{"name":"add-pin","arguments":\#(pin("trucks/x", 1, 2))}"#, region])

    await waitUntil("the driver's later command runs") { map.record.region != nil }

    XCTAssertEqual(map.document, before)
    XCTAssertTrue(map.unsavedWork.isEmpty)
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

      try await run(fixture, controller, pane, mode: mode, schema: schema, [add])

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

  // MARK: The listing

  private func program(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, _ pane: NodeID, _ name: String,
    _ arguments: String = "{}"
  ) async throws -> ScriptValue {
    try await fixture.command(
      controller, pane, name, arguments, type: "map-viewer",
      version: ScriptSchemaVersion(major: 0))
  }

  private static func whole(_ value: ScriptValue?) -> Int? {
    switch value {
    case .integer(let number)?: return Int(number)
    case .number(let number)?: return Int(number)
    default: return nil
    }
  }

  private func handleText(of reply: ScriptValue) throws -> String {
    guard case .record(let fields) = reply, case .string(let handle)? = fields["handle"] else {
      throw XCTSkip("no handle in \(reply)")
    }

    return handle
  }

  /// A document whose entries cost the most a page can carry: labels of 1,024 bytes of four-byte
  /// characters, 64-byte stored IDs, MultiPoint members with positions and coordinates, and plain
  /// points with a position and a coordinate.
  private func worstCaseDocument() -> Data {
    let label = String(repeating: "\u{1F600}", count: 256)
    var features: [String] = []

    for index in 0..<90 {
      let id = "pin/" + String(repeating: "i", count: 52) + String(format: "%08d", index)
      let longitude = 100.123456789012 + Double(index) / 1_000
      features.append(
        #"{"type":"Feature","properties":{"name":"\#(label)","uniterm:id":"\#(id)"},"geometry":{"type":"Point","coordinates":[\#(longitude),37.774929682054936]}}"#
      )
    }

    for index in 0..<90 {
      features.append(
        #"{"type":"Feature","properties":{"name":"\#(label)"},"geometry":{"type":"Point","coordinates":[-122.419415999\#(index),37.774929682054936]}}"#
      )
    }

    for index in 0..<30 {
      let members = (0..<6).map { "[-\(100 + index).123456789012,-\(10 + $0).987654321098]" }
      features.append(
        #"{"type":"Feature","properties":{"name":"\#(label)"},"geometry":{"type":"MultiPoint","coordinates":[\#(members.joined(separator: ","))]}}"#
      )
    }

    return Data(
      (#"{"type":"FeatureCollection","features":["# + features.joined(separator: ",") + "]}").utf8)
  }

  /// Catches a page that a script's reply refuses as too large, which would turn a listing into
  /// an error for exactly the maps that need one. Every page of a worst-case document goes through
  /// a script and passes the check the host applies to every reply, decodes back to what was sent,
  /// and the pages add up to the total with the largest page near the budget.
  func testEveryPinsPageFitsAScriptReply() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    controller.enableRemoteControl(pane)
    map.replaceDocument(with: worstCaseDocument(), registeringUndo: false)

    let handle = try handleText(of: try await program(fixture, controller, pane, "pins"))
    var offset = 0
    var total = Int.max
    var pages = 0
    var largest = 0

    while offset < total {
      let reply = try await program(
        fixture, controller, pane, "read-pins", #"{"handle":"\#(handle)","offset":\#(offset)}"#)
      let bytes = try reply.encoded()

      XCTAssertLessThanOrEqual(bytes.count, ScriptProtocol.maxReplyPayload, "page \(pages)")
      XCTAssertEqual(try ScriptValue.decode(bytes), reply, "a string was cut on the wire")

      guard case .record(let fields) = reply, case .array(let entries)? = fields["pins"],
        let count = Self.whole(fields["total"]), !entries.isEmpty
      else { return XCTFail("no page at \(offset): \(reply)") }

      total = count
      offset += entries.count
      pages += 1
      largest = max(largest, bytes.count)
    }

    XCTAssertEqual(total, 90 + 90 + 30 * 6)
    XCTAssertEqual(offset, total)
    XCTAssertGreaterThan(pages, 3)
    XCTAssertGreaterThan(largest, ScriptProtocol.maxReplyPayload * 3 / 4, "pages are far under")
  }

  /// Catches a script whose connection ends while the map still holds its listing, which would
  /// leave a snapshot of the document nobody can read or free. Another connection ending leaves it.
  func testAConnectionEndingFreesItsListing() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    controller.enableRemoteControl(pane)

    let handle = try handleText(of: try await program(fixture, controller, pane, "pins"))
    let read = #"{"handle":"\#(handle)"}"#

    _ = try await program(fixture, controller, pane, "read-pins", read)

    controller.controllerEnded(2)

    _ = try await program(fixture, controller, pane, "read-pins", read)

    XCTAssertEqual(map.listings.heldCount, 1, "another connection ending left the listing")

    controller.controllerEnded(1)

    XCTAssertEqual(map.listings.heldCount, 0, "the ended connection's listing was freed")

    do {
      _ = try await program(fixture, controller, pane, "read-pins", read)
      XCTFail("a connection that ended still read its listing")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .notFound, "the ended connection's tab is no longer its own")
    }
  }

  /// The pane's driver grant, as its commands carry it. A pane with no running driver has a grant
  /// no run holds.
  private func driverGrant(_ controller: MainWindowController, _ pane: NodeID) -> AppletCaller {
    controller.execAttachments[pane]?.ownGrant
      ?? ExecDriverChannel.caller(
        paneIdentity: controller.placeIdentities.pane(pane, in: controller.scriptWindowID), run: 0)
  }

  /// A `read-pins` of `handle` as the pane's driver sends it, through the window's dispatcher.
  /// `grant` is a run's grant the test kept, for a read after that run ended.
  private func driverRead(
    _ handle: String, _ controller: MainWindowController, _ pane: NodeID, _ map: MapViewerApplet,
    as kept: AppletCaller? = nil
  ) async -> Result<JSONValue, AppletCommandError>? {
    final class Box { var result: Result<JSONValue, AppletCommandError>? }

    let box = Box()
    let grant = kept ?? driverGrant(controller, pane)

    controller.dispatcher.submit(
      AppletCommandSubmission(
        appletType: MapViewerDescription.typeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: "read-pins", arguments: .object(["handle": .string(handle)])),
      to: map, authority: { nil }, reads: CommandReads(access: { .none }),
      caller: { CommandCaller(identity: grant, kind: .driver) },
      tab: map.publishedTabs.selected, reply: { box.result = $0 })

    let deadline = Date().addingTimeInterval(5)

    while box.result == nil, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }

    return box.result
  }

  private func isNotFound(_ result: Result<JSONValue, AppletCommandError>?) -> Bool {
    if case .failure(let error)? = result { return error.code == .notFound }

    return false
  }

  /// A driver run on a map whose build waits on a gate, with a `read-pins` of its own listing
  /// waiting on it. It returns once the build has started, so the listing and the wait are live.
  private func driverHoldingAListing(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, _ pane: NodeID,
    _ map: MapViewerApplet
  ) async throws -> BuildGate {
    let gate = BuildGate()

    map.listings.build = { data in
      await gate.hold()

      return try GeoJSONPatcher.listing(of: data)
    }

    addTeardownBlock { gate.open() }

    try await run(
      fixture, controller, pane,
      [
        #"{"name":"pins","arguments":{}}"#,
        #"{"name":"read-pins","arguments":{"handle":"p1"}}"#,
      ])

    await waitUntil("the driver's build starts") { gate.hasEntered }

    return gate
  }

  /// Catches a driver whose run ends while the map keeps its listing and a read waiting on it. The
  /// run ends, and the next read of the old handle is not found.
  func testADriversRunEndFreesItsListingAndItsWaitingRead() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    _ = try await driverHoldingAListing(fixture, controller, pane, map)

    let grant = driverGrant(controller, pane)

    controller.execAttachments[pane]?.channel?.close()

    await waitUntil("the run ends") {
      if case .ended? = controller.execAttachments[pane]?.state { return true }

      return false
    }

    let late = await driverRead("p1", controller, pane, map, as: grant)

    XCTAssertTrue(isNotFound(late), "\(String(describing: late))")
  }

  /// Catches a revoke of a driver that leaves its listing and its waiting read in the map.
  func testRevokingADriverFreesItsListingAndItsWaitingRead() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    _ = try await driverHoldingAListing(fixture, controller, pane, map)

    controller.execAttachments[pane]?.capturePower = true

    XCTAssertFalse(controller.controllers(of: pane).isEmpty, "the driver holds a power to revoke")

    controller.revokeController(pane)

    let late = await driverRead("p1", controller, pane, map)

    XCTAssertTrue(isNotFound(late), "\(String(describing: late))")
  }

  /// Catches a driver that cannot list its own map, and one whose listing a trust change does not
  /// see. The driver holds no read grant and the map has no file, so its call needs pane control
  /// alone and begins a listing that its own handle reads.
  func testADriverBeginsAListingOnAMapWithNoFile() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    try await run(fixture, controller, pane, [#"{"name":"pins","arguments":{}}"#])

    var read: Result<JSONValue, AppletCommandError>?

    for _ in 0..<500 {
      read = await driverRead("p1", controller, pane, map)

      if case .success? = read { break }

      try await Task.sleep(for: .milliseconds(10))
    }

    guard case .success(.object(let fields))? = read, fields["total"] == .number(0) else {
      return XCTFail("the driver's listing never answered: \(String(describing: read))")
    }
  }

  // MARK: The driver's frame

  /// The most a page of a listing can weigh as the app writes it to a driver. A label of control
  /// characters is the widest, since JSON escapes each to six bytes. The listing's own label rule
  /// turns such characters into spaces, so no document can produce them. The entries are made by
  /// hand to reach past what a document gives. Quotes and backslashes, which escape to two, are
  /// what a document can hold. The frame is bounded by `ExecProtocol.maxFrameBytes`, which is the
  /// bound the scripting guide gives for a frame in either direction.
  func testAWorstCasePageFitsTheDriversFrame() throws {
    let controls = String(repeating: "\u{1}", count: 1_024)
    let quotes = String(repeating: "\"\\", count: 512)

    for label in [controls, quotes] {
      let pins = (0..<2_000).map {
        ListedPin(
          position: "\($0 * 1_000):\(99)", storedID: nil,
          coordinate: GeoCoordinate(latitude: 37.774929682054936, longitude: -122.41941599999999),
          label: label, editable: true)
      }
      var offset = 0
      var pages = 0
      var largest = 0

      while offset < pins.count {
        let page = try XCTUnwrap(try? MapPinListings.page(of: pins, from: offset))
        let frame = ExecWire.frame(.reply(id: .string("r1"), result: page))

        largest = max(largest, frame.count)
        pages += 1

        guard case .object(let fields) = page, case .array(let entries)? = fields["pins"] else {
          return XCTFail("no page")
        }

        offset += entries.count
      }

      XCTAssertLessThan(largest, ExecProtocol.maxFrameBytes, "label of \(label.utf8.count) bytes")
      XCTAssertGreaterThan(pages, 3)
    }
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
