import ControllerPackage
import Darwin
import Foundation
import PaneModel
import QuestionForm
import ScriptWire
import SourceAccess
import StatusKit
import XCTest

@testable import ScriptHost

/// A stand-in for the window layer, with fixed answers keyed by the identities a fixture script
/// passes. The fake reads its own identity text: `w:7` is a window, `p:3` is pane 3 of window 7,
/// `p:3@9` is pane 3 of window 9, and `t:5` is tab 5 of pane 1. Window 7 is open, pane 404 is
/// closed, and pane 403 is one that refuses. The own-tab and own-window aliases name pane 2.
///
/// It stands in for the layer only to prove how a script's call travels through the helper, the
/// wire, and the host. The window layer's own tests prove what the calls do to real windows.
@MainActor
final class FakeWindowAPI: ScriptWindowAPI {
  /// The budget source each command spent from, in call order.
  var budgets: [ProgramBudgetSource] = []

  struct Sent: Equatable {
    var name: String
    var content: Data
    var size: Int
    var fileMode: mode_t
    var folderMode: mode_t
  }

  /// Every call that reached the app, oldest first, in the wire's own terms.
  private(set) var calls: [ScriptCall] = []
  private(set) var sent: [Sent] = []

  /// Makes the load a send returns, by the sent file. A send answers a load that has already
  /// returned when it is nil, as a pane that commits at once does.
  var sendLoad: ((URL) -> Task<Void, any Error>)?

  /// The panes a send asked about before it wrote anything.
  private(set) var prepared: [ScriptTarget] = []

  /// The caller the host named for each call, oldest first.
  private(set) var callers: [ScriptCaller] = []

  /// The permissions the host said the caller held, for each command or layout, oldest first.
  private(set) var heldPowers: [Set<ControllerPermission>] = []

  /// The extra power a command needs, by command name, as an applet's schema would name it. A
  /// layout whose text holds `"url"` needs browser navigation.
  var commandPowers: [String: ControllerPermission] = [:]

  /// What the layer says of the tab a session root started in.
  var tabFacts = ScriptTabFacts()

  func tabFacts(ofSessionRoot root: ProcessIdentity, window: UInt64, pane: NodeID)
    -> ScriptTabFacts
  {
    tabFacts
  }

  func extraPower(for call: ScriptCall, caller: ScriptCaller) -> ControllerPermission? {
    switch call {
    case .sendCommand(_, _, _, let command, _): return commandPowers[command]
    case .requestLayout(_, let layout): return layout.contains("\"url\"") ? .browserNavigation : nil
    case .capture: return .paneCapture
    default: return nil
    }
  }

  /// One form the host asked this layer to show.
  struct AskedForm {
    var spec: FormSpec
    var requester: FormRequester
    var caller: ScriptCaller
    var payment: FormPayment
  }

  /// Every form the host opened, oldest first.
  private(set) var askedForms: [AskedForm] = []

  /// The requesters whose form is open, and what each one hears when it resolves.
  private var openForms: [String: @MainActor (FormOutcome) -> Void] = [:]

  /// The requesters the host discarded, and the ones it ended, in order.
  private(set) var discardedForms: [String] = []
  private(set) var endedForms: [String] = []

  /// How many forms may be open at once. A form past it is refused as busy.
  var formCap = 8

  /// When set, `openForm` throws it.
  var formRefusal: ScriptCallError?

  func openForm(
    _ spec: FormSpec, requester: FormRequester, caller: ScriptCaller, payment: FormPayment,
    resolved: @escaping @MainActor (FormOutcome) -> Void
  ) throws -> ScriptValue {
    if let formRefusal { throw formRefusal }

    if case .external(nil) = caller.source { throw ScriptCallError.openAPaneFirst }

    guard openForms[requester.key] == nil else {
      throw ScriptCallError.busy("this requester has a form open")
    }

    guard openForms.count < formCap else { throw ScriptCallError.busy("the pane is full") }

    askedForms.append(AskedForm(spec: spec, requester: requester, caller: caller, payment: payment))
    openForms[requester.key] = resolved

    return Self.placed(window: 7, pane: 30, tab: 31)
  }

  /// The identities of a pane the fake puts a form in.
  static func placed(window: UInt64, pane: UInt64, tab: UInt64? = nil) -> ScriptValue {
    var fields: [String: ScriptValue] = [
      "window-id": .string("w:\(window)"), "pane-id": .string("p:\(pane)@\(window)"),
    ]

    if let tab { fields["tab-id"] = .string("t:\(tab)") }

    return .record(fields)
  }

  /// The window the fake places a program's first form in, or nil to refuse.
  var firstFormWindow: UInt64? = 7

  /// While true, `openFirstForm` waits where the real layer waits for a sheet to leave, until the
  /// test calls `releaseFirstForm`.
  var holdsFirstForm = false

  /// True while a first form waits.
  private(set) var isWaitingForFirstForm = false

  private var firstFormWaiting: CheckedContinuation<Void, Never>?
  private var firstFormsOpening: Set<UInt64> = []
  private(set) var firstForms = 0

  func releaseFirstForm() {
    firstFormWaiting?.resume()
    firstFormWaiting = nil
  }

  func openFirstForm(
    _ spec: FormSpec, requester: FormRequester, caller: ScriptCaller, payment: FormPayment,
    stillAllowed: @MainActor () throws -> Void, windowOpened: @MainActor (UInt64) -> Void,
    resolved: @escaping @MainActor (FormOutcome) -> Void
  ) async throws -> ScriptValue {
    guard case .external(nil) = caller.source else {
      throw ScriptCallError.refused("this program has a window, so its form opens there")
    }

    guard firstFormsOpening.insert(caller.connection).inserted else {
      throw ScriptCallError.busy(
        "This program's first pane is still opening. Wait for it, then ask the next form.")
    }

    defer { firstFormsOpening.remove(caller.connection) }

    if holdsFirstForm {
      isWaitingForFirstForm = true
      await withCheckedContinuation { firstFormWaiting = $0 }
      isWaitingForFirstForm = false
    }

    try stillAllowed()

    guard let firstFormWindow else { throw ScriptCallError.refused("no window") }

    firstForms += 1
    askedForms.append(AskedForm(spec: spec, requester: requester, caller: caller, payment: payment))
    openForms[requester.key] = resolved
    windowOpened(firstFormWindow)

    return Self.placed(window: firstFormWindow, pane: 30, tab: 31)
  }

  /// The user's answer to a requester's open form.
  func resolveForm(requester key: String, with outcome: FormOutcome) {
    openForms.removeValue(forKey: key)?(outcome)
  }

  func discardForm(requester key: String, window: UInt64) {
    discardedForms.append(key)
    openForms.removeValue(forKey: key)?(.ended)
  }

  func endForms(requester key: String, window: UInt64) {
    endedForms.append(key)
    openForms.removeValue(forKey: key)?(.ended)
  }

  func hasOpenForm(requester key: String) -> Bool { openForms[key] != nil }

  /// False for a test that sends many large files and only needs to count them.
  var keepsContent = true

  /// Panes that closed. Pane 6 closes as soon as it takes a file.
  private(set) var closedPanes: Set<UInt64> = []

  /// Panes that moved to another window, by pane, and the window each is open in now. A test moves
  /// one after a script ends.
  private(set) var movedPanes: [UInt64: UInt64] = [:]

  func movePane(_ pane: UInt64, to window: UInt64) { movedPanes[pane] = window }

  func closePane(_ pane: UInt64) { closedPanes.insert(pane) }

  /// How many windows `listWindows` reports.
  var windowCount = 2

  /// The real layer refuses every call that needs a window from a program that has none, and
  /// names opening a pane first. Only opening a pane and a first form take such a program.
  private func requireWindow(_ caller: ScriptCaller) throws {
    if case .external(nil) = caller.source { throw ScriptCallError.openAPaneFirst }
  }

  /// The outcomes the screen calls answer with. They name what the call asked for, so a test sees
  /// the call reach the layer, and they say nothing about what a real window would do.
  func setPaneZoom(
    _ zoom: Bool, target: ScriptTarget, caller: ScriptCaller, budget: ProgramBudgetSource
  ) throws -> ScriptValue {
    budgets.append(budget)
    try requireWindow(caller)
    calls.append(zoom ? .zoomPane(pane: target) : .unzoomPane(pane: target))
    callers.append(caller)

    return .record(["outcome": .string(zoom ? "zoomed" : "unzoomed")])
  }

  func openWindow(
    layout: String, caller: ScriptCaller,
    powers: @escaping @MainActor () -> Set<ControllerPermission>, budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try await holdIfAsked()

    try requireWindow(caller)
    budgets.append(budget)
    calls.append(.openWindow(layout: layout))
    callers.append(caller)
    heldPowers.append(powers())

    return .record(["outcome": .string("shared-spaces")])
  }

  func placeWindow(
    caller: ScriptCaller, budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try requireWindow(caller)
    budgets.append(budget)
    calls.append(.placeWindow)
    callers.append(caller)

    return .record(["outcome": .string("shared-spaces")])
  }

  /// What the next adopt call answers. A test sets it, and the call records its caller.
  var adoption: ScriptValue = .record(["outcome": .string("none-waiting")])

  func adoptGroup(
    caller: ScriptCaller, access: @escaping @MainActor () -> ReadAccess,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try requireWindow(caller)
    calls.append(.adoptGroup)
    callers.append(caller)

    return adoption
  }

  func listWindows(caller: ScriptCaller) throws -> ScriptValue {
    try requireWindow(caller)
    calls.append(.listWindows)
    callers.append(caller)

    return .array(
      (0..<windowCount).map { index in
        .record([
          "window-id": .string("w:\(ScriptProtocol.maxID - UInt64(index))"),
          "title": .string("Synthetic \(index)"),
          "key": .bool(index == 0),
        ])
      })
  }

  func listPanes(window: String, caller: ScriptCaller, access: ReadAccess) throws -> ScriptValue {
    try requireWindow(caller)
    calls.append(.listPanes(window: window))
    callers.append(caller)

    guard window == "w:7" else { return .null }

    func tab(_ number: UInt64) -> ScriptValue {
      .record([
        "window-id": .string("w:7"), "pane-id": .string("p:1"), "tab-id": .string("t:\(number)"),
        "title": .string("tab \(number)"), "selected": .bool(number == 1),
        "owner": .string("user"),
      ])
    }

    return .array([
      .record([
        "window-id": .string("w:7"), "pane-id": .string("p:1"), "applet": .string("terminal"),
        "title": .string("Synthetic"), "focused": .bool(true), "owner": .string("user"),
        "held-directory": .string("/synthetic/work"), "tabs": .array([tab(1), tab(2)]),
      ]),
      .record([
        "window-id": .string("w:7"), "pane-id": .string("p:2"), "applet": .string("browser"),
        "title": .string("Page"), "focused": .bool(false), "owner": .string("me"),
        "tabs": .array([tab(3)]),
      ]),
    ])
  }

  /// Every find that reached the app, oldest first.
  private(set) var finds: [ScriptFindQuery] = []

  /// A find answers one tab or one pane, so a test sees the shape the script reads.
  func find(_ query: ScriptFindQuery, caller: ScriptCaller, access: ReadAccess) throws
    -> ScriptValue
  {
    try requireWindow(caller)
    calls.append(.find(query))
    finds.append(query)
    callers.append(caller)

    if query.subject == .tabs {
      return .array([
        .record([
          "window-id": .string("w:7"), "pane-id": .string("p:2"), "tab-id": .string("t:3"),
          "applet": .string("browser"), "title": .string("Page"), "owner": .string("me"),
          "selected": .bool(true),
        ])
      ])
    }

    return .array([
      .record([
        "window-id": .string("w:7"), "pane-id": .string("p:2"), "applet": .string("browser"),
        "title": .string("Page"), "owner": .string("me"), "control": .string("remote-controlled"),
      ])
    ])
  }

  /// While true, `openPane` and `openTab` wait where the real layer checks a directory, until
  /// the test calls `releaseWait`.
  var holdsDirectoryCheck = false

  /// True while a call waits in its directory check.
  private(set) var isWaitingInDirectoryCheck = false

  /// How many panes and tabs a call went on to open.
  private(set) var opened = 0

  private var waiting: CheckedContinuation<Void, Never>?

  func releaseWait() {
    waiting?.resume()
    waiting = nil
  }

  /// Stands in for the real layer's directory check, the one wait between a call's start and its
  /// effect. The real layer asks `stillAllowed` right after it.
  private func directoryCheck(stillAllowed: @MainActor () throws -> Void) async throws {
    if holdsDirectoryCheck {
      isWaitingInDirectoryCheck = true
      await withCheckedContinuation { waiting = $0 }
      isWaitingInDirectoryCheck = false
    }

    try stillAllowed()
  }

  func openPane(
    kind: String, beside target: ScriptTarget, axis: ScriptAxis?, directory: String?,
    access: ScriptPaneAccess, caller: ScriptCaller, budget: ProgramBudgetSource,
    stillAllowed: @MainActor () throws -> Void, windowOpened: @MainActor (UInt64) -> Void
  ) async throws -> ScriptValue {
    try await holdIfAsked()

    budgets.append(budget)
    calls.append(
      .openPane(kind: kind, beside: target, axis: axis, directory: directory, access: access))
    callers.append(caller)

    guard kind != "bogus" else { throw ScriptCallError.badArgument("the applet kind is not known") }

    try await directoryCheck(stillAllowed: stillAllowed)

    let beside = Self.reference(target)
    try check(beside)

    opened += 1

    if caller.isExternal { windowOpened(beside.window) }

    return Self.placed(window: beside.window, pane: 99, tab: 100)
  }

  func openTab(
    pane target: ScriptTarget, directory: String?, caller: ScriptCaller,
    budget: ProgramBudgetSource, stillAllowed: @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try await holdIfAsked()

    try requireWindow(caller)
    budgets.append(budget)
    calls.append(.openTab(pane: target, directory: directory))
    callers.append(caller)

    let pane = Self.reference(target)

    guard pane.pane != 403 else {
      throw ScriptCallError.refused("the pane's applet has no tabs to open")
    }

    try await directoryCheck(stillAllowed: stillAllowed)
    try check(pane)

    opened += 1

    return Self.placed(window: pane.window, pane: pane.pane, tab: 5)
  }

  /// The read scope the host passed with each file open, oldest first.
  private(set) var fileOpenAccess: [ReadAccess] = []

  /// The powers the host said the run declared, with each file open, oldest first.
  private(set) var fileOpenDeclared: [Set<ControllerPermission>] = []

  /// Set to make a call that waits on a lookup wait until its caller withdraws it.
  var holdsCalls = false
  private(set) var held = 0
  private(set) var withdrawn = 0

  /// Told when a held call starts to wait, and when it is withdrawn.
  var onHeld: (() -> Void)?
  var onWithdrawn: (() -> Void)?

  private func holdIfAsked() async throws {
    guard holdsCalls else { return }

    held += 1
    onHeld?()

    do {
      try await Task.sleep(for: .seconds(60))
    } catch {
      withdrawn += 1
      onWithdrawn?()
      throw error
    }
  }

  func openFile(
    path: String, pane target: ScriptTarget?, caller: ScriptCaller,
    access: @escaping @MainActor () -> ReadAccess,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    declared: @escaping @MainActor () -> Set<ControllerPermission>,
    budget: ProgramBudgetSource, stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    budgets.append(budget)
    calls.append(.openFile(path: path, pane: target))
    callers.append(caller)
    heldPowers.append(powers())
    fileOpenAccess.append(access())
    fileOpenDeclared.append(declared())

    try await holdIfAsked()
    try stillAllowed()

    guard let target else {
      opened += 1

      return .record([
        "outcome": .string("opened"), "new-pane": .bool(true), "window-id": .string("w:7"),
        "pane-id": .string("p:99@7"), "tab-id": .string("t:100"),
      ])
    }

    let pane = Self.reference(target)

    try check(pane)

    opened += 1

    return .record([
      "outcome": .string("opened"), "window-id": .string("w:\(pane.window)"),
      "pane-id": .string("p:\(pane.pane)@\(pane.window)"), "tab-id": .string("t:6"),
    ])
  }

  /// Tabs that closed, named as a send named them.
  var closedTabs: Set<String> = []

  func isOpen(_ pane: ScriptPaneReference) -> Bool {
    pane.window == (movedPanes[pane.pane] ?? 7) && pane.pane != 404
      && !closedPanes.contains(pane.pane) && !(pane.tab.map(closedTabs.contains) ?? false)
  }

  /// An alias stands for pane 2 of window 7. An identity is read as the class comment says.
  static func reference(_ target: ScriptTarget) -> ScriptPaneReference {
    switch target {
    case .ownTab, .ownWindow: return ScriptPaneReference(window: 7, pane: 2)

    case .place(let text):
      let body = text.dropFirst(2)
      let parts = body.split(separator: "@")
      let number = UInt64(parts.first ?? "") ?? 0
      let window = parts.count > 1 ? UInt64(parts[1]) ?? 0 : 7

      switch text.first {
      case "t": return ScriptPaneReference(window: window, pane: 1, tab: text)
      case "w": return ScriptPaneReference(window: number, pane: 1)
      default: return ScriptPaneReference(window: window, pane: number)
      }
    }
  }

  func prepareSend(to target: ScriptTarget, caller: ScriptCaller) throws -> ScriptPaneReference {
    try requireWindow(caller)
    prepared.append(target)
    callers.append(caller)

    let pane = Self.reference(target)

    guard pane.pane != 403 else {
      throw ScriptCallError.refused(
        "a program owns this pane's input, so content cannot be sent to it")
    }

    try check(pane)

    return pane
  }

  func send(to target: ScriptTarget, file: URL, caller: ScriptCaller) throws -> ScriptSend {
    try requireWindow(caller)

    let pane = Self.reference(target)

    var info = stat()
    var folder = stat()

    XCTAssertEqual(stat(file.path, &info), 0)
    XCTAssertEqual(stat(file.deletingLastPathComponent().path, &folder), 0)

    let content = try Data(contentsOf: file)

    sent.append(
      Sent(
        name: file.lastPathComponent, content: keepsContent ? content : Data(),
        size: content.count, fileMode: info.st_mode & 0o777,
        folderMode: folder.st_mode & 0o777))

    if pane.pane == 6 { closedPanes.insert(6) }

    return ScriptSend(
      reply: Self.placed(window: pane.window, pane: pane.pane, tab: 1),
      load: sendLoad?(file) ?? Task {})
  }

  /// Replies a test fixes for named commands, in place of the echo. A command with one waits on
  /// `commandHold` first, called with the command and how many times it has been sent, so a test
  /// holds one call as an applet's waiting reply would.
  /// The input folder the host held for each command, as the command was delivered.
  private(set) var inputFolders: [InputFolderScope?] = []
  var commandReplies: [String: ScriptValue] = [:]
  var commandHold: (@MainActor (String, Int) async -> Void)?
  private(set) var commandCounts: [String: Int] = [:]

  /// A stand-in applet a test puts ahead of the fixture's own rules. It takes the applet type, the
  /// command, and the arguments as JSON, and answers or throws as the applet would. A nil answer
  /// leaves the command to the rules below.
  var commandAnswer: (@MainActor (String, String, String) throws -> ScriptValue?)?

  /// Stands in for shared dispatch. A chart type or any schema version but 0.0 is unsupported,
  /// and the command `explode` is refused. Anything else echoes what arrived, with a negative and a
  /// fractional number so the reply proves both reach the script.
  func sendCommand(
    to target: ScriptTarget, appletType: String, schemaVersion: ScriptSchemaVersion,
    command: String,
    arguments: String, caller: ScriptCaller, access: @escaping @MainActor () -> ReadAccess,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    standing: (@MainActor () -> Set<ControllerPermission>)?,
    inputFolder: @escaping @MainActor () -> InputFolderScope?,
    budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try requireWindow(caller)
    budgets.append(budget)
    heldPowers.append(powers())
    inputFolders.append(inputFolder())
    calls.append(
      .sendCommand(
        pane: target, appletType: appletType, schemaVersion: schemaVersion, command: command,
        arguments: arguments))
    callers.append(caller)

    try await holdIfAsked()
    try check(Self.reference(target))

    if let answer = try commandAnswer?(appletType, command, arguments) { return answer }

    guard appletType == "fixture-slides" || appletType == "browser" else {
      throw ScriptCallError.unsupported("the pane runs a fixture-slides applet, not \(appletType)")
    }

    guard schemaVersion.major == 0, schemaVersion.minor == 0 else {
      throw ScriptCallError.unsupported("the applet takes command schema version 0.0")
    }

    guard command != "explode" else { throw ScriptCallError.refused("the applet refused") }

    if let needed = commandPowers[command], !powers().contains(needed) {
      throw ScriptCallError.refused(
        "the \(command) command needs the \(needed.kindName) permission")
    }

    commandCounts[command, default: 0] += 1

    if let reply = commandReplies[command] {
      await commandHold?(command, commandCounts[command] ?? 0)

      return reply
    }

    // A reply past the reply frame's bound, as an applet that answered with too much would make.
    if command == "huge-reply" {
      return .array(Array(repeating: .string(String(repeating: "r", count: 4000)), count: 20))
    }

    try stillAllowed()

    return .record([
      "command": .string(command), "arguments": .string(arguments), "offset": .number(-1.5),
    ])
  }

  /// Stands in for the window's layout. A layout with a `refuse` key is refused, and any other
  /// answers with the anchor and two new panes, so the reply proves references reach the script.
  /// The PNG bytes the fake keeps under the handle `h1` after a capture.
  var capturedBytes = Data()

  func capture(
    of target: ScriptCaptureTarget, place: ScriptTarget, caller: ScriptCaller,
    source: ScriptSourceRequest,
    access: @escaping @MainActor () -> ReadAccess,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try requireWindow(caller)
    heldPowers.append(powers())
    calls.append(.capture(of: target, place: place))
    callers.append(caller)

    try check(Self.reference(place))

    return .record([
      "handle": .string("h1"), "size": .integer(UInt64(capturedBytes.count)),
      "clamped": .bool(false), "scale": .number(2),
    ])
  }

  func readCapture(handle: String, offset: UInt64, caller: ScriptCaller) throws -> ScriptValue {
    try requireWindow(caller)
    calls.append(.readCapture(handle: handle, offset: offset))

    let start = min(Int(offset), capturedBytes.count)
    let end = min(capturedBytes.count, start + 48 * 1024)

    return .record([
      "data": .bytes(capturedBytes.subdata(in: start..<end)), "offset": .integer(UInt64(start)),
    ])
  }

  func discardCapture(handle: String, caller: ScriptCaller) throws -> ScriptValue {
    try requireWindow(caller)
    calls.append(.discardCapture(handle: handle))

    return .null
  }

  func requestLayout(
    anchor: ScriptTarget, layout: String, caller: ScriptCaller,
    powers: @escaping @MainActor () -> Set<ControllerPermission>, budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    try await holdIfAsked()

    try requireWindow(caller)
    budgets.append(budget)
    heldPowers.append(powers())
    calls.append(.requestLayout(pane: anchor, layout: layout))
    callers.append(caller)

    let pane = Self.reference(anchor)

    try check(pane)

    guard !layout.contains("\"refuse\"") else {
      throw ScriptCallError.refused("the layout places a pane more than once")
    }

    guard !layout.contains("\"busy\"") else {
      throw ScriptCallError.busy("another layout from this program is still being prepared")
    }

    try await directoryCheck(stillAllowed: stillAllowed)

    func reference(_ id: UInt64) -> ScriptValue {
      Self.placed(window: pane.window, pane: id, tab: id + 100)
    }

    return .record([
      "window-id": .string("w:\(pane.window)"),
      "panes": .array([reference(pane.pane), reference(20), reference(21)]),
    ])
  }

  private func check(_ pane: ScriptPaneReference) throws {
    guard pane.window == 7 else { throw WindowSide.noSuchPlace }

    switch pane.pane {
    case 404: throw WindowSide.noSuchPlace
    case 403: throw ScriptCallError.refused("the pane has no room to split")
    case 405: throw ScriptCallError(.rateLimited, ProgramBudgetKind.keyboard.refusalText)
    default: break
    }
  }
}

/// What the window layer answers for a place that is not open, in the fake's own words.
private enum WindowSide {
  static let noSuchPlace = ScriptCallError.notFound(
    "No place with that identity is open, or this program may not reach it.")
}

/// A load a test holds open. It returns once `commit()` runs, throws what `fail` gives, and throws
/// a cancellation when it is cancelled first.
@MainActor
final class HeldSentLoad {
  let task: Task<Void, any Error>
  private let gate: AsyncThrowingStream<Void, any Error>.Continuation

  init() {
    let (stream, gate) = AsyncThrowingStream<Void, any Error>.makeStream()
    self.gate = gate

    task = Task {
      for try await _ in stream {}

      try Task.checkCancellation()
    }
  }

  func commit() { gate.finish() }

  func fail(_ error: any Error) { gate.finish(throwing: error) }
}
