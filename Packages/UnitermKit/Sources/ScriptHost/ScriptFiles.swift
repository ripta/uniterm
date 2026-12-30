import ControllerPackage
import ControllerTrust
import Darwin
import FileRouting
import Foundation
import PathNames
import ProcessInspection
import ScriptWire
import SourceAccess

/// A command process, told apart from another that reused its ID. The process ID version changes
/// when a process starts another executable, so the entry a command execs is a new key.
struct ProcessSessionKey: Hashable, Sendable {
  let pid: pid_t
  let started: Int
  let version: Int32
}

/// What a script file's bytes and a declaration make together: the thing the user reviews and the
/// run is bound to. The app holds no copy of the file. The command runs the bytes it sent.
struct FileRunArtifact: Sendable {
  /// The SHA-256 of the bytes the app received.
  let version: Data

  /// The file's name from its begin, for a title when the declaration names none.
  let sourceName: String

  /// The signature that verified over the received bytes, when the file came with one.
  let signature: ControllerSignature?

  let declaration: FileDeclaration
  let identity: ControllerIdentity

  /// The name the review shows: the declared name, else the file's name.
  let name: String

  /// What the file is a version of: its declared ID, or else the path the command claimed. A
  /// version approval stores it to find the file's older versions. It decides no coverage.
  let versionOf: String
}

/// A program that talks to the socket directly, as far as uniterm can tell what it is. Nothing here
/// verifies the code it runs: the code hash is the executable's, and an interpreter's script is
/// only named in the arguments the process was started with. So a direct client is never trusted
/// per version, and its approval is never remembered.
struct DirectClient: Sendable, Equatable {
  /// The name the program declared. It proves nothing.
  let name: String

  /// The executable the kernel says the process runs.
  let path: String?

  /// The executable's code directory hash as hex, or the path when it has no readable signature,
  /// or "unknown". It keys the program's Deny and its reviews together with its name.
  let code: String

  /// What the process was started with, bounded, as a claim. Nil when the system gave none.
  let arguments: [String]?

  /// The program's Deny and review key, paired with its name so two clients of one interpreter
  /// stay apart.
  var key: PermissionRequests.Key {
    PermissionRequests.Key(
      requester: .directClient(code: code, name: name), power: "startup")
  }

  /// The identity a review and a run carry. It is never looked up in the policy file.
  var identity: ControllerIdentity {
    ControllerIdentity(controllerID: name, version: code, keyFingerprint: nil, artifact: .file)
  }
}

/// A controller package that was received and verified. A native entry has a snapshot the app
/// wrote from the bytes it received, since it must run from disk. A Janet entry has none: the
/// command runs the bytes it sent, and the app wrote nothing for it.
struct PackageArtifact: Sendable {
  let controller: VerifiedController
  let snapshot: ControllerSnapshot?
}

/// What an admitted run was verified from. A package is the descriptor and its files. A script
/// file is the bytes the app received and the declaration the command read from them. A direct
/// client is only what the kernel says about its process.
enum RunArtifact: Sendable {
  case package(PackageArtifact)
  case file(FileRunArtifact)
  case direct(DirectClient)

  var identity: ControllerIdentity {
    switch self {
    case .package(let package): return package.controller.identity
    case .file(let file): return file.identity
    case .direct(let client): return client.identity
    }
  }

  var name: String {
    switch self {
    case .package(let package): return package.controller.descriptor.name
    case .file(let file): return file.name
    case .direct(let client): return client.name
    }
  }

  var isDirect: Bool {
    if case .direct = self { return true }

    return false
  }

  /// What the artifact is a version of: a package's ID, or a file's declared ID or path.
  var versionOf: String {
    switch self {
    case .package(let package): return package.controller.identity.controllerID
    case .file(let file): return file.versionOf
    case .direct(let client): return client.name
    }
  }

  /// The run's private folder. A Janet package, a script file, and a direct client have none,
  /// since the app wrote nothing for them.
  var directory: URL? {
    switch self {
    case .package(let package): return package.snapshot?.directory
    case .file, .direct: return nil
    }
  }

  /// Removes what the app made for the run. A Janet package, a script file, and a direct client
  /// have nothing of the app's, so a direct client's executable is never touched.
  func remove() {
    switch self {
    case .package(let package): package.snapshot?.remove()
    case .file, .direct: break
    }
  }
}

/// A declared file whose begin the app took and whose declaration has not come. The one deadline
/// runs from the begin to the declaration, and refuses a command that stalls anywhere between.
struct PendingDeclaration {
  let request: FileBegin
  let deadline: Task<Void, Never>
}

/// A controller package whose begin the app took and whose files have not all verified. The one
/// deadline runs from the begin until the last listed file verifies, and refuses a command that
/// stalls anywhere between. It never covers the user's review.
struct PendingPackage {
  let request: ControllerBegin
  let deadline: Task<Void, Never>
}

extension ScriptHost {
  static let secondSessionText =
    "This program already has a script or a REPL connected to uniterm, so it cannot begin "
    + "another."

  /// Records the process behind a connection as having begun a session. Returns false when it
  /// already has, or when the table is full of processes that still run.
  func claimProcessSession(_ connection: ScriptConnection) -> Bool {
    guard let token = connection.peer.token else { return false }

    let key = ProcessSessionKey(
      pid: connection.peer.pid, started: connection.peerStartTime, version: token.pidVersion)

    guard processSessions[key] == nil else { return false }

    if processSessions.count >= Self.maxProcessSessions {
      processSessions = processSessions.filter { processIsLive($0.key.pid, $0.key.started) }

      guard processSessions.count < Self.maxProcessSessions else { return false }
    }

    processSessions[key] = connection.id

    return true
  }

  /// Claims the process's place when it is the bundled command, and does nothing for any other
  /// program. The check is the cheap one the host runs on the main actor for a plain begin, and
  /// it runs before the admission starts, so a second begin from the command is refused even while
  /// the first still authenticates. A program that is not the command takes no place, so it cannot
  /// fill the table. The admission refuses it with the full check.
  ///
  /// The cheap check can fail for the command itself, when the command was replaced on disk under a
  /// running app. A peer it does not take for the command is marked, and claims its place once the
  /// admission's full check passes. The full check is what refuses a program that is not the
  /// command.
  func claimIfBundledCommand(_ connection: ScriptConnection) -> Bool {
    guard let settings = controllerSettings, let token = connection.peer.token else { return true }

    guard settings.helper.isRunningCommand(token) else {
      lateClaims.insert(connection.id)

      return true
    }

    return claimProcessSession(connection)
  }

  /// Claims the place of a begin that the cheap check did not take for the command, now that the
  /// full check has. Returns false when the process already has a session.
  func claimAfterFullCheck(_ connection: ScriptConnection) -> Bool {
    guard lateClaims.remove(connection.id) != nil else { return true }

    return claimProcessSession(connection)
  }

  func refuseSecondAttach(_ connection: ScriptConnection) {
    sessions[connection.id, default: Session()].refused = true

    connection.send(.attachRefused(Self.secondSessionText))
    connection.closeAfterSending()

    onRefusal(.secondSession)
  }

  // MARK: Admission

  /// Starts the admission of a declared file. The app authenticates the command first. The reader
  /// takes no chunk until `allowChunks`, so a peer that is not the command is refused with its
  /// bytes unread. Nothing the connection sends is answered until the run is admitted.
  ///
  /// The deadline starts here, so it covers the authentication, the stream, and the declaration.
  func beginFile(_ connection: ScriptConnection, _ request: FileBegin) {
    guard let settings = controllerSettings else {
      return refuseController(connection, "This uniterm does not run declared script files.")
    }

    guard let token = connection.peer.token else {
      return refuseController(connection, "uniterm cannot tell which program asked.")
    }

    guard PathNames.isAbsolute(request.path) else {
      return refuseController(connection, "The script file must be named by an absolute path.")
    }

    guard request.byteCount > 0 else {
      return refuseController(connection, "uniterm refused the script file: it holds no bytes.")
    }

    guard request.byteCount <= DeclaredFileBytes.maxBytes else {
      return refuseController(
        connection,
        "uniterm refused the script file: it is \(request.byteCount) bytes, over the "
          + "\(DeclaredFileBytes.maxBytes) a declared file may hold.")
    }

    controllerAdmissions.insert(connection.id)

    let wait =
      transferDeadline ?? ScriptListener.declarationTimeout(forBytes: request.byteCount)
    let deadline = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(wait))

      guard !Task.isCancelled else { return }

      self?.declarationTimedOut(connection.id)
    }

    pendingDeclarations[connection.id] = PendingDeclaration(request: request, deadline: deadline)

    Task { @MainActor [weak self] in
      let refusal = await Task.detached { settings.helper.refusal(forPeer: token) }.value

      self?.fileAuthenticated(connection, refusal: refusal)
    }
  }

  private func fileAuthenticated(_ connection: ScriptConnection, refusal: String?) {
    guard pendingDeclarations[connection.id] != nil else { return }

    if let refusal {
      dropPendingDeclaration(connection.id)

      return refuseController(connection, refusal)
    }

    guard admissionStillWanted(connection) else {
      dropPendingDeclaration(connection.id)

      return refuseController(connection, "The program that asked for the run is gone.")
    }

    guard claimAfterFullCheck(connection) else {
      dropPendingDeclaration(connection.id)
      onRefusal(.secondSession)

      return refuseController(connection, Self.secondSessionText)
    }

    connection.allowChunks()
  }

  private func declarationTimedOut(_ id: UInt64) {
    guard let connection = listener.findConnection(id), !connection.isClosed else {
      return dropPendingDeclaration(id)
    }

    dropPendingDeclaration(
      id,
      refusal:
        "The uniterm command did not send the script file and report what it declares in time.")
  }

  /// Ends a file that waits for its bytes or its declaration. Whatever was received goes with it.
  func dropPendingDeclaration(_ id: UInt64, refusal: String? = nil) {
    guard let pending = pendingDeclarations.removeValue(forKey: id) else { return }

    pending.deadline.cancel()
    controllerAdmissions.remove(id)

    if let refusal, let connection = listener.findConnection(id), !connection.isClosed {
      refuseController(connection, refusal)
    }
  }

  /// Reads the declaration the command reported, with the strict reader, and goes on to trust and
  /// review. The command's claim is believed no further than that reading. The version is the
  /// SHA-256 the reader took over the bytes it received, and a signature is verified over those
  /// bytes.
  func receiveDeclaration(
    _ connection: ScriptConnection, json: String, inputFolder: SentInputFolder?,
    file: ReceivedFile
  ) {
    guard let settings = controllerSettings,
      let pending = pendingDeclarations.removeValue(forKey: connection.id)
    else { return connection.close() }

    pending.deadline.cancel()

    let declaration: FileDeclaration

    do {
      declaration = try FileDeclaration.parse(json)
    } catch {
      controllerAdmissions.remove(connection.id)

      return refuseController(connection, "uniterm refused the script file: \(error)")
    }

    let permissions: Set<ControllerPermission>

    do {
      // Where the command says the folder leads is checked for its shape alone. It is taken for
      // nothing until uniterm has looked.
      if let canonical = inputFolder?.canonical { try InputFolder.validate(canonical) }

      permissions = try declaration.requested(inputFolder: inputFolder?.written)
    } catch {
      controllerAdmissions.remove(connection.id)

      return refuseController(connection, "uniterm refused the script file: \(error)")
    }

    if let undeclared = pending.request.capabilities.first(where: {
      !declaration.capabilities.contains($0)
    }) {
      controllerAdmissions.remove(connection.id)

      return refuseController(
        connection,
        "--allow \(undeclared) is not a capability the file declares, so it cannot be granted.")
    }

    let arrived = ArrivedFile(
      request: pending.request, declaration: declaration, permissions: permissions,
      inputFolder: inputFolder, version: file.version)

    guard let signature = pending.request.signature else {
      return finishDeclaration(connection, arrived, signature: nil, settings: settings)
    }

    guard let bytes = file.bytes else {
      controllerAdmissions.remove(connection.id)

      return refuseController(
        connection, "uniterm refused the script file: its signature has no bytes to cover.")
    }

    Task { @MainActor [weak self] in
      let outcome = await Task.detached {
        Result { try DeclaredFileBytes.verify(signature: signature, over: bytes) }
      }.value

      switch outcome {
      case .success(let verified):
        self?.finishDeclaration(connection, arrived, signature: verified, settings: settings)

      case .failure(let error):
        self?.controllerAdmissions.remove(connection.id)
        self?.refuseController(connection, "uniterm refused the script file: \(error)")
      }
    }
  }

  /// What a declaration came with once the app had read it, before the signature's check.
  private struct ArrivedFile: Sendable {
    let request: FileBegin
    let declaration: FileDeclaration
    let permissions: Set<ControllerPermission>
    let inputFolder: SentInputFolder?
    let version: Data
  }

  private func finishDeclaration(
    _ connection: ScriptConnection, _ arrived: ArrivedFile, signature: ControllerSignature?,
    settings: ControllerSettings
  ) {
    let declaration = arrived.declaration
    let inputFolder = arrived.inputFolder
    let permissions = arrived.permissions

    if signature != nil, declaration.id == nil {
      controllerAdmissions.remove(connection.id)

      return refuseController(
        connection,
        "uniterm refused the script file: it has a .sig beside it, so its (declare-permissions ...) "
          + "form must name an :id. A signature with no ID would match nothing it could be trusted "
          + "by.")
    }

    // A file name can hold any character, and the review prints the ID as it prints a validated
    // one, so the name is cleaned before it stands in for an ID.
    let title = Self.fileTitle(arrived.request.name)
    let identity = ControllerIdentity(
      controllerID: declaration.id ?? title, version: arrived.version.hex,
      keyFingerprint: signature?.keyFingerprint, artifact: .file)
    let artifact = FileRunArtifact(
      version: arrived.version, sourceName: arrived.request.name, signature: signature,
      declaration: declaration, identity: identity, name: declaration.name ?? title,
      versionOf: declaration.id ?? arrived.request.path)
    let capabilities = arrived.request.capabilities
    let revision = trustRemovals
    let store = settings.trust
    let versionOf = artifact.versionOf
    let external = !connection.isBound
    let path = arrived.request.path

    let resolve = folderResolver
    let trace = linkResolver

    Task { @MainActor [weak self] in
      // The home folder and the folder's volume are looked up, so the protected places a folder
      // records are the ones its coverage is later judged against. The mark and the folder were
      // checked above.
      var look = InputFolderLook(home: nil)

      if let self, admissionStillWanted(connection) {
        look = await looked(for: .connection(connection.id)) {
          await InputFolderLook.of(
            written: inputFolder?.written, claimed: inputFolder?.canonical, using: resolve,
            trace: trace)
        }
      }

      if let self, look.changed, admissionStillWanted(connection) {
        controllerAdmissions.remove(connection.id)

        return refuseController(connection, ScriptHost.inputFolderChanged)
      }

      let protected = look.protected
      let judged = look.judged
      let rule = look.comparison
      let known = look.found
      let canonical = look.canonical

      var (requested, trust) = await Task.detached {
        () async -> (Set<ControllerPermission>, TrustLookup) in
        let resolved =
          (try? declaration.requested(
            inputFolder: inputFolder?.written, canonical: canonical, protected: protected,
            comparison: rule))
          ?? permissions
        let requested = Self.requested(resolved, capabilities: capabilities)

        return (
          requested,
          await Self.lookUp(
            requested, for: identity, versionOf: versionOf, external: external, in: store,
            protected: judged, known: known, resolve: resolve, trace: trace)
        )
      }.value

      trust.folderUnchecked = look.unchecked

      self?.fileDeclared(
        connection, artifact: artifact, requested: requested, trust: trust,
        trustRevision: revision, path: path)
    }
  }

  private func fileDeclared(
    _ connection: ScriptConnection, artifact: FileRunArtifact, requested: Set<ControllerPermission>,
    trust: TrustLookup, trustRevision: UInt64, path: String
  ) {
    controllerAdmissions.remove(connection.id)

    proceed(
      WaitingAdmission(
        connection: connection, artifact: .file(artifact), entryHash: nil, entryPath: nil,
        requested: requested, claim: ReviewClaim(path: path, arguments: nil, origin: "")),
      trust: trust, trustRevision: trustRevision)
  }

  static let inputFolderChanged =
    "uniterm refused the script file: the folder of its input file changed while uniterm read it. "
    + "Run the script again."

  /// The longest cleaned file name, in bytes. It is a descriptor name's limit.
  static let maxTitleBytes = ControllerDescriptor.maxNameBytes

  /// A file's name as a review title: bounded like a descriptor name, since a file name can hold
  /// anything. A name that is too long keeps its start and its end, which holds the extension, and
  /// shows an ellipsis between, so a cut name reads as cut. A name that cannot pass the descriptor
  /// name rules is shown as "script file".
  static func fileTitle(_ fileName: String) -> String {
    var title = fileName.trimmingCharacters(in: .whitespaces)

    if title.utf8.count > maxTitleBytes {
      let ellipsis = "\u{2026}"
      let tailBytes = 24
      let scalars = Array(title.unicodeScalars)
      var tail = ""
      var head = ""

      for scalar in scalars.reversed() {
        let next = String(scalar) + tail

        guard next.utf8.count <= tailBytes else { break }

        tail = next
      }

      for scalar in scalars {
        let next = head + String(scalar)

        guard next.utf8.count + ellipsis.utf8.count + tail.utf8.count <= maxTitleBytes else {
          break
        }

        head = next
      }

      title = head + ellipsis + tail
    }

    return ControllerDescriptor.isValidName(title) ? title : "script file"
  }
}
