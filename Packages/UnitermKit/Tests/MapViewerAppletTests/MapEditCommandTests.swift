import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import SourceAccess
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// One command sent through shared dispatch.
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
}

/// The map's pin commands through the dispatcher a window uses, against a real document. Each test
/// names the contract it guards. The patcher's own byte rules are proven in the patcher's tests,
/// and the dispatcher's per-turn bound in its own. These prove what the applet does with them.
@MainActor
final class MapEditCommandTests: XCTestCase {
  private var turns: [@MainActor () -> Void] = []
  private var dispatcher: ControlDispatcher!
  private var access = ReadAccess.none
  private var hosts: [RecordingHost] = []

  override func setUp() async throws {
    turns = []
    access = .none
    dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }
  }

  // MARK: Support

  private func submit(_ name: String, _ arguments: [String: JSONValue], to applet: MapViewerApplet)
    -> Call
  {
    let call = Call()

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: MapViewerDescription.typeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: name, arguments: .object(arguments)),
      to: applet, authority: { nil },
      reads: CommandReads(access: { [unowned self] in self.access }),
      tab: applet.publishedTabs.selected, reply: { call.result = $0 })

    return call
  }

  private func step() {
    let bodies = turns
    turns = []

    for body in bodies { body() }
  }

  private func send(_ name: String, _ arguments: [String: JSONValue], to applet: MapViewerApplet)
    -> Call
  {
    let call = submit(name, arguments, to: applet)

    while !turns.isEmpty { step() }

    return call
  }

  private func coordinate(_ latitude: Double, _ longitude: Double) -> JSONValue {
    .object(["latitude": .number(latitude), "longitude": .number(longitude)])
  }

  private func pin(
    _ id: String, _ latitude: Double = 10, _ longitude: Double = 20, label: String? = nil
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "id": .string(id), "coordinate": coordinate(latitude, longitude),
    ]

    if let label { fields["label"] = .string(label) }

    return .object(fields)
  }

  private func add(
    _ id: String, _ latitude: Double = 10, _ longitude: Double = 20, to applet: MapViewerApplet
  )
    -> Call
  {
    send(
      "add-pin", ["id": .string(id), "coordinate": coordinate(latitude, longitude)], to: applet)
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

  private func stored(
    _ id: String, _ name: String?, _ longitude: Double, _ latitude: Double, extra: String = ""
  )
    -> String
  {
    let more = extra.isEmpty ? "" : "," + extra

    return GeoFixtures.point(name, longitude, latitude, extra: #""uniterm:id":"\#(id)""# + more)
  }

  /// A pane that shows a file of `features`.
  private func loaded(_ scratch: GeoScratch, _ features: [String], maxPoints: Int? = nil)
    async throws -> (MapViewerApplet, URL)
  {
    let file = try scratch.write("places.geojson", GeoFixtures.collection(features))
    let applet = emptyPane()

    if let maxPoints { applet.limits.maxPoints = maxPoints }

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    access = try scope(of: scratch)

    return (applet, file)
  }

  private func settle(_ applet: MapViewerApplet) async {
    await applet.editing?.value
  }

  private func text(_ applet: MapViewerApplet) -> String {
    String(decoding: applet.document ?? Data(), as: UTF8.self)
  }

  /// The stored IDs of the document's features, in file order.
  private func storedIDs(_ applet: MapViewerApplet) throws -> [String] {
    let root = try JSONSerialization.jsonObject(with: try XCTUnwrap(applet.document))
    let features = (root as? [String: Any])?["features"] as? [[String: Any]] ?? []

    return features.compactMap { ($0["properties"] as? [String: Any])?["uniterm:id"] as? String }
  }

  private func refuseEverything(in applet: MapViewerApplet) {
    applet.readLayer = { _, path in
      .failure(.invalid(path: path, reason: "refused for the test."))
    }
  }

  private func scope(of scratch: GeoScratch) throws -> ReadAccess {
    try programReadAccess([scratch.url.path])
  }

  // MARK: Edits are the user's edits

  /// Catches a command that edits something other than the document, or one that has no undo step
  /// or no unsaved mark. Each command changes the document, is one undo step with its own name,
  /// marks the map unsaved so closing asks, and one undo puts the document back.
  func testEachCommandIsOneNamedUndoStepAndMarksTheMapUnsaved() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(
      scratch, [GeoFixtures.point("User", 1, 2), stored("trucks/1", "One", 3, 4)])
    let original = try XCTUnwrap(applet.document)

    XCTAssertTrue(applet.unsavedWork.isEmpty)

    let steps: [(String, [String: JSONValue], String)] = [
      ("add-pin", ["id": .string("trucks/2"), "coordinate": coordinate(5, 6)], "Add Pin"),
      ("add-pin", ["id": .string("trucks/2"), "label": .string("Two")], "Edit Pin"),
      ("add-pin", ["id": .string("trucks/2"), "coordinate": coordinate(7, 8)], "Move Pin"),
      ("remove-pin", ["id": .string("trucks/1")], "Remove Pin"),
      (
        "set-pins", ["prefix": .string("trucks"), "pins": .array([pin("trucks/9")])], "Replace Pins"
      ),
      ("clear-pins", ["prefix": .string("trucks")], "Clear Pins"),
    ]

    for (name, arguments, action) in steps {
      let before = applet.document

      XCTAssertNil(send(name, arguments, to: applet).code, name)
      XCTAssertNotEqual(applet.document, before, name)
      XCTAssertEqual(applet.undoManager.undoActionName, action, name)
      XCTAssertFalse(applet.unsavedWork.isEmpty, name)

      await settle(applet)
    }

    for _ in steps { applet.undoManager.undo() }

    XCTAssertEqual(applet.document, original)
    XCTAssertTrue(applet.unsavedWork.isEmpty)
  }

  /// Catches commands that share an undo step when the dispatcher delivers them in one run of the
  /// run loop. Three commands are queued together, delivered one per turn, and each undoes alone.
  func testCommandsDeliveredInOneBurstEachGetTheirOwnUndoStep() async throws {
    let applet = emptyPane()
    let calls = (1...3).map {
      submit(
        "add-pin", ["id": .string("trucks/\($0)"), "coordinate": coordinate(Double($0), 1)],
        to: applet)
    }

    var delivered: [Int] = []

    while !turns.isEmpty {
      step()
      delivered.append(calls.filter { $0.result != nil }.count)
    }

    XCTAssertEqual(delivered, [1, 2, 3], "one edit per turn")
    XCTAssertEqual(try storedIDs(applet), ["trucks/1", "trucks/2", "trucks/3"])

    applet.undoManager.undo()

    XCTAssertEqual(try storedIDs(applet), ["trucks/1", "trucks/2"])

    applet.undoManager.undo()

    XCTAssertEqual(try storedIDs(applet), ["trucks/1"])
  }

  /// Catches a program's pin that Save does not write, or a Save that rewrites the file. Save writes
  /// the program's pin, and every byte outside the one inserted feature is the file as it was.
  func testSaveWritesAProgramsPinAndLeavesEveryOtherByteAlone() async throws {
    let scratch = try GeoScratch(self)
    let original =
      "{\n  \"type\": \"FeatureCollection\",\n  \"extra\": [1, 2],\n  \"features\": [\n    "
      + GeoFixtures.point("User", 1, 2) + ",\n    " + GeoFixtures.line + "\n  ]\n}\n"
    let file = try scratch.write("places.geojson", original)
    let applet = emptyPane()

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
    access = try scope(of: scratch)

    XCTAssertNil(add("trucks/1", 5, 6, to: applet).code)
    await settle(applet)

    let saved = await applet.save()
    let written = String(decoding: try Data(contentsOf: file), as: UTF8.self)

    XCTAssertTrue(saved)
    XCTAssertTrue(written.contains("\"uniterm:id\": \"trucks/1\""))
    XCTAssertTrue(written.hasPrefix(String(original.dropLast("\n  ]\n}\n".count))))
    XCTAssertTrue(written.hasSuffix("\n  ]\n}\n"))
    XCTAssertTrue(applet.unsavedWork.isEmpty)
  }

  // MARK: Refusals before any effect

  /// Catches an edit that would pass the byte bound landing anyway. The refusal is `refused`, and
  /// the document, the undo stack, and the unsaved mark stay as they were.
  func testAnEditPastTheByteBoundIsRefusedBeforeAnyEffect() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(scratch, [GeoFixtures.point("User", 1, 2)])
    let before = applet.document

    applet.limits.maxBytes = before!.count + 10

    let refused = add("trucks/1", to: applet)

    XCTAssertEqual(refused.code, .refused)
    XCTAssertTrue(refused.message.contains("larger than"), refused.message)
    XCTAssertEqual(applet.document, before)
    XCTAssertFalse(applet.undoManager.canUndo)
    XCTAssertTrue(applet.unsavedWork.isEmpty)

    let bulk = send(
      "set-pins",
      ["prefix": .string("trucks"), "pins": .array([pin("trucks/1", label: "a long label")])],
      to: applet)

    XCTAssertEqual(bulk.code, .refused)
    XCTAssertEqual(applet.document, before)
  }

  /// Catches a command that edits a document no read accepts, a refusal that tells a program to
  /// undo, and a code that merges with the opening refusal. The failed-read state is `failed` and
  /// names only Go Back to the Last Readable Map. The opening state is `refused` and says to retry.
  /// Undo stays allowed in the failed state.
  func testTheFailedReadAndOpeningRefusalsDifferAndNameTheirWay() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(scratch, [GeoFixtures.point("User", 1, 2)])

    XCTAssertNil(add("trucks/1", to: applet).code)

    let accepted = try XCTUnwrap(applet.document)

    refuseEverything(in: applet)
    XCTAssertNil(add("trucks/2", to: applet).code)
    await settle(applet)

    XCTAssertNotNil(applet.readRefusal)

    let broken = try XCTUnwrap(applet.document)
    let failed = add("trucks/3", to: applet)

    XCTAssertEqual(failed.code, .failed)
    XCTAssertTrue(failed.message.contains("Go Back to the Last Readable Map"), failed.message)
    XCTAssertFalse(failed.message.lowercased().contains("undo"), failed.message)
    XCTAssertEqual(applet.document, broken)

    for name in ["remove-pin", "clear-pins", "set-pins"] {
      let arguments: [String: JSONValue] =
        name == "remove-pin"
        ? ["id": .string("trucks/1")]
        : name == "clear-pins"
          ? ["prefix": .string("trucks")] : ["prefix": .string("trucks"), "pins": .array([])]

      XCTAssertEqual(send(name, arguments, to: applet).code, .failed, name)
    }

    XCTAssertEqual(applet.document, broken)

    applet.undoManager.undo()

    XCTAssertNotEqual(applet.document, broken, "undo is allowed in the failed state")
    XCTAssertEqual(applet.document, accepted)

    let (fresh, _) = try await loaded(scratch, [GeoFixtures.point("User", 1, 2)])
    let reload = try scratch.write("other.geojson", GeoFixtures.collection([]))
    let gate = OpenGate()

    fresh.readDocument = { _, _, parse in
      await gate.wait()
      return await parse()
    }
    fresh.replaceSource(with: reload, startDirectory: scratch.url.path)
    await gate.waitForArrival()

    let opening = add("trucks/4", to: fresh)

    XCTAssertEqual(opening.code, .refused)
    XCTAssertTrue(opening.message.contains("Try again"), opening.message)
    XCTAssertNotEqual(opening.code, failed.code)

    await gate.open()
    await fresh.opening?.value
  }

  /// Catches a command that waits for a read, which would let a stream of commands starve one
  /// another or fail. A command that arrives while a read runs applies at once, and the map draws
  /// from one read of the latest bytes.
  func testACommandWhileAReadRunsAppliesAtOnce() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(scratch, [GeoFixtures.point("User", 1, 2)])
    let gate = OpenGate()
    let reads = ReadCounter()

    applet.readLayer = { bytes, path in
      if await reads.next() == 1 { await gate.wait() }

      return await GeoJSONFileReader.layer(of: bytes, path: path)
    }

    XCTAssertNil(add("trucks/1", to: applet).code)
    await gate.waitForArrival()

    let afterFirst = applet.document

    XCTAssertNil(add("trucks/2", 11, 21, to: applet).code)
    XCTAssertNotEqual(applet.document, afterFirst, "the second command waited")

    await gate.open()
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.count, 3)
  }

  // MARK: The gate

  /// Catches a caller with no read power editing the document of a pane that shows a file, which
  /// would let it learn the file's pin IDs from the replies. It is refused before any edit with
  /// the one shared refusal, and the text names no path. A caller whose scope holds the file edits.
  func testACallerWithoutTheReadPowerOverTheFileIsRefusedBeforeAnyEdit() async throws {
    let scratch = try GeoScratch(self)
    let (applet, file) = try await loaded(
      scratch, [stored("trucks/1", "One", 3, 4)])
    let before = applet.document

    access = .none

    for (name, arguments) in [
      ("add-pin", ["id": .string("trucks/1"), "label": .string("x")]),
      ("remove-pin", ["id": .string("trucks/1")]),
      ("clear-pins", ["prefix": .string("trucks")]),
      ("set-pins", ["prefix": .string("trucks"), "pins": .array([])]),
    ] as [(String, [String: JSONValue])] {
      let refused = send(name, arguments, to: applet)

      XCTAssertEqual(refused.code, .refused, name)
      XCTAssertEqual(refused.message, ControlDispatcher.unreadable.message, name)
      XCTAssertFalse(refused.message.contains(file.lastPathComponent), name)
    }

    XCTAssertEqual(applet.document, before)
    XCTAssertTrue(applet.unsavedWork.isEmpty)

    access = try scope(of: scratch)

    XCTAssertNil(send("remove-pin", ["id": .string("trucks/1")], to: applet).code)
    XCTAssertNotEqual(applet.document, before)
  }

  /// Catches a map with no file needing a read grant. There is no file's content to protect, so
  /// pane control alone edits it, and the unsaved document waits for the user's Save.
  func testAMapWithNoFileNeedsNoReadPower() {
    let applet = emptyPane()

    XCTAssertNil(add("trucks/1", to: applet).code)
    XCTAssertFalse(applet.unsavedWork.isEmpty)
  }

  /// Catches a gate read once, at submission, which a Save As to a path outside the caller's scope
  /// would outlive. The map has no file, so a command edits it. The user's Save As then names a
  /// file outside the scope, and the next command is refused with text that names no path.
  func testACommandAfterSaveAsOutsideTheScopeIsRefusedAndNamesNoPath() async throws {
    let inside = try GeoScratch(self)
    let outside = try GeoScratch(self)
    let applet = emptyPane()

    access = try scope(of: inside)

    XCTAssertNil(add("trucks/1", to: applet).code)

    let target = outside.url.appendingPathComponent("away.geojson")

    applet.chooseSaveLocation = { _, _ in target }

    let saved = await applet.saveAs()

    XCTAssertTrue(saved)

    let refused = add("trucks/2", to: applet)

    XCTAssertEqual(refused.code, .refused)
    XCTAssertFalse(refused.message.contains("away"), refused.message)
    XCTAssertFalse(refused.message.contains(outside.url.lastPathComponent), refused.message)
  }

  /// Catches a gate that runs at submission, not at the effect. Two commands are queued, and the
  /// caller loses its scope after the first runs. The second one waited for its turn and is
  /// refused as it is delivered, with no effect.
  func testTheGateRunsAtTheEffectForACommandThatWaited() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(scratch, [GeoFixtures.point("User", 1, 2)])

    access = try scope(of: scratch)

    let first = submit(
      "add-pin", ["id": .string("trucks/1"), "coordinate": coordinate(1, 1)], to: applet)
    let second = submit(
      "add-pin", ["id": .string("trucks/2"), "coordinate": coordinate(2, 2)], to: applet)

    step()

    XCTAssertNil(first.code)
    XCTAssertNil(second.result, "the second command ran in the first one's turn")

    access = .none
    step()

    XCTAssertEqual(second.code, .refused)
    XCTAssertEqual(try storedIDs(applet), ["trucks/1"])
  }

  /// Catches a pane whose file failed to open escaping the gate. The pane still counts as showing
  /// that file, so a caller outside the scope is refused, and one inside edits the pane.
  func testAPaneWhoseFileFailedToOpenStillNeedsTheGate() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write("broken.geojson", "this is not geojson")
    let applet = emptyPane()

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    XCTAssertEqual(applet.record.path, file.path)

    XCTAssertEqual(add("trucks/1", to: applet).code, .refused)
    XCTAssertNil(applet.document)

    access = try scope(of: scratch)

    XCTAssertNil(add("trucks/1", to: applet).code)
  }

  // MARK: Prefixes

  /// Catches a prefix that reaches a neighbour or a pin it does not own. `trucks` reaches
  /// `trucks/` IDs only. It never reaches `trucks2/7`, an ID equal to the prefix with or without
  /// its slash, a pin with no stored ID, or a user's pin.
  func testAPrefixMatchesOnlyAtASlashBoundary() async throws {
    let scratch = try GeoScratch(self)
    let features = [
      GeoFixtures.point("User", 1, 2),
      stored("trucks/1", "A", 3, 4),
      stored("trucks2/7", "B", 5, 6),
      stored("trucks", "C", 7, 8),
      stored("trucks/", "D", 9, 10),
      stored("trucks/sub/2", "E", 11, 12),
    ]
    let (applet, _) = try await loaded(scratch, features)

    let cleared = send("clear-pins", ["prefix": .string("trucks")], to: applet)

    XCTAssertEqual(cleared.fields["removed"], .number(2))
    XCTAssertEqual(try storedIDs(applet), ["trucks2/7", "trucks", "trucks/"])

    let slash = send("clear-pins", ["prefix": .string("trucks/")], to: applet)

    XCTAssertEqual(slash.fields["removed"], .number(0), "a trailing slash names the same scope")
  }

  /// Catches an empty or bare-slash prefix reaching every pin, and an ID in a set-pins list that the
  /// prefix does not cover. Each is refused before any effect.
  func testAnEmptyPrefixAndAnIDOutsideThePrefixAreRefusedWhole() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(scratch, [stored("trucks/1", "A", 3, 4)])
    let before = applet.document

    for prefix in ["", "/"] {
      XCTAssertEqual(
        send("clear-pins", ["prefix": .string(prefix)], to: applet).code, .badArgument, prefix)
      XCTAssertEqual(
        send("set-pins", ["prefix": .string(prefix), "pins": .array([])], to: applet).code,
        .badArgument, prefix)
    }

    let outside = send(
      "set-pins",
      ["prefix": .string("trucks"), "pins": .array([pin("trucks/2"), pin("drones/1")])], to: applet)

    XCTAssertEqual(outside.code, .badArgument)

    let equalToPrefix = send(
      "set-pins", ["prefix": .string("trucks"), "pins": .array([pin("trucks")])], to: applet)

    XCTAssertEqual(equalToPrefix.code, .badArgument)

    let twice = send(
      "set-pins",
      ["prefix": .string("trucks"), "pins": .array([pin("trucks/2"), pin("trucks/2")])], to: applet)

    XCTAssertEqual(twice.code, .badArgument)
    XCTAssertEqual(applet.document, before)
  }

  /// Catches a prefix that reaches only the pins the map shows. With the map's point bound at one,
  /// pins past it are in the file and not on the map, and `clear-pins` still removes every one.
  func testAPrefixReachesEveryPinInTheDocumentNotOnlyTheShownOnes() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "many.geojson",
      GeoFixtures.collection((1...4).map { stored("trucks/\($0)", "T", Double($0), Double($0)) }))
    let applet = emptyPane()

    applet.limits.maxPoints = 1
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
    access = try scope(of: scratch)

    XCTAssertEqual(applet.filePinsShown.count, 1)

    let cleared = send("clear-pins", ["prefix": .string("trucks")], to: applet)

    XCTAssertEqual(cleared.fields["removed"], .number(4))
    XCTAssertEqual(try storedIDs(applet), [])
  }

  /// Catches the one stated rule for odd shapes. A prefix set that holds a MultiPoint or a
  /// GeometryCollection refuses the whole command, and no Point of the set is touched. A shape
  /// with no pin, such as a LineString, is not in the set.
  func testAPrefixSetHoldingAMultiPointOrACollectionRefusesTheWholeCommand() async throws {
    let scratch = try GeoScratch(self)
    let multi =
      #"{"type":"Feature","properties":{"uniterm:id":"trucks/m"},"geometry":{"type":"MultiPoint","coordinates":[[1,1],[2,2]]}}"#
    let collection =
      #"{"type":"Feature","properties":{"uniterm:id":"trucks/c"},"geometry":{"type":"GeometryCollection","geometries":[{"type":"Point","coordinates":[3,3]}]}}"#
    let line =
      #"{"type":"Feature","properties":{"uniterm:id":"trucks/l"},"geometry":{"type":"LineString","coordinates":[[0,0],[1,1]]}}"#

    for odd in [multi, collection] {
      let (applet, _) = try await loaded(
        try GeoScratch(self), [stored("trucks/1", "A", 3, 4), odd])
      let before = applet.document

      for (name, arguments) in [
        ("clear-pins", ["prefix": .string("trucks")]),
        ("set-pins", ["prefix": .string("trucks"), "pins": .array([pin("trucks/1")])]),
      ] as [(String, [String: JSONValue])] {
        XCTAssertEqual(send(name, arguments, to: applet).code, .refused, name)
      }

      XCTAssertEqual(applet.document, before)
    }

    let (applet, _) = try await loaded(scratch, [stored("trucks/1", "A", 3, 4), line])

    XCTAssertEqual(
      send("clear-pins", ["prefix": .string("trucks")], to: applet).fields["removed"], .number(1))
    XCTAssertTrue(text(applet).contains("trucks/l"), "the LineString stays")
  }

  /// Catches set-pins leaving a second holder of an ID it wrote. An ID that two Points hold is
  /// refused when listed. When it is not listed, clear removes both.
  func testSetPinsNeverLeavesASecondHolderOfAnID() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(
      scratch, [stored("trucks/1", "A", 3, 4), stored("trucks/1", "B", 5, 6)])
    let before = applet.document

    let listed = send(
      "set-pins", ["prefix": .string("trucks"), "pins": .array([pin("trucks/1")])], to: applet)

    XCTAssertEqual(listed.code, .refused)
    XCTAssertEqual(applet.document, before)

    let replaced = send("set-pins", ["prefix": .string("trucks"), "pins": .array([])], to: applet)

    XCTAssertNil(replaced.code)
    XCTAssertEqual(replaced.fields["removed"], .number(2))
  }

  // MARK: One replacement

  /// Catches set-pins that changes a listed pin by dropping its other properties or moving it in the
  /// file, and one that costs more than one undo step. A listed pin the document holds is patched in
  /// place and keeps its unknown property and its place, an unlisted pin goes, and a new one is
  /// added, as one step.
  func testSetPinsPatchesInPlaceRemovesTheRestAndIsOneStep() async throws {
    let scratch = try GeoScratch(self)
    let features = [
      GeoFixtures.point("User", 1, 2),
      stored("trucks/1", "One", 3, 4),
      stored("trucks/2", "Two", 5, 6, extra: #""owner":"me""#),
      stored("trucks2/9", "Other", 7, 8),
    ]
    let (applet, _) = try await loaded(scratch, features)
    let original = try XCTUnwrap(applet.document)

    let reply = send(
      "set-pins",
      [
        "prefix": .string("trucks"),
        "pins": .array([pin("trucks/3", 9, 9, label: "Three"), pin("trucks/2", label: "Two b")]),
      ], to: applet)

    XCTAssertEqual(reply.fields["added"], .number(1))
    XCTAssertEqual(reply.fields["changed"], .number(1))
    XCTAssertEqual(reply.fields["removed"], .number(1))
    XCTAssertEqual(try storedIDs(applet), ["trucks/2", "trucks2/9", "trucks/3"])
    XCTAssertTrue(text(applet).contains(#""owner":"me""#))
    XCTAssertTrue(text(applet).contains("Two b"))
    XCTAssertFalse(text(applet).contains("trucks/1"))

    applet.undoManager.undo()

    XCTAssertEqual(applet.document, original)
    XCTAssertFalse(applet.undoManager.canUndo)
  }

  /// Catches a command that changes nothing still leaving an undo step and an unsaved mark. A
  /// clear of an empty scope, a set that lists what the document holds, and a remove of an
  /// unknown ID all leave the document and the undo stack alone.
  func testACommandThatChangesNothingLeavesNoUndoStepAndNoUnsavedMark() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(scratch, [stored("trucks/1", "One", 3, 4)])

    XCTAssertEqual(
      send("clear-pins", ["prefix": .string("drones")], to: applet).fields["removed"], .number(0))

    let same = send(
      "set-pins",
      ["prefix": .string("trucks"), "pins": .array([.object(["id": .string("trucks/1")])])],
      to: applet)

    XCTAssertEqual(same.fields["changed"], .number(0))

    let missing = send("remove-pin", ["id": .string("trucks/404")], to: applet)

    XCTAssertEqual(missing.fields["removed"], .bool(false))
    XCTAssertFalse(applet.undoManager.canUndo)
    XCTAssertTrue(applet.unsavedWork.isEmpty)
  }

  /// Catches an omitted field that resets the pin, and an empty string that does not. An omitted
  /// label, accent, or glyph keeps the pin's value, and an empty one sets it back to the default.
  func testAnOmittedFieldKeepsTheValueAndAnEmptyOneResetsIt() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await loaded(scratch, [GeoFixtures.point("User", 1, 2)])

    _ = send(
      "add-pin",
      [
        "id": .string("trucks/1"), "coordinate": coordinate(3, 4), "label": .string("One"),
        "accent": .string("peach"), "glyph": .string("T"),
      ], to: applet)
    _ = send("add-pin", ["id": .string("trucks/1"), "coordinate": coordinate(5, 6)], to: applet)

    XCTAssertTrue(text(applet).contains("One"))
    XCTAssertTrue(text(applet).contains("peach"))

    _ = send(
      "add-pin",
      [
        "id": .string("trucks/1"), "label": .string(""), "accent": .string(""),
        "glyph": .string(""),
      ],
      to: applet)

    XCTAssertFalse(text(applet).contains("One"))
    XCTAssertFalse(text(applet).contains("peach"))
    XCTAssertFalse(text(applet).contains("uniterm:glyph"))
    XCTAssertTrue(text(applet).contains("trucks/1"))
  }

  // MARK: The past-limit notice

  /// Catches a notice that disagrees with the reader. With the point bound at five, a file whose
  /// shapes hold four points, among a LineString that shows none, shows four. The next add is
  /// shown and says nothing. The add after it is past the bound, and its reply says so. After each
  /// read, the pin is shown exactly when the reply carried no notice. MapKit refuses a document
  /// that holds a point off the globe, so the patcher's skip of such a point is proven on bytes
  /// in the patcher's own tests.
  func testAnAddPastThePointBoundCarriesTheNoticeTheReaderAgreesWith() async throws {
    let scratch = try GeoScratch(self)
    let collection =
      #"{"type":"Feature","properties":{},"geometry":{"type":"GeometryCollection","geometries":[{"type":"Point","coordinates":[3,3]}]}}"#
    let file = try scratch.write(
      "bound.geojson",
      GeoFixtures.collection([
        GeoFixtures.point("A", 1, 1), GeoFixtures.line, GeoFixtures.multiPoint, collection,
      ]))
    let applet = emptyPane()

    applet.limits.maxPoints = 5
    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value
    access = try scope(of: scratch)

    XCTAssertEqual(applet.filePinsShown.count, 4, "\(applet.statusNotices.map(\.text))")

    for (index, shown) in [true, false, false].enumerated() {
      let reply = add("trucks/\(index)", Double(index + 10), 30, to: applet)
      await settle(applet)

      XCTAssertEqual(reply.fields["created"], .bool(true))
      XCTAssertEqual(reply.fields["notice"] == nil, shown, "add \(index)")
      XCTAssertEqual(
        applet.filePinsShown.contains { $0.coordinate.latitude == Double(index + 10) }, shown,
        "add \(index)")
    }
  }

  /// Catches a known count that is not widened by an edit, and one that survives an undo. With the
  /// bound at three and one pin shown, three adds in one turn, before any read settles, put the
  /// third past the bound, and only its reply says so.
  func testTheKnownCountWidensAcrossAnUnsettledBurst() async throws {
    let (applet, _) = try await loaded(
      try GeoScratch(self), [GeoFixtures.point("User", 1, 2)], maxPoints: 3)
    let replies = (1...3).map { add("trucks/\($0)", Double($0), 5, to: applet) }

    XCTAssertEqual(replies.map { $0.fields["notice"] == nil }, [true, true, false])

    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.count, 3)
  }

  /// Catches a count left over from before an undo. Two adds settle at the bound of three. Two
  /// undos put back a document of one pin, and the next add, before any read settles, is shown.
  /// A pane that kept the old count would say the new pin is past the bound.
  func testAnUndoDropsTheKnownCountSoTheNextAddIsJudgedOnTheDocumentItHolds() async throws {
    let (applet, _) = try await loaded(
      try GeoScratch(self), [GeoFixtures.point("User", 1, 2)], maxPoints: 3)

    XCTAssertNil(add("trucks/1", 1, 5, to: applet).fields["notice"])
    XCTAssertNil(add("trucks/2", 2, 5, to: applet).fields["notice"])
    await settle(applet)

    applet.undoManager.undo()
    applet.undoManager.undo()

    let again = add("trucks/3", 3, 5, to: applet)

    XCTAssertEqual(again.fields["created"], .bool(true))
    XCTAssertNil(again.fields["notice"], "the count from before the undo was kept")

    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.count, 2)
  }

  // MARK: The prefix bound

  /// Catches a schema cap, a limit, and a scope check that disagree. The longest prefix passes
  /// dispatch and the scope check, and a pin ID of the longest length sits under it. One byte more is
  /// refused at dispatch.
  func testThePrefixBoundIsOneRuleAcrossTheSchemaTheLimitAndTheScope() throws {
    let applet = emptyPane()
    let limit = CommandPinLimits.maxPrefixBytes
    let longest = String(repeating: "p", count: limit)
    let id = longest + "/" + String(repeating: "y", count: CommandPinLimits.maxIDBytes - limit - 1)

    XCTAssertEqual(id.utf8.count, CommandPinLimits.maxIDBytes)
    XCTAssertNil(
      send("set-pins", ["prefix": .string(longest), "pins": .array([pin(id)])], to: applet).code)
    XCTAssertEqual(try storedIDs(applet), [id])
    XCTAssertNil(send("clear-pins", ["prefix": .string(longest)], to: applet).code)

    let tooLong = send(
      "clear-pins", ["prefix": .string(longest + "p")], to: applet)

    XCTAssertEqual(tooLong.code, .badArgument)
    XCTAssertTrue(tooLong.message.contains("\(limit)"), tooLong.message)
  }

  // MARK: Where the commands stand

  /// Catches the changed menu leaving the retired Clear Program Pins behind.
  func testClearProgramPinsIsGoneFromTheMenu() {
    XCTAssertFalse(MapViewerApplet.commandSet.commands.map(\.name).contains("clear-program-pins"))
  }

  // MARK: Edits while the user is asked

  private static let settlingRefusal =
    "the map is settling its unsaved pins with the user. Try again once that ends"

  /// A file with one stored pin, shown in a pane, with one more pin the user has not saved.
  private func unsavedPane(_ scratch: GeoScratch) async throws -> (MapViewerApplet, RecordingHost) {
    let (applet, _) = try await loaded(scratch, [stored("trucks/1", "One", 3, 4)])

    applet.addPin(at: GeoCoordinate(latitude: 5, longitude: 5))
    await settle(applet)

    return (applet, try XCTUnwrap(hosts.last))
  }

  /// Catches a program that holds a close or a quit at its unsaved question, by editing the map
  /// while each question is up, which brought the question back for as long as it went on. The
  /// program's edit is refused with words that say to try again, the question comes once, and the
  /// program edits again once the close has its answer.
  ///
  /// The settlement is the one a pane close, a window close, and a quit build over the whole applet.
  func testAProgramsEditWhileACloseAsksIsRefusedAndTheQuestionComesOnce() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await unsavedPane(scratch)
    var questions = 0
    var calls: [Call] = []

    let settlement = UnsavedSettlement(
      parties: { [UnsavedParty(applet)] }, waitDetail: { "" }, stopTitle: "Stop",
      lifetime: LinkLifetime(), awaitSaves: { _, _ in .ended },
      ask: { [self] _, _ in
        questions += 1

        if questions <= 25 { calls.append(add("trucks/q\(questions)", to: applet)) }

        return .discard
      })

    let went = await settlement.run()

    XCTAssertTrue(went)
    XCTAssertEqual(questions, 1, "the program's edits brought the question back")
    XCTAssertEqual(calls.map(\.code), [.refused])
    XCTAssertEqual(calls.first?.message, Self.settlingRefusal)
    XCTAssertNil(add("trucks/2", to: applet).code, "the program stayed refused after the answer")
  }

  /// Catches a hold that covers only the tabs a question listed, where a program's edit to a clean
  /// tab of the pane brings the question back. The edit to the clean tab is refused too.
  func testAProgramsEditToACleanTabWhileACloseAsksIsRefused() async throws {
    let scratch = try GeoScratch(self)
    let (applet, _) = try await unsavedPane(scratch)
    let other = try scratch.write(
      "other.geojson", GeoFixtures.collection([stored("b/1", "B", 1, 1)]))

    applet.addTab(opening: other, startDirectory: scratch.url.path, for: nil)
    await applet.selected.untilSettled()

    var questions = 0
    var calls: [Call] = []

    let settlement = UnsavedSettlement(
      parties: { [UnsavedParty(applet)] }, waitDetail: { "" }, stopTitle: "Stop",
      lifetime: LinkLifetime(), awaitSaves: { _, _ in .ended },
      ask: { [self] _, _ in
        questions += 1

        if questions <= 25 { calls.append(add("b/q\(questions)", to: applet)) }

        return .discard
      })

    let went = await settlement.run()

    XCTAssertTrue(went)
    XCTAssertEqual(questions, 1, "the program's edits to a clean tab brought the question back")
    XCTAssertEqual(calls.map(\.code), [.refused])
    XCTAssertEqual(calls.first?.message, Self.settlingRefusal)
  }

  /// Catches a tab close whose own settlement leaves the closing tab open to a program's edits,
  /// since a close of some tabs builds its party apart from the pane's. The edit is refused, the
  /// question comes once, and the tab closes.
  func testAProgramsEditWhileATabCloseAsksIsRefusedAndTheTabCloses() async throws {
    let scratch = try GeoScratch(self)
    let (applet, host) = try await unsavedPane(scratch)
    let edited = applet.selected
    let other = try scratch.write(
      "other.geojson", GeoFixtures.collection([stored("b/1", "B", 1, 1)]))

    applet.addTab(opening: other, startDirectory: scratch.url.path, for: nil)
    await applet.selected.untilSettled()
    applet.select(edited)

    var calls: [Call] = []

    host.unsavedAnswer = .discard
    host.whileUnsavedAsked = { [self] count in
      if count <= 25 { calls.append(add("trucks/q\(count)", to: applet)) }
    }

    let result = await applet.closeTabs(ids: [edited.id])

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(host.unsavedQuestions.count, 1, "the program's edits brought the question back")
    XCTAssertEqual(calls.map(\.code), [.refused])
    XCTAssertEqual(calls.first?.message, Self.settlingRefusal)
  }

  /// Catches a program that brings the Clear File Pins question back by editing while it is up. The
  /// edit is refused, and one Discard clears the file's pins.
  func testAProgramsEditWhileClearFilePinsAsksIsRefused() async throws {
    let scratch = try GeoScratch(self)
    let (applet, host) = try await unsavedPane(scratch)

    host.holdsQuestions = true

    var asked = host.questions.stream.makeAsyncIterator()

    applet.clearFile()
    await asked.next()

    let call = add("trucks/2", to: applet)

    XCTAssertEqual(call.code, .refused)
    XCTAssertEqual(call.message, Self.settlingRefusal)

    host.pendingAnswer?.resume(returning: true)
    host.pendingAnswer = nil
    await applet.asking?.value

    XCTAssertEqual(host.confirmations.count, 1, "the question came back")
    XCTAssertTrue(applet.unsavedWork.isEmpty)
    XCTAssertNil(add("trucks/2", to: applet).code, "the program stayed refused after the answer")
  }

  /// Catches a program that brings back the discard question of a sent file by editing while it is
  /// up. The edit is refused, and one Discard opens the file.
  func testAProgramsEditWhileASentFileAsksIsRefused() async throws {
    let scratch = try GeoScratch(self)
    let (applet, host) = try await unsavedPane(scratch)
    let next = try scratch.write("next.geojson", GeoFixtures.collection([stored("b/1", "B", 1, 1)]))

    host.holdsQuestions = true

    var asked = host.questions.stream.makeAsyncIterator()

    let swap = try applet.replaceSource(withSent: next, startDirectory: scratch.url.path)

    await asked.next()

    let call = add("trucks/2", to: applet)

    XCTAssertEqual(call.code, .refused)
    XCTAssertEqual(call.message, Self.settlingRefusal)

    host.pendingAnswer?.resume(returning: true)
    host.pendingAnswer = nil
    _ = await swap.result

    XCTAssertEqual(host.confirmations.count, 1, "the question came back")
    XCTAssertEqual(try storedIDs(applet), ["b/1"])
  }
}

private actor OpenGate {
  private var continuation: CheckedContinuation<Void, Never>?
  private var arrival: CheckedContinuation<Void, Never>?
  private var isOpen = false
  private var arrived = false

  func wait() async {
    arrived = true
    arrival?.resume()
    arrival = nil

    if isOpen { return }

    await withCheckedContinuation { continuation = $0 }
  }

  func waitForArrival() async {
    if arrived { return }

    await withCheckedContinuation { arrival = $0 }
  }

  func open() {
    isOpen = true
    continuation?.resume()
    continuation = nil
  }
}

private actor ReadCounter {
  private var count = 0

  func next() -> Int {
    count += 1
    return count
  }
}
