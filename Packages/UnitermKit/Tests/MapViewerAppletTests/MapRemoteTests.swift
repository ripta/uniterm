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

/// Collects the events a pane emits, as an exec driver's channel would receive them.
@MainActor
private final class EventRecorder: AppletEventSink {
  private(set) var events: [(name: String, data: JSONValue)] = []

  /// What the receiver may be told about the pane's file right now.
  var readAccess = ReadAccess.none

  func deliver(event name: String, data: JSONValue) { events.append((name, data)) }

  func outletClosed() {}

  func reset() { events = [] }
}

/// One command sent through shared dispatch. The map answers at once, so the result is set when
/// the turn runs.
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
}

/// The map's program commands, sent through the dispatcher a window uses.
///
/// These prove what a command does to the pane, and that a refused one changes nothing. They
/// cannot prove how MapKit draws or clusters the pins.
@MainActor
final class MapRemoteTests: XCTestCase {
  private var turns: [@MainActor () -> Void] = []
  private var dispatcher: ControlDispatcher!

  override func setUp() async throws {
    dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }
  }

  // MARK: Support

  private func send(
    _ name: String, _ arguments: [String: JSONValue] = [:], to applet: MapViewerApplet,
    version: AppletSchemaVersion = AppletSchemaVersion(0, 0)
  ) -> Call {
    let call = Call()
    let submission = AppletCommandSubmission(
      appletType: MapViewerDescription.typeID, schemaVersion: version, name: name,
      arguments: .object(arguments))

    dispatcher.submit(
      submission, to: applet, authority: { nil }, reads: .none,
      tab: applet.publishedTabs.selected, reply: { call.result = $0 })

    let bodies = turns
    turns = []

    for body in bodies { body() }

    return call
  }

  private func addPin(
    _ id: String, _ latitude: Double = 10, _ longitude: Double = 20, label: String? = nil,
    to applet: MapViewerApplet
  ) -> Call {
    var fields: [String: JSONValue] = [
      "id": .string(id),
      "coordinate": .object(["latitude": .number(latitude), "longitude": .number(longitude)]),
    ]

    if let label { fields["label"] = .string(label) }

    return send("add-pin", fields, to: applet)
  }

  private func pane(
    file: Bool = false
  ) -> (MapViewerApplet, RecordingHost, EventRecorder) {
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let host = RecordingHost()
    let recorder = EventRecorder()

    applet.host = host
    applet.content.animatesCommands = false
    applet.view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    applet.view.layoutSubtreeIfNeeded()
    _ = applet.events.connect(recorder)

    return (applet, host, recorder)
  }

  // MARK: Retired names

  /// Catches a retired command that still runs, one that falls through to the generic unknown reply,
  /// and one that reads its arguments first. Each old name is refused by name, whatever its
  /// arguments, with text that names its replacement. Nothing changes, and a driver written for the
  /// layers is never read under the new meaning.
  func testEachRetiredNameIsRefusedByNameBeforeAnyEffect() {
    let (applet, _, _) = pane()
    let replacements = [
      "add": "add-pin", "remove": "remove-pin", "clear": "clear-pins", "set-layer": "set-pins",
    ]

    for (name, replacement) in replacements {
      for arguments: [String: JSONValue] in [
        [:], ["layer": .string("trucks"), "pins": .string("junk")], ["id": .number(7)],
      ] {
        let call = send(name, arguments, to: applet)

        XCTAssertEqual(call.code, .unknownCommand, name)

        guard case .failure(let error)? = call.result else { return XCTFail("no failure") }

        XCTAssertEqual(error.reason, "retired", name)
        XCTAssertTrue(error.message.contains("retired the command \"\(name)\""), error.message)
        XCTAssertTrue(error.message.contains(replacement), error.message)
      }
    }

    XCTAssertNil(applet.document)
    XCTAssertFalse(applet.isDirty)
  }

  /// Catches a retired name that is read as a version problem or an unknown command. A caller
  /// written for the pre-reset 1.0 still fails at the version check first, and a name that was never
  /// a command keeps the generic unknown reply.
  func testTheVersionCheckComesFirstAndAnUnknownNameStaysUnknown() {
    let (applet, _, _) = pane()

    XCTAssertEqual(
      send("add", [:], to: applet, version: AppletSchemaVersion(1, 0)).code, .unsupportedVersion)

    guard case .failure(let error)? = send("nonesuch", [:], to: applet).result else {
      return XCTFail("no failure")
    }

    XCTAssertEqual(error.code, .unknownCommand)
    XCTAssertNil(error.reason)
  }

  /// Catches a region the map cannot take reaching MapKit, which raises on it, and a program's
  /// move that is lost at a reopen where the user's identical move is kept.
  func testSetRegionRunsGeoRegionsChecksAndIsSaved() throws {
    let (applet, _, _) = pane()

    func region(_ latitude: Double, _ delta: Double) -> [String: JSONValue] {
      [
        "center": .object(["latitude": .number(latitude), "longitude": .number(10)]),
        "span": .object(["latitude-delta": .number(delta), "longitude-delta": .number(delta)]),
      ]
    }

    XCTAssertEqual(send("set-region", region(89, 10), to: applet).code, .badArgument)
    XCTAssertEqual(send("set-region", region(0, 0), to: applet).code, .badArgument)
    XCTAssertNil(send("set-region", region(48, 2), to: applet).code)
    XCTAssertEqual(applet.content.mapView.region.center.latitude, 48, accuracy: 0.5)
    XCTAssertEqual(applet.record.region?.center.latitude ?? .nan, 48, accuracy: 0.0001)

    let saved = applet.record.region

    applet.content.mapView(applet.content.mapView, regionDidChangeAnimated: false)

    XCTAssertEqual(applet.record.region, saved, "MapKit's report after the set was saved")

    let reopened = try MapViewerApplet(
      restoring: applet.describe(), directories: DirectoryResolver.testing(), sources: .testing())

    XCTAssertEqual(reopened.record.region, saved)
  }

  /// Catches a refused region that is saved anyway.
  func testARefusedSetRegionIsNotSaved() {
    let (applet, _, _) = pane()

    let off: [String: JSONValue] = [
      "center": .object(["latitude": .number(89), "longitude": .number(10)]),
      "span": .object(["latitude-delta": .number(10), "longitude-delta": .number(10)]),
    ]

    XCTAssertEqual(send("set-region", off, to: applet).code, .badArgument)
    XCTAssertNil(applet.record.region)
  }

  /// Catches a command on a pane that closed, which would draw on a dead map.
  func testAClosedPaneRefusesCommands() {
    let (applet, _, _) = pane()

    applet.close()

    XCTAssertNotNil(addPin("a/1", to: applet).code)
  }

  // MARK: The layout

  /// Catches a layout file that carries a program's pin. A program's pin is an edit to the document,
  /// so it is unsaved work in the undo-only part and never in the layout payload.
  func testNothingFromAProgramIsInTheLayoutPayload() throws {
    let (applet, _, _) = pane()

    _ = addPin("secret/id", label: "secret-label", to: applet)

    let description = applet.describe()
    let payload = String(decoding: try JSONEncoder().encode(description.payload), as: UTF8.self)

    for word in ["secret", "secret-label"] {
      XCTAssertFalse(payload.contains(word), word)
    }

    XCTAssertNotNil(description.undoState)
    XCTAssertTrue(applet.isDirty)
  }

  /// Catches a payload that still writes the retired layer count, and one that refuses a payload
  /// from a build that did. The writer omits the key, and a version 1 payload that holds it
  /// decodes with it ignored.
  func testThePayloadOmitsTheLayerCountAndReadsOneThatHoldsIt() throws {
    let (applet, _, _) = pane()
    let written = String(
      decoding: try JSONEncoder().encode(applet.describe().payload), as: UTF8.self)

    XCTAssertFalse(written.contains("commandLayerCount"))

    for count in [2, -1] {
      let old = AppletDescription(
        type: MapViewerDescription.typeID, version: MapViewerDescription.baseVersion,
        payload: .object([
          "style": .string("standard"), "commandLayerCount": .number(Double(count)),
        ]))

      XCTAssertNoThrow(try MapViewerDescription.decode(old), "count \(count)")
      XCTAssertNoThrow(
        try MapViewerApplet(
          restoring: old, directories: DirectoryResolver.testing(), sources: .testing()))
    }
  }

  /// Catches an old description whose undo-only part still holds command layers. The layers are
  /// ignored, the unsaved pins in the same part come back, and no layer is shown.
  func testAnOldUndoPartWithCommandLayersRestoresItsPinsAndIgnoresTheLayers() throws {
    let (applet, _, _) = pane()

    _ = addPin("trucks/1", to: applet)

    let described = applet.describe()
    let document = try XCTUnwrap(applet.document)
    var fields: [String: JSONValue] = [MapTab.unsavedKey: .string(document.base64EncodedString())]

    fields["commandLayers"] = .object([
      "version": .number(1), "counted": .array([]), "layers": .array([]),
    ])

    let old = AppletDescription(
      type: described.type, version: described.version, payload: described.payload,
      undoState: AppletUndoState(JSONValue.object(fields)))
    let reopened = try MapViewerApplet(
      restoring: old, directories: DirectoryResolver.testing(), sources: .testing())

    XCTAssertTrue(reopened.isDirty)
    XCTAssertEqual(reopened.document, applet.document)
  }

  // MARK: Versions

  /// Catches a command written for another major, or a minor the map lacks, running before it is
  /// refused. A caller written for 1.0, before the reset, is another major.
  func testACommandWrittenForAnotherVersionIsRefusedBeforeAnyEffect() {
    let (applet, _, _) = pane()

    for version in [
      AppletSchemaVersion(1, 0), AppletSchemaVersion(0, 1), AppletSchemaVersion(2, 0),
    ] {
      var fields: [String: JSONValue] = [:]

      fields = ["id": .string("a/1")]

      XCTAssertEqual(
        send("add-pin", fields, to: applet, version: version).code, .unsupportedVersion)
    }

    XCTAssertNil(applet.document)
  }

  // MARK: The published schema

  /// Catches an example that a driver author would copy and the map would refuse, and an event the
  /// channel would drop. Every example validates against its own schema and runs on a fresh pane.
  /// Every event the pane emits validates against the declared event.
  func testEveryExampleRunsAndEveryEventFitsItsSchema() throws {
    let schema = MapViewerApplet.remoteSchema

    XCTAssertEqual(schema.appletType, "map-viewer")
    XCTAssertEqual(schema.version, AppletSchemaVersion(0, 0))
    XCTAssertEqual(
      schema.commands.map(\.name),
      [
        "open", "add-pin", "remove-pin", "clear-pins", "set-pins", "pins", "read-pins",
        "set-region",
      ])
    XCTAssertEqual(schema.retired.map(\.name), ["add", "remove", "clear", "set-layer"])
    XCTAssertEqual(
      Set(schema.commands.filter(\.onePerTurn).map(\.name)),
      ["add-pin", "remove-pin", "clear-pins", "set-pins"])
    XCTAssertEqual(schema.events.map(\.name), ["map-clicked", "pin-selected"])

    for message in schema.commands + schema.events {
      XCTAssertFalse(message.summary.isEmpty, message.name)
      XCTAssertTrue(message.example != .object([:]) || message.name == "pins", message.name)
      XCTAssertNoThrow(
        try AppletValueSchema.object(message.arguments).validate(message.example, at: message.name))
    }

    let (applet, _, recorder) = pane()

    // `pins` refuses a call with no grant, and `read-pins` needs the handle a `pins` call made.
    // MapPinListingTests runs both through a grant.
    for command in schema.commands where !["open", "pins", "read-pins"].contains(command.name) {
      guard case .object(let arguments) = command.example else { return XCTFail("not an object") }

      XCTAssertNil(send(command.name, arguments, to: applet).code, command.name)
    }

    let annotation = MapPinAnnotation(
      pin: GeoPin(id: "0:0", coordinate: GeoCoordinate(latitude: 1, longitude: 1), label: "A"),
      layer: .file, layerAccent: .blue)
    let view = MapMarkerView(annotation: annotation, reuseIdentifier: MapMarkerView.pinReuse)

    applet.content.mapView(applet.content.mapView, didSelect: view)
    applet.content.clickBegan(atWindowPoint: NSPoint(x: 100, y: 100), hit: applet.content.mapView)
    applet.content.clickEnded(atWindowPoint: NSPoint(x: 100, y: 100))

    XCTAssertEqual(recorder.events.map(\.name), ["pin-selected", "map-clicked"])

    for event in recorder.events {
      let declared = try XCTUnwrap(schema.event(named: event.name))

      guard case .object(let fields) = event.data else { return XCTFail("not an object") }

      XCTAssertNoThrow(try declared.arguments.validate(fields, at: event.name), "\(event)")
    }
  }

  // MARK: Events

  /// Catches a click event that carries a pin's coordinate, a drag reported as a click, a click on
  /// a pin, a callout, or another view, and a second report of one click.
  func testOnlyASinglePressAndReleaseOnTheEmptyMapIsAClick() throws {
    let (applet, _, recorder) = pane()
    let view = applet.content
    let point = NSPoint(x: 300, y: 200)

    view.clickBegan(atWindowPoint: point, hit: view.mapView)
    view.clickEnded(atWindowPoint: point)

    XCTAssertEqual(recorder.events.count, 1)
    XCTAssertEqual(recorder.events.first?.name, "map-clicked")

    let center = view.mapView.convert(point, toCoordinateFrom: view.mapView)

    guard case .object(let fields)? = recorder.events.first?.data,
      case .number(let latitude)? = fields["latitude"],
      case .number(let longitude)? = fields["longitude"]
    else { return XCTFail("no coordinate") }

    XCTAssertEqual(latitude, center.latitude, accuracy: 0.0001)
    XCTAssertEqual(longitude, center.longitude, accuracy: 0.0001)

    view.clickEnded(atWindowPoint: point)

    XCTAssertEqual(recorder.events.count, 1, "one click reported twice")

    view.clickBegan(atWindowPoint: point, hit: view.mapView)
    view.clickDragged(toWindowPoint: NSPoint(x: 340, y: 200))
    view.clickEnded(atWindowPoint: point)

    XCTAssertEqual(recorder.events.count, 1, "a drag was a click")

    view.clickBegan(atWindowPoint: point, hit: view.mapView)
    view.clickEnded(atWindowPoint: NSPoint(x: 340, y: 200))

    XCTAssertEqual(recorder.events.count, 1, "a press that ended elsewhere was a click")

    let marker = MapMarkerView(annotation: nil, reuseIdentifier: MapMarkerView.pinReuse)
    let inner = NSView()

    marker.addSubview(inner)
    view.mapView.addSubview(marker)

    let outside = NSView()

    for hit in [marker, inner, outside] as [NSView] {
      view.clickBegan(atWindowPoint: point, hit: hit)
      view.clickEnded(atWindowPoint: point)
    }

    view.clickBegan(atWindowPoint: point, hit: nil)
    view.clickEnded(atWindowPoint: point)

    XCTAssertEqual(recorder.events.count, 1, "a click off the empty map was reported")
  }

  /// Catches a pin that tells the driver its label or any other value from the file, and a cluster
  /// that reports a pin. A pin carries its source and its address, and never its label. Selecting a
  /// cluster zooms to its members.
  func testSelectionMarksAPinAndExpandsAClusterSilently() throws {
    let (applet, _, recorder) = pane()
    let view = applet.content
    let secret = GeoPin(
      id: "3:0", coordinate: GeoCoordinate(latitude: 12.5, longitude: 99.5), label: "Secret home")
    let other = GeoPin(
      id: "4:0", coordinate: GeoCoordinate(latitude: 12.6, longitude: 99.6), label: "Other")
    let annotations = [secret, other].map {
      MapPinAnnotation(pin: $0, layer: .file, layerAccent: .blue)
    }

    view.mapView.addAnnotations(annotations)
    view.mapView(
      view.mapView,
      didSelect: MapMarkerView(annotation: annotations[0], reuseIdentifier: MapMarkerView.pinReuse))

    XCTAssertEqual(
      recorder.events.last?.data,
      .object([
        "source": .string("file"), "tab": .string(applet.publishedTabs.selected.replyText),
        "at": .object([
          "position": .string("3:0"),
          "coordinate": .object(["latitude": .number(12.5), "longitude": .number(99.5)]),
        ]),
      ]), "a map with no file shows nothing of a user's file, so the address is allowed")
    XCTAssertEqual(recorder.events.count, 1)

    let before = view.mapView.region.span.latitudeDelta
    let cluster = MKClusterAnnotation(memberAnnotations: annotations)

    view.mapView(
      view.mapView,
      didSelect: MapMarkerView(annotation: cluster, reuseIdentifier: MapMarkerView.clusterReuse))

    XCTAssertEqual(recorder.events.count, 1, "a cluster reported a pin")
    XCTAssertLessThan(view.mapView.region.span.latitudeDelta, before)
  }

  /// Catches an address sent to a receiver that may not read the file, one fixed when the driver
  /// attached instead of at each event, a unique ID that goes out as a position, and a MultiPoint
  /// member that goes out as an ID. The access is asked at each select. A pin a stored ID alone
  /// names carries the ID, and any other carries its position and the coordinate shown there.
  func testPinSelectedCarriesTheAddressOnlyWhileTheReceiverMayReadTheFile() async throws {
    let scratch = try GeoScratch(self)
    let file = try scratch.write(
      "places.geojson",
      GeoFixtures.collection([
        GeoFixtures.point("Truck", 10, 20, extra: #""uniterm:id":"trucks/7""#),
        GeoFixtures.multiPoint,
        GeoFixtures.point("Plain", 30, 40),
      ]))
    let (applet, _, recorder) = pane()

    applet.replaceSource(with: file, startDirectory: scratch.url.path)
    await applet.opening?.value

    func select(_ id: String, _ latitude: Double, _ longitude: Double) {
      let annotation = MapPinAnnotation(
        pin: GeoPin(
          id: id, coordinate: GeoCoordinate(latitude: latitude, longitude: longitude), label: "L"),
        layer: .file, layerAccent: .blue)

      applet.content.mapView(
        applet.content.mapView,
        didSelect: MapMarkerView(annotation: annotation, reuseIdentifier: MapMarkerView.pinReuse))
    }

    let tab = JSONValue.string(applet.publishedTabs.selected.replyText)
    let marker: JSONValue = .object(["source": .string("file"), "tab": tab])

    select("0:0", 20, 10)

    XCTAssertEqual(recorder.events.last?.data, marker, "no access, no address")

    recorder.readAccess = ReadAccess(scope: try ReadScope(directories: [scratch.url.path]))
    select("0:0", 20, 10)

    XCTAssertEqual(
      recorder.events.last?.data,
      .object(["source": .string("file"), "tab": tab, "id": .string("trucks/7")]))

    select("1:1", 21, 11)

    XCTAssertEqual(
      recorder.events.last?.data,
      .object([
        "source": .string("file"), "tab": tab,
        "at": .object([
          "position": .string("1:1"),
          "coordinate": .object(["latitude": .number(21), "longitude": .number(11)]),
        ]),
      ]))

    select("2:0", 40, 30)

    guard case .object(let plain)? = recorder.events.last?.data else { return XCTFail("no event") }

    XCTAssertNil(plain["id"])
    XCTAssertNotNil(plain["at"])

    recorder.readAccess = .none
    select("0:0", 20, 10)

    XCTAssertEqual(recorder.events.last?.data, marker, "the access is asked at each event")

    for event in recorder.events {
      let declared = try XCTUnwrap(MapViewerApplet.remoteSchema.event(named: event.name))

      guard case .object(let fields) = event.data else { return XCTFail("not an object") }

      XCTAssertNoThrow(try declared.arguments.validate(fields, at: event.name), "\(event)")
    }
  }

  /// Catches a selection restored after an edit redraws the pins that reports itself as the user's,
  /// and events queued for a driver that is not attached.
  func testARedrawnSelectionIsNotReportedAndNoDriverMeansNoEvents() async throws {
    let (applet, _, recorder) = pane()
    let view = applet.content

    _ = addPin("a/1", to: applet)
    await applet.editing?.value

    let annotation = try XCTUnwrap(
      view.mapView.annotations.compactMap { $0 as? MapPinAnnotation }.first)

    view.mapView.selectAnnotation(annotation, animated: false)
    recorder.reset()

    _ = addPin("a/2", 11, 21, to: applet)
    await applet.editing?.value

    let again = try XCTUnwrap(
      view.mapView.annotations.compactMap { $0 as? MapPinAnnotation }.first { $0.pin.id == "0:0" })

    XCTAssertTrue(view.mapView.selectedAnnotations.contains { $0 === again })
    XCTAssertTrue(recorder.events.isEmpty, "\(recorder.events)")

    let (quiet, _, _) = pane()

    quiet.events.close()
    quiet.pinSelected(again)
    quiet.mapClicked(at: GeoCoordinate(latitude: 1, longitude: 1))
  }

  /// Catches a press on MapKit's own controls, such as the zoom control, that reports a click on
  /// the map. A control, and a view MapKit names as a control, compass, scale, or legal link, is
  /// not the empty map. A plain view of the map is.
  func testAPressOnAMapControlIsNotAClick() {
    let (applet, _, recorder) = pane()
    let view = applet.content
    let point = NSPoint(x: 300, y: 200)

    final class MKZoomControlStandIn: NSView {}
    final class MKCompassButtonStandIn: NSView {}

    let plain = NSView()
    let button = NSButton(title: "", target: nil, action: nil)
    let zoom = MKZoomControlStandIn()
    let compass = MKCompassButtonStandIn()
    let inner = NSView()

    compass.addSubview(inner)

    for child in [plain, button, zoom, compass] as [NSView] { view.mapView.addSubview(child) }

    for hit in [button, zoom, inner] as [NSView] {
      view.clickBegan(atWindowPoint: point, hit: hit)
      view.clickEnded(atWindowPoint: point)
    }

    XCTAssertTrue(recorder.events.isEmpty, "\(recorder.events)")

    view.clickBegan(atWindowPoint: point, hit: plain)
    view.clickEnded(atWindowPoint: point)

    XCTAssertEqual(recorder.events.count, 1)

    view.clickBegan(atWindowPoint: point, hit: plain, clickCount: 2)
    view.clickEnded(atWindowPoint: point)
    view.clickBegan(atWindowPoint: point, hit: plain, control: true)
    view.clickEnded(atWindowPoint: point)

    XCTAssertEqual(recorder.events.count, 1)
  }

  /// Catches a restored selection that swallows the user's next real one. When MapKit never
  /// reports the restored selection, deselecting the pin clears the mark, so the next selection is
  /// reported.
  func testADeselectClearsARestoredSelectionMarkSoTheNextSelectIsReported() throws {
    let (applet, _, recorder) = pane()
    let view = applet.content
    let annotation = MapPinAnnotation(
      pin: GeoPin(id: "0:0", coordinate: GeoCoordinate(latitude: 1, longitude: 1), label: "A"),
      layer: .file, layerAccent: .blue)
    let marker = MapMarkerView(annotation: annotation, reuseIdentifier: MapMarkerView.pinReuse)

    view.markSelectionRestored(annotation)
    view.mapView(view.mapView, didDeselect: marker)
    view.mapView(view.mapView, didSelect: marker)

    XCTAssertEqual(recorder.events.count, 1)
  }

  /// Catches a pane that leaves its driver attached after it closes.
  func testClosingThePaneClosesItsEventOutlet() {
    let (applet, _, _) = pane()

    applet.close()

    XCTAssertTrue(applet.events.isClosed)
  }

  /// Catches a refusal that tells a program to use open on an empty pane only. Open adds a tab
  /// beside the others, so the message says that and names send for replacing a tab's file.
  func testAProgramsTabOpenRefusalNamesOpenAndSend() {
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
    let text = applet.programTabOpenRefusal

    XCTAssertTrue(text.contains("cannot add a blank tab"), text)
    XCTAssertTrue(text.contains("Use open to add a map file as a tab"), text)
    XCTAssertTrue(text.contains("send"), text)
  }
}
