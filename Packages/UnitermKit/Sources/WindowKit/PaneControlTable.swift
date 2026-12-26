import AppletKit
import ControllerPackage
import LayoutKit
import PaneModel
import ScriptHost

/// What the window asks the scripting host about controllers. The host knows which connection acts
/// for which pane. The window knows which groups each connection owns.
@MainActor
public protocol ControllerAuthority: AnyObject {
  /// The connections that act for a pane now.
  func controllers(actingFrom window: UInt64, pane: NodeID) -> Set<UInt64>

  /// The connections that act for any pane of a window now.
  func controllers(actingIn window: UInt64) -> Set<UInt64>

  /// The session root the connection acts for, when its next call would find its binding intact:
  /// not revoked, its peer unchanged, its root still recorded, and its ancestry still leading to
  /// it. Asking changes nothing.
  func controllerSessionRoot(_ id: UInt64) -> ProcessIdentity?

  /// Ends the control of each connection, and refuses its calls from now on.
  func revokeControllers(_ ids: Set<UInt64>)

  /// What pane chrome calls a connection, or nil when it is gone.
  func controllerName(_ id: UInt64) -> String?

  /// The parts of that name, so a menu item can title a controller by its name and put the rest on
  /// its second line. Nil when the connection is gone, or the host keeps no parts.
  func controllerNameParts(_ id: UInt64) -> ControllerNameParts?

  /// Where the connection's program started, as one line for the badge's details. It is never read
  /// to decide anything. Nil when the connection is gone.
  func controllerOriginLine(_ id: UInt64) -> String?

  /// What the connection's process is doing, for the badge.
  func controllerProcessState(_ id: UInt64) -> ControllerProcessState

  /// Stops the REPL helper behind the connection. Any other connection is left alone.
  func suspendController(_ id: UInt64)

  /// Continues the REPL helper behind the connection.
  func resumeController(_ id: UInt64)

  /// The commands the connection's live run declared, in declaration order. A run that ended, was
  /// revoked, or lost the power has none, so a window never lists a command of a controller that
  /// is gone.
  func controllerCommands(of connection: UInt64) -> [DeclaredCommand]

  /// Records that the user invoked a command of the connection's run from `pane`, an identity the
  /// window names the pane by, in `window`, an identity the set names the window by. It records
  /// nothing and returns false when the run no longer stands or never declared the command.
  ///
  /// No overload leaves the window out, and the window is not optional, so a conformer cannot take
  /// the call and drop the window by forwarding to a shorter one.
  func recordCommandEvent(
    connection: UInt64, command: String, pane: String, window: String, input: CommandInput
  ) -> Bool

  /// Whether this is the first time in the connection's run that a press of `key` lost to another
  /// owner, so the user is told once and never on each press. A run that is gone returns false.
  func noteDroppedKey(connection: UInt64, key: ControllerKey) -> Bool

  /// What covers the launch when the connection's live controller run may start this program as a
  /// driver in a pane of a group it owns, without asking, and nil when it may not. It may look at the
  /// disk, so it never blocks the main actor.
  func coversLaunch(
    connection: UInt64, executable: String, directory: String, environmentKeys: [String]
  ) async -> LaunchCover?

  /// Whether that approval still stands. It never suspends, so it is asked right before a start.
  func stillStands(_ cover: LaunchCover, connection: UInt64) -> Bool

  /// What uniterm verified of the connection's live run, or nil when it has none, when it talks to
  /// the socket directly, or when it ended or was revoked. A group record and an adoption request
  /// are built only from this.
  func controllerAdoptionFacts(_ id: UInt64) -> ControllerAdoptionFacts?

  /// What the connection's live run says it is, direct clients included, or nil when it has no run
  /// or the run ended. It is for display only. Nothing decides on it.
  func controllerRunReport(_ id: UInt64) -> ControllerRunReport?
}

/// A live run as the Pane Inspector shows it. Whether its identity is verified depends on the kind
/// of run, so the report says which kind it is and the reader never guesses from the fields.
public struct ControllerRunReport: Equatable, Sendable {
  public let identity: ControllerIdentity

  /// The name the run gave itself. It proves nothing.
  public let name: String

  /// True for a program that talks to the socket directly. Nothing verifies the code it runs, so
  /// its identity is a claim about an executable.
  public let isDirectClient: Bool

  public init(identity: ControllerIdentity, name: String, isDirectClient: Bool) {
    self.identity = identity
    self.name = name
    self.isDirectClient = isDirectClient
  }
}

/// Who a live run is, as uniterm verified it, for the group a restored layout may hand back.
public struct ControllerAdoptionFacts: Equatable, Sendable {
  public let identity: ControllerIdentity

  /// The name the run gave itself. It proves nothing.
  public let name: String

  public init(identity: ControllerIdentity, name: String) {
    self.identity = identity
    self.name = name
  }
}

extension ControllerAuthority {
  func stillStands(_ cover: LaunchCover, connection: UInt64) -> Bool { false }

  func controllerCommands(of connection: UInt64) -> [DeclaredCommand] { [] }

  func recordCommandEvent(
    connection: UInt64, command: String, pane: String, window: String, input: CommandInput
  ) -> Bool { false }

  func noteDroppedKey(connection: UInt64, key: ControllerKey) -> Bool { true }

  func controllerAdoptionFacts(_ id: UInt64) -> ControllerAdoptionFacts? { nil }
  func controllerRunReport(_ id: UInt64) -> ControllerRunReport? { nil }
  func controllerOriginLine(_ id: UInt64) -> String? { nil }
  func controllerNameParts(_ id: UInt64) -> ControllerNameParts? { nil }
  func controllerSessionRoot(_ id: UInt64) -> ProcessIdentity? { nil }
  func controllerProcessState(_ id: UInt64) -> ControllerProcessState { .other(stopped: false) }
  func suspendController(_ id: UInt64) {}
  func resumeController(_ id: UInt64) {}
}

extension ScriptHost: ControllerAuthority {
  public func controllerAdoptionFacts(_ id: UInt64) -> ControllerAdoptionFacts? {
    verifiedRun(of: id).map { ControllerAdoptionFacts(identity: $0.identity, name: $0.name) }
  }

  public func controllerRunReport(_ id: UInt64) -> ControllerRunReport? {
    runSummary(of: id).map {
      ControllerRunReport(identity: $0.identity, name: $0.name, isDirectClient: $0.isDirectClient)
    }
  }
}

/// The access mode of each pane of one window. The window holds it, never an applet, keyed by the
/// pane's ID. A pane with no entry is disconnected, so every new pane starts that way and a
/// reopened pane, which gets a new ID, never inherits an old mode.
///
/// Every change issues a new generation for the pane, from one counter for the window, so a
/// generation never repeats within the window.
struct PaneControlTable {
  private var access: [NodeID: PaneAccessMode] = [:]
  private var drivers: [NodeID: PaneDriverKind] = [:]
  private var generations: [NodeID: UInt64] = [:]
  private var lastGeneration: UInt64 = 0

  /// The control each restored, moved, or reopened pane had when it was saved. It is shown, never
  /// applied. One read from a file holds the file's bytes, which a save writes back until the
  /// pane's control changes here.
  private var intents: [NodeID: SavedPaneControl] = [:]

  func control(of pane: NodeID) -> PaneControl {
    PaneControl(
      access: access[pane] ?? .disconnected, driver: drivers[pane] ?? .none,
      generation: generations[pane] ?? 0)
  }

  func intent(of pane: NodeID) -> SavedPaneControl? {
    intents[pane]
  }

  /// Sets the pane's mode and issues it a new generation. Returns the new control.
  mutating func set(_ mode: PaneAccessMode, for pane: NodeID) -> PaneControl {
    access[pane] = mode == .disconnected ? nil : mode
    intents[pane] = nil

    return bump(pane)
  }

  /// Sets the driver attached to the pane and issues it a new generation. Its mode stays.
  mutating func set(driver: PaneDriverKind, for pane: NodeID) -> PaneControl {
    drivers[pane] = driver == .none ? nil : driver

    return bump(pane)
  }

  /// Issues the pane a new generation and keeps its mode. Anything asked under the old generation
  /// is stale.
  mutating func bump(_ pane: NodeID) -> PaneControl {
    lastGeneration += 1
    generations[pane] = lastGeneration

    return control(of: pane)
  }

  mutating func remember(_ intent: SavedPaneControl, for pane: NodeID) {
    intents[pane] = intent == .disconnected ? nil : intent
  }

  /// Drops the bytes the pane's saved control was read with, since this build changed the control.
  /// A readable mode stays shown. An unread control has nothing else, so it goes.
  mutating func dropHeldBytes(of pane: NodeID) {
    guard let intent = intents[pane], intent.verbatim != nil else { return }

    remember(intent.withoutBytes, for: pane)
  }

  /// Drops a pane that left the tree. Its ID is retired, so nothing can name it again.
  mutating func forget(_ pane: NodeID) {
    access[pane] = nil
    drivers[pane] = nil
    generations[pane] = nil
    intents[pane] = nil
  }
}
