import AppKit
import AppletKit
import AppletTestSupport
import DirectoryTestSupport
import Foundation
import GeoData
import MapKit
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// The selected pin across changes to the map's pins.
///
/// A pin's ID is its place in the file, so a selection kept by ID lands on another pin once an
/// earlier pin is removed. Remove Pin then removes a pin the user did not choose. Each test selects
/// a pin by its label, changes the file's pins, and reads the labels the map and the pin list hold
/// selected. None of them proves what MapKit draws.
@MainActor
final class MapPinSelectionTests: XCTestCase {
  private func loaded(_ scratch: GeoScratch, _ features: [String]) async throws -> MapViewerApplet {
    let file = try scratch.write("pins.geojson", GeoFixtures.collection(features))
    let applet = MapViewerApplet(
      startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())

    applet.view.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
    applet.replaceSource(with: file, startDirectory: file.deletingLastPathComponent().path)
    await applet.opening?.value

    applet.content.setPinList(visible: true)
    applet.view.layoutSubtreeIfNeeded()

    return applet
  }

  private func settle(_ applet: MapViewerApplet) async {
    await applet.editing?.value
  }

  private func pin(_ label: String, in applet: MapViewerApplet) throws -> GeoPin {
    try XCTUnwrap(applet.filePinsShown.first { $0.label == label }, "no pin is labeled \(label)")
  }

  private func select(_ label: String, in applet: MapViewerApplet) throws {
    let annotation = try XCTUnwrap(
      applet.content.mapView.annotations.compactMap { $0 as? MapPinAnnotation }.first {
        $0.pin.label == label
      })

    applet.content.mapView.selectAnnotation(annotation, animated: false)
  }

  /// The label of the pin selected on the map, then the label of the row selected in the list.
  private func selection(_ applet: MapViewerApplet) throws -> [String?] {
    let list = try XCTUnwrap(applet.content.pinList)
    let row = list.selectedID.flatMap { id in list.shown.first { $0.id == id } }

    return [applet.content.selectedFilePin?.pin.label, row?.label]
  }

  /// A, B, a second pin at B's coordinate, and C. The twin shows a match by coordinate picking it.
  private let four = [
    GeoFixtures.point("A", 1, 1), GeoFixtures.point("B", 2, 2), GeoFixtures.point("B twin", 2, 2),
    GeoFixtures.point("C", 3, 3),
  ]

  /// Catches a selection that moves to the next pin when an earlier pin is removed, and a Remove
  /// Pin that then removes that pin. B stays selected on the map and in the list, and Remove Pin
  /// removes B. Nothing is selected after it, so a second Remove Pin removes nothing.
  func testRemovingAnEarlierPinKeepsTheSelectionAndRemovePinTakesThatPin() async throws {
    let applet = try await loaded(try GeoScratch(self), four)

    try select("B", in: applet)
    _ = applet.selected.applyEdit(.remove(try pin("A", in: applet)), named: "Remove Pin")
    await settle(applet)

    XCTAssertEqual(try selection(applet), ["B", "B"])

    applet.removeSelectedPin()
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["B twin", "C"])
    XCTAssertEqual(try selection(applet), [nil, nil])

    applet.removeSelectedPin()
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["B twin", "C"])
  }

  /// Catches an undo or a redo that moves the selection, since each swaps the whole document. The
  /// pin selected before each one is the pin selected after it, whether or not it was the pin
  /// selected when the edit was made.
  func testUndoAndRedoKeepTheSelectionOnTheSamePin() async throws {
    let applet = try await loaded(try GeoScratch(self), four)

    try select("B", in: applet)
    _ = applet.selected.applyEdit(.remove(try pin("A", in: applet)), named: "Remove Pin")
    await settle(applet)

    applet.undoManager.undo()
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A", "B", "B twin", "C"])
    XCTAssertEqual(try selection(applet), ["B", "B"])

    try select("C", in: applet)
    applet.undoManager.redo()
    await settle(applet)

    XCTAssertEqual(try selection(applet), ["C", "C"])

    applet.undoManager.undo()
    await settle(applet)

    XCTAssertEqual(try selection(applet), ["C", "C"])
  }

  /// Catches a selection lost or moved when two edits land in one read. The second edit names the
  /// twin by the place it has after the first, and B stays selected.
  func testTwoEditsBeforeOneReadKeepTheSelection() async throws {
    let applet = try await loaded(try GeoScratch(self), four)
    let twin = try pin("B twin", in: applet)

    try select("B", in: applet)
    _ = applet.selected.applyEdit(.remove(try pin("A", in: applet)), named: "Remove Pin")
    _ = applet.selected.applyEdit(
      .remove(GeoPin(id: "1:0", coordinate: twin.coordinate, label: twin.label)),
      named: "Remove Pin")
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["B", "C"])
    XCTAssertEqual(try selection(applet), ["B", "B"])
  }

  /// Catches a program's replace that drops the selected pin and leaves its replacement selected.
  /// The new pin takes the removed pin's place in the file, and it is not the pin the user chose.
  func testAScopedReplaceThatDropsTheSelectedPinSelectsNothing() async throws {
    let applet = try await loaded(
      try GeoScratch(self),
      [
        GeoFixtures.point("A", 1, 1),
        GeoFixtures.point("One", 2, 2, extra: #""uniterm:id":"bus/1""#),
      ])
    let scope = try XCTUnwrap(PinIDScope(prefix: "bus"))

    try select("One", in: applet)
    _ = applet.selected.applyEdit(
      .setScope(
        scope,
        [
          ScopedPin(
            id: "bus/2",
            patch: PinPatch(
              coordinate: GeoCoordinate(latitude: 4, longitude: 4), label: .set("Two")))
        ]), named: "Replace Pins")
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A", "Two"])
    XCTAssertEqual(try selection(applet), [nil, nil])
  }

  /// Catches a relabeled MultiPoint member whose selection stays on the member that takes its
  /// place. The patcher moves the relabeled member out to a feature of its own, at the end.
  func testRelabelingASelectedMultiPointMemberKeepsItSelected() async throws {
    let applet = try await loaded(
      try GeoScratch(self), [GeoFixtures.point("A", 1, 1), GeoFixtures.multiPoint])
    let first = try XCTUnwrap(applet.filePinsShown.first { $0.id == "1:0" })
    let annotation = try XCTUnwrap(
      applet.content.mapView.annotations.compactMap { $0 as? MapPinAnnotation }.first {
        $0.pin.id == "1:0"
      })

    applet.content.mapView.selectAnnotation(annotation, animated: false)
    applet.update(
      first, to: GeoPin(id: first.id, coordinate: first.coordinate, label: "Solo"))
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["A", "Pair", "Solo"])
    XCTAssertEqual(try selection(applet), ["Solo", "Solo"])
  }

  /// Catches a selection kept by place when the document changes in a way no edit describes, as a
  /// kept map's pins do when they replace the file's. Nothing says which pin is which, so none is
  /// selected.
  func testAChangeNoEditDescribesSelectsNothing() async throws {
    let applet = try await loaded(try GeoScratch(self), four)
    let other = GeoFixtures.collection([
      GeoFixtures.point("X", 5, 5), GeoFixtures.point("Y", 6, 6), GeoFixtures.point("Z", 7, 7),
    ])

    try select("B", in: applet)
    applet.replaceDocument(with: Data(other.utf8), registeringUndo: false)
    await settle(applet)

    XCTAssertEqual(applet.filePinsShown.map(\.label), ["X", "Y", "Z"])
    XCTAssertEqual(try selection(applet), [nil, nil])
  }
}
