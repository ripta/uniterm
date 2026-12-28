import ControllerPackage
import Foundation
import PaneModel
import Preferences
import ProcessInspection
import ScriptWire
import SourceAccess
import StatusKit

/// The main actor's side of scripting. It answers each call a connected script makes, and never
/// waits on a peer.
///
/// A script's status messages post through a producer the status center makes for its transport
/// identity, so a script never posts as uniterm. The label is what the transport established. The
/// script's own name appears only marked as unverified.
@MainActor
public final class ScriptHost {
  /// Makes the producer of a script's source, or says why none came back.
  public typealias ProducerIssuer = @MainActor (_ request: ScriptSourceRequest) -> ProducerRequest

  /// Why a PDF input's index was not made. The text is the user's to read.
  public struct PageIndexFailure: Error, Equatable, Sendable {
    public let text: String

    public init(text: String) {
      self.text = text
    }
  }

  /// Reads the page count and outline titles of the PDF a descriptor holds, in the sandboxed
  /// document helper. The host imports neither the document wire nor the text viewer, so the app
  /// supplies this. The descriptor stays the host's. The indexer duplicates it for its own use and
  /// ends its work when its task is cancelled.
  public typealias PageIndexer =
    @MainActor (_ descriptor: Int32) async -> Result<PageIndexResult, PageIndexFailure>

  /// What the indexer found, before the host checks it. The host trusts none of it.
  public struct PageIndexResult: Equatable, Sendable {
    public struct Title: Equatable, Sendable {
      public let page: Int
      public let title: String

      public init(page: Int, title: String) {
        self.page = page
        self.title = title
      }
    }

    public let pageCount: Int
    public let titles: [Title]

    public init(pageCount: Int, titles: [Title]) {
      self.pageCount = pageCount
      self.titles = titles
    }
  }

  /// How far a run's input file message has come. A run's calls end the window for it.
  enum InputState {
    /// The run declared an input file and was admitted, and no call has been made.
    case awaiting

    /// The descriptor arrived. A second one is refused.
    case received

    /// A call came before the descriptor, so none may follow.
    case closed
  }

  /// The longest producer name shown, in UTF-8 bytes.
  static let maxLabelBytes = 64

  struct Session {
    var name = "script"

    /// The connection presented a token the host turned away. Nothing it sends is answered.
    var refused = false

    var kind = SessionKind.genericPeer
  }

  /// What a connection is, which decides how long its choices last and what they are called. A
  /// run's connection is its run. Any other connection is named a connection.
  enum SessionKind {
    /// A program that is not the bundled command. It keeps the admission any other program on the
    /// socket gets.
    case genericPeer

    /// The bundled command running a script file that declares nothing.
    case bundledRun

    /// A controller run, from a package or a native entry.
    case controllerRun

    /// The bundled command running a declared script file.
    case fileRun

    /// A REPL pane's helper.
    case repl

    /// A `uniterm open` command.
    case openCommand

    /// The bundled command running a question-only session. It runs no script code, and it may
    /// make only the form calls.
    case questionOnly

    var lastsOneRun: Bool { self == .bundledRun || self == .controllerRun || self == .fileRun }
  }

  let listener: ScriptListener
  private let issueProducer: ProducerIssuer
  private let endStatusSource: @MainActor (_ window: UInt64, _ key: String) -> Void
  let endBudgetSource: @MainActor (_ key: String) -> Void
  let windows: (any ScriptWindowAPI)?
  private let sentContent: ScriptSentContent?

  /// Where the content programs sent waits, if the host holds any.
  var sentContentRoot: String? { sentContent?.rootPath }
  let onRefusal: @MainActor (ScriptRefusal) -> Void
  var sessions: [UInt64: Session] = [:]

  /// The key and label of each unbound connection's status source. Working out the label of an
  /// external program reads its executable's path, which must not run on every post. A connection
  /// keeps its peer for its whole life, so the answer holds until the connection closes.
  var unboundStatusIdentities: [UInt64: (key: String, name: String)] = [:]

  /// The REPL channels whose token no helper has spent yet, by token.
  var pendingRepls: [Data: ScriptReplChannel] = [:]

  /// The REPL channel each connection is bound to, by connection.
  var boundRepls: [UInt64: ScriptReplChannel] = [:]

  let reaper: ProcessReaper

  /// Reads a PDF input's index. Without it, a PDF input is refused.
  let pageIndexer: PageIndexer?

  /// The turns that looks at a passed file take, shared with the viewers.
  let reads: DriveReads

  /// The input file message state of each admitted run that declares an input file.
  var inputStates: [UInt64: InputState] = [:]

  /// The page index reads under way, by connection.
  var indexTasks: [UInt64: Task<Void, Never>] = [:]

  /// The calls that may wait on a drive, by connection, so each can be withdrawn.
  var waitingCalls: [UInt64: [UUID: Task<Void, Never>]] = [:]

  /// What bounds a REPL helper, and how the app reads its footprint and the time.
  let replLimits: ReplLimits
  let replProbes: ReplProbes
  var monitor: Task<Void, Never>?
  var lastSample: ContinuousClock.Instant?

  /// True from the first refusal for the budget until the total is back under it. One warning is
  /// recorded for the episode, however many panes are refused.
  var budgetEpisodeAnnounced = false

  /// Tracks spawned terminal session roots for authority checking.
  public let sessionRoots = SessionRootRegistry()

  /// One file a script sent.
  private struct Held {
    let id = UUID()
    var file: URL
    var size: Int
  }

  /// The files a tab may still read from a script's sends. The tab reads `shown`, the last one
  /// whose load committed. The tab is still loading each file in `loading`, and a load that
  /// fails or is superseded leaves `shown` as it was.
  private struct PaneFiles {
    var shown: Held?
    var loading: [UUID: Held] = [:]
  }

  /// A place that holds sent files: a tab of a pane. Each tab keeps its own, so a second send into
  /// one tab never deletes a file another open tab reads. The window always names the tab a send
  /// reached, so a key for sent files has one. A nil tab stands for the whole pane. A key that
  /// finds a pane's session roots has none, and so does the reference of a window layer that does
  /// not model tabs.
  struct PaneKey: Hashable {
    var window: UInt64
    var pane: UInt64
    var tab: String? = nil
  }

  private var held: [PaneKey: PaneFiles] = [:]
  private var task: Task<Void, Never>?

  /// The connections whose program the user denied or revoked, or whose peer was replaced. Their
  /// calls stay refused and are not asked about again. A reconnect is a new connection, so it asks
  /// again.
  private var declined: Set<UInt64> = []

  /// The session roots running in each pane, oldest first. A terminal pane holds one per tab. Only
  /// this table says which pane a root belongs to.
  var paneRoots: [PaneKey: [ProcessIdentity]] = [:]

  /// REPL helpers that presented a valid token before their pane's session root arrived, by
  /// connection. The attach completes or is refused once the root is known.
  var awaitingRoot: [UInt64: (connection: ScriptConnection, channel: ScriptReplChannel)] = [:]

  /// The connections whose control the user revoked. Their calls stay refused for as long as they
  /// stay connected, even when they still run in a remote-controlled pane.
  var revokedControllers: Set<UInt64> = []

  /// What the host keeps for each external program, by connection. It is made when the program is
  /// first seen to act, and it goes when the connection closes.
  var externals: [UInt64: ExternalState] = [:]

  /// Where each program started, by connection. Nothing reads it to decide anything.
  var origins: [UInt64: ProgramOrigin] = [:]

  /// A watch on each connection's peer process, by connection. It reports an exec or an exit as
  /// it happens, so a connection whose peer started another executable loses its authority at
  /// once, and not only at its next call.
  private var peerWatches: [UInt64: any DispatchSourceProcess] = [:]

  /// A watch on each connection's peer for a stop or a continue, by connection. A shell's Ctrl-Z
  /// on a `uniterm run`, or a `kill -STOP` from anywhere, shows through it.
  private var peerStopWatches: [UInt64: ProcessStopWatcher] = [:]

  /// The connections whose peer reads as stopped now.
  var stoppedPeers: Set<UInt64> = []

  /// Where controller snapshots live and how the bundle's command is known. Without it, every
  /// controller run is refused.
  let controllerSettings: ControllerSettings?

  /// The remembered approvals of verified driver packages, which the windows consult.
  public let driverTrust: DriverTrust

  /// The interpreter a user bound to each script driver package. It never grants a power.
  public let interpreterBindings: InterpreterBindings

  /// Where a folder of a read scope, of a launch, or of a protected place leads. The app sets it to
  /// the one that asks the lookup helpers. Until then no folder is checked, so nothing is granted or
  /// remembered by one.
  public var folderResolver: FolderResolving = { _ in
    .unchecked(FolderResolution.notConnectedReason)
  }

  /// As `folderResolver`, and it also says which parts of a folder's path are links. An approval's
  /// folders are judged by this one.
  public var linkResolver: FolderResolving = { _ in
    .unchecked(FolderResolution.notConnectedReason)
  }

  /// The lookups under way, by who waits on each, with what withdraws it.
  var looks: [LookOwner: [UInt64: @Sendable () -> Void]] = [:]

  var lastLookID: UInt64 = 0

  /// The admitted controller runs, by the connection each is bound to.
  var controllerRuns: [UInt64: ControllerRun] = [:] {
    didSet { refreshReadResolutions() }
  }

  /// What was looked up of the read-scope directories of the live runs, and of the links their
  /// approvals follow, by the directory as written. Each is looked up when a run gains it. One that
  /// could not be checked has no entry, and the next request that reads looks again.
  var readFolders: [String: FolderResolution] = [:]

  /// Where each of those directories leads. One with no link in it, or none on disk, maps to
  /// itself.
  var resolvedReadDirectories: [String: String] {
    Dictionary(
      uniqueKeysWithValues: readFolders.map { ($0.key, $0.value.realPath ?? $0.key) })
  }

  /// The lookups under way, by directory, so one change does not start the same work twice.
  var readLooks: [String: Task<Void, Never>] = [:]

  /// The look under way at what each startup review names, by review.
  var reviewLooks: [UInt64: Task<Void, Never>] = [:]

  /// What each admitted Janet run, file run, or direct client was verified from, by connection. A
  /// run that loses its link to its tab asks again from it, as an external program.
  var runArtifacts: [UInt64: KeptRun] = [:]

  /// The programs that talk to the socket directly and that the host holds or reviews, by
  /// connection. Their calls wait for the user's answer instead of being refused.
  var directClients: [UInt64: DirectClient] = [:]

  /// Connections that asked for a controller run the host has not answered yet.
  var controllerAdmissions: Set<UInt64> = []

  /// Counts the starts and ends of removals of remembered policies, and how many are under way.
  /// The policy file is read and changed off the main actor, so a read that a removal overlapped
  /// may hold a policy that is gone. What was read covers a run only when no removal began or
  /// ended since the read began, and none is under way.
  var trustRemovals: UInt64 = 0
  var trustRemovalsUnderWay = 0

  /// Verified runs that wait for the user's startup review, by connection.
  var waitingAdmissions: [UInt64: WaitingAdmission] = [:]

  /// Declared files whose begin the app took and whose declaration has not come, by connection.
  var pendingDeclarations: [UInt64: PendingDeclaration] = [:]

  /// Controller packages whose begin the app took and whose files have not all verified, by
  /// connection.
  var pendingPackages: [UInt64: PendingPackage] = [:]

  /// Replaces how long the command has to send a stream. For a declared file that runs from its
  /// begin to its declaration, and follows the announced byte count, per
  /// `ScriptListener.declarationTimeout(forBytes:)`. For a package it runs from the begin until
  /// the last listed file verifies, and is sized for the largest package. Only tests set it.
  var transferDeadline: TimeInterval?

  /// The command processes that have begun a session, admitted or not, and the REPL helpers that
  /// attached. A command opens its session before any script code runs, so a second begin from the
  /// same process comes from script code. Entries outlive the connection that made them, and go
  /// only when their process has exited and the table needs the room.
  var processSessions: [ProcessSessionKey: UInt64] = [:]

  /// Whether a process is still running. Only a test replaces it, to fill the table with processes
  /// that live and with processes that do not.
  var processIsLive: (pid_t, Int) -> Bool = { ProcessInspection.isRunning(pid: $0, started: $1) }

  /// The most processes the table keeps. A begin that finds it full of live processes is refused.
  static let maxProcessSessions = 1024

  /// Where the user chose how undeclared script files are treated. Without it, they are refused.
  let settings: SettingsStore?
  private var settingsWatch: SettingsObservation?

  /// The reviews of undeclared script files that wait, oldest first, and the runs behind them.
  public internal(set) var undeclaredReviews: [UndeclaredReview] = []
  var waitingUndeclared: [UInt64: WaitingUndeclared] = [:]

  /// The forms every connection opened, by handle.
  var forms = FormSlots()

  /// The requesters whose last form the user submitted, so their next ask spends no question turn.
  /// An entry is one submission's credit, and the ask that takes it removes it.
  var formCredits: [String: FormCredit] = [:]

  /// The commands each live run declared and the events their invocations made, by connection.
  /// One store holds them for every window. A window asks it when its palette opens and when a key
  /// arrives, and keeps no copy, so a revoked run lingers nowhere.
  var commandRuns: [UInt64: RunCommands] = [:]

  /// The reads of command events that wait, by connection. Each holds one of the connection's
  /// in-flight calls until it is answered.
  var commandReads: [UInt64: [PendingCommandRead]] = [:]

  var lastCommandEpoch: UInt64 = 0
  var lastCommandReadSerial: UInt64 = 0

  /// Times a read's wait. Only a test replaces it, so no test sleeps.
  var commandTimer: (Double, @escaping @MainActor () -> Void) -> () -> Void =
    ScriptHost.liveCommandTimer

  /// The most calls one connection may have waiting for the user's answer. The listener lets a
  /// connection hold this many calls unanswered, so a bound here only guards the list itself.
  static let maxHeldCalls = ScriptConnection.maxInFlight

  /// The calls of connections whose begin waits for the full check of the command, in order. They
  /// run, or are refused, once the check decides what the connection is.
  var heldRequests: [UInt64: [ScriptEvent]] = [:]

  /// Connections of a file or controller begin that the cheap check did not take for the command.
  /// Their place in the one-session table is claimed when the full check passes.
  var lateClaims: Set<UInt64> = []

  /// The undeclared runs the user admitted, by connection.
  var undeclaredRuns: [UInt64: UndeclaredRun] = [:]

  /// The startup reviews that wait, oldest first.
  public internal(set) var controllerReviews: [ControllerReview] = []
  var lastReviewID: UInt64 = 0

  /// The permission questions and denials the Pending Requests panel shows. Exec drivers and
  /// terminals put theirs here too.
  public let permissionRequests: PermissionRequests

  /// The clipboard the typed clipboard calls reach. Without one, they are refused.
  let clipboard: (any ScriptClipboard)?

  private var permissionWatch: ChangeObservers.Token?

  /// Where `uniterm open` sends the paths the user allowed. Without it, every open is refused.
  public var fileOpener: (any ScriptFileOpening)?

  /// The icons controllers keep in the menu bar. Without them, the menu bar calls are refused.
  public internal(set) var menuBar: MenuBarIcons?

  /// Runs with the name of a controller whose menu bar icon macOS hid.
  public var onMenuBarIconHidden: ((_ controller: String) -> Void)?

  /// The terminal sessions the user allowed to open files. Memory only, so no restore brings one
  /// back. It ends with the session root, the window, or the host.
  var openGrants: Set<OpenSessionGrant> = []

  /// The clipboard powers the user allowed for the session of an ordinary script connection.
  var clipboardGrants: [UInt64: Set<ControllerPermission>] = [:]

  /// Runs on every change the panel or the Controllers & Permissions window shows: a review, a
  /// run, or a remembered policy.
  public let changes = ChangeObservers()

  /// Native controller launches, by the process that runs them.
  var nativeLaunches: [pid_t: NativeLaunch] = [:]

  /// Runs with a connection's ID when its authority to control panes ends: it closed, the user
  /// revoked it, or its binding to a pane ended. The window layer takes away every group it owns.
  /// It may run more than once for one connection.
  public var onControllerEnded: ((UInt64) -> Void)?

  /// Runs whenever a connection starts or stops acting for a pane: a binding through ancestry, a
  /// REPL attach, an approval of an external program, or any end of one. Pane chrome that names
  /// controllers reads them again.
  public var onControllersChanged: (() -> Void)?

  /// Runs when a review or a question appears or goes away.
  public var onPendingRequestsChanged: (() -> Void)?

  /// Runs with true while any request waits, and with false once none does.
  public var onPendingRequestsActiveChanged: ((Bool) -> Void)?

  /// Without `windows` or `sentContent`, the calls that need them are refused.
  public init(
    listener: ScriptListener, issueProducer: @escaping ProducerIssuer,
    windows: (any ScriptWindowAPI)? = nil, sentContent: ScriptSentContent? = nil,
    onRefusal: @escaping @MainActor (ScriptRefusal) -> Void = { _ in },
    endStatusSource: @escaping @MainActor (_ window: UInt64, _ key: String) -> Void = { _, _ in },
    endBudgetSource: @escaping @MainActor (_ key: String) -> Void = { _ in },
    reaper: ProcessReaper = .live, replLimits: ReplLimits = .live,
    replProbes: ReplProbes = .live, controllers: ControllerSettings? = nil,
    clipboard: (any ScriptClipboard)? = nil,
    permissionRequests: PermissionRequests = PermissionRequests(), settings: SettingsStore? = nil,
    pageIndexer: PageIndexer? = nil, reads: DriveReads = .shared
  ) {
    self.reads = reads
    self.pageIndexer = pageIndexer
    self.settings = settings
    self.controllerSettings = controllers
    driverTrust = DriverTrust(store: controllers?.trust)
    interpreterBindings = InterpreterBindings(store: controllers?.interpreterBindings)
    self.clipboard = clipboard
    self.permissionRequests = permissionRequests
    self.reaper = reaper
    self.replLimits = replLimits
    self.replProbes = replProbes
    self.listener = listener
    self.issueProducer = issueProducer
    self.endStatusSource = endStatusSource
    self.endBudgetSource = endBudgetSource
    self.windows = windows
    self.sentContent = sentContent
    self.onRefusal = onRefusal

    permissionWatch = permissionRequests.changes.add { [weak self] in self?.pendingChanged() }

    if let settings {
      settings.watch(.scriptFileMode)
      settingsWatch = settings.addObserver { [weak self] in self?.scriptFileModeMayHaveChanged() }
    }
  }

  /// The address of this instance, which no other instance shares. A REPL's helper takes it, so
  /// the helper reaches the instance that started it and not another one that is running.
  public var instanceAddress: String { listener.path }

  public func start() {
    guard task == nil else { return }

    if let helper = controllerSettings?.helper {
      Task.detached { helper.prepare() }
    }

    let events = listener.events

    task = Task { [weak self] in
      for await event in events {
        self?.handle(event)
      }
    }

    startMonitor()
  }

  public func stop() {
    for connection in forms.connections { endForms(of: connection) }

    for connection in Array(commandRuns.keys) { endCommands(of: connection) }

    menuBar?.removeAll()

    listener.stop()
    task?.cancel()
    task = nil
    monitor?.cancel()
    monitor = nil

    sessions = [:]
    unboundStatusIdentities = [:]
    processSessions = [:]
    stopControllers()
    settingsWatch?.cancel()
    settingsWatch = nil
    waitingUndeclared = [:]
    undeclaredReviews = []
    undeclaredRuns = [:]
    heldRequests = [:]
    lateClaims = []
    forms.removeAll()

    for watch in peerWatches.values { watch.cancel() }
    for watcher in peerStopWatches.values { watcher.cancel() }

    peerWatches = [:]
    peerStopWatches = [:]
    stoppedPeers = []
    pendingRepls = [:]
    boundRepls = [:]
    awaitingRoot = [:]
    declined = []
    externals = [:]
    origins = [:]
    revokedControllers = []
    clipboardGrants = [:]
    openGrants = []
    formCredits = [:]
    permissionRequests.end { if case .connection = $0 { return true } else { return false } }
  }

  func handle(_ event: ScriptEvent) {
    switch event {
    case .begun(let connection, let name):
      begin(connection, .plain(name))

    case .controllerBegun(let connection, let request):
      sessions[connection.id, default: Session()].name = "controller"
      sessions[connection.id, default: Session()].kind = .controllerRun

      guard claimIfBundledCommand(connection) else {
        refuseController(connection, Self.secondSessionText)
        onRefusal(.secondSession)

        return
      }

      watchPeer(of: connection)
      bindConnection(connection)
      beginController(connection, request)

    case .fileBegun(let connection, let request):
      sessions[connection.id, default: Session()].name = "script"
      sessions[connection.id, default: Session()].kind = .fileRun

      guard claimIfBundledCommand(connection) else {
        refuseController(connection, Self.secondSessionText)
        onRefusal(.secondSession)

        return
      }

      watchPeer(of: connection)
      bindConnection(connection)
      beginFile(connection, request)

    case .packageReceived(let connection, let package):
      receivePackage(connection, package)

    case .fileDeclared(let connection, let json, let inputFolder, let file):
      receiveDeclaration(connection, json: json, inputFolder: inputFolder, file: file)

    case .inputDescribed(let connection, let descriptor):
      receiveInput(connection, descriptor: descriptor)

    case .undeclaredBegun(let connection, let request):
      begin(connection, .undeclared(request))

    case .directDeclared(let connection, let json):
      directDeclared(connection, json: json)

    case .openBegun(let connection, let request):
      beginOpen(connection, request)

    case .questionBegun(let connection):
      beginQuestionOnly(connection)

    case .attached(let connection, let token):
      sessions[connection.id, default: Session()].kind = .repl

      // A token the host did not issue is refused by the attach itself. Only a valid attach counts
      // as the process's session, so a bad token never costs a REPL helper its place.
      if pendingRepls[token] != nil, !claimProcessSession(connection) {
        refuseSecondAttach(connection)

        return
      }

      watchPeer(of: connection)
      attach(connection, token: token)

    case .replLine(let connection, let text):
      boundRepls[connection.id]?.onEvent?(.line(text))

      if boundRepls[connection.id] == nil { connection.close() }

    case .replEvaluating(let connection, let running):
      boundRepls[connection.id]?.evaluationChanged(running)

      if boundRepls[connection.id] == nil { connection.close() }

    case .pong(let connection, let nonce):
      boundRepls[connection.id]?.pong(nonce, now: replProbes.now())

    case .replMemoryLimit(let connection):
      boundRepls[connection.id]?.helperReachedMemoryLimit()

      if boundRepls[connection.id] == nil { connection.close() }

    case .request(let connection, let id, let call):
      guard sessions[connection.id]?.refused != true, !connection.isClosed else { return }

      if inputStates[connection.id] == .awaiting { inputStates[connection.id] = .closed }

      if let held = heldRequests[connection.id] {
        guard held.count < Self.maxHeldCalls else {
          return connection.reply(
            id: id,
            result: .failure(
              .busy,
              "Too many of this program's calls wait for an answer. Call again once it is given."))
        }

        heldRequests[connection.id]?.append(event)

        return
      }

      releaseFilesOfClosedPanes()

      if let refusal = authorize(connection) { return connection.reply(id: id, result: refusal) }

      if let refusal = targetFormRefusal(call, on: connection) {
        return connection.reply(id: id, result: refusal)
      }

      routeRequest(call, id: id, on: connection, once: [])

    case .closed(let connection):
      peerWatches.removeValue(forKey: connection.id)?.cancel()
      peerStopWatches.removeValue(forKey: connection.id)?.cancel()
      stoppedPeers.remove(connection.id)
      clipboardGrants[connection.id] = nil
      controllerConnectionClosed(connection.id)
      dropUndeclared(connection.id)
      heldRequests[connection.id] = nil
      lateClaims.remove(connection.id)
      sessions[connection.id] = nil
      boundRepls.removeValue(forKey: connection.id)?.connectionClosed()
      awaitingRoot[connection.id] = nil
      declined.remove(connection.id)
      revokedControllers.remove(connection.id)
      forgetSource(of: connection.id)
      authorityEnded(connection.id)

    case .refused(_, let refusal):
      onRefusal(refusal)
    }
  }

  /// Runs a call whose power check passed, or that the user allowed once. `once` carries that
  /// one allowed power, so the check at the effect sees the same answer and nothing more.
  func dispatch(
    _ call: ScriptCall, id: UInt32, on connection: ScriptConnection, once: Set<ControllerPermission>
  ) {
    guard !connection.isClosed else { return }

    switch call {
    // These wait on a lookup, which is withdrawn when the connection's authority ends.
    case .openFile, .sendCommand, .openPane, .openTab, .requestLayout, .openWindow:
      let key = UUID()

      waitingCalls[connection.id, default: [:]][key] = Task { @MainActor [weak self] in
        let result =
          await self?.runAsync(call, connection: connection, once: once)
          ?? .failure(.refused, "uniterm is quitting")

        connection.reply(id: id, result: result)
        self?.waitingCalls[connection.id]?[key] = nil
      }

    case .capture, .placeWindow, .adoptGroup:
      Task { @MainActor [weak self] in
        let result =
          await self?.runAsync(call, connection: connection, once: once)
          ?? .failure(.refused, "uniterm is quitting")

        connection.reply(id: id, result: result)
      }

    case .readClipboard, .writeClipboard:
      Task { @MainActor [weak self] in
        let result =
          await self?.performClipboard(call, on: connection, once: once)
          ?? .failure(.refused, "uniterm is quitting")

        connection.reply(id: id, result: result)
      }

    case .openForm, .waitForm, .discardForm:
      runFormCall(call, id: id, on: connection)

    case .readCommandEvents(let cursor, let timeout):
      readCommandEvents(cursor: cursor, timeoutMilliseconds: timeout, id: id, on: connection)

    case .cancelCommandEvents:
      cancelCommandReads(id: id, on: connection)

    default:
      connection.reply(id: id, result: run(call, on: connection, once: once))
    }
  }

  /// The refusal for a call whose power no longer holds at its effect, or nil.
  private func powerRefusal(
    _ call: ScriptCall, on connection: ScriptConnection, once: Set<ControllerPermission>
  ) -> ScriptResult? {
    switch checkPower(call, on: connection, once: once) {
    case .allowed: return nil
    case .refused(let result): return result
    case .needsApproval: return .failure(.refused, "The permission for this call has ended.")
    }
  }

  private func run(
    _ call: ScriptCall, on connection: ScriptConnection, once: Set<ControllerPermission>
  ) -> ScriptResult {
    if let refusal = authorize(connection) { return refusal }

    if let refusal = powerRefusal(call, on: connection, once: once) { return refusal }

    switch call {
    case .postStatus(let level, let text):
      if let external = caller(for: connection), external.isExternal, external.window == nil {
        return .failure(.refused, ScriptCallError.openAPaneFirst.text)
      }

      guard let caller = caller(for: connection) else {
        return .failure(.refused, "uniterm cannot tell which pane this program acts for.")
      }

      switch producer(for: connection, caller: caller) {
      case .issued(let producer):
        producer.post(level: Self.level(level), text: text)

      case .noWindow:
        return .failure(.refused, "uniterm has no window to show the message")

      case .limitReached:
        return .failure(
          .refused,
          "uniterm is at its limit of live status sources. Post again after a script or applet ends."
        )
      }

      return .ok(Data())

    case .listWindows:
      return answer { try requireWindows().listWindows(caller: try requireCaller(connection)) }

    case .setMenuBarIcon(let symbol, let tint):
      return answer { try setMenuBarIcon(symbol: symbol, tint: tint, on: connection) }

    case .setMenuBarMenu(let layout):
      return answer { try setMenuBarMenu(layout: layout, on: connection) }

    case .removeMenuBarIcon:
      return answer { try removeMenuBarIcon(on: connection) }

    case .zoomPane(let target), .unzoomPane(let target):
      return answer {
        let caller = try requireCaller(connection)

        return try requireWindows().setPaneZoom(
          call.kind == .zoomPane, target: target, caller: caller,
          budget: budgetSource(for: connection, caller: caller))
      }

    case .listPanes(let window):
      return answer {
        try requireWindows().listPanes(
          window: window, caller: try requireCaller(connection),
          access: readAccess(for: connection.id))
      }

    case .find(let query):
      return answer {
        try requireWindows().find(
          query, caller: try requireCaller(connection), access: readAccess(for: connection.id))
      }

    case .openPane, .openTab, .openFile, .sendCommand, .requestLayout, .openWindow, .placeWindow,
      .adoptGroup, .readClipboard, .writeClipboard,
      .openForm, .waitForm, .discardForm, .capture, .readCommandEvents,
      .cancelCommandEvents:
      return .failure(.failed, "the call has its own path, and was run as if it did not")

    case .readCapture(let handle, let offset):
      return answer {
        try requireWindows().readCapture(
          handle: handle, offset: offset, caller: try requireCaller(connection))
      }

    case .discardCapture(let handle):
      return answer {
        try requireWindows().discardCapture(handle: handle, caller: try requireCaller(connection))
      }

    case .send(let target, let name, let content):
      return answer {
        try send(content, named: name, to: target, caller: try requireCaller(connection))
      }
    }
  }

  /// The calls that check a directory run off the main actor and answer later.
  private func runAsync(
    _ call: ScriptCall, connection: ScriptConnection, once: Set<ControllerPermission>
  ) async -> ScriptResult {
    if let refusal = authorize(connection) { return refusal }

    if let refusal = powerRefusal(call, on: connection, once: once) { return refusal }

    do {
      let caller = try requireCaller(connection)

      // A call that waits keeps the caller it started with. A connection that came to act for
      // another pane meanwhile is refused, so the call never runs with authority it no longer has.
      //
      // The check may live as long as content a pane keeps from this call, so it holds the host
      // weakly.
      let stillAllowed: @MainActor () throws -> Void = { [weak self] in
        guard let self else { throw ScriptCallError.refused("uniterm is quitting") }

        try self.requireAuthority(connection)

        if case .failure(let kind, let text)? = self.powerRefusal(call, on: connection, once: once)
        {
          throw ScriptCallError(kind, text)
        }

        guard try self.requireCaller(connection) == caller else {
          throw ScriptCallError.refused("This program no longer acts for the pane it called from.")
        }
      }

      switch call {
      case .openPane(let kind, let beside, let axis, let directory, let access):
        return Self.result(
          of: try await requireWindows().openPane(
            kind: kind, beside: beside, axis: axis, directory: directory, access: access,
            caller: caller, budget: budgetSource(for: connection, caller: caller),
            stillAllowed: stillAllowed,
            windowOpened: { [weak self] window in
              if caller.isExternal { self?.externalOpened(connection.id, in: window) }
            }))

      case .openTab(let pane, let directory):
        return Self.result(
          of: try await requireWindows().openTab(
            pane: pane, directory: directory, caller: caller,
            budget: budgetSource(for: connection, caller: caller), stillAllowed: stillAllowed))

      case .openFile(let path, let pane):
        return Self.result(
          of: try await requireWindows().openFile(
            path: path, pane: pane, caller: caller,
            access: { [weak self] in self?.readAccess(for: connection.id) ?? .none },
            powers: { [weak self] in self?.heldPowers(for: connection.id, once: once) ?? [] },
            declared: { [weak self] in self?.liveRun(connection.id)?.scopes ?? [] },
            budget: budgetSource(for: connection, caller: caller), stillAllowed: stillAllowed))

      case .sendCommand(let pane, let type, let version, let command, let arguments):
        return Self.result(
          of: try await requireWindows().sendCommand(
            to: pane, appletType: type, schemaVersion: version, command: command,
            arguments: arguments, caller: caller,
            access: { [weak self] in self?.readAccess(for: connection.id) ?? .none },
            powers: { [weak self] in self?.heldPowers(for: connection.id, once: once) ?? [] },
            standing: { [weak self] in self?.heldPowers(for: connection.id, once: []) ?? [] },
            inputFolder: { [weak self] in self?.inputFolderScope(connection: connection.id) },
            budget: budgetSource(for: connection, caller: caller), stillAllowed: stillAllowed),
          commandRan: true)

      case .openWindow(let layout):
        return Self.result(
          of: try await requireWindows().openWindow(
            layout: layout, caller: caller,
            powers: { [weak self] in self?.heldPowers(for: connection.id, once: once) ?? [] },
            budget: budgetSource(for: connection, caller: caller), stillAllowed: stillAllowed))

      case .placeWindow:
        return Self.result(
          of: try await requireWindows().placeWindow(
            caller: caller, budget: budgetSource(for: connection, caller: caller),
            stillAllowed: stillAllowed))

      case .adoptGroup:
        return Self.result(
          of: try await requireWindows().adoptGroup(
            caller: caller,
            access: { [weak self] in self?.readAccess(for: connection.id) ?? .none },
            stillAllowed: stillAllowed))

      case .requestLayout(let pane, let layout):
        return Self.result(
          of: try await requireWindows().requestLayout(
            anchor: pane, layout: layout, caller: caller,
            powers: { [weak self] in self?.heldPowers(for: connection.id, once: once) ?? [] },
            budget: budgetSource(for: connection, caller: caller), stillAllowed: stillAllowed),
          commandRan: true)

      case .capture(let target, let place):
        return Self.result(
          of: try await requireWindows().capture(
            of: target, place: place, caller: caller,
            source: statusSource(for: connection, caller: caller),
            access: { [weak self] in self?.readAccess(for: connection.id) ?? .none },
            powers: { [weak self] in self?.heldPowers(for: connection.id, once: once) ?? [] },
            stillAllowed: stillAllowed))

      default:
        return .failure(.failed, "the call does not wait")
      }
    } catch {
      return Self.failure(error)
    }
  }

  /// The refusal for a call the connection may not make, or nil when it may. An unbound
  /// connection acts only once the user has approved it as an external program. A binding is
  /// checked again on every call, so a peer that exited, or a session that closed, takes its
  /// authority with it.
  func authorize(_ connection: ScriptConnection) -> ScriptResult? {
    if peerWasReplaced(connection) {
      peerReplaced(connection)

      return .failure(
        .refused,
        "The program that opened this connection has since started another executable, or handed "
          + "the connection on, so the connection has no authority. It must reconnect.")
    }

    if revokedControllers.contains(connection.id) {
      return .failure(
        .refused,
        "You revoked this program's control of uniterm panes. It must reconnect to try again.")
    }

    guard connection.isBound else {
      // A REPL helper waiting for its session root is not a program to ask about. It binds to its
      // own pane or not at all.
      if awaitingRoot[connection.id] != nil {
        return .failure(
          .refused,
          "This REPL's pane has not reported its session identity, so uniterm cannot tell which "
            + "pane it acts for.")
      }

      if declined.contains(connection.id) {
        return .failure(.refused, "You denied this program access to a uniterm pane.")
      }

      if externals[connection.id]?.ended == true {
        return .failure(
          .refused,
          "The window this program opened its panes in has closed, which ended its source. It "
            + "must reconnect.")
      }

      if externalSource(of: connection) != nil { return nil }

      return .failure(.refused, unapprovedText(for: connection))
    }

    guard bindingHolds(connection) else {
      linkBroken(connection)

      // A program that is gone cannot ask. One that still runs is external now, and asks again.
      guard ProcessInspection.isRunning(pid: connection.peer.pid, started: connection.peerStartTime)
      else { return .failure(.refused, "The session this program was running in has closed.") }

      return authorize(connection)
    }

    // A binding found through ancestry lasts only while the ancestry does. A process whose parent
    // exited has been moved to launchd, so it is external from then on.
    if let binding = connection.binding {
      let peer = ProcessIdentity(pid: connection.peer.pid, started: connection.peerStartTime)

      guard ProcessAncestry.findRoot(for: peer, in: sessionRoots) == binding.root else {
        linkBroken(connection)

        return authorize(connection)
      }
    }

    return nil
  }

  /// Watches the connection's peer for an exec or an exit. The watch only hurries the end along.
  /// Every call checks the peer's generation itself, so an event that arrives late changes nothing.
  func watchPeer(of connection: ScriptConnection) {
    guard peerWatches[connection.id] == nil else { return }

    let watch = DispatchSource.makeProcessSource(
      identifier: connection.peer.pid, eventMask: [.exec, .exit], queue: .main)

    watch.setEventHandler { [weak self, weak connection] in
      MainActor.assumeIsolated {
        guard let self, let connection, !connection.isClosed, self.peerWasReplaced(connection)
        else { return }

        self.peerReplaced(connection)
      }
    }

    peerWatches[connection.id] = watch
    watch.activate()

    watchStops(of: connection)

    // An exec that came before the watch started raised no event, so the generation is read once
    // the watch is in place.
    if peerWasReplaced(connection) { peerReplaced(connection) }
  }

  /// Watches the peer for a stop or a continue, and reads its state until it settles. The peer's
  /// start time is read again in microseconds, and a peer that is no longer the admitted process
  /// is not watched.
  private func watchStops(of connection: ScriptConnection) {
    guard peerStopWatches[connection.id] == nil,
      let started = ProcessInspection.startTimeMicroseconds(of: connection.peer.pid),
      started / 1_000_000 == connection.peerStartTime
    else { return }

    let id = connection.id

    let watcher = ProcessStopWatcher(pid: connection.peer.pid, startedMicroseconds: started) {
      [weak self] stopped in
      guard let self else { return }

      if stopped {
        stoppedPeers.insert(id)
      } else {
        stoppedPeers.remove(id)
      }

      noteMenuBarStop(of: id, stopped: stopped)
      controllersChanged()
    }

    peerStopWatches[id] = watcher
    watcher.start()
  }

  /// True when the process the connection admitted still runs but is no longer what speaks on it:
  /// it started another executable, or a process it forked has taken the socket over. A peer that
  /// exited is not counted here. Its binding fails on its own, as a closed session's does.
  func peerWasReplaced(_ connection: ScriptConnection) -> Bool {
    !connection.peerGenerationHolds
      && ProcessInspection.isRunning(pid: connection.peer.pid, started: connection.peerStartTime)
  }

  /// Ends everything a connection could do once its peer is no longer the process it admitted.
  /// Its binding, grant, request, controller run, and owned groups go at once. A Janet run's
  /// snapshot stays until the connection closes. Every call it makes after that is
  /// refused, including one it sent before the exec, since each call reads the generation again.
  private func peerReplaced(_ connection: ScriptConnection) {
    if connection.isBound { connection.unbind() }

    declined.insert(connection.id)
    withdrawLooks(of: .connection(connection.id))
    controllerRuns[connection.id] = nil
    externals[connection.id] = nil
    refuseHeldCalls(
      of: connection,
      "The program that opened this connection has since started another executable, so the "
        + "connection has no authority. It must reconnect.")
    dropWaitingAdmission(connection.id)
    dropPendingDeclaration(connection.id)
    dropUndeclared(connection.id)
    authorityEnded(connection.id)
  }

  /// Throws the refusal `authorize` gives. A call that waits checks again after the wait, since
  /// a grant, a session, or the peer itself can end while it waits.
  func requireAuthority(_ connection: ScriptConnection) throws {
    guard case .failure(let kind, let text)? = authorize(connection) else { return }

    throw ScriptCallError(kind, text)
  }

  /// Where a connection acts from: the pane whose session root its ancestry leads to, or, for an
  /// admitted program with no tab, its window. Nil when the root is in no pane the host knows, and
  /// for a program that nobody approved.
  func caller(for connection: ScriptConnection) -> ScriptCaller? {
    if let binding = connection.binding {
      guard let key = paneKey(for: binding) else { return nil }

      return ScriptCaller(
        connection: connection.id, window: key.window, pane: NodeID(rawValue: key.pane),
        root: binding.root)
    }

    guard let state = externalSource(of: connection) else { return nil }

    return ScriptCaller(connection: connection.id, source: .external(window: state.window))
  }

  /// The pane a session root is recorded for. Nil when no pane holds it.
  func paneKey(of root: ProcessIdentity) -> PaneKey? {
    paneRoots.first(where: { $0.value.contains(root) })?.key
  }

  /// The pane a binding acts from. A binding made with a place acts from that pane only, so a root
  /// that a moved pane reports under another window is not found for it.
  func paneKey(for binding: ConnectionBinding) -> PaneKey? {
    guard let place = binding.place else { return paneKey(of: binding.root) }

    return paneRoots[place]?.contains(binding.root) == true ? place : nil
  }

  /// True while the connection's binding holds: its peer is the process admitted, its root keeps
  /// the generation it bound under, and the root is still recorded for the pane it bound in.
  ///
  /// The pane check makes the answer independent of the order in which a move reports its steps.
  /// The root and generation alone hold again once the new window records the root.
  func bindingHolds(_ connection: ScriptConnection) -> Bool {
    guard connection.validateBinding(registry: sessionRoots) else { return false }
    guard let binding = connection.binding, binding.place != nil else { return true }

    return paneKey(for: binding) != nil
  }

  func requireCaller(_ connection: ScriptConnection) throws -> ScriptCaller {
    guard let caller = caller(for: connection) else {
      throw ScriptCallError.refused("uniterm cannot tell which pane this program acts for.")
    }

    return caller
  }

  func isRevoked(_ id: UInt64) -> Bool {
    revokedControllers.contains(id)
  }

  /// A connection's authority ended. Its clipboard grants and the operations it has waiting go
  /// with it, so no queued request outlives the authority it asked under. A connection that closed
  /// ends here too.
  func authorityEnded(_ id: UInt64) {
    for task in (waitingCalls.removeValue(forKey: id) ?? [:]).values { task.cancel() }
    endForms(of: id)
    endCommands(of: id)
    menuBar?.end(run: id)
    clipboardGrants[id] = nil
    permissionRequests.end(.connection(id))
    permissionRequests.end(.unboundOpen(id))
    onControllerEnded?(id)
    controllersChanged()
  }

  func controllersChanged() {
    onControllersChanged?()
    changes.notify()
  }

  // MARK: Controllers

  /// The connections that act for a pane now: those whose grant names it, and those whose
  /// ancestry leads to one of its session roots. The ones the user revoked are left out, since
  /// their calls are refused. An ancestry binding outlasts the revoke, so only the revoked set
  /// tells the two apart.
  public func controllers(actingFrom window: UInt64, pane: NodeID) -> Set<UInt64> {
    controllers { $0.window == window && $0.pane == pane }.subtracting(revokedControllers)
  }

  /// The connections that act for any pane of a window now, leaving out the ones the user
  /// revoked, since their calls are refused.
  public func controllers(actingIn window: UInt64) -> Set<UInt64> {
    controllers { $0.window == window }.subtracting(revokedControllers)
  }

  /// The session root the connection acts for, when its binding would be accepted on its next call.
  /// It asks the questions `authorize` asks, and changes nothing. A lapse is found, and the binding
  /// taken away, by the connection's next call. A connection the user revoked, or whose peer is no
  /// longer the process it admitted, has none.
  public func controllerSessionRoot(_ id: UInt64) -> ProcessIdentity? {
    guard !revokedControllers.contains(id), let connection = findConnection(id),
      !connection.isClosed, let binding = connection.binding, bindingHolds(connection)
    else { return nil }

    let peer = ProcessIdentity(pid: connection.peer.pid, started: connection.peerStartTime)

    return ProcessAncestry.findRoot(for: peer, in: sessionRoots) == binding.root
      ? binding.root : nil
  }

  /// The connections that act as a tab source and match. An external program acts for no pane, so
  /// none of the pane or window questions find it.
  private func controllers(where matches: (ScriptCaller) -> Bool) -> Set<UInt64> {
    var found = Set<UInt64>()

    for id in sessions.keys {
      guard let connection = findConnection(id), !connection.isClosed,
        let caller = caller(for: connection), !caller.isExternal, matches(caller)
      else { continue }

      found.insert(id)
    }

    return found
  }

  /// Ends the control of each connection. Its calls are refused from now on, including calls it
  /// sent that the host has not read or that wait in a directory check. Its grant ends, and it is
  /// not asked about again. The window layer is told, so the groups it owns lose their owner.
  public func revokeControllers(_ ids: Set<UInt64>) {
    controllerRunsRevoked(ids)

    for id in ids {
      revokedControllers.insert(id)
      declined.insert(id)
      authorityEnded(id)
    }
  }

  /// What pane chrome calls a connection: its script's name and its program's PID. Nil for a
  /// connection that is gone.
  ///
  /// A declared name proves nothing, so a run uniterm identified also shows its kind and ID, started
  /// inside uniterm or not. Only an external program with no such identity, a direct client or an
  /// undeclared run, is named by its claim alone.
  public func controllerName(_ id: UInt64) -> String? {
    controllerNameParts(id)?.full
  }

  /// The same name in parts, so a surface that has little width can bound each part on its own.
  public func controllerNameParts(_ id: UInt64) -> ControllerNameParts? {
    guard let connection = findConnection(id), !connection.isClosed else { return nil }

    let name = sessions[id]?.name ?? "script"
    let pid = connection.peer.pid

    if isExternalProgram(id) {
      guard let run = controllerRuns[id], !run.isDirectClient else {
        return ControllerNameParts(
          name: controllerRuns[id]?.name ?? name, kind: "external", pid: pid)
      }

      return ControllerNameParts(
        name: run.name, kind: "external \(Self.kindName(of: run))",
        id: run.identity.controllerID, pid: pid)
    }

    if let run = controllerRuns[id] {
      return ControllerNameParts(
        name: name, kind: Self.kindName(of: run), id: run.identity.controllerID, pid: pid)
    }

    return ControllerNameParts(name: name, pid: pid)
  }

  private static func kindName(of run: ControllerRun) -> String {
    run.isDirectClient
      ? "direct client" : run.identity.artifact == .file ? "declared file" : "controller"
  }

  private func requireWindows() throws -> any ScriptWindowAPI {
    guard let windows else { throw ScriptCallError.refused("uniterm has no windows to script") }

    return windows
  }

  /// Validates the peer's ancestry and binds the connection to a session root when found. A
  /// connection that cannot be bound stays unbound. It is an external program, which acts only
  /// once the user has approved it.
  func bindConnection(_ connection: ScriptConnection) {
    let peerIdentity = ProcessIdentity(
      pid: connection.peer.pid, started: connection.peerStartTime)

    guard peerIdentity.isRunning else { return }

    guard let root = ProcessAncestry.findRoot(for: peerIdentity, in: sessionRoots) else {
      return
    }

    guard let generation = sessionRoots.sessionGeneration(for: root) else {
      return
    }

    // A tab that an external program opened does not bind. A run in it is external as well.
    guard recordOrigin(of: connection, root: root) else {
      controllersChanged()

      return
    }

    connection.bind(to: root, generation: generation, place: paneKey(of: root))
    controllersChanged()
  }

  /// Checks the pane first, so a refused send writes nothing. A file the pane did not take is
  /// removed at once.
  ///
  /// The check and the send run with no suspension between them, so the pane cannot change in
  /// between. The reply never waits for the file to load. The pane returns its load, and the host
  /// awaits it off the reply path. A return frees the pane's earlier file, since the pane shows
  /// this one. A throw or a cancel frees this file, since the pane still shows the earlier one.
  private func send(
    _ content: Data, named name: String, to target: ScriptTarget, caller: ScriptCaller
  ) throws -> ScriptValue {
    let windows = try requireWindows()

    guard let sentContent else { throw ScriptCallError.refused("uniterm cannot hold content") }

    try ScriptSentContent.checkName(name)
    let pane = try windows.prepareSend(to: target, caller: caller)

    // At most 1 MiB, a known size, so ADR-08 lets this write run on the main actor.
    let file = try sentContent.write(content, named: name)
    let sent: ScriptSend

    do {
      sent = try windows.send(to: target, file: file, caller: caller)
    } catch {
      sentContent.discard(file, size: content.count)

      throw error
    }

    let key = PaneKey(window: pane.window, pane: pane.pane, tab: pane.tab)
    let new = Held(file: file, size: content.count)
    let load = sent.load

    held[key, default: PaneFiles()].loading[new.id] = new

    Task { [weak self] in
      do {
        try await load.value
        self?.sentLoadCommitted(new)
      } catch {
        self?.sentLoadEnded(new)
      }
    }

    return sent.reply
  }

  /// The pane that holds `file` while it loads. A pane that moved to another window has its files
  /// under the window that holds it now, so a load that began before the move finds them there.
  private func key(loading file: Held) -> PaneKey? {
    held.first { $0.value.loading[file.id] != nil }?.key
  }

  /// The pane shows `file` now. The file it showed before is no longer needed. A file the host no
  /// longer holds, because its pane closed, changes nothing.
  private func sentLoadCommitted(_ file: Held) {
    guard let sentContent, let key = key(loading: file), var files = held[key],
      files.loading.removeValue(forKey: file.id) != nil
    else { return }

    if let previous = files.shown { sentContent.discard(previous.file, size: previous.size) }

    files.shown = file
    held[key] = files
  }

  /// The pane did not take `file`, because it failed to load or a later swap took its place.
  private func sentLoadEnded(_ file: Held) {
    guard let sentContent, let key = key(loading: file), var files = held[key],
      files.loading.removeValue(forKey: file.id) != nil
    else { return }

    sentContent.discard(file.file, size: file.size)
    held[key] = files
  }

  /// Removes every file of each tab that has closed, and gives its bytes back. A tab that is open
  /// keeps what it may still read: the file it shows, and each file it is loading. A pane that
  /// closed takes all its tabs with it.
  private func releaseFilesOfClosedPanes() {
    guard let windows, let sentContent else { return }

    for (key, files) in held
    where !windows.isOpen(ScriptPaneReference(window: key.window, pane: key.pane, tab: key.tab)) {
      for file in Array(files.loading.values) + (files.shown.map { [$0] } ?? []) {
        sentContent.discard(file.file, size: file.size)
      }

      held[key] = nil
    }
  }

  /// Runs a function and turns what it returns, or throws, into the call's reply.
  private func answer(_ body: () throws -> ScriptValue) -> ScriptResult {
    do {
      return Self.result(of: try body())
    } catch {
      return Self.failure(error)
    }
  }

  /// A reply the frame cannot hold becomes a failure the script sees. For an applet command,
  /// which has already run by then, the failure says so, so the script never takes the command
  /// for one that was refused.
  static func result(of value: ScriptValue, commandRan: Bool = false) -> ScriptResult {
    let kind: ScriptFailureKind = commandRan ? .replyLost : .failed
    let lead = commandRan ? "the command ran, but its reply" : "the answer"

    do {
      let payload = try value.encoded()

      guard payload.count <= ScriptProtocol.maxReplyPayload else {
        return .failure(kind, "\(lead) is too large for one reply")
      }

      return .ok(payload)
    } catch {
      return .failure(kind, "\(lead) could not be sent: \(error)")
    }
  }

  static func failure(_ error: any Error) -> ScriptResult {
    guard let error = error as? ScriptCallError else {
      return .failure(.failed, "the call failed: \(error)")
    }

    return .failure(error.kind, error.text)
  }

  /// The producer a connection's post goes through. It is made again for each post, since the
  /// center keeps the source and forgets it at its limit, or when its pane closes.
  private func producer(for connection: ScriptConnection, caller: ScriptCaller) -> ProducerRequest {
    issueProducer(statusSource(for: connection, caller: caller))
  }

  private static func level(_ level: ScriptStatusLevel) -> StatusLevel {
    switch level {
    case .info: return .info
    case .warning: return .warning
    case .error: return .error
    }
  }

  /// The script names its own label, so the label is cleaned like any text from outside.
  static func label(for name: String) -> String {
    let cleaned = StatusText.bounded(name, maximumBytes: maxLabelBytes)

    return cleaned.isEmpty ? "script" : cleaned
  }

  /// Records a terminal session root for authority checking. The identity comes from the
  /// terminal's report of the process it spawned, never from a caller.
  public func recordSessionRoot(
    _ identity: ProcessIdentity, sessionGeneration: UInt64, window: UInt64, pane: NodeID
  ) {
    sessionRoots.add(
      SessionRootRegistry.SessionRoot(identity: identity, sessionGeneration: sessionGeneration))

    let key = PaneKey(window: window, pane: pane.rawValue)

    paneRoots[key, default: []].removeAll { $0 == identity }
    paneRoots[key, default: []].append(identity)
  }

  /// Removes a terminal session root when its session closes or is replaced. Every grant to that
  /// session ends.
  public func removeSessionRoot(_ identity: ProcessIdentity, window: UInt64, pane: NodeID) {
    let acting = controllers(actingFrom: window, pane: pane).filter {
      findConnection($0)?.binding?.root == identity
    }

    let generation = sessionRoots.sessionGeneration(for: identity)

    sessionRoots.remove(identity)

    if let generation {
      endStatusSource(window, Self.sessionKey(identity, generation: generation))
    }

    let key = PaneKey(window: window, pane: pane.rawValue)

    paneRoots[key]?.removeAll { $0 == identity }

    if paneRoots[key]?.isEmpty == true { paneRoots[key] = nil }

    endOpenGrants { $0.root == identity }
    acting.forEach(authorityEnded)
    endForms(ofSession: identity, generation: generation, window: window)
  }

  /// Forgets every session root in a closed window, and ends every grant to one of its panes. The
  /// applets report their own sessions ending as the window closes. This also covers a session
  /// whose end was never reported.
  public func windowClosed(_ window: UInt64) {
    for run in controllerRuns.values where run.window == window {
      endCommands(of: run.connection)
      menuBar?.end(run: run.connection)
    }

    for (key, roots) in paneRoots where key.window == window {
      roots.forEach(sessionRoots.remove)
      paneRoots[key] = nil
      endOpenGrants { grant in roots.contains(grant.root) }
    }

    endExternals(inWindow: window)
  }

  /// A pane moved into a window of its own and kept its ID. The files a script sent to any of its
  /// tabs follow it, since the pane still shows them. The host would otherwise take the pane for
  /// closed and give the files back at the next call. A load that has yet to settle commits under
  /// the new window.
  ///
  /// The session roots are not moved here. The panes report each one ending in the old window and
  /// starting in the new one.
  public func paneMoved(from window: UInt64, pane: NodeID, to destination: UInt64) {
    for key in held.keys where key.window == window && key.pane == pane.rawValue {
      guard let files = held.removeValue(forKey: key) else { continue }

      held[PaneKey(window: destination, pane: pane.rawValue, tab: key.tab)] = files
    }
  }

  /// The session root a grant to the pane binds to, or nil when the pane runs no recorded session.
  /// A pane with several tabs runs several sessions, and the newest one that still runs is chosen.
  public func sessionRoot(window: UInt64, pane: NodeID) -> ProcessIdentity? {
    paneRoots[PaneKey(window: window, pane: pane.rawValue)]?.last(where: sessionRoots.contains)
  }

  func findConnection(_ id: UInt64) -> ScriptConnection? {
    listener.findConnection(id)
  }
}
