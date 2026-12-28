import Foundation
import SourceAccess

/// One command as a caller sends it: the applet type and schema version it was written for, its
/// name, and its arguments.
public struct AppletCommandSubmission: Sendable, Equatable {
  public let appletType: String
  public let schemaVersion: AppletSchemaVersion
  public let name: String
  public let arguments: JSONValue

  public init(
    appletType: String, schemaVersion: AppletSchemaVersion, name: String, arguments: JSONValue
  ) {
    self.appletType = appletType
    self.schemaVersion = schemaVersion
    self.name = name
    self.arguments = arguments
  }
}

/// What a caller brings to a command that reads: the paths it named, already opened inside its read
/// scope, and the access it holds now.
///
/// The opens happen before the command is submitted and off the main thread, since a path may sit
/// on a slow volume. The dispatcher asks `access` again as it delivers the command, and checks every
/// opened descriptor against it, so a grant that ended while the command waited leaves no read.
public struct CommandReads {
  /// The result of the scoped open for each path-typed argument, by the argument's name.
  public let opened: [String: Result<OpenedPath, ScopedOpenError>]

  /// What the caller may read and see right now.
  public let access: @MainActor () -> ReadAccess

  /// Names the grant that `access` stands on, or nil while the caller holds none. A grant that ends
  /// and a later one never share a name. The dispatcher asks it as it delivers the command. A
  /// reply the applet holds open fails when the name changes, so a reply built under a grant never
  /// outlives it. A caller whose access shrinks only as its run ends needs no name.
  public let grant: @MainActor () -> UInt64?

  public init(
    opened: [String: Result<OpenedPath, ScopedOpenError>] = [:],
    access: @escaping @MainActor () -> ReadAccess,
    grant: @escaping @MainActor () -> UInt64? = { nil }
  ) {
    self.opened = opened
    self.access = access
    self.grant = grant
  }

  /// A caller with no power: it reads nothing and sees no user's file.
  public static var none: CommandReads { CommandReads(access: { .none }) }
}

/// The shared dispatch every applet command goes through, from a remote caller or an exec driver.
///
/// A submission is checked in a fixed order: the caller's authority, then the applet type and
/// schema version, then the command and its arguments. Only then does it join the queue. The
/// queue delivers in order, a bounded number per main-thread turn, so a flood of commands never
/// holds the main thread. A command whose schema is one per turn is bounded further: at most one
/// is delivered per turn. The bound is per dispatcher, which is per window, so each window
/// delivers its own. Authority is checked again as each command is delivered, so a grant
/// revoked after the checks leaves no effect.
///
/// Every submission gets exactly one reply.
///
/// An applet may answer a command with a pending reply, which it completes later. The dispatcher
/// holds the reply and the caller's authority. It checks the authority again before the reply
/// completes. It fails the reply when the window says the authority may have ended, through
/// `revalidatePending`, and when the pane closes, through `failAllPending`. It holds at most
/// `maximumPending` pending replies, one count for the whole window, and fails the rest as busy.
@MainActor
public final class ControlDispatcher {
  /// Says why the caller may not command the target now, or nil when it may. It is asked at
  /// submission and again at delivery.
  public typealias Authority = @MainActor () -> AppletCommandError?

  public typealias Reply = @MainActor (Result<JSONValue, AppletCommandError>) -> Void

  /// Takes a reply that may carry bytes beside its fields. A caller that reads bytes as bytes,
  /// such as a script, uses this. `Reply` receives the same answer with each byte field as a base64
  /// string.
  public typealias Answer = @MainActor (Result<AppletReply, AppletCommandError>) -> Void

  /// Runs `body` on a later main-thread turn. Tests replace it to step the queue by hand.
  public typealias Scheduler = @MainActor (@escaping @MainActor () -> Void) -> Void

  private struct Entry {
    weak var applet: (any AppletCommandHandling)?
    let command: ValidatedAppletCommand
    let opened: [String: Result<OpenedPath, ScopedOpenError>]
    let access: @MainActor () -> ReadAccess
    let grant: @MainActor () -> UInt64?
    let caller: @MainActor () -> CommandCaller
    let tab: AppletTabID?
    let authority: Authority
    let reply: Answer

    /// The base folder the command named, when its schema declares a granted folder.
    let baseFolder: String?

    /// True when the command's schema says one such command is delivered per turn.
    let onePerTurn: Bool
  }

  private struct PendingEntry {
    weak var applet: (any AppletCommandHandling)?
    let reply: PendingReply
    let authority: Authority
    let answer: Answer
    let caller: AppletCaller?

    /// Asks which read grant the caller holds now, and what it held when the command was
    /// delivered. A reply fails once they differ.
    let grant: @MainActor () -> UInt64?
    let grantAtStart: UInt64?

    /// True when the command's schema says its reply carries nothing a read grant gave it.
    let needsNoReadGrant: Bool
  }

  public let maximumQueued: Int
  public let deliveriesPerTurn: Int
  public let maximumPending: Int

  /// The most pending replies one grant may hold, so a caller that waits on many tabs cannot fill
  /// the window's room and starve every other caller.
  public let maximumPendingPerCaller: Int

  /// Called when an applet breaks the contract, such as a pending reply from a command that may
  /// not wait. The default stops a debug build, since it is the applet's bug. Tests replace it.
  var reportContractViolation: (String) -> Void = { assertionFailure($0) }

  private let schedule: Scheduler
  private var queue: [Entry] = []
  private var head = 0
  private var drainScheduled = false
  private var pending: [Int: PendingEntry] = [:]
  private var nextPendingID = 0

  /// The read grants of delivered commands that some work still holds. Dispatch keeps them
  /// weakly, so a watch goes once nothing an applet started holds it.
  private var watches: [WeakWatch] = []

  private struct WeakWatch {
    weak var watch: ReadGrantWatch?
  }

  /// How many watches dispatch still keeps, live or not yet pruned.
  var keptWatchCount: Int { watches.count }

  public init(
    maximumQueued: Int = 256, deliveriesPerTurn: Int = 32, maximumPending: Int = 64,
    maximumPendingPerCaller: Int = 16,
    schedule: @escaping Scheduler = ControlDispatcher.nextMainTurn
  ) {
    self.maximumQueued = maximumQueued
    self.deliveriesPerTurn = deliveriesPerTurn
    self.maximumPending = maximumPending
    self.maximumPendingPerCaller = maximumPendingPerCaller
    self.schedule = schedule
  }

  isolated deinit {
    let closed = AppletCommandError(.notFound, "the window closed")

    for entry in queue[head...] { entry.reply(.failure(closed)) }
    for entry in pending.values { entry.answer(.failure(closed)) }
  }

  public static func nextMainTurn(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(body) }
  }

  /// How many commands wait for delivery.
  public var queuedCount: Int { queue.count - head }

  /// How many pending replies wait for their applets.
  public var pendingCount: Int { pending.count }

  /// Checks a command and queues it for `applet`. A command that fails a check is answered at
  /// once and never queued.
  ///
  /// A command that names a path needs `reads` to hold an open for each path. Without one the
  /// command is refused, so a caller that holds no path-reading power can never make an applet read.
  ///
  /// `caller` says which grant the command acts under and which powers it holds. A command that
  /// needs a power the grant lacks is refused, here and again at delivery. `tab` is the tab the
  /// caller named, already resolved by the host.
  public func submit(
    _ submission: AppletCommandSubmission, to applet: any Applet, authority: @escaping Authority,
    reads: CommandReads = .none, caller: @escaping @MainActor () -> CommandCaller = { .none },
    tab: AppletTabID? = nil, reply: @escaping Reply
  ) {
    submitCarryingBytes(
      submission, to: applet, authority: authority, reads: reads, caller: caller, tab: tab,
      answer: { result in reply(result.map(\.flattened)) })
  }

  /// Like `submit`, for a caller that reads a reply's bytes
  /// as bytes.
  public func submitCarryingBytes(
    _ submission: AppletCommandSubmission, to applet: any Applet, authority: @escaping Authority,
    reads: CommandReads = .none, caller: @escaping @MainActor () -> CommandCaller = { .none },
    tab: AppletTabID? = nil, answer reply: @escaping Answer
  ) {
    switch check(submission, for: applet, authority: authority, reads: reads, caller: caller()) {
    case .failure(let error):
      reply(.failure(error))

    case .success(let (handler, command, baseFolder)):
      guard queuedCount < maximumQueued else {
        reply(
          .failure(
            AppletCommandError(
              .busy, "\(maximumQueued) commands already wait for this pane. Try again.")))
        return
      }

      queue.append(
        Entry(
          applet: handler, command: command, opened: reads.opened, access: reads.access,
          grant: reads.grant, caller: caller, tab: tab, authority: authority, reply: reply,
          baseFolder: baseFolder,
          onePerTurn: handler.commandSchema.command(named: command.name)?.onePerTurn ?? false))
      scheduleDrain()
    }
  }

  /// The path-typed arguments a command would carry, by the argument's name, when the applet
  /// declares the command and the arguments fit. A caller asks before it opens anything. An empty
  /// answer means the command reads no path, or that it will fail a check before it could.
  public func pathArguments(of submission: AppletCommandSubmission, for applet: any Applet)
    -> [(name: String, path: String)]
  {
    guard let handler = applet as? any AppletCommandHandling,
      handler.commandSchema.appletType == submission.appletType,
      let declared = handler.commandSchema.command(named: submission.name),
      case .object(let fields) = submission.arguments,
      (try? declared.arguments.validate(fields, at: "")) != nil
    else { return [] }

    var found: [(name: String, path: String)] = []

    declared.arguments.collectPaths(in: fields, at: "", into: &found)

    return found
  }

  /// The submission with each path-typed argument passed through `transform`. A caller that
  /// resolves a relative path does it here, before the arguments are checked, since a path argument
  /// must be absolute. A command the applet does not declare, or arguments that are not an object,
  /// come back as they are, for the checks to refuse.
  public func transformingPaths(
    of submission: AppletCommandSubmission, for applet: any Applet, _ transform: (String) -> String
  ) -> AppletCommandSubmission {
    guard let handler = applet as? any AppletCommandHandling,
      handler.commandSchema.appletType == submission.appletType,
      let declared = handler.commandSchema.command(named: submission.name),
      case .object(let fields) = submission.arguments
    else { return submission }

    return AppletCommandSubmission(
      appletType: submission.appletType, schemaVersion: submission.schemaVersion,
      name: submission.name,
      arguments: .object(declared.arguments.transformingPaths(in: fields, transform)))
  }

  private func check(
    _ submission: AppletCommandSubmission, for applet: any Applet, authority: Authority,
    reads: CommandReads, caller: CommandCaller
  ) -> Result<(any AppletCommandHandling, ValidatedAppletCommand, String?), AppletCommandError> {
    if let refusal = authority() { return .failure(refusal) }

    guard let handler = applet as? any AppletCommandHandling else {
      return .failure(AppletCommandError(.refused, "this pane's applet takes no commands"))
    }

    let schema = handler.commandSchema

    guard submission.appletType == schema.appletType else {
      return .failure(
        AppletCommandError(
          .unsupportedApplet,
          "the pane runs a \(schema.appletType) applet, not \(submission.appletType)"))
    }

    guard schema.version.accepts(submission.schemaVersion) else {
      let reason =
        submission.schemaVersion.major == schema.version.major
        ? "a later minor than the applet has"
        : "another major than the applet has"

      return .failure(
        AppletCommandError(
          .unsupportedVersion,
          "the \(schema.appletType) applet takes command schema version \(schema.version.major) "
            + "with a minor up to \(schema.version.minor), and the command was written for "
            + "\(submission.schemaVersion), \(reason). Update the program that sent it, or "
            + "uniterm."))
    }

    if let gone = schema.retiredCommand(named: submission.name) {
      return .failure(
        AppletCommandError(
          .unknownCommand,
          "the \(schema.appletType) applet retired the command \"\(gone.name)\". Use "
            + "\(gone.replacement)",
          reason: "retired"))
    }

    guard let declared = schema.command(named: submission.name) else {
      let names = schema.commands.map(\.name).joined(separator: ", ")

      return .failure(
        AppletCommandError(
          .unknownCommand,
          "the \(schema.appletType) applet has no command \"\(submission.name)\". Its commands "
            + "are \(names.isEmpty ? "none" : names)"))
    }

    if let refusal = Self.missingPermission(of: declared, held: caller.permissions) {
      return .failure(refusal)
    }

    if let refusal = Self.missingCapability(of: declared, in: handler.capabilities) {
      return .failure(refusal)
    }

    let fields: [String: JSONValue]

    switch submission.arguments {
    case .object(let object): fields = object
    case .null: fields = [:]
    default:
      return .failure(AppletCommandError(.badArgument, "the arguments must be an object"))
    }

    if caller.kind == .driver, let bound = schema.maxDriverArgumentBytes,
      let refusal = Self.oversizeRefusal(fields, bound: bound, schema: schema)
    {
      return .failure(refusal)
    }

    do {
      try declared.arguments.validate(fields, at: "the arguments")
    } catch {
      return .failure(error)
    }

    var paths: [(name: String, path: String)] = []

    declared.arguments.collectPaths(in: fields, at: "", into: &paths)

    for path in paths {
      switch reads.opened[path.name] {
      case nil:
        return .failure(Self.unreadable)

      case .failure(let error)?:
        return .failure(Self.refusal(for: error))

      case .success?:
        continue
      }
    }

    let baseFolder = declared.arguments.grantedFolder(in: fields)

    if let baseFolder, case .failure(let error) = Self.relativePart(of: baseFolder, for: caller) {
      return .failure(error)
    }

    return .success(
      (
        handler,
        ValidatedAppletCommand(
          name: submission.name, arguments: declared.arguments.strippingPaths(from: fields)),
        baseFolder
      ))
  }

  private func scheduleDrain() {
    guard !drainScheduled, queuedCount > 0 else { return }

    drainScheduled = true
    schedule { [weak self] in self?.drain() }
  }

  /// Delivers up to `deliveriesPerTurn` commands, then leaves the rest for a later turn.
  ///
  /// A command that is one per turn ends the turn when one has already been delivered. The queue
  /// stops before it and keeps its place, so order holds and the next turn delivers it.
  func drain() {
    drainScheduled = false

    var delivered = 0
    var deliveredCostly = false

    while delivered < deliveriesPerTurn, head < queue.count {
      let entry = queue[head]

      if entry.onePerTurn {
        guard !deliveredCostly else { break }

        deliveredCostly = true
      }

      head += 1
      delivered += 1

      deliver(entry)
    }

    if head == queue.count {
      queue.removeAll(keepingCapacity: true)
      head = 0
    } else if head > 64, head * 2 > queue.count {
      queue.removeFirst(head)
      head = 0
    }

    scheduleDrain()
  }

  private func deliver(_ entry: Entry) {
    guard let applet = entry.applet else {
      entry.reply(.failure(AppletCommandError(.notFound, "the pane closed")))
      return
    }

    if let refusal = entry.authority() {
      entry.reply(.failure(refusal))
      return
    }

    let caller = entry.caller()

    if let refusal = Self.missingPermission(
      of: applet.commandSchema.command(named: entry.command.name), held: caller.permissions)
    {
      entry.reply(.failure(refusal))
      return
    }

    let access = entry.access()
    let grantAtStart = entry.grant()
    let watch = grantAtStart.map { ReadGrantWatch(started: $0, current: entry.grant) }
    var opened: [String: OpenedPath] = [:]

    for (name, result) in entry.opened {
      switch result {
      case .failure(let error):
        entry.reply(.failure(Self.refusal(for: error)))
        return

      case .success(let path):
        guard path.isWithin(access.scope) else {
          entry.reply(.failure(Self.unreadable))
          return
        }

        opened[name] = path
      }
    }

    var imageFolder: ImageFolderGrant?

    if let baseFolder = entry.baseFolder {
      switch Self.relativePart(of: baseFolder, for: caller) {
      case .failure(let error):
        entry.reply(.failure(error))
        return

      case .success(let (input, relative, base)):
        let authority = entry.authority
        let current = entry.caller

        imageFolder = ImageFolderGrant(
          input: input, relative: relative, base: base,
          isLive: { authority() == nil && current().inputFolder == input })
      }
    }

    let command = ValidatedAppletCommand(
      name: entry.command.name, arguments: entry.command.arguments, opened: opened,
      access: access, caller: caller.identity, tab: entry.tab,
      permissions: caller.permissions, standing: caller.standing, callerKind: caller.kind,
      imageFolder: imageFolder, budget: caller.budget, readGrant: watch,
      ownsPaneGroup: caller.ownsPaneGroup)
    let outcome: AppletCommandReply

    if let watch { keep(watch) }

    do {
      outcome = try applet.perform(command)
    } catch {
      entry.reply(.failure(error))
      return
    }

    switch outcome {
    case .immediate(let value):
      entry.reply(.success(AppletReply(value)))

    case .immediateWithBytes(let reply):
      entry.reply(.success(reply))

    case .pending(let reply):
      let schema = applet.commandSchema.command(named: entry.command.name)

      guard schema?.mayWait == true else {
        let name = entry.command.name
        let refusal = AppletCommandError(
          .failed, "the \(name) command is not one that may wait for a reply")

        reportContractViolation("the \(name) command answered pending but may not wait")
        reply.cancel(refusal)
        entry.reply(.failure(refusal))
        return
      }

      hold(
        reply, for: entry, applet: applet, grantAtStart: grantAtStart,
        needsNoReadGrant: schema?.replyNeedsNoReadGrant == true)
    }
  }

  /// The refusal for a driver's arguments past the applet's bound, or nil. The size is the
  /// arguments as compact JSON with slashes unescaped, as the exec wire writes JSON. The text names
  /// the bound, and nothing is cut.
  static func oversizeRefusal(
    _ fields: [String: JSONValue], bound: Int, schema: AppletCommandSchema
  ) -> AppletCommandError? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]

    guard let size = try? encoder.encode(JSONValue.object(fields)).count else {
      return AppletCommandError(.badArgument, "the arguments are not JSON a driver can send")
    }

    guard size > bound else { return nil }

    return AppletCommandError(
      .badArgument,
      "the arguments are \(size) bytes as JSON, and the most one driver command to the "
        + "\(schema.appletType) applet may carry is \(bound) bytes. Nothing ran. Send the rest in "
        + "more commands")
  }

  // MARK: Powers

  /// The refusal for a command whose power the caller does not hold, or nil. It names the power
  /// and how a controller gets it, and never asks the user anything.
  static func missingPermission(
    of command: AppletMessageSchema?, held: Set<AppletCommandPermission>
  ) -> AppletCommandError? {
    guard let needed = command?.permission, !held.contains(needed),
      held.isDisjoint(with: command?.alternatePermissions ?? [])
    else { return nil }

    return AppletCommandError(
      .permissionMissing,
      "the \(command?.name ?? "") command needs the \(needed.rawValue) permission. The "
        + "controller must declare it, and the user must have approved it")
  }

  /// The refusal for a command whose capability the applet's set lacks, or nil. It names the
  /// capability. Nothing ran. A listed capability that cannot run now is the applet's `failed`.
  static func missingCapability(
    of command: AppletMessageSchema?, in set: AppletCapabilitySet
  ) -> AppletCommandError? {
    guard let needed = command?.capability, !set.contains(needed) else { return nil }

    return AppletCommandError(
      .unsupportedCapability,
      "the \(command?.name ?? "") command needs the \(needed) capability, which this build of the "
        + "applet does not have")
  }

  // MARK: Reads

  /// The names of a base folder below the input folder the caller's run holds, or the refusal. The
  /// check is lexical and reads no disk, so the answer says nothing about what exists. A base
  /// folder in a protected place the grant leaves out is outside the grant, as it is for the
  /// approval that made it.
  ///
  /// Where nothing confirmed the folder's real path, a path outside the written one may still lie
  /// inside where it leads. It is passed on as `base`, and each read decides on the disk.
  static func relativePart(of baseFolder: String, for caller: CommandCaller) -> Result<
    (input: AppletInputFolder, relative: [String], base: String?), AppletCommandError
  > {
    guard let input = caller.inputFolder else {
      return .failure(AppletCommandError(.refused, "this run holds no input folder"))
    }

    guard let names = PathComparison.plainComponents(of: baseFolder) else {
      return .failure(
        AppletCommandError(
          .badArgument,
          "the base folder must be an absolute path with no '.', '..', or empty component"))
    }

    // A program may name the base folder by where the input folder leads or as it was written.
    let holders = [input.folder, input.written]
    let found = holders.lazy.compactMap {
      input.comparison.relativePart(of: baseFolder, inside: $0)
    }.first

    // The same place under either name must be outside every protected place.
    let isOpen = holders.allSatisfy { folder in
      guard let relative = found, let holder = PathComparison.plainComponents(of: folder) else {
        return false
      }

      let below = names.suffix(relative.count)

      return input.protected.place(holding: holder + below, strictlyInside: holder) == nil
    }

    if found == nil, input.leadsUnconfirmed { return .success((input, [], baseFolder)) }

    guard let relative = found, isOpen else {
      return .failure(
        AppletCommandError(.refused, "the base folder must lie inside this run's input folder"))
    }

    return .success((input, relative, nil))
  }

  /// The one answer for a path the caller may not read, whatever the reason. It never says whether
  /// the path exists, what it is, or whether the scope held it.
  public static let unreadable = AppletCommandError(
    .refused, "uniterm cannot read that path for you")

  /// The refusal for a path that the scoped open did not open. A path outside the scope gets the
  /// one uniform answer, and only a path inside it may say what is wrong with it.
  public static func refusal(for error: ScopedOpenError) -> AppletCommandError {
    switch error {
    case .unavailable: return unreadable
    case .missing, .otherFolder: return AppletCommandError(.failed, "nothing is at that path")
    case .unsupported:
      return AppletCommandError(.failed, "that path is neither a file nor a folder")
    case .denied: return AppletCommandError(.failed, "the system did not allow reading that path")
    case .tooManyLinks: return AppletCommandError(.failed, "that path goes through too many links")
    case .notGranted:
      return AppletCommandError(
        .refused,
        "this run may not read paths now. It declared the power, and the user allowed the run "
          + "once. Allow for This Run or trust it, and run it again, to let it read")
    case .noGrant:
      return AppletCommandError(
        .refused,
        "this run holds no read grant. Ask for one with request-read, and wait for the user to "
          + "allow it")
    case .grantEnded:
      return grantEnded
    case .unchecked(let reason):
      return AppletCommandError(.failed, "That path could not be checked. \(reason)")
    }
  }

  /// The error for a command refused, or a reply failed, because the run's read grant ended. It
  /// reports no effect undone, since a reply that fails here changed nothing.
  public static let grantEnded = AppletCommandError(
    .refused, "this run's read grant ended. It needs a new run to ask for one again")

  // MARK: Pending replies

  private func hold(
    _ reply: PendingReply, for entry: Entry, applet: any AppletCommandHandling,
    grantAtStart: UInt64?, needsNoReadGrant: Bool
  ) {
    guard pending.count < maximumPending else {
      let busy = AppletCommandError(
        .busy, "\(maximumPending) commands already wait for a reply in this window. Try again.")

      reply.cancel(busy)
      entry.reply(.failure(busy))
      return
    }

    let caller = entry.caller().identity

    guard pending.values.filter({ $0.caller == caller }).count < maximumPendingPerCaller else {
      let busy = AppletCommandError(
        .busy,
        "this program already has \(maximumPendingPerCaller) commands waiting for a reply. Try "
          + "again after one answers.")

      reply.cancel(busy)
      entry.reply(.failure(busy))
      return
    }

    let id = nextPendingID

    nextPendingID += 1

    pending[id] = PendingEntry(
      applet: applet, reply: reply, authority: entry.authority, answer: entry.reply,
      caller: caller, grant: entry.grant, grantAtStart: grantAtStart,
      needsNoReadGrant: needsNoReadGrant)

    let current = entry.caller

    reply.currentPermissions = { current().permissions }
    reply.attach { [weak self] result in self?.finish(id, with: result) }
  }

  /// Answers a pending reply once. A success reaches the caller only if its authority still holds.
  private func finish(_ id: Int, with result: Result<AppletReply, AppletCommandError>) {
    guard let entry = pending.removeValue(forKey: id) else { return }

    switch result {
    case .failure(let error):
      entry.answer(.failure(error))

    case .success(let value):
      if let refusal = entry.authority() ?? Self.endedGrant(of: entry) {
        entry.answer(.failure(refusal))
      } else {
        entry.answer(.success(value))
      }
    }
  }

  /// Asks every pending reply's authority again, and fails each one that is refused now or whose
  /// applet is gone. The window calls it whenever a caller's authority may have ended: a
  /// revocation, a run's end, a disconnect, or a pane's close.
  ///
  /// It also tells the work a command started under a read grant that the grant ended. See
  /// `ReadGrantWatch`.
  public func revalidatePending() {
    for id in pending.keys.sorted() {
      guard let entry = pending[id] else { continue }

      if entry.applet == nil {
        entry.reply.cancel(AppletCommandError(.notFound, "the pane closed"))
      } else if let refusal = entry.authority() ?? Self.endedGrant(of: entry) {
        entry.reply.cancel(refusal)
      }
    }

    for kept in watches { kept.watch?.recheck() }

    watches.removeAll { $0.watch?.hasEnded ?? true }
  }

  /// Keeps `watch` for `revalidatePending`, and drops the watches nothing holds any more.
  private func keep(_ watch: ReadGrantWatch) {
    watches.removeAll { $0.watch == nil }
    watches.append(WeakWatch(watch: watch))
  }

  /// The refusal for a reply built under a read grant that has since ended, or nil. A reply
  /// started with no grant stands whatever the caller is given later, since it carries nothing a
  /// grant gave it. So does a reply whose command's schema says it needs no read grant.
  private static func endedGrant(of entry: PendingEntry) -> AppletCommandError? {
    guard !entry.needsNoReadGrant else { return nil }

    guard let started = entry.grantAtStart, entry.grant() != started else { return nil }

    return grantEnded
  }

  /// Fails every pending reply with `error`, as when the window closes.
  public func failAllPending(_ error: AppletCommandError) {
    for id in pending.keys.sorted() {
      pending[id]?.reply.cancel(error)
    }
  }
}
