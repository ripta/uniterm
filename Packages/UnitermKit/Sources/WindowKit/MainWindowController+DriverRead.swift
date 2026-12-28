import AppKit
import AppletKit
import ControllerPackage
import ControllerTrust
import ExecDriver
import PaneModel
import ScriptHost
import SourceAccess

/// What a run's one request to have paths read for it has come to. A run asks once, and the user's
/// answer holds for the rest of the run.
enum DriverReadState: Equatable {
  /// Nothing reached the panel. A request refused for its bounds, a malformed list, or a full panel
  /// leaves the run here, so the driver may send another.
  case none

  /// A request waits for the panel or for the user's answer.
  case pending

  /// The user allowed this scope for this run.
  case granted(DriverReadGrant)

  /// The user denied the request. It holds for the run.
  case denied

  /// The grant stood, and the user revoked the driver. Its paths are refused as ended.
  case ended
}

/// The scope a run holds, with its directories' links resolved off the main thread when the user
/// answered, as a controller's are.
struct DriverReadGrant: Equatable {
  /// The scope as the run holds it, each directory with what it is held to.
  let scope: ReadScope

  let resolved: [String: String]

  /// The scope as the driver asked for it, and what was found of its folders, so that a change of
  /// the remembered approvals is judged against the same request.
  let asked: ReadScope
  var found: [String: FolderResolution] = [:]
  var places: ProtectedLocations? = .current

  /// The scope as `held` has it. A directory held to nothing follows no link.
  static func holding(_ asked: ReadScope, as held: ReadScope) -> ReadScope {
    asked.following(
      Dictionary(
        uniqueKeysWithValues: asked.directories.map {
          ($0, held.followed[$0] ?? FolderHold(links: []))
        }))
  }
}

/// How many path walks one driver run has running. Each run has its own, so a walk that never
/// returns costs only the run that sent it, and a later run starts with every slot free.
@MainActor
final class DriverWalks {
  var running = 0

  private var tasks: [UInt64: Task<[String: Result<OpenedPath, ScopedOpenError>], Never>] = [:]
  private var held: [UInt64: Task<Void, Never>] = [:]
  private var lastID: UInt64 = 0

  /// Runs one walk, which `cancelAll()` withdraws from the lookup helper it waits on.
  func run(
    _ walk: @escaping @Sendable () async -> [String: Result<OpenedPath, ScopedOpenError>]
  ) async -> [String: Result<OpenedPath, ScopedOpenError>] {
    lastID += 1

    let id = lastID
    let task = Task { await walk() }
    tasks[id] = task
    running += 1

    let opened = await task.value

    running -= 1
    tasks[id] = nil

    return opened
  }

  /// Nothing may use what a run's walks would open once its authority ends or its pane closes.
  func cancelAll() {
    for task in tasks.values { task.cancel() }
    for task in held.values { task.cancel() }
  }

  /// Runs other work of the run that waits on lookups, such as a layout. It takes no walk's place.
  func hold(_ work: @escaping @MainActor () async -> Void) {
    lastID += 1

    let id = lastID

    held[id] = Task { [weak self] in
      await work()
      self?.held[id] = nil
    }
  }
}

extension ExecAttachment {
  /// The scope the user allowed for this run, or nil when the run holds none.
  var readGrant: DriverReadGrant? {
    if case .granted(let grant) = readState { return grant }

    return nil
  }

  /// What the run may read and be told right now. It is built here from the attachment alone, so
  /// every command and every reply to this driver is given the same one.
  var readAccess: ReadAccess {
    guard let grant = readGrant, !revoked else { return .none }

    return ReadAccess(scope: grant.scope, resolvedDirectories: grant.resolved)
  }

  /// Names the grant that `readAccess` stands on, or nil while the run holds none. It changes
  /// when the grant ends, so a reply built under it can tell. A revoke clears it at once, before the
  /// state itself leaves `granted`.
  var readGrantToken: UInt64? {
    guard readGrant != nil, !revoked else { return nil }

    return readGeneration
  }
}

/// What the Pending Requests panel says about a driver's request to have paths read.
enum DriverReadText {
  /// The most directories the row lists. The rest are counted.
  static let maximumListed = 8

  static let title = "Read files and folders"

  /// The power the row asks under, which no other power of a driver shares.
  static let power = "path-read"

  static func detail(driver: String, scope: ReadScope, resolved: [String: String]) -> String {
    var lines = [
      "The driver \(driver) asks uniterm to open and report on files and folders in these "
        + "directories for it."
    ]

    // The panel shows its first lines without scrolling, so what is asked for stands above what the
    // grant means, and a list that runs past them says first how long it is.
    if scope.directories.count > 1 { lines.append("\(scope.directories.count) directories:") }

    for directory in scope.directories.prefix(maximumListed) {
      lines.append("  " + LaunchApprovalText.escaped(directory))

      if let real = resolved[directory], real != directory {
        lines.append("    which leads to " + LaunchApprovalText.escaped(real))
      }
    }

    let rest = scope.directories.count - maximumListed

    if rest > 0 { lines.append("  and \(rest) more \(rest == 1 ? "directory" : "directories")") }

    lines += ControllerReviewText.protectedLines(of: scope, resolved: resolved, indent: "  ")
    lines += [
      "",
      "The grant governs what uniterm opens and reports for the driver. It does not limit what "
        + "the driver itself can read.",
      "Allow for This Run lets it, until this run ends or you revoke it. Deny refuses it for the "
        + "rest of this run.",
      "If a link here moves during this run, uniterm follows it. If a real folder here becomes a "
        + "link, this run stops reading it.",
    ]

    return lines.joined(separator: "\n")
  }
}

// MARK: A driver's request

extension MainWindowController {
  /// Answers a driver's request to have paths read for it. The user's answer is the reply, so the
  /// reply waits in the Pending Requests panel. No path reads before the user chooses Allow for
  /// This Run, and the success reply is queued before the grant stands, so a driver never learns of
  /// a path it may read ahead of the answer.
  ///
  /// Only a request that reaches the panel uses up the run's one request. One refused for its
  /// bounds never gets here. One refused because the panel is full leaves the run able to send
  /// another.
  func driverRequestedRead(
    _ scope: ReadScope, attachment: ExecAttachment, run: UInt64, pane: NodeID,
    drives: @escaping @MainActor () -> Bool, reply: @escaping ControlDispatcher.Reply
  ) {
    if let refusal = readRefusal(of: attachment) { return reply(.failure(refusal)) }

    let gate = attachment.readGate()

    // Where the directories lead is looked up, so the panel can name a protected place that a link
    // leads into. The run holds its one request from here, so a second one is refused while this
    // one is looked up.
    attachment.readState = .pending

    let resolve = folderResolver
    let trace = linkResolver
    let identity = attachment.packageRun?.trustIdentity

    attachment.walks.hold { @MainActor [weak self, weak attachment] in
      // The links are sought once, and both the panel and the grant rest on this answer.
      var found = await FolderResolution.of(scope.directories, using: trace)
      var places: ProtectedLocations? = .current

      if let identity, let trust = self?.driverTrust {
        let wanted: Set<ControllerPermission> = [.pathRead(scope)]
        let more = trust.foldersToLook(for: wanted, identity).subtracting(found.keys)

        found.merge(await FolderResolution.of(more, using: trace)) { first, _ in first }
        places = await trust.places(for: wanted, identity, using: resolve)
      }

      let asked = ResolvedFolders(found.filter { scope.directories.contains($0.key) })
      var refusal: AppletCommandError?

      if let gate {
        refusal = await gate.refusal(of: scope, found: asked, using: resolve)
      } else if !asked.unchecked.isEmpty {
        refusal = Self.readNotChecked
      }

      if let refusal, let attachment, attachment.run == run, attachment.readState == .pending {
        // A request refused for what it names, or for what could not be checked, uses up nothing,
        // so the driver may ask again.
        attachment.readState = .none

        return reply(.failure(refusal))
      }

      guard let self, let attachment, attachment.run == run, attachment.readState == .pending,
        drives(), !attachment.revoked
      else {
        // A request that never reached the panel leaves the run able to ask once.
        if let attachment, attachment.run == run, attachment.readState == .pending {
          attachment.readState = .none
        }

        return reply(.failure(Self.readRequestEnded))
      }

      let resolved = asked.real
      let coverage = rememberedReadCoverage(
        of: scope, found: found, places: places, attachment: attachment, run: run)

      if let coverage, coverage.uncovered.isEmpty {
        let held = coverage.grant.lazy.compactMap { permission -> ReadScope? in
          if case .pathRead(let scope) = permission.kind { scope } else { nil }
        }.first

        // The reply is queued before the grant stands, as an answer's is.
        reply(
          .success(.object(["directories": .array(scope.directories.map { .string($0) })])))
        attachment.readRemembered = true
        attachment.readState = .granted(
          DriverReadGrant(
            scope: DriverReadGrant.holding(scope, as: held ?? scope), resolved: resolved,
            asked: scope, found: found, places: places))

        return refreshControlMarks()
      }

      // A folder that could not be checked is read only under an approval that records the link
      // before it, so nothing else is asked about it.
      guard asked.unchecked.isEmpty else {
        attachment.readState = .none

        return reply(.failure(Self.readNotChecked))
      }

      askRead(
        scope, found: found, resolved: resolved, attachment: attachment, run: run, pane: pane,
        drives: drives, reply: reply)
    }
  }

  private func askRead(
    _ scope: ReadScope, found: [String: FolderResolution], resolved: [String: String],
    attachment: ExecAttachment, run: UInt64, pane: NodeID,
    drives: @escaping @MainActor () -> Bool, reply: @escaping ControlDispatcher.Reply
  ) {
    let name = Self.driverName(of: attachment)

    // The run is held to what the row shows, so nothing is looked up again after the answer.
    let shown = ControllerPermission.pathRead(scope).followingAsShown(found)
    var held = scope

    if case .pathRead(let followed) = shown.kind { held = followed }

    let grant = DriverReadGrant(
      scope: DriverReadGrant.holding(scope, as: held), resolved: resolved, asked: scope,
      found: found)
    let outcome = permissionRequests.ask(
      PermissionRequests.Key(
        requester: .driver(window: scriptWindowID, pane: pane.rawValue, run: run),
        power: DriverReadText.power),
      subject: name, pid: attachment.channel?.pid, title: DriverReadText.title,
      detail: DriverReadText.detail(driver: name, scope: scope, resolved: resolved),
      sessionTitle: "Allow for This Run", offering: .runOnly
    ) { [weak self, weak attachment] answer in
      guard let self, let attachment, attachment.run == run else {
        return reply(.failure(Self.readRequestEnded))
      }

      driverAnsweredRead(
        answer, grant: grant, attachment: attachment, drives: drives, reply: reply)
    }

    switch outcome {
    case .waiting:
      break

    case .denied:
      attachment.readState = .denied
      reply(.failure(Self.readDenied))

    case .busy:
      attachment.readState = .none
      reply(
        .failure(
          AppletCommandError(
            .busy,
            "Too many of this driver's requests wait. Send the request again after the user "
              + "answers some.")))
    }
  }

  private static let readDenied = AppletCommandError(
    .refused, "You denied this driver's request to read paths. It stays denied until this run ends."
  )

  /// It names no folder and no reason, since the driver holds no grant to be told of one.
  nonisolated static let readNotChecked = AppletCommandError(
    .failed,
    "A folder of this request could not be checked, so nothing was allowed or remembered. Send "
      + "the request again.")

  private static let readRequestEnded = AppletCommandError(
    .refused, "The request ended before you answered it.")

  /// Why a request cannot reach the panel now, or nil when it can.
  private func readRefusal(of attachment: ExecAttachment) -> AppletCommandError? {
    guard !attachment.revoked else {
      return AppletCommandError(
        .refused, "You revoked this driver. It needs a new run to ask to read paths.")
    }

    switch attachment.readState {
    case .none:
      return nil

    case .pending:
      return AppletCommandError(
        .refused, "A request already waits for your answer. A run asks to read paths once.")

    case .granted, .ended:
      return AppletCommandError(
        .refused,
        "This run already asked to read paths. A driver that needs another directory needs a new "
          + "run.")

    case .denied:
      return Self.readDenied
    }
  }

  private func driverAnsweredRead(
    _ answer: PermissionRequests.Answer, grant: DriverReadGrant, attachment: ExecAttachment,
    drives: @MainActor () -> Bool, reply: ControlDispatcher.Reply
  ) {
    guard case .pending = attachment.readState else {
      return reply(.failure(Self.readRequestEnded))
    }

    switch answer {
    case .deny:
      attachment.readState = .denied
      reply(.failure(Self.readDenied))

    case .withdrawn:
      attachment.readState = .none
      reply(.failure(Self.readRequestEnded))

    case .allowOnce:
      // The store never delivers Allow Once to a run-only row.
      assertionFailure("a run-only row never answers Allow Once")
      attachment.readState = .none
      reply(.failure(Self.readRequestEnded))

    case .allowForSession:
      guard drives(), !attachment.revoked else {
        attachment.readState = .none

        return reply(.failure(Self.readRequestEnded))
      }

      // The reply is queued before the grant stands, so the driver hears yes before any path it
      // names can read.
      reply(
        .success(.object(["directories": .array(grant.scope.directories.map { .string($0) })])))
      attachment.readState = .granted(grant)

      refreshControlMarks()
    }
  }

  // MARK: A driver's path commands

  /// Opens the paths a driver's command names, inside the driver's scope, and hands back what the
  /// command carries to dispatch. The paths are absolute. A relative one was resolved against the
  /// folder the driver started in before the command's arguments were checked.
  ///
  /// A command that names a path while the run holds no grant is refused as having none, and one
  /// sent after a revoke is refused as ended. A path outside the scope fails as any unreadable path
  /// does, whatever the reason. A run has a few walks at once, and the rest fail as not checked.
  func driverOpenedPaths(
    _ paths: [(name: String, path: String)], attachment: ExecAttachment
  ) async -> CommandReads {
    guard !paths.isEmpty else { return Self.driverReads(of: attachment) }

    func refused(_ error: ScopedOpenError) -> CommandReads {
      Self.driverReads(
        of: attachment,
        opened: Dictionary(uniqueKeysWithValues: paths.map { ($0.name, .failure(error)) }))
    }

    guard let grant = attachment.readGrant, !attachment.revoked else {
      return refused(attachment.readState == .ended ? .grantEnded : .noGrant)
    }

    let slots = attachment.walks

    guard slots.running < maxDriverWalks else {
      return refused(.unchecked(WindowScripting.tooManyWalks))
    }

    let access = ReadAccess(scope: grant.scope, resolvedDirectories: grant.resolved)
    let opener = scopedOpener
    let opened = await slots.run { await WindowScripting.open(paths, in: access, using: opener) }

    return Self.driverReads(of: attachment, opened: opened)
  }

  /// What every command to a driver carries, and the one place it is built. The access and the
  /// grant it stands on are read from the attachment when the dispatcher asks, so a command never
  /// holds more than the run holds when it is delivered. A command with no attachment carries
  /// nothing.
  static func driverReads(
    of attachment: ExecAttachment?,
    opened: [String: Result<OpenedPath, ScopedOpenError>] = [:]
  ) -> CommandReads {
    CommandReads(
      opened: opened,
      access: { [weak attachment] in attachment?.readAccess ?? .none },
      grant: { [weak attachment] in attachment?.readGrantToken })
  }

  // MARK: The badge

  /// What the badge says of a driver that holds a read grant in the pane: the driver, and the
  /// directories it may have read, bounded with a count of the rest. Nil while no grant stands.
  func readTaking(for pane: NodeID) -> PaneControlMark.ReadTaking? {
    guard let attachment = execAttachments[pane], attachment.owner != nil, !attachment.revoked,
      let grant = attachment.readGrant
    else { return nil }

    let directories = grant.scope.directories
    let shown = directories.prefix(PaneControlMark.ReadTaking.maximumDirectories)

    return PaneControlMark.ReadTaking(
      controller: Self.driverName(of: attachment),
      directories: shown.map { LaunchApprovalText.escaped($0) },
      more: directories.count - shown.count)
  }
}
