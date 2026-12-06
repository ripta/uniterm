import AppletKit
import StatusKit
import XCTest

@testable import BrowserApplet

/// A controller's side of the applet's command hook, for the script, dialog, and run-end tests. It
/// sends commands through shared dispatch stepped by hand, so a command reaches the applet as it
/// does from a script, with a grant, its powers, and the kind of caller that made it.
@MainActor
final class ControllerDriver {
  let harness: BrowserHarness
  let grant: AppletCaller

  static let scriptOnlyPowers: Set<AppletCommandPermission> = [
    .browserNavigation, .browserRead, .browserScript,
  ]

  /// What a driver holds when a test names no powers. A test class that runs without the private
  /// call adds browser input here for the length of a test.
  static var defaultPowers = scriptOnlyPowers

  var powers = ControllerDriver.defaultPowers

  /// Whose budget the driver's commands spend. A test that sets nil plays a program caller that
  /// forgot its source.
  var budget: ProgramBudgetSource? = ProgramBudgetSource(
    key: "test-controller", name: "test controller", window: nil, pane: nil)

  private var turns: [@MainActor () -> Void] = []
  private lazy var dispatcher = ControlDispatcher { [weak self] body in self?.turns.append(body) }

  init(_ harness: BrowserHarness, grant: AppletCaller = AppletCaller(grant: "connection 1")) {
    self.harness = harness
    self.grant = grant
  }

  @discardableResult
  func send(
    _ name: String, _ arguments: [String: JSONValue] = [:], on tab: String? = nil,
    as caller: AppletCaller? = nil, holding held: Set<AppletCommandPermission>? = nil,
    standing: Set<AppletCommandPermission>? = nil, kind: AppletCallerKind = .script,
    observing: (@MainActor (Result<AppletReply, AppletCommandError>) -> Void)? = nil
  ) -> Result<AppletReply, AppletCommandError>? {
    var result: Result<AppletReply, AppletCommandError>?
    let identity = caller ?? grant
    let powers = held ?? self.powers
    let budget = budget

    dispatcher.submitCarryingBytes(
      AppletCommandSubmission(
        appletType: BrowserApplet.descriptionTypeID, schemaVersion: AppletSchemaVersion(0, 0),
        name: name, arguments: .object(arguments)),
      to: harness.applet, authority: { nil },
      caller: {
        CommandCaller(
          identity: identity, permissions: powers, standing: standing, kind: kind, budget: budget)
      },
      tab: tab.flatMap(AppletTabID.init(reply:)),
      answer: {
        result = $0
        observing?($0)
      })

    let bodies = turns

    turns = []

    for body in bodies { body() }

    if kind == .driver, case .success(let reply)? = result {
      return .success(AppletReply(reply.flattened))
    }

    return result
  }

  /// Opens a tab at `path` as the open command does, and returns its reference and the tab.
  func open(_ path: String) throws -> (String, BrowserTab) {
    try open(address: harness.server.url(path).absoluteString)
  }

  /// Opens a tab at `address`, such as a name under localhost that the fixture server also answers.
  func open(address: String) throws -> (String, BrowserTab) {
    let reply = try XCTUnwrap(send("open", ["url": .string(address)]))

    guard case .success(let answer) = reply, case .object(let fields) = answer.value,
      case .string(let reference)? = fields["tab"], let id = AppletTabID(reply: reference),
      let tab = harness.applet.tabs.first(where: { $0.id == id })
    else {
      XCTFail("open answered \(String(describing: reply))")
      throw AppletCommandError(.failed, "open answered no tab")
    }

    return (reference, tab)
  }

  func fields(_ result: Result<AppletReply, AppletCommandError>?) throws -> [String: JSONValue] {
    guard case .success(let reply)? = result, case .object(let fields) = reply.value else {
      XCTFail("answered \(String(describing: result))")
      throw AppletCommandError(.failed, "no object")
    }

    return fields
  }

  func error(_ result: Result<AppletReply, AppletCommandError>?) -> AppletCommandError? {
    if case .failure(let error)? = result { return error }

    return nil
  }

  /// Runs a script in a tab and returns the handle it answered with.
  func run(
    _ source: String, on tab: String, arguments: [String: JSONValue]? = nil, frame: String? = nil,
    world: String? = nil, kind: AppletCallerKind = .script
  ) throws -> String {
    var body: [String: JSONValue] = ["source": .string(source)]

    if let arguments { body["arguments"] = .object(arguments) }
    if let frame { body["frame"] = .string(frame) }
    if let world { body["world"] = .string(world) }

    let reply = try fields(send("run-script", body, on: tab, kind: kind))

    guard case .string(let handle)? = reply["handle"] else {
      XCTFail("run-script answered no handle: \(reply)")
      throw AppletCommandError(.failed, "no handle")
    }

    return handle
  }

  /// What a handle came to: the result's text, or the error the script or the wrapper raised.
  enum Outcome: Equatable {
    case text(String)
    case error(JSONValue)
  }

  /// One read of a handle: the reply's fields, and its bytes in the form the caller reads.
  func read(
    _ handle: String, offset: Int, on tab: String, kind: AppletCallerKind = .script
  ) throws -> (fields: [String: JSONValue], data: Data?) {
    let result = send(
      "read-result", ["handle": .string(handle), "offset": .number(Double(offset))], on: tab,
      kind: kind)

    guard case .success(let reply)? = result, case .object(let fields) = reply.value else {
      XCTFail("read-result answered \(String(describing: result))")
      throw AppletCommandError(.failed, "no chunk")
    }

    if let data = reply.bytes["data"] { return (fields, data) }

    if case .string(let encoded)? = fields["data"] { return (fields, Data(base64Encoded: encoded)) }

    return (fields, nil)
  }

  /// Reads a handle until it finishes, then every chunk of it. It polls through the applet's own
  /// reads and yields between them, and never sleeps.
  ///
  /// When the wait runs out, `stalled` describes the state that explains it, and the failure
  /// carries that description with the handle's last reply.
  func outcome(
    of handle: String, on tab: String, kind: AppletCallerKind = .script, seconds: Double = 15,
    stalled: (@MainActor () -> String)? = nil, file: StaticString = #filePath, line: UInt = #line
  ) async throws -> Outcome {
    var first: (fields: [String: JSONValue], data: Data?) = ([:], nil)

    await harness.eventually(
      "the handle \(handle) finishes\(bodyTraceNote())", seconds: seconds, file: file,
      line: line
    ) {
      guard let reply = try? self.read(handle, offset: 0, on: tab, kind: kind) else { return true }

      first = reply

      return reply.fields["pending"] == nil
    }

    if first.fields["pending"] != nil, let stalled {
      XCTFail(
        "the handle \(handle) still answered \(first.fields). \(stalled())", file: file, line: line)
    }

    if let error = first.fields["error"] { return .error(error) }

    var joined = Data()
    var chunk = first

    while let data = chunk.data, !data.isEmpty {
      joined.append(data)
      chunk = try read(handle, offset: joined.count, on: tab, kind: kind)
    }

    return .text(String(decoding: joined, as: UTF8.self))
  }

  /// What every tab's body transfers did, for a handle that never finishes. A transfer still
  /// running names how long it has run, and one that ended names how it ended. A handle that never
  /// finishes beside an ended transfer points at the result store. One beside a transfer still
  /// running points at the inspector's transport, and names the message that transfer waits on.
  private func bodyTraceNote() -> String {
    var lines: [String] = []

    for (index, tab) in harness.applet.tabs.enumerated() {
      var state = "tab \(index), network watch \(tab.networkHandle != nil)"

      if let started = tab.bodyTransferStarted {
        let elapsed = started.duration(to: .now).components

        state += ", transfer running for \(elapsed.seconds) s"
        state += ": \(tab.networkHandle?.bodyProgress ?? "the inspector kept no progress")"
      } else {
        state += ", no transfer running"
      }

      lines.append(state)

      for ended in tab.bodyTransferTrace { lines.append("  ended: \(ended)") }
    }

    return ".\n" + lines.joined(separator: "\n")
  }

  /// The events of a tab after `cursor`, and the new cursor.
  func events(on tab: String, after cursor: Int) throws -> (
    events: [[String: JSONValue]], cursor: Int
  ) {
    let reply = try fields(
      send("next-events", ["cursor": .number(Double(cursor)), "timeout-ms": .number(0)], on: tab))
    var seen: [[String: JSONValue]] = []

    if case .array(let events)? = reply["events"] {
      for case .object(let event) in events { seen.append(event) }
    }

    var next = cursor

    if case .number(let number)? = reply["cursor"] { next = Int(number) }

    return (seen, next)
  }

  /// Waits for an event of `kind`, starting from `cursor`, and returns it with the cursor after it.
  func waitFor(
    _ kind: String, on tab: String, after cursor: Int, file: StaticString = #filePath,
    line: UInt = #line
  ) async throws -> (event: [String: JSONValue], cursor: Int) {
    var position = cursor
    var found: [String: JSONValue]?

    await harness.eventually("a \(kind) event arrives", file: file, line: line) {
      guard let batch = try? self.events(on: tab, after: position) else { return true }

      position = batch.cursor

      found = batch.events.first { $0["kind"] == .string(kind) }

      return found != nil
    }

    return (try XCTUnwrap(found, file: file, line: line), position)
  }
}
