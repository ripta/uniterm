import ControllerPackage
import Foundation
import PaneModel
import QuestionForm
import ScriptWire
import SourceAccess
import StatusKit

/// What a send answers. The reply goes to the script at once. The load settles later, when the
/// viewer has loaded the file beside what it shows. It returns once the pane shows the file. It
/// throws when the file did not load, and throws a cancellation when a later swap or a close took
/// its place.
public struct ScriptSend {
  public var reply: ScriptValue
  public var load: Task<Void, any Error>

  public init(reply: ScriptValue, load: Task<Void, any Error>) {
    self.reply = reply
    self.load = load
  }
}

/// Why a host function did not do what a script asked. The kind tells the script's mistake from a
/// refusal. The text reaches the script as the message of a Janet error, so it never names a pane
/// other than the one the script gave.
public struct ScriptCallError: Error, Equatable, Sendable {
  public let kind: ScriptFailureKind
  public let text: String

  public init(_ kind: ScriptFailureKind, _ text: String) {
    self.kind = kind
    self.text = text
  }

  public static func badArgument(_ text: String) -> ScriptCallError {
    ScriptCallError(.badArgument, text)
  }

  public static func refused(_ text: String) -> ScriptCallError {
    ScriptCallError(.refused, text)
  }

  public static func notFound(_ text: String) -> ScriptCallError {
    ScriptCallError(.notFound, text)
  }

  public static func failed(_ text: String) -> ScriptCallError {
    ScriptCallError(.failed, text)
  }

  public static func unsupported(_ text: String) -> ScriptCallError {
    ScriptCallError(.unsupported, text)
  }

  public static func busy(_ text: String) -> ScriptCallError {
    ScriptCallError(.busy, text)
  }
}

/// What a form's ask costs the requester. The first ask after the user submitted the requester's
/// last form is covered by that submission and spends nothing. Every other ask spends a question
/// turn of the requester's budget.
///
/// Only the host mints a credit, as only the gate mints a paid turn, so a caller of the window API
/// cannot skip the budget.
public enum FormPayment: Sendable, Equatable {
  case turn(ProgramBudgetSource)
  case credit(FormCreditToken)
}

/// The proof that the user's submission covers an ask. It has no public initializer, so only the host
/// makes one.
public struct FormCreditToken: Sendable, Equatable {}

/// Where a program's authority starts. Every program has one source, and the host derives it from
/// the connection, never from anything the script sends.
public enum ScriptSource: Sendable, Equatable {
  /// A program that uniterm traced by process ancestry to a terminal tab's shell. It acts for the
  /// tab's pane. The root is the session root the trace ended at, which the window layer reads to
  /// find the tab that session belongs to.
  case tab(window: UInt64, pane: NodeID, root: ProcessIdentity?)

  /// A program uniterm cannot trace to a tab, or one that lost its trace. It has no pane. Its
  /// window is the one its first pane opened in, and nil until then.
  case external(window: UInt64?)
}

/// Who makes a call: the connection, and the source it acts from. The source is a pane for a tab
/// source, and a window for an external one once its first pane has opened.
public struct ScriptCaller: Sendable, Equatable {
  public let connection: UInt64
  public let source: ScriptSource

  public init(connection: UInt64, source: ScriptSource) {
    self.connection = connection
    self.source = source
  }

  /// A tab source.
  public init(connection: UInt64, window: UInt64, pane: NodeID, root: ProcessIdentity? = nil) {
    self.init(connection: connection, source: .tab(window: window, pane: pane, root: root))
  }

  /// The window the caller acts in. An external caller has none before its first pane opens.
  public var window: UInt64? {
    switch source {
    case .tab(let window, _, _): return window
    case .external(let window): return window
    }
  }

  /// The caller's own pane. Only a tab source has one.
  public var pane: NodeID? {
    guard case .tab(_, let pane, _) = source else { return nil }

    return pane
  }

  /// The session root a tab source was traced to.
  public var sessionRoot: ProcessIdentity? {
    guard case .tab(_, _, let root) = source else { return nil }

    return root
  }

  public var isExternal: Bool {
    if case .external = source { return true }

    return false
  }
}

/// Who asks a form, as the host established it from the transport. The window layer shows the name
/// exactly as given and never takes one from a script.
public struct FormRequester: Equatable, Sendable {
  /// Tells one requester from another, so a requester's next form reuses its tab.
  public let key: String

  /// What the form's header and tab title say.
  public let name: String

  public init(key: String, name: String) {
    self.key = key
    self.name = name
  }
}

/// What the window layer offers scripts. The window layer implements it, and the app hands it to
/// the host, so this target never depends on windows.
///
/// Every function runs on the main actor and never blocks it. The two that check a directory on
/// disk are async, so the check runs off the main actor.
///
/// Every function that names a target checks the caller's authority over it. A caller reaches only
/// its own window. It may address its own pane while that pane is remote-controlled, and the
/// members of groups it owns while they are. A call that acts on a tab also needs the tab to be in
/// the caller's tab scope. A target outside that scope throws the same `notFound` as one that is
/// not open, with the same text, so it gives away no data. A caller whose own pane is
/// disconnected and that owns no group gets a refusal that says how the user enables the pane. A
/// caller that owns a group is not refused that way. It keeps its remote-controlled members, and a
/// target outside its scope is not found.
@MainActor
public protocol ScriptWindowAPI: AnyObject {
  /// The caller's own window, with the pane it acts for and that pane's control, then the window
  /// its run opened, marked `opened`, when it has one. Each record carries a title and its zoom
  /// only while the caller's own pane is remote-controlled. A disconnected caller sees its binding
  /// and nothing more.
  func listWindows(caller: ScriptCaller) throws -> ScriptValue

  /// Opens the one window a run may open, holding only the panes the layout makes. It answers
  /// with the display outcome and the panes, or refuses when the layout does not fit.
  func openWindow(
    layout: String, caller: ScriptCaller,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue

  /// Moves the caller's own window to the audience display, and answers with the display outcome.
  /// A call that moves the window spends an opening turn of `budget`. A call that finds the window
  /// already there moves nothing and spends nothing.
  func placeWindow(
    caller: ScriptCaller, budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue

  /// Changes zoom on a remote-controlled group member. A call that changes the zoom spends a
  /// selection turn of `budget`, since it changes what the window shows.
  func setPaneZoom(
    _ zoom: Bool, target: ScriptTarget, caller: ScriptCaller, budget: ProgramBudgetSource
  ) throws -> ScriptValue

  /// The panes of the caller's window, or of the window its run opened, that the caller may
  /// address, or nil for any other window. The window is an identity. A pane whose source is a
  /// user's file outside `access` is listed with no title, tab title, or directory, since each can
  /// come from the file.
  func listPanes(window: String, caller: ScriptCaller, access: ReadAccess) throws -> ScriptValue

  /// Finds the tabs or panes the caller may name, and answers with their identities. A tab result
  /// is a tab within the caller's tab scope, and a pane result is a pane the caller may address
  /// at pane level. A title the caller may not see matches nothing.
  func find(_ query: ScriptFindQuery, caller: ScriptCaller, access: ReadAccess) throws
    -> ScriptValue

  /// Splits `beside` and starts the applet `kind` in the new pane, in the caller's group. The
  /// directory is where the new pane starts, or nil for the one the pane beside it reports. The
  /// new pane starts with `access`, which the applet type must support.
  ///
  /// The caller's authority can end while the directory is checked. `stillAllowed` runs after
  /// that wait and before anything changes, and a throw from it stops the call. The target is
  /// resolved and checked again after it too.
  ///
  /// `beside` may be `ownWindow` for a caller that has no source pane. The pane then lands beside
  /// the caller's own most recent pane in its window. A caller with no window yet gets one by the
  /// placement of an open with no origin pane. `windowOpened` runs once, with that window, before
  /// the call returns and with no suspension before it. The host records the caller's window
  /// there, so a window that closes right after the call cannot be missed.
  func openPane(
    kind: String, beside: ScriptTarget, axis: ScriptAxis?, directory: String?,
    access: ScriptPaneAccess, caller: ScriptCaller, budget: ProgramBudgetSource,
    stillAllowed: @MainActor () throws -> Void, windowOpened: @MainActor (UInt64) -> Void
  ) async throws -> ScriptValue

  /// Opens a tab in a pane whose applet has tabs. The directory is where the tab starts, or nil
  /// for the one the pane reports. `stillAllowed` runs as it does for `openPane`.
  func openTab(
    pane: ScriptTarget, directory: String?, caller: ScriptCaller, budget: ProgramBudgetSource,
    stillAllowed: @MainActor () throws -> Void
  ) async throws -> ScriptValue

  /// Opens one file the way the user's open routes it, and answers with an outcome record.
  ///
  /// The path is opened inside the scope `access` holds before anything else looks at it, and the
  /// file is routed by the real path of what was opened. With `pane`, the file lands as a tab in
  /// that pane only when its applet wins the file and takes a file in place. With no pane, it opens
  /// in a new pane beside the caller's source pane, in the caller's group, only for an applet that
  /// never takes a file in place and only while `powers` holds pane control. A pane that would load
  /// a page also needs browser navigation. Anything else is not found, and nothing is asked.
  ///
  /// `access` and `powers` are asked again after every wait, and `declared` says which powers the
  /// run declared, so a refusal can say whether the run lacks a power or holds it only once. Every
  /// check runs before any effect. An open that adds a tab or a pane spends an opening turn of
  /// `budget`.
  func openFile(
    path: String, pane: ScriptTarget?, caller: ScriptCaller,
    access: @escaping @MainActor () -> ReadAccess,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    declared: @escaping @MainActor () -> Set<ControllerPermission>,
    budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue

  /// True while the pane the reference names is open. The host asks before it keeps a file for a
  /// pane, and again to find the files of panes that have closed.
  func isOpen(_ pane: ScriptPaneReference) -> Bool

  /// Resolves the target of a send and throws when the caller may not send to it, or it cannot
  /// take sent content. The host asks before it writes the content, so a refusal leaves nothing
  /// behind. The answer names the pane `send` then takes.
  func prepareSend(to target: ScriptTarget, caller: ScriptCaller) throws -> ScriptPaneReference

  /// Hands a file the app wrote to the applet of the target, which reads it like any file it
  /// opens. The host calls it right after `prepareSend`, with nothing suspended between them. The
  /// answer names the pane and tab the content fills, and carries the load that decides which
  /// sent file the pane shows.
  func send(to target: ScriptTarget, file: URL, caller: ScriptCaller) throws -> ScriptSend

  /// Sends one applet command to a pane through the window's shared dispatch, and returns the
  /// applet's reply. The arguments are JSON text. The command waits its turn in the queue, and
  /// `stillAllowed` runs again as it is delivered, so a grant that ends meanwhile leaves no effect.
  /// An error leaves the applet unchanged.
  ///
  /// A command argument typed as a path is opened inside the scope `access` holds, off the main
  /// thread, before the command is queued. `access` is asked again as the command is delivered, so
  /// a grant that ended while the command waited leaves no read.
  ///
  /// `powers` says which controller permissions the caller holds right now, and is asked again as
  /// the command is delivered. A command that needs a power outside it is refused before it runs.
  ///
  /// `budget` is the source whose budget the command spends when it takes the keyboard, changes the
  /// selection, opens something, or asks. The applet asks the host's gate for each such move.
  ///
  /// `inputFolder` is the folder of the input file the caller's run holds, asked again as the command
  /// is delivered. It reaches an applet only for a command whose schema declares a granted folder,
  /// and it grants no other read.
  func sendCommand(
    to target: ScriptTarget, appletType: String, schemaVersion: ScriptSchemaVersion,
    command: String,
    arguments: String, caller: ScriptCaller, access: @escaping @MainActor () -> ReadAccess,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    standing: (@MainActor () -> Set<ControllerPermission>)?,
    inputFolder: @escaping @MainActor () -> InputFolderScope?,
    budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue

  /// Captures what a pane or tab shows as a PNG, and answers with a handle once the image is ready.
  /// The call only reads, so its reply is held. The caller's authority and the powers it holds are
  /// asked again as the image lands, and a capture that fails either frees its handle. The answer is
  /// a record of `handle`, `size`, `clamped`, and `scale`.
  func capture(
    of target: ScriptCaptureTarget, place: ScriptTarget, caller: ScriptCaller,
    source: ScriptSourceRequest,
    access: @escaping @MainActor () -> ReadAccess,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue

  /// One chunk of a capture's PNG, as `data` bytes and the `offset` it starts at. The chunk is
  /// empty at the end of the image, and a handle not finished answers `pending`.
  func readCapture(handle: String, offset: UInt64, caller: ScriptCaller) throws -> ScriptValue

  /// Frees a capture's handle. A handle is known to its program only once the capture finished.
  func discardCapture(handle: String, caller: ScriptCaller) throws -> ScriptValue

  /// Lays out the caller's subtree, anchored at a pane the caller may control. The layout is JSON
  /// text. `stillAllowed` runs again before the layout publishes, and a refusal at any step
  /// publishes nothing.
  func requestLayout(
    anchor: ScriptTarget, layout: String, caller: ScriptCaller,
    powers: @escaping @MainActor () -> Set<ControllerPermission>, budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue

  /// Asks to adopt the restored group on the caller's own pane. The group must have come back from
  /// a saved layout with no owner since, sit on that pane as its source, and name a controller the
  /// caller's verified run matches. The reply waits for the user, who answers in Pending Requests,
  /// and is a record of `outcome`. An allowed one also holds `members`.
  ///
  /// `stillAllowed` runs again when the user allows, and a refusal there withdraws the request. The
  /// refusals that come first throw, and nothing changes.
  func adoptGroup(
    caller: ScriptCaller, access: @escaping @MainActor () -> ReadAccess,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue

  /// Shows a form in the Questions pane of the caller's own window, in the pane that is open there
  /// or in a new one beside the caller's pane. The form's tab takes focus as a tab the user opens
  /// does, and the caller's pane shows a badge until the form resolves.
  ///
  /// `resolved` runs once, on the main actor, when the form ends, and never from inside this call.
  /// A requester that has an open form, and a pane that holds as many forms as it may, throw
  /// `busy`. Nothing changes then. The answer names the pane and tab the form fills.
  func openForm(
    _ spec: FormSpec, requester: FormRequester, caller: ScriptCaller, payment: FormPayment,
    resolved: @escaping @MainActor (FormOutcome) -> Void
  ) throws -> ScriptValue

  /// Shows the first form of a program that has no window, which is its first pane. The form lands
  /// where any open with no origin pane lands: beside the focused pane of the window that was key
  /// last, or in a new window when none is open or there is no room. A new window is shown without
  /// being made key, and nothing activates uniterm. `stillAllowed` is read again after the wait
  /// for a sheet to leave and before anything opens, so a program revoked meanwhile opens
  /// nothing. `windowOpened` runs with the window before this returns. A program that has a window
  /// opens its forms with `openForm`, which lands them there.
  func openFirstForm(
    _ spec: FormSpec, requester: FormRequester, caller: ScriptCaller, payment: FormPayment,
    stillAllowed: @MainActor () throws -> Void, windowOpened: @MainActor (UInt64) -> Void,
    resolved: @escaping @MainActor (FormOutcome) -> Void
  ) async throws -> ScriptValue

  /// The requester let go of its form. A form still open ends with nothing submitted, and its tab
  /// stays and says so until the requester's next form reuses it or the user closes it.
  func discardForm(requester key: String, window: UInt64)

  /// The requester ended, so its tab goes. A form still open ends with nothing submitted.
  func endForms(requester key: String, window: UInt64)

  /// What the window knows of the tab a terminal session root belongs to, in a pane. The host asks
  /// as it binds a program to that session. A root with no tab record answers nothing.
  func tabFacts(ofSessionRoot root: ProcessIdentity, window: UInt64, pane: NodeID) -> ScriptTabFacts

  /// The power a call needs besides control of panes, or nil when it needs none or its target
  /// cannot be found. The applet's schema names it for a command, and a layout that seeds a
  /// browser page needs browser navigation. The host asks the user about a power the caller
  /// declared and does not yet hold. The window refuses a power the caller never declared.
  func extraPower(for call: ScriptCall, caller: ScriptCaller) -> ControllerPermission?
}

/// What the window layer knows of the tab a session started in.
public struct ScriptTabFacts: Sendable, Equatable {
  /// The tab's title as the applet reported it. It comes from a program, so the host quotes and
  /// bounds it before it shows it.
  public var title: String?

  /// The connection that owns the tab, when a program opened it.
  public var owner: UInt64?

  public init(title: String? = nil, owner: UInt64? = nil) {
    self.title = title
    self.owner = owner
  }
}

extension ScriptWindowAPI {
  public func tabFacts(ofSessionRoot root: ProcessIdentity, window: UInt64, pane: NodeID)
    -> ScriptTabFacts
  {
    ScriptTabFacts()
  }
}
