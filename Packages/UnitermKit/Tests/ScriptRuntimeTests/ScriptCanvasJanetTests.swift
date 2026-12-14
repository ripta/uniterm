import CJanet
import Foundation
import ScriptWire
import XCTest

/// `uniterm/canvas`'s diagram helpers, run in the real shim against a stand-in canvas that keeps a
/// staged and a committed scene. The stand-in refuses what the canvas refuses where it matters
/// here: an id the staged scene holds, a change to an id it lacks, a remove that lists an id twice,
/// a connector whose end is missing or is a connector, and staging past a bound. A command after a
/// user's clear fails once, as the canvas's does. It is one scene, whatever pane a command names.
///
/// They prove what the module sends, in what commands and commits, and how it recovers. They cannot
/// prove what the real canvas draws, which `CanvasScriptTests` proves end to end.
final class ScriptCanvasJanetTests: XCTestCase {
  private enum Reply {
    case value(ScriptValue)
    case failure(ScriptFailureKind, String)
    case interrupted
  }

  /// One command as it arrived: its name, its arguments as JSON, and their size in bytes.
  private struct Sent {
    let command: String
    let arguments: [String: Any]
    let bytes: Int

    var shapes: [[String: Any]] { arguments["shapes"] as? [[String: Any]] ?? [] }
    var ids: [String] { arguments["ids"] as? [String] ?? [] }
  }

  private struct Placed {
    let layer: String
    var shape: [String: Any]

    var id: String { shape["id"] as? String ?? "" }
  }

  private final class Canvas {
    var sent: [Sent] = []
    var committed: [Placed] = []
    var staged: [Placed]?
    var stagedBytes = 0
    var revision = 0
    var noticePending = false
    var maxStagedBytes = Int.max

    /// A failure to answer the next command of this name with, once.
    var refuseNext: (command: String, kind: ScriptFailureKind, message: String)?

    /// A command to answer as an interrupted call, once, as a Ctrl-C during it would.
    var interruptNext: String?

    var commands: [String] { sent.map(\.command) }

    func perform(_ command: String, _ json: String) -> Reply {
      let arguments =
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]

      sent.append(Sent(command: command, arguments: arguments, bytes: json.utf8.count))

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

        for shape in Sent(command: command, arguments: arguments, bytes: 0).shapes {
          let id = shape["id"] as? String ?? ""

          if scene.contains(where: { $0.id == id }) {
            return .failure(.badArgument, "the staged scene already holds the id \"\(id)\"")
          }

          scene.append(Placed(layer: layer, shape: shape))
        }

      case "update":
        for shape in Sent(command: command, arguments: arguments, bytes: 0).shapes {
          let id = shape["id"] as? String ?? ""

          guard let index = scene.firstIndex(where: { $0.id == id }) else {
            return .failure(.badArgument, "the staged scene holds no id \"\(id)\"")
          }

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

        guard let id = ids.first, scene.contains(where: { $0.id == id }) else {
          return .failure(.badArgument, "the scene holds no id")
        }

        return .value(
          .record([
            "bounds": .array([
              .record([
                "id": .string(id), "x": .integer(1), "y": .integer(2), "width": .integer(3),
                "height": .integer(4),
              ])
            ])
          ]))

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
  }

  private final class Host {
    let canvas = Canvas()
  }

  private static let callback:
    @convention(c) (
      UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int,
      UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, UnsafeMutablePointer<Int>?,
      UnsafeMutablePointer<CChar>?, Int
    ) -> Int32 = { userdata, request, length, reply, replyLength, error, capacity in
      guard let userdata, let request, let reply, let replyLength else { return 1 }

      let host = Unmanaged<Host>.fromOpaque(userdata).takeUnretainedValue()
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
}
