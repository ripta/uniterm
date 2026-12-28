import ControllerPackage
import ControllerTrust
import FileRouting
import Foundation
import ProcessInspection
import ScriptWire
import StatusKit

/// A run's verified artifact and what its review showed, kept while the run lives so a run that
/// loses its link to its tab can ask again from them.
struct KeptRun {
  let artifact: RunArtifact
  let claim: ReviewClaim?
}

/// What the kernel says about a program that talks to the socket directly, read off the main
/// actor.
struct DirectFacts: Sendable {
  let path: String?
  let code: String
  let arguments: [String]?
}

extension ScriptHost {
  /// The most arguments a sheet shows, and the longest of each, in UTF-8 bytes.
  nonisolated static let maxClaimedArguments = 16
  nonisolated static let maxClaimedArgumentBytes = 120

  /// What strict mode tells a program that runs in no uniterm tab and declares nothing. It names
  /// the declaration message, since the program may have meant to run undeclared.
  static func strictProgramText(for name: String, lostLink: Bool = false) -> String {
    let lead =
      lostLink
      ? "\(name) lost its link to the uniterm tab it started in, which ended what you approved for "
        + "it. It now runs in no uniterm tab and declares nothing, and uniterm is in strict mode, "
        + "so it will not answer it."
      : "uniterm is in strict mode, so it will not answer \(name), which runs in no uniterm tab "
        + "and declares nothing."

    return lead
      + " A program that talks to the socket directly declares its name and permissions with the "
      + "declaration message before its first call. A script can run with uniterm run. To allow "
      + "programs that declare nothing, choose Unsafe for \"Scripts and programs\" in Settings."
  }

  /// Why a call from an unbound connection that no one approved is refused.
  func unapprovedText(for connection: ScriptConnection) -> String {
    let id = connection.id
    let name = Self.label(for: sessions[id]?.name ?? "this program")
    let lostLink = origins[id]?.attachment == .detached

    if waitingAdmissions[id] != nil || controllerAdmissions.contains(id)
      || waitingUndeclared[id] != nil
    {
      return "\(name) waits for your approval. Choose Window > Pending Requests in uniterm to "
        + "answer it, then call again."
    }

    if sessions[id]?.kind == .questionOnly {
      return lostLink
        ? "This uniterm ask lost its link to the uniterm tab it started in, which ended what you "
          + "approved for it. Run it again."
        : "uniterm has not approved this uniterm ask. Run it again."
    }

    if sessions[id]?.kind == .genericPeer {
      if scriptFileMode == .strict { return Self.strictProgramText(for: name, lostLink: lostLink) }

      return "uniterm has not approved \(name) to act as an external program."
    }

    if lostLink {
      return "This program lost its link to the uniterm tab it started in, which ended what you "
        + "approved for it. Run it again."
    }

    return "This program is not running in a uniterm tab, and uniterm has not approved it. Run it "
      + "again."
  }

  // MARK: Beginning

  /// Reads a declaration message, and starts the review of its program.
  func directDeclared(_ connection: ScriptConnection, json: String) {
    let declaration: FileDeclaration

    do {
      declaration = try FileDeclaration.parse(json)
    } catch {
      return refuseController(connection, "uniterm refused the declaration: \(error)")
    }

    guard !declaration.takesInputFile else {
      return refuseController(
        connection,
        "uniterm refused the declaration: a program that talks to the socket directly cannot take "
          + "an input file. Only a script file run with uniterm run can.")
    }

    guard !declaration.permissions.contains(where: \.isMenuBar) else {
      return refuseController(
        connection,
        "uniterm refused the declaration: a program that talks to the socket directly cannot use "
          + "the menu bar yet. Only a script file run with uniterm run can.")
    }

    guard !declaration.declaresCommands else {
      return refuseController(
        connection,
        "uniterm refused the declaration: a program that talks to the socket directly cannot "
          + "declare commands. Only a script file run with uniterm run can.")
    }

    guard declaration.capabilities.isEmpty else {
      return refuseController(
        connection,
        "uniterm refused the declaration: a program that talks to the socket directly has no Janet "
          + "capabilities to declare.")
    }

    begin(connection, .declared(declaration))
  }

  func declaredBegun(
    _ connection: ScriptConnection, _ declaration: FileDeclaration, as kind: SessionKind
  ) {
    if kind == .bundledRun {
      connection.close()
      onRefusal(.declarationFromCommand)

      return
    }

    let name = Self.label(for: declaration.name ?? "program")

    sessions[connection.id, default: Session()].name = name
    sessions[connection.id, default: Session()].kind = .genericPeer
    watchPeer(of: connection)
    bindConnection(connection)
    startDirectReview(connection, name: name, declaration: declaration, holding: true)
  }

  /// A plain begin from a program that runs in no uniterm tab. In strict mode its calls are
  /// refused by name. In unsafe mode they wait for the undeclared review, and the answer runs or
  /// refuses every one.
  func gateUndeclaredProgram(_ connection: ScriptConnection) {
    guard !connection.isBound, controllerRuns[connection.id] == nil, scriptFileMode == .unsafe
    else { return }

    startDirectReview(
      connection, name: sessions[connection.id]?.name ?? "program", declaration: nil,
      holding: true)
  }

  /// Reads what the kernel says about the program, then puts it before the user. With `holding`,
  /// the connection's calls wait for the answer, so none is refused for being early.
  func startDirectReview(
    _ connection: ScriptConnection, name: String, declaration: FileDeclaration?, holding: Bool
  ) {
    guard let token = connection.peer.token else {
      return refuseController(connection, "uniterm cannot tell which program asked.")
    }

    let id = connection.id

    directClients[id] = DirectClient(name: name, path: nil, code: "unknown", arguments: nil)

    if holding { heldRequests[id] = heldRequests[id] ?? [] }

    let pid = connection.peer.pid

    Task { @MainActor [weak self] in
      let facts = await Task.detached { Self.readDirect(token: token, pid: pid) }.value

      self?.directRead(connection, name: name, declaration: declaration, facts: facts)
    }
  }

  nonisolated static func readDirect(token: AuditToken, pid: pid_t) -> DirectFacts {
    let path = ProcessInspection.executablePath(of: pid)
    let hash = CodeIdentity.ofProcess(token: token, dynamicOnly: true)?.codeDirectoryHash

    let code =
      hash.map { $0.map { String(format: "%02x", $0) }.joined() }
      ?? path.map { "path:\($0)" } ?? "unknown"

    let arguments = ProcessInspection.arguments(of: pid).map { arguments in
      arguments.prefix(maxClaimedArguments).map {
        StatusText.bounded($0, maximumBytes: maxClaimedArgumentBytes)
      }
    }

    return DirectFacts(path: path, code: code, arguments: arguments)
  }

  private func directRead(
    _ connection: ScriptConnection, name: String, declaration: FileDeclaration?,
    facts: DirectFacts
  ) {
    // An exec since the read makes the arguments and the hash another program's.
    guard admissionStillWanted(connection) else {
      return refuseController(connection, "The program that asked is gone.")
    }

    let client = DirectClient(
      name: name, path: facts.path, code: facts.code, arguments: facts.arguments)

    directClients[connection.id] = client

    let claim = ReviewClaim(path: client.path, arguments: client.arguments, origin: "")

    guard let declaration else {
      return undeclaredProgramRead(connection, client: client, claim: claim)
    }

    proceed(
      WaitingAdmission(
        connection: connection, artifact: .direct(client), entryHash: nil, entryPath: nil,
        requested: declaration.permissions, claim: claim),
      trust: .none, trustRevision: trustRemovals)
  }

  private func undeclaredProgramRead(
    _ connection: ScriptConnection, client: DirectClient, claim: ReviewClaim
  ) {
    guard scriptFileMode == .unsafe else {
      return refuseController(connection, Self.strictProgramText(for: client.name))
    }

    if permissionRequests.isDenied(client.key) {
      return refuseController(
        connection,
        "You denied this program. To be asked again, choose Ask Again in Window > Pending "
          + "Requests, then run it again.")
    }

    lastReviewID += 1

    let review = UndeclaredReview(
      id: lastReviewID, name: client.name, capabilities: [], connection: connection.id,
      pid: connection.peer.pid,
      program: ReviewClaim(
        path: claim.path, arguments: claim.arguments, origin: programOrigin(of: connection.id).line)
    )

    undeclaredReviews.append(review)
    waitingUndeclared[connection.id] = WaitingUndeclared(
      connection: connection, request: UndeclaredBegin(name: client.name), reviewID: review.id,
      holdsCalls: heldRequests[connection.id] != nil)
    pendingChanged()
  }

  // MARK: Question sessions

  /// Puts the question-only session of a command that runs in no uniterm tab before the user, as an
  /// external program that asks for the one power of asking questions. The command is verified, but
  /// it runs no code of its own to trust, so only Allow Once and Allow for This Run are offered.
  /// Either lets its questions through. The command waits for its admission message.
  func askAboutQuestionSession(_ connection: ScriptConnection) {
    guard let token = connection.peer.token else {
      return refuseController(connection, "uniterm cannot tell which program asked.")
    }

    let pid = connection.peer.pid

    controllerAdmissions.insert(connection.id)

    Task { @MainActor [weak self] in
      let facts = await Task.detached { Self.readDirect(token: token, pid: pid) }.value

      self?.questionSessionRead(connection, facts: facts)
    }
  }

  private func questionSessionRead(_ connection: ScriptConnection, facts: DirectFacts) {
    controllerAdmissions.remove(connection.id)

    guard admissionStillWanted(connection) else {
      return refuseController(connection, "The program that asked is gone.")
    }

    let client = DirectClient(
      name: "uniterm ask", path: facts.path, code: facts.code, arguments: facts.arguments)

    proceed(
      WaitingAdmission(
        connection: connection, artifact: .direct(client), entryHash: nil, entryPath: nil,
        requested: [.askUser],
        claim: ReviewClaim(path: client.path, arguments: client.arguments, origin: "")),
      trust: .none, trustRevision: trustRemovals)
  }

  // MARK: Held calls

  /// Runs the calls that waited for the user's answer, in the order they came.
  func releaseHeldCalls(of connection: ScriptConnection) {
    guard let held = heldRequests.removeValue(forKey: connection.id) else { return }

    for event in held { handle(event) }
  }

  /// What a call that waited is told when its program's request ended with no answer to give.
  static let heldCallsEndedText =
    "uniterm ended the request for this program before it was answered. Call again."

  /// Answers each call that waited with the refusal, so none keeps one of the connection's slots.
  func refuseHeldCalls(of connection: ScriptConnection, _ text: String) {
    guard !connection.isClosed else {
      heldRequests[connection.id] = nil

      return
    }

    let held = heldRequests.removeValue(forKey: connection.id) ?? []

    for case .request(_, let id, _) in held {
      connection.reply(id: id, result: .failure(.refused, text))
    }
  }

  /// Refuses a program that talks to the socket directly. It reads replies, so each call it made
  /// is answered with the reason, and then the connection ends.
  func refuseDirect(_ connection: ScriptConnection, _ text: String) {
    if !connection.isClosed { sessions[connection.id, default: Session()].refused = true }

    refuseHeldCalls(of: connection, text)
    connection.closeAfterSending()
  }

  // MARK: Asking again

  /// A run's link to its tab broke, so it is an external program that must be approved again. A run
  /// the host kept the verified artifact of asks through the same review. A plain direct client
  /// that declared nothing asks through the undeclared review in unsafe mode, and is refused by
  /// name in strict mode.
  func askAgainAsExternal(
    _ connection: ScriptConnection, kept: KeptRun?, scopes: Set<ControllerPermission>?
  ) {
    guard !connection.isClosed else { return }

    let id = connection.id

    if let kept, let scopes {
      @Sendable func waiting(_ requested: Set<ControllerPermission>) -> WaitingAdmission {
        WaitingAdmission(
          connection: connection, artifact: kept.artifact, entryHash: nil, entryPath: nil,
          requested: requested, claim: kept.claim, reasked: true)
      }

      if kept.artifact.isDirect {
        return proceed(waiting(scopes), trust: .none, trustRevision: trustRemovals)
      }

      let identity = kept.artifact.identity
      let versionOf = kept.artifact.versionOf
      let store = controllerSettings?.trust
      let revision = trustRemovals
      let folder = Self.inputFolderScope(in: scopes)
      let resolve = folderResolver
      let trace = linkResolver

      controllerAdmissions.insert(id)

      // The home folder and the input folder are looked up again, since the answers the run was
      // admitted with may not hold now.
      Task { @MainActor [weak self] in
        var look = InputFolderLook(home: nil)

        if let self, admissionStillWanted(connection) {
          look = await looked(for: .connection(id)) {
            await InputFolderLook.of(
              written: folder?.folder, claimed: folder?.canonical, using: resolve, trace: trace)
          }
        }

        if let self, look.changed, admissionStillWanted(connection) {
          controllerAdmissions.remove(id)

          return refuseController(connection, Self.inputFolderChanged)
        }

        let protected = look.protected
        let comparison = look.comparison
        let judged = look.judged
        let known = look.found
        let canonical = look.canonical
        let requested = Set(
          scopes.map { permission -> ControllerPermission in
            // What the run followed is judged again, so none of it is carried over.
            guard case .inputFolder(let scope) = permission.kind else {
              return permission.following([:])
            }

            return ControllerPermission(
              .inputFolder(
                InputFolderScope(
                  folder: scope.folder, protected: protected, comparison: comparison,
                  canonical: canonical)),
              edition: permission.edition)
          })
        var trust = await Task.detached {
          await Self.lookUp(
            requested, for: identity, versionOf: versionOf, external: true, in: store,
            protected: judged, known: known, resolve: resolve, trace: trace)
        }.value

        trust.folderUnchecked = look.unchecked

        self?.controllerAdmissions.remove(id)
        self?.proceed(waiting(requested), trust: trust, trustRevision: revision)
      }

      return
    }

    guard sessions[id]?.kind == .genericPeer, scriptFileMode == .unsafe,
      waitingUndeclared[id] == nil
    else { return }

    startDirectReview(
      connection, name: sessions[id]?.name ?? "program", declaration: nil, holding: false)
  }
}
