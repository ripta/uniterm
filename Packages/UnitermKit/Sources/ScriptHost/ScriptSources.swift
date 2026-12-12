import Foundation
import PaneModel
import ProcessInspection
import ScriptWire
import StatusKit

/// Where a program started, as uniterm knew it when the program began. It is shown to the user and
/// never read to decide anything. The source kind decides authority and reach, so a record of where
/// a program came from never becomes the rights of that place.
public struct ProgramOrigin: Sendable, Equatable {
  public enum Place: Sendable, Equatable {
    /// A terminal tab. The title is what the tab reported when the program began.
    case tab(title: String?)

    /// A pane whose tab is not known, such as a REPL's pane.
    case pane

    /// Outside uniterm, or in a place uniterm cannot trace to a tab.
    case outside
  }

  /// How the program stands to its place now.
  public enum Attachment: Sendable, Equatable {
    /// The program acts as a tab source.
    case attached

    /// The program lost its link to the place, by re-parenting or because its session closed.
    case detached

    /// The tab is one that an external program opened, so a program started in it is external too.
    case ownedByExternal
  }

  public var place: Place
  public var attachment: Attachment

  public init(place: Place, attachment: Attachment) {
    self.place = place
    self.attachment = attachment
  }

  public static let outside = ProgramOrigin(place: .outside, attachment: .attached)

  /// The longest tab title shown, in UTF-8 bytes. A title is text a program can set.
  static let maxTitleBytes = 40

  /// One line for the user. It never claims where an untraced program started, since a program in
  /// tmux, or one in a tab while terminal identity is broken, is untraced too. A tab's title is
  /// quoted and bounded.
  public var line: String {
    switch place {
    case .outside:
      return "Not traced to a uniterm tab"

    case .pane:
      return attachment == .attached
        ? "Started in a uniterm pane" : "Started in a uniterm pane, no longer attached"

    case .tab(let title):
      let name =
        title.map { StatusText.bounded($0, maximumBytes: Self.maxTitleBytes) }.flatMap {
          $0.isEmpty ? nil : $0
        }

      let tab = name.map { "tab \u{2018}\($0)\u{2019}" } ?? "a tab"

      switch attachment {
      case .attached: return "Started in \(tab)"
      case .detached: return "Started in \(tab), no longer attached"
      case .ownedByExternal: return "Started in \(tab), which an external program opened"
      }
    }
  }
}

/// What the host keeps for a program whose source is external. It holds no pane and is no applet.
/// The panes the program opened are the groups its connection owns in the window layer, so the
/// record does not list them. The window layer reads the window and the end from the host.
struct ExternalState: Equatable {
  /// The window the program's first pane opened in. Nil until then.
  var window: UInt64?

  /// True once the window closed. The source is over, and no replacement window opens for it.
  var ended = false
}

extension ScriptHost {
  /// The program's origin, as recorded when it began. A connection with no record began outside any
  /// tab uniterm could trace.
  public func programOrigin(of id: UInt64) -> ProgramOrigin {
    origins[id] ?? .outside
  }

  /// Where the connection's program started, as one line. Nil when the connection is gone.
  public func controllerOriginLine(_ id: UInt64) -> String? {
    guard let connection = findConnection(id), !connection.isClosed else { return nil }

    return programOrigin(of: id).line
  }

  /// True when the connection acts as an external program now: an approved run or program that
  /// has no tab to bind to, and whose window, if it has one, is still open.
  public func isExternalProgram(_ id: UInt64) -> Bool {
    guard let connection = findConnection(id), !connection.isClosed, !connection.isBound,
      !revokedControllers.contains(id)
    else { return false }

    let approved = controllerRuns[id]?.sourceRoot == nil && controllerRuns[id] != nil
    let undeclared = undeclaredRuns[id] != nil

    guard approved || undeclared else { return false }

    return externals[id]?.ended != true
  }

  /// The window an external program's panes sit in, or nil before its first pane.
  public func externalWindow(of id: UInt64) -> UInt64? {
    externals[id]?.window
  }

  /// The external source of a connection that qualifies, made when the program is first seen to act.
  func externalSource(of connection: ScriptConnection) -> ExternalState? {
    guard isExternalProgram(connection.id) else { return nil }

    if let state = externals[connection.id] { return state }

    let state = ExternalState()
    externals[connection.id] = state

    return state
  }

  /// Records an external program's window, once its first pane opens there. A program has one
  /// window for its whole run.
  func externalOpened(_ id: UInt64, in window: UInt64) {
    guard var state = externals[id], state.window == nil, !state.ended else { return }

    state.window = window
    externals[id] = state
    controllersChanged()
  }

  /// Ends every external program whose window is the one that closed. Its source is over, its
  /// groups go, and it never opens a replacement window for the run.
  func endExternals(inWindow window: UInt64) {
    let ended = externals.filter { $0.value.window == window && !$0.value.ended }.map(\.key)

    for id in ended {
      externals[id]?.ended = true
      controllerRuns[id] = nil
      authorityEnded(id)
    }
  }

  /// The program's link to its tab broke, by re-parenting or because its session closed. Whatever
  /// the program was approved for as a tab run ends with the link, and the groups it owned go. It
  /// is external from here, and asks again. Its origin stays the tab it started in.
  func linkBroken(_ connection: ScriptConnection) {
    let id = connection.id
    let kept = runArtifacts[id]
    let scopes = controllerRuns[id]?.scopes

    if var origin = origins[id], origin.attachment == .attached {
      origin.attachment = .detached
      origins[id] = origin
    }

    connection.unbind()
    controllerRuns[id] = nil
    runArtifacts[id] = nil
    dropWaitingAdmission(id)
    dropPendingDeclaration(id)
    dropUndeclared(id)
    authorityEnded(id)
    askAgainAsExternal(connection, kept: kept, scopes: scopes)
  }

  /// Records where a program started, once its binding is known. A tab that an external program
  /// opened makes the program external too, since a tab run's trust never reaches a run that an
  /// unapproved program started. Returns false then, and the connection stays unbound.
  func recordOrigin(of connection: ScriptConnection, root: ProcessIdentity) -> Bool {
    guard let key = paneKey(of: root),
      let windows
    else {
      origins[connection.id] = ProgramOrigin(place: .pane, attachment: .attached)

      return true
    }

    let facts = windows.tabFacts(
      ofSessionRoot: root, window: key.window, pane: NodeID(rawValue: key.pane))

    var origin = ProgramOrigin(
      place: facts.title == nil ? .pane : .tab(title: facts.title), attachment: .attached)

    if let owner = facts.owner, owner != connection.id, isExternalProgram(owner) {
      origin.attachment = .ownedByExternal
      origins[connection.id] = origin

      return false
    }

    origins[connection.id] = origin

    return true
  }

  /// Forgets everything the host keeps for a connection's source.
  func forgetSource(of id: UInt64) {
    if let key = unboundStatusIdentities[id]?.key { endBudgetSource(key) }

    unboundStatusIdentities[id] = nil
    externals[id] = nil
    origins[id] = nil
  }
}

extension ScriptHost {
  /// The refusal for a call that names the own-window target where it does not belong, or nil. The
  /// form names where a new pane opens, for a program with no pane of its own. It is refused by
  /// name for a program that acts for a pane, and for every call but opening a pane. It runs before
  /// any question to the user, so a refused form asks about nothing.
  func targetFormRefusal(_ call: ScriptCall, on connection: ScriptConnection) -> ScriptResult? {
    let refusal: String?

    switch call {
    case .openPane(_, let beside, _, _, _):
      guard beside == .ownWindow, caller(for: connection)?.isExternal == false else { return nil }

      refusal =
        "The own-window target is for a program that runs in no uniterm tab. This program acts "
        + "for a pane, so name that pane, or a pane it may control."

    case .openFile(_, let pane?):
      switch pane {
      case .ownWindow, .ownTab:
        refusal =
          "open-file names the pane a file lands in by its identity, so it takes no alias. Name a "
          + "pane this program may control, or name none to open a new pane beside its own."

      case .place:
        return nil
      }

    case .openTab(let pane, _), .send(let pane, _, _), .sendCommand(let pane, _, _, _, _),
      .requestLayout(let pane, _), .capture(_, let pane):
      switch pane {
      case .ownWindow:
        refusal =
          "The own-window target names where a new pane opens, so only open-pane takes it. Name a "
          + "pane this program may control."

      case .ownTab:
        guard caller(for: connection)?.isExternal == true else { return nil }

        refusal =
          "The own-tab target names the tab a program runs in. This program runs in no uniterm "
          + "tab, so find a tab to name with find-tabs."

      case .place:
        return nil
      }

    default:
      return nil
    }

    return refusal.map { .failure(.refused, $0) }
  }
}

extension ScriptCallError {
  /// What an external program is told when it calls before its first pane has opened. It has no
  /// window yet, and a call that needs one never makes one.
  public static let openAPaneFirst = ScriptCallError.refused(
    "This program has no window yet. Open a pane first, with open-pane in its own window, then "
      + "make this call.")
}
