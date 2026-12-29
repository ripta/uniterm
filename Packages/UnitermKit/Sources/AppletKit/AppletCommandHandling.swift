import Foundation
import SourceAccess
import StatusKit
import os

/// A command that shared dispatch has checked against the applet's schema. Only the dispatcher
/// makes one, so an applet that takes it knows the name is declared and every argument fits.
public struct ValidatedAppletCommand: Sendable, Equatable {
  public let name: String

  /// The arguments as the caller sent them, except that a path-typed argument reads as null.
  public let arguments: [String: JSONValue]

  /// What the host opened for each path-typed argument, by the argument's name. A nested one is
  /// named `field.inner` or `field[0]`. The applet gets the opened file or folder and never the
  /// path the caller wrote.
  public let opened: [String: OpenedPath]

  /// What the caller may be told. An applet whose pane shows a user's file checks it before it
  /// puts anything from that file into a reply.
  public let access: ReadAccess

  /// The grant the command acts under, or nil when the caller has none. An applet that remembers
  /// what a caller made keys it by this value.
  public let caller: AppletCaller?

  /// The tab the caller named, or nil when it named none. The host resolves it, so it names a tab
  /// the applet listed.
  public let tab: AppletTabID?

  /// The powers the caller holds as the command is delivered. A power the caller was granted for
  /// this one command is among them, so an applet must not treat the set as standing.
  public let permissions: Set<AppletCommandPermission>

  /// The powers the caller holds for its whole run. See `CommandCaller.standing`.
  public let standing: Set<AppletCommandPermission>

  /// The kind of program that sent the command. A handle made for one kind is refused to the
  /// other.
  public let callerKind: AppletCallerKind

  /// The read of slide images below the base folder the command named, or nil. Dispatch makes one
  /// only for a command whose schema declares a granted folder, so no other command ever holds
  /// the run's input folder. The argument itself reads as null.
  public let imageFolder: ImageFolderGrant?

  /// Whose budget the command spends, or nil when it is not a program's.
  public let budget: ProgramBudgetSource?

  /// The read grant `access` stands on, when it can end while the caller's run goes on, or nil.
  /// Work the command starts that reads after `perform` returns stops when it ends.
  public let readGrant: ReadGrantWatch?

  /// True when the host found that the caller owns the group of the pane the command reaches. The
  /// applet never infers it from `caller`. An applet that marks the tabs a group's controller opens
  /// reads it as the command opens a tab.
  public let ownsPaneGroup: Bool

  init(
    name: String, arguments: [String: JSONValue], opened: [String: OpenedPath] = [:],
    access: ReadAccess = .none, caller: AppletCaller? = nil, tab: AppletTabID? = nil,
    permissions: Set<AppletCommandPermission> = [], standing: Set<AppletCommandPermission>? = nil,
    callerKind: AppletCallerKind = .script, imageFolder: ImageFolderGrant? = nil,
    budget: ProgramBudgetSource? = nil, readGrant: ReadGrantWatch? = nil,
    ownsPaneGroup: Bool = false
  ) {
    self.ownsPaneGroup = ownsPaneGroup
    self.readGrant = readGrant
    self.budget = budget
    self.imageFolder = imageFolder
    self.callerKind = callerKind
    self.permissions = permissions
    self.standing = standing ?? permissions
    self.name = name
    self.arguments = arguments
    self.opened = opened
    self.access = access
    self.caller = caller
    self.tab = tab
  }
}

/// An applet that shows a file or folder the user chose, and says which path each tab shows.
///
/// The host asks before it tells a controller about the pane. A controller whose read scope does
/// not hold the path is told nothing that comes from the file: not its name, its folder, or what
/// is in it. The check runs for each tab, since a program scoped to one folder must never read the
/// name of a file the user opened in another tab from elsewhere.
@MainActor
public protocol UserFileSourcing: Applet {
  /// The path of the file or folder the selected tab shows, or nil when it shows none. The pane's
  /// title and directory follow this tab's check. The host tells content a controller sent apart by
  /// the folder it waits in, and shows that to the controller.
  var userFileSource: String? { get }

  /// The path of the file or folder `tab` shows, or nil when it shows none. An applet with one
  /// tab answers `userFileSource`, which is what the default does. An applet with several tabs
  /// must override it, and a default that reaches one answers a path no read scope holds. That
  /// hides the tab from every program and logs the miss, so a viewer that forgot the override fails
  /// closed.
  func userFileSource(of tab: AppletTabID) -> String?

  /// The real paths of the files whose content `tab` may still hold, read as its
  /// `userFileSource`. A caller is told of the tab only when its read scope holds these too, so a
  /// link left at the path shows it nothing from outside. An applet that reads a path it follows
  /// answers them. The default answers none, which judges the tab by its path alone.
  func userFileRealPaths(of tab: AppletTabID) -> [String]

  /// The title of `tab` as a program is told it, or nil when that is the published title. An applet
  /// whose published titles say something of its other tabs answers the tab's own name here, since
  /// the longer form would tell a program about a tab it may not read. The read scope is checked
  /// apart from this.
  func programTitle(of tab: AppletTabID) -> String?

  /// The tab bar a capture of this applet draws, or nil when the applet has none or hides it with
  /// one tab. A capture blanks the titles of tabs the caller may not read inside it.
  var captureTabBar: AppletTabBar? { get }
}

/// What a default `userFileSource(of:)` answers for a tab it cannot vouch for. The path is
/// relative, so no read scope holds it.
public enum UnreadableTabSource {
  public static let path = "unreadable-tab-source"

  fileprivate static let logger = Logger(subsystem: "dev.uniterm.app", category: "tabs")
}

extension UserFileSourcing {
  public var captureTabBar: AppletTabBar? { nil }

  public func programTitle(of tab: AppletTabID) -> String? { nil }

  public func userFileSource(of tab: AppletTabID) -> String? {
    guard publishedTabs.count == 1, publishedTabs.first.id == tab else {
      UnreadableTabSource.logger.fault(
        "\(self.typeID, privacy: .public) holds several tabs and did not override userFileSource(of:)"
      )

      return UnreadableTabSource.path
    }

    return userFileSource
  }

  public func userFileRealPaths(of tab: AppletTabID) -> [String] { [] }

  /// True when the caller may be told about `tab`: its title, its content, and a result that
  /// belongs to it. A tab the applet no longer holds is told to nobody, so a handle that outlives
  /// its tab reveals nothing.
  public func mayShow(_ access: ReadAccess, tab: AppletTabID) -> Bool {
    guard publishedTabs.contains(tab) else { return false }

    return access.mayShow(source: userFileSource(of: tab))
      && userFileRealPaths(of: tab).allSatisfy { access.mayShow(source: $0) }
  }
}

/// How an applet answers one command.
public enum AppletCommandReply {
  /// The reply is ready now.
  case immediate(JSONValue)

  /// The reply is ready now, and carries bytes beside its fields.
  case immediateWithBytes(AppletReply)

  /// The reply comes later, through the pending reply the applet holds. See `PendingReply`.
  case pending(PendingReply)
}

/// A reply an applet completes later, for a command that waits on something, such as a condition
/// that has not yet come true.
///
/// Only a command with no effect may pend. A pending reply can fail without the applet's say, when
/// the caller loses its authority, the run ends, the caller disconnects, the pane closes, or the
/// window holds too many. A failed pending reply tells the caller that nothing ran, so a command
/// that changed anything must answer at once, where a thrown error keeps the same promise.
///
/// The applet keeps the reply it returns and settles it once, with `complete` or `fail`. Before
/// `complete` reaches the caller, the dispatcher checks the caller's authority again. When the
/// dispatcher fails the reply first, it calls `onCancel`, and the applet drops whatever it held to
/// complete the reply. A settle after that does nothing and returns false.
@MainActor
public final class PendingReply {
  /// Called once, when the dispatcher fails the reply before the applet settled it.
  public var onCancel: (@MainActor () -> Void)?

  public private(set) var isSettled = false

  /// The permissions the caller holds now, which the dispatcher sets when it takes the reply. An
  /// applet that holds a reply for long reads it again before it answers, so what it kept for the
  /// caller cannot outlive the grant that allowed it. It is nil until the dispatcher holds the
  /// reply.
  public internal(set) var currentPermissions: (@MainActor () -> Set<AppletCommandPermission>)?

  private var sink: (@MainActor (Result<AppletReply, AppletCommandError>) -> Void)?
  private var early: Result<AppletReply, AppletCommandError>?

  public init() {}

  /// Answers the command. Returns false when the reply was already settled.
  @discardableResult
  public func complete(_ value: JSONValue) -> Bool {
    settle(.success(AppletReply(value)))
  }

  /// Answers the command with a reply that carries bytes. Returns false when already settled.
  @discardableResult
  public func complete(_ reply: AppletReply) -> Bool {
    settle(.success(reply))
  }

  /// Fails the command, which means nothing ran. Returns false when the reply was already settled.
  @discardableResult
  public func fail(_ error: AppletCommandError) -> Bool {
    settle(.failure(error))
  }

  /// Joins the reply to its caller. An applet that settled before this point, inside `perform`,
  /// has its answer delivered now.
  func attach(_ sink: @escaping @MainActor (Result<AppletReply, AppletCommandError>) -> Void) {
    self.sink = sink

    if let early {
      self.early = nil
      sink(early)
    }
  }

  /// The dispatcher's own failure: it settles the reply and tells the applet to let go.
  func cancel(_ error: AppletCommandError) {
    guard !isSettled else { return }

    let release = onCancel

    settle(.failure(error))
    release?()
  }

  @discardableResult
  private func settle(_ result: Result<AppletReply, AppletCommandError>) -> Bool {
    guard !isSettled else { return false }

    isSettled = true
    onCancel = nil

    if let sink {
      self.sink = nil
      sink(result)
    } else {
      early = result
    }

    return true
  }
}

/// What an applet can do in this build, by name. The applet computes it once, at startup, from
/// what it knows without asking anything that can wait. A name is namespaced by applet type and
/// named for a feature. Names are append-only: one never changes meaning.
public struct AppletCapabilitySet: Sendable, Equatable {
  public let names: Set<String>

  public init(_ names: Set<String>) {
    self.names = names
  }

  public func contains(_ name: String) -> Bool { names.contains(name) }

  /// The set as a capabilities reply carries it: a record keyed by capability, each value true.
  /// Only record keys reach a script as keywords, so a list of names would arrive as strings.
  public var reply: JSONValue {
    .object([
      "available": .object(Dictionary(uniqueKeysWithValues: names.map { ($0, .bool(true)) }))
    ])
  }

  public static let none = AppletCapabilitySet([])
}

/// The applet contract's command and event hook. An applet that adopts it publishes its command
/// and event schemas, runs the commands shared dispatch delivers, and emits its events through its
/// outlet. An applet that does not adopt it refuses every command.
///
/// Remote callers and an attached exec driver reach the applet only through this hook, after the
/// same authorization, type and version check, argument validation, and serialized delivery.
@MainActor
public protocol AppletCommandHandling: Applet {
  var commandSchema: AppletCommandSchema { get }

  /// Runs one command and returns its reply. A thrown error must leave the applet unchanged, so a
  /// caller that sees an error knows nothing happened. A command with no effect may return a
  /// pending reply instead. See `PendingReply`.
  func perform(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply

  /// Where the applet emits its events. The applet owns it, and closes it when it closes.
  var events: AppletEventOutlet { get }

  /// What this build of the applet can do. A command that declares a capability the set lacks is
  /// refused before the applet sees it. An applet that declares no capability on any command needs
  /// no set.
  var capabilities: AppletCapabilitySet { get }
}

extension AppletCommandHandling {
  public var capabilities: AppletCapabilitySet { .none }
}

/// Takes the events an applet emits. An attached exec driver is the only sink, since remote
/// callers receive no events.
@MainActor
public protocol AppletEventSink: AnyObject {
  func deliver(event name: String, data: JSONValue)

  /// What the sink's receiver may be told about a user's file right now. An applet reads it as it
  /// builds an event, so a payload never says more than the receiver may see. A sink with no
  /// scope to hold gets the empty access.
  var readAccess: ReadAccess { get }

  /// The grant the sink's receiver sends its commands to this applet under, or nil when it has
  /// none now. An applet that keeps state for one grant compares it with this, so an event about
  /// that state reaches the sink only when its receiver holds the grant.
  var commandGrant: AppletCaller? { get }

  /// The applet closed its outlet. The sink ends what it attached.
  func outletClosed()
}

extension AppletEventSink {
  public var readAccess: ReadAccess { .none }

  public var commandGrant: AppletCaller? { nil }
}

/// The one place an applet emits events. With no sink connected, an event goes nowhere and nothing
/// is kept, so an applet that emits with no driver attached never grows a queue.
///
/// The applet closes the outlet when it closes. Closing ends the connected sink, which is how an
/// attached driver's child is shut down as part of the applet's own cleanup.
@MainActor
public final class AppletEventOutlet {
  private var sink: (any AppletEventSink)?
  public private(set) var isClosed = false

  /// Called when a sink has finished attaching and now receives events, as when a driver's hello
  /// is accepted. An applet that sends an event only when its state changes uses it to send the
  /// current state to the sink that just arrived.
  public var onAttached: (@MainActor () -> Void)?

  public init() {}

  public var isConnected: Bool { sink != nil }

  /// What the connected sink's receiver may be told, or nothing while no sink is connected.
  public var access: ReadAccess { sink?.readAccess ?? .none }

  /// The grant the connected sink's receiver commands this applet under, or nil.
  public var sinkGrant: AppletCaller? { sink?.commandGrant }

  public func emit(_ name: String, _ data: JSONValue = .object([:])) {
    sink?.deliver(event: name, data: data)
  }

  /// Connects a sink in place of any other. Returns false once the outlet is closed.
  @discardableResult
  public func connect(_ sink: any AppletEventSink) -> Bool {
    guard !isClosed else { return false }

    self.sink = sink
    return true
  }

  /// The connected sink says it now receives events.
  public func sinkAttached(_ sink: any AppletEventSink) {
    guard self.sink === sink, !isClosed else { return }

    onAttached?()
  }

  /// Lets go of `sink` when it is the one connected.
  public func disconnect(_ sink: any AppletEventSink) {
    if self.sink === sink { self.sink = nil }
  }

  public func close() {
    guard !isClosed else { return }

    isClosed = true

    let ending = sink
    sink = nil
    ending?.outletClosed()
  }

  isolated deinit {
    sink?.outletClosed()
  }
}
