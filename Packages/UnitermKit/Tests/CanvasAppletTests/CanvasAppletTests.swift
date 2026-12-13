import AppKit
import AppletKit
import CanvasModel
import ExecDriver
import Theme
import XCTest

@testable import CanvasApplet

/// The canvas through shared dispatch: the drawing commands, staging and commits, owners, bounds,
/// the user's clear, colors, the view, the capture, and the description.
///
/// Every command goes through the dispatcher a program's command goes through, so the schema's
/// tagged case and the driver bound are part of each test. These cannot prove the host's side: that
/// a run's end reaches the canvas, or that `open-pane` makes one. The window's tests and the UI
/// tests prove those.
@MainActor
final class CanvasAppletTests: XCTestCase {
  private func harness() -> CanvasHarness {
    let harness = CanvasHarness()

    addTeardownBlock { @MainActor in harness.close() }

    return harness
  }

  // MARK: Shapes

  /// Catches a shape type the canvas does not take, or one whose geometry does not reach the scene.
  /// One command draws each of the seven types, with a corner radius, a curved path, a font, end
  /// markers, and waypoints, and the commit lands them all as one revision.
  func testEveryShapeTypeDrawsAndLandsInOneCommit() {
    let canvas = harness()

    canvas.ok(
      "add",
      Draw.add(
        "all",
        .object([
          "type": .string("line"), "id": .string("line"), "from": Draw.point(0, 0),
          "to": Draw.point(50, 50), "style": .object(["dash": .array([.number(4), .number(2)])]),
        ]),
        Draw.rect("rect", style: ["fill": .string("blue")]),
        .object([
          "type": .string("rect"), "id": .string("rounded"), "origin": Draw.point(300, 10),
          "size": .object(["width": .number(60), "height": .number(40)]),
          "corner-radius": .number(8),
        ]),
        Draw.circle("circle"),
        .object([
          "type": .string("ellipse"), "id": .string("ellipse"), "center": Draw.point(200, 200),
          "radius-x": .number(40), "radius-y": .number(20),
        ]),
        .object([
          "type": .string("path"), "id": .string("path"),
          "segments": .array([
            .object(["type": .string("move"), "to": Draw.point(10, 300)]),
            .object(["type": .string("line"), "to": Draw.point(60, 300)]),
            .object([
              "type": .string("quad"), "control": Draw.point(80, 280), "to": Draw.point(100, 300),
            ]),
            .object([
              "type": .string("cubic"), "control-1": Draw.point(120, 320),
              "control-2": Draw.point(140, 280), "to": Draw.point(160, 300),
            ]),
            .object(["type": .string("close")]),
          ]),
        ]),
        .object([
          "type": .string("text"), "id": .string("text"), "anchor": Draw.point(400, 400),
          "text": .string("Hello"),
          "font": .object([
            "size": .number(18), "weight": .string("bold"), "family": .string("monospaced"),
          ]),
          "align": .string("middle"),
        ]),
        .object([
          "type": .string("connector"), "id": .string("edge"), "from": .string("rect"),
          "to": .string("circle"), "waypoints": .array([Draw.point(60, 120)]),
          "start-marker": .string("dot"), "end-marker": .string("arrow"),
        ])))

    XCTAssertEqual(canvas.applet.board.scene.shapeCount, 0, "a staged shape showed")

    let reply = canvas.ok("commit")

    XCTAssertEqual(reply["revision"]?.numberValue, 1)
    XCTAssertEqual(reply["shapes"]?.numberValue, 8)

    let scene = canvas.applet.board.scene

    XCTAssertEqual(
      scene.drawOrder.map(\.geometry.typeName),
      ["line", "rect", "rect", "circle", "ellipse", "path", "text", "connector"])
    XCTAssertEqual(
      scene.shape("rounded")?.geometry,
      .rect(
        origin: CanvasPoint(x: 300, y: 10), size: CanvasSize(width: 60, height: 40),
        cornerRadius: 8))
    XCTAssertEqual(
      scene.shape("edge")?.geometry,
      .connector(
        from: "rect", to: "circle", waypoints: [CanvasPoint(x: 60, y: 120)], startMarker: .dot,
        endMarker: .arrow))

    let route = scene.shape("edge")?.route(in: scene, measure: CanvasFonts())

    XCTAssertEqual(route?.count, 3, "the connector's route does not bend through its waypoint")
  }

  /// Catches a field of another shape type that is ignored, a type this build does not know that
  /// falls through, a label on a line, which this build does not place yet, and a label's fit,
  /// which it does not do yet, taken and dropped. Each is refused by name, and nothing is staged.
  func testAFieldOfAnotherTypeAnUnknownTypeOrAnUnknownFieldIsRefusedByName() {
    let canvas = harness()

    let foreign = canvas.failure(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("rect"), "id": .string("a"), "origin": Draw.point(0, 0),
          "size": .object(["width": .number(1), "height": .number(1)]), "radius": .number(3),
        ])))

    XCTAssertEqual(foreign.code, .badArgument)
    XCTAssertTrue(
      foreign.message.contains("is a rect, which has no field \"radius\""), foreign.message)

    let unknown = canvas.failure(
      "add", Draw.add("n", .object(["type": .string("hexagon"), "id": .string("a")])))

    XCTAssertTrue(
      unknown.message.contains("\"hexagon\", which this build does not know"), unknown.message)

    let label = canvas.failure(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("line"), "id": .string("a"), "from": Draw.point(0, 0),
          "to": Draw.point(1, 1), "label": .object(["text": .string("hi")]),
        ])))

    XCTAssertTrue(
      label.message.contains("is a line, which has no field \"label\""), label.message)

    let fit = canvas.failure(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("circle"), "id": .string("a"), "center": Draw.point(0, 0),
          "radius": .number(1), "label": .object(["text": .string("hi"), "fit": .bool(true)]),
        ])))

    XCTAssertTrue(fit.message.contains("fit set to true"), fit.message)

    let segment = canvas.failure(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("path"), "id": .string("p"),
          "segments": .array([.object(["type": .string("arc"), "to": Draw.point(0, 0)])]),
        ])))

    XCTAssertTrue(
      segment.message.contains("\"arc\", which this build does not know"), segment.message)
    XCTAssertFalse(canvas.applet.board.hasStaged(AppletCaller(grant: "driver 1")))
  }

  /// Catches a path that does not start with a move, a color a theme does not know, and an empty
  /// id, which a schema cannot refuse. Each names what is wrong.
  func testWhatTheSchemaCannotSayIsRefusedByName() {
    let canvas = harness()

    let path = canvas.failure(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("path"), "id": .string("p"),
          "segments": .array([.object(["type": .string("line"), "to": Draw.point(1, 1)])]),
        ])))

    XCTAssertTrue(path.message.contains("does not start with a move"), path.message)

    let color = canvas.failure(
      "add", Draw.add("n", Draw.rect("a", style: ["fill": .string("chartreuse")])))

    XCTAssertTrue(color.message.contains("\"chartreuse\""), color.message)

    let empty = canvas.failure("add", Draw.add("n", Draw.rect("")))

    XCTAssertTrue(empty.message.contains("id is empty"), empty.message)
  }

  // MARK: Layers and ids

  /// Catches an add that replaces a held id, an update or a remove of an id the scene lacks that
  /// does nothing silently, and ids that are unique per layer instead of per scene.
  func testAddingAHeldIdOrChangingAMissingOneIsAnError() {
    let canvas = harness()

    canvas.ok("add", Draw.add("one", Draw.rect("a")))

    let again = canvas.failure("add", Draw.add("two", Draw.rect("a")))

    XCTAssertTrue(again.message.contains("already holds the id \"a\""), again.message)

    let update = canvas.failure("update", ["shapes": .array([Draw.rect("ghost")])])

    XCTAssertTrue(update.message.contains("no id \"ghost\" to update"), update.message)

    let remove = canvas.failure("remove", ["ids": .array([.string("ghost")])])

    XCTAssertTrue(remove.message.contains("no id \"ghost\" to remove"), remove.message)
  }

  /// Catches a z-order that is not insertion order, an update or a layer replacement that moves a
  /// shape or a layer, and layers that ignore the order the scene states.
  func testZOrderIsInsertionOrderAndLayersDrawInTheStatedOrder() {
    let canvas = harness()

    canvas.ok("add", Draw.add("nodes", Draw.rect("a"), Draw.rect("b"), Draw.rect("c")))
    canvas.ok("add", Draw.add("edges", Draw.connector("e", "a", "b")))
    canvas.ok("update", ["shapes": .array([Draw.rect("a", x: 99)])])
    canvas.ok("commit")

    XCTAssertEqual(canvas.applet.board.scene.drawOrder.map(\.id), ["a", "b", "c", "e"])

    canvas.ok("set-layer-order", ["layers": .array([.string("edges"), .string("nodes")])])
    canvas.ok("replace-layer", Draw.add("nodes", Draw.rect("c"), Draw.rect("a"), Draw.rect("b")))
    canvas.ok("commit")

    XCTAssertEqual(canvas.applet.board.scene.layerOrder, ["edges", "nodes"])
    XCTAssertEqual(canvas.applet.board.scene.drawOrder.map(\.id), ["e", "c", "a", "b"])

    let partial = canvas.failure("set-layer-order", ["layers": .array([.string("nodes")])])

    XCTAssertTrue(partial.message.contains("leaves out \"edges\""), partial.message)
  }

  /// Catches a connector to a missing shape that commits, a check that runs per change instead of
  /// on the scene the commit produces, a connector to a connector, and a connector refused for
  /// joining shapes in different layers.
  func testConnectorsAreCheckedOnTheSceneTheCommitProduces() {
    let canvas = harness()

    canvas.ok("add", Draw.add("nodes", Draw.rect("a"), Draw.circle("b")))
    canvas.ok("add", Draw.add("edges", Draw.connector("e", "a", "b")))
    canvas.ok("commit")

    canvas.ok("remove", ["ids": .array([.string("b")])])

    let missing = canvas.failure("commit")

    XCTAssertTrue(
      missing.message.contains("connector \"e\" names the shape \"b\""), missing.message)
    XCTAssertEqual(canvas.applet.board.scene.shapeCount, 3)

    canvas.ok("remove", ["ids": .array([.string("e")])])
    canvas.ok("commit")

    XCTAssertEqual(canvas.applet.board.scene.drawOrder.map(\.id), ["a"])

    canvas.ok(
      "add", Draw.add("edges", Draw.connector("e1", "a", "a"), Draw.connector("e2", "a", "e1")))

    let chained = canvas.failure("commit")

    XCTAssertTrue(chained.message.contains("names \"e1\", which is a connector"), chained.message)
  }

  // MARK: Staging and extent

  /// Catches an extent change that shows before its commit, and a view that stretches the drawing
  /// when the pane's shape differs from the extent's. The fit scales both axes alike, centers the
  /// extent, and touches two edges.
  func testTheExtentLandsWithItsCommitAndKeepsItsProportions() {
    let canvas = harness()

    canvas.ok("set-extent", ["width": .number(1000), "height": .number(250)])

    XCTAssertEqual(canvas.applet.canvas.scene.extent, CanvasLimits.defaultExtent)

    canvas.ok("commit")

    XCTAssertEqual(canvas.applet.canvas.scene.extent, CanvasSize(width: 1000, height: 250))

    for size in [CGSize(width: 400, height: 300), CGSize(width: 200, height: 600)] {
      canvas.applet.canvas.setFrameSize(size)

      let transform = canvas.applet.canvas.sceneTransform
      let drawn = CGRect(x: 0, y: 0, width: 1000, height: 250).applying(transform)

      XCTAssertEqual(transform.a, transform.d, "the drawing stretched at \(size)")
      XCTAssertEqual(drawn.width, size.width, accuracy: 0.001)
      XCTAssertEqual(drawn.midY, size.height / 2, accuracy: 0.001)
    }
  }

  /// Catches a staged clear that blanks the pane early, or a clear and a redraw that make two
  /// revisions. The redraw reuses the cleared ids.
  func testAStagedClearAndARedrawLandAsOneRevision() {
    let canvas = harness()

    canvas.ok("add", Draw.add("n", Draw.rect("a"), Draw.rect("b")))
    canvas.ok("commit")
    canvas.ok("clear")

    XCTAssertEqual(canvas.applet.canvas.scene.shapeCount, 2, "the staged clear showed")

    canvas.ok("add", Draw.add("n", Draw.rect("a", x: 70)))

    XCTAssertEqual(canvas.ok("commit")["revision"]?.numberValue, 2)
    XCTAssertEqual(canvas.applet.board.scene.drawOrder.map(\.id), ["a"])
  }

  // MARK: Bounds

  /// The text of one shape that encodes to about 4 KiB.
  private func bulky(_ id: String, fill: Character = "x") -> JSONValue {
    .object([
      "type": .string("text"), "id": .string(id), "anchor": Draw.point(0, 0),
      "text": .string(String(repeating: fill, count: CanvasSchema.maxTextBytes)),
    ])
  }

  /// Catches a scene bound that is never checked, one that counts the old shape beside its
  /// update, and a refusal that does not name the bound. The test fills the scene to just under
  /// the bound over several commits. An update in place commits. One more shape is refused, and
  /// the error names the bound.
  func testTheSceneBoundIsNamedAndAnUpdateInPlaceNearItCommits() {
    let canvas = harness()

    // Every id has five digits, so every shape takes the same bytes, and the count that fits is
    // worked out before anything is sent.
    func id(_ index: Int) -> String { String(format: "t%05d", index) }

    let size = CanvasScene.encodedSize(
      of: CanvasShape(
        id: id(0),
        geometry: .text(
          anchor: CanvasPoint(x: 0, y: 0),
          string: String(repeating: "x", count: CanvasSchema.maxTextBytes), font: CanvasFont(),
          align: .start)))
    let room = CanvasLimits.maxSceneBytes - CanvasScene().encodedBytes - "n".utf8.count - 8
    let fits = room / size
    var sent = 0

    while sent < fits {
      let batch = (sent..<min(sent + 200, fits)).map { bulky(id($0)) }

      sent += batch.count

      guard
        case .success = canvas.send(
          "add", ["layer": .string("n"), "shapes": .array(batch)], kind: .script)
      else { return XCTFail("filling the scene was refused at \(sent)") }

      guard case .success = canvas.send("commit") else {
        return XCTFail("a commit under the bound was refused at \(sent)")
      }
    }

    XCTAssertGreaterThan(
      canvas.applet.board.scene.encodedBytes, CanvasLimits.maxSceneBytes - size,
      "the scene is not near its bound")

    canvas.send("update", ["shapes": .array([bulky(id(0), fill: "y")])], kind: .script)

    guard case .success = canvas.send("commit") else {
      return XCTFail("an update in place near the bound did not commit")
    }

    canvas.send(
      "add", ["layer": .string("n"), "shapes": .array([bulky("over1"), bulky("over2")])],
      kind: .script)

    let refused = canvas.failure("commit")

    XCTAssertTrue(
      refused.message.contains("most a canvas holds is \(CanvasLimits.maxSceneBytes) bytes"),
      refused.message)
  }

  /// Catches a shape bound that is never checked. Small shapes reach the bound in three commits,
  /// and the one past it is refused by name.
  func testTheShapeBoundIsNamed() {
    let canvas = harness()
    var next = 0

    func batch(_ count: Int) -> [JSONValue] {
      defer { next += count }

      return (next..<(next + count)).map { Draw.circle("c\($0)", radius: 1) }
    }

    while canvas.applet.board.scene.shapeCount < CanvasLimits.maxShapes {
      let room = CanvasLimits.maxShapes - canvas.applet.board.scene.shapeCount

      canvas.send(
        "add", ["layer": .string("n"), "shapes": .array(batch(min(room, 4000)))], kind: .script)

      if case .failure(let error) = canvas.send("commit") {
        return XCTFail("filling to the bound failed: \(error.message)")
      }
    }

    canvas.send("add", ["layer": .string("n"), "shapes": .array(batch(1))], kind: .script)

    let refused = canvas.failure("commit")

    XCTAssertTrue(
      refused.message.contains("most a canvas holds is \(CanvasLimits.maxShapes)"), refused.message)
  }

  /// Catches a staging bound that is not checked, that cuts the command that passes it, or that
  /// counts a refused command. The refusal names the bound, and the staged changes stay.
  func testStagedChangesPastTheStagingBoundAreRefusedByName() {
    let canvas = harness()
    var count = 0
    var refusal: AppletCommandError?

    while refusal == nil, count < 2000 {
      let shapes = (0..<20).map { index in bulky("s\(count + index)") }

      count += 20

      if case .failure(let error) = canvas.send(
        "add", ["layer": .string("n"), "shapes": .array(shapes)], kind: .script)
      {
        refusal = error
      }
    }

    let caller = AppletCaller(grant: "driver 1")
    let staged = canvas.applet.board.stagedBytes(of: caller)

    XCTAssertTrue(
      refusal?.message.contains("most a program may stage is \(CanvasLimits.maxStagedBytes) bytes")
        == true, refusal?.message ?? "never refused")
    XCTAssertLessThanOrEqual(staged, CanvasLimits.maxStagedBytes)
    XCTAssertEqual(canvas.applet.board.stagedScene(of: caller).shapeCount, count - 20)
  }

  /// Catches a driver's canvas command over its bound that runs, that ends the driver, or whose
  /// error does not name the bound, and a bound that reaches a script, whose own wire bounds it.
  /// The bound is an eighth of the exec wire's frame.
  func testADriversCommandOverItsBoundIsRefusedAsThatOneRequest() {
    let canvas = harness()

    XCTAssertEqual(CanvasSchema.maxDriverArgumentBytes, ExecProtocol.maxFrameBytes / 8)

    let shapes = (0..<40).map { bulky("big\($0)") }
    let refused = canvas.failure(
      "add", ["layer": .string("n"), "shapes": .array(shapes)], kind: .driver)

    XCTAssertEqual(refused.code, .badArgument)
    XCTAssertTrue(
      refused.message.contains("\(CanvasSchema.maxDriverArgumentBytes) bytes"), refused.message)
    XCTAssertFalse(canvas.applet.board.hasStaged(AppletCaller(grant: "driver 1")))

    canvas.ok("add", Draw.add("n", Draw.rect("after")))

    guard
      case .success = canvas.send(
        "add", ["layer": .string("n"), "shapes": .array(shapes)], kind: .script)
    else { return XCTFail("the driver bound reached a script") }
  }

  // MARK: Owners and runs

  /// Catches a second program that draws over a live one, and a refusal that does not name the
  /// owner. Clicks go to the owner, and the second program's staging stays for later.
  func testASecondLiveGrantsCommitIsRefusedNamingTheOwner() {
    let canvas = harness()

    canvas.ok("add", Draw.add("n", Draw.rect("a", style: ["clickable": .bool(true)])))
    canvas.ok("commit")

    canvas.ok("add", Draw.add("n", Draw.rect("z")), as: "driver 2")

    let refused = canvas.failure("commit", as: "driver 2")

    XCTAssertEqual(refused.code, .refused)
    XCTAssertTrue(refused.message.contains("belongs to driver 1"), refused.message)
    XCTAssertEqual(canvas.applet.board.scene.drawOrder.map(\.id), ["a"])

    let target = canvas.applet.clickTarget(atViewPoint: CGPoint(x: 15, y: 10))

    XCTAssertEqual(target?.recipient, AppletCaller(grant: "driver 1"))
    XCTAssertEqual(target?.shapeID, "a")
    XCTAssertEqual(target?.revision, 1)
  }

  /// Catches an ended run's scene that vanishes, that takes clicks, that shows unmarked, that a
  /// read from the new run changes, or that the new run inherits. The next run's first commit
  /// replaces it whole, extent and layers included.
  func testAnEndedRunsSceneIsMarkedAndReplacedWholeByTheNextRun() {
    let canvas = harness()

    canvas.ok("set-extent", ["width": .number(400), "height": .number(300)])
    canvas.ok("add", Draw.add("edges", Draw.rect("a", style: ["clickable": .bool(true)])))
    canvas.ok("commit")

    canvas.applet.grantDidEnd(AppletCaller(grant: "driver 1"))

    XCTAssertTrue(canvas.applet.board.showsEarlierRun)
    XCTAssertTrue(canvas.applet.canvas.isFromEarlierRun)
    XCTAssertEqual(canvas.applet.segments.first?.text, "Earlier run")
    XCTAssertTrue(canvas.applet.canvas.accessibilityText.contains("from an earlier run"))
    XCTAssertNil(canvas.applet.clickTarget(atViewPoint: CGPoint(x: 15, y: 15)))

    let status = canvas.ok("status", as: "driver 2")

    XCTAssertEqual(status["owned"], .bool(false))
    XCTAssertEqual(status["earlier-run"], .bool(true))
    XCTAssertEqual(canvas.applet.board.revision, 1, "a read changed the revision")
    XCTAssertTrue(canvas.applet.board.showsEarlierRun, "a read blanked the earlier scene")

    canvas.ok("add", Draw.add("nodes", Draw.rect("a")), as: "driver 2")
    canvas.ok("commit", as: "driver 2")

    let scene = canvas.applet.board.scene

    XCTAssertEqual(scene.drawOrder.map(\.id), ["a"])
    XCTAssertEqual(scene.layerOrder, ["nodes"])
    XCTAssertEqual(scene.extent, CanvasLimits.defaultExtent)
    XCTAssertFalse(canvas.applet.canvas.isFromEarlierRun)
    XCTAssertTrue(canvas.applet.segments.isEmpty)
  }

  /// Catches staged changes that outlive their run or the pane.
  func testStagedChangesGoWhenTheGrantEndsOrThePaneCloses() {
    let canvas = harness()
    let first = AppletCaller(grant: "driver 1")
    let second = AppletCaller(grant: "driver 2")

    canvas.ok("add", Draw.add("n", Draw.rect("a")))
    canvas.ok("add", Draw.add("n", Draw.rect("b")), as: "driver 2")

    canvas.applet.grantDidEnd(first)

    XCTAssertFalse(canvas.applet.board.hasStaged(first))
    XCTAssertTrue(canvas.applet.board.hasStaged(second), "another grant's end dropped this one's")

    canvas.applet.close()

    XCTAssertFalse(canvas.applet.board.hasStaged(second))
  }

  /// Catches a revoke that leaves the revoked program's staged changes, that marks its live scene
  /// as from an earlier run, or that the program never hears of. Its next command fails once
  /// naming the revoke, and the one after it runs. A read grant's end touches nothing.
  func testARevokeDiscardsStagingKeepsTheSceneLiveAndTellsTheProgramOnce() {
    let canvas = harness()
    let first = AppletCaller(grant: "driver 1")

    canvas.ok("add", Draw.add("n", Draw.rect("a")))
    canvas.ok("commit")
    canvas.ok("add", Draw.add("n", Draw.rect("b")))

    canvas.applet.driverReadsDidEnd(first)

    XCTAssertTrue(canvas.applet.board.hasStaged(first), "a read grant's end dropped the staging")
    XCTAssertFalse(canvas.applet.board.showsEarlierRun)

    canvas.applet.driverWasRevoked(first)

    XCTAssertFalse(canvas.applet.board.hasStaged(first))
    XCTAssertFalse(canvas.applet.board.showsEarlierRun, "the live run's scene was marked ended")
    XCTAssertEqual(canvas.applet.board.clickRecipient, first)

    let error = canvas.failure("commit")

    XCTAssertEqual(error.code, .refused)
    XCTAssertTrue(error.message.contains("revoked"), error.message)

    canvas.ok("add", Draw.add("n", Draw.rect("c")))
    canvas.ok("commit")

    XCTAssertEqual(canvas.applet.board.scene.drawOrder.map(\.id), ["a", "c"])
  }

  /// Catches a command with no grant that draws, since the scene's owner is a grant.
  func testACommandWithNoGrantIsRefused() {
    let canvas = harness()
    var result: Result<JSONValue, AppletCommandError>?
    var pending: [@MainActor () -> Void] = []
    let dispatcher = ControlDispatcher { pending.append($0) }

    dispatcher.submit(
      AppletCommandSubmission(
        appletType: "canvas", schemaVersion: AppletSchemaVersion(0, 0), name: "commit",
        arguments: .object([:])),
      to: canvas.applet, authority: { nil }, reply: { result = $0 })

    for body in pending { body() }

    guard case .failure(let error)? = result else { return XCTFail("it committed") }

    XCTAssertEqual(error.code, .refused)
  }

  // MARK: The user's clear

  /// Catches a Clear Canvas that leaves shapes, that cannot be undone, that undo can reach past a
  /// program's later commit, or that a live program never hears of. The program's next command
  /// fails once naming the user's clear, and its staged changes are gone.
  func testClearCanvasEmptiesUndoesUntilTheNextCommitAndTellsTheProgram() {
    let canvas = harness()
    let undo = canvas.applet.undoManager

    canvas.ok("add", Draw.add("n", Draw.rect("a")))
    canvas.ok("commit")
    canvas.ok("add", Draw.add("n", Draw.rect("b")))

    XCTAssertTrue(canvas.applet.canClear)

    canvas.applet.clearCanvas()

    XCTAssertEqual(canvas.applet.canvas.scene.shapeCount, 0)
    XCTAssertEqual(canvas.applet.board.revision, 2)
    XCTAssertTrue(undo.canUndo)
    XCTAssertEqual(undo.undoActionName, "Clear Canvas")

    undo.undo()

    XCTAssertEqual(canvas.applet.canvas.scene.drawOrder.map(\.id), ["a"])
    XCTAssertTrue(undo.canRedo)

    undo.redo()

    XCTAssertEqual(canvas.applet.canvas.scene.shapeCount, 0)

    let told = canvas.failure("status")

    XCTAssertEqual(told.code, .refused)
    XCTAssertTrue(told.message.contains("the user cleared the canvas"), told.message)
    XCTAssertEqual(canvas.ok("status")["staged"], .bool(false), "the staged changes survived")

    canvas.ok("add", Draw.add("n", Draw.rect("c")))
    canvas.ok("commit")

    XCTAssertFalse(undo.canUndo, "undo could reach past the program's later commit")
  }

  /// Catches Clear Canvas on an empty canvas, which would add an undo step that changes nothing.
  func testClearCanvasIsOffWithNothingToClear() {
    let canvas = harness()

    XCTAssertFalse(canvas.applet.canClear)
    XCTAssertFalse(
      CanvasApplet.commandSet.commands.first { $0.name == "clear-canvas" }?.isAvailable(
        canvas.applet) ?? true)

    canvas.applet.clearCanvas()

    XCTAssertFalse(canvas.applet.undoManager.canUndo)
    XCTAssertEqual(canvas.applet.board.revision, 0)
  }

  // MARK: Colors

  /// Catches a scene with a literal color and no literal background that commits, which could draw
  /// black on a dark pane. With a literal background it commits.
  func testALiteralColorNeedsALiteralBackground() {
    let canvas = harness()

    canvas.ok("add", Draw.add("n", Draw.rect("a", style: ["stroke": .string("#000000")])))

    let refused = canvas.failure("commit")

    XCTAssertTrue(refused.message.contains("literal color #000000"), refused.message)
    XCTAssertTrue(refused.message.contains("set-background"), refused.message)

    canvas.ok("set-background", ["color": .string("peach")])
    XCTAssertTrue(canvas.failure("commit").message.contains("literal color"))

    canvas.ok("set-background", ["color": .string("#ffffffff")])
    canvas.ok("commit")
  }

  /// Catches tokens on a declared literal background that follow the app's appearance, so Mocha's
  /// light text would draw on a white background. The pixel inside a token-filled box is the
  /// flavor that suits the background, whatever the appearance.
  func testTokensOnALiteralBackgroundResolveByItsBrightness() throws {
    let canvas = harness()

    canvas.ok("set-background", ["color": .string("#ffffff")])
    canvas.ok(
      "add",
      Draw.add(
        "n",
        Draw.rect("a", x: 100, y: 100, width: 200, height: 200, style: ["fill": .string("text")])))
    canvas.ok("commit")

    canvas.applet.apply(.mocha)

    XCTAssertEqual(canvas.applet.board.scene.tokenFlavor(appearance: .mocha), .latte)
    try assertPixel(canvas, at: CGPoint(x: 200, y: 200), is: ThemePalette.latte[.text])
    try assertPixel(canvas, at: CGPoint(x: 20, y: 20), is: ThemeColor(hex: 0xFFFFFF))

    canvas.ok("set-background", ["color": .string("#101010")])
    canvas.ok("commit")
    canvas.applet.apply(.latte)

    XCTAssertEqual(canvas.applet.board.scene.tokenFlavor(appearance: .latte), .mocha)
    try assertPixel(canvas, at: CGPoint(x: 200, y: 200), is: ThemePalette.mocha[.text])
  }

  /// Catches token colors that stay as they were drawn when the appearance changes, with no
  /// program involved. The same box redraws in the new flavor, and so does the background.
  func testTokenColorsRedrawWhenTheAppearanceChanges() throws {
    let canvas = harness()

    canvas.ok(
      "add",
      Draw.add(
        "n",
        Draw.rect("a", x: 100, y: 100, width: 200, height: 200, style: ["fill": .string("blue")])))
    canvas.ok("commit")

    canvas.applet.apply(.latte)
    try assertPixel(canvas, at: CGPoint(x: 200, y: 200), is: ThemePalette.latte[.blue])
    try assertPixel(canvas, at: CGPoint(x: 20, y: 20), is: ThemePalette.latte[.base])

    canvas.applet.apply(.mocha)
    try assertPixel(canvas, at: CGPoint(x: 200, y: 200), is: ThemePalette.mocha[.blue])
    try assertPixel(canvas, at: CGPoint(x: 20, y: 20), is: ThemePalette.mocha[.base])
  }

  // MARK: View and capture

  /// Catches a drag that does not pan, a wheel that does not zoom, or a zoom that drifts the point
  /// under the pointer.
  func testADragPansAndTheWheelZoomsAboutThePointer() throws {
    let canvas = harness()
    let view = canvas.applet.canvas
    let window = try XCTUnwrap(view.window)

    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      let inWindow = view.convert(point, to: nil)

      return try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: inWindow, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 1))
    }

    view.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 100, y: 100)))
    view.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 130, y: 90)))
    view.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 130, y: 90)))

    XCTAssertEqual(view.viewport.pan, CGPoint(x: 30, y: -10))

    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 20, wheel2: 0,
        wheel3: 0))
    let event = try XCTUnwrap(NSEvent(cgEvent: wheel))

    // The event names its own place. Whatever it is, the scene point under it must stay there.
    let pointer = view.convert(event.locationInWindow, from: nil)
    let before = view.viewport.scenePoint(
      at: pointer, extent: view.scene.extent, in: view.bounds.size)

    view.scrollWheel(with: event)

    XCTAssertNotEqual(view.viewport.zoom, 1, "the wheel did not zoom")

    let after = view.viewport.scenePoint(
      at: pointer, extent: view.scene.extent, in: view.bounds.size)

    XCTAssertEqual(after.x, before.x, accuracy: 0.001)
    XCTAssertEqual(after.y, before.y, accuracy: 0.001)

    view.fitToPane()

    XCTAssertEqual(view.viewport, CanvasViewport())
  }

  /// Catches a zoom that moves the scene point under the pointer. It is checked on the viewport
  /// alone, with numbers worked out by hand.
  func testZoomKeepsThePointUnderThePointer() {
    var viewport = CanvasViewport()
    let extent = CanvasSize(width: 800, height: 600)
    let size = CGSize(width: 400, height: 300)
    let pointer = CGPoint(x: 100, y: 50)

    XCTAssertEqual(
      viewport.scenePoint(at: pointer, extent: extent, in: size), CGPoint(x: 200, y: 100))

    viewport.zoom(by: 2, about: pointer, extent: extent, in: size)

    XCTAssertEqual(viewport.zoom, 2)
    XCTAssertEqual(
      viewport.scenePoint(at: pointer, extent: extent, in: size), CGPoint(x: 200, y: 100))
    XCTAssertEqual(
      viewport.scenePoint(at: CGPoint(x: 200, y: 50), extent: extent, in: size),
      CGPoint(x: 300, y: 100))
  }

  /// Catches a canvas that refuses a capture, a capture that leaves the scene out, and a program's
  /// capture that differs from the user's. A hidden pane is refused.
  func testThePaneScreenshotCapturesTheCanvasForTheUserAndForAProgram() throws {
    let canvas = harness()

    canvas.ok(
      "add",
      Draw.add(
        "n",
        Draw.rect("a", x: 100, y: 100, width: 200, height: 200, style: ["fill": .string("red")])))
    canvas.ok("commit")

    let program = CaptureCaller(identity: AppletCaller(grant: "driver 9"))

    for caller in [CaptureCaller.user, program] {
      for target in [CaptureTarget.pane, .tab] {
        let image = try capture(canvas, CaptureRequest(target: target, caller: caller, scale: 1))

        XCTAssertEqual(image.width, 400)
        let found = pixel(image, x: 100, y: 100)

        XCTAssertTrue(close(found, ThemePalette.latte[.red]), "\(target): \(found)")
      }
    }

    var refused: CaptureResult?

    canvas.applet.capture(CaptureRequest(target: .pane, state: .hidden)) { refused = $0 }

    guard case .failure(let failure)? = refused else { return XCTFail("a hidden pane captured") }

    XCTAssertEqual(failure.reason, .paneHidden)
  }

  // MARK: Description

  /// Catches a description that carries the scene, which a layout save would encode on the main
  /// thread at every save, and a restore of a newer version that is not kept as bytes. A restored
  /// canvas is empty and runs no program.
  func testTheDescriptionHoldsNoSceneAndRestoresAnEmptyCanvas() throws {
    let canvas = harness()

    canvas.ok("add", Draw.add("n", Draw.rect("a")))
    canvas.ok("commit")

    let description = canvas.applet.describe()

    XCTAssertEqual(description.type, "canvas")
    XCTAssertEqual(description.version, 1)
    XCTAssertEqual(description.payload, .object([:]))

    let restorers = AppletRestorers([CanvasApplet.restoration()])
    let restored = try restorers.prepare(description).build()

    XCTAssertEqual((restored as? CanvasApplet)?.board.scene.shapeCount, 0)

    let newer = AppletDescription(type: "canvas", version: 2, payload: .object([:]))

    XCTAssertThrowsError(try restorers.prepare(newer).build()) { error in
      XCTAssertEqual(error as? AppletRestoreError, .newerVersion(found: 2, supported: 1))
    }
  }

  // MARK: Labels

  /// Catches a closed shape's label that is dropped, that loses a field, that does not draw, or
  /// that draws past its shape. A rectangle's long label, aligned to the start, draws in the
  /// theme's text color inside the box, and nothing of it reaches past the box's right edge.
  func testARectangleCircleOrEllipseDrawsItsLabelInsideItself() throws {
    let canvas = harness()
    let label: JSONValue = .object([
      "text": .string(String(repeating: "M", count: 40)),
      "font": .object(["size": .number(40), "weight": .string("bold")]),
      "align": .string("start"), "padding": .number(10),
    ])

    canvas.ok(
      "add",
      Draw.add(
        "n",
        .object([
          "type": .string("rect"), "id": .string("box"), "origin": Draw.point(100, 100),
          "size": .object(["width": .number(200), "height": .number(100)]), "label": label,
        ]),
        .object([
          "type": .string("circle"), "id": .string("dot"), "center": Draw.point(600, 400),
          "radius": .number(50), "label": .object(["text": .string("A")]),
        ]),
        .object([
          "type": .string("ellipse"), "id": .string("oval"), "center": Draw.point(600, 150),
          "radius-x": .number(80), "radius-y": .number(40),
          "label": .object(["text": .string("B")]),
        ])))
    canvas.ok("commit")

    let scene = canvas.applet.board.scene

    XCTAssertEqual(
      scene.shape("box")?.label,
      CanvasLabel(
        text: String(repeating: "M", count: 40), font: CanvasFont(size: 40, weight: .bold),
        align: .start, padding: 10))
    XCTAssertEqual(scene.shape("dot")?.label, CanvasLabel(text: "A"))
    XCTAssertEqual(scene.shape("oval")?.label?.align, .middle)

    canvas.applet.apply(.latte)

    let image = try capture(canvas, CaptureRequest(target: .pane, scale: 1))
    let transform = canvas.applet.canvas.sceneTransform
    let inside = CGRect(x: 110, y: 110, width: 180, height: 80).applying(transform)
    let past = CGRect(x: 306, y: 100, width: 60, height: 100).applying(transform)
    let text = ThemePalette.latte[.text]

    XCTAssertGreaterThan(count(text, in: inside, of: image), 20, "the label did not draw")
    XCTAssertEqual(count(text, in: past, of: image), 0, "the label drew past its shape")
  }

  // MARK: Helpers

  /// How many pixels in `rect`, in the image's points from the top left, are close to `color`.
  private func count(_ color: ThemeColor, in rect: CGRect, of image: CGImage) -> Int {
    let width = image.width
    let height = image.height
    var data = [UInt8](repeating: 0, count: width * height * 4)

    data.withUnsafeMutableBytes { raw in
      let context = CGContext(
        data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
    var found = 0

    for y in Int(area.minY)..<Int(area.maxY) {
      for x in Int(area.minX)..<Int(area.maxX) {
        let at = (y * width + x) * 4

        if close((data[at], data[at + 1], data[at + 2]), color) { found += 1 }
      }
    }

    return found
  }

  private func capture(_ canvas: CanvasHarness, _ request: CaptureRequest) throws -> CGImage {
    var result: CaptureResult?

    canvas.applet.capture(request) { result = $0 }

    return try XCTUnwrap(result).get().image
  }

  /// Checks the color the scene point draws in, through the pane's capture at one pixel per point.
  private func assertPixel(
    _ canvas: CanvasHarness, at point: CGPoint, is expected: ThemeColor,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let image = try capture(canvas, CaptureRequest(target: .pane, scale: 1))
    let view = point.applying(canvas.applet.canvas.sceneTransform)
    let found = pixel(image, x: Int(view.x), y: Int(view.y))

    XCTAssertTrue(
      close(found, expected), "\(found) is not \(expected.hexString)", file: file, line: line)
  }

  /// The color of one pixel, counting rows from the top.
  private func pixel(_ image: CGImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
    var data = [UInt8](repeating: 0, count: 4)

    data.withUnsafeMutableBytes { raw in
      let context = CGContext(
        data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

      context.draw(
        image,
        in: CGRect(
          x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    }

    return (data[0], data[1], data[2])
  }

  /// True when each channel is within 24 of the expected value. The capture draws into a calibrated
  /// color space, which moves a saturated channel by up to about 16. The flavors this file tells
  /// apart differ by far more.
  private func close(_ found: (UInt8, UInt8, UInt8), _ expected: ThemeColor) -> Bool {
    abs(Int(found.0) - Int(expected.red)) <= 24 && abs(Int(found.1) - Int(expected.green)) <= 24
      && abs(Int(found.2) - Int(expected.blue)) <= 24
  }
}
