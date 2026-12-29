import AppletKit
import AppletTestSupport
import BrowserTestSupport
import Darwin
import DirectoryTestSupport
import Foundation
import GeoData
import SourceAccess
import SourceTestSupport
import XCTest

@testable import MapViewerApplet

/// Measures what a map document costs at sizes up to the byte bound. It prints the decoder's time
/// and peak memory, and the main-thread gap of one edit of each kind through the applet. The
/// numbers set the bound in `GeoJSONLimits`.
///
/// The tests skip unless `UNITERM_MAP_COST` is set, since they take minutes and up to 2 GiB. They
/// assert almost nothing, because the numbers depend on the machine and the build. A debug build
/// is about 40 times slower than an optimized build, so the bound rests on an optimized run:
/// `make map-cost`. `UNITERM_MAP_COST_MIB` sets the sizes, as a comma-separated list of mebibytes.
@MainActor
final class MapEditCostTests: XCTestCase {
  private func requireMeasuring() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["UNITERM_MAP_COST"] != nil,
      "set UNITERM_MAP_COST to measure")
  }

  private static func sizes(default fallback: [Int]) -> [Int] {
    ProcessInfo.processInfo.environment["UNITERM_MAP_COST_MIB"]
      .map { $0.split(separator: ",").compactMap { Int($0) } } ?? fallback
  }

  /// A FeatureCollection of realistic point features, a little over `bytes` long. Every feature
  /// carries a stored ID, which is the worst case for an edit that addresses a pin by it.
  static func document(bytes: Int) -> Data {
    var text = #"{"type":"FeatureCollection","features":["#
    text.reserveCapacity(bytes + 1024)

    var index = 0

    while text.utf8.count < bytes {
      let longitude = -180 + Double(index % 36_000) / 100
      let latitude = -85 + Double(index % 17_000) / 100

      if index > 0 { text += "," }

      text +=
        #"{"type":"Feature","properties":{"name":"Place \#(index)","uniterm:id":"p/\#(index)","#
        + #""uniterm:accent":"teal"},"geometry":{"type":"Point","#
        + #""coordinates":[\#(longitude),\#(latitude)]}}"#
      index += 1
    }

    return Data((text + "]}").utf8)
  }

  /// Prints the decoder's wall time and peak footprint per size, as the shipped reader runs it.
  func testTheDecoderCostByDocumentSize() throws {
    try requireMeasuring()

    for mebibytes in Self.sizes(default: [1, 4, 8, 16, 32, 64]) {
      let data = Self.document(bytes: mebibytes << 20)
      let pid = getpid()

      Footprint.resetPeak(of: pid)

      let before = Footprint.read(of: pid)?.current ?? 0
      let clock = ContinuousClock()
      var layer: GeoFileLayer?

      let elapsed = clock.measure {
        if case .success(let value) = GeoJSONFileReader.layer(
          from: data, path: "cost.geojson",
          limits: GeoJSONLimits(maxBytes: Int.max, maxPoints: 10_000))
        {
          layer = value
        }
      }

      let peak = Footprint.read(of: pid)?.intervalPeak ?? 0
      let grew = Int64(peak) - Int64(before)

      print(
        "decoder \(mebibytes) MiB (\(data.count) bytes): \(elapsed), "
          + "peak footprint +\(grew >> 20) MiB over \(before >> 20) MiB")

      XCTAssertGreaterThan(layer?.pins.count ?? 0, 0)
    }
  }

  /// Prints the main-thread gap of one edit of each kind through the applet, on a document of each
  /// size. The gap is the longest of the edit's own run, which holds the patch and the undo step,
  /// and every pause while the read and the redraw that follow it settle. The pins are addressed
  /// by position for an add, an update, and a remove, and by stored ID for a patch, a delete, and
  /// a place, which scan every feature.
  func testOneEditOfEachKindThroughTheApplet() async throws {
    try requireMeasuring()

    let scratch = try GeoScratch(self)

    for mebibytes in Self.sizes(default: [16, 32]) {
      let file = scratch.url.appendingPathComponent("big-\(mebibytes).geojson")

      try Self.document(bytes: mebibytes << 20).write(to: file)

      let applet = MapViewerApplet(
        startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
      applet.limits.maxBytes = 128 << 20
      applet.replaceSource(with: file, startDirectory: scratch.url.path)
      await applet.opening?.value

      let pins = applet.filePinsShown
      let first = try XCTUnwrap(pins.first)
      let second = try XCTUnwrap(pins.dropFirst().first)
      let clock = ContinuousClock()

      func time(_ kind: String, _ edit: PinEdit) async throws {
        let before = applet.document
        let started = clock.now

        applet.apply(edit, named: kind)

        var longest = clock.now - started
        var last = clock.now

        XCTAssertNotEqual(applet.document, before, "\(kind) was refused")

        while applet.editing != nil {
          try await Task.sleep(for: .milliseconds(2))

          let now = clock.now

          longest = max(longest, now - last)
          last = now
        }

        print(
          "\(kind) at \(mebibytes) MiB: "
            + "longest main-thread gap \(longest)")
      }

      let moved = GeoPin(
        id: first.id, coordinate: GeoCoordinate(latitude: 1, longitude: 1), label: first.label,
        accent: first.accent, glyph: first.glyph)

      try await time(
        "add by position",
        .add(GeoPin(id: "", coordinate: GeoCoordinate(latitude: 5, longitude: 6), label: "x")))
      try await time("update by position", .update(old: first, new: moved))
      try await time("remove by position", .remove(second))
      try await time("patch by stored ID", .patch(.stored("p/5000"), PinPatch(label: .set("N"))))
      try await time("delete by stored ID", .delete(.stored("p/6000")))
      try await time(
        "place on a stored ID",
        .place(id: "p/7000", PinPatch(coordinate: GeoCoordinate(latitude: 2, longitude: 3))))
      try await time(
        "place a new stored ID",
        .place(id: "fleet/new", PinPatch(coordinate: GeoCoordinate(latitude: 4, longitude: 4))))
      try await time(
        "add by position, second add",
        .add(GeoPin(id: "", coordinate: GeoCoordinate(latitude: 7, longitude: 8), label: "y")))
    }
  }

  /// Prints the longest main-thread gap of 32 edits in one main-thread turn, through the applet,
  /// with the redraw that follows. The turn is the most a dispatcher delivers at once.
  func testThirtyTwoEditsInOneTurnThroughTheApplet() async throws {
    try requireMeasuring()

    let scratch = try GeoScratch(self)

    for mebibytes in Self.sizes(default: [16]) {
      let file = scratch.url.appendingPathComponent("burst-\(mebibytes).geojson")

      try Self.document(bytes: mebibytes << 20).write(to: file)

      let applet = MapViewerApplet(
        startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
      applet.limits.maxBytes = 128 << 20
      applet.replaceSource(with: file, startDirectory: scratch.url.path)
      await applet.opening?.value

      let clock = ContinuousClock()
      let before = applet.document
      let started = clock.now

      for index in 0..<32 {
        applet.addPin(at: GeoCoordinate(latitude: Double(index), longitude: 2))
      }

      var longest = clock.now - started
      var last = clock.now

      XCTAssertNotEqual(applet.document, before)

      while applet.editing != nil {
        try await Task.sleep(for: .milliseconds(2))

        let now = clock.now

        longest = max(longest, now - last)
        last = now
      }

      print("32 edits in one turn at \(mebibytes) MiB: longest main-thread gap \(longest)")
    }
  }

  /// Prints the longest main-thread gap of 32 `add-pin` commands sent through the dispatcher a
  /// window uses, on the real main-thread scheduler. The dispatcher delivers one map edit per turn,
  /// so the longest gap should stay near one edit and not 32. It asserts the longest gap stays
  /// under the whole burst's cost, which a bound of one per turn guarantees on any machine that
  /// measures.
  func testThirtyTwoCommandsThroughTheDispatcherLeaveTheMainThreadBetweenEdits() async throws {
    try requireMeasuring()

    let scratch = try GeoScratch(self)
    let access = try programReadAccess([scratch.url.path])

    for mebibytes in Self.sizes(default: [16]) {
      let file = scratch.url.appendingPathComponent("commands-\(mebibytes).geojson")

      try Self.document(bytes: mebibytes << 20).write(to: file)

      let applet = MapViewerApplet(
        startDirectory: nil, directories: DirectoryResolver.testing(), sources: .testing())
      applet.limits.maxBytes = 128 << 20
      applet.replaceSource(with: file, startDirectory: scratch.url.path)
      await applet.opening?.value

      let dispatcher = ControlDispatcher()
      let clock = ContinuousClock()
      var answered = 0
      let started = clock.now

      for index in 0..<32 {
        dispatcher.submit(
          AppletCommandSubmission(
            appletType: MapViewerDescription.typeID, schemaVersion: AppletSchemaVersion(0, 0),
            name: "add-pin",
            arguments: .object([
              "id": .string("fleet/\(index)"),
              "coordinate": .object(["latitude": .number(Double(index)), "longitude": .number(2)]),
            ])),
          to: applet, authority: { nil }, reads: CommandReads(access: { access }),
          tab: applet.publishedTabs.selected, reply: { _ in answered += 1 })
      }

      var longest = clock.now - started
      var last = clock.now

      while answered < 32 || applet.editing != nil {
        try await Task.sleep(for: .milliseconds(1))

        let now = clock.now

        longest = max(longest, now - last)
        last = now
      }

      let total = clock.now - started

      print(
        "32 add-pin commands at \(mebibytes) MiB: longest main-thread gap \(longest), "
          + "whole burst \(total)")
      XCTAssertLessThan(longest, total)
    }
  }
}
