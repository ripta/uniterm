import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import StatusKit

/// The browser's side of the applet command hook. Shared dispatch has already checked the
/// caller's authority and its browser permission, the schema version, and every argument by the
/// time `perform` runs.
///
/// A controller acts only on tabs it opened. `open` records the caller against the new tab. Every
/// other tab command names its tab through the command's target, and the tab must belong to the
/// same grant.
///
/// The save commands are the exception. `save-tabs` saves every tab of the pane through the user's
/// own save panel, since the user's pick in the panel, not the program, decides that anything is
/// written. It needs pane control alone.
///
/// Each command runs the code of the user's matching action. Only the authority checks and the
/// schemes that no source may load come before it.
extension BrowserApplet: AppletCommandHandling {
  public var commandSchema: AppletCommandSchema { Self.remoteSchema }

  public var capabilities: AppletCapabilitySet { services.capabilities }

  public func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard !closed else { throw AppletCommandError(.notFound, "the pane is closed") }

    eventHub.note(command.caller, standing: command.standing)

    switch command.name {
    case "open":
      return .immediate(try open(command))

    case "navigate":
      let owned = try ownedTab(of: command)
      let text = try typedText(command.arguments["url"])

      guard try navigate(to: text, in: owned, for: command) else {
        throw AppletCommandError(.failed, "the address loaded nothing")
      }

      return .immediate(.object([:]))

    case "reload":
      let owned = try ownedTab(of: command)

      return .immediate(try moved(reload(in: owned), unavailable: "nothing to reload"))

    case "back":
      let owned = try ownedTab(of: command)

      return .immediate(try moved(goBack(in: owned), unavailable: "there is no earlier page"))

    case "forward":
      let owned = try ownedTab(of: command)

      return .immediate(try moved(goForward(in: owned), unavailable: "there is no later page"))

    case "select":
      let owned = try ownedTab(of: command)

      try select(owned, for: command)

      return .immediate(.object([:]))

    case "capabilities":
      return .immediate(capabilities.reply)

    case "save-tabs":
      return try saveTabs(command)

    case "wait-save":
      return try waitSave(command)

    case "discard-save":
      return try discardSave(command)

    case "next-events":
      return try nextEvents(command)

    case "list-frames":
      return .immediate(try listFrames(command))

    case "run-script":
      return try runScript(command)

    case "read-result":
      return try readResult(command)

    case "discard-result":
      return try discardResult(command)

    case "answer-dialog":
      return try answerDialog(command)

    case "pdf":
      return try pdf(command)

    case "find":
      return try find(command)

    case "set-page-settings":
      return try setPageSettings(command)

    case "get-cookies":
      return try getCookies(command)

    case "set-cookie":
      return try setCookie(command)

    case "click":
      return try click(command)

    case "scroll":
      return try scroll(command)

    case "press-key":
      return try pressKey(command)

    case "type-text":
      return try typeText(command)

    case "watch-resource-loads":
      return try watchResourceLoads(command)

    case "watch-network":
      return try watchNetwork(command)

    case "get-response-body":
      return try getResponseBody(command)

    case "watch-console":
      return try watchConsole(command)

    case "add-interception":
      return try addInterception(command)

    case "remove-interception":
      return try removeInterception(command)

    case "continue-request":
      return try continueRequest(command)

    case "mock-response":
      return try mockResponse(command)

    case "fail-request":
      return try failRequest(command)

    case "set-cache-disabled":
      return try setCacheDisabled(command)

    case "set-network-throttle":
      return try setNetworkThrottle(command)

    case "watch-debugger":
      return try watchDebugger(command)

    case "set-breakpoint":
      return try setBreakpoint(command)

    case "remove-breakpoint":
      return try removeBreakpoint(command)

    case "pause":
      return try pauseDebugger(command)

    case "resume":
      return try resumeDebugger(command)

    case "step":
      return try stepDebugger(command)

    case "set-pause-on-exceptions":
      return try setPauseOnExceptions(command)

    case "evaluate-on-frame":
      return try evaluateOnFrame(command)

    case "get-matched-styles":
      return try getMatchedStyles(command)

    case "start-profile":
      return try startProfile(command)

    case "stop-profile":
      return try stopProfile(command)

    case "take-heap-snapshot":
      return try takeHeapSnapshot(command)

    case "watch-raw":
      return try watchRaw(command)

    case "raw-subscribe":
      return try rawSubscribe(command)

    case "send-raw":
      return try sendRaw(command)

    case "next-raw-events":
      return try nextRawEvents(command)

    case "run-gesture-script":
      return try runGestureScript(command)

    case "set-device-scale":
      return try setDeviceScale(command)

    case "set-timezone":
      return try setTimezone(command)

    case "inject-script":
      return try injectScript(command)

    case "remove-injection":
      return try removeInjection(command)

    case "read":
      let owned = try ownedTab(of: command)

      return .immediate(
        .object([
          "url": .string(Self.readAddress(of: owned)),
          "title": .string(String(Self.title(of: owned).prefix(Self.replyTitleLimit))),
        ]))

    default:
      throw AppletCommandError(.unknownCommand, "the browser has no such command")
    }
  }

  /// The address a read answers with: the page on screen, or the last committed address while a
  /// first load has not committed. A blank page reads as an empty address.
  private static func readAddress(of tab: BrowserTab) -> String {
    guard let url = tab.currentURL ?? storedURL(of: tab), !SecurityIndicator.isBlank(url) else {
      return ""
    }

    return url.absoluteString
  }

  /// The longest title a reply carries, in characters. A page chose the title.
  static let replyTitleLimit = 512

  // MARK: Events

  /// A tab's page events past a cursor. With no cursor it answers at once with the newest position,
  /// so a reader made before an action starts from now. This is the one command that may wait.
  private func nextEvents(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    let kinds = BrowserEventKind.visible(to: command.permissions)

    guard !kinds.isEmpty else {
      throw AppletCommandError(
        .permissionMissing,
        "the next-events command needs a permission that covers an event kind, such as browser read"
      )
    }

    var cursor: UInt64?

    if case .number(let number)? = command.arguments["cursor"] { cursor = UInt64(number) }

    var timeout = BrowserEventLimits.defaultWaitMilliseconds

    if case .number(let number)? = command.arguments["timeout-ms"] { timeout = Int(number) }

    return try eventHub.read(tab: owned.id, cursor: cursor, timeout: timeout, kinds: kinds)
  }

  /// The frames of the page a tab shows now, oldest first, as many as one reply carries.
  private func listFrames(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> JSONValue
  {
    let owned = try ownedTab(of: command)

    guard !BrowserEventKind.visible(to: command.permissions).isDisjoint(with: [.frameAppeared])
    else {
      throw AppletCommandError(
        .permissionMissing,
        "the list-frames command needs a permission that covers frames, such as browser read")
    }

    var listed: [JSONValue] = []
    var size = 0

    for frame in owned.frames.live where frame.isMain || frame.parent != nil {
      var fields: [String: JSONValue] = [
        "frame": .string(frame.id), "origin": .string(frame.origin), "main": .bool(frame.isMain),
      ]

      if let parent = frame.parent { fields["parent"] = .string(parent) }

      let weight = BrowserEvent.size(of: fields)

      guard listed.count < Self.listedFrameLimit, size + weight <= Self.listedFrameBytes else {
        break
      }

      listed.append(.object(fields))
      size += weight
    }

    return .object(["frames": .array(listed)])
  }

  /// The most frames one list-frames reply names, and the most bytes it counts for.
  static let listedFrameLimit = 128
  static let listedFrameBytes = 32 * 1024

  // MARK: Opening

  private func open(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> JSONValue {
    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the open command needs a grant to act under")
    }

    let text = try typedText(command.arguments["url"])

    var made: (id: AppletTabID, start: UInt64)?

    // The tab, its focus moves, and its load are one opening. A tab's own keyboard moves spend no
    // keyboard turn, since the command takes one kind.
    let opened = try host?.applet(self, take: .opening, for: command.budget) {
      guard let id = openTab(startingIn: nil), let opened = tabByID[id]
      else { return false }

      setOwner(caller, for: id)

      if command.ownsPaneGroup { opened.markOpenedByGroupOwner() }

      // The buffer starts here, so a reader that starts from this cursor sees the load below.
      let start = eventHub.log(for: id)?.newest ?? 0

      refresh(.changed(opened.id))

      // The text passed every check in `typedText`, so a false answer is not expected. The caller
      // still gets the reference, since it owns the tab that now exists.
      commit(address: text, in: opened, caller: .program)

      made = (id, start)

      return true
    }

    guard opened == true, let made else {
      throw AppletCommandError(.notFound, "the pane is closed")
    }

    return .object(["tab": .string(made.id.replyText), "cursor": .number(Double(made.start))])
  }

  /// Loads an address in a tab. A load into the tab on screen takes the keyboard when the page did
  /// not hold it, so that load goes through the gate under the keyboard kind. A load that moves
  /// nothing, such as one into a tab off screen, an address for another app, or a page that
  /// already holds the keyboard, spends nothing and is never refused.
  private func navigate(
    to text: String, in owned: BrowserTab, for command: ValidatedAppletCommand
  ) throws(AppletCommandError) -> Bool {
    let view = owned.webView

    guard owned === tab, let window = view.window, !holdsKeyboard(view, in: window),
      loadsAnAddress(text)
    else { return commit(address: text, in: owned, caller: .program) }

    var loaded = false

    let moved = try host?.applet(self, take: .keyboard, for: command.budget) {
      loaded = commit(address: text, in: owned, caller: .program)

      return loaded && holdsKeyboard(view, in: window)
    }

    if moved == nil {
      throw AppletCommandError(.failed, "uniterm is closing this window")
    }

    return loaded
  }

  /// True when typed text starts a load, which ends with the keyboard in the page.
  private func loadsAnAddress(_ text: String) -> Bool {
    switch AddressPolicy.resolve(text) {
    case .load, .search: return true
    case .empty, .handoff, .refused: return false
    }
  }

  /// Shows a tab, as a click on it does. Showing the tab that is already shown moves nothing, so it
  /// spends nothing. Any other change of selection takes a selection turn.
  private func select(_ owned: BrowserTab, for command: ValidatedAppletCommand)
    throws(AppletCommandError)
  {
    guard let index = position(of: owned) else { return }

    guard index != selectedIndex else { return selectTab(at: index) }

    let moved = try host?.applet(self, take: .selection, for: command.budget) {
      selectTab(at: index)

      return selectedIndex == index
    }

    guard moved == true else { throw AppletCommandError(.failed, "the tab could not be selected") }
  }

  // MARK: Checks

  /// The tab the command names, when this grant opened it.
  func ownedTab(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> BrowserTab
  {
    let id = try namedTab(of: command)

    guard let tab = tabByID[id] else {
      throw AppletCommandError(.notFound, "the tab is not open in that pane")
    }

    guard let caller = command.caller, tabOwners[id] == caller else {
      throw AppletCommandError(
        .notOwned, "this controller did not open that tab, so it cannot act on it")
    }

    return tab
  }

  /// The tab a command names. A program names it by identity, in the target of a script's call or
  /// in the `tab-id` of a driver's frame, and the window resolves it before the command arrives.
  private func namedTab(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletTabID
  {
    guard let tab = command.tab else {
      throw AppletCommandError(
        .badArgument, "the \(command.name) command acts on one tab, so it must name one")
    }

    return tab
  }

  /// The text of an address argument. Whatever the typed-address path would refuse is refused
  /// here, before any tab opens or loads, as the address bar marks an invalid address.
  private func typedText(_ value: JSONValue?) throws(AppletCommandError) -> String {
    guard case .string(let text)? = value else {
      throw AppletCommandError(.badArgument, "the url is missing")
    }

    switch AddressPolicy.resolve(text) {
    case .refused(let refusal):
      throw AppletCommandError(.badArgument, refusal.message(for: text))

    case .empty:
      throw AppletCommandError(.badArgument, "the url is empty")

    case .search(let query):
      guard services.searchEngine().searchURL(for: query) != nil else {
        throw AppletCommandError(.badArgument, SchemeRefusal.notAnAddress.message(for: text))
      }

      return text

    case .load, .handoff:
      return text
    }
  }

  private func moved(_ move: HistoryMove, unavailable: String) throws(AppletCommandError)
    -> JSONValue
  {
    switch move {
    case .moved:
      return .object([:])

    case .unavailable:
      throw AppletCommandError(.failed, unavailable)

    case .refused(let refusal, let address):
      throw AppletCommandError(.failed, refusal.message(for: address))
    }
  }

  // MARK: Owners

  /// A new generation of control ends every grant, so no tab stays owned across it.
  public func controlDidChange(_ control: PaneControl) {
    guard control.generation != controlGeneration else { return }

    controlGeneration = control.generation

    eventHub.controlChanged()
    releaseOwnedTabs()
  }

  public func adoptFirstTab(for caller: AppletCaller) {
    guard !closed else { return }

    setOwner(caller, for: tab.id)
    tab.markOpenedByGroupOwner()
    refresh(.changed(tab.id))
  }

  public func markFirstTabOpenedByGroupOwner() {
    guard !closed else { return }

    tab.markOpenedByGroupOwner()
  }

  public func handMarkedTabs(to caller: AppletCaller) {
    guard !closed else { return }

    let marked = tabs.filter { $0.record.openedByGroupOwner }.map(\.id)

    guard !marked.isEmpty else { return }

    setOwners(caller, for: marked)
    refresh(.changed(Set(marked)))
  }

  public var markedTabTitles: [String] {
    tabs.filter { $0.record.openedByGroupOwner }.map { Self.title(of: $0) }
  }

  public var tabOpenCommand: String { "open" }

  public func tabOwner(of tab: AppletTabID) -> AppletCaller? {
    tabOwners[tab]
  }

  public func grantDidEnd(_ caller: AppletCaller) {
    let marked = endRun(of: caller)
    let owned = ownedTabs(of: caller)

    setOwners(nil, for: owned)
    refresh(.changed(Set(owned).union(marked.map(\.id))))
  }

  private func releaseOwnedTabs() {
    let marked = endRun(of: nil)
    let owned = Array(ownerTable.keys)

    setOwners(nil, for: owned)
    refresh(.changed(Set(owned).union(marked.map(\.id))))
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority
    refresh(.all)
  }

  public func hostBadgeReachDidChange(_ width: CGFloat) {
    content.badgeReach = width
  }

  public var programOpenRefusal: String? {
    "a browser pane opens tabs with its open command, which needs the browser-navigation permission"
  }

  // MARK: Schema

  /// The browser's remote commands, at schema 0.0.
  ///
  /// Open and the tab commands need browser navigation, and read needs browser read. The
  /// capabilities command and the save commands need no power beyond pane control, and name the
  /// pane.
  ///
  /// Only next-events, next-raw-events, and wait-save may wait. The commands after open act on the
  /// tab the command's target names.
  public nonisolated static let remoteSchema = AppletCommandSchema(
    appletType: BrowserDescription.typeID, version: AppletSchemaVersion(0, 0),
    commands: [
      AppletMessageSchema(
        name: "open",
        summary:
          "Opens a tab as the New Tab command does, selects it, and loads the address as if it were typed into the address bar. Names the pane, since it makes a tab. Answers with the tab's identity.",
        arguments: urlArguments,
        example: .object(["url": .string("https://example.com/")]),
        requires: .browserNavigation, actsOnPane: true, takes: .opening),
      AppletMessageSchema(
        name: "navigate",
        summary:
          "Loads an address in a tab this controller opened, as if it were typed into the address bar. Text that is not an address searches, and an address for another app asks first.",
        arguments: urlArguments,
        example: .object(["url": .string("https://example.com/next")]),
        requires: .browserNavigation, takes: .keyboard),
      AppletMessageSchema(
        name: "reload",
        summary:
          "Reloads a tab this controller opened, as the Reload button does. A page that came from a form asks the user first.",
        requires: .browserNavigation),
      AppletMessageSchema(
        name: "back",
        summary:
          "Goes back one page in a tab this controller opened, as the Back button does. A page that came from a form asks the user first.",
        requires: .browserNavigation),
      AppletMessageSchema(
        name: "forward",
        summary:
          "Goes forward one page in a tab this controller opened, as the Forward button does. A page that came from a form asks the user first.",
        requires: .browserNavigation),
      AppletMessageSchema(
        name: "select",
        summary:
          "Shows a tab this controller opened, as a click on its tab does.",
        requires: .browserNavigation, takes: .selection),
      AppletMessageSchema(
        name: "read",
        summary:
          "Answers with the address and title of a tab this controller opened. An address may carry a token.",
        example: .object([:]), requires: .browserRead),
      AppletMessageSchema(
        name: "next-events",
        summary:
          "Answers with the page events of a tab this controller opened that come after a cursor, the new cursor, and how many events were dropped before they were read. With no cursor it answers at once with the newest position and no events, and with a changed key, the number of the tab's latest change of control, when it has one. With one, it answers at once when an event is waiting and otherwise after the timeout. A pane's change of control, such as the user's Disconnect and Enable, takes a number of its own in the same numbering as the events. A cursor below that number, and a call waiting at the change, are refused as ended, with the change and its number named. Navigation events carry addresses, which may carry a token.",
        arguments: AppletObjectSchema([
          "cursor": .init(.integer(minimum: 0, maximum: 9_007_199_254_740_991), required: false),
          "timeout-ms": .init(
            .integer(minimum: 0, maximum: BrowserEventLimits.maximumWaitMilliseconds),
            required: false),
        ]),
        example: .object(["cursor": .number(0), "timeout-ms": .number(5000)]), mayWait: true,
        requires: .browserRead,
        orAny: [
          .browserScript, .paneCapture, .browserCookies, .browserNetworkRead, .browserConsole,
          .browserNetworkControl, .browserDebug,
        ],
        capability: "browser/events"),
      AppletMessageSchema(
        name: "list-frames",
        summary:
          "Answers with the frames of the page a tab this controller opened shows now, each with its ID, origin, and parent. An origin may name a site the page embeds.",
        example: .object([:]), requires: .browserRead, orAny: [.browserScript],
        capability: "browser/frames"),
      AppletMessageSchema(
        name: "run-script",
        summary:
          "Runs JavaScript in a tab this controller opened, and answers at once with a handle. The page's value or its error is read under the handle with read-result, after a script-finished event names it. The script runs as the body of an async function, so it may await and return, and its named arguments bind as variables. It runs in an isolated controller world unless world is page. It can read and change anything the page shows, signed in as the user. Name a frame by an ID from list-frames to run in it.",
        arguments: AppletObjectSchema([
          "source": .init(.string(maxBytes: 16 * 1024)),
          "arguments": .init(.json(maxBytes: 16 * 1024, maxDepth: 8), required: false),
          "frame": .init(.string(maxBytes: 32), required: false),
          "world": .init(.choice(ScriptWorld.allCases.map(\.rawValue)), required: false),
        ]),
        example: .object([
          "source": .string("return document.title + suffix"),
          "arguments": .object(["suffix": .string("!")]),
        ]),
        requires: .browserScript, capability: "browser/run-script"),
      AppletMessageSchema(
        name: "read-result",
        summary:
          "Reads one chunk of a result kept under a handle, from a byte offset, and answers with the bytes and the offset. A chunk holds at most the ceiling for the caller, and may hold fewer, so the next offset is the offset plus the bytes returned. A result not finished yet answers with pending. A script that raised an error, or whose result was refused, answers with the error. A completed read keeps the result, so a chunk may be read again. A script reads Janet data notation, and an exec driver reads JSON, as base64 in the data field.",
        arguments: AppletObjectSchema([
          "handle": .init(.string(maxBytes: 32)),
          "offset": .init(.integer(minimum: 0, maximum: 1 << 40), required: false),
        ]),
        example: .object(["handle": .string("h1"), "offset": .number(0)]),
        requires: .browserScript,
        orAny: [
          .browserCookies, .paneCapture, .browserNetworkRead, .browserDebug, .browserInspectorRaw,
        ],
        capability: "browser/run-script"),
      AppletMessageSchema(
        name: "discard-result",
        summary:
          "Frees the result kept under a handle, which frees a slot of the tab's handle cap.",
        arguments: AppletObjectSchema(["handle": .init(.string(maxBytes: 32))]),
        example: .object(["handle": .string("h1")]),
        requires: .browserScript,
        orAny: [
          .browserCookies, .paneCapture, .browserNetworkRead, .browserDebug, .browserInspectorRaw,
        ],
        capability: "browser/run-script"),
      AppletMessageSchema(
        name: "answer-dialog",
        summary:
          "Answers an alert, a confirmation, or a prompt that a tab this controller opened raised, by the ID its dialog-opened event carries. Accepting a prompt may carry the text to answer with, and with none it answers with the prompt's own default. The user sees the dialog as well, and the first answer wins, so a dialog the user answered first, or one the browser dismissed at once, answers with an error. A tab that is not selected holds back only the user's view of its dialog.",
        arguments: AppletObjectSchema([
          "dialog": .init(.string(maxBytes: 32)),
          "action": .init(.choice(["accept", "dismiss"])),
          "text": .init(.string(maxBytes: 4096), required: false),
        ]),
        example: .object(["dialog": .string("d1"), "action": .string("accept")]),
        requires: .browserScript, capability: "browser/dialogs"),
      AppletMessageSchema(
        name: "inject-script",
        summary:
          "Adds a script to a tab this controller opened, run at document start or end, in the main frame or in every frame, on loads that start after the reply. It lasts until it is removed, the run ends, or the grant is revoked. It runs in an isolated controller world unless world is page. Answers with an ID for remove-injection.",
        arguments: AppletObjectSchema([
          "source": .init(.string(maxBytes: 16 * 1024)),
          "at": .init(.choice(["start", "end"])),
          "frames": .init(.choice(["main", "all"])),
          "world": .init(.choice(ScriptWorld.allCases.map(\.rawValue)), required: false),
        ]),
        example: .object([
          "source": .string("window.addEventListener('load', function () {})"),
          "at": .string("start"), "frames": .string("main"),
        ]),
        requires: .browserScript, capability: "browser/inject-script"),
      AppletMessageSchema(
        name: "remove-injection",
        summary:
          "Removes an injection this controller added. It applies to loads that start after the reply. The tab's other scripts stay.",
        arguments: AppletObjectSchema(["injection": .init(.string(maxBytes: 32))]),
        example: .object(["injection": .string("i1")]),
        requires: .browserScript, capability: "browser/inject-script"),
      AppletMessageSchema(
        name: "pdf",
        summary:
          "Writes the whole page of a tab this controller opened as one PDF page, and answers at once with a handle. The document is read under the handle with read-result, after a capture-finished event names it, as raw bytes in chunks. A page that waits on a dialog of its own is refused, and a result over the per-result or per-run byte cap reads as an error. The PDF shows everything the page shows, signed in as the user.",
        example: .object([:]), requires: .paneCapture, capability: "browser/pdf"),
      AppletMessageSchema(
        name: "find",
        summary:
          "Looks for text in the page of a tab this controller opened, and answers at once with a handle. Its result, whether a match was found, is read under the handle with read-result, after a capture-finished event names it. A match is selected in the page and scrolled into view, so find changes what the tab shows. Repeated finds reveal any text the page holds.",
        arguments: AppletObjectSchema([
          "text": .init(.string(maxBytes: 1024)),
          "case-sensitive": .init(.boolean, required: false),
          "backwards": .init(.boolean, required: false),
          "wraps": .init(.boolean, required: false),
        ]),
        example: .object(["text": .string("needle")]), requires: .paneCapture,
        capability: "browser/find"),
      AppletMessageSchema(
        name: "set-page-settings",
        summary:
          "Changes how a tab this controller opened identifies itself and renders: its user agent, its page zoom, and whether it matches print media. Name at least one. An empty user agent restores the browser's own. The settings last until the run ends or the grant is revoked, never reach the saved layout, and apply to loads that start after the reply. Answers with the settings now in force.",
        arguments: AppletObjectSchema([
          "user-agent": .init(.string(maxBytes: PageSettings.userAgentBytes), required: false),
          "zoom": .init(
            .number(
              minimum: PageSettings.zoomRange.lowerBound, maximum: PageSettings.zoomRange.upperBound
            ),
            required: false),
          "print-media": .init(.boolean, required: false),
        ]),
        example: .object(["zoom": .number(1.5)]), requires: .browserNavigation,
        capability: "browser/page-settings"),
      AppletMessageSchema(
        name: "get-cookies",
        summary:
          "Reads the cookies an origin sees, HttpOnly ones included, and answers at once with a handle. The origin must be one a tab this controller opened has loaded. Any other origin is refused. The list is read under the handle with read-result, after a cookies-finished event names it, as an array of cookies with their name, value, domain, host-only flag, path, secure and http-only flags, same-site policy, and expiry, which is null for a session cookie. A cookie shows when its domain matches the origin's host and a secure cookie meets an https origin. A path is not matched. The values are session cookies and work outside uniterm.",
        arguments: AppletObjectSchema(["origin": .init(.string(maxBytes: 2048))]),
        example: .object(["origin": .string("https://example.com")]),
        requires: .browserCookies, capability: "browser/cookie-store"),
      AppletMessageSchema(
        name: "set-cookie",
        summary:
          "Writes one cookie for an origin a tab this controller opened has loaded, and answers at once with a handle. Any other origin is refused. The cookie belongs to the origin's host alone, and is never sent to its subdomains or siblings. A domain argument is refused, even the host's own, since a cookie with a domain would reach hosts the controller's tabs have not loaded. A secure cookie needs an https origin. The path is / unless given. With no expires the cookie lasts until the browser quits, and an expires in the past is refused, since an expired cookie would not remove the one the store holds. The platform cuts a life past about 400 days down to 400. The cookie goes into the browser's own store, so it stays after the run ends and the browser's tabs send it. The handle's result is the cookie as written, read with read-result after a cookies-finished event names it.",
        arguments: AppletObjectSchema([
          "origin": .init(.string(maxBytes: 2048)),
          "name": .init(.string(maxBytes: CookieRules.nameBytes)),
          "value": .init(.string(maxBytes: CookieRules.valueBytes)),
          "domain": .init(.string(maxBytes: CookieRules.domainBytes), required: false),
          "path": .init(.string(maxBytes: CookieRules.pathBytes), required: false),
          "secure": .init(.boolean, required: false),
          "http-only": .init(.boolean, required: false),
          "same-site": .init(.choice(["lax", "strict"]), required: false),
          "expires": .init(
            .number(minimum: 0, maximum: 253_402_300_799), required: false),
        ]),
        example: .object([
          "origin": .string("https://example.com"), "name": .string("theme"),
          "value": .string("dark"),
        ]),
        requires: .browserCookies, capability: "browser/cookie-store"),
      AppletMessageSchema(
        name: "click",
        summary:
          "Clicks a point of the page of a tab this controller opened, as the user's click does, and answers at once. The point is in points from the top-left corner of the page, and must lie inside it. The click moves keyboard focus to the tab, and the page sees trusted mouse events with user activation. A count of 2 or 3 is a double or triple click. The tab must be the selected one. A page may open a pop-up, write the clipboard, enter fullscreen, or play sound for a click, and a link or a download the click starts goes through the same gates as the user's.",
        arguments: AppletObjectSchema([
          "x": .init(.number(minimum: 0, maximum: 100_000)),
          "y": .init(.number(minimum: 0, maximum: 100_000)),
          "count": .init(
            .integer(minimum: 1, maximum: TrustedInput.maximumClicks), required: false),
        ]),
        example: .object(["x": .number(120), "y": .number(80)]), requires: .browserInput,
        capability: "browser/pointer-input", takes: .keyboard),
      AppletMessageSchema(
        name: "scroll",
        summary:
          "Scrolls the page of a tab this controller opened with a scroll wheel at a point, as the user's wheel does, and answers at once. The deltas are in points, and a positive delta-y scrolls down and a positive delta-x scrolls right. The tab must be the selected one. The scroll moves keyboard focus to the tab, and the page sees a trusted wheel event. A scroll sent before the page's first frame has been committed may be dropped by WebKit with no sign, and the reply still says it was sent.",
        arguments: AppletObjectSchema([
          "x": .init(.number(minimum: 0, maximum: 100_000)),
          "y": .init(.number(minimum: 0, maximum: 100_000)),
          "delta-x": .init(
            .number(minimum: -TrustedInput.maximumScroll, maximum: TrustedInput.maximumScroll),
            required: false),
          "delta-y": .init(
            .number(minimum: -TrustedInput.maximumScroll, maximum: TrustedInput.maximumScroll),
            required: false),
        ]),
        example: .object(["x": .number(120), "y": .number(80), "delta-y": .number(400)]),
        requires: .browserInput, capability: "browser/pointer-input", takes: .keyboard),
      AppletMessageSchema(
        name: "press-key",
        summary:
          "Presses and releases one key in a tab this controller opened, as the user's key does, and answers at once. The key is one character or a name: enter, tab, escape, backspace, delete, space, an arrow, home, end, page-up, or page-down. Modifiers are shift, alt, and control. A command key is refused, since a command key is a window or menu key, which no program's input reaches. A tab that does not hold keyboard focus takes it first, and when it cannot, nothing is sent. The tab must be the selected one. The page sees trusted key events with user activation.",
        arguments: AppletObjectSchema([
          "key": .init(.string(maxBytes: 32)),
          "modifiers": .init(
            .array(of: .choice(TrustedInput.modifierNames), maxCount: 4), required: false),
        ]),
        example: .object(["key": .string("enter")]), requires: .browserInput,
        capability: "browser/key-input", takes: .keyboard),
      AppletMessageSchema(
        name: "type-text",
        summary:
          "Types text into a tab this controller opened, one key press per character, as the user's keys do, and answers at once. A newline is the enter key and a tab is the tab key. The text is at most \(TrustedInput.maximumText) characters. A tab that does not hold keyboard focus takes it first, and when it cannot, nothing is sent. The tab must be the selected one. The page sees trusted key events with user activation, so a form field shows the text as if the user typed it.",
        arguments: AppletObjectSchema([
          "text": .init(.string(maxBytes: TrustedInput.maximumText * 16))
        ]),
        example: .object(["text": .string("hello")]), requires: .browserInput,
        capability: "browser/key-input", takes: .keyboard),
      AppletMessageSchema(
        name: "watch-resource-loads",
        summary:
          "Starts or stops the report of the resource loads of a tab this controller opened. Each load that completes becomes a resource-loaded page event, once, with its address, method, type, status, content type, whether the cache answered, any error, and the frame. It carries no headers and no body. The event reaches a next-events call only for a caller that holds browser network read. Loads are not watched until this command starts it, so the tab's navigation events are never crowded out, and a flood drops the oldest events and counts them. A page a tab opens is never watched. Watching ends with the run, and is never saved. Answers with whether the tab is watched now.",
        arguments: AppletObjectSchema(["enabled": .init(.boolean, required: false)]),
        example: .object(["enabled": .bool(true)]), requires: .browserNetworkRead,
        capability: "browser/resource-loads"),
      AppletMessageSchema(
        name: "watch-console",
        summary:
          "Starts or stops the report of the console of a tab this controller opened. It opens a hidden Web Inspector on the tab and turns on its developer tools support, so the page's context menu offers Inspect Element while the watch runs. Each console message becomes a console-message page event, and each error the page does not catch becomes an uncaught-exception event, with the level, source, text cut to 1024 bytes, the script address and position, up to 8 arguments as text, and up to 4 stack frames. A dedicated worker the page started after the watch began is reported with its worker ID. A shared worker, a service worker, and a worker with unknown ownership report nothing. Messages from before the watch are not reported. A console-watch event reports that the watch is ready, that events were lost, and why it stopped, such as when the user opens Web Inspector on the tab. A stopped watch starts again only by this command. At most 4 tabs are watched at once. The events reach a next-events call only for a caller that holds browser console. Watching ends with the run, and is never saved. Answers with whether the tab is watched now.",
        arguments: AppletObjectSchema(["enabled": .init(.boolean, required: false)]),
        example: .object(["enabled": .bool(true)]), requires: .browserConsole,
        capability: "browser/console"),
      AppletMessageSchema(
        name: "watch-network",
        summary:
          "Starts or stops the report of the network of a tab this controller opened. It opens a hidden Web Inspector on the tab and turns on its developer tools support, so the page's context menu offers Inspect Element while the watch runs. Each request becomes a network-request event, each response a network-response event, and each end or failure a network-finished event. They carry the address, method, type, status, and the request and response headers, including cookies and authorization, as name and value pairs cut to 32 headers, 64-byte names, 512-byte values, and 4 KiB together, with the full count beside them. A request body is reported as its size only. Each event names its request by an opaque reference that get-response-body takes. A request a page's dedicated worker made arrives as a page request. Loads from before the watch are not reported, and neither are WebSockets. A network-watch event reports that the watch is ready, that events were lost, and why it stopped, such as when the user opens Web Inspector on the tab. A stopped watch starts again only by this command. At most 4 tabs hold a hidden inspector at once, for the console or the network. The events reach a next-events call only for a caller that holds browser network read. Watching ends with the run, and is never saved. Answers with whether the tab is watched now.",
        arguments: AppletObjectSchema(["enabled": .init(.boolean, required: false)]),
        example: .object(["enabled": .bool(true)]), requires: .browserNetworkRead,
        capability: "browser/network-read"),
      AppletMessageSchema(
        name: "get-response-body",
        summary:
          "Reads the body of one finished request of a watched tab, by the reference an event gave, and answers with a result handle at once. The body is decoded, as text or as bytes. A body past 2 MiB, or past 8 MiB for a binary response to a fetch or an XHR, a body whose size is not known, and a response that has not finished are refused before anything is fetched, and so is a reference from another run, another page, or an earlier watch. A body WebKit no longer holds is an expired result, and the request is never made again. One body is read at a time on a tab, and the run keeps at most 32 MiB of results together with the bodies in flight. A body-finished event names the handle, the size, and whether it is text, or why it failed. Read the bytes with read-result, and free them with discard-result.",
        arguments: AppletObjectSchema(["request": .init(.string(maxBytes: 64))]),
        example: .object(["request": .string("r1")]), requires: .browserNetworkRead,
        capability: "browser/network-read"),
      AppletMessageSchema(
        name: "add-interception",
        summary:
          "Adds a rule that holds the requests of a tab this controller opened whose whole address is the url, or with regex true whose address matches that regular expression anywhere. A rule at the request stage holds a request before it is sent, and one at the response stage holds it after the server answered. Answers with the rule's reference at once. A held request becomes a network-intercepted event with an intercept reference, its stage, rule, address, and method or status, and waits for continue-request, mock-response, or fail-request. A request nobody answers within 30 seconds continues unmodified, and a late answer is refused as expired. A rule applies once its network-control event reports rule-ready. A rule that WebKit or the frontend refuses, such as a pattern it cannot compile, is reported as rule-failed and is gone. After a cross-site navigation swaps the page, requests pass unheld until a reapplied event arrives. A regular expression matches anywhere in the address. An address over 2048 characters is not matched and continues, and a pathological pattern can stall interception. At most 32 rules, each pattern at most 2048 bytes, and at most 64 requests held at once, past which a request continues at once and is counted as lost. Control opens a hidden Web Inspector on the tab and turns on its developer tools support, so the page's context menu offers Inspect Element until the run ends. It ends with the run, a replaced view, or the user opening Web Inspector, and is never saved. A network-control event reports ready, rule-ready, rule-failed, lost, expired, answer-failed, cache-ready, cache-failed, reapplied, and stopped with a reason. The events reach a next-events call only for a caller that holds browser network control.",
        arguments: AppletObjectSchema([
          "url": .init(.string(maxBytes: NetworkControlLimits.patternBytes)),
          "stage": .init(.choice(["request", "response"]), required: false),
          "regex": .init(.boolean, required: false),
          "case-sensitive": .init(.boolean, required: false),
        ]),
        example: .object(["url": .string("https://example.test/api"), "stage": .string("request")]),
        requires: .browserNetworkControl, capability: "browser/network-control"),
      AppletMessageSchema(
        name: "remove-interception",
        summary:
          "Removes a rule that add-interception returned. A request the rule already holds stays held until it is answered or its time runs out. A request sent after the removal is never held by it.",
        arguments: AppletObjectSchema(["rule": .init(.string(maxBytes: 64))]),
        example: .object(["rule": .string("1-1/ru1")]), requires: .browserNetworkControl,
        capability: "browser/network-control"),
      AppletMessageSchema(
        name: "continue-request",
        summary:
          "Lets a held request go on, by the reference of its network-intercepted event, and answers at once. With no other argument it goes on unchanged. At the request stage, url, method, post-data, set-headers as pairs of name and value, and remove-headers as names change it. A header edit applies on top of the request's own headers, at most 16 edits. A held response cannot be changed, only replaced by mock-response. A reference from another run, another page, or an earlier control, and one whose time ran out, is refused as expired. A refusal from WebKit after the answer is a network-control event with answer-failed.",
        arguments: AppletObjectSchema([
          "intercept": .init(.string(maxBytes: 64)),
          "url": .init(.string(maxBytes: NetworkLimits.urlBytes), required: false),
          "method": .init(.string(maxBytes: NetworkLimits.methodBytes), required: false),
          "post-data": .init(
            .string(maxBytes: NetworkControlLimits.postDataBytes), required: false),
          "set-headers": .init(
            .array(
              of: .array(of: .string(maxBytes: NetworkLimits.headerValueBytes), maxCount: 2),
              maxCount: NetworkControlLimits.editedHeaders), required: false),
          "remove-headers": .init(
            .array(
              of: .string(maxBytes: NetworkLimits.headerNameBytes),
              maxCount: NetworkControlLimits.editedHeaders), required: false),
        ]),
        example: .object(["intercept": .string("1-1/i1")]), requires: .browserNetworkControl,
        capability: "browser/network-control"),
      AppletMessageSchema(
        name: "mock-response",
        summary:
          "Answers a held request with a response the controller writes, by the reference of its network-intercepted event, and answers at once. At the request stage the server never sees the request. At the response stage the page gets this response in place of the server's. The body is text or base64, each at most 16 KiB decoded. Headers are pairs of name and value, at most 16. The type defaults to text/plain.",
        arguments: AppletObjectSchema([
          "intercept": .init(.string(maxBytes: 64)),
          "status": .init(.integer(minimum: 100, maximum: 599)),
          "status-text": .init(.string(maxBytes: NetworkLimits.statusTextBytes), required: false),
          "mime": .init(.string(maxBytes: NetworkLimits.mimeBytes), required: false),
          "headers": .init(
            .array(
              of: .array(of: .string(maxBytes: NetworkLimits.headerValueBytes), maxCount: 2),
              maxCount: NetworkControlLimits.editedHeaders), required: false),
          "body": .init(.string(maxBytes: NetworkControlLimits.mockBodyBytes), required: false),
          "base64": .init(
            .string(maxBytes: (NetworkControlLimits.mockBodyBytes / 3 + 1) * 4), required: false),
        ]),
        example: .object([
          "intercept": .string("1-1/i1"), "status": .number(200), "body": .string("ok"),
        ]), requires: .browserNetworkControl, capability: "browser/network-control"),
      AppletMessageSchema(
        name: "fail-request",
        summary:
          "Fails a request held at the request stage, by the reference of its network-intercepted event, so the page sees a network error and the server never sees the request. Answers at once. The error is general, access-control, cancellation, or timeout. A response cannot be failed, only replaced by mock-response.",
        arguments: AppletObjectSchema([
          "intercept": .init(.string(maxBytes: 64)),
          "error": .init(
            .choice(InterceptFailure.allCases.map(\.rawValue)), required: false),
        ]),
        example: .object(["intercept": .string("1-1/i1"), "error": .string("general")]),
        requires: .browserNetworkControl, capability: "browser/network-control"),
      AppletMessageSchema(
        name: "set-cache-disabled",
        summary:
          "Turns the cache off for the page of a tab this controller opened with true, turns it on with false, and gives it back to the inspector's own setting with no argument. The hidden inspector keeps storage of its own, so the user's Disable Caches choice in Web Inspector never reaches the tab. It reaches this tab alone, ends with the run, and is never saved. Answers at once with the setting asked for.",
        arguments: AppletObjectSchema(["disabled": .init(.boolean, required: false)]),
        example: .object(["disabled": .bool(true)]), requires: .browserNetworkControl,
        capability: "browser/network-control"),
      AppletMessageSchema(
        name: "set-network-throttle",
        summary:
          "Would slow the network of a tab this controller opened. This build refuses the command as unsupported, naming the capability, since this WebKit's inspector protocol has no command for it.",
        arguments: AppletObjectSchema([
          "latency-ms": .init(.integer(minimum: 0, maximum: 60_000), required: false),
          "download-kbps": .init(.integer(minimum: 0, maximum: 10_000_000), required: false),
          "upload-kbps": .init(.integer(minimum: 0, maximum: 10_000_000), required: false),
          "offline": .init(.boolean, required: false),
        ]),
        example: .object(["latency-ms": .number(200)]), requires: .browserNetworkControl,
        capability: "browser/network-throttle"),
      AppletMessageSchema(
        name: "watch-debugger",
        summary:
          "Starts or stops controller debugging of a tab this controller opened. It opens a hidden Web Inspector on the tab and turns on its developer tools support, so the page's context menu offers Inspect Element. A debugger event with state ready says the frontend is up, and breakpoints and pauses work from then on. A page's own debugger statement never pauses it, and a pause nobody asked for resumes at once. A paused page resumes at 30 seconds, when the user presses Resume or Stop in the pane, and when the run ends. After that, debugging stays off until this command starts it again. With enabled false it stops debugging and resumes the page.",
        arguments: AppletObjectSchema(["enabled": .init(.boolean, required: false)]),
        example: .object(["enabled": .bool(true)]), requires: .browserDebug,
        capability: "browser/debugger"),
      AppletMessageSchema(
        name: "set-breakpoint",
        summary:
          "Sets a breakpoint at a line of a script of a tab this controller debugs, by the script's whole address or by a regular expression that its address matches, and answers with a reference at once. A debugger event with state breakpoint-resolved says WebKit found the line. A regular expression runs in the page's process, so a backtracking one can stall the page.",
        arguments: AppletObjectSchema([
          "url": .init(.string(maxBytes: DebugLimits.patternBytes), required: false),
          "url-regex": .init(.string(maxBytes: DebugLimits.patternBytes), required: false),
          "line": .init(.integer(minimum: 0, maximum: 2_147_483_647)),
          "column": .init(.integer(minimum: 0, maximum: 2_147_483_647), required: false),
        ]),
        example: .object(["url": .string("https://example.test/app.js"), "line": .number(10)]),
        requires: .browserDebug, capability: "browser/debugger"),
      AppletMessageSchema(
        name: "remove-breakpoint",
        summary: "Removes a breakpoint that set-breakpoint returned.",
        arguments: AppletObjectSchema(["breakpoint": .init(.string(maxBytes: 64))]),
        example: .object(["breakpoint": .string("1-1/b1")]), requires: .browserDebug,
        capability: "browser/debugger"),
      AppletMessageSchema(
        name: "pause",
        summary:
          "Asks a tab this controller debugs to pause at its next statement. The pause arrives as a debugger-paused event.",
        example: .object([:]), requires: .browserDebug, capability: "browser/debugger"),
      AppletMessageSchema(
        name: "resume",
        summary:
          "Resumes a paused tab this controller debugs. A later pause starts a new 30-second period.",
        example: .object([:]), requires: .browserDebug, capability: "browser/debugger"),
      AppletMessageSchema(
        name: "step",
        summary:
          "Steps a paused tab this controller debugs over, into, or out of a call. The next pause arrives as a debugger-paused event, and the 30-second period of the pause keeps running.",
        arguments: AppletObjectSchema([
          "kind": .init(.choice(DebugStep.allCases.map(\.rawValue)))
        ]),
        example: .object(["kind": .string("over")]), requires: .browserDebug,
        capability: "browser/debugger"),
      AppletMessageSchema(
        name: "set-pause-on-exceptions",
        summary:
          "Pauses a tab this controller debugs on no exception, on uncaught ones, or on every one.",
        arguments: AppletObjectSchema([
          "state": .init(.choice(DebugExceptions.allCases.map(\.rawValue)))
        ]),
        example: .object(["state": .string("uncaught")]), requires: .browserDebug,
        capability: "browser/debugger"),
      AppletMessageSchema(
        name: "evaluate-on-frame",
        summary:
          "Evaluates an expression in a frame of the current pause, by the frame's index in the debugger-paused event, and answers with a result handle at once. The page's code runs signed in as the user, so it needs browser script as well as browser debug, and the tab is rebuilt when the run ends. The result is read with read-result after a debugger event with state result names it. It is a string up to 4,096 characters, a number, a boolean, or a tag that names the type of an object, never the object. With gesture true the page sees user activation, which needs browser input as well.",
        arguments: AppletObjectSchema([
          "frame": .init(.integer(minimum: 0, maximum: DebugLimits.frames - 1)),
          "expression": .init(.string(maxBytes: DebugLimits.expressionBytes)),
          "gesture": .init(.boolean, required: false),
        ]),
        example: .object(["frame": .number(0), "expression": .string("1 + 1")]),
        requires: .browserDebug, capability: "browser/debugger"),
      AppletMessageSchema(
        name: "get-matched-styles",
        summary:
          "Answers with a result handle for the CSS rules that match the first element a selector finds in a tab this controller opened, at most 32 rules with 24 properties each. The result is read with read-result after a debugger event with state result names it.",
        arguments: AppletObjectSchema([
          "selector": .init(.string(maxBytes: DebugLimits.selectorBytes))
        ]),
        example: .object(["selector": .string("body")]), requires: .browserDebug,
        capability: "browser/css-rules"),
      AppletMessageSchema(
        name: "start-profile",
        summary:
          "Profiles the page of a tab this controller opened for the given milliseconds, at most 5,000, and answers with a result handle at once. The result is a compact record of frames and samples, read with read-result after a debugger event with state result names it. It is refused when over 8 MiB. WebKit relays the whole profile through the app before the cap applies.",
        arguments: AppletObjectSchema([
          "duration-ms": .init(.integer(minimum: 1, maximum: DebugLimits.profileMilliseconds))
        ]),
        example: .object(["duration-ms": .number(2000)]), requires: .browserDebug,
        capability: "browser/profiler"),
      AppletMessageSchema(
        name: "stop-profile",
        summary: "Ends a running profile early. Its result still arrives under its handle.",
        example: .object([:]), requires: .browserDebug, capability: "browser/profiler"),
      AppletMessageSchema(
        name: "take-heap-snapshot",
        summary:
          "Would take a heap snapshot of a tab this controller opened. This build refuses the command as unsupported, naming the capability, since a snapshot has no size bound before WebKit sends it.",
        example: .object([:]), requires: .browserDebug, capability: "browser/heap-snapshot"),
      AppletMessageSchema(
        name: "watch-raw",
        summary:
          "Starts or stops raw protocol access to a tab this controller opened. It opens a hidden Web Inspector on the tab and turns on its developer tools support, so the page's context menu offers Inspect Element. A record with state ready in next-raw-events says the frontend is up. With enabled false it ends the session, releases the objects the raw calls made, and discards the raw events.",
        arguments: AppletObjectSchema(["enabled": .init(.boolean, required: false)]),
        example: .object(["enabled": .bool(true)]), requires: .browserInspectorRaw,
        capability: "browser/raw-inspector"),
      AppletMessageSchema(
        name: "raw-subscribe",
        summary:
          "Replaces the raw event subscriptions of a tab with the events named, at most 32. A record with state subscribed in next-raw-events says the list is in force. A name may not be a target or worker wrapper, an inspector or tracking event, or an interception event. Only the frontend's own domains raise events, since a raw call cannot turn a domain on.",
        arguments: AppletObjectSchema([
          "events": .init(.array(of: .string(maxBytes: 64), maxCount: 32))
        ]),
        example: .object(["events": .array([.string("Console.messageAdded")])]),
        requires: .browserInspectorRaw, capability: "browser/raw-inspector"),
      AppletMessageSchema(
        name: "send-raw",
        summary:
          "Sends one inspector protocol command of the admitted table to a tab this controller opened, or to one of its live dedicated workers, and answers at once with a result handle. The result is the command's reply as JSON, read with read-result under browser inspector raw after a record with kind result names the handle. A reply past 8 MiB is refused with its size, after WebKit has relayed it through the app. A command that is not in the table, whose effect cannot be confined to the tab, or that installs inspector state that cannot be taken back, is refused before anything is sent. A call that runs code, or changes the page, needs browser script as well, and makes the tab count as scripted. An object id or a style sheet id must be one a raw reply or event handed out, and a frame must be of the main origin. A parameter that asks for a user gesture needs browser input as well.",
        arguments: AppletObjectSchema([
          "method": .init(.string(maxBytes: 96)),
          "params": .init(.json(maxBytes: 24 * 1024, maxDepth: 16), required: false),
          "worker": .init(.string(maxBytes: 128), required: false),
        ]),
        example: .object([
          "method": .string("Runtime.evaluate"),
          "params": .object(["expression": .string("1 + 1"), "returnByValue": .bool(true)]),
        ]), requires: .browserInspectorRaw, capability: "browser/raw-inspector"),
      AppletMessageSchema(
        name: "next-raw-events",
        summary:
          "Answers with the raw records of a tab that come after a cursor, the new cursor, the ring's generation, and how many records were dropped since the session began, by reason. A record is an event with its method and params, a state, or a result that names a handle. With no cursor it answers at once with the newest position. With one, it answers at once when a record is waiting and otherwise after the timeout. One call waits per tab. A call that waits fails when the session ends or its grant lapses.",
        arguments: AppletObjectSchema([
          "cursor": .init(.integer(minimum: 0, maximum: 9_007_199_254_740_991), required: false),
          "generation": .init(
            .integer(minimum: 1, maximum: 9_007_199_254_740_991), required: false),
          "timeout-ms": .init(
            .integer(minimum: 0, maximum: BrowserEventLimits.maximumWaitMilliseconds),
            required: false),
        ]),
        example: .object(["cursor": .number(0), "timeout-ms": .number(5000)]), mayWait: true,
        requires: .browserInspectorRaw, capability: "browser/raw-inspector"),
      AppletMessageSchema(
        name: "run-gesture-script",
        summary:
          "Runs JavaScript in the main frame of a tab this controller opened, as if the user's own click had started it, and answers at once with a handle. It needs browser input as well as browser script. The page sees user activation, so it may open a pop-up, write the clipboard, or enter fullscreen. The source is the body of a synchronous function and its returned value is read under the handle with read-result, after a script-finished event names it. A promise is not awaited, so use run-script for that. It runs in an isolated controller world unless world is page. It can read and change anything the page shows, signed in as the user.",
        arguments: AppletObjectSchema([
          "source": .init(.string(maxBytes: 16 * 1024)),
          "world": .init(.choice(ScriptWorld.allCases.map(\.rawValue)), required: false),
        ]),
        example: .object(["source": .string("return document.title")]),
        requires: .browserScript, capability: "browser/gesture-script"),
      AppletMessageSchema(
        name: "set-device-scale",
        summary:
          "Sets the device scale a tab this controller opened reports to its page, from 0.5 to 4, which changes devicePixelRatio and how the page draws. A scale of 0 clears it. It applies to this tab alone, and a pop-up the page opens keeps the native scale. It survives navigation and a rebuild of the tab's view, ends with the run, and is never saved. Answers with the scale now in force.",
        arguments: AppletObjectSchema([
          "scale": .init(.number(minimum: 0, maximum: DirectWebKit.deviceScaleRange.upperBound))
        ]),
        example: .object(["scale": .number(2)]), requires: .browserEmulation,
        capability: "browser/device-scale"),
      AppletMessageSchema(
        name: "set-timezone",
        summary:
          "Would set the timezone a tab this controller opened reports. This build refuses the command as unsupported, naming the capability, since the process-pool route failed its test and the protocol route was not tried.",
        arguments: AppletObjectSchema(["zone": .init(.string(maxBytes: 64))]),
        example: .object(["zone": .string("Asia/Tokyo")]), requires: .browserEmulation,
        capability: "browser/timezone"),
      AppletMessageSchema(
        name: "save-tabs",
        summary:
          "Shows the Save Tabs As panel for the pane, as the user's command does, and answers with a handle once the panel shows, before the user picks. The user picks the file and the format, and confirms any Replace. Every tab of the pane is saved, whoever opened it. Read the outcome with wait-save. A second save while a panel is up in the window, or while the pane saves, is refused as busy and shows nothing. The panel spends one questions turn.",
        example: .object([:]), mayWait: true, replyNeedsNoReadGrant: true,
        capability: "browser/save-tabs", actsOnPane: true, takes: .questions),
      AppletMessageSchema(
        name: "wait-save",
        summary:
          "Answers with how a save-tabs handle settled: saved with the path written, cancelled, or failed with the message the user saw. It waits until the save settles, and a second wait answers the same. A save that ends first, as when the run ends or the pane closes, fails the wait as ended, which never says the save was undone. A handle that was freed or never made is not found.",
        arguments: saveHandleArguments, example: .object(["handle": .string("s1")]), mayWait: true,
        replyNeedsNoReadGrant: true, capability: "browser/save-tabs", actsOnPane: true),
      AppletMessageSchema(
        name: "discard-save",
        summary:
          "Frees a save-tabs handle. A panel still up is dismissed, and nothing is written. A write already running finishes, and its outcome reaches the user.",
        arguments: saveHandleArguments, example: .object(["handle": .string("s1")]),
        capability: "browser/save-tabs", actsOnPane: true),
      AppletMessageSchema(
        name: "capabilities",
        summary:
          "Answers with the capabilities this build of the browser has, as a record keyed by capability name. Needs no permission and takes no arguments. Names the pane.",
        example: .object([:]), actsOnPane: true),
    ],
    events: [])

  private nonisolated static let urlArguments = AppletObjectSchema([
    "url": .init(.string(maxBytes: 8192))
  ])

  private nonisolated static let saveHandleArguments = AppletObjectSchema([
    "handle": .init(.string(maxBytes: 32))
  ])
}
