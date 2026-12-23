import AppKit
import AppletKit
import BrowserModel
import WebKit

/// A value that crosses to another thread once, to be read there and never shared. WebKit's result
/// objects are immutable Foundation values, so reading them off the main thread is safe.
private struct Crossing<Value>: @unchecked Sendable {
  let value: Value
}

/// What the conversion of a page's result came to.
private enum Converted: Sendable {
  case data(Data)
  case refused(JSONValue)
}

/// Run-script, its handles, and the injection commands.
extension BrowserApplet {
  private static let identifier = /^[A-Za-z_$][A-Za-z0-9_$]{0,63}$/
  private static let argumentLimit = 32

  // MARK: Run

  func runScript(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard let caller = command.caller, case .string(let source)? = command.arguments["source"]
    else {
      throw AppletCommandError(.badArgument, "the source is missing")
    }

    let withoutActivation = services.privateCapabilities.isAvailable(.userGestureScript)

    guard withoutActivation || command.permissions.contains(.browserInput) else {
      throw AppletCommandError(
        .permissionMissing,
        "the run-script command needs browser input as well as browser script on this build, since "
          + "uniterm cannot run a script here without giving the page your activation")
    }

    let world = try scriptWorld(of: command)
    var arguments = try typedArguments(of: command)
    var target: WKFrameInfo?

    if case .string(let id)? = command.arguments["frame"] {
      guard let frame = owned.frames.live.first(where: { $0.id == id }) else {
        throw AppletCommandError(
          .notFound,
          "no frame has that ID on the page now. List the frames again, since a frame's ID names "
            + "one document")
      }

      switch world {
      case .isolated:
        arguments["__uniterm_token"] = .string(frame.token)

      case .page:
        guard frame.origin != "null" else {
          throw AppletCommandError(
            .failed,
            "that frame has an opaque origin, so a page-world script cannot be checked in it")
        }

        arguments["__uniterm_origin"] = .string(frame.origin)
      }

      target = frame.info
    }

    let handle = try results.reserve(owner: caller, tab: owned.id, kind: command.callerKind)

    resultPowers[handle] = .browserScript

    let kind = command.callerKind
    let body = ScriptWrapper.body(
      source: source, resultLimit: results.limits.bytesPerResult, world: world,
      copierName: owned.scripts.copierName)
    let sent = arguments
    let route: ScriptRoute =
      withoutActivation ? .privateCall(privateGate) : .publicCall(activationFor: command.budget)

    beginRun(of: caller, on: owned) { [weak self, weak owned] in
      guard let self, let owned, results.holds(handle) else { return }

      owned.runScript(
        body: body, arguments: sent, in: target, world: world, route: route,
        isWanted: { [weak self] in self?.results.holds(handle) == true }
      ) {
        [weak self] outcome in
        self?.scriptReturned(handle: handle, tab: owned.id, kind: kind, outcome.map(Optional.some))
      }
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  /// Runs a script as a user's click or key press would start it, so the page's activation checks
  /// pass. It needs browser input as well as browser script, since it grants what input grants.
  /// The main frame only, and the source is a synchronous function body. The result path is
  /// run-script's, so the answer is read under a handle with read-result.
  func runGestureScript(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard command.permissions.contains(.browserInput) else {
      throw AppletCommandError(
        .permissionMissing,
        "the run-gesture-script command needs browser input as well as browser script, since the "
          + "page sees your activation")
    }

    guard let caller = command.caller, case .string(let source)? = command.arguments["source"]
    else {
      throw AppletCommandError(.badArgument, "the source is missing")
    }

    let gate = privateGate
    let budget = command.budget

    try Self.refusing { try gate.run(.userGestureScript) {} }

    let world = try scriptWorld(of: command)
    let handle = try results.reserve(owner: caller, tab: owned.id, kind: command.callerKind)

    resultPowers[handle] = .browserScript

    let kind = command.callerKind
    let expression = ScriptWrapper.synchronousExpression(
      source: source, resultLimit: results.limits.bytesPerResult, world: world,
      copierName: owned.scripts.copierName)

    beginRun(of: caller, on: owned) { [weak self, weak owned] in
      guard let self, let owned, results.holds(handle) else { return }

      do {
        try owned.runGestureScript(expression: expression, world: world, gate: gate, for: budget) {
          [weak self] outcome in
          self?.scriptReturned(handle: handle, tab: owned.id, kind: kind, outcome)
        }
      } catch {
        finishScript(
          handle: handle, tab: owned.id,
          failure: Self.error("failed", "the private call failed: \(error)"))
      }
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  private func scriptWorld(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> ScriptWorld
  {
    guard case .string(let name)? = command.arguments["world"] else { return .isolated }

    guard let world = ScriptWorld(rawValue: name) else {
      throw AppletCommandError(.badArgument, "the world must be isolated or page")
    }

    return world
  }

  /// The script's named arguments as values WebKit binds to variables of those names. A name that is
  /// not a plain identifier, or that starts with uniterm's own prefix, is refused.
  private func typedArguments(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> [String: JSONValue]
  {
    guard let given = command.arguments["arguments"] else { return [:] }

    guard case .object(let fields) = given else {
      throw AppletCommandError(.badArgument, "the arguments must be an object of named values")
    }

    guard fields.count <= Self.argumentLimit else {
      throw AppletCommandError(
        .badArgument, "a script takes at most \(Self.argumentLimit) named arguments")
    }

    var values: [String: JSONValue] = [:]

    for (name, value) in fields {
      guard name.wholeMatch(of: Self.identifier) != nil, !name.hasPrefix("__uniterm") else {
        throw AppletCommandError(
          .badArgument, "\"\(name)\" is not a name a script can bind. Use a plain identifier")
      }

      values[name] = value
    }

    return values
  }

  // MARK: Finish

  private func scriptReturned(
    handle: String, tab: AppletTabID, kind: AppletCallerKind, _ outcome: Result<Any?, any Error>
  ) {
    guard !closed, results.holds(handle) else { return }

    switch outcome {
    case .failure(let error):
      finishScript(handle: handle, tab: tab, failure: Self.failure(of: error))

    case .success(let object):
      let crossing = Crossing(value: object)
      let limit = results.limits.bytesPerResult

      let observer = onConvert

      Task.detached { [weak self] in
        observer?()

        let converted: Converted

        do {
          let value = try ScriptResult.value(fromJSON: crossing.value)

          converted = .data(try ResultText.write(value, as: kind, maxBytes: limit))
        } catch let failure as ScriptResult.Failure {
          converted = .refused(Self.refusal(failure))
        } catch let failure as ResultText.Failure {
          converted = .refused(Self.refusal(failure))
        } catch {
          converted = .refused(Self.refusal(ScriptResult.Failure.unsupported))
        }

        await MainActor.run { [weak self] in
          switch converted {
          case .data(let data): self?.finishScript(handle: handle, tab: tab, data: data)
          case .refused(let error): self?.finishScript(handle: handle, tab: tab, failure: error)
          }
        }
      }
    }
  }

  private func finishScript(handle: String, tab: AppletTabID, data: Data) {
    guard !closed, results.holds(handle) else { return }

    let size = results.complete(handle, with: data)

    recordFinished(handle: handle, tab: tab, size: size)
  }

  private func finishScript(handle: String, tab: AppletTabID, failure: JSONValue) {
    guard !closed, results.holds(handle) else { return }

    results.fail(handle, with: failure)
    recordFinished(handle: handle, tab: tab, size: nil)
  }

  private func recordFinished(handle: String, tab: AppletTabID, size: Int?) {
    eventHub.record(
      .scriptFinished,
      [
        "handle": .string(handle), "size": .number(Double(size ?? 0)), "error": .bool(size == nil),
      ], on: tab)
  }

  private nonisolated static func error(_ kind: String, _ message: String) -> JSONValue {
    .object(["kind": .string(kind), "message": .string(message)])
  }

  private nonisolated static func refusal(_ failure: ScriptResult.Failure) -> JSONValue {
    switch failure {
    case .tooDeep:
      return error("refused", "the result nests more than \(ResultText.maxDepth) levels deep")

    case .tooLarge:
      return error("refused", "the result is larger than a result may be")

    case .unsupported:
      return error("refused", "the result holds a value that cannot be sent, such as a function")
    }
  }

  private nonisolated static func refusal(_ failure: ResultText.Failure) -> JSONValue {
    switch failure {
    case .tooDeep: return refusal(ScriptResult.Failure.tooDeep)
    case .tooLarge: return refusal(ScriptResult.Failure.tooLarge)
    }
  }

  /// What a failed call to WebKit means for the script. A page's exception is the page's own
  /// answer, so it reads as a result with an error. A frame that changed, a result the wrapper
  /// refused, and a page that ended each get their own kind.
  private static func failure(of error: any Error) -> JSONValue {
    let nsError = error as NSError

    guard nsError.domain == WKError.errorDomain else {
      return Self.error("failed", "the page could not run the script")
    }

    switch nsError.code {
    case WKError.Code.javaScriptExceptionOccurred.rawValue:
      let raw = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String ?? ""

      if raw.contains(ScriptWrapper.frameChanged) {
        return Self.error(
          "frame-changed", "the frame no longer holds the document this script was aimed at")
      }

      if let range = raw.range(of: ScriptWrapper.refusalPrefix) {
        switch raw[range.upperBound...].prefix(while: { $0.isLetter }) {
        case "unavailable":
          return Self.error(
            "refused",
            "this page loaded before the controller owned the tab, so a page-world script can return"
              + " only a string, number, boolean, or null here. Return a primitive, such as"
              + " JSON.stringify(...) of the data. Or use the isolated world. Or reload the page,"
              + " which needs browser navigation.")
        case "deep": return refusal(ScriptResult.Failure.tooDeep)
        case "large": return refusal(ScriptResult.Failure.tooLarge)
        case "cycle":
          return Self.error("refused", "the result holds an object that contains itself")
        default: return refusal(ScriptResult.Failure.unsupported)
        }
      }

      let cut = BrowserEventFields.cut(raw, to: BrowserEventLimits.messageBytes)
      var fields: [String: JSONValue] = [
        "kind": .string("exception"), "message": .string(cut.text),
        "truncated": .bool(cut.wasCut),
      ]

      if let line = nsError.userInfo["WKJavaScriptExceptionLineNumber"] as? Int {
        fields["line"] = .number(Double(line))
      }

      return .object(fields)

    case WKError.Code.javaScriptResultTypeIsUnsupported.rawValue:
      return refusal(ScriptResult.Failure.unsupported)

    case WKError.Code.webContentProcessTerminated.rawValue,
      WKError.Code.webViewInvalidated.rawValue:
      return Self.error("interrupted", "the page ended before the script finished")

    default:
      return Self.error("failed", "the page could not run the script")
    }
  }

  // MARK: Handles

  func readResult(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    let handle = try handleName(of: command)

    guard results.tab(of: handle) == owned.id, let power = resultPowers[handle],
      command.permissions.contains(power)
    else {
      throw endedRefusal(
        .result, handle, on: owned.id, "no result is held under that handle on this tab",
        ended: "that result")
    }

    var offset = 0

    if case .number(let number)? = command.arguments["offset"] { offset = Int(number) }

    switch try results.read(handle, by: command.caller, kind: command.callerKind, offset: offset) {
    case .pending:
      return .immediate(.object(["pending": .bool(true)]))

    case .failed(let error):
      return .immediate(.object(["error": error]))

    case .chunk(let data, let at):
      return .immediateWithBytes(
        AppletReply(.object(["offset": .number(Double(at))]), bytes: ["data": data]))
    }
  }

  func discardResult(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    let handle = try handleName(of: command)

    guard results.tab(of: handle) == owned.id, let power = resultPowers[handle],
      command.permissions.contains(power)
    else {
      throw endedRefusal(
        .result, handle, on: owned.id, "no result is held under that handle on this tab",
        ended: "that result")
    }

    try results.discard(handle, by: command.caller)

    resultPowers[handle] = nil
    pendingOutputs[handle] = nil

    return .immediate(.object([:]))
  }

  /// The refusal for a command that names a handle this pane does not hold. When a change of
  /// control ended the handle, the text names the change and its number.
  func endedRefusal(
    _ kind: EndedHandles.Kind, _ id: String, on tab: AppletTabID?, _ text: String,
    ended what: String
  ) -> AppletCommandError {
    let change = endedHandles.change(of: EndedHandles.Key(kind: kind, tab: tab, id: id))

    return ChangeOfControl.refusal(.notFound, text, change: change, ended: what)
  }

  private func handleName(of command: ValidatedAppletCommand) throws(AppletCommandError) -> String {
    guard case .string(let handle)? = command.arguments["handle"] else {
      throw AppletCommandError(.badArgument, "the handle is missing")
    }

    return handle
  }

  /// Frees what a grant or a tab held, and forgets the power each handle was read under.
  func forgetResults(
    ownedBy caller: AppletCaller? = nil, tab: AppletTabID? = nil, all: Bool = false
  ) {
    if all {
      results.removeAll()
    } else if let caller {
      results.end(owner: caller)
    } else if let tab {
      results.end(tab: tab)
    }

    resultPowers = resultPowers.filter { results.holds($0.key) }
    pendingOutputs = pendingOutputs.filter { results.holds($0.key) }
  }

  // MARK: Injections

  func injectScript(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard let caller = command.caller, case .string(let source)? = command.arguments["source"],
      case .string(let when)? = command.arguments["at"],
      case .string(let frames)? = command.arguments["frames"]
    else {
      throw AppletCommandError(.badArgument, "an injection needs a source, a time, and its frames")
    }

    let world = try scriptWorld(of: command)

    guard
      let injection = owned.scripts.add(
        source: source, atStart: when == "start", mainFrameOnly: frames == "main", world: world)
    else {
      throw AppletCommandError(
        .busy,
        "this tab already holds \(TabUserScripts.injectionLimit) injections. Remove one with the "
          + "remove-injection command, and retry")
    }

    beginRun(of: caller, on: owned) {}

    return .immediate(.object(["injection": .string(injection.id)]))
  }

  func removeInjection(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .string(let id)? = command.arguments["injection"] else {
      throw AppletCommandError(.notFound, "this tab holds no injection with that ID")
    }

    guard owned.scripts.remove(id) else {
      throw endedRefusal(
        .injection, id, on: owned.id, "this tab holds no injection with that ID",
        ended: "that injection")
    }

    return .immediate(.object([:]))
  }

  // MARK: Run start

  /// Runs `start` once the grant's run has begun. The first script or injection of a run starts it.
  /// The record the run's end compares against finishes first, so nothing runs before it.
  func beginRun(
    of caller: AppletCaller, on tab: BrowserTab, then start: @escaping @MainActor () -> Void
  ) {
    workers.noteScripted(host: tab.currentURL?.host(percentEncoded: false), by: caller)
    workers.begin(caller, data: serviceWorkerData, then: start)
  }
}

// MARK: Dialogs

extension BrowserApplet {
  /// Whether a controller whose run holds browser script drives the dialog's tab, so the card says
  /// a program may answer first.
  func drivenByController(_ dialog: PageDialog) -> Bool {
    guard let tab = dialog.tab else { return false }

    return eventHub.powers(ownerOf: tab.id).contains(.browserScript)
  }

  func answerDialog(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)

    guard case .string(let id)? = command.arguments["dialog"],
      case .string(let action)? = command.arguments["action"]
    else {
      throw AppletCommandError(.badArgument, "answering a dialog needs its ID and an action")
    }

    guard let dialog = dialogs.pending.first(where: { $0.tab === owned && $0.eventID == id })
    else {
      throw AppletCommandError(
        .failed,
        "no dialog of this tab is waiting under that ID. It was answered already, by the user or "
          + "by the browser, or it never opened")
    }

    let answer: PageDialog.Answer

    switch (action, dialog.kind, command.arguments["text"]) {
    case ("dismiss", _, nil):
      answer = .dismissed

    case ("dismiss", _, _):
      throw AppletCommandError(.badArgument, "a dismissed dialog takes no text")

    case ("accept", .prompt, .string(let text)?):
      answer = .text(text)

    case ("accept", .prompt(let fallback), nil):
      answer = .text(fallback)

    case ("accept", _, nil):
      answer = .accepted

    case ("accept", _, _):
      throw AppletCommandError(.badArgument, "only a prompt takes text")

    default:
      throw AppletCommandError(.badArgument, "the action must be accept or dismiss")
    }

    if rebuildWaiting.contains(owned.id) {
      rebuild(owned)
    } else {
      dialogs.settle(dialog, answer)
    }

    syncDialog(restoringFocus: false)
    refresh(.none)

    return .immediate(.object([:]))
  }
}
