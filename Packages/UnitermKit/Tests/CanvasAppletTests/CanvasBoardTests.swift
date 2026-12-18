import CanvasModel
import XCTest

/// A grant for the board's tests: a name, as an `AppletCaller` carries one.
private struct Grant: Hashable, Sendable, CustomStringConvertible {
  let name: String

  var description: String { name }
}

private func box(_ id: String, x: Double = 0, width: Double = 10) -> CanvasShape {
  CanvasShape(
    id: id,
    geometry: .rect(
      origin: CanvasPoint(x: x, y: 0), size: CanvasSize(width: width, height: 10),
      cornerRadius: 0))
}

private func connector(_ id: String, _ from: String, _ to: String) -> CanvasShape {
  CanvasShape(
    id: id,
    geometry: .connector(from: from, to: to, waypoints: [], startMarker: .none, endMarker: .arrow))
}

/// The board's rules on owners, staging, commits, and the user's clear, with no view and no host.
///
/// These prove that staged changes land together on a commit, that one grant owns the scene and a
/// second live grant cannot commit over it, that an ended run's scene is replaced whole by the next
/// run's first commit, that reads change nothing, and that the user's clear reaches the live
/// program once. They cannot prove that the host reports each grant's end; the window's tests do.
final class CanvasBoardTests: XCTestCase {
  private let first = Grant(name: "driver 1")
  private let second = Grant(name: "driver 2")

  /// Catches a list removal or a layer replacement that leaves a shape, its bytes, or its place in
  /// the draw order behind, and a list removal that half lands when one id is missing or repeated.
  func testRemovingAListAndReplacingALayerLeaveNothingBehind() throws {
    var scene = CanvasScene()

    for id in ["a", "b", "c"] { try scene.add(box(id), toLayer: "nodes") }

    try scene.add(box("d"), toLayer: "edges")

    let empty = CanvasScene().encodedBytes
    let before = scene

    XCTAssertThrowsError(try scene.remove(["a", "missing"]))
    XCTAssertThrowsError(try scene.remove(["a", "a"]))
    XCTAssertEqual(scene.drawOrder.map(\.id), before.drawOrder.map(\.id))
    XCTAssertEqual(scene.encodedBytes, before.encodedBytes)

    try scene.remove(["c", "a"])

    XCTAssertEqual(scene.drawOrder.map(\.id), ["b", "d"])

    try scene.replaceLayer("nodes", with: [box("e")])

    XCTAssertEqual(scene.drawOrder.map(\.id), ["e", "d"])
    XCTAssertEqual(scene.shapeCount, 2)

    try scene.replaceLayer("nodes", with: [])
    try scene.remove(["d"])

    XCTAssertEqual(scene.shapeCount, 0)
    XCTAssertEqual(
      scene.encodedBytes - empty, ("nodes".utf8.count + 8) + ("edges".utf8.count + 8),
      "a removed shape's bytes stayed counted")
  }

  /// Catches a staged change that shows before its commit, or a commit that lands half of what was
  /// staged. Three commands stage, and the scene changes only at the commit, as one revision.
  func testChangesStagedOverSeveralCommandsLandTogetherAsOneRevision() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: 10) { try $0.add(box("a"), toLayer: "nodes") }
    try board.stage(first, bytes: 10) { try $0.add(box("b"), toLayer: "nodes") }
    try board.stage(first, bytes: 10) { $0.setExtent(CanvasSize(width: 200, height: 100)) }

    XCTAssertEqual(board.scene.shapeCount, 0, "a staged shape showed before the commit")
    XCTAssertEqual(board.scene.extent, CanvasLimits.defaultExtent, "the extent changed early")
    XCTAssertEqual(board.revision, 0)

    XCTAssertEqual(try board.commit(first), 1)
    XCTAssertEqual(board.scene.drawOrder.map(\.id), ["a", "b"])
    XCTAssertEqual(board.scene.extent, CanvasSize(width: 200, height: 100))
    XCTAssertFalse(board.hasStaged(first))
  }

  /// Catches a second program that draws over a live one, and a refusal that does not say who owns
  /// the canvas. The refusal names the owner and leaves the scene and the second program's staging
  /// as they were. Clicks go to the owner.
  func testASecondLiveGrantsCommitIsRefusedNamingTheOwner() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: 10) { try $0.add(box("a"), toLayer: "nodes") }
    _ = try board.commit(first)

    try board.stage(second, bytes: 10) { try $0.add(box("z"), toLayer: "nodes") }

    XCTAssertThrowsError(try board.commit(second)) { error in
      let canvas = error as? CanvasError

      XCTAssertEqual(canvas?.kind, .refused)
      XCTAssertTrue(canvas?.message.contains("driver 1") == true, canvas?.message ?? "")
    }

    XCTAssertEqual(board.scene.drawOrder.map(\.id), ["a"])
    XCTAssertTrue(board.hasStaged(second), "the refused commit dropped the second grant's staging")
    XCTAssertEqual(board.clickRecipient, first)
  }

  /// Catches a new run that inherits an ended run's ids, so its first add of an id the old scene
  /// held fails, and a new run whose first read blanks the pane. The ended run's scene stays,
  /// marked and taking no clicks. A read from the new run changes nothing. Its first commit
  /// replaces the whole scene, extent and layer order included.
  func testAnEndedRunsSceneIsReplacedWholeByTheNextRunsFirstCommit() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: 10) {
      try $0.add(box("a"), toLayer: "edges")
      try $0.add(box("b"), toLayer: "nodes")
      $0.setExtent(CanvasSize(width: 50, height: 50))
    }
    _ = try board.commit(first)

    board.grantEnded(first)

    XCTAssertTrue(board.showsEarlierRun)
    XCTAssertNil(board.clickRecipient, "an ended run's scene still takes clicks")

    let before = board.scene

    try board.admit(second)

    XCTAssertEqual(board.scene, before, "a read from the new run changed the scene")
    XCTAssertTrue(board.showsEarlierRun)

    try board.stage(second, bytes: 10) { try $0.add(box("a"), toLayer: "nodes") }
    _ = try board.commit(second)

    XCTAssertEqual(board.scene.drawOrder.map(\.id), ["a"])
    XCTAssertEqual(board.scene.layerOrder, ["nodes"])
    XCTAssertEqual(board.scene.extent, CanvasLimits.defaultExtent)
    XCTAssertFalse(board.showsEarlierRun)
    XCTAssertEqual(board.clickRecipient, second)
  }

  /// Catches staged changes that outlive their grant. A grant's end drops what it staged, and a
  /// later commit under it starts from the scene it owns.
  func testAGrantsEndDiscardsWhatItStaged() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: 10) { try $0.add(box("a"), toLayer: "nodes") }

    board.grantEnded(first)

    XCTAssertFalse(board.hasStaged(first))

    board.discardAllStaging()

    XCTAssertEqual(board.stagedBytes(of: first), 0)
  }

  /// Catches a staging bound that is not checked, cuts a command, or counts a refused command. The
  /// command that would pass the bound is refused whole by name, and the staging keeps what it had.
  func testStagedChangesPastTheStagingBoundAreRefusedByName() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: CanvasLimits.maxStagedBytes - 10) {
      try $0.add(box("a"), toLayer: "nodes")
    }

    XCTAssertThrowsError(try board.stage(first, bytes: 11) { try $0.add(box("b"), toLayer: "n") }) {
      let message = ($0 as? CanvasError)?.message ?? ""

      XCTAssertTrue(message.contains("\(CanvasLimits.maxStagedBytes) bytes"), message)
    }

    XCTAssertEqual(board.stagedBytes(of: first), CanvasLimits.maxStagedBytes - 10)
    XCTAssertEqual(board.stagedScene(of: first).shapeCount, 1)

    try board.stage(first, bytes: 10) { try $0.add(box("c"), toLayer: "nodes") }

    XCTAssertEqual(board.stagedBytes(of: first), CanvasLimits.maxStagedBytes)
  }

  /// Catches a command that fails part way and keeps the part that ran. The second add hits an id
  /// the staged scene holds, and the whole command stages nothing.
  func testACommandThatFailsPartWayStagesNothing() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: 10) { try $0.add(box("a"), toLayer: "nodes") }

    XCTAssertThrowsError(
      try board.stage(first, bytes: 20) {
        try $0.add(box("b"), toLayer: "nodes")
        try $0.add(box("a"), toLayer: "nodes")
      })

    XCTAssertEqual(board.stagedScene(of: first).drawOrder.map(\.id), ["a"])
    XCTAssertEqual(board.stagedBytes(of: first), 10)
  }

  /// Catches a staged clear that blanks the pane before the redraw lands, or a clear and a redraw
  /// that make two revisions. An add after the clear checks against the cleared staged scene, so a
  /// redrawn id is not refused.
  func testAStagedClearAndARedrawLandAsOneRevision() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: 10) { try $0.add(box("a"), toLayer: "nodes") }
    _ = try board.commit(first)

    try board.stage(first, bytes: 0, resetsStaging: true) { $0 = CanvasScene() }

    XCTAssertEqual(board.scene.shapeCount, 1, "the staged clear showed before the commit")

    try board.stage(first, bytes: 10) { try $0.add(box("a", x: 5), toLayer: "nodes") }

    XCTAssertEqual(try board.commit(first), 2)
    XCTAssertEqual(board.scene.shape("a")?.geometry, box("a", x: 5).geometry)
  }

  /// Catches a user's clear that a live program never hears of, one that keeps the program's
  /// staged changes, and one that cannot be undone. The program's next command fails once with an
  /// error that says the user cleared the canvas. Undo brings the scene back as a new revision.
  func testTheUsersClearReachesTheLiveProgramOnceAndCanBeUndone() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: 10) { try $0.add(box("a"), toLayer: "nodes") }
    _ = try board.commit(first)
    try board.stage(first, bytes: 10) { try $0.add(box("b"), toLayer: "nodes") }

    XCTAssertTrue(board.canClear)

    let before = board.clearByUser()

    XCTAssertEqual(board.scene.shapeCount, 0)
    XCTAssertEqual(board.revision, 2)
    XCTAssertFalse(board.hasStaged(first), "the clear kept the program's staged changes")

    XCTAssertThrowsError(try board.admit(first)) { error in
      let canvas = error as? CanvasError

      XCTAssertEqual(canvas?.kind, .refused)
      XCTAssertTrue(canvas?.message.contains("Clear Canvas") == true, canvas?.message ?? "")
    }

    XCTAssertNoThrow(try board.admit(first), "the program heard of the clear twice")

    _ = board.restore(before)

    XCTAssertEqual(board.scene.drawOrder.map(\.id), ["a"])
    XCTAssertEqual(board.revision, 3)
    XCTAssertEqual(board.clickRecipient, first)
  }

  /// Catches a commit that keeps a connector to a shape the commit removed, and a check that runs
  /// on each change instead of the scene the commit produces. Removing a shape and its connector in
  /// either order commits. A connector left behind is refused, and the error names both.
  func testAConnectorToAMissingShapeIsRefusedAndRemovingBothCommits() throws {
    var board = CanvasBoard<Grant>()

    try board.stage(first, bytes: 10) {
      try $0.add(box("a"), toLayer: "nodes")
      try $0.add(box("b", x: 50), toLayer: "nodes")
      try $0.add(connector("e", "a", "b"), toLayer: "edges")
    }
    _ = try board.commit(first)

    try board.stage(first, bytes: 10) { try $0.remove("b") }

    XCTAssertThrowsError(try board.commit(first)) {
      let message = ($0 as? CanvasError)?.message ?? ""

      XCTAssertTrue(message.contains("\"e\"") && message.contains("\"b\""), message)
    }

    XCTAssertEqual(board.scene.shapeCount, 3, "a refused commit changed the scene")

    try board.stage(first, bytes: 10) { try $0.remove("e") }

    XCTAssertNoThrow(try board.commit(first))
    XCTAssertEqual(board.scene.drawOrder.map(\.id), ["a"])
  }
}
