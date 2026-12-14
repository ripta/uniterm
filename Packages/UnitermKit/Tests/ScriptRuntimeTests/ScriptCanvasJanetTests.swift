import CJanet
import CanvasApplet
import CanvasModel
import Foundation
import ScriptWire
import XCTest

/// `uniterm/canvas`'s diagram helpers, run in the real shim against a stand-in canvas that keeps a
/// staged and a committed scene. The stand-in refuses what the canvas refuses where it matters
/// here: an id the staged scene holds, a change to an id it lacks, a remove that lists an id twice,
/// a connector whose end is missing or is a connector, a connector with more waypoints than the
/// schema takes, and staging past a bound. A command after a user's clear fails once, as the
/// canvas's does. It is one scene, whatever pane a command names.
///
/// They prove what the module sends, in what commands and commits, and how it recovers. They cannot
/// prove what the real canvas draws, which `CanvasScriptTests` proves end to end.
///
/// The stand-in's types are internal, so `CanvasLayoutCostTests` drives the same stand-in.
final class ScriptCanvasJanetTests: XCTestCase {
  enum Reply {
    case value(ScriptValue)
    case failure(ScriptFailureKind, String)
    case interrupted
  }

  /// One command as it arrived: its name, its arguments as JSON, and their size in bytes.
  struct Sent {
    let command: String
    let arguments: [String: Any]
    let json: String

    var bytes: Int { json.utf8.count }
    var shapes: [[String: Any]] { arguments["shapes"] as? [[String: Any]] ?? [] }
    var ids: [String] { arguments["ids"] as? [String] ?? [] }
  }

  struct Placed {
    let layer: String
    var shape: [String: Any]

    var id: String { shape["id"] as? String ?? "" }
  }

  final class Canvas {
    var sent: [Sent] = []
    var committed: [Placed] = []
    var staged: [Placed]?
    var stagedBytes = 0
    var revision = 0
    var noticePending = false
    var maxStagedBytes = Int.max

    /// Units added to each side of every box `bounds` answers, so a test can tell sizes read from
    /// `bounds` from sizes the module could have worked out itself.
    var boundsInflation = 0.0

    /// What a script sent with the stand-in's own `report` command, in order.
    var reports: [[String: Any]] = []

    /// A failure to answer the next command of this name with, once.
    var refuseNext: (command: String, kind: ScriptFailureKind, message: String)?

    /// A command to answer as an interrupted call, once, as a Ctrl-C during it would.
    var interruptNext: String?

    var commands: [String] { sent.map(\.command) }

    func perform(_ command: String, _ json: String) -> Reply {
      let arguments =
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]

      sent.append(Sent(command: command, arguments: arguments, json: json))

      if command == "report" {
        reports.append(arguments)

        return .value(.record([:]))
      }

      if command == "user-clear" {
        committed = []
        staged = nil
        stagedBytes = 0
        noticePending = true

        return .value(.record([:]))
      }

      if command == "arm-commit-refusal" {
        refuseNext = ("commit", .refused, "the canvas belongs to another program")

        return .value(.record([:]))
      }

      if command == "arm-interrupt" {
        interruptNext = arguments["command"] as? String

        return .value(.record([:]))
      }

      if interruptNext == command {
        interruptNext = nil

        return .interrupted
      }

      if noticePending {
        noticePending = false
        staged = nil
        stagedBytes = 0

        return .failure(.refused, "the user cleared the canvas with Clear Canvas")
      }

      if let refusal = refuseNext, refusal.command == command {
        refuseNext = nil

        return .failure(refusal.kind, refusal.message)
      }

      var scene = staged ?? committed

      switch command {
      case "clear":
        staged = []
        stagedBytes = 0

        return .value(.record(["staged-bytes": .integer(0)]))

      case "add":
        let layer = arguments["layer"] as? String ?? ""

        for shape in Sent(command: command, arguments: arguments, json: "").shapes {
          let id = shape["id"] as? String ?? ""

          if scene.contains(where: { $0.id == id }) {
            return .failure(.badArgument, "the staged scene already holds the id \"\(id)\"")
          }

          if let refusal = Self.waypointRefusal(shape) { return refusal }

          scene.append(Placed(layer: layer, shape: shape))
        }

      case "update":
        for shape in Sent(command: command, arguments: arguments, json: "").shapes {
          let id = shape["id"] as? String ?? ""

          guard let index = scene.firstIndex(where: { $0.id == id }) else {
            return .failure(.badArgument, "the staged scene holds no id \"\(id)\"")
          }

          if let refusal = Self.waypointRefusal(shape) { return refusal }

          scene[index].shape = shape
        }

      case "remove":
        let ids = arguments["ids"] as? [String] ?? []

        guard Set(ids).count == ids.count else {
          return .failure(.badArgument, "the remove lists an id twice")
        }

        for id in ids {
          guard let index = scene.firstIndex(where: { $0.id == id }) else {
            return .failure(.badArgument, "the staged scene holds no id \"\(id)\"")
          }

          scene.remove(at: index)
        }

      case "set-extent", "set-background", "set-layer-order":
        break

      case "commit":
        for placed in scene where placed.shape["type"] as? String == "connector" {
          for end in ["from", "to"] {
            let target = placed.shape[end] as? String ?? ""

            guard let joined = scene.first(where: { $0.id == target }) else {
              return .failure(
                .badArgument, "the connector \"\(placed.id)\" names \"\(target)\", which is missing"
              )
            }

            if joined.shape["type"] as? String == "connector" {
              return .failure(.badArgument, "the connector \"\(placed.id)\" names a connector")
            }
          }
        }

        committed = scene
        staged = nil
        stagedBytes = 0
        revision += 1

        return .value(
          .record([
            "revision": .integer(UInt64(revision)), "shapes": .integer(UInt64(scene.count)),
          ]))

      case "bounds":
        let ids = arguments["ids"] as? [String] ?? []
        var boxes: [ScriptValue] = []

        guard !ids.isEmpty, ids.count <= 1024 else {
          return .failure(.badArgument, "a bounds read takes from 1 to 1024 ids")
        }

        for id in ids {
          guard let placed = scene.first(where: { $0.id == id }) else {
            return .failure(.badArgument, "the scene holds no id \"\(id)\"")
          }

          let box = Self.box(of: placed.shape).insetBy(dx: -boundsInflation, dy: -boundsInflation)

          boxes.append(
            .record([
              "id": .string(id), "x": .number(box.minX), "y": .number(box.minY),
              "width": .number(box.width), "height": .number(box.height),
            ]))
        }

        return .value(.record(["bounds": .array(boxes)]))

      default:
        return .failure(.badArgument, "the canvas has no command \"\(command)\"")
      }

      guard stagedBytes + json.utf8.count <= maxStagedBytes else {
        return .failure(
          .badArgument,
          "the changes staged and not committed would be \(stagedBytes + json.utf8.count) bytes, "
            + "and the most a program may stage is \(maxStagedBytes) bytes")
      }

      stagedBytes += json.utf8.count
      staged = scene

      return .value(.record(["staged-bytes": .integer(UInt64(stagedBytes))]))
    }

    /// The commands sent since the `index`th.
    func commands(since index: Int) -> [String] { Array(commands.dropFirst(index)) }

    /// The canvas schema's refusal of a connector with more waypoints than it takes.
    static func waypointRefusal(_ shape: [String: Any]) -> Reply? {
      let count = (shape["waypoints"] as? [Any])?.count ?? 0

      guard count > CanvasSchema.maxWaypoints else { return nil }

      return .failure(
        .badArgument,
        "the connector \"\(shape["id"] as? String ?? "")\" has \(count) waypoints, and a "
          + "connector takes at most \(CanvasSchema.maxWaypoints)")
    }

    /// A shape's box, as the stand-in measures it. A fitted label is 7 units a character wide and
    /// 14 tall, plus its padding, 4 unless given, on each side. A fitted circle or ellipse passes
    /// through the padded box's corners, as the canvas's do, so its size is seldom whole.
    static func box(of shape: [String: Any]) -> CGRect {
      let label = shape["label"] as? [String: Any]
      let padding = label?["padding"] as? Double ?? 4
      let text = label?["text"] as? String ?? ""
      let fitted = label?["fit"] as? Bool ?? false
      let width = Double(text.count) * 7 + padding * 2
      let height = 14 + padding * 2

      func point(_ key: String) -> CGPoint {
        let value = shape[key] as? [String: Double] ?? [:]

        return CGPoint(x: value["x"] ?? 0, y: value["y"] ?? 0)
      }

      switch shape["type"] as? String {
      case "rect":
        let size = shape["size"] as? [String: Double]

        return CGRect(
          origin: point("origin"),
          size: CGSize(
            width: fitted ? width : size?["width"] ?? 0,
            height: fitted ? height : size?["height"] ?? 0))

      case "circle":
        let radius =
          fitted
          ? ((width / 2) * (width / 2) + (height / 2) * (height / 2)).squareRoot()
          : shape["radius"] as? Double ?? 0
        let center = point("center")

        return CGRect(
          x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

      case "ellipse":
        let radiusX = fitted ? width / 2.0.squareRoot() : shape["radius-x"] as? Double ?? 0
        let radiusY = fitted ? height / 2.0.squareRoot() : shape["radius-y"] as? Double ?? 0
        let center = point("center")

        return CGRect(
          x: center.x - radiusX, y: center.y - radiusY, width: radiusX * 2, height: radiusY * 2)

      default:
        return .zero
      }
    }

    /// Each committed node's box, by id.
    var nodeBoxes: [String: CGRect] {
      var boxes: [String: CGRect] = [:]

      for placed in committed where placed.shape["type"] as? String != "connector" {
        boxes[placed.id] = Self.box(of: placed.shape)
      }

      return boxes
    }

    /// Each committed connector as its ends and the points it passes: its first node's center,
    /// its waypoints, and its last node's center. The part inside an end node is that node's own,
    /// so these lines cross another node exactly when the connector the canvas draws does.
    var connectorLines: [(id: String, from: String, to: String, points: [CGPoint])] {
      let boxes = nodeBoxes

      return committed.compactMap { placed in
        guard placed.shape["type"] as? String == "connector",
          let from = placed.shape["from"] as? String, let to = placed.shape["to"] as? String,
          let start = boxes[from], let end = boxes[to]
        else { return nil }

        let waypoints = (placed.shape["waypoints"] as? [[String: Double]] ?? []).map {
          CGPoint(x: $0["x"] ?? 0, y: $0["y"] ?? 0)
        }

        return (
          placed.id, from, to,
          [CGPoint(x: start.midX, y: start.midY)] + waypoints
            + [CGPoint(x: end.midX, y: end.midY)]
        )
      }
    }
  }

  final class Host {
    let canvas = Canvas()

    /// The time spent in the stand-in, so a cost measurement can leave it out.
    var standInSeconds = 0.0
  }

  static let callback:
    @convention(c) (
      UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int,
      UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, UnsafeMutablePointer<Int>?,
      UnsafeMutablePointer<CChar>?, Int
    ) -> Int32 = { userdata, request, length, reply, replyLength, error, capacity in
      guard let userdata, let request, let reply, let replyLength else { return 1 }

      let host = Unmanaged<Host>.fromOpaque(userdata).takeUnretainedValue()
      let started = DispatchTime.now().uptimeNanoseconds

      defer {
        host.standInSeconds += Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
      }
      var reader = ByteReader(Data(UnsafeBufferPointer(start: request, count: length)))

      guard let call = try? ScriptCall.decode(from: &reader),
        case .sendCommand(_, let type, _, let command, let arguments) = call, type == "canvas"
      else { return 1 }

      switch host.canvas.perform(command, arguments) {
      case .interrupted:
        return Int32(UNITERM_JANET_CALL_INTERRUPTED)

      case .failure(let kind, let text):
        if let error, capacity > 0 { _ = strlcpy(error, text, capacity) }

        return Int32(UNITERM_JANET_APP_FAILURE_BASE) + Int32(kind.rawValue)

      case .value(let value):
        guard let bytes = try? value.encoded(), let memory = malloc(bytes.count) else { return 1 }

        bytes.copyBytes(to: memory.assumingMemoryBound(to: UInt8.self), count: bytes.count)
        reply.pointee = memory.assumingMemoryBound(to: UInt8.self)
        replyLength.pointee = bytes.count

        return 0
      }
    }

  private func run(_ script: String, host: Host) -> (status: uniterm_script_status, text: String) {
    Self.runScript(script, host: host)
  }

  /// Runs `script` in the shim under the default sandbox, after importing `uniterm` and
  /// `uniterm/canvas`, against `host`'s stand-in canvas.
  static func runScript(_ script: String, host: Host) -> (
    status: uniterm_script_status, text: String
  ) {
    var failure = uniterm_script_failure()
    let source = Array(("(import uniterm)\n(import uniterm/canvas)\n" + script).utf8)

    let status = withExtendedLifetime(host) {
      var shim = uniterm_host(
        userdata: Unmanaged.passUnretained(host).toOpaque(), post_status: nil,
        call: Self.callback)

      return source.withUnsafeBufferPointer {
        uniterm_janet_run(
          &shim, "canvas-test", $0.baseAddress, $0.count, uniterm_janet_default_sandbox, nil, 0,
          &failure)
      }
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return (status, text)
  }

  private func assertRuns(
    _ script: String, host: Host, file: StaticString = #filePath, line: UInt = #line
  ) {
    let outcome = run(script, host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text, file: file, line: line)
  }

  /// Runs `entry` of a package of in-memory files, the way a controller's Janet entry runs.
  private func runPackage(
    _ files: [String: String], entry: String, host: Host
  ) -> (status: uniterm_script_status, text: String) {
    var failure = uniterm_script_failure()
    let paths = files.keys.sorted()
    let sources = paths.map { Array(files[$0]!.utf8) }
    let names = paths.map { strdup($0)! }

    defer {
      for name in names { free(name) }
    }

    let buffers = sources.map { source -> UnsafeMutablePointer<UInt8> in
      let memory = UnsafeMutablePointer<UInt8>.allocate(capacity: max(source.count, 1))

      memory.initialize(from: source, count: source.count)

      return memory
    }

    defer {
      for buffer in buffers { buffer.deallocate() }
    }

    let namePointers: [UnsafePointer<CChar>?] = names.map { UnsafePointer<CChar>($0) }
    let bufferPointers: [UnsafePointer<UInt8>?] = buffers.map { UnsafePointer<UInt8>($0) }
    let lengths = sources.map(\.count)

    let status = withExtendedLifetime(host) {
      var shim = uniterm_host(
        userdata: Unmanaged.passUnretained(host).toOpaque(), post_status: nil,
        call: Self.callback)

      return namePointers.withUnsafeBufferPointer { names in
        bufferPointers.withUnsafeBufferPointer { buffers in
          lengths.withUnsafeBufferPointer { lengths in
            var package = uniterm_package(
              names: names.baseAddress, sources: buffers.baseAddress,
              lengths: lengths.baseAddress, count: paths.count)

            return uniterm_janet_run_package(
              &shim, entry, &package, uniterm_janet_default_sandbox, nil, 0, &failure)
          }
        }
      }
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return (status, text)
  }

  private static let redraw = ["clear", "set-extent", "set-layer-order"]

  // MARK: Ids

  /// Catches a node call that returns no id, sends more than one commit, or draws a shape the
  /// canvas would read differently. The first call redraws the pane whole, and the next sends only
  /// its own shape.
  func testANodeReturnsItsIdAndCommitsOnce() throws {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "Start" :at [10 20] :padding 6))
      (assert (string/has-prefix? "~n" a) a)
      (assert (= (canvas/revision d) 1))
      (def b (canvas/node d nil :at [100 20] :size [40 30] :shape :ellipse))
      (assert (= (canvas/revision d) 2))
      (assert (not= a b))
      """, host: host)

    let canvas = host.canvas

    XCTAssertEqual(canvas.commands, Self.redraw + ["add", "commit", "add", "commit"])

    let first = try XCTUnwrap(canvas.sent[3].shapes.first)

    XCTAssertEqual(canvas.sent[3].arguments["layer"] as? String, "nodes")
    XCTAssertEqual(first["type"] as? String, "rect")
    XCTAssertEqual(first["origin"] as? [String: Double], ["x": 10, "y": 20])
    XCTAssertEqual(
      first["label"] as? NSDictionary, ["text": "Start", "padding": 6, "fit": true] as NSDictionary)

    let second = try XCTUnwrap(canvas.sent[5].shapes.first)

    XCTAssertEqual(canvas.sent[5].shapes.count, 1)
    XCTAssertEqual(second["type"] as? String, "ellipse")
    XCTAssertEqual(second["radius-x"] as? Double, 20)
    XCTAssertEqual(second["radius-y"] as? Double, 15)
    XCTAssertNil(second["label"])
    XCTAssertEqual(canvas.committed.count, 2)
  }

  /// Catches an import of the canvas module that fails from a controller package, whose loader
  /// resolves only the bundled modules and the package's own files, and a packaged file that
  /// stands in for the module. The bundled module draws, and the shadow file never runs.
  func testTheCanvasModuleResolvesFromAPackageAndAPackagedFileCannotShadowIt() {
    let host = Host()

    let outcome = runPackage(
      [
        "main.janet": """
        (import uniterm/canvas)
        (def d (canvas/diagram "pane-1"))
        (canvas/node d "A")
        """,
        "uniterm/canvas.janet": """
        (error "the packaged shadow ran")
        """,
      ], entry: "main.janet", host: host)

    XCTAssertEqual(outcome.status, UNITERM_SCRIPT_OK, outcome.text)
    XCTAssertEqual(host.canvas.commands.last, "commit")
    XCTAssertEqual(host.canvas.revision, 1)
  }

  /// Catches ids that collide. Generated ids carry the reserved prefix and never repeat, across
  /// diagrams and panes, and an id a script writes that starts with the prefix is refused by name
  /// before anything is sent.
  func testGeneratedIdsNeverRepeatAndAHandWrittenReservedIdIsRefused() {
    let host = Host()

    assertRuns(
      """
      (def one (canvas/diagram "pane-1"))
      (def a (canvas/node one "a"))
      (def c (canvas/node one "c"))
      (def e (canvas/connect one a c))
      (def two (canvas/diagram "pane-2"))
      (def b (canvas/node two "b"))
      (assert (= 4 (length (distinct [a b c e]))))
      (each id [a b c] (assert (string/has-prefix? "~n" id) id))
      (assert (string/has-prefix? "~e" e) e)

      (def sent (canvas/revision one))
      (each attempt [|(canvas/connect one a "~box")
                     |(canvas/move-node one "~n999" 1 2)
                     |(canvas/remove-node one b)]
        (def [ok err] (protect (attempt)))
        (assert (not ok))
        (assert (= (err :kind) :bad-argument) (string (err :kind)))
        (assert (string/find "starts with ~" (err :message)) (err :message)))
      (assert (= sent (canvas/revision one)))
      """, host: host)

    XCTAssertEqual(host.canvas.commands.filter { $0 == "commit" }.count, 4)
    XCTAssertEqual(host.canvas.commands.last, "commit")
  }

  // MARK: Connectors

  /// Catches a connector without its arrowhead or its ends, and a move that sends the connector
  /// again. Moving a node sends one update of that node alone, and the canvas reroutes the edge.
  func testConnectNamesBothIdsAndAMoveSendsOnlyTheNode() throws {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (def b (canvas/node d "B" :at [100 0]))
      (def e (canvas/connect d a b :label "go"))
      (assert (= (canvas/move-node d a 50 60) a))
      (assert (= (canvas/revision d) 4))
      """, host: host)

    let canvas = host.canvas
    let connect = canvas.sent[canvas.sent.count - 4]
    let edge = try XCTUnwrap(connect.shapes.first)

    XCTAssertEqual(connect.command, "add")
    XCTAssertEqual(connect.arguments["layer"] as? String, "edges")
    XCTAssertEqual(edge["type"] as? String, "connector")
    XCTAssertEqual(edge["from"] as? String, "~n1")
    XCTAssertEqual(edge["to"] as? String, "~n2")
    XCTAssertEqual(edge["end-marker"] as? String, "arrow")
    XCTAssertEqual(edge["label"] as? [String: String], ["text": "go"])

    XCTAssertEqual(canvas.commands.suffix(2), ["update", "commit"])

    let update = canvas.sent[canvas.sent.count - 2]

    XCTAssertEqual(update.shapes.map { $0["id"] as? String }, ["~n1"])
    XCTAssertEqual(update.shapes.first?["origin"] as? [String: Double], ["x": 50, "y": 60])
  }

  /// Catches a module that refuses an end it did not make, or lets a connector end at a connector.
  /// A shape added by hand is a fine end. A connector as an end is refused by name, and nothing is
  /// sent for it.
  func testAHandWrittenEndIsAllowedAndAConnectorEndIsRefused() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (uniterm/send-command "pane-1" :canvas [0 0] :add
        {:layer "hand" :shapes [{:type "rect" :id "box" :origin {:x 0 :y 0}
                                 :size {:width 10 :height 10}}]})
      (uniterm/send-command "pane-1" :canvas [0 0] :commit {})
      (def e (canvas/connect d a "box"))
      (def before (canvas/revision d))
      (def [ok err] (protect (canvas/connect d a e)))
      (assert (not ok))
      (assert (= (err :kind) :bad-argument))
      (assert (string/find e (err :message)) (err :message))
      (assert (= before (canvas/revision d)))
      """, host: host)

    XCTAssertEqual(host.canvas.commands.suffix(2), ["add", "commit"])
    XCTAssertEqual(host.canvas.committed.map(\.id), ["~n1", "box", "~e2"])
  }

  /// Catches a redraw that would fail on every call. A redraw clears the canvas, so a connector to
  /// a shape added by hand cannot be redrawn. It is refused by name before anything is sent, and
  /// disconnecting it lets the next call redraw.
  func testARedrawRefusesAConnectorToAHandWrittenShapeUntilItIsDisconnected() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (uniterm/send-command "pane-1" :canvas [0 0] :add
        {:layer "hand" :shapes [{:type "rect" :id "box" :origin {:x 0 :y 0}
                                 :size {:width 10 :height 10}}]})
      (uniterm/send-command "pane-1" :canvas [0 0] :commit {})
      (def e (canvas/connect d a "box"))
      (uniterm/send-command "pane-1" :canvas [0 0] :user-clear {})
      (def [ok err] (protect (canvas/node d "B")))
      (assert (= (err :kind) :refused) (string (err :kind)))
      (def [ok2 err2] (protect (canvas/node d "B")))
      (assert (not ok2))
      (assert (string/find (string "connector " e " joins box") (err2 :message)) (err2 :message))
      (canvas/disconnect d e)
      """, host: host)

    XCTAssertEqual(host.canvas.committed.map(\.id), ["~n1"])
  }

  // MARK: Removal

  /// Catches a removal that leaves a connector behind, which the canvas would refuse, or one that
  /// lists an id twice, which it also refuses. A node with two edges and a loop to itself goes with
  /// all three in one remove and one commit.
  func testRemoveNodeRemovesItsConnectorsInOneCommit() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (def b (canvas/node d "B"))
      (def c (canvas/node d "C"))
      (def out (canvas/connect d a b))
      (def in (canvas/connect d c a))
      (def loop (canvas/connect d a a))
      (def keep (canvas/connect d b c))
      (def before (canvas/revision d))
      (assert (nil? (canvas/remove-node d a)))
      (assert (= (canvas/revision d) (+ before 1)))
      """, host: host)

    let canvas = host.canvas

    XCTAssertEqual(canvas.commands.suffix(2), ["remove", "commit"])
    XCTAssertEqual(Set(canvas.sent[canvas.sent.count - 2].ids), ["~n1", "~e4", "~e5", "~e6"])
    XCTAssertEqual(canvas.sent[canvas.sent.count - 2].ids.count, 4)
    XCTAssertEqual(canvas.committed.map(\.id), ["~n2", "~n3", "~e7"])
  }

  // MARK: One revision per call

  /// Catches a batch or a graph that commits more than once, or a batch that raises and sends
  /// part of its changes. A batch that raises sends nothing, and the next call sends only its own
  /// shape, since the model went back to how it was.
  func testABatchAndAGraphCommitOnceAndARaisingBatchSendsNothing() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def ids
        (canvas/batch d (fn []
                          (def x (canvas/node d "x"))
                          (def y (canvas/node d "y"))
                          (canvas/move-node d x 5 5)
                          [x y (canvas/connect d x y)])))
      (assert (= (canvas/revision d) 1))
      (def g (canvas/graph d [{:key :p :label "P"} {:key :q :label "Q" :at [50 0]}]
                             [[:p :q] [:q (ids 0) {:end-marker :dot}]]))
      (assert (= (canvas/revision d) 2))
      (assert (= 2 (length (g :edges))))
      (assert (string/has-prefix? "~n" ((g :nodes) :p)))

      (def [ok err]
        (protect (canvas/batch d (fn [] (canvas/node d "lost") (canvas/remove-node d (ids 0))
                                   (error "stop")))))
      (assert (not ok))
      (assert (= err "stop"))
      (assert (= (canvas/revision d) 2))
      (canvas/node d "after")
      """, host: host)

    let canvas = host.canvas

    XCTAssertEqual(
      canvas.commands,
      Self.redraw + ["add", "add", "commit", "add", "add", "commit", "add", "commit"])
    XCTAssertEqual(canvas.sent[3].shapes.count, 2, "the batch's nodes in one add")
    XCTAssertEqual(canvas.sent[3].shapes.first?["origin"] as? [String: Double], ["x": 5, "y": 5])

    let after = canvas.sent[canvas.sent.count - 2].shapes

    XCTAssertEqual(after.map { ($0["label"] as? [String: Any])?["text"] as? String }, ["after"])
    XCTAssertTrue(canvas.committed.contains { $0.id == "~n1" }, "the raising batch removed nothing")
  }

  /// Catches a batch that adds and removes one node and sends either. Only the net change goes.
  func testABatchSendsTheNetChange() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/node d "kept")
      (canvas/batch d (fn [] (canvas/remove-node d (canvas/node d "gone"))))
      (assert (= (canvas/revision d) 2))
      """, host: host)

    XCTAssertEqual(host.canvas.commands.suffix(1), ["commit"])
    XCTAssertEqual(host.canvas.commands.filter { $0 == "add" }.count, 1)
    XCTAssertFalse(host.canvas.commands.contains("remove"))
  }

  // MARK: Redraw

  /// Catches a redraw that repeats an id, which the canvas refuses, and an old handle that still
  /// draws. Drawing the same form twice on one pane clears first and draws the second drawing
  /// whole, and the first diagram raises `:superseded`.
  func testASecondDiagramRedrawsFromAClearAndSupersedesTheFirst() {
    let host = Host()

    assertRuns(
      """
      (defn draw []
        (def d (canvas/diagram "pane-1" :width 400 :height 300 :background "#ffffff"))
        (canvas/graph d [{:key :a :label "A"} {:key :b :label "B" :at [100 0]}] [[:a :b]])
        d)
      (def earlier (draw))
      (def later (draw))
      (assert (= (canvas/revision later) 2))
      (def [ok err] (protect (canvas/node earlier "late")))
      (assert (not ok))
      (assert (= (err :kind) :superseded) (string (err :kind)))
      """, host: host)

    let canvas = host.canvas
    let drawing = [
      "clear", "set-extent", "set-background", "set-layer-order", "add", "add", "commit",
    ]

    XCTAssertEqual(canvas.commands, drawing + drawing)
    XCTAssertEqual(canvas.sent[1].arguments as NSDictionary, ["width": 400, "height": 300])
    XCTAssertEqual(canvas.sent[3].arguments["layers"] as? [String], ["edges", "nodes"])
    XCTAssertEqual(canvas.committed.map(\.id), ["~n4", "~n5", "~e6"])
  }

  /// Catches a failed call that leaves the diagram believing the canvas holds its change. The
  /// error is raised as it came, and the next call redraws whole without the failed change.
  func testAFailedCommitRaisesAsItCameAndTheNextCallRedraws() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (uniterm/send-command "pane-1" :canvas [0 0] :arm-commit-refusal {})
      (def [ok err] (protect (canvas/node d "B")))
      (assert (not ok))
      (assert (= (err :kind) :refused) (string (err :kind)))
      (assert (= (err :message) "the canvas belongs to another program") (err :message))
      (canvas/node d "C")
      (assert (= (canvas/revision d) 2))
      """, host: host)

    let canvas = host.canvas

    XCTAssertEqual(canvas.commands(since: 6), ["add", "commit"] + Self.redraw + ["add", "commit"])
    XCTAssertEqual(canvas.committed.map(\.id), ["~n1", "~n3"])
  }

  /// Catches a user's clear that leaves the diagram stuck. The next call fails once with the
  /// canvas's error, and the call after redraws every node the model holds. A read that hears the
  /// clear counts too, since it swallows the canvas's one notice.
  func testAUserClearRaisesOnceAndTheNextCallRedrawsEverything() {
    for viaRead in [false, true] {
      let host = Host()
      let hearing =
        viaRead
        ? "(def [ok err] (protect (canvas/box d a)))"
        : "(def [ok err] (protect (canvas/node d \"C\")))"

      assertRuns(
        """
        (def d (canvas/diagram "pane-1"))
        (def a (canvas/node d "A"))
        (def b (canvas/node d "B"))
        (uniterm/send-command "pane-1" :canvas [0 0] :user-clear {})
        \(hearing)
        (assert (not ok))
        (assert (= (err :kind) :refused) (string (err :kind)))
        (assert (string/find "Clear Canvas" (err :message)) (err :message))
        (canvas/node d "D")
        (assert (= (canvas/revision d) 3))
        """, host: host)

      let canvas = host.canvas
      let start = canvas.commands.lastIndex(of: "clear") ?? 0
      let redrawn = viaRead ? "~n3" : "~n4"

      XCTAssertGreaterThan(start, 0, "\(viaRead)")
      XCTAssertEqual(canvas.commands(since: start), Self.redraw + ["add", "commit"], "\(viaRead)")
      XCTAssertEqual(canvas.committed.map(\.id), ["~n1", "~n2", redrawn], "\(viaRead)")
    }
  }

  /// Catches an interrupted call that leaves the diagram believing the canvas holds its change.
  /// The commit's reply is lost, so the module cannot know whether it landed. The call raises
  /// `:interrupted`, and the next call redraws whole without the interrupted change.
  func testAnInterruptedCommitRaisesAndTheNextCallRedraws() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (uniterm/send-command "pane-1" :canvas [0 0] :arm-interrupt {:command "commit"})
      (def [ok err] (protect (canvas/node d "B")))
      (assert (not ok))
      (assert (= (err :kind) :interrupted) (string (err :kind)))
      (canvas/node d "C")
      """, host: host)

    XCTAssertEqual(
      host.canvas.commands(since: 6), ["add", "commit"] + Self.redraw + ["add", "commit"])
    XCTAssertEqual(host.canvas.committed.map(\.id), ["~n1", "~n3"])
  }

  /// Catches a call abandoned partway that leaves its changes in the model. A fiber that yields
  /// inside a batch and is never resumed leaves the batch unfinished, as Ctrl-C does. The next call
  /// puts the model back as it was before the batch, and redraws whole.
  func testACallAbandonedInsideABatchIsUndoneAndTheNextCallRedraws() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (def f (fiber/new (fn []
                          (canvas/batch d (fn []
                                            (canvas/node d "X")
                                            (canvas/remove-node d a)
                                            (yield :paused))))
                        :y))
      (assert (= (resume f) :paused))
      (canvas/node d "B")
      (assert (= (canvas/revision d) 2))
      """, host: host)

    XCTAssertEqual(host.canvas.commands(since: 5), Self.redraw + ["add", "commit"])
    XCTAssertEqual(host.canvas.committed.map(\.id), ["~n1", "~n3"])
  }

  // MARK: Reading a box

  /// Catches a box read inside a batch, which would ask the canvas about shapes the batch has not
  /// sent, or answer with a box from before a move. It is refused by name before anything is sent,
  /// and the batch sends nothing.
  func testABoxInsideABatchIsRefusedBeforeAnythingIsSent() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (def [ok err] (protect (canvas/batch d (fn [] (canvas/move-node d a 5 5) (canvas/box d a)))))
      (assert (not ok))
      (assert (= (err :kind) :bad-argument) (string (err :kind)))
      (assert (string/find "inside a batch" (err :message)) (err :message))
      (def [made-ok made-err] (protect (canvas/batch d (fn [] (canvas/box d (canvas/node d "N"))))))
      (assert (not made-ok))
      (assert (= (made-err :kind) :bad-argument) (string (made-err :kind)))
      (canvas/node d "B")
      """, host: host)

    XCTAssertEqual(host.canvas.commands, Self.redraw + ["add", "commit", "add", "commit"])
    XCTAssertEqual(
      host.canvas.committed.first?.shape["origin"] as? [String: Double], ["x": 0, "y": 0])
  }

  /// Catches a box read whose refusal for a mistyped id forces a redraw, whose clear would remove
  /// the shapes added by hand. The canvas is unchanged by a refused read, so the next call sends
  /// only its own shape.
  func testABoxWithAMistypedIdForcesNoRedraw() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (assert (= ((canvas/box d a) :id) a))
      (def [ok err] (protect (canvas/box d "nope")))
      (assert (not ok))
      (assert (= (err :kind) :bad-argument) (string (err :kind)))
      (canvas/node d "B")
      """, host: host)

    XCTAssertEqual(
      host.canvas.commands, Self.redraw + ["add", "commit", "bounds", "bounds", "add", "commit"])
  }

  // MARK: Bounds

  /// Catches a drawing too large for one command that is sent whole, cut, or committed more than
  /// once. Three hundred nodes with long labels go in several adds, each at most 32 KiB by exact
  /// count and packed near full, and one commit. No object comes near the bridge's 64 fields.
  func testALargeDrawingSplitsUnderTheCommandBoundAndCommitsOnce() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def nodes (seq [i :range [0 300]]
                   {:key i :label (string i " " (string/repeat "w" 1000)) :at [0 (* i 50)]}))
      (def edges (seq [i :range [1 300]] [(- i 1) i]))
      (canvas/graph d nodes edges)
      (assert (= (canvas/revision d) 1))
      """, host: host)

    let adds = host.canvas.sent.filter { $0.command == "add" }

    XCTAssertGreaterThan(adds.count, 2)
    XCTAssertEqual(host.canvas.commands.filter { $0 == "commit" }.count, 1)
    XCTAssertTrue(adds.allSatisfy { $0.bytes <= 32768 }, "\(adds.map(\.bytes))")
    XCTAssertTrue(adds.contains { $0.bytes > 32768 - 1200 }, "\(adds.map(\.bytes))")
    XCTAssertEqual(adds.reduce(0) { $0 + $1.shapes.count }, 599)
    XCTAssertEqual(host.canvas.committed.count, 599)
    XCTAssertLessThan(host.canvas.sent.map { Self.mostFields($0.arguments) }.max() ?? 0, 16)
  }

  /// The most fields any object in `value` holds.
  private static func mostFields(_ value: Any) -> Int {
    if let object = value as? [String: Any] {
      return object.values.map(mostFields).reduce(object.count, max)
    }

    if let array = value as? [Any] { return array.map(mostFields).max() ?? 0 }

    return 0
  }

  /// Catches a shape too large for any command that is sent and refused late, or cut. It is
  /// refused by name before anything is sent, and the diagram goes on.
  func testAShapeOverTheCommandBoundIsRefusedByNameBeforeAnythingIsSent() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/node d "A")
      (def [ok err] (protect (canvas/node d (string/repeat "x" 40000))))
      (assert (not ok))
      (assert (= (err :kind) :bad-argument))
      (assert (string/find "the node ~n2 would be" (err :message)) (err :message))
      (canvas/node d "B")
      (assert (= (canvas/revision d) 2))
      """, host: host)

    XCTAssertTrue(host.canvas.sent.allSatisfy { $0.bytes <= 32768 })
    XCTAssertEqual(host.canvas.committed.map(\.id), ["~n1", "~n3"])
  }

  /// Catches a staging refusal that the module rewrites, or one that leaves the diagram unable to
  /// draw again. The canvas's error reaches the script intact, and a later, smaller call redraws.
  func testTheStagingBoundErrorPassesThroughAndALaterSmallerCallRecovers() {
    let host = Host()

    host.canvas.maxStagedBytes = 100_000

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/node d "A")
      (def big (seq [i :range [0 200]] {:key i :label (string/repeat "w" 1000)}))
      (def [ok err] (protect (canvas/graph d big [])))
      (assert (not ok))
      (assert (= (err :kind) :bad-argument))
      (assert (string/has-prefix? "the changes staged and not committed would be" (err :message))
              (err :message))
      (canvas/node d "B")
      (assert (= (canvas/revision d) 2))
      """, host: host)

    XCTAssertEqual(host.canvas.committed.map(\.id), ["~n1", "~n202"])
  }

  // MARK: The module

  /// Catches a module that the collector frees while its helpers are defined. A collection forced
  /// at that point must leave the module and every helper in it usable.
  func testACollectionWhileTheHelpersAreDefinedLeavesTheModuleIntact() {
    uniterm_janet_set_helper_gc_stress(1)

    defer { uniterm_janet_set_helper_gc_stress(0) }

    let host = Host()

    assertRuns(
      """
      (gccollect)
      (def d (canvas/diagram "pane-1"))
      (def a (canvas/node d "A"))
      (canvas/connect d a (canvas/node d "B"))
      (gccollect)
      (canvas/remove-node d a)
      (assert (= (canvas/revision d) 4))
      """, host: host)
  }

  // MARK: Layout

  /// A script that makes a diagram `d` and a seeded graph in `nodes` and `edges`: labels of
  /// varied width, every seventh node a circle and every seventh from the fourth an ellipse, and
  /// edges between random nodes, loops to themselves and repeats included.
  static func graphScript(nodes: Int, edges: Int, seed: Int = 7) -> String {
    """
    (def d (canvas/diagram "pane-1" :width 4000 :height 4000))
    (var seed \(seed))
    (defn pick [n]
      (set seed (mod (* seed 48271) 2147483647))
      (mod seed n))
    (def nodes
      (seq [i :range [0 \(nodes)]]
        {:key i :label (string "node " i (string/repeat "w" (pick 12)))
         :shape (case (mod i 7) 0 :circle 3 :ellipse :rect)}))
    (def edges (seq [_ :range [0 \(edges)]] [(pick \(nodes)) (pick \(nodes))]))

    """
  }

  /// True when the segment from `p` to `q` passes through the inside of `box`. Touching an edge
  /// does not count.
  static func crosses(_ p: CGPoint, _ q: CGPoint, _ box: CGRect) -> Bool {
    var low = 0.0
    var high = 1.0

    for (start, end, least, most) in [
      (p.x, q.x, box.minX, box.maxX), (p.y, q.y, box.minY, box.maxY),
    ] {
      let delta = end - start

      if delta == 0 {
        guard start > least, start < most else { return false }
      } else {
        let first = (least - start) / delta
        let second = (most - start) / delta

        low = max(low, min(first, second))
        high = min(high, max(first, second))
      }
    }

    return low < high
  }

  /// Fails when a committed node or waypoint has a coordinate that is not whole, two nodes
  /// overlap, or a connector passes through the inside of a node that is not one of its ends.
  private func assertLaidOut(
    _ canvas: Canvas, file: StaticString = #filePath, line: UInt = #line
  ) {
    var problems: [String] = []

    for placed in canvas.committed {
      let points =
        ["origin", "center"].compactMap { placed.shape[$0] as? [String: Double] }
        + (placed.shape["waypoints"] as? [[String: Double]] ?? [])

      for point in points where point.values.contains(where: { !$0.isFinite || $0 != $0.rounded() })
      {
        problems.append("\(placed.id) has a point that is not whole: \(point)")
      }
    }

    let boxes = canvas.nodeBoxes.sorted { $0.key < $1.key }

    for (index, first) in boxes.enumerated() {
      for second in boxes.dropFirst(index + 1)
      where first.value.minX < second.value.maxX && second.value.minX < first.value.maxX
        && first.value.minY < second.value.maxY && second.value.minY < first.value.maxY
      {
        problems.append("\(first.key) \(first.value) overlaps \(second.key) \(second.value)")
      }
    }

    for connector in canvas.connectorLines {
      for (start, end) in zip(connector.points, connector.points.dropFirst()) {
        for (id, box) in boxes
        where id != connector.from && id != connector.to && Self.crosses(start, end, box) {
          problems.append("\(connector.id) runs from \(start) to \(end) through \(id) \(box)")
        }
      }
    }

    XCTAssertEqual(
      problems.count, 0, problems.prefix(5).joined(separator: "\n"), file: file, line: line)
  }

  /// The committed connector's waypoints.
  private func waypoints(_ id: String, in canvas: Canvas) -> [[String: Double]] {
    let placed = canvas.committed.first { $0.id == id }

    return placed?.shape["waypoints"] as? [[String: Double]] ?? []
  }

  /// Catches a layout that cannot place a typical large graph in the shim under the default
  /// sandbox, or that places it badly. Two hundred nodes of mixed shapes and three hundred random
  /// edges, loops and repeats included, lay out with the graph in one batch and one commit. The
  /// layout inside the batch returns nil, since it runs when the batch ends. Every node is whole,
  /// apart from the others, and clear of every connector but its own.
  func testTwoHundredNodesAndThreeHundredEdgesLayOutUnderTheDefaultSandboxInOneCommit() {
    let host = Host()

    assertRuns(
      Self.graphScript(nodes: 200, edges: 300) + """
        (assert (nil? (canvas/batch d (fn [] (canvas/graph d nodes edges) (canvas/layout d)))))
        (assert (= (canvas/revision d) 1))
        """, host: host)

    let canvas = host.canvas

    XCTAssertEqual(canvas.commands.filter { $0 == "commit" }.count, 1)
    XCTAssertEqual(canvas.committed.count, 500)
    XCTAssertGreaterThan(canvas.connectorLines.filter { $0.points.count > 2 }.count, 0)
    assertLaidOut(canvas)
  }

  /// Catches ranks that run the wrong way, or that place nodes by a size other than the one
  /// measured. A rectangle, a circle, an ellipse, a sized node, and wide and narrow labels lay out
  /// top to bottom and left to right. Each rank starts at least the rank gap past the end of the
  /// rank before, along the direction, and the nodes in a rank keep the node gap between them.
  func testRanksRunAlongTheDirectionOnMeasuredSizesAndKeepTheirGaps() {
    for direction in ["tb", "lr"] {
      let host = Host()

      assertRuns(
        """
        (def d (canvas/diagram "pane-1"))
        (canvas/graph d
          [{:key :a :label "a"}
           {:key :b :label "a label much wider than the others"}
           {:key :c :label "c" :shape :circle}
           {:key :e :label "e" :shape :ellipse :padding 12}
           {:key :f :label "f" :size [30 90]}
           {:key :g :label "g"}]
          [[:a :b] [:a :c] [:a :e] [:b :f] [:c :f] [:e :g]])
        (def stats (canvas/layout d :direction :\(direction) :rank-gap 30 :node-gap 20))
        (assert (= (stats :ranks) 3) (string (stats :ranks)))
        (assert (= (stats :nodes) 6))
        """, host: host)

      let boxes = host.canvas.nodeBoxes
      let ranks = [["~n1"], ["~n2", "~n3", "~n4"], ["~n5", "~n6"]].map {
        $0.compactMap { boxes[$0] }
      }
      let along: (CGRect) -> (CGFloat, CGFloat) =
        direction == "tb" ? { ($0.minY, $0.maxY) } : { ($0.minX, $0.maxX) }
      let across: (CGRect) -> (CGFloat, CGFloat) =
        direction == "tb" ? { ($0.minX, $0.maxX) } : { ($0.minY, $0.maxY) }

      XCTAssertEqual(ranks.map(\.count), [1, 3, 2], direction)

      for index in 1..<ranks.count {
        let start = ranks[index].map { along($0).0 }.min() ?? 0
        let end = ranks[index - 1].map { along($0).1 }.max() ?? 0

        XCTAssertGreaterThanOrEqual(start, end + 30, "\(direction) rank \(index)")
      }

      for rank in ranks {
        let lined = rank.sorted { across($0).0 < across($1).0 }

        for (first, second) in zip(lined, lined.dropFirst()) {
          XCTAssertGreaterThanOrEqual(across(second).0, across(first).1 + 20, direction)
        }
      }

      assertLaidOut(host.canvas)
    }
  }

  /// Catches a layout that sizes a node from its own fields instead of the canvas's bounds. The
  /// stand-in answers every box 25 units larger on each side, and a fitted node has no size on the
  /// wire at all. Rectangles keep their corners, so the boxes drawn keep the gaps plus 50 units.
  func testTheLayoutReadsEveryNodesSizeFromBounds() {
    let host = Host()

    host.canvas.boundsInflation = 25

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/graph d
        [{:key :a :label "top"} {:key :b :label "fitted"} {:key :c :size [40 40]}
         {:key :e :size [60 20]}]
        [[:a :b] [:a :c] [:a :e]])
      (canvas/layout d :rank-gap 10 :node-gap 10)
      """, host: host)

    let boxes = host.canvas.nodeBoxes
    let top = boxes["~n1"]
    let rank = ["~n2", "~n3", "~n4"].compactMap { boxes[$0] }.sorted { $0.minX < $1.minX }

    XCTAssertEqual(rank.count, 3)

    for box in rank { XCTAssertGreaterThanOrEqual(box.minY, (top?.maxY ?? .infinity) + 60) }

    for (first, second) in zip(rank, rank.dropFirst()) {
      XCTAssertGreaterThanOrEqual(second.minX, first.maxX + 60)
    }
  }

  /// Catches a long edge drawn straight through the ranks it skips, and waypoints on an edge
  /// that needs none. An edge across three ranks bends through waypoints. An edge between adjacent
  /// ranks with nothing in its way sends none.
  func testASpanOfThreeRanksSendsWaypointsAndAnAdjacentEdgeSendsNone() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/graph d [{:key :a :label "a"} {:key :b :label "b"} {:key :c :label "c"}
                       {:key :e :label "e"}]
                      [[:a :b] [:b :c] [:c :e] [:a :e]])
      (canvas/layout d)
      """, host: host)

    XCTAssertEqual(waypoints("~e5", in: host.canvas).count, 0)
    XCTAssertGreaterThan(waypoints("~e8", in: host.canvas).count, 0)
    assertLaidOut(host.canvas)
  }

  /// The committed scene with each id replaced by the shape's place in the scene, which follows
  /// creation order, so two runs whose ids differ compare by what they drew.
  private func placement(_ canvas: Canvas) -> [String] {
    var index: [String: Int] = [:]

    for placed in canvas.committed { index[placed.id] = index.count }

    return canvas.committed.map { placed in
      var shape = placed.shape

      shape["id"] = index[placed.id]

      for end in ["from", "to"] {
        if let id = shape[end] as? String { shape[end] = index[id] }
      }

      let data =
        (try? JSONSerialization.data(withJSONObject: shape, options: [.sortedKeys])) ?? Data()

      return placed.layer + " " + String(decoding: data, as: UTF8.self)
    }
  }

  /// Catches a layout that takes an order from a table instead of from creation. Janet's string
  /// hash is fixed in this build, so a table's order hangs only on its keys. The same graph drawn
  /// under other ids, made in the same order, then iterates its tables differently, and must still
  /// place every node and route every edge the same. Two fresh runs send the same bytes, and so does
  /// a run with the collector forced while the helpers install. Nodes with no edges line up in the
  /// order the diagram made them, whatever their labels.
  ///
  /// Creation order is the contract, so a graph whose edges are made in another order may lay out
  /// differently: the depth-first walk that picks the back edges and the first order of the dummies
  /// both follow it. Ties inside the layout break on indexes that never tie, so no test here can
  /// tell a sort's stability.
  func testTheLayoutFollowsCreationOrderAloneAndFreshRunsSendTheSameBytes() {
    let script =
      Self.graphScript(nodes: 40, edges: 60)
      + "(canvas/batch d (fn [] (canvas/graph d nodes edges) (canvas/layout d)))\n"
    let first = Host()
    let second = Host()

    assertRuns(script, host: first)
    assertRuns(script, host: second)

    XCTAssertEqual(first.canvas.sent.map(\.json), second.canvas.sent.map(\.json))

    let renamed = Host()

    assertRuns(
      """
      (def warm (canvas/diagram "pane-2"))
      (protect (canvas/batch warm (fn [] (each i (range 37) (canvas/node warm "x")) (error "skip"))))

      """ + script, host: renamed)

    XCTAssertEqual(first.canvas.committed.first?.id, "~n1")
    XCTAssertEqual(renamed.canvas.committed.first?.id, "~n38")
    XCTAssertEqual(placement(first.canvas), placement(renamed.canvas))

    uniterm_janet_set_helper_gc_stress(1)

    let stressed = Host()

    assertRuns(script, host: stressed)
    uniterm_janet_set_helper_gc_stress(0)

    XCTAssertEqual(first.canvas.sent.map(\.json), stressed.canvas.sent.map(\.json))

    let lined = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/batch d (fn []
                        (each label ["e" "d" "c" "b" "a"] (canvas/node d label))
                        (canvas/layout d)))
      """, host: lined)

    let boxes = lined.canvas.nodeBoxes
    let row = ["~n1", "~n2", "~n3", "~n4", "~n5"].compactMap { boxes[$0] }

    XCTAssertEqual(row.count, 5)
    XCTAssertEqual(Set(row.map(\.minY)).count, 1)
    XCTAssertEqual(row.map(\.minX), row.map(\.minX).sorted())
    XCTAssertEqual(Set(row.map(\.minX)).count, 5)
  }

  /// Catches a graph shape the layout cannot place: a cycle, a loop to itself, repeated edges,
  /// and a node with no edges. Each gets whole coordinates clear of the others. The loop sends no
  /// waypoints, and repeated edges share one route. An empty diagram and a single node lay out
  /// too, the single node at the margin.
  func testCyclesLoopsRepeatsAndALoneNodeLayOutAndSoDoEmptyAndSingleDiagrams() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/graph d [{:key :a :label "a"} {:key :b :label "b"} {:key :c :label "c"}
                       {:key :lone :label "lone"}]
                      [[:a :b] [:b :c] [:c :a] [:a :a] [:b :c] [:b :c]])
      (def stats (canvas/layout d))
      (assert (= (stats :nodes) 4))
      """, host: host)

    assertLaidOut(host.canvas)
    XCTAssertEqual(waypoints("~e8", in: host.canvas).count, 0)
    XCTAssertEqual(waypoints("~e6", in: host.canvas), waypoints("~e9", in: host.canvas))
    XCTAssertEqual(waypoints("~e6", in: host.canvas), waypoints("~e10", in: host.canvas))

    let empty = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (assert (= (canvas/layout d) {:ranks 0 :nodes 0 :bend-points 0 :width 0 :height 0}))
      (assert (= (canvas/revision d) 1))
      """, host: empty)

    XCTAssertEqual(empty.canvas.commands, Self.redraw + ["commit"])

    let single = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/node d "solo")
      (def stats (canvas/layout d :margin 20))
      (assert (= stats {:ranks 1 :nodes 1 :bend-points 0 :width 76 :height 62})
              (string/format "%q" stats))
      """, host: single)

    XCTAssertEqual(
      single.canvas.committed.first?.shape["origin"] as? [String: Double], ["x": 20, "y": 20])
  }

  /// Catches a laid-out drawing too large for one command that is sent whole, or committed more
  /// than once. Three hundred nodes with long labels in a chain lay out in many commands, each at
  /// most 32 KiB, and one commit.
  func testALargeLayoutSplitsUnderTheCommandBoundAndCommitsOnce() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def nodes (seq [i :range [0 300]] {:key i :label (string i " " (string/repeat "w" 1000))}))
      (def edges (seq [i :range [1 300]] [(- i 1) i]))
      (canvas/batch d (fn [] (canvas/graph d nodes edges) (canvas/layout d)))
      """, host: host)

    let staging = host.canvas.sent.filter { ["add", "update"].contains($0.command) }

    XCTAssertGreaterThan(staging.count, 4)
    XCTAssertTrue(staging.allSatisfy { $0.bytes <= 32768 }, "\(staging.map(\.bytes))")
    XCTAssertEqual(host.canvas.commands.filter { $0 == "commit" }.count, 1)
    XCTAssertEqual(host.canvas.committed.count, 599)
  }

  /// Catches a layout past a bound that is sent in part and refused late. A layout whose bend
  /// points could pass the 1 MiB staging bound is refused by name before anything is sent, and the
  /// next call sends only its own change. A layout that could make one connector pass a command's
  /// 32 KiB is refused by name too.
  func testALayoutPastABoundIsRefusedByNameBeforeAnythingIsSent() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/graph d (seq [i :range [0 400]] {:key i :label "n"})
                      (array/concat (seq [i :range [1 400]] [(- i 1) i])
                                    (seq [i :range [0 300]] [i 399])))
      (def [ok err] (protect (canvas/layout d)))
      (assert (not ok))
      (assert (= (err :kind) :bad-argument) (string (err :kind)))
      (assert (string/find "bend points" (err :message)) (err :message))
      (assert (string/find "1048576" (err :message)) (err :message))
      (uniterm/send-command "pane-1" :canvas [0 0] :report {})
      (canvas/node d "after")
      """, host: host)

    let commands = host.canvas.commands
    let mark = commands.firstIndex(of: "report") ?? 0

    XCTAssertEqual(commands[mark - 1], "commit", "the refused layout sent nothing")
    XCTAssertEqual(Array(commands[(mark + 1)...]), ["add", "commit"])

    let long = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/graph d (seq [i :range [0 720]] {:key i :label "n"})
                      (array/push (seq [i :range [1 720]] [(- i 1) i]) [0 719]))
      (def [ok err] (protect (canvas/layout d)))
      (assert (not ok))
      (assert (= (err :kind) :bad-argument) (string (err :kind)))
      (assert (string/find "the connector ~e1440" (err :message)) (err :message))
      (assert (string/find "32768" (err :message)) (err :message))
      """, host: long)

    XCTAssertEqual(long.canvas.commands.last, "commit")
    XCTAssertEqual(long.canvas.commands.filter { $0 == "commit" }.count, 1)
  }

  /// Catches a layout that would pass the canvas's largest coordinate, 10,000,000, and is refused
  /// late by the canvas's schema. A gap past 10,000 is refused by name. A chain whose gaps alone
  /// would pass the coordinate bound is refused by name before anything is sent, and the next call
  /// is no redraw. Nodes whose sizes make the drawing pass it are refused once their sizes are read,
  /// before the placement is sent, and the next call redraws.
  func testALayoutPastTheLargestCoordinateIsRefusedByName() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/node d "a")
      (def [ok err] (protect (canvas/layout d :rank-gap 20000)))
      (assert (= (err :kind) :bad-argument) (string (err :kind)))
      (assert (string/find ":rank-gap must be a number from 4 to 10000" (err :message)) (err :message))
      (def [ok2 err2] (protect (canvas/layout d :margin -1)))
      (assert (string/find ":margin must be a number from 0 to 10000" (err2 :message)) (err2 :message))
      (canvas/graph d (seq [i :range [0 1100]] {:key i :label "n"})
                      (seq [i :range [1 1100]] [(- i 1) i]))
      (def [ok3 err3] (protect (canvas/layout d :rank-gap 10000)))
      (assert (= (err3 :kind) :bad-argument) (string (err3 :kind)))
      (assert (string/find "1100 ranks" (err3 :message)) (err3 :message))
      (assert (string/find "at most 10000000" (err3 :message)) (err3 :message))
      (uniterm/send-command "pane-1" :canvas [0 0] :report {})
      (canvas/node d "after")
      """, host: host)

    let commands = host.canvas.commands
    let mark = commands.firstIndex(of: "report") ?? 0

    XCTAssertEqual(commands[mark - 1], "commit", "the refused layouts sent nothing")
    XCTAssertEqual(Array(commands[(mark + 1)...]), ["add", "commit"])

    let wide = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/graph d [{:key :a :size [6000000 10]} {:key :b :size [6000000 10]}] [])
      (def [ok err] (protect (canvas/layout d)))
      (assert (= (err :kind) :bad-argument) (string (err :kind)))
      (assert (string/find "at most 10000000" (err :message)) (err :message))
      (uniterm/send-command "pane-1" :canvas [0 0] :report {})
      (canvas/node d "after")
      """, host: wide)

    let sent = wide.canvas.commands
    let marked = sent.firstIndex(of: "report") ?? 0

    XCTAssertEqual(sent[marked - 1], "bounds", "nothing placed was sent")
    XCTAssertEqual(Array(sent[(marked + 1)...]), Self.redraw + ["add", "commit"])
  }

  /// Holds the canvas module's bounds to the shim's and the canvas's own numbers.
  ///
  /// Catches a bound that moves on one side alone. The module would then leave a diagram to the
  /// canvas's late refusal, or refuse one the canvas takes.
  ///
  /// The module holds no bound of its own. The shim defines each one into its scope from the header,
  /// so the header is what gets pinned.
  ///
  /// The tests of each refusal prove instead that the module checks each bound and names it.
  func testTheModulesBoundsMatchTheShimAndTheCanvas() {
    XCTAssertEqual(
      Int(UNITERM_JANET_MAX_COMMAND_ARGUMENT_BYTES), ScriptProtocol.maxCommandArgumentBytes)
    XCTAssertEqual(Int(UNITERM_JANET_CANVAS_MAX_STAGED_BYTES), CanvasLimits.maxStagedBytes)
    XCTAssertEqual(Int(UNITERM_JANET_CANVAS_MAX_LISTED), CanvasSchema.maxListed)
    XCTAssertEqual(Double(UNITERM_JANET_CANVAS_MAX_COORDINATE), CanvasSchema.maxCoordinate)
    XCTAssertEqual(Int(UNITERM_JANET_CANVAS_MAX_WAYPOINTS), CanvasSchema.maxWaypoints)
  }

  /// Catches a layout route with more bend points than a connector takes, 256, that reaches the
  /// canvas and is refused there, late. The two long edges run 200 ranks with a chain of nodes
  /// between them, each wider than the last. The edge on the right is held off by each wider node
  /// in turn, so its route turns at every rank and keeps about 400 points. The size and staging
  /// bounds leave it alone.
  ///
  /// The points are known only once the nodes' sizes are read, so the refusal comes after the
  /// bounds read, with no placement sent, and the next call redraws.
  func testALayoutRouteWithMoreThan256BendPointsIsRefusedByName() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def ends [{:key :s1 :size [20 20]} {:key :s2 :size [20 20]}])
      (def chain (seq [r :range [1 200]] {:key r :size [(+ 400 (* 2 r)) 20]}))
      (def g (canvas/graph d
               (array/concat @[] ends chain [{:key :t1 :size [20 20]} {:key :t2 :size [20 20]}])
               (array/concat @[[:s1 :t1] [:s2 :t2] [:s1 1] [:s2 1]]
                             (seq [r :range [1 199]] [r (+ r 1)])
                             [[199 :t1] [199 :t2]])))
      (def stepped (in (g :edges) 1))
      (def [ok err] (protect (canvas/layout d)))
      (assert (not ok) (string/format "laid out: %q" err))
      (assert (= (err :kind) :bad-argument) (string (err :kind)))
      (assert (string/find "Nothing it placed was sent" (err :message)) (err :message))
      (assert (string/find (string "the connector " stepped " ") (err :message)) (err :message))
      (assert (string/find "at most 256" (err :message)) (err :message))
      (uniterm/send-command "pane-1" :canvas [0 0] :report {})
      (canvas/node d "after")
      """, host: host)

    let commands = host.canvas.commands

    guard let mark = commands.firstIndex(of: "report"), mark > 0 else {
      return XCTFail("the script stopped before its report: \(commands.suffix(5))")
    }

    XCTAssertEqual(commands[mark - 1], "bounds", "nothing placed was sent")
    XCTAssertEqual(Array(commands[(mark + 1)...].prefix(3)), Self.redraw)
    XCTAssertEqual(commands.last, "commit")
  }

  /// Catches a bounds read past what one reply may carry. Three hundred nodes read their sizes in
  /// two reads, of 256 ids and of 44.
  func testBoundsAreReadInChunksPast256Nodes() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/batch d (fn []
                        (each i (range 300) (canvas/node d (string i)))
                        (canvas/layout d)))
      """, host: host)

    let reads = host.canvas.sent.filter { $0.command == "bounds" }

    XCTAssertEqual(reads.map(\.ids.count), [256, 44])
    XCTAssertEqual(host.canvas.commands.filter { $0 == "commit" }.count, 1)
  }

  /// Catches a layout that draws past the extent, where the canvas clips it. A chain taller than
  /// the default 600 grows the extent to hold the drawing and its margin, keeps the width, and
  /// reports the drawing's size. A layout that fits sends no extent.
  func testALayoutLargerThanTheExtentGrowsItAndOneThatFitsLeavesIt() throws {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/graph d [{:key :a :label "a"} {:key :b :label "b"}] [[:a :b]])
      (canvas/layout d)
      (uniterm/send-command "pane-1" :canvas [0 0] :report {})
      (def chain (canvas/graph d (seq [i :range [0 20]] {:key i :label (string i)})
                                 (seq [i :range [1 20]] [(- i 1) i])))
      (def stats (canvas/layout d))
      (uniterm/send-command "pane-1" :canvas [0 0] :report
        {:width (stats :width) :height (stats :height)})
      """, host: host)

    let canvas = host.canvas
    let marks = canvas.commands.indices.filter { canvas.commands[$0] == "report" }
    let extents = canvas.sent.indices.filter { canvas.sent[$0].command == "set-extent" }

    XCTAssertEqual(extents.count, 2, "the first redraw's, then the grown one")
    XCTAssertGreaterThan(try XCTUnwrap(extents.last), marks[0])

    let grown = canvas.sent[try XCTUnwrap(extents.last)].arguments
    let bottom = canvas.nodeBoxes.values.map(\.maxY).max() ?? 0
    let reported = try XCTUnwrap(canvas.reports.last)

    XCTAssertEqual(grown["width"] as? Double, 800)
    XCTAssertEqual(grown["height"] as? Double, reported["height"] as? Double)
    XCTAssertGreaterThanOrEqual(reported["height"] as? Double ?? 0, bottom + 20)
    XCTAssertLessThan(reported["width"] as? Double ?? .infinity, 800)
  }

  /// Catches a layout that commits more than once, sends what did not change, or leaves later
  /// calls resending the layout. A layout is one revision. A second layout of the same diagram
  /// reads the bounds and sends nothing else, and a move afterward sends only that node.
  func testALayoutIsOneRevisionAndALaterMoveSendsOnlyThatNode() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (def g (canvas/graph d [{:key :a :label "a"} {:key :b :label "b"} {:key :c :label "c"}]
                             [[:a :b] [:b :c] [:a :c]]))
      (def before (canvas/revision d))
      (canvas/layout d)
      (assert (= (canvas/revision d) (+ before 1)))
      (uniterm/send-command "pane-1" :canvas [0 0] :report {})
      (canvas/layout d)
      (uniterm/send-command "pane-1" :canvas [0 0] :report {})
      (canvas/move-node d ((g :nodes) :b) 500 500)
      """, host: host)

    let commands = host.canvas.commands
    let marks = commands.indices.filter { commands[$0] == "report" }

    XCTAssertEqual(marks.count, 2)
    XCTAssertEqual(Array(commands[(marks[0] - 3)..<marks[0]]), ["bounds", "update", "commit"])
    XCTAssertEqual(Array(commands[(marks[0] + 1)..<marks[1]]), ["bounds", "commit"])
    XCTAssertEqual(Array(commands[(marks[1] + 1)...]), ["update", "commit"])
    XCTAssertEqual(
      host.canvas.sent[host.canvas.sent.count - 2].shapes.map { $0["id"] as? String }, ["~n2"])
  }

  /// Catches a failed layout that leaves its placement in the model, or a request that outlives
  /// its call. A layout whose commit is refused raises as it came, and so does a batch that asks
  /// for a layout and raises. The next call redraws whole with every node where it was, lays
  /// nothing out, and puts the new node where its :at says.
  func testAFailedLayoutRestoresTheModelAndTheNextCallRedrawsWithoutLayingOut() {
    let host = Host()

    assertRuns(
      """
      (def d (canvas/diagram "pane-1"))
      (canvas/graph d [{:key :a :label "a"} {:key :b :label "b"}] [[:a :b]])
      (uniterm/send-command "pane-1" :canvas [0 0] :arm-commit-refusal {})
      (def [ok err] (protect (canvas/layout d)))
      (assert (not ok))
      (assert (= (err :kind) :refused) (string (err :kind)))
      (def [ok2 err2] (protect (canvas/batch d (fn [] (canvas/layout d) (error "stop")))))
      (assert (= err2 "stop"))
      (canvas/node d "x" :at [5 5])
      """, host: host)

    let canvas = host.canvas
    let start = canvas.commands.lastIndex(of: "clear") ?? 0

    XCTAssertEqual(canvas.commands(since: start), Self.redraw + ["add", "add", "commit"])
    XCTAssertEqual(canvas.committed.first?.shape["origin"] as? [String: Double], ["x": 0, "y": 0])
    XCTAssertEqual(
      canvas.committed.first { $0.id == "~n4" }?.shape["origin"] as? [String: Double],
      ["x": 5, "y": 5])
  }
}
