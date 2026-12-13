import AppKit
import AppletKit
import CanvasModel
import XCTest

@testable import CanvasApplet

/// Clicks back to the program: the `click` event, the `next-clicks` read, the bounded queue, who
/// gets clicks, and which gestures make one.
///
/// Every command goes through shared dispatch, and the timeouts run on a scheduler the test fires
/// by hand. These cannot prove that a real driver gets the event over the exec wire, or that a real
/// Janet script gets the reply. `CanvasWindowTests` and `CanvasScriptTests` prove those.
@MainActor
final class CanvasClickTests: XCTestCase {
  private func harness() -> CanvasHarness {
    let harness = CanvasHarness()

    addTeardownBlock { @MainActor in harness.close() }

    return harness
  }

  /// A clickable box at 10,10 sized 40 by 30, a clickable circle at 200,200, and a clickable
  /// connector between them, committed by `driver 1`.
  private func drawn() -> CanvasHarness {
    let canvas = harness()
    let clickable: [String: JSONValue] = ["clickable": .bool(true)]

    canvas.ok(
      "add",
      Draw.add(
        "nodes", Draw.rect("box", style: clickable),
        .object([
          "type": .string("circle"), "id": .string("dot"), "center": Draw.point(200, 200),
          "radius": .number(20), "style": .object(clickable),
        ])))
    canvas.ok(
      "add",
      [
        "layer": .string("edges"),
        "shapes": .array([
          .object([
            "type": .string("connector"), "id": .string("edge"), "from": .string("box"),
            "to": .string("dot"),
            "style": .object(
              clickable.merging(["stroke-width": .number(4)]) {
                $1
              }),
          ])
        ]),
      ])
    canvas.ok("commit")

    return canvas
  }

  /// The point of the view that shows a point of the scene.
  private func view(_ canvas: CanvasHarness, _ x: Double, _ y: Double) -> CGPoint {
    CGPoint(x: x, y: y).applying(canvas.applet.canvas.sceneTransform)
  }

  private func click(_ canvas: CanvasHarness, _ x: Double, _ y: Double) {
    canvas.applet.deliverClick(atViewPoint: view(canvas, x, y))
  }

  private func clicks(in reply: JSONValue?) -> [JSONValue] {
    guard case .array(let list)? = reply?["clicks"] else { return [] }
    return list
  }

  // MARK: The click event

  /// Catches a click event that is missing its scene position, its revision, or the id of the
  /// shape it hit, or one that does not fit its own declared schema, which the exec channel would
  /// drop. A click on a connector names the connector, and a click on no clickable shape has no
  /// shape. A sink that is not the owner hears nothing.
  func testAClickReachesTheOwnersDriverAsAnEventWithItsPositionRevisionAndShape() throws {
    let canvas = drawn()
    let sink = RecordingSink(grant: AppletCaller(grant: "driver 1"))

    canvas.applet.events.connect(sink)

    click(canvas, 30, 20)
    click(canvas, 120, 117)
    click(canvas, 500, 500)

    XCTAssertEqual(sink.events.map(\.name), ["click", "click", "click"])

    let declared = try XCTUnwrap(CanvasSchema.schema.event(named: "click"))

    for event in sink.events {
      guard case .object(let fields) = event.data else { return XCTFail("\(event.data)") }

      XCTAssertNoThrow(try declared.arguments.validate(fields, at: "the event"), "\(fields)")
    }

    let first = sink.events[0].data

    XCTAssertEqual(first["x"]?.numberValue ?? 0, 30, accuracy: 0.01)
    XCTAssertEqual(first["y"]?.numberValue ?? 0, 20, accuracy: 0.01)
    XCTAssertEqual(first["revision"], .number(1))
    XCTAssertEqual(first["shape"], .string("box"))
    XCTAssertEqual(sink.events[1].data["shape"], .string("edge"), "a connector click lost its id")
    XCTAssertNil(sink.events[2].data["shape"], "a click on nothing named a shape")
    XCTAssertEqual(sink.events[2].data["revision"], .number(1))

    let other = RecordingSink(grant: AppletCaller(grant: "driver 2"))

    canvas.applet.events.connect(other)
    click(canvas, 30, 20)

    XCTAssertTrue(other.events.isEmpty, "a driver that does not own the scene got its click")
  }

  /// Catches a click event the schema does not declare, or whose example does not fit it. A driver
  /// author copies the example.
  func testTheClickEventIsDeclaredAndItsExampleFitsIt() throws {
    let declared = try XCTUnwrap(CanvasSchema.schema.event(named: "click"))

    guard case .object(let example) = declared.example else { return XCTFail("no example") }

    XCTAssertNoThrow(try declared.arguments.validate(example, at: "the example"))
    XCTAssertEqual(declared.arguments.fields["shape"]?.isRequired, false)
  }

  // MARK: next-clicks

  /// Catches a `next-clicks` that cannot wait, that is not declared as one that may, or whose wait
  /// fails when the caller's read grant ends, though the canvas keeps nothing for reads.
  func testNextClicksIsDeclaredAsACommandThatMayWait() throws {
    let command = try XCTUnwrap(CanvasSchema.schema.command(named: "next-clicks"))

    XCTAssertTrue(command.mayWait)
    XCTAssertTrue(command.replyNeedsNoReadGrant)
    XCTAssertNil(command.permission)
  }

  /// Catches a wait that answers before any click, never answers, or answers twice. It holds until
  /// the click, then answers with it and the cursor past it, and its timer goes.
  func testNextClicksWaitsThenAnswersWithTheClick() {
    let canvas = drawn()
    let reply = canvas.begin("next-clicks", ["timeout-ms": .number(5000)])

    XCTAssertNil(reply.result, "the call answered with no click")
    XCTAssertEqual(canvas.waits.armed, [5])

    click(canvas, 30, 20)

    guard case .success(let value)? = reply.result else {
      return XCTFail("the click did not answer the call: \(String(describing: reply.result))")
    }

    XCTAssertEqual(clicks(in: value).map { $0["shape"] }, [.string("box")])
    XCTAssertEqual(value["cursor"], .number(1))
    XCTAssertEqual(value["dropped"], .number(0))
    XCTAssertTrue(canvas.waits.armed.isEmpty, "the answered call left its timer")
  }

  /// Catches clicks made between a commit and the program's first read that are lost. With no
  /// cursor the read starts from the oldest click the queue holds, and a cursor reads on from it.
  func testNextClicksWithNoCursorReadsFromTheFirstClick() {
    let canvas = drawn()

    click(canvas, 30, 20)
    click(canvas, 200, 200)

    let first = canvas.ok("next-clicks")

    XCTAssertEqual(clicks(in: first).map { $0["shape"] }, [.string("box"), .string("dot")])
    XCTAssertEqual(first["cursor"], .number(2))

    click(canvas, 500, 500)

    let next = canvas.ok("next-clicks", ["cursor": .number(2)])

    XCTAssertEqual(clicks(in: next).count, 1)
    XCTAssertEqual(next["cursor"], .number(3))
  }

  /// Catches a wait that never ends with no click, or that ends with a made-up one. The timeout
  /// answers it empty, with the cursor unchanged. A timeout of 0 answers at once.
  func testNextClicksTimesOutEmptyAndATimeoutOfZeroAnswersAtOnce() {
    let canvas = drawn()
    let reply = canvas.begin("next-clicks", ["timeout-ms": .number(2000)])

    XCTAssertNil(reply.result)

    canvas.waits.fireAll()

    guard case .success(let value)? = reply.result else { return XCTFail("the wait never ended") }

    XCTAssertTrue(clicks(in: value).isEmpty)
    XCTAssertEqual(value["cursor"], .number(0))

    let now = canvas.ok("next-clicks", ["timeout-ms": .number(0)])

    XCTAssertTrue(clicks(in: now).isEmpty)
    XCTAssertTrue(canvas.waits.armed.isEmpty, "a timeout of 0 waited")
  }

  /// Catches a cursor past the newest click that waits for clicks it can never name.
  func testACursorPastTheNewestClickIsABadArgument() {
    let canvas = drawn()

    click(canvas, 30, 20)

    let error = canvas.failure("next-clicks", ["cursor": .number(2)])

    XCTAssertEqual(error.code, .badArgument)
    XCTAssertTrue(error.message.contains("newest click"), error.message)
  }

  /// Catches a waiting call that outlives its run or its pane. The run's end fails it, and so does
  /// the pane's close. Nothing ran for either, so each is an error.
  func testAWaitingCallFailsWhenItsGrantEndsAndWhenThePaneCloses() {
    let canvas = drawn()
    let ended = canvas.begin("next-clicks")

    canvas.applet.grantDidEnd(AppletCaller(grant: "driver 1"))

    guard case .failure? = ended.result else { return XCTFail("the run's end left the wait") }

    XCTAssertEqual(canvas.applet.clicks.waitCount, 0)

    let other = drawnAgain(canvas, as: "driver 2")
    let closing = canvas.begin("next-clicks", as: other)

    XCTAssertNil(closing.result)

    canvas.applet.close()

    guard case .failure(let error)? = closing.result else {
      return XCTFail("the pane's close left the wait")
    }

    XCTAssertTrue(error.message.contains("closed"), error.message)
    XCTAssertTrue(canvas.waits.armed.isEmpty)
  }

  /// A new run draws and commits under `grant`, after the earlier owner ended.
  private func drawnAgain(_ canvas: CanvasHarness, as grant: String) -> String {
    canvas.ok("add", Draw.add("n", Draw.rect("box", style: ["clickable": .bool(true)])), as: grant)
    canvas.ok("commit", as: grant)

    return grant
  }

  /// Catches a revoke that leaves a waiting call standing, which ADR-11 forbids, or one that stops
  /// the revoked run's live scene from queuing its clicks. The wait fails naming the revoke, which
  /// is how the program hears of it, so its next read runs and finds the click made since.
  func testARevokeFailsAWaitingCallAndClicksStillQueueForTheLiveRun() {
    let canvas = drawn()
    let waiting = canvas.begin("next-clicks")

    canvas.applet.driverWasRevoked(AppletCaller(grant: "driver 1"))

    guard case .failure(let error)? = waiting.result else {
      return XCTFail("the revoke left the wait standing")
    }

    XCTAssertEqual(error.code, .refused)
    XCTAssertTrue(error.message.contains("revoked"), error.message)

    click(canvas, 30, 20)

    let next = canvas.ok("next-clicks")

    XCTAssertEqual(clicks(in: next).map { $0["shape"] }, [.string("box")])
  }

  // MARK: Who gets clicks

  /// Catches a click that reaches a program that does not own the scene. A second live program's
  /// read is refused and sees none of the owner's clicks, an ended run's scene takes no click, and
  /// a new run's first commit starts a queue of its own with nothing of the earlier run's in it.
  func testOnlyTheOwnerGetsClicks() {
    let canvas = drawn()

    click(canvas, 30, 20)

    let stranger = canvas.failure("next-clicks", as: "driver 2")

    XCTAssertEqual(stranger.code, .notOwned)

    let anonymous = canvas.applet.clicks.queue(of: AppletCaller(grant: "driver 2"))

    XCTAssertNil(anonymous, "a program that owns nothing has a queue")

    canvas.applet.grantDidEnd(AppletCaller(grant: "driver 1"))
    click(canvas, 30, 20)

    XCTAssertNil(canvas.applet.clicks.queue(of: AppletCaller(grant: "driver 1")))
    XCTAssertNil(canvas.applet.clicks.queue(of: AppletCaller(grant: "driver 2")))

    _ = drawnAgain(canvas, as: "driver 2")

    let fresh = canvas.ok("next-clicks", ["timeout-ms": .number(0)], as: "driver 2")

    XCTAssertTrue(clicks(in: fresh).isEmpty, "the new run read the earlier run's clicks")
    XCTAssertEqual(fresh["dropped"], .number(0))
  }

  /// Catches a `next-clicks` with no grant that reads anyone's clicks.
  func testNextClicksWithNoGrantIsRefused() {
    let canvas = drawn()
    var result: Result<JSONValue, AppletCommandError>?

    canvas.dispatcher.submit(
      AppletCommandSubmission(
        appletType: "canvas", schemaVersion: AppletSchemaVersion(0, 0), name: "next-clicks",
        arguments: .object([:])),
      to: canvas.applet, authority: { nil }, reply: { result = $0 })

    _ = canvas.begin("status")

    guard case .failure(let error)? = result else { return XCTFail("it read clicks") }

    XCTAssertEqual(error.code, .refused)
  }

  /// Catches a hub that keeps another program's queue once a new owner commits.
  ///
  /// It guards the hub's backstop, a state the board never produces: a new owner while another
  /// program still holds a queue.
  func testANewOwnerDropsEveryOtherQueueAndFailsItsWaits() throws {
    let hub = CanvasClickHub(scheduler: ManualCanvasWaits().scheduler)
    let first = AppletCaller(grant: "first")
    let second = AppletCaller(grant: "second")

    hub.owned(by: first)
    hub.record(CanvasClick(x: 1, y: 2, revision: 1, shape: nil), for: first)

    guard case .pending(let waiting) = try hub.read(first, cursor: 1, timeout: 1000) else {
      return XCTFail("the read did not wait")
    }

    var failure: AppletCommandError?

    hub.owned(by: second)

    XCTAssertNil(hub.queue(of: first))
    XCTAssertNotNil(hub.queue(of: second))
    XCTAssertTrue(waiting.isSettled, "the old owner's wait was left standing")
    XCTAssertEqual(hub.waitCount, 0)

    do {
      _ = try hub.read(first, cursor: 0, timeout: 0)
    } catch {
      failure = error
    }

    XCTAssertEqual(failure?.code, .notOwned)
  }

  // MARK: The bounded queue

  /// Catches a queue that grows past its bound, drops the newest clicks, or hides how many went.
  /// Past the bound the oldest goes, and a read from the caller's cursor counts what went after it.
  func testTheQueueDropsTheOldestAndCountsTheDropsFromTheCursor() {
    let canvas = drawn()
    let total = CanvasLimits.maxQueuedClicks + 6

    for index in 0..<total { click(canvas, 30, 10 + Double(index % 20)) }

    let reply = canvas.ok("next-clicks")

    XCTAssertEqual(clicks(in: reply).count, CanvasLimits.maxQueuedClicks)
    XCTAssertEqual(reply["dropped"], .number(6))
    XCTAssertEqual(reply["cursor"], .number(Double(total)))

    var queue = CanvasClickQueue(capacity: 4)

    for index in 1...10 {
      queue.append(CanvasClick(x: Double(index), y: 0, revision: 1, shape: nil))
    }

    XCTAssertEqual(queue.count, 4)
    XCTAssertEqual(queue.oldest, 7)
    XCTAssertEqual(queue.dropped(after: 0), 6)
    XCTAssertEqual(queue.dropped(after: 5), 1)
    XCTAssertEqual(queue.dropped(after: 6), 0)
    XCTAssertEqual(queue.read(after: 0).clicks.map(\.x), [7, 8, 9, 10])
    XCTAssertEqual(queue.read(after: 8).clicks.map(\.x), [9, 10])
    XCTAssertTrue(queue.read(after: 10).clicks.isEmpty)
    XCTAssertEqual(queue.read(after: 10).cursor, 10)
  }

  /// Catches a reply that carries more clicks than its bound. It stops at the bound, and its cursor
  /// reads on from the last click it carries.
  func testAReplyHoldsAtMostTheReplyBound() {
    var queue = CanvasClickQueue(capacity: 10)

    for index in 1...10 {
      queue.append(CanvasClick(x: Double(index), y: 0, revision: 1, shape: nil))
    }

    let read = queue.read(after: 0, max: 3)

    XCTAssertEqual(read.clicks.map(\.x), [1, 2, 3])
    XCTAssertEqual(read.cursor, 3)
    XCTAssertEqual(queue.read(after: read.cursor, max: 3).clicks.map(\.x), [4, 5, 6])
    XCTAssertLessThanOrEqual(CanvasLimits.maxClicksPerReply, CanvasLimits.maxQueuedClicks)
  }

  // MARK: Gestures

  private func mouse(
    _ view: NSView, _ type: NSEvent.EventType, _ point: CGPoint,
    modifiers: NSEvent.ModifierFlags = []
  ) throws -> NSEvent {
    let window = try XCTUnwrap(view.window)

    return try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: view.convert(point, to: nil), modifierFlags: modifiers,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1))
  }

  private func queued(_ canvas: CanvasHarness) -> Int {
    canvas.applet.clicks.queue(of: AppletCaller(grant: "driver 1"))?.count ?? 0
  }

  /// Catches a drag that sends a click as well as panning, a click with a tremor that is lost, a
  /// tremor that pans, and a Control-click, the context-menu gesture, that sends a click.
  func testADragSendsNoClickAndAPressWithinTheSlopDoes() throws {
    let canvas = drawn()
    let view = canvas.applet.canvas
    let start = self.view(canvas, 30, 20)
    let far = CGPoint(x: start.x + 40, y: start.y + 10)
    let jitter = CGPoint(x: start.x + 2, y: start.y + 1)

    view.mouseDown(with: try mouse(view, .leftMouseDown, start))
    view.mouseDragged(with: try mouse(view, .leftMouseDragged, far))
    view.mouseUp(with: try mouse(view, .leftMouseUp, far))

    XCTAssertEqual(view.viewport.pan, CGPoint(x: 40, y: 10))
    XCTAssertEqual(queued(canvas), 0, "a drag sent a click")

    view.fitToPane()
    view.mouseDown(with: try mouse(view, .leftMouseDown, start))
    view.mouseDragged(with: try mouse(view, .leftMouseDragged, jitter))
    view.mouseUp(with: try mouse(view, .leftMouseUp, jitter))

    XCTAssertEqual(view.viewport.pan, .zero, "a tremor under the slop panned")
    XCTAssertEqual(queued(canvas), 1, "a click with a tremor under the slop was lost")
    XCTAssertEqual(
      canvas.applet.clicks.queue(of: AppletCaller(grant: "driver 1"))?.read(after: 0)
        .clicks.first?.shape, "box")

    view.mouseDown(with: try mouse(view, .leftMouseDown, start, modifiers: .control))
    view.mouseUp(with: try mouse(view, .leftMouseUp, start, modifiers: .control))

    XCTAssertEqual(queued(canvas), 1, "a Control-click sent a click")
  }

  /// Catches a wheel or an arrow key that sends a click. Each moves the view, and the queue stays
  /// empty.
  func testTheWheelAndTheArrowKeysSendNoClick() throws {
    let canvas = drawn()
    let view = canvas.applet.canvas
    let window = try XCTUnwrap(view.window)
    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 20, wheel2: 0,
        wheel3: 0))

    view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))

    XCTAssertNotEqual(view.viewport.zoom, 1)

    let arrow = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil,
        characters: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
        charactersIgnoringModifiers: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
        isARepeat: false, keyCode: 123))

    view.keyDown(with: arrow)

    XCTAssertNotEqual(view.viewport.pan, .zero, "the arrow did not pan")
    XCTAssertEqual(queued(canvas), 0, "the wheel or an arrow sent a click")
  }
}

/// An event sink that keeps what it gets, with the command grant a driver's channel would name.
@MainActor
private final class RecordingSink: AppletEventSink {
  let grant: AppletCaller
  var events: [(name: String, data: JSONValue)] = []

  init(grant: AppletCaller) {
    self.grant = grant
  }

  var commandGrant: AppletCaller? { grant }

  func deliver(event name: String, data: JSONValue) {
    events.append((name, data))
  }

  func outletClosed() {}
}
