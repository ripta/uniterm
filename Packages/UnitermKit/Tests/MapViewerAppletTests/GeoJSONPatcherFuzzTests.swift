import Foundation
import GeoData
import TableTestSupport
import Theme
import XCTest

@testable import MapViewerApplet

/// A seeded fuzzer for the patcher against the reader as shipped. It builds a document the reader
/// accepts, applies a chain of random edits, and reads every result back through
/// `GeoJSONFileReader`, which runs `MKGeoJSONDecoder`. The patcher may refuse an edit. It may never
/// return bytes the reader refuses, since the map keeps no undo of a read failure.
///
/// `make test-package` runs it at a small count. `make fuzz` runs it under the address sanitizer
/// at a large one, through `UNITERM_FUZZ_ITERATIONS`. `UNITERM_FUZZ_SEED` repeats a run. A failure
/// names the seed and the iteration, and keeps the last input in the test's scratch folder.
///
/// It proves that no edit chain here makes unreadable bytes, drops or adds a pin an edit did not
/// name, or traps. It cannot prove the pins keep their values. The patcher tests prove that.
final class GeoJSONPatcherFuzzTests: XCTestCase {
  private var iterations: Int {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_ITERATIONS"].flatMap(Int.init) ?? 120
  }

  private var seed: UInt64 {
    ProcessInfo.processInfo.environment["UNITERM_FUZZ_SEED"].flatMap(UInt64.init) ?? 0x9A7C4
  }

  private static let limits = GeoJSONLimits(maxBytes: 1 << 20, maxPoints: 10_000)

  /// Catches patcher output the shipped reader refuses, a refusal that is not one of the patcher's
  /// own errors, an add that does not add exactly one pin, and a removal that does not remove one.
  func testEveryResultOfARandomEditChainIsReadableByTheShippedReader() throws {
    let scratch = try GeoScratch(self)
    var random = SplitMix64(seed: seed)
    let corpus = Self.corpus()
    var edits = 0

    for iteration in 0..<iterations {
      var document = Data(corpus[Int(random.next() % UInt64(corpus.count))].utf8)
      let kept = scratch.url.appendingPathComponent("patched-\(iteration % 3).geojson")

      let first = Self.read(document)

      guard case .success(var layer) = first else {
        XCTFail(
          "seed \(seed), iteration \(iteration): a corpus document is unreadable: \(first), "
            + String(decoding: document, as: UTF8.self))
        continue
      }

      Self.assertListing(of: document, matches: layer, "seed \(seed), iteration \(iteration)")

      for step in 0..<(1 + Int(random.next() % 5)) {
        let edit = Self.edit(for: layer, using: &random)
        let context = "seed \(seed), iteration \(iteration), step \(step), edit \(edit.edit)"

        let patched: Data

        do {
          patched = try GeoJSONPatcher.apply(edit.edit, to: document)
        } catch is PinEditError {
          continue
        } catch {
          XCTFail("the patcher threw \(error), \(context)")
          continue
        }

        try patched.write(to: kept)

        guard case .success(let next) = Self.read(patched) else {
          XCTFail("the reader refuses the patched bytes, \(context), input kept at \(kept.path)")
          return
        }

        edits += 1

        Self.assertListing(of: patched, matches: next, context)

        switch edit.kind {
        case .add where next.pins.count < Self.limits.maxPoints:
          XCTAssertEqual(next.pins.count, layer.pins.count + 1, context)

        case .remove:
          XCTAssertEqual(
            next.pins.count + next.invalidCoordinates,
            layer.pins.count + layer.invalidCoordinates - 1,
            context)

        default:
          break
        }

        document = patched
        layer = next
      }
    }

    XCTAssertGreaterThan(edits, iterations, "too few edits reached the reader")
  }

  /// Catches a coordinate that the writer prints as text no reader takes. A non-finite value is
  /// refused for every kind of edit, before any change.
  func testNonFiniteCoordinatesNeverReachTheReader() throws {
    let document = Data(Self.corpus()[0].utf8)
    let values: [Double] = [.nan, .infinity, -.infinity]

    for value in values {
      let wrong = GeoCoordinate(latitude: value, longitude: 0)
      let pin = GeoPin(id: "0:0", coordinate: wrong, label: "x")
      let edits: [PinEdit] = [
        .add(pin), .update(old: pin, new: pin), .patch(.stored("x"), PinPatch(coordinate: wrong)),
        .place(id: "x", PinPatch(coordinate: wrong)),
      ]

      for edit in edits {
        XCTAssertThrowsError(try GeoJSONPatcher.apply(edit, to: document)) {
          XCTAssertEqual($0 as? PinEditError, .invalidCoordinate)
        }
      }
    }
  }

  /// The listing names the pins the shipped reader shows, by the reader's own IDs. A document the
  /// reader truncates or skips a point of has no one-to-one pairing, so it is not compared.
  private static func assertListing(of data: Data, matches layer: GeoFileLayer, _ context: String) {
    guard !layer.truncated, layer.invalidCoordinates == 0 else { return }

    do {
      let listed = try GeoJSONPatcher.listing(of: data)

      XCTAssertEqual(listed.map(\.position), layer.pins.map(\.id), context)
    } catch {
      XCTFail("the listing threw \(error), \(context)")
    }
  }

  // MARK: Reading

  private static func read(_ data: Data) -> Result<GeoFileLayer, GeoJSONFileError> {
    GeoJSONFileReader.layer(from: data, path: "fuzz.geojson", limits: limits)
  }

  // MARK: Edits

  private enum Kind { case add, remove, other }

  private struct Chosen {
    let edit: PinEdit
    let kind: Kind
  }

  private static let labels = [
    "Cafe", "", "  ", "a \"quoted\" name", "back\\slash", "tab\there", "line\nbreak", "\u{0}nul",
    "caf\u{E9}", "\u{1F4CD} pin", "\u{202E}rtl", String(repeating: "n", count: 400), "/slash/",
    "\u{2028}sep", "e\u{301}",
  ]

  private static let ids = ["trucks/1", "trucks/2", "x", "", "a\"b", "\u{E9}", "twin"]

  private static func coordinate(using random: inout SplitMix64) -> GeoCoordinate {
    let latitudes: [Double] = [0, 90, -90, 37.77493, -33.8688, 1e-7, 89.9999999, 12.5]
    let longitudes: [Double] = [0, 180, -180, -122.41942, 151.2093, 1e-9, 179.99999, -0.5]

    return GeoCoordinate(
      latitude: latitudes[Int(random.next() % UInt64(latitudes.count))],
      longitude: longitudes[Int(random.next() % UInt64(longitudes.count))])
  }

  private static func edit(for layer: GeoFileLayer, using random: inout SplitMix64) -> Chosen {
    let label = labels[Int(random.next() % UInt64(labels.count))]
    let accent: ThemeToken? = random.next() % 2 == 0 ? nil : .teal
    let glyph: PinGlyph? = random.next() % 3 == 0 ? PinGlyph("ab") : nil
    let target =
      layer.pins.isEmpty ? nil : layer.pins[Int(random.next() % UInt64(layer.pins.count))]
    let id = ids[Int(random.next() % UInt64(ids.count))]
    let next = coordinate(using: &random)

    guard let target else {
      let pin = GeoPin(id: "", coordinate: next, label: label, accent: accent, glyph: glyph)

      return Chosen(edit: .add(pin), kind: .add)
    }

    let moved = GeoPin(
      id: target.id, coordinate: next, label: label, accent: accent, glyph: glyph)

    switch random.next() % 9 {
    case 0:
      let pin = GeoPin(id: "", coordinate: next, label: label, accent: accent, glyph: glyph)

      return Chosen(edit: .add(pin), kind: .add)

    case 1:
      return Chosen(edit: .remove(target), kind: .remove)

    case 2:
      return Chosen(
        edit: .delete(.position(target.id, target.coordinate)), kind: .remove)

    case 3:
      return Chosen(
        edit: .patch(
          .position(target.id, target.coordinate),
          PinPatch(
            coordinate: random.next() % 2 == 0 ? next : nil,
            label: random.next() % 2 == 0 ? .set(label) : .keep,
            accent: random.next() % 2 == 0 ? .set(accent) : .keep,
            glyph: random.next() % 2 == 0 ? .set(glyph) : .keep,
            storedID: random.next() % 3 == 0 ? id : nil)), kind: .other)

    case 4:
      return Chosen(
        edit: .place(
          id: id,
          PinPatch(
            coordinate: next, label: .set(label), accent: .set(accent), glyph: .set(glyph))),
        kind: .other)

    case 5:
      return Chosen(edit: .patch(.stored(id), PinPatch(label: .set(label))), kind: .other)

    case 7:
      return Chosen(edit: .clearScope(trucks), kind: .other)

    case 8:
      var listed: [ScopedPin] = []

      for name in ["trucks/1", "trucks/2", "trucks/3", "trucks/new"] where random.next() % 2 == 0 {
        listed.append(
          ScopedPin(
            id: name,
            patch: PinPatch(
              coordinate: random.next() % 3 == 0 ? nil : coordinate(using: &random),
              label: random.next() % 2 == 0 ? .set(label) : .keep,
              accent: random.next() % 2 == 0 ? .set(accent) : .keep)))
      }

      return Chosen(edit: .setScope(trucks, listed), kind: .other)

    default:
      return Chosen(edit: .update(old: target, new: moved), kind: .other)
    }
  }

  private static let trucks = PinIDScope(prefix: "trucks")!

  // MARK: Corpus

  private static func corpus() -> [String] {
    let styled = GeoFixtures.point(
      "S", 1, 2,
      extra:
        ##""marker-color":"#d20f39","marker-symbol":"7","uniterm:accent":"teal","uniterm:glyph":"star.fill""##
    )
    let stored = GeoFixtures.point("T", 3, 4, extra: #""uniterm:id":"trucks/1""#)
    let twin = GeoFixtures.point("W", 5, 6, extra: #""uniterm:id":"twin""#)
    let groupedMulti =
      #"{"type":"Feature","properties":{"name":"M","uniterm:id":"trucks/2"},"geometry":{"type":"MultiPoint","coordinates":[[10,20],[11,21],[12,22]]}}"#
    let collection =
      #"{"type":"Feature","properties":{"name":"G"},"geometry":{"type":"GeometryCollection","geometries":[{"type":"Point","coordinates":[1,2]}]}}"#
    let nullProperties =
      #"{"type":"Feature","properties":null,"geometry":{"type":"Point","coordinates":[7,8,9]}}"#

    return [
      GeoFixtures.collection([]),
      GeoFixtures.collection([
        GeoFixtures.point("Cafe", -122.4, 37.8), GeoFixtures.multiPoint, GeoFixtures.line,
        GeoFixtures.polygon, styled,
      ]),
      GeoFixtures.collection([stored, twin, groupedMulti, collection]),
      GeoFixtures.collection([nullProperties, GeoFixtures.point(nil, 1, 1)]),
      "{\n  \"type\": \"FeatureCollection\",\n  \"features\": [\n    \(stored),\n    \(twin)\n  ]\n}\n",
      #"{"type":"Point","coordinates":[10,20]}"#,
      #"{"type":"Feature","id":"x","properties":{"name":"a"},"geometry":{"type":"Point","coordinates":[1,2,3]}}"#,
      #"{"type":"MultiPoint","coordinates":[[0,0],[1,1]]}"#,
      GeoFixtures.collection(
        (0..<40).map { GeoFixtures.point("P\($0)", Double($0 % 180), Double($0 % 90)) }),
    ]
  }
}
