import AppletKit
import ChildGuardWire
import ControllerPackage
import Darwin
import Foundation
import ProcessInspection
import SourceAccess
import StatusKit

/// One running exec driver attached to one applet.
///
/// Applet events go to the driver's stdin, and commands from its stdout go through shared dispatch
/// to the applet. The driver's stderr goes to the window history as info, through a producer
/// labelled with the driver, and takes no turn on the status bar. An exit or a protocol failure is
/// a typed warning from the host, never a level read from the driver's own text.
///
/// The channel connects to the applet's event outlet, so the applet's close ends it. Ending takes
/// the driver's authority away at once, and the child is shut down on other threads.
@MainActor
public final class ExecDriverChannel: AppletEventSink {
  /// The grant a driver's commands to its own pane act under. The window names the run's owner
  /// another way, so a window that ends part of a run's authority ends this grant by this name.
  ///
  /// `run` is the number the window issued the run, which no other run in the app shares. Each run
  /// is a grant of its own, so an applet that keeps state for one run never serves it to the next
  /// run in the same pane.
  public static func caller(paneIdentity: String, run: UInt64) -> AppletCaller {
    AppletCaller(grant: "driver \(paneIdentity) run \(run)")
  }

  /// Why a channel ended.
  public enum End: Sendable, Equatable, CustomStringConvertible {
    /// The pane, the applet, or the user ended it. Nothing is reported.
    case closed

    /// The driver exited. The status is the raw `waitpid` status.
    case exited(Int32)

    /// The driver broke the wire's rules or its bounds.
    case failed(String)

    /// The two sides do not support each other's hello, or the driver refused the app.
    case refused(String)

    public var description: String {
      switch self {
      case .closed:
        return "The driver was stopped."

      case .exited(let status):
        let signal = status & 0x7F

        return signal == 0
          ? "The driver exited with status \((status >> 8) & 0xFF)."
          : "The driver was ended by signal \(signal)."

      case .failed(let reason):
        return "The driver was stopped because \(reason)."

      case .refused(let reason):
        return reason
      }
    }
  }

  /// What the window tells the channel about the places a driver names. The channel never reads
  /// an identity itself, so it asks.
  public struct Places: Sendable {
    /// The tab of the driver's own pane that an identity names, or nil for any other text.
    public var resolveTab: @MainActor (String) -> AppletTabID?

    /// Names the places in a reply: a tab the applet reports by its own ID gets its identity, and
    /// the reply carries the pane's identity beside it.
    public var describe: @MainActor (JSONValue) -> JSONValue

    public init(
      resolveTab: @escaping @MainActor (String) -> AppletTabID?,
      describe: @escaping @MainActor (JSONValue) -> JSONValue
    ) {
      self.resolveTab = resolveTab
      self.describe = describe
    }

    /// Names no place, for a test of the wire alone.
    public static let none = Places(resolveTab: { _ in nil }, describe: { $0 })
  }

  /// What the answer to a place no one may name says. It is the same for a place that is not open
  /// and a place the driver may not reach.
  public static let noSuchPlace =
    "No place with that identity is open, or this driver may not reach it."

  /// What a driver asks of its window beyond its own applet. The window answers each one, and
  /// checks the driver's authority itself.
  public enum HostRequest: Sendable, Equatable {
    /// A layout for the driver's subtree, anchored at its own pane.
    case layout(JSONValue)

    /// A command for a member of a group the driver owns, by the identities of the pane and the
    /// tab.
    case command(pane: String, tab: String?, AppletCommandSubmission)

    /// A search for the tabs or panes the driver may name.
    case find(ExecFindQuery)

    /// A read of the clipboard. The reply is `{"text": ...}`, with null for no text.
    case clipboardRead

    /// A write of plain text to the clipboard, of at most `maxClipboardBytes`. The channel
    /// refuses a longer one that reached it as one message. The reply is an empty object.
    case clipboardWrite(String)

    /// The commands the driver declares, already read against the bounds and the key spellings. The
    /// reply waits for the user's answer. It is an empty object when the user allows them, and an
    /// error when the user denies them, the request ends, or the window refuses the declaration.
    case declareCommands([DeclaredCommand])

    /// The directories the driver asks to have read for it, already read against the bounds and
    /// resolved against the folder the driver started in. The reply waits for the user's answer.
    /// It lists the granted directories when the user allows the request, and is an error when the
    /// user denies it, the request ends, or the window refuses it.
    case requestRead(ReadScope)

    /// A capture of a pane, by its identity, and of a tab the identity names when the capture shows
    /// one. The reply is held until the PNG is ready. It carries a handle, or an error with a
    /// reason.
    case capture(pane: String, of: ExecCaptureTarget, tab: String?)

    /// A read of one chunk of a kept capture. The reply is `{"data": ..., "offset": ...}`. The
    /// channel holds the read until its reply has room in the outbound queue.
    case readResult(handle: String, offset: Int)

    /// Frees a kept capture. The reply is an empty object.
    case discard(handle: String)
  }

  /// Opens the paths a driver's command names, inside the driver's read grant, and says what the
  /// driver may read when the command is delivered. The paths are absolute. The channel resolved a
  /// relative one against the folder the driver started in.
  public typealias PathOpener =
    @MainActor (_ paths: [(name: String, path: String)]) async -> CommandReads

  /// Answers a host request with one reply. A window that offers none refuses every request.
  public typealias HostHandler = @MainActor (HostRequest, @escaping ControlDispatcher.Reply) -> Void

  public enum Phase: Sendable, Equatable {
    /// The app sent its hello and waits for the driver's.
    case greeting

    /// Both hellos were accepted. Commands and events flow.
    case connected

    case ended(End)
  }

  public private(set) var phase: Phase = .greeting

  /// The schema version the driver named in its hello, which its own commands carry.
  private var driverSchemaVersion: AppletSchemaVersion?

  private let launch: ExecLaunch

  /// The fixed command line of a verified package, which runs in place of a bare executable. A
  /// native entry is the copy's entry. An interpreter entry is the interpreter, the flags the
  /// descriptor fixes, and the copy's script.
  private let command: [String]?

  /// Runs once the transport has ended: the child exited and its output reached its end. A channel
  /// that ended earlier, by close or by failure, still waits for this, since the child's group may
  /// be shutting down. The notify closure holds it, so a channel that is released first still
  /// reports it.
  private let transportEnded: (@MainActor () -> Void)?
  private let environment: ExecEnvironment
  private weak var applet: (any AppletCommandHandling)?
  private let schema: AppletCommandSchema
  private let dispatcher: ControlDispatcher
  private let authority: ControlDispatcher.Authority
  private let makeProducer: @MainActor (pid_t) -> StatusProducer?
  private var producer: StatusProducer?
  private let onEnd: @MainActor (End) -> Void
  private let killGrace: DispatchTimeInterval

  /// What ends the driver if the app dies. Nil runs the driver unguarded.
  private let registrar: (any ChildRegistrar)?
  private let host: HostHandler?
  private let openPaths: PathOpener?
  private let currentReads: @MainActor () -> CommandReads
  private let paneIdentity: String

  /// The grant the driver's commands to its own pane act under, which is this run's alone.
  public let ownGrant: AppletCaller

  private let places: Places

  private var transport: ExecTransport?
  private var exitStatus: Int32?
  private var drainScheduled = false

  /// True while a drain waits for the stderr ingress to let a held partial line go.
  private var tailCheckScheduled = false

  /// `authority` is the window's check that this driver still drives the pane. The channel adds
  /// its own: a channel that has ended commands nothing. `host` answers the driver's layout
  /// requests, its finds, and its commands to other panes, and nil refuses them. `paneIdentity` is
  /// the identity of the driver's own pane, which the hello carries. A command that names it acts
  /// on the driver's own applet under `authority` alone. `run` is the number the window issued this
  /// run, which names the grant those commands carry.
  ///
  /// `producer` makes the channel's status producer. It runs once the child has its process ID, so
  /// the name it issues can carry the PID.
  ///
  /// `reads` opens the paths a command to the driver's own pane names. Without it, such a command
  /// is refused, as it is for a driver that holds no read grant.
  ///
  /// `currentReads` gives what a command with no path carries, and what the driver's events are
  /// built with: the access the driver holds, and the grant it stands on. Without it the driver
  /// holds nothing.
  ///
  /// `command` is a verified package's fixed command line, which uniterm spawns with the launch's
  /// arguments after it. `transportEnded` runs when the driver's process and its output are both
  /// done, however the channel itself ended.
  public init(
    launch: ExecLaunch, command: [String]? = nil, transportEnded: (@MainActor () -> Void)? = nil,
    environment: ExecEnvironment, applet: any AppletCommandHandling,
    paneIdentity: String, run: UInt64, budget: ProgramBudgetSource, places: Places = .none,
    dispatcher: ControlDispatcher, authority: @escaping ControlDispatcher.Authority,
    producer: @escaping @MainActor (pid_t) -> StatusProducer?,
    killGrace: DispatchTimeInterval = .seconds(2), registrar: (any ChildRegistrar)? = nil,
    host: HostHandler? = nil,
    reads: PathOpener? = nil, currentReads: @escaping @MainActor () -> CommandReads = { .none },
    onEnd: @escaping @MainActor (End) -> Void
  ) {
    self.registrar = registrar
    openPaths = reads
    self.currentReads = currentReads
    self.paneIdentity = paneIdentity
    ownGrant = Self.caller(paneIdentity: paneIdentity, run: run)
    self.budget = budget
    self.places = places
    self.launch = launch
    self.command = command
    self.transportEnded = transportEnded
    self.environment = environment
    self.applet = applet
    schema = applet.commandSchema
    self.dispatcher = dispatcher
    self.authority = authority
    makeProducer = producer
    self.killGrace = killGrace
    self.host = host
    self.onEnd = onEnd
  }

  /// The budget the driver's commands spend, on its own pane and on any other. It is the driver
  /// run's, so a new run is the user's own Run or Restart, and never the driver's.
  private let budget: ProgramBudgetSource

  /// The child's process ID while it runs.
  public var pid: pid_t? { transport?.pid }

  /// Whether the driver's process is stopped, and whether uniterm stopped it. The process's
  /// observed state is the truth. The record marks only the stops uniterm made.
  public private(set) var suspension = SuspensionState()

  /// Runs when the driver's state changes, or when uniterm sends a stop or a continue.
  public var onSuspensionChange: (@MainActor (SuspensionState) -> Void)?

  private var stopWatcher: ProcessStopWatcher?

  /// Stops the driver and everything it started, by its process group, as Ctrl-Z stops a program
  /// in a shell. The driver keeps its grant, its groups, and its tabs. A call it sent before the
  /// stop still runs, and its reply waits in the driver's input until it continues.
  public func suspend() {
    guard isConnected, let transport else { return }

    // A driver is spawned into a group of its own, which it leads, so this refuses only when the
    // driver has already gone or has left its group. The user is told, and nothing is sent.
    guard transport.suspendGroup() else {
      producer?.post(
        failure: .contentUnavailable,
        text:
          "uniterm could not suspend the driver, since its process group is gone or not its own.")

      return
    }

    suspension.stopSent()
    stopWatcher?.settle()
    onSuspensionChange?(suspension)
  }

  /// Continues the driver's group. It works on a stop that something outside uniterm made.
  public func resume() {
    guard !isEnded, let transport, suspension.canResume, transport.resumeGroup() else { return }

    suspension.continueSent()
    stopWatcher?.settle()
    onSuspensionChange?(suspension)
  }

  public var isConnected: Bool { phase == .connected }

  /// Connects to the applet's outlet, spawns the driver, and sends the app's hello. An applet
  /// whose outlet has closed spawns nothing, and the channel ends at once. A spawn that fails
  /// throws, and the channel ends with no report, since the caller reports it.
  public func start() throws {
    guard transport == nil, !isEnded else { return }

    guard let applet, applet.events.connect(self) else {
      end(.closed)
      return
    }

    let transport: ExecTransport
    let arguments = (command ?? []) + launch.arguments
    let ended = transportEnded

    do {
      transport = try ExecTransport.spawn(
        arguments: arguments, directory: launch.directory,
        environment: environment.environment(adding: launch.environment), killGrace: killGrace,
        registrar: registrar
      ) { [weak self] event in
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            if case .exited = event { ended?() }

            self?.handle(event)
          }
        }
      }
    } catch {
      phase = .ended(.closed)
      applet.events.disconnect(self)
      throw error
    }

    self.transport = transport
    producer = makeProducer(transport.pid)

    if let started = ProcessInspection.startTimeMicroseconds(of: transport.pid) {
      let watcher = ProcessStopWatcher(pid: transport.pid, startedMicroseconds: started) {
        [weak self] stopped in
        guard let self, suspension.observe(stopped: stopped) else { return }

        onSuspensionChange?(suspension)
      }

      stopWatcher = watcher
      watcher.start()
    }

    transport.start()
    transport.send(
      ExecWire.frame(
        .hello(
          protocolVersion: ExecProtocol.version, appletType: schema.appletType,
          schemaVersion: schema.version, paneID: paneIdentity)))
  }

  /// Ends the channel: authority at once, the child on other threads.
  public func close() {
    end(.closed)
  }

  /// Ends the channel at quit, and waits until `deadline` at most for the driver to end on
  /// SIGTERM before its group gets SIGKILL. Close every channel first, so their SIGTERMs go out
  /// together and the waits overlap.
  public func finishForQuit(by deadline: Date) {
    let transport = self.transport

    end(.closed)
    transport?.finishForQuit(by: deadline)
  }

  // MARK: AppletEventSink

  /// An event goes to the driver only once both hellos are accepted. Before that, and after the
  /// channel ends, it goes nowhere. An event the schema does not declare, or whose data does not
  /// fit its schema, is the applet's mistake and is not sent.
  ///
  /// The driver named the schema version it was written for in its hello. An event that a later
  /// minor added is not sent to it, and a field a later minor added is cut from the events it does
  /// receive, so a driver never gets a message it could not know to ignore.
  public func deliver(event name: String, data: JSONValue) {
    guard isConnected, let declared = schema.event(named: name) else { return }

    guard case .object(let fields) = data,
      (try? declared.arguments.validate(fields, at: "the event")) != nil,
      let sent = declared.event(
        fields, deliveredTo: driverSchemaVersion ?? schema.version, of: schema)
    else { return }

    // An event that names a tab carries the applet's own ID. The driver names a tab by identity,
    // so the window turns it into one, as it does for a reply.
    transport?.send(ExecWire.frame(.event(name: name, data: places.describe(.object(sent)))))
  }

  /// The access the driver holds now, which the applet builds each event with. A channel that is
  /// not connected tells nothing, so a late event carries the empty access too.
  public var readAccess: ReadAccess { isConnected ? currentReads().access() : .none }

  /// The run's own grant while the channel is connected, which its commands to this pane carry.
  public var commandGrant: AppletCaller? { isConnected ? ownGrant : nil }

  public func outletClosed() {
    end(.closed)
  }

  // MARK: Commands

  /// Pushes the user's invocation of one of the driver's commands. False when the channel is not
  /// connected or the frame could not be queued, and nothing is sent.
  ///
  /// The frame queues behind every frame already queued, so a declaration's success reply always
  /// comes first.
  @discardableResult
  public func pushInvocation(command: String, pane: String, input: ExecInvocationInput) -> Bool {
    guard isConnected, let transport else { return false }

    return transport.send(
      ExecWire.frame(.invocation(command: command, pane: pane, input: input)), kind: .invocation)
  }

  /// Tells the user something about the driver, under the driver's own status source, which labels
  /// it with the driver and counts it against the driver's own budget.
  public func post(warning text: String) {
    producer?.post(level: .warning, text: text)
  }

  /// Ends the driver's commands while its run goes on, and tells the driver.
  ///
  /// Invocation frames still queued are dropped. Every other queued frame keeps its place. A frame
  /// the writer already took is written whole.
  public func endCommands(because reason: ExecCommandsEnd) {
    guard isConnected, let transport else { return }

    transport.dropQueuedInvocations()
    transport.send(ExecWire.frame(.commandsEnded(reason)))
  }

  /// Tells the driver its read grant ended, and that a path it names is refused from now on.
  public func endRead(because reason: ExecReadEnd) {
    guard isConnected, let transport else { return }

    transport.send(ExecWire.frame(.readEnded(reason)))
  }

  // MARK: Transport

  private func handle(_ event: ExecTransportEvent) {
    switch event {
    case .messagesReady:
      drain()

    case .stderrReady:
      recordStderr()

    case .outboundRoom:
      releaseHeldReads()

    case .failed(let failure):
      end(.failed(failure.description))

    case .exited(let status):
      exitStatus = status
      drain()
    }
  }

  /// Handles at most `framesPerTurn` messages, then yields the main thread. Window shortcuts and
  /// every other event run between turns, however fast the driver writes.
  private func drain() {
    drainScheduled = false

    guard let transport, !isEnded else { return }

    let (messages, remaining) = transport.takeMessages(limit: ExecProtocol.framesPerTurn)

    for message in messages {
      guard !isEnded else { return }

      handle(message)
    }

    if remaining {
      scheduleDrain()
    } else if let exitStatus {
      end(.exited(exitStatus))
    }
  }

  private func scheduleDrain() {
    guard !drainScheduled else { return }

    drainScheduled = true

    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated { self?.drain() }
    }
  }

  private var isEnded: Bool {
    if case .ended = phase { return true }

    return false
  }

  private func handle(_ message: ExecDriverMessage) {
    switch (phase, message) {
    case (.greeting, .hello(_, let type, let schemaVersion)):
      greet(type: type, schemaVersion: schemaVersion)

    case (.greeting, .helloOfAnotherVersion(let version)):
      refuse(
        code: "unsupported-version",
        text: "The driver speaks exec protocol \(version), and this uniterm speaks "
          + "\(ExecProtocol.version). \(ExecProtocol.staleDriverAdvice)")

    case (.connected, .hello), (.connected, .helloOfAnotherVersion):
      end(.failed("it sent a second hello"))

    case (.greeting, .command), (.greeting, .find), (.greeting, .layout),
      (.greeting, .clipboardRead), (.greeting, .clipboardWrite), (.greeting, .declareCommands),
      (.greeting, .requestRead), (.greeting, .capture), (.greeting, .readResult),
      (.greeting, .discard):
      end(.failed("it sent a command before its hello"))

    case (
      .connected,
      .command(let id, let pane, let tab, let type, let version, let name, let arguments)
    ):
      guard pane == paneIdentity else {
        let submission = AppletCommandSubmission(
          appletType: type, schemaVersion: version, name: name, arguments: arguments)

        holdIfRead(named: name, id: id) { [self] in
          ask(.command(pane: pane, tab: tab, submission), id: id)
        }

        return
      }

      holdIfRead(named: name, id: id) { [self] in
        runOwn(
          id: id, tab: tab, appletType: type, schemaVersion: version, name: name,
          arguments: arguments)
      }

    case (.connected, .find(let id, let query)):
      ask(.find(query), id: id)

    case (.connected, .layout(let id, let layout)):
      ask(.layout(layout), id: id)

    case (.connected, .clipboardRead(let id)):
      ask(.clipboardRead, id: id)

    case (.connected, .clipboardWrite(let id, let text)):
      guard text.utf8.count <= ExecProtocol.maxClipboardBytes else {
        answer(
          id: id,
          with: .failure(
            AppletCommandError(
              .badArgument,
              "The text is \(text.utf8.count) bytes, more than the "
                + "\(ExecProtocol.maxClipboardBytes) bytes a driver may write to the clipboard.")))
        return
      }

      ask(.clipboardWrite(text), id: id)

    case (.connected, .declareCommands(let id, let list)):
      do {
        ask(.declareCommands(try ExecWire.declaredCommands(list)), id: id)
      } catch {
        answer(id: id, with: .failure(AppletCommandError(.badArgument, "\(error)")))
      }

    case (.connected, .requestRead(let id, let list)):
      do {
        let directories = try ExecWire.readDirectories(list).map { launch.resolving($0) }

        ask(.requestRead(try ReadScope(directories: directories)), id: id)
      } catch let error as ReadScopeError {
        answer(id: id, with: .failure(AppletCommandError(.badArgument, error.description)))
      } catch {
        answer(id: id, with: .failure(AppletCommandError(.badArgument, "\(error)")))
      }

    case (.connected, .capture(let id, let pane, let of, let tab)):
      ask(.capture(pane: pane, of: of, tab: tab), id: id)

    case (.connected, .readResult(let id, let handle, let offset)):
      // The reply's frame is tagged, so a revocation can replace it while it waits to be written.
      holdIfRead(named: "read-result", id: id) { [self] in
        guard let host else {
          return answer(
            id: id,
            with: .failure(
              AppletCommandError(.refused, "this pane's driver may act only on its pane")))
        }

        host(.readResult(handle: handle, offset: offset)) { [weak self] in
          self?.answer(id: id, with: $0, kind: .captureRead(id: id))
        }
      }

    case (.connected, .discard(let id, let handle)):
      ask(.discard(handle: handle), id: id)

    case (_, .refusal(let text)):
      end(.refused("The driver refused uniterm: \(StatusText.bounded(text, maximumBytes: 256))"))

    case (.ended, _):
      return
    }
  }

  /// Both sides must support the other. A driver that names another applet type or schema version
  /// is told why, and the channel ends before any command runs. A driver at another protocol
  /// version never gets here.
  private func greet(type: String, schemaVersion: AppletSchemaVersion) {
    if type != schema.appletType {
      refuse(
        code: "unsupported-applet",
        text:
          "The driver was written for a \(type) applet, and this pane runs \(schema.appletType).")

      return
    }

    guard schema.version.accepts(schemaVersion) else {
      refuse(
        code: "unsupported-version",
        text:
          "The driver was written for \(type) schema version \(schemaVersion), and this pane takes "
          + "version \(schema.version.major) with a minor up to \(schema.version.minor). Update "
          + "the driver or uniterm.")

      return
    }

    driverSchemaVersion = schemaVersion
    phase = .connected
    applet?.events.sinkAttached(self)
  }

  private func refuse(code: String, text: String) {
    transport?.send(ExecWire.frame(.error(id: nil, code: code, message: text)))
    end(.refused(text))
  }

  /// A command that names the driver's own pane. It needs the authority of the driver's run and no
  /// more, so it works after the user disconnects the pane or revokes the run. The command names
  /// the applet and schema version it was written for, and each must be the ones its hello named.
  private func runOwn(
    id: JSONValue, tab named: String?, appletType: String, schemaVersion: AppletSchemaVersion,
    name: String, arguments: JSONValue
  ) {
    guard let applet else {
      end(.closed)
      return
    }

    guard appletType == schema.appletType else {
      return answer(
        id: id,
        with: .failure(
          AppletCommandError(
            .unsupportedApplet,
            "The command names the applet \(appletType), and the driver's hello named "
              + "\(schema.appletType).")))
    }

    guard schemaVersion == (driverSchemaVersion ?? schema.version) else {
      return answer(
        id: id,
        with: .failure(
          AppletCommandError(
            .unsupportedVersion,
            "The command names schema version \(schemaVersion), and the driver's hello named "
              + "\(driverSchemaVersion ?? schema.version).")))
    }

    var tab: AppletTabID?

    if let named {
      guard let resolved = places.resolveTab(named) else {
        return answer(
          id: id, with: .failure(AppletCommandError(.notFound, Self.noSuchPlace)))
      }

      tab = resolved
    }

    if let refusal = schema.targetRefusal(for: name, in: applet, tab: tab) {
      return answer(id: id, with: .failure(AppletCommandError(.badArgument, refusal)))
    }

    // A relative path means a place under the folder the driver started in. It resolves before the
    // arguments are checked, since a path argument must be absolute.
    let submission = dispatcher.transformingPaths(
      of: AppletCommandSubmission(
        appletType: schema.appletType, schemaVersion: schemaVersion, name: name,
        arguments: arguments),
      for: applet, { launch.resolving($0) })

    let paths = dispatcher.pathArguments(of: submission, for: applet)

    guard !paths.isEmpty, let openPaths else {
      return submitOwn(submission, to: applet, id: id, tab: tab, reads: currentReads())
    }

    // The walk reads the disk off the main thread, so the command is submitted when it returns.
    Task { @MainActor [weak self, weak applet] in
      let reads = await openPaths(paths)

      guard let self, let applet, isConnected else { return }

      submitOwn(submission, to: applet, id: id, tab: tab, reads: reads)
    }
  }

  private func submitOwn(
    _ submission: AppletCommandSubmission, to applet: any AppletCommandHandling, id: JSONValue,
    tab: AppletTabID?, reads: CommandReads
  ) {
    dispatcher.submit(
      submission, to: applet,
      authority: { [weak self] in
        guard let self, isConnected else {
          return AppletCommandError(.refused, "the driver no longer drives this pane")
        }

        return authority()
      },
      reads: reads,
      caller: { [ownGrant, budget] in
        CommandCaller(identity: ownGrant, kind: .driver, budget: budget)
      },
      tab: tab,
      reply: { [weak self] result in
        guard let self else { return }

        answer(id: id, with: result.map { places.describe($0) })
      })
  }

  /// Hands a request beyond the driver's own applet to the window. The window checks the
  /// driver's authority, and the reply reaches the driver only while the channel is connected.
  private func ask(_ request: HostRequest, id: JSONValue) {
    guard let host else {
      answer(
        id: id,
        with: .failure(AppletCommandError(.refused, "this pane's driver may act only on its pane")))
      return
    }

    host(request) { [weak self] in self?.answer(id: id, with: $0) }
  }

  // MARK: Held reads

  /// A read waiting for room in the outbound queue, in the order the driver sent it.
  private struct HeldRead {
    let id: JSONValue
    let run: @MainActor () -> Void
  }

  private var heldReads: [HeldRead] = []

  /// The held ids that were released and have not been answered. Each counts for a full chunk
  /// against the threshold, since its reply is not queued yet.
  private var runningReads: Set<String> = []

  /// How many reads wait for room.
  public var heldReadCount: Int { heldReads.count }

  /// Runs a command at once, unless it is a read of a kept result. Such a read waits until the
  /// outbound queue has room for its reply, and it resolves its handle when it runs, so a handle
  /// freed while it waited answers as a freed handle does. A read past the held count is refused
  /// with `busy`, and the driver stays connected.
  private func holdIfRead(named name: String, id: JSONValue, run: @escaping @MainActor () -> Void) {
    guard ExecProtocol.heldCommands.contains(name) else { return run() }

    guard heldReads.count < ExecProtocol.maxHeldReads else {
      return answer(
        id: id,
        with: .failure(
          AppletCommandError(
            .busy,
            "\(ExecProtocol.maxHeldReads) reads already wait for room. Send this one again after "
              + "reading some replies.")))
    }

    heldReads.append(HeldRead(id: id, run: run))
    releaseHeldReads()
  }

  private func hasRoomForRead() -> Bool {
    guard let transport else { return false }

    return transport.retainedOutbound + (runningReads.count + 1) * ExecProtocol.heldReadReserve
      <= ExecProtocol.heldReadThreshold
  }

  /// Runs held reads in order while the queue has room. When one still waits, the writer is asked to
  /// say when it next frees room.
  private func releaseHeldReads() {
    while isConnected, let next = heldReads.first, hasRoomForRead() {
      heldReads.removeFirst()
      runningReads.insert(Self.key(of: next.id))
      next.run()
    }

    if isConnected, !heldReads.isEmpty { transport?.requestRoomSignal() }
  }

  /// Answers every held read with `error` and sends none of them. The window calls it when the run
  /// that sent them ends, or the user revokes it.
  public func failHeldReads(_ error: AppletCommandError) {
    let held = heldReads

    heldReads = []

    for read in held { answer(id: read.id, with: .failure(error)) }
  }

  private static func errorFrame(id: JSONValue, _ error: AppletCommandError) -> Data {
    ExecWire.frame(
      .error(
        id: id, code: error.code.rawValue, message: error.message, reason: error.reason))
  }

  /// Replaces every capture read reply that is queued and not yet written with an error reply for
  /// its request, in the same place. The window calls it when the user revokes the driver, with the
  /// error each of those requests gets. A reply being written is neither cut short nor sent twice.
  public func replaceQueuedCaptureReads(with error: AppletCommandError) {
    transport?.replaceQueuedCaptureReads { Self.errorFrame(id: $0, error) }
  }

  private static func key(of id: JSONValue) -> String {
    (try? String(decoding: JSONEncoder().encode(id), as: UTF8.self)) ?? ""
  }

  private func answer(
    id: JSONValue, with result: Result<JSONValue, AppletCommandError>,
    kind: ExecOutboundKind = .ordinary
  ) {
    runningReads.remove(Self.key(of: id))

    guard isConnected else { return }

    switch result {
    case .success(let value):
      transport?.send(ExecWire.frame(.reply(id: id, result: value)), kind: kind)

    case .failure(let error):
      transport?.send(Self.errorFrame(id: id, error))
    }

    if !heldReads.isEmpty { releaseHeldReads() }
  }

  private func recordStderr() {
    guard let stderr = transport?.stderr else { return }

    let batch = stderr.drain()

    if !batch.isEmpty { producer?.record(stderr: batch) }

    scheduleTailCheck(at: stderr.tailDeadline)
  }

  /// Drains again when a held partial line is due, so a driver that writes part of a line and goes
  /// quiet still shows it. The drain then reschedules while text keeps extending the tail.
  private func scheduleTailCheck(at deadline: ContinuousClock.Instant?) {
    guard let deadline, !tailCheckScheduled, !isEnded else { return }

    tailCheckScheduled = true

    let wait = max(.zero, deadline - ContinuousClock.now)
    let seconds = Double(wait.components.seconds) + Double(wait.components.attoseconds) / 1e18

    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }

        self.tailCheckScheduled = false
        self.recordStderr()
      }
    }
  }

  private func end(_ reason: End) {
    guard !isEnded else { return }

    phase = .ended(reason)
    heldReads = []
    runningReads = []
    stopWatcher?.cancel()
    stopWatcher = nil
    applet?.events.disconnect(self)
    transport?.close()
    transport?.stderr.finish()
    recordStderr()

    if reason != .closed {
      producer?.post(failure: .contentUnavailable, text: reason.description)
    }

    onEnd(reason)
  }
}
