import AppKit
import AppletKit
import BrowserModel

/// The browser's side of the applet command hook. Shared dispatch has already checked the
/// caller's authority and its browser permission, the schema version, and every argument by the
/// time `perform` runs.
///
/// A controller acts only on tabs it opened. `open` records the caller against the new tab. Every
/// other command names its tab through the command's target, and the tab must belong to the same
/// grant.
///
/// Each command runs the code of the user's matching action. Only the authority checks, the tab
/// cap, and the schemes that no source may load come before it.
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

      guard commit(address: text, in: owned, caller: .program) else {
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

      if let index = tabs.firstIndex(where: { $0 === owned }) { selectTab(at: index) }

      return .immediate(.object([:]))

    case "capabilities":
      return .immediate(capabilities.reply)

    case "next-events":
      return try nextEvents(command)

    case "list-frames":
      return .immediate(try listFrames(command))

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

  /// The most tabs one grant may hold open in a pane. Each is a web view and a content process.
  /// A policy value with no setting, equal to the bound on held downloads and waiting dialogs.
  static let controllerTabLimit = 16

  /// The longest title a reply carries, in characters. A page chose the title.
  private static let replyTitleLimit = 512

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

    guard tabOwners.values.filter({ $0 == caller }).count < Self.controllerTabLimit else {
      throw AppletCommandError(
        .busy,
        "this controller already holds \(Self.controllerTabLimit) open tabs in the pane. Retry "
          + "after one closes")
    }

    guard let id = openTab(startingIn: nil), let opened = tabs.first(where: { $0.id == id }) else {
      throw AppletCommandError(.notFound, "the pane is closed")
    }

    tabOwners[id] = caller

    // The buffer starts here, so a reader that starts from this cursor sees the load below.
    let start = eventHub.log(for: id)?.newest ?? 0

    refresh()

    // The text passed every check in `typedText`, so a false answer is not expected. The caller
    // still gets the reference, since it owns the tab that now exists.
    commit(address: text, in: opened, caller: .program)

    return .object(["tab": .string(id.replyText), "cursor": .number(Double(start))])
  }

  // MARK: Checks

  /// The tab the command names, when this grant opened it.
  private func ownedTab(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> BrowserTab
  {
    let id = try namedTab(of: command)

    guard let tab = tabs.first(where: { $0.id == id }) else {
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

    releaseOwnedTabs()
  }

  public func adoptFirstTab(for caller: AppletCaller) {
    guard !closed else { return }

    tabOwners[tab.id] = caller
    refresh()
  }

  public func tabOwner(of tab: AppletTabID) -> AppletCaller? {
    tabOwners[tab]
  }

  public func grantDidEnd(_ caller: AppletCaller) {
    for (id, owner) in tabOwners where owner == caller { tabOwners[id] = nil }

    refresh()
  }

  private func releaseOwnedTabs() {
    tabOwners.removeAll()
    refresh()
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority
    refresh()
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
  /// capabilities command needs no power and names the pane.
  ///
  /// Every command answers at once. The commands after open act on the tab the command's target
  /// names.
  public nonisolated static let remoteSchema = AppletCommandSchema(
    appletType: BrowserDescription.typeID, version: AppletSchemaVersion(0, 0),
    commands: [
      AppletMessageSchema(
        name: "open",
        summary:
          "Opens a tab as the New Tab command does, selects it, and loads the address as if it were typed into the address bar. Names the pane, since it makes a tab. Answers with the tab's identity.",
        arguments: urlArguments,
        example: .object(["url": .string("https://example.com/")]),
        requires: .browserNavigation, actsOnPane: true),
      AppletMessageSchema(
        name: "navigate",
        summary:
          "Loads an address in a tab this controller opened, as if it were typed into the address bar. Text that is not an address searches, and an address for another app asks first.",
        arguments: urlArguments,
        example: .object(["url": .string("https://example.com/next")]),
        requires: .browserNavigation),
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
        requires: .browserNavigation),
      AppletMessageSchema(
        name: "read",
        summary:
          "Answers with the address and title of a tab this controller opened. An address may carry a token.",
        example: .object([:]), requires: .browserRead),
      AppletMessageSchema(
        name: "next-events",
        summary:
          "Answers with the page events of a tab this controller opened that come after a cursor, the new cursor, and how many events were dropped before they were read. With no cursor it answers at once with the newest position and no events. With one, it answers at once when an event is waiting and otherwise after the timeout. Navigation events carry addresses, which may carry a token.",
        arguments: AppletObjectSchema([
          "cursor": .init(.integer(minimum: 0, maximum: 9_007_199_254_740_991), required: false),
          "timeout-ms": .init(
            .integer(minimum: 0, maximum: BrowserEventLimits.maximumWaitMilliseconds),
            required: false),
        ]),
        example: .object(["cursor": .number(0), "timeout-ms": .number(5000)]), mayWait: true,
        requires: .browserRead, orAny: [.browserScript], capability: "browser/events"),
      AppletMessageSchema(
        name: "list-frames",
        summary:
          "Answers with the frames of the page a tab this controller opened shows now, each with its ID, origin, and parent. An origin may name a site the page embeds.",
        example: .object([:]), requires: .browserRead, orAny: [.browserScript],
        capability: "browser/frames"),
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
}
