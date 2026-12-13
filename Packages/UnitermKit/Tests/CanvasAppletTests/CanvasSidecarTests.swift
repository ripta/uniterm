import AppKit
import AppletKit
import AppletTestSupport
import CanvasModel
import XCTest

@testable import CanvasApplet

/// The scene file beside the layout: its format, the restore that reads it, and the canvas that
/// writes it.
@MainActor
final class CanvasSidecarTests: XCTestCase {
  private var directory: URL!

  override func setUp() async throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-canvas-sidecar-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private var folder: URL { directory.appendingPathComponent("canvas", isDirectory: true) }

  private func file(_ id: UUID, version: Int = 2) -> URL {
    folder.appendingPathComponent("\(id.uuidString).v\(version).json")
  }

  /// A store whose writes are on, as in the instance that holds the layout lock.
  private func writingStore(
    observe: (@Sendable (_ isWrite: Bool) -> Void)? = nil
  ) -> CanvasSidecars {
    let sidecars = CanvasSidecars(directory: directory, observe: observe)
    sidecars.launchWillRestore(directory: directory)
    return sidecars
  }

  private func harness(_ sidecars: CanvasSidecars, host: RecordingHost? = nil) -> CanvasHarness {
    let canvas = CanvasHarness { CanvasApplet(waitScheduler: $0, sidecars: sidecars) }
    canvas.applet.host = host
    addTeardownBlock { @MainActor in canvas.close() }
    return canvas
  }

  /// Builds a canvas through the restore pair, as a launch or an undo would.
  private func restored(
    _ description: AppletDescription, _ sidecars: CanvasSidecars, host: RecordingHost? = nil
  ) throws -> CanvasHarness {
    let applet = try XCTUnwrap(
      AppletRestorers([CanvasApplet.restoration(sidecars: sidecars)]).prepare(description).build()
        as? CanvasApplet)
    let canvas = CanvasHarness { _ in applet }

    applet.host = host
    applet.start(origin: .restore)
    addTeardownBlock { @MainActor in canvas.close() }
    return canvas
  }

  private func flush(_ canvas: CanvasHarness, _ sidecars: CanvasSidecars) {
    canvas.applet.willQuit()
    sidecars.finishWrites()
  }

  private func label(_ text: String, fit: Bool = false) -> JSONValue {
    .object([
      "text": .string(text), "font": .object(["size": .number(13), "weight": .string("bold")]),
      "align": .string("start"), "padding": .number(6), "fit": .bool(fit),
    ])
  }

  /// Draws a scene with every kind of shape, an empty layer, a literal background, and a declared
  /// extent, through the commands a program sends.
  private func drawEverything(_ canvas: CanvasHarness) {
    canvas.ok("set-extent", ["width": .number(1200), "height": .number(700)])
    canvas.ok("set-background", ["color": .string("#fafafa")])
    canvas.ok(
      "add",
      [
        "layer": .string("nodes"),
        "shapes": .array([
          .object([
            "type": .string("rect"), "id": .string("box"), "origin": Draw.point(10, 20),
            "label": label("Fitted\nlabel", fit: true),
            "style": .object([
              "stroke": .string("#112233"), "stroke-width": .number(2),
              "dash": .array([.number(4), .number(2)]), "fill": .string("surface0"),
              "opacity": .number(0.75), "clickable": .bool(true),
            ]),
          ]),
          .object([
            "type": .string("rect"), "id": .string("plain"), "origin": Draw.point(300, 20),
            "size": .object(["width": .number(40), "height": .number(30)]),
            "corner-radius": .number(5), "label": label("inside"),
          ]),
          Draw.circle("dot", x: 400, y: 300, radius: 12),
          .object([
            "type": .string("ellipse"), "id": .string("oval"), "center": Draw.point(500, 300),
            "radius-x": .number(30), "radius-y": .number(10),
          ]),
          .object([
            "type": .string("text"), "id": .string("words"), "anchor": Draw.point(20, 600),
            "text": .string("a \"quoted\" </text> line\nand a second"),
            "font": .object(["size": .number(18), "family": .string("serif")]),
            "align": .string("end"),
          ]),
        ]),
      ])
    canvas.ok(
      "add",
      [
        "layer": .string("edges"),
        "shapes": .array([
          .object([
            "type": .string("connector"), "id": .string("edge"), "from": .string("box"),
            "to": .string("dot"), "waypoints": .array([Draw.point(200, 200)]),
            "start-marker": .string("dot"), "end-marker": .string("arrow"),
            "label": .object([
              "text": .string("goes"), "fraction": .number(0.25), "offset": .number(-4),
              "background": .string("#ffffff"),
            ]),
          ]),
          .object([
            "type": .string("line"), "id": .string("rule"), "from": Draw.point(0, 650),
            "to": Draw.point(1200, 650),
          ]),
          .object([
            "type": .string("path"), "id": .string("curve"),
            "segments": .array([
              .object(["type": .string("move"), "to": Draw.point(0, 0)]),
              .object(["type": .string("line"), "to": Draw.point(10, 0)]),
              .object([
                "type": .string("quad"), "control": Draw.point(20, 10), "to": Draw.point(30, 0),
              ]),
              .object([
                "type": .string("cubic"), "control-1": Draw.point(40, 10),
                "control-2": Draw.point(50, -10), "to": Draw.point(60, 0),
              ]),
              .object(["type": .string("close")]),
            ]),
          ]),
        ]),
      ])
    canvas.ok(
      "set-layer-order", ["layers": .array([.string("empty"), .string("edges"), .string("nodes")])])
    canvas.ok("commit")
  }

  // MARK: The format

  /// Catches a file that loses a shape, a field, a layer, an empty layer, the order, the extent, or
  /// the background on its way to the disk and back. Every kind of shape and label round trips to
  /// an equal scene.
  func testTheSceneFileRoundTripsEveryKindOfShape() throws {
    let canvas = harness(.disabled)

    drawEverything(canvas)

    let scene = canvas.applet.board.scene
    let read = try CanvasSceneFile.decode(CanvasSceneFile.encode(scene), measure: CanvasFonts())

    XCTAssertEqual(read, scene)
    XCTAssertEqual(read.layerOrder, ["empty", "edges", "nodes"])
    XCTAssertTrue(read.shapes(inLayer: "empty").isEmpty)
  }

  /// Catches a change to the file's form that does not move its version, in the writer or in the
  /// reader. An older build reads this form, so a change to it must write a new file name. The
  /// scene holds every shape kind, both label forms, a fitted shape with its size, markers,
  /// waypoints, and every path segment kind. The writer must give the hand-written bytes, and the
  /// reader must read those bytes back as the scene, with its fitted shape refit.
  func testTheFileFormIsPinned() throws {
    var scene = CanvasScene()
    let fill = CanvasColor.literal(red: 0xFF, green: 0, blue: 0, alpha: 0xFF)

    scene.setBackground(.literal(red: 0xFF, green: 0xFF, blue: 0xFF, alpha: 0xFF))

    let shapes = [
      CanvasShape(
        id: "r",
        geometry: .rect(
          origin: CanvasPoint(x: 1, y: 2), size: CanvasSize(width: 30, height: 20), cornerRadius: 3
        ),
        style: CanvasStyle(
          stroke: .token("blue"), strokeWidth: 2, dash: [4, 2], fill: fill, opacity: 0.5,
          clickable: true),
        label: CanvasLabel(text: "L", fit: true)),
      CanvasShape(id: "c", geometry: .circle(center: CanvasPoint(x: 5, y: 6), radius: 7)),
      CanvasShape(
        id: "e", geometry: .ellipse(center: CanvasPoint(x: 8, y: 9), radiusX: 10, radiusY: 11)),
      CanvasShape(
        id: "t",
        geometry: .text(
          anchor: CanvasPoint(x: 1, y: 1), string: "hi",
          font: CanvasFont(size: 12, weight: .bold, family: .monospaced), align: .end)),
      CanvasShape(
        id: "p",
        geometry: .path([
          .move(to: CanvasPoint(x: 0, y: 0)), .line(to: CanvasPoint(x: 1, y: 0)),
          .quad(control: CanvasPoint(x: 2, y: 1), to: CanvasPoint(x: 3, y: 0)),
          .cubic(
            control1: CanvasPoint(x: 4, y: 1), control2: CanvasPoint(x: 5, y: -1),
            to: CanvasPoint(x: 6, y: 0)),
          .close,
        ])),
      CanvasShape(
        id: "l", geometry: .line(from: CanvasPoint(x: 0, y: 0), to: CanvasPoint(x: 10, y: 10)),
        label: CanvasLabel(text: "x", fraction: 0.25, offset: -2, background: .token("surface0"))),
      CanvasShape(
        id: "k",
        geometry: .connector(
          from: "r", to: "c", waypoints: [CanvasPoint(x: 2, y: 3)], startMarker: .dot,
          endMarker: .arrow)),
    ]

    for shape in shapes { try scene.add(shape, toLayer: "n") }

    let font = #"{"family":"system","size":14,"weight":"regular"}"#
    let none = #""style":{"clickable":false}"#
    let golden =
      ##"{"background":"#ffffff","extent":{"height":600,"width":800},"layers":[{"name":"n","##
      + #""shapes":["#
      + #"{"corner-radius":3,"id":"r","label":{"align":"middle","fit":true,"font":\#(font),"#
      + #""padding":4,"text":"L"},"origin":{"x":1,"y":2},"size":{"height":20,"width":30},"#
      + ##""style":{"clickable":true,"dash":[4,2],"fill":"#ff0000","opacity":0.5,"##
      + #""stroke":"blue","stroke-width":2},"type":"rect"},"#
      + #"{"center":{"x":5,"y":6},"id":"c","radius":7,\#(none),"type":"circle"},"#
      + #"{"center":{"x":8,"y":9},"id":"e","radius-x":10,"radius-y":11,\#(none),"#
      + #""type":"ellipse"},"#
      + #"{"align":"end","anchor":{"x":1,"y":1},"#
      + #""font":{"family":"monospaced","size":12,"weight":"bold"},"id":"t",\#(none),"#
      + #""text":"hi","type":"text"},"#
      + #"{"id":"p","segments":[{"to":{"x":0,"y":0},"type":"move"},"#
      + #"{"to":{"x":1,"y":0},"type":"line"},"#
      + #"{"control":{"x":2,"y":1},"to":{"x":3,"y":0},"type":"quad"},"#
      + #"{"control-1":{"x":4,"y":1},"control-2":{"x":5,"y":-1},"to":{"x":6,"y":0},"#
      + #""type":"cubic"},{"type":"close"}],\#(none),"type":"path"},"#
      + #"{"from":{"x":0,"y":0},"id":"l","label":{"background":"surface0","font":\#(font),"#
      + #""fraction":0.25,"offset":-2,"padding":4,"text":"x"},\#(none),"#
      + #""to":{"x":10,"y":10},"type":"line"},"#
      + #"{"end-marker":"arrow","from":"r","id":"k","start-marker":"dot",\#(none),"to":"c","#
      + #""type":"connector","waypoints":[{"x":2,"y":3}]}"#
      + #"]}],"version":2}"#

    XCTAssertEqual(String(decoding: try CanvasSceneFile.encode(scene), as: UTF8.self), golden)

    let measure = CanvasFixedMeasure()

    XCTAssertEqual(
      try CanvasSceneFile.decode(Data(golden.utf8), measure: measure),
      CanvasSceneFile.refittingFittedShapes(scene, measure: measure))
  }

  /// Catches a hand-edited or damaged file that loads as half a scene, or with a value no program
  /// could have sent. Each one is unreadable as a whole.
  func testADamagedOrHandEditedFileIsUnreadableWhole() throws {
    var scene = CanvasScene()

    try scene.add(
      CanvasShape(
        id: "a",
        geometry: .rect(
          origin: CanvasPoint(x: 1, y: 2), size: CanvasSize(width: 30, height: 20), cornerRadius: 0
        )), toLayer: "n")

    let good = String(decoding: try CanvasSceneFile.encode(scene), as: UTF8.self)
    let rect =
      #"{"corner-radius":0,"id":"a","origin":{"x":1,"y":2},"size":{"height":20,"width":30},"#
      + #""style":{"clickable":false},"type":"rect"}"#

    func file(_ shapes: String, extra: String = "", version: String = "2") -> String {
      #"{"extent":{"height":600,"width":800},"layers":[{"name":"n","shapes":["#
        + shapes + #"]}],"version":"# + version + extra + "}"
    }

    let damaged: [(String, String)] = [
      ("not JSON", "{\"extent\":"),
      ("truncated", String(good.dropLast(10))),
      ("an unknown member", file(rect, extra: #","comment":"hi""#)),
      ("a newer version", file(rect, version: "3")),
      ("an older version", file(rect, version: "1")),
      (
        "an unknown token",
        file(
          rect.replacingOccurrences(
            of: "\"clickable\":false", with: "\"fill\":\"chartreuse\",\"clickable\":false"))
      ),
      (
        "a field of another type",
        file(
          rect.replacingOccurrences(
            of: "\"corner-radius\":0,", with: "\"radius\":3,\"corner-radius\":0,"))
      ),
      (
        "a coordinate past the bound",
        file(rect.replacingOccurrences(of: "\"x\":1", with: "\"x\":1e12"))
      ),
      (
        "a connector to a missing shape",
        file(
          #"{"type":"connector","id":"e","from":"a","to":"gone","style":{"clickable":false}}"#
            + "," + rect)
      ),
      ("a repeated id", file(rect + "," + rect)),
      (
        "a path with no move",
        file(
          #"{"type":"path","id":"p","segments":[{"type":"line","to":{"x":1,"y":1}}],"#
            + #""style":{"clickable":false}}"#)
      ),
      (
        "a literal color with no literal background",
        file(
          rect.replacingOccurrences(
            of: "\"clickable\":false", with: "\"fill\":\"#ff0000\",\"clickable\":false"))
      ),
    ]

    for (what, text) in damaged {
      XCTAssertThrowsError(
        try CanvasSceneFile.decode(Data(text.utf8), measure: CanvasFixedMeasure()), what)
    }

    XCTAssertThrowsError(
      try CanvasSceneFile.decode(
        Data(count: CanvasSceneFile.maxBytes + 1), measure: CanvasFixedMeasure()),
      "an oversized file was read")
    XCTAssertNoThrow(
      try CanvasSceneFile.decode(Data(good.utf8), measure: CanvasFixedMeasure()), "the good file")
  }

  /// Catches a build that writes a scene it may commit into a file it then refuses as too large,
  /// which would lock a pane on a file it wrote itself. A scene at the shape bound and one at the
  /// byte bound, with every label character escaped, each write under the file bound and read back.
  func testTheLargestScenesWriteUnderTheFileBound() throws {
    /// Adds shapes until the next one would pass the shape bound or the byte bound.
    func filled(_ make: (Int) -> CanvasShape) throws -> CanvasScene {
      var scene = CanvasScene()
      scene.setBackground(.literal(red: 1, green: 2, blue: 3, alpha: 4))

      for index in 0..<CanvasLimits.maxShapes {
        let shape = make(index)

        guard
          scene.encodedBytes + CanvasScene.encodedSize(of: shape) + 16
            <= CanvasLimits.maxSceneBytes
        else { break }

        try scene.add(shape, toLayer: "layer-\(index % 8)")
      }

      return scene
    }

    let many = try filled { index in
      CanvasShape(
        id: "shape-\(index)",
        geometry: .rect(
          origin: CanvasPoint(x: -9_999_999.5, y: -9_999_999.5),
          size: CanvasSize(width: 9_999_999.5, height: 9_999_999.5), cornerRadius: 0.5),
        style: CanvasStyle(strokeWidth: 999.5, dash: [1.5, 2.5], opacity: 0.5, clickable: true))
    }

    let escaped = String(repeating: "\"\\\u{1}", count: CanvasSchema.maxTextBytes / 3)
    let large = try filled { index in
      CanvasShape(
        id: "big-\(index)",
        geometry: .rect(
          origin: CanvasPoint(x: 0, y: 0), size: CanvasSize(width: 10, height: 10),
          cornerRadius: 0),
        label: CanvasLabel(text: escaped))
    }

    XCTAssertGreaterThan(large.encodedBytes, CanvasLimits.maxSceneBytes - 20_000)

    for scene in [many, large] {
      XCTAssertNoThrow(try scene.checkCommittable())

      let data = try CanvasSceneFile.encode(scene)

      XCTAssertLessThan(data.count, CanvasSceneFile.maxBytes)
      XCTAssertEqual(try CanvasSceneFile.decode(data, measure: CanvasFixedMeasure()), scene)
    }
  }

  /// Catches a fitted shape that keeps the size another build's fonts gave it. A file whose fitted
  /// rectangle holds a stale size reads back fitted with this build's measure.
  func testAFittedShapeIsRefitWhenItsFileIsRead() throws {
    let label = CanvasLabel(text: "Refit me", fit: true)
    var scene = CanvasScene()

    try scene.add(
      CanvasShape(
        id: "box",
        geometry: .rect(
          origin: CanvasPoint(x: 5, y: 6), size: CanvasSize(width: 1, height: 1), cornerRadius: 0),
        label: label), toLayer: "n")

    let measure = CanvasFixedMeasure()
    let read = try CanvasSceneFile.decode(CanvasSceneFile.encode(scene), measure: measure)
    let expected = CanvasGeometry.rect(
      origin: CanvasPoint(x: 5, y: 6), size: CanvasSize(width: 1, height: 1), cornerRadius: 0
    ).fitted(to: label, measure: measure)

    XCTAssertEqual(read.shape("box")?.geometry, expected)
    XCTAssertNotEqual(expected, scene.shape("box")?.geometry)
  }

  // MARK: Restoring

  /// Catches a relaunch that loses the scene, that shows it live, or that lets a click reach a
  /// program that is not running. The scene comes back from its file as from an earlier run, with
  /// its segment, and no click goes anywhere. Restoring runs nothing, so nobody owns the scene.
  func testARelaunchRestoresTheSceneAsFromAnEarlierRun() throws {
    let sidecars = writingStore()
    let canvas = harness(sidecars)

    drawEverything(canvas)
    flush(canvas, sidecars)

    let saved = canvas.applet.savedDescription()
    let id = try XCTUnwrap(canvas.applet.sidecarID)

    XCTAssertEqual(saved.payload, .object(["sidecar": .string(id.uuidString)]))
    XCTAssertTrue(FileManager.default.fileExists(atPath: file(id).path))
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int,
      0o700, "the folder is not private to the user")
    XCTAssertEqual(
      try FileManager.default.attributesOfItem(atPath: file(id).path)[.posixPermissions] as? Int,
      0o600, "the file is not private to the user")

    let next = try restored(saved, CanvasSidecars(directory: directory))

    XCTAssertEqual(next.applet.board.scene, canvas.applet.board.scene)
    XCTAssertTrue(next.applet.board.showsEarlierRun)
    XCTAssertNil(next.applet.board.clickRecipient)
    XCTAssertTrue(next.applet.segments.contains { $0.text == "Earlier run" })
    XCTAssertNil(next.applet.clickTarget(atViewPoint: CGPoint(x: 50, y: 50)))
    XCTAssertEqual(next.applet.sidecarID, id)
  }

  /// Catches a new run that inherits the restored scene, or meets its ids. The next run's first
  /// commit replaces the whole scene, extent and layers included.
  func testTheNextRunsFirstCommitReplacesARestoredScene() throws {
    let sidecars = writingStore()
    let canvas = harness(sidecars)

    drawEverything(canvas)
    flush(canvas, sidecars)

    let next = try restored(canvas.applet.savedDescription(), sidecars)

    next.ok("add", Draw.add("fresh", Draw.rect("box")), as: "driver 9")
    next.ok("commit", as: "driver 9")

    XCTAssertEqual(next.applet.board.scene.layerOrder, ["fresh"])
    XCTAssertEqual(next.applet.board.scene.shapeCount, 1)
    XCTAssertEqual(next.applet.board.scene.extent, CanvasLimits.defaultExtent)
    XCTAssertFalse(next.applet.board.showsEarlierRun)
  }

  /// Catches an undo that reads the file, which a second instance never wrote and a tidy may have
  /// removed. A closed canvas's description carries the scene in memory, and the reopen shows it
  /// with the canvas folder gone, in a store that writes and in one that does not.
  func testUndoRestoresTheSceneFromMemoryWithNoFile() throws {
    let sidecars = writingStore()
    let canvas = harness(sidecars)

    drawEverything(canvas)
    flush(canvas, sidecars)

    let closing = canvas.applet.describe()

    XCTAssertNotNil(closing.undoState)
    try FileManager.default.removeItem(at: folder)

    for store in [CanvasSidecars.disabled, CanvasSidecars(directory: directory)] {
      let reopened = try restored(closing, store)

      XCTAssertEqual(reopened.applet.board.scene, canvas.applet.board.scene)
      XCTAssertTrue(reopened.applet.board.showsEarlierRun)
    }

    XCTAssertFalse(
      FileManager.default.fileExists(atPath: folder.path), "a store that writes nothing wrote")
  }

  /// Catches a reopened canvas whose file a tidy removed while it was closed, and that never writes
  /// it again. A relaunch would then find the file missing. In the instance that writes, the reopen
  /// writes its scene back under its name.
  func testAnUndoInTheWritingInstanceWritesTheSceneBack() throws {
    let sidecars = writingStore()
    let canvas = harness(sidecars)

    drawEverything(canvas)
    flush(canvas, sidecars)

    let closing = canvas.applet.describe()
    let id = try XCTUnwrap(canvas.applet.sidecarID)

    canvas.close()
    try FileManager.default.removeItem(at: folder)

    let reopened = try restored(closing, sidecars)
    flush(reopened, sidecars)

    XCTAssertEqual(
      sidecars.read(id, measure: CanvasFonts()), .scene(canvas.applet.board.scene))
  }

  /// Catches a layout save that encodes the scene. The saved description names the file and holds
  /// nothing else, and only `describe` carries the scene, for undo.
  func testTheSavedDescriptionNeverCarriesTheScene() throws {
    let sidecars = writingStore()
    let canvas = harness(sidecars)

    drawEverything(canvas)

    let saved = canvas.applet.savedDescription()
    let id = try XCTUnwrap(canvas.applet.sidecarID)

    XCTAssertNil(saved.undoState)
    XCTAssertEqual(saved.version, 2)
    XCTAssertEqual(saved.payload, .object(["sidecar": .string(id.uuidString)]))
    XCTAssertEqual(
      canvas.applet.describe().undoState?.value(as: CanvasUndoState.self)?.scene,
      canvas.applet.board.scene)
  }

  /// Catches a canvas that names its file late, so a crash before the next layout save would leave
  /// a file the next launch's tidy removes. The first commit makes the name and tells the host at
  /// once, before any write.
  func testTheFirstCommitNamesTheFileAndTellsTheHostAtOnce() throws {
    let host = RecordingHost()
    let canvas = harness(writingStore(), host: host)

    XCTAssertEqual(canvas.applet.savedDescription().payload, .object([:]))

    canvas.ok("add", Draw.add("n", Draw.rect("a")))

    let before = host.changes

    canvas.ok("commit")

    XCTAssertNotNil(canvas.applet.sidecarID)
    XCTAssertGreaterThan(host.changes, before)
  }

  /// Catches a missing file that restores silently, a canvas with no file that warns for nothing,
  /// and a version 1 description that no longer restores.
  func testAMissingFileRestoresEmptyWithANoticeAndNoNameRestoresQuietly() throws {
    let missingHost = RecordingHost()
    let missing = try restored(
      CanvasDescription.description(sidecar: UUID()), CanvasSidecars(directory: directory),
      host: missingHost)

    XCTAssertTrue(missing.applet.board.scene.isFresh)
    XCTAssertNil(missing.applet.board.lockReason)
    XCTAssertEqual(missingHost.sent.count, 1)
    XCTAssertEqual(missingHost.sent.first?.level, .warning)
    XCTAssertTrue(missingHost.sent.first?.text.contains("not found") == true)

    for description in [
      CanvasDescription.description(sidecar: nil),
      AppletDescription(type: "canvas", version: 1, payload: .object([:])),
    ] {
      let host = RecordingHost()
      let quiet = try restored(description, CanvasSidecars(directory: directory), host: host)

      XCTAssertTrue(quiet.applet.board.scene.isFresh)
      XCTAssertNil(quiet.applet.sidecarID)
      XCTAssertEqual(host.sent.count, 0)
    }

    XCTAssertThrowsError(
      try AppletRestorers([CanvasApplet.restoration()]).prepare(
        AppletDescription(
          type: "canvas", version: 2, payload: .object(["sidecar": .string("not-a-uuid")]))
      ).build())
  }

  // MARK: Files this build cannot read

  /// Catches a pane that overwrites a file it could not read: a damaged one, one of another version
  /// under this version's name, one past the size bound, or a newer build's file under a newer name.
  /// The pane refuses commits with an error that names the reason, says so, turns Clear Canvas off,
  /// and shows a segment. A commit attempt, a clear, a flush, and a reopen after a close leave the
  /// bytes as they were.
  func testAnUnreadableFileIsNeverOverwrittenAndItsPaneTakesNoDrawing() throws {
    let sidecars = writingStore()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let truncated = UUID()
    let wrongVersion = UUID()
    let oversized = UUID()
    let newer = UUID()

    try Data(#"{"extent":{"height":600,"#.utf8).write(to: file(truncated))
    try Data(#"{"extent":{"height":600,"width":800},"layers":[],"version":3}"#.utf8)
      .write(to: file(wrongVersion))
    try Data(count: CanvasSceneFile.maxBytes + 1).write(to: file(oversized))
    try Data(#"{"version":3}"#.utf8).write(to: file(newer, version: 3))

    for id in [truncated, wrongVersion, oversized, newer] {
      let target = id == newer ? file(newer, version: 3) : file(id)
      let bytes = try Data(contentsOf: target)
      let host = RecordingHost()
      let pane = try restored(CanvasDescription.description(sidecar: id), sidecars, host: host)

      XCTAssertNotNil(pane.applet.board.lockReason, "\(id)")
      XCTAssertEqual(host.sent.map(\.level), [.warning])
      XCTAssertTrue(pane.applet.segments.contains { $0.text == "Scene not loaded" })
      XCTAssertFalse(pane.applet.canClear)

      pane.ok("status")
      let refused = pane.failure("add", Draw.add("n", Draw.rect("a")))
      XCTAssertEqual(refused.code, .refused)
      XCTAssertTrue(refused.message.contains("could not be read"), refused.message)
      XCTAssertEqual(pane.failure("commit").code, .refused)

      pane.applet.clearCanvas()
      flush(pane, sidecars)

      let closing = pane.applet.describe()
      XCTAssertNil(closing.undoState, "a locked pane carried a scene to undo")

      pane.close()

      let reopened = try restored(closing, sidecars)
      XCTAssertNotNil(reopened.applet.board.lockReason, "the reopen unlocked the pane")
      XCTAssertEqual(reopened.failure("commit").code, .refused)
      flush(reopened, sidecars)

      XCTAssertEqual(try Data(contentsOf: target), bytes)

      if id == newer {
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(newer).path))
      }
    }
  }

  /// A store whose canvases take the IDs in `ids`, in order, with files already planted under the
  /// first `taken` of them.
  private func store(ids: [UUID], taken: Int) throws -> CanvasSidecars {
    let next = IDSequence(ids)
    let scheduler = ManualSaveScheduler()
    let sidecars = CanvasSidecars(
      directory: directory, scheduler: scheduler.schedule, makeID: { next.take() })

    sidecars.launchWillRestore(directory: directory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    for id in ids.prefix(taken) { try Data("someone else's \(id)".utf8).write(to: file(id)) }

    return sidecars
  }

  /// Catches a canvas that replaces a file it did not write, or whose description names one. A
  /// name the canvas made that is taken by the time its first write runs is dropped, and the canvas
  /// writes under a new name. The taken file keeps its bytes, the saved description never names
  /// it, and the pane keeps taking drawing.
  func testAFreshNameThatIsTakenIsReplacedByANewName() throws {
    let taken = UUID()
    let next = UUID()
    let sidecars = try store(ids: [taken, next], taken: 1)
    let squatter = try Data(contentsOf: file(taken))
    let host = RecordingHost()
    let canvas = harness(sidecars, host: host)

    canvas.ok("add", Draw.add("n", Draw.rect("a")))
    canvas.ok("commit")

    XCTAssertEqual(canvas.applet.sidecarID, taken)

    flush(canvas, sidecars)

    XCTAssertEqual(try Data(contentsOf: file(taken)), squatter)
    XCTAssertEqual(canvas.applet.sidecarID, next)
    XCTAssertEqual(
      canvas.applet.savedDescription().payload, .object(["sidecar": .string(next.uuidString)]))
    XCTAssertEqual(
      sidecars.read(next, measure: CanvasFonts()), .scene(canvas.applet.board.scene))
    XCTAssertNil(canvas.applet.board.lockReason)
    XCTAssertTrue(host.sent.isEmpty, "a name taken and replaced warned: \(host.sent)")

    canvas.ok("add", Draw.add("n", Draw.rect("b")))
    canvas.ok("commit")
  }

  /// Catches a canvas that tries names without end, or that locks a pane whose scene it holds in
  /// memory. When every name it may make is taken, it names no file, says so once, writes nothing,
  /// and keeps taking drawing. Every taken file keeps its bytes.
  func testACanvasWhoseEveryNameIsTakenNamesNoFileAndKeepsDrawing() throws {
    let ids = (0..<CanvasApplet.maxFreshNames).map { _ in UUID() }
    let sidecars = try store(ids: ids, taken: ids.count)
    let planted = try ids.map { try Data(contentsOf: file($0)) }
    let host = RecordingHost()
    let canvas = harness(sidecars, host: host)

    canvas.ok("add", Draw.add("n", Draw.rect("a")))
    canvas.ok("commit")
    flush(canvas, sidecars)

    XCTAssertNil(canvas.applet.sidecarID)
    XCTAssertEqual(canvas.applet.savedDescription().payload, .object([:]))
    XCTAssertEqual(try ids.map { try Data(contentsOf: file($0)) }, planted)
    XCTAssertEqual(host.sent.filter { $0.text.contains("already taken") }.count, 1)
    XCTAssertNil(canvas.applet.board.lockReason)

    canvas.ok("add", Draw.add("n", Draw.rect("b")))
    canvas.ok("commit")
    flush(canvas, sidecars)

    XCTAssertNil(canvas.applet.sidecarID)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: folder.path).count, ids.count)
  }

  /// Catches a closed canvas that undo reopens under a name its write found taken, and that then
  /// writes over the file there. The reopen's description still names it, so the write is refused
  /// again, and the reopened canvas takes a name of its own.
  func testAReopenUnderATakenNameNeverWritesIt() throws {
    let taken = UUID()
    let next = UUID()
    let sidecars = try store(ids: [taken, next], taken: 1)
    let squatter = try Data(contentsOf: file(taken))
    let canvas = harness(sidecars)

    canvas.ok("add", Draw.add("n", Draw.rect("a")))
    canvas.ok("commit")

    let closing = canvas.applet.describe()

    XCTAssertEqual(closing.payload, .object(["sidecar": .string(taken.uuidString)]))

    canvas.close()
    sidecars.finishWrites()

    let reopened = try restored(closing, sidecars)
    flush(reopened, sidecars)

    XCTAssertEqual(try Data(contentsOf: file(taken)), squatter)
    XCTAssertEqual(reopened.applet.sidecarID, next)
  }

  // MARK: Threads and instances

  /// Catches a write of the scene file on the main thread, even the one quit waits for. The write
  /// runs elsewhere. `LayoutMaintenanceTests` proves the launch's read decodes nothing on the main
  /// thread.
  func testTheSceneFileIsWrittenOffTheMainThread() throws {
    let log = IOLog()
    let sidecars = writingStore(observe: { isWrite in log.note(isWrite, Thread.isMainThread) })
    let canvas = harness(sidecars)

    drawEverything(canvas)
    flush(canvas, sidecars)

    XCTAssertEqual(log.writes, [false])
  }

  /// Catches a canvas that writes in an instance that does not hold the layout lock. Its scene stays
  /// in memory, its description names no file, and no folder appears.
  func testAStoreWhoseWritesAreOffWritesNothing() throws {
    let sidecars = CanvasSidecars(directory: directory)
    let canvas = harness(sidecars)

    drawEverything(canvas)
    flush(canvas, sidecars)

    XCTAssertNil(canvas.applet.sidecarID)
    XCTAssertEqual(canvas.applet.savedDescription().payload, .object([:]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

    let other = CanvasSidecars(directory: directory)
    other.launchWillRestore(directory: directory.appendingPathComponent("elsewhere"))
    XCTAssertFalse(other.canWrite, "writes turned on for another folder")
  }
}

/// Where each read and write of a scene file ran.
final class IOLog: @unchecked Sendable {
  private let lock = NSLock()
  private var noted: [(write: Bool, main: Bool)] = []

  func note(_ write: Bool, _ main: Bool) {
    lock.lock()
    noted.append((write, main))
    lock.unlock()
  }

  var writes: [Bool] {
    lock.lock()
    defer { lock.unlock() }

    return noted.filter(\.write).map(\.main)
  }

}

/// The IDs a store makes, in the order a test chose. Past the list it makes fresh ones.
final class IDSequence: @unchecked Sendable {
  private let lock = NSLock()
  private var ids: [UUID]

  init(_ ids: [UUID]) {
    self.ids = ids
  }

  func take() -> UUID {
    lock.lock()
    defer { lock.unlock() }

    return ids.isEmpty ? UUID() : ids.removeFirst()
  }
}

/// A save scheduler a test fires by hand.
@MainActor
final class ManualSaveScheduler {
  private(set) var pending: [(delay: TimeInterval, action: @MainActor () -> Void, id: Int)] = []
  private var next = 0

  func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void)
    -> @MainActor () -> Void
  {
    next += 1
    let id = next
    pending.append((delay, action, id))

    return { [self] in pending.removeAll { $0.id == id } }
  }

  /// Fires the wait of this delay, if one is pending.
  func fire(delay: TimeInterval) {
    guard let due = pending.first(where: { $0.delay == delay }) else { return }

    pending.removeAll { $0.id == due.id }
    due.action()
  }
}
