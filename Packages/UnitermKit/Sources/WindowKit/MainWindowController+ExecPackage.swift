import AppKit
import AppletKit
import ControllerPackage
import ControllerTrust
import ExecDriver
import Foundation
import PaneModel
import ScriptHost
import SourceAccess

/// Who a verified driver is, from its package. The name is the author's own and proves nothing, so
/// the ID and the key come with it.
struct DriverIdentity: Equatable, Sendable {
  let id: String
  let name: String

  /// The descriptor's version digest, as lowercase hex.
  let version: String

  /// The signing key's fingerprint, or nil for an unsigned package.
  let keyFingerprint: String?
}

/// The verified copy of a driver package, and the binding of one run to it. The copy's folder lasts
/// until the run's transport ends, and not only until the process exits, so a child that still
/// holds the driver's pipes keeps the files it loads from.
///
/// The run folder is removed when `release` is called, or when the last reference goes. The channel
/// keeps its reference for as long as it lives, and `release` is safe to call more than once. The
/// transport's end calls it, so a copy goes when the output ends and not when the process exits.
final class ExecPackageRun: @unchecked Sendable {
  let package: VerifiedDriverPackage

  /// The folder the driver starts in, resolved once, when the package declares it as its read
  /// scope. The driver's working directory is the same path.
  let startFolder: String?

  private let lock = NSLock()
  private var released = false

  /// Where each folder the package lists leads, once resolved off the main thread. A remembered
  /// approval names these real places, since a request is compared by where its folders lead.
  private(set) var resolvedFolders: [String: String] = [:]

  init(package: VerifiedDriverPackage, startFolder: String?) {
    self.package = package
    self.startFolder = startFolder
  }

  deinit {
    release()
  }

  var isReleased: Bool {
    lock.lock()
    defer { lock.unlock() }

    return released
  }

  /// Removes the copy. Safe to call twice.
  func release() {
    lock.lock()

    let already = released

    released = true
    lock.unlock()

    if !already { package.snapshot.remove() }
  }

  /// Resolves the listed folders' links off the main thread. Call it before the powers are shown
  /// or saved.
  @MainActor
  func resolveFolders() async {
    let listed = package.descriptor.permissions.flatMap { permission -> [String] in
      if case .pathRead(let scope) = permission.kind { return scope.directories }

      return []
    }

    guard !listed.isEmpty, let scope = try? ReadScope(approved: listed) else { return }

    resolvedFolders = await Task.detached { scope.resolvedDirectories() }.value
  }

  var identity: DriverIdentity {
    let descriptor = package.descriptor

    return DriverIdentity(
      id: descriptor.id, name: descriptor.name, version: descriptor.versionHex,
      keyFingerprint: package.controller.signature?.keyFingerprint)
  }

  /// Who the trust store knows this package as.
  var trustIdentity: ControllerIdentity {
    DriverTrust.identity(
      id: package.descriptor.id, version: package.descriptor.versionHex,
      keyFingerprint: package.controller.signature?.keyFingerprint)
  }

  /// Every power the package declares, as a run asks for it. The read scope holds the folders the
  /// package lists and the folder it starts in, so a remembered approval names the concrete folder.
  var declaredPowers: Set<ControllerPermission> {
    var powers = Set(
      package.descriptor.permissions.filter {
        if case .pathRead = $0.kind { return false }

        return true
      })

    if let scope = declaredReadScope { powers.insert(.pathRead(scope)) }

    return powers
  }

  /// The read scope the package declares, as absolute folders: the directories it lists and the
  /// folder it starts in. Nil when it declares neither.
  var declaredReadScope: ReadScope? {
    var directories: [String] = []

    for permission in package.descriptor.permissions {
      if case .pathRead(let scope) = permission.kind {
        directories += scope.directories.map { resolvedFolders[$0] ?? $0 }
      }
    }

    if let startFolder { directories.append(startFolder) }

    return try? ReadScope(approved: Array(Set(directories)))
  }
}

extension ExecAttachment {
  /// The identity of the package the current launch or run was made from, or nil for a driver that
  /// names a bare executable.
  var verifiedIdentity: DriverIdentity? {
    (pendingPackage ?? packageRun)?.identity
  }

  /// Releases a verified copy that no run took, when a launch ends before it starts.
  func discardPendingPackage() {
    pendingPackage?.release()
    pendingPackage = nil
  }

  /// The reply to a request for a power the run's package did not declare, or nil when the power
  /// is declared or the driver has no package. A verified driver is never asked about a power it
  /// did not declare, whoever it is and however it is trusted.
  func undeclaredRefusal(of power: ControllerPermission) -> AppletCommandError? {
    guard let run = packageRun else { return nil }

    guard
      !run.package.descriptor.permissions.contains(where: { $0.kindName == power.kindName })
    else { return nil }

    return AppletCommandError(
      .refused,
      "The package \(run.package.descriptor.id) did not declare \(power.displayText.lowercased()), "
        + "so this driver may not ask for it. The package's author must declare it.")
  }

  /// What decides whether a verified driver may ask to read a set of directories. It is made on
  /// the main actor and used off it, since the check resolves links on disk. A driver with no
  /// package has none.
  func readGate() -> DriverReadGate? {
    guard let run = packageRun else { return nil }

    return DriverReadGate(id: run.package.descriptor.id, declared: run.declaredReadScope)
  }
}

/// A verified driver's declared read scope. A request is compared with it by the directories' real
/// paths, so a link inside the declared folder that leads out of it, and a folder named through
/// `/var` and through `/private/var`, are judged by where they lead.
struct DriverReadGate: Sendable {
  let id: String
  let declared: ReadScope?

  /// The refusal for a request outside what the package declared, or nil. This reads the disk, so
  /// it is not for the main thread.
  func refusal(of scope: ReadScope) -> AppletCommandError? {
    guard let declared else {
      return AppletCommandError(
        .refused,
        "The package \(id) did not declare a read scope, so this driver may not ask to read paths.")
    }

    guard
      let wanted = Self.resolved(scope), let allowed = Self.resolved(declared),
      wanted.isCovered(by: allowed)
    else {
      return AppletCommandError(
        .refused,
        "The package \(id) did not declare these directories, so this driver may not ask to read "
          + "them.")
    }

    return nil
  }

  private static func resolved(_ scope: ReadScope) -> ReadScope? {
    let real = scope.resolvedDirectories()

    return try? ReadScope(approved: scope.directories.map { real[$0] ?? $0 })
  }
}

extension MainWindowController {
  /// The launch the user is asked about. A package that declares its start folder as its read
  /// scope starts in the folder it resolved once, so the driver's working directory, the folder
  /// the review shows, and the scope are the same path.
  func makeLaunch(of attachment: ExecAttachment) throws -> ExecLaunch {
    let home = execEnvironment?.home ?? NSHomeDirectory()
    var declaration = attachment.declaration

    if let package = declaration.package, let folder = attachment.pendingPackage?.startFolder {
      declaration = try ExecDeclaration(
        package: package, arguments: declaration.arguments, directory: folder,
        environmentKeys: declaration.environmentKeys)
    }

    return try ExecLaunch(
      declaration: declaration, environment: attachment.values, home: home)
  }

  /// Reads, copies, and verifies the declaration's package off the main thread, then goes on with
  /// the launch. Nothing runs, and nothing asks, before this ends. A package that fails any check
  /// is refused here, and the pane says where it looked. `proceed` is the caller's own Run, which
  /// continues with the verified copy in hand. Run itself is only ever started from the pane.
  func verifyDriverPackage(
    for attachment: ExecAttachment, in pane: NodeID, proceed: @escaping @MainActor () -> Void
  ) {
    guard let path = attachment.declaration.package else { return }

    guard let runsRoot = driverRunsRoot else {
      attachment.state = .ended(
        "The driver cannot run: uniterm has no private folder to keep a verified copy of the "
          + "package in.")
      refreshExecStatus(of: pane)
      return
    }

    let keys = attachment.declaration.environmentKeys
    let directory = attachment.declaration.directory ?? execEnvironment?.home ?? NSHomeDirectory()

    attachment.state = .verifying
    refreshExecStatus(of: pane)

    Task { @MainActor [weak self, weak attachment] in
      let outcome = await Task.detached {
        Self.verifyPackage(at: path, keys: keys, directory: directory, runsRoot: runsRoot)
      }.value

      guard let self, let attachment, execAttachments[pane] === attachment,
        case .verifying = attachment.state
      else {
        if case .success(let run) = outcome { run.release() }

        return
      }

      switch outcome {
      case .failure(let failure):
        attachment.state = .ended(failure.text)
        refreshExecStatus(of: pane)

      case .success(let run):
        attachment.pendingPackage = run
        attachment.state = .idle("Not running.")
        proceed()
      }
    }
  }

  /// Why a package did not become a launch. The text is for the pane.
  struct PackageFailure: Error {
    let text: String
  }

  /// The checks that read the disk. A copy made here is removed again when a later check fails.
  nonisolated static func verifyPackage(
    at path: String, keys: [String], directory: String, runsRoot: URL
  ) -> Result<ExecPackageRun, PackageFailure> {
    let verified: VerifiedDriverPackage

    do {
      verified = try DriverPackageVerifier.verify(at: path, runsRoot: runsRoot)
    } catch {
      return .failure(
        PackageFailure(
          text: "The driver's package was refused. uniterm looked at \(path). \(error)"))
    }

    let listed = Set(verified.descriptor.environmentKeys)

    if let undeclared = keys.first(where: { !listed.contains($0) }) {
      verified.snapshot.remove()

      return .failure(
        PackageFailure(
          text: "The driver's package does not list the environment key \(undeclared), so the "
            + "declaration cannot supply it. Nothing ran."))
    }

    var folder: String?

    if verified.descriptor.readsStartFolder {
      var isFolder: ObjCBool = false

      guard let resolved = HostLaunchScope.resolved(directory),
        FileManager.default.fileExists(atPath: resolved, isDirectory: &isFolder), isFolder.boolValue
      else {
        verified.snapshot.remove()

        return .failure(
          PackageFailure(
            text: "The folder \(directory) is not there, and the package reads the folder it "
              + "starts in. Nothing ran."))
      }

      folder = resolved
    }

    return .success(ExecPackageRun(package: verified, startFolder: folder))
  }

  /// Puts a verified package's launch and its declared powers before the user in one prompt. A
  /// grant never covers it, and nothing the controller that laid the pane out holds does either.
  /// The prompt offers Allow Once and Deny only.
  func askToLaunchPackage(
    _ launch: ExecLaunch, _ run: ExecPackageRun, for attachment: ExecAttachment, in pane: NodeID,
    begin: @escaping @MainActor () -> Void
  ) {
    let target = ExecLaunchAuthority.Target(window: scriptWindowID, pane: pane)
    let identity = run.identity
    let descriptor = run.package.descriptor

    attachment.state = .waitingForApproval
    refreshExecStatus(of: pane)

    Task { @MainActor [weak self, weak attachment] in
      await run.resolveFolders()

      let declared = run.declaredPowers
      let lookup =
        await self?.driverTrust?.lookUp(declared: declared, for: run.trustIdentity) ?? .none

      guard let self, let attachment, execAttachments[pane] === attachment,
        case .waitingForApproval = attachment.state, attachment.pendingPackage === run
      else {
        if let attachment, attachment.pendingPackage === run {
          attachment.discardPendingPackage()
        } else {
          run.release()
        }

        return
      }

      let review = DriverPackageReview(
        name: identity.name, id: identity.id, version: identity.version,
        keyFingerprint: identity.keyFingerprint, source: run.package.source,
        entry: descriptor.entryPath, powers: declared.sorted().map(\.displayText),
        startFolder: run.startFolder, held: lookup.held.sorted().map(\.displayText),
        offers: lookup.offers, trustNotice: lookup.notice)

      let requested = launchAuthority.request(
        launch, in: target, paneTitle: paneArea.applet(for: pane)?.title ?? "Pane",
        review: review
      ) { [weak self, weak attachment] decision in
        guard let self, let attachment, execAttachments[pane] === attachment,
          case .waitingForApproval = attachment.state
        else {
          run.release()

          if let attachment, attachment.pendingPackage === run { attachment.pendingPackage = nil }

          return
        }

        switch decision {
        case .allowOnce, .allowInPane:
          begin()

        case .trustVersion, .trustIdentity:
          remember(
            decision == .trustVersion ? .version : .identity, run: run, attachment: attachment,
            in: pane, begin: begin)

        case .deny:
          attachment.discardPendingPackage()
          attachment.state = .idle("Not allowed. Choose Run to ask again.")
          refreshExecStatus(of: pane)
        }
      }

      if requested == nil {
        attachment.discardPendingPackage()
        attachment.state = .idle(
          "Too many launches wait for approval. Answer some, then try again.")
        refreshExecStatus(of: pane)
      }
    }
  }

  /// Saves the package's declared powers, then starts the launch the user allowed. The launch
  /// itself is not remembered, so the next Run asks again. A save that fails starts nothing and
  /// says why.
  private func remember(
    _ choice: DriverTrustChoice, run: ExecPackageRun, attachment: ExecAttachment, in pane: NodeID,
    begin: @escaping @MainActor () -> Void
  ) {
    let identity = run.trustIdentity
    let declared = run.declaredPowers
    let name = run.identity.name

    Task { @MainActor [weak self, weak attachment] in
      let failure: String?

      if let trust = self?.driverTrust {
        failure = await trust.remember(choice, identity: identity, name: name, powers: declared)
      } else {
        failure = "uniterm cannot save the trust now."
      }

      guard let self, let attachment, execAttachments[pane] === attachment,
        case .waitingForApproval = attachment.state, attachment.pendingPackage === run
      else {
        if let attachment, attachment.pendingPackage === run {
          attachment.discardPendingPackage()
        } else {
          run.release()
        }

        return
      }

      if let failure {
        attachment.discardPendingPackage()
        attachment.state = .idle("Not started. \(failure) Choose Run to ask again.")
        refreshExecStatus(of: pane)
        return
      }

      begin()
    }
  }

  // MARK: Remembered powers

  /// The declared powers of the run a remembered approval holds right now. It asks the live policy
  /// at each call, and holds only while the run is the attachment's current one: its channel is
  /// running, its snapshot stands, and the driver was not revoked. A stale run, an ended one, and
  /// a removed snapshot get none.
  func rememberedPowers(of attachment: ExecAttachment, run: UInt64) -> Set<ControllerPermission> {
    guard let trust = driverTrust, let package = attachment.packageRun, !package.isReleased,
      attachment.run == run, attachment.channel != nil, !attachment.revoked,
      let pane = attachment.pane, execAttachments[pane] === attachment
    else { return [] }

    return trust.held(among: package.declaredPowers, for: package.trustIdentity)
  }

  /// True when a remembered approval holds the power of that kind for the run, now.
  func isRemembered(_ power: ControllerPermission, attachment: ExecAttachment, run: UInt64)
    -> Bool
  {
    rememberedPowers(of: attachment, run: run).contains { $0.kindName == power.kindName }
  }

  /// The browser powers a remembered approval holds for the run, now.
  func rememberedBrowserPowers(of attachment: ExecAttachment, run: UInt64)
    -> Set<ControllerPermission>
  {
    rememberedPowers(of: attachment, run: run).filter { $0.kindName.hasPrefix("browser-") }
  }

  /// True when a remembered approval covers reading `scope`, now. The scope is compared with what
  /// the approval holds, so a folder the approval does not name asks.
  func rememberedCoversRead(_ scope: ReadScope, attachment: ExecAttachment, run: UInt64) -> Bool {
    guard let trust = driverTrust, let package = attachment.packageRun, !package.isReleased,
      attachment.run == run, attachment.channel != nil, !attachment.revoked,
      let pane = attachment.pane, execAttachments[pane] === attachment
    else { return false }

    return !trust.held(among: [.pathRead(scope)], for: package.trustIdentity).isEmpty
  }

  /// Watches the live policy. A revoke takes the approval out of the store first, then ends what
  /// each live run held through it: its declared commands, its read grant, and its capture work
  /// that waits. Browser and clipboard powers need no ending, since each use asks the policy.
  func observeDriverTrust() {
    driverTrustToken = driverTrust?.changes.add { [weak self] in self?.driverTrustChanged() }
  }

  /// True when a change of the policy ends the run's capture work: the run captured on a
  /// remembered approval, and the approval no longer holds the power. A capture the user allowed
  /// once, or for the run, is not the policy's to end.
  func endsRememberedCapture(of attachment: ExecAttachment, held: Set<ControllerPermission>)
    -> Bool
  {
    attachment.captureRemembered && !attachment.capturePower
      && !held.contains(where: { $0.kind == .paneCapture })
  }

  private func driverTrustChanged() {
    for attachment in execAttachments.values where attachment.packageRun != nil {
      let held = rememberedPowers(of: attachment, run: attachment.run)
      let ended = AppletCommandError(
        .refused, "the remembered approval was revoked", reason: ExecCaptureReasons.ended)

      if attachment.commandsRemembered, !held.contains(where: { $0.kind == .driverCommands }) {
        attachment.commandsRemembered = false
        attachment.commandsState = .none
        attachment.channel?.endCommands(because: .revoked)
        updateCommandPaletteInPlace()
      }

      if attachment.readRemembered, !held.contains(where: { $0.kindName == "path-read" }) {
        attachment.readRemembered = false
        attachment.readState = .ended
        attachment.channel?.endRead(because: .revoked)
      }

      if endsRememberedCapture(of: attachment, held: held) {
        attachment.captureRemembered = false
        attachment.channel?.failHeldReads(ended)
        attachment.channel?.replaceQueuedCaptureReads(with: ended)

        if let owner = attachment.owner { programCapturesEnded(owner: owner) }
      }
    }

    dispatcher.revalidatePending()
    refreshControlMarks()
  }
}
