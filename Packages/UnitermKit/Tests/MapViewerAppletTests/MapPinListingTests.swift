import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import MapKit
import SourceAccess
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// One command sent through shared dispatch. A read of a listing that is still building answers
/// later, so the result may be unset until the build finishes.
@MainActor
private final class Call {
  var result: Result<JSONValue, AppletCommandError>?

  var fields: [String: JSONValue] {
    if case .success(.object(let fields))? = result { return fields }

    return [:]
  }

  var code: AppletCommandError.Code? {
    if case .failure(let error)? = result { return error.code }

    return nil
  }

  var message: String {
    if case .failure(let error)? = result { return error.message }

    return ""
  }

  var handle: String { text(fields["handle"]) }

  var pins: [[String: JSONValue]] {
    guard case .array(let values)? = fields["pins"] else { return [] }

    return values.compactMap {
      if case .object(let entry) = $0 { return entry }

      return nil
    }
  }

  var total: Int { number(fields["total"]) }

  var offset: Int { number(fields["offset"]) }

  private func text(_ value: JSONValue?) -> String {
    if case .string(let text)? = value { return text }

    return ""
  }

  private func number(_ value: JSONValue?) -> Int {
    if case .number(let number)? = value { return Int(number) }

    return -1
  }
}

/// Lets a build run until the test opens the gate, so a read can arrive while a listing builds.
private actor Gate {
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var isOpen = false

  func wait() async {
    if isOpen { return }

    await withCheckedContinuation { waiting.append($0) }
  }

  func open() {
    isOpen = true

    for continuation in waiting { continuation.resume() }

    waiting = []
  }
}

/// The map's pin listing through the dispatcher a window uses, against real documents. Each test
/// names the contract it guards. The patcher's own address rules are proven in GeoData's tests,
/// and these prove what the applet does with them: which caller holds what, when a listing ends,
/// and what the gate checks.
@MainActor
final class MapPinListingTests: XCTestCase {
  private var turns: [@MainActor () -> Void] = []
  private var dispatcher: ControlDispatcher!
  private var access = ReadAccess.none
  private var hosts: [RecordingHost] = []

  private let first = AppletCaller(grant: "connection 1")
  private let second = AppletCaller(grant: "connection 2")

  override func setUp() async throws {
    turns = []
    access = .none
    dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }
  }

  // MARK: Support

  private func send(
    _ name: String, _ arguments: [String: JSONValue] = [:], to applet: MapViewerApplet,
    as caller: AppletCaller? = nil
  ) -> Call {
    let call = Call()

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: MapViewerDescription.typeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: name, arguments: .object(arguments)),
      to: applet, authority: { nil },
      reads: CommandReads(access: { [unowned self] in self.access }),
      caller: { CommandCaller(identity: caller ?? self.first) },
      tab: applet.publishedTabs.selected, reply: { call.result = $0 })

    while !turns.isEmpty {
      let bodies = turns
      turns = []

      for body in bodies { body() }
    }

    return call
  }

  private func waitFor(_ call: Call, timeout: TimeInterval = 20) async {
    let deadline = Date().addingTimeInterval(timeout)

    while call.result == nil, Date() < deadline {
      try? await Task.sleep(for: .milliseconds(2))
    }

    XCTAssertNotNil(call.result, "the call never answered")
  }

  private func pins(_ applet: MapViewerApplet, as caller: AppletCaller? = nil) -> Call {
    send("pins", to: applet, as: caller)
  }

  private func read(
    _ handle: String, _ offset: Int = 0, from applet: MapViewerApplet,
    as caller: AppletCaller? = nil
  ) -> Call {
    send(
      "read-pins", ["handle": .string(handle), "offset": .number(Double(offset))], to: applet,
      as: caller)
  }

  private func listAll(
    _ applet: MapViewerApplet, as caller: AppletCaller? = nil
  ) async -> [[String: JSONValue]] {
    let started = pins(applet, as: caller)
    var entries: [[String: JSONValue]] = []
    var offset = 0
    var total = Int.max

    while offset < total {
      let page = read(started.handle, offset, from: applet, as: caller)

      await waitFor(page)

      XCTAssertNil(page.code, page.message)

      if page.code != nil || page.pins.isEmpty { break }

      entries += page.pins
      offset += page.pins.count
      total = page.total
    }

    return entries
  }

  private func coordinate(_ latitude: Double, _ longitude: Double) -> JSONValue {
    .object(["latitude": .number(latitude), "longitude": .number(longitude)])
  }

  private func emptyPane() -> MapViewerApplet {
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()

    hosts.append(host)
    applet.host = host
    applet.content.animatesCommands = false

    return applet
  }

  private func stored(_ id: String, _ name: String?, _ longitude: Double, _ latitude: Double)
    -> String
  {
    GeoFixtures.point(name, longitude, latitude, extra: #""uniterm:id":"\#(id)""#)
  }

  private func loaded(_ scratch: GeoScratch, _ features: [String]) async throws -> MapViewerApplet {
    let file = try scratch.write("places.geojson", GeoFixtures.collection(features))
    let applet = emptyPane()

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    access = ReadAccess(scope: try ReadScope(directories: [scratch.url.path]))

    return applet
  }

  /// A build that holds until the returned gate opens, and the gate. The test opens it on teardown
  /// too, so a build a test abandons never leaks.
  private func holdBuilds(of applet: MapViewerApplet) -> Gate {
    let gate = Gate()

    applet.listings.build = { data in
      await gate.wait()

      return try GeoJSONPatcher.listing(of: data)
    }

    addTeardownBlock { await gate.open() }

    return gate
  }

  private func stopReads(of applet: MapViewerApplet) {
    applet.readLayer = { _, _ in
      try? await Task.sleep(for: .seconds(600))

      return .failure(.invalid(path: "", reason: "never answered"))
    }
  }

  // MARK: Finishing

  /// Catches a listing that waits on MapKit's read, one that stalls while edits land, and a page
  /// read that never ends. The read of the document never returns, edits keep landing between the
  /// pages, and the listing still reads to its total.
  func testAListingFinishesUnderAStreamOfEdits() async throws {
    let scratch = try GeoScratch(self)
    let features = (0..<2_500).map {
      stored("trucks/\($0)", "Truck \($0)", Double($0 % 170), Double($0 % 80))
    }
    let applet = try await loaded(scratch, features)

    stopReads(of: applet)

    let started = pins(applet)
    var entries: [[String: JSONValue]] = []
    var offset = 0
    var edits = 0
    var total = Int.max

    XCTAssertNil(started.code)
    XCTAssertEqual(started.handle, "p1")

    while offset < total {
      let page = read(started.handle, offset, from: applet)

      await waitFor(page)

      XCTAssertNil(page.code, page.message)

      guard page.code == nil, !page.pins.isEmpty else { break }

      entries += page.pins
      offset += page.pins.count
      total = page.total

      XCTAssertNil(
        send(
          "add-pin", ["id": .string("late/\(edits)"), "coordinate": coordinate(1, 2)], to: applet
        ).code)
      XCTAssertNil(send("remove-pin", ["id": .string("trucks/\(edits)")], to: applet).code)

      edits += 1
    }

    XCTAssertEqual(total, 2_500)
    XCTAssertEqual(entries.count, 2_500)
    XCTAssertGreaterThan(edits, 1, "the listing took more than one page")
    XCTAssertFalse(
      entries.contains { $0["id"] == .string("late/0") }, "a pin added after the call was listed")
    XCTAssertTrue(entries.contains { $0["id"] == .string("trucks/0") }, "a removed pin was lost")
  }

  /// Catches pages read from the live document. After a removal shifts every later ordinal, the
  /// listing still reports the positions the call saw, and an address taken from it is refused
  /// instead of landing on the pin that moved into the place.
  func testEveryPageComesFromTheSnapshotAndAStalePositionIsRefused() async throws {
    let scratch = try GeoScratch(self)
    let features = (0..<5).map { GeoFixtures.point("Pin \($0)", Double($0), Double($0 + 1)) }
    let applet = try await loaded(scratch, features)
    let started = pins(applet)

    XCTAssertNil(send("remove-pin", ["at": address("0:0", 0, 1)], to: applet).code)
    await applet.editing?.value

    let page = read(started.handle, from: applet)

    await waitFor(page)

    XCTAssertEqual(page.total, 5)
    XCTAssertEqual(page.pins.count, 5)

    let stale = try XCTUnwrap(page.pins[3]["at"])
    let refused = send("remove-pin", ["at": stale], to: applet)

    XCTAssertEqual(refused.code, .refused, "another pin moved into 3:0")

    let fresh = await listAll(applet)

    XCTAssertEqual(fresh.count, 4)
  }

  private func address(_ position: String, _ longitude: Double, _ latitude: Double) -> JSONValue {
    .object(["position": .string(position), "coordinate": coordinate(latitude, longitude)])
  }

  /// Catches an offset past the end that answers with an empty page, which a loop would never
  /// leave, and an offset at the end that is refused.
  func testTheLastPageEndsAtTotalAndAnOffsetPastItIsRefused() async throws {
    let scratch = try GeoScratch(self)
    let applet = try await loaded(scratch, [GeoFixtures.point("One", 1, 2)])
    let started = pins(applet)
    let end = read(started.handle, 1, from: applet)

    await waitFor(end)

    XCTAssertNil(end.code)
    XCTAssertEqual(end.pins.count, 0)
    XCTAssertEqual(end.total, 1)

    let past = read(started.handle, 2, from: applet)

    await waitFor(past)

    XCTAssertEqual(past.code, .badArgument)
  }

  // MARK: One listing per caller

  /// Catches a new call that frees another caller's listing, an old handle that still reads, a
  /// handle one caller made that another caller reads, and a wait that survives the replacement.
  func testANewPinsCallReplacesOnlyThatCallersListing() async throws {
    let scratch = try GeoScratch(self)
    let applet = try await loaded(scratch, [GeoFixtures.point("One", 1, 2)])
    let gate = holdBuilds(of: applet)

    let mine = pins(applet, as: first)
    let theirs = pins(applet, as: second)

    XCTAssertNotEqual(mine.handle, theirs.handle)

    let waiting = read(mine.handle, from: applet, as: first)

    XCTAssertNil(waiting.result, "the read waits for the build")

    let again = pins(applet, as: first)

    XCTAssertNotEqual(again.handle, mine.handle)
    XCTAssertEqual(waiting.code, .notFound, "a wait on a replaced listing fails")

    await gate.open()

    let stale = read(mine.handle, from: applet, as: first)
    let crossed = read(theirs.handle, from: applet, as: first)
    let own = read(theirs.handle, from: applet, as: second)
    let renewed = read(again.handle, from: applet, as: first)

    await waitFor(own)
    await waitFor(renewed)

    XCTAssertEqual(stale.code, .notFound)
    XCTAssertEqual(crossed.code, .notFound)
    XCTAssertNil(own.code)
    XCTAssertNil(renewed.code)
  }

  /// Catches a caller with no grant holding a listing nothing can end.
  func testAListingNeedsAGrantAndTheGate() async throws {
    let scratch = try GeoScratch(self)
    let applet = try await loaded(scratch, [GeoFixtures.point("One", 1, 2)])
    let anonymous = Call()

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: MapViewerDescription.typeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: "pins", arguments: .object([:])),
      to: applet, authority: { nil }, reads: CommandReads(access: { [unowned self] in access }),
      tab: applet.publishedTabs.selected, reply: { anonymous.result = $0 })

    while !turns.isEmpty {
      let bodies = turns
      turns = []

      for body in bodies { body() }
    }

    XCTAssertEqual(anonymous.code, .refused)

    access = .none

    let unread = pins(applet)

    XCTAssertEqual(unread.code, .refused)
    XCTAssertFalse(unread.message.contains(scratch.url.lastPathComponent), unread.message)
  }

  /// Catches a listing that outlives its grant, a control change, the pane, or the document it
  /// snapshotted. Each frees the listing and fails a read that waits on it. Another caller's
  /// grant ending frees nothing.
  func testGrantEndControlChangeCloseAndAnotherFileFreeListings() async throws {
    let scratch = try GeoScratch(self)
    let other = try scratch.write("other.geojson", GeoFixtures.collection([]))

    enum End: CaseIterable { case grant, control, close, anotherFile }

    for end in End.allCases {
      let applet = try await loaded(scratch, [GeoFixtures.point("One", 1, 2)])
      let gate = holdBuilds(of: applet)

      applet.controlDidChange(PaneControl(access: .remoteControlled, driver: .none, generation: 1))

      let started = pins(applet)
      let waiting = read(started.handle, from: applet)

      applet.grantDidEnd(second)

      XCTAssertNil(waiting.result)

      switch end {
      case .grant:
        applet.grantDidEnd(first)

      case .control:
        applet.controlDidChange(
          PaneControl(access: .remoteControlled, driver: .none, generation: 1))

        XCTAssertNil(waiting.result, "the same generation frees nothing")

        applet.controlDidChange(
          PaneControl(access: .remoteControlled, driver: .none, generation: 2))

      case .close:
        applet.close()

      case .anotherFile:
        applet.replaceSource(with: other, startDirectory: scratch.url.path)
      }

      XCTAssertEqual(waiting.code, .notFound, "\(end)")
      XCTAssertEqual(read(started.handle, from: applet).code, .notFound, "\(end)")

      await gate.open()
    }
  }

  /// Catches a handle that survives a listing's end and answers from a pane that has moved on.
  func testAReadAfterTheListingEndedIsNotFound() async throws {
    let scratch = try GeoScratch(self)
    let applet = try await loaded(scratch, [GeoFixtures.point("One", 1, 2)])
    let started = pins(applet)

    applet.grantDidEnd(first)

    let late = read(started.handle, from: applet)

    XCTAssertEqual(late.code, .notFound)
  }

  /// Catches more reads than the cap waiting on one build, which parks main-thread state for a
  /// caller that never stops asking.
  func testReadsWaitingOnOneBuildAreCapped() async throws {
    let scratch = try GeoScratch(self)
    let applet = try await loaded(scratch, [GeoFixtures.point("One", 1, 2)])
    let gate = holdBuilds(of: applet)
    let started = pins(applet)
    let waits = (0..<MapPinListings.maxWaiters).map { _ in read(started.handle, from: applet) }
    let over = read(started.handle, from: applet)

    XCTAssertEqual(over.code, .busy)
    XCTAssertTrue(waits.allSatisfy { $0.result == nil })

    await gate.open()

    for wait in waits { await waitFor(wait) }

    XCTAssertTrue(waits.allSatisfy { $0.code == nil })
  }

  // MARK: The gate

  /// Catches a gate checked once, at the listing's start. Save As moves the pane to a file outside
  /// the caller's scope, and the next read is refused with text that names no path. The listing
  /// stays, so the same read works when the scope returns.
  func testTheGateIsCheckedAgainOnEveryPageAgainstThePanesCurrentFile() async throws {
    let inside = try GeoScratch(self)
    let outside = try GeoScratch(self)
    let applet = try await loaded(inside, [GeoFixtures.point("One", 1, 2)])
    let started = pins(applet)
    let before = read(started.handle, from: applet)

    await waitFor(before)

    XCTAssertNil(before.code)

    let target = outside.url.appendingPathComponent("away.geojson")

    applet.chooseSaveLocation = { _, _ in target }

    let saved = await applet.saveAs()

    XCTAssertTrue(saved)

    let refused = read(started.handle, from: applet)

    await waitFor(refused)

    XCTAssertEqual(refused.code, .refused)
    XCTAssertFalse(refused.message.contains("away"), refused.message)

    access = ReadAccess(
      scope: try ReadScope(directories: [inside.url.path, outside.url.path]))

    let allowed = read(started.handle, from: applet)

    await waitFor(allowed)

    XCTAssertNil(allowed.code)
  }

  /// Catches a snapshot of a file the caller may not read that is answered because the pane has
  /// since moved to one it may. The read checks the snapshot's file, and the pane's file now.
  func testTheSnapshotsOwnFileIsCheckedToo() async throws {
    let outside = try GeoScratch(self)
    let inside = try GeoScratch(self)
    let applet = try await loaded(outside, [GeoFixtures.point("One", 1, 2)])
    let started = pins(applet)

    let target = inside.url.appendingPathComponent("here.geojson")

    applet.chooseSaveLocation = { _, _ in target }

    let saved = await applet.saveAs()

    XCTAssertTrue(saved)

    access = ReadAccess(scope: try ReadScope(directories: [inside.url.path]))

    let refused = read(started.handle, from: applet)

    await waitFor(refused)

    XCTAssertEqual(refused.code, .refused)
    XCTAssertFalse(refused.message.contains(outside.url.lastPathComponent), refused.message)
  }

  /// Catches a read that waited for the build and is answered without a second look at the gate.
  /// Save As moves the pane to a file outside the access the read was delivered with, while the
  /// read waits. The wait is gated when it settles, and the listing stays for a later read.
  func testAReadThatWaitedIsGatedWhenItSettles() async throws {
    let inside = try GeoScratch(self)
    let outside = try GeoScratch(self)
    let applet = try await loaded(inside, [GeoFixtures.point("One", 1, 2)])
    let gate = holdBuilds(of: applet)
    let started = pins(applet)
    let waiting = read(started.handle, from: applet)

    XCTAssertNil(waiting.result)

    let target = outside.url.appendingPathComponent("away.geojson")

    applet.chooseSaveLocation = { _, _ in target }

    let saved = await applet.saveAs()

    XCTAssertTrue(saved)

    await gate.open()
    await waitFor(waiting)

    XCTAssertEqual(waiting.code, .refused)
    XCTAssertFalse(waiting.message.contains("away"), waiting.message)

    access = ReadAccess(scope: try ReadScope(directories: [inside.url.path, outside.url.path]))

    let later = read(started.handle, from: applet)

    await waitFor(later)

    XCTAssertNil(later.code)
  }

  // MARK: States

  /// Catches a listing that refuses or hangs on a pane whose edited document the reader refuses,
  /// and a failed build that leaves a read waiting. The listing reads the current bytes, with no
  /// read from MapKit. A build the span reader cannot read settles every read as failed with the
  /// offset, and the next read fails at once.
  func testAFailedReadPaneListsItsCurrentBytesAndAFailedBuildSettlesAsFailed() async throws {
    let scratch = try GeoScratch(self)
    let applet = try await loaded(scratch, [GeoFixtures.point("One", 1, 2)])

    applet.readLayer = { _, path in .failure(.invalid(path: path, reason: "refused.")) }

    XCTAssertNil(
      send("add-pin", ["id": .string("a/1"), "coordinate": coordinate(5, 6)], to: applet).code)
    await applet.editing?.value

    XCTAssertNotNil(applet.readRefusal)

    let entries = await listAll(applet)

    XCTAssertEqual(entries.count, 2)
    XCTAssertTrue(entries.contains { $0["id"] == .string("a/1") })

    let gate = holdBuilds(of: applet)

    applet.listings.build = { _ in
      await gate.wait()

      throw JSONSpanError(offset: 17, reason: "expected a value")
    }

    let started = pins(applet)
    let waiting = read(started.handle, from: applet)

    XCTAssertNil(waiting.result)

    await gate.open()
    await waitFor(waiting)

    XCTAssertEqual(waiting.code, .failed)
    XCTAssertTrue(waiting.message.contains("at byte 17"), waiting.message)

    let next = read(started.handle, from: applet)

    XCTAssertEqual(next.code, .failed)
  }

  /// Catches a listing taken while the file opens, which would snapshot a document that is about
  /// to be dropped. The refusal says to retry, as an edit's does.
  func testPinsWhileTheFileOpensIsRefusedWithTheRetryText() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write("places.geojson", GeoFixtures.collection([]))
    let applet = emptyPane()

    access = ReadAccess(scope: try ReadScope(directories: [scratch.url.path]))

    applet.replaceSource(with: file, startDirectory: scratch.url.path)

    XCTAssertNotNil(applet.opening)

    let refused = pins(applet)

    XCTAssertEqual(refused.code, .refused)
    XCTAssertTrue(refused.message.contains("Try again once it opens"), refused.message)

    await applet.opening?.value

    XCTAssertNil(pins(applet).code)
  }

  // MARK: Past the display bound

  /// Catches a listing that stops where the map stops showing pins. The file holds 10,050 points,
  /// the map shows 10,000, and the listing reports every one. The last entry's address edits the
  /// pin the map does not show, and the listed stored ID of another patches in place.
  func testAListingPassesTheDisplayBoundAndItsAddressesEdit() async throws {
    let scratch = try GeoScratch(self)
    var features = (0..<10_049).map {
      GeoFixtures.point(nil, Double($0 % 170), Double($0 % 80))
    }

    features.append(stored("late/1", "Late", 3, 4))

    let applet = try await loaded(scratch, features)
    let entries = await listAll(applet)

    XCTAssertEqual(entries.count, 10_050)

    let last = try XCTUnwrap(entries.last)

    XCTAssertEqual(last["id"], .string("late/1"))

    let patched = send(
      "add-pin", ["id": .string("late/1"), "label": .string("Renamed")], to: applet)

    XCTAssertEqual(patched.fields["created"], .bool(false))

    let at = try XCTUnwrap(entries[10_040]["at"])
    let removed = send("remove-pin", ["at": at], to: applet)

    XCTAssertEqual(removed.fields["removed"], .bool(true))
  }

  /// Catches a position the listing gives that the reader does not, for the shapes where the two
  /// numberings could differ: a MultiPoint, a point inside a geometry collection, and a feature
  /// with no geometry before them.
  func testListedPositionsMatchTheReadersIDs() throws {
    let document = GeoFixtures.collection([
      GeoFixtures.point("A", 1, 2),
      #"{"type":"Feature","properties":{},"geometry":null}"#,
      GeoFixtures.multiPoint,
      GeoFixtures.line,
      #"{"type":"Feature","properties":{"name":"Group"},"geometry":{"type":"GeometryCollection","geometries":[{"type":"Point","coordinates":[30,40]},{"type":"MultiPoint","coordinates":[[31,41],[32,42]]},{"type":"LineString","coordinates":[[0,0],[1,1]]},{"type":"Point","coordinates":[33,43]}]}}"#,
      #"{"type":"Feature","properties":{"name":"Deep"},"geometry":{"type":"GeometryCollection","geometries":[{"type":"Point","coordinates":[40,50]},{"type":"GeometryCollection","geometries":[{"type":"Point","coordinates":[41,51]},{"type":"MultiPoint","coordinates":[[42,52],[43,53]]}]},{"type":"Point","coordinates":[44,54]}]}}"#,
      GeoFixtures.point("Z", 5, 6),
    ])
    let data = Data(document.utf8)

    guard
      case .success(let layer) = GeoJSONFileReader.layer(
        from: data, path: "x.geojson", limits: GeoJSONLimits())
    else { return XCTFail("the reader refused the document") }

    let listed = try GeoJSONPatcher.listing(of: data)

    XCTAssertEqual(listed.map(\.position), layer.pins.map(\.id))

    for (pin, entry) in zip(layer.pins, listed) {
      XCTAssertEqual(entry.coordinate.latitude, pin.coordinate.latitude, accuracy: 1e-9)
      XCTAssertEqual(entry.coordinate.longitude, pin.coordinate.longitude, accuracy: 1e-9)
      XCTAssertEqual(entry.label, pin.label)
    }
  }
}
