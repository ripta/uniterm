import AppKit
import AppletKit
import ControllerPackage
import ControllerTrust
import Darwin
import ExecDriver
import Foundation
import PaneModel
import PathNames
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

  /// The same folder as it was written, which is what an approval names.
  let writtenStartFolder: String?

  /// Where the folder the driver starts in led when the package was verified, or nil when it is not
  /// there or its real path is not text. The prompt names it, and the start checks that it has not
  /// changed.
  let folder: String?

  private let lock = NSLock()
  private var released = false
  private var interpreter: String?

  /// What was looked up of the listed folders and of the folder it starts in, by each as written,
  /// with the links on their paths. The prompt shows these answers, and a trust choice records
  /// them, so no folder is looked up again for what is saved.
  private(set) var found: [String: FolderResolution]

  /// Where each folder the package lists leads, once resolved off the main thread.
  private(set) var resolvedFolders: [String: String] = [:]

  /// Why each listed folder that could not be checked was not, by the folder as listed. Such a
  /// folder is in no scope that a remembered approval could hold or match.
  private(set) var uncheckedFolders: [String: String] = [:]

  init(
    package: VerifiedDriverPackage, startFolder: String?, folder: String? = nil,
    written: String? = nil, answer: FolderResolution? = nil
  ) {
    self.package = package
    self.startFolder = startFolder
    self.folder = folder

    // A written folder that no scope can name, such as one with a `..`, is named by where it led.
    writtenStartFolder = startFolder.map { real in
      written.flatMap(Self.plain) ?? real
    }
    found = [:]

    if let writtenStartFolder, let answer, writtenStartFolder == written.flatMap(Self.plain) {
      found[writtenStartFolder] = answer
    }
  }

  /// The path with no empty or `.` component, or nil when it is not absolute or has a `..`.
  private static func plain(_ path: String) -> String? {
    guard PathNames.isAbsolute(path) else { return nil }

    let names = PathNames.droppingEmpty(path).filter { $0 != "." }

    guard !names.contains("..") else { return nil }

    return "/" + names.joined(separator: "/")
  }

  deinit {
    release()
  }

  /// The interpreter path the launch prompt showed, as the user typed or bound it. The spawn uses
  /// exactly this path, never one read from the store again, and never a resolved one: a virtual
  /// environment's interpreter is a link that finds its own settings by where it sits.
  var interpreterPath: String? {
    get {
      lock.lock()
      defer { lock.unlock() }

      return interpreter
    }
    set {
      lock.lock()
      interpreter = newValue
      lock.unlock()
    }
  }

  /// The argv the app spawns before the declaration's arguments.
  var command: [String]? {
    package.command(interpreter: interpreterPath)
  }

  /// Why the bound interpreter cannot run, or nil. It reads the disk, so it is not for the main
  /// thread. The path is checked as the user gave it: it must lead to a regular file that this user
  /// can execute. uniterm looks at nothing else of it.
  func interpreterProblem() -> String? {
    guard package.descriptor.interpreter != nil else { return nil }

    guard let path = interpreterPath else {
      return "The driver cannot run: no interpreter was chosen for it."
    }

    var info = stat()

    guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(path, X_OK) == 0
    else {
      return "The interpreter \(path) is not there or cannot run. Change it in Controllers & "
        + "Permissions. Nothing ran."
    }

    return nil
  }

  /// What picks this package's interpreter binding, or nil for a native entry.
  var bindingKey: InterpreterBindingKey? {
    guard let entry = package.descriptor.interpreter else { return nil }

    return InterpreterBindingKey(
      packageID: package.descriptor.id, command: entry.command,
      keyFingerprint: package.controller.signature?.keyFingerprint)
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

  /// Looks up where the listed folders lead, with the links on their paths. Call it before the
  /// powers are shown or saved.
  @MainActor
  func resolveFolders(using trace: @escaping FolderResolving) async {
    let listed = listedFolders
    let unseen = Set(listed + [writtenStartFolder].compactMap { $0 }).subtracting(found.keys)

    found.merge(await FolderResolution.of(unseen, using: trace)) { first, _ in first }

    let answers = ResolvedFolders(found.filter { listed.contains($0.key) })

    resolvedFolders = answers.real
    uncheckedFolders = answers.unchecked
  }

  /// The folders the package lists to read, as it writes them.
  private var listedFolders: [String] {
    package.descriptor.permissions.flatMap { permission -> [String] in
      if case .pathRead(let scope) = permission.kind { return scope.directories }

      return []
    }
  }

  /// Every folder a request of this run may name a place in: the listed ones, where each led at
  /// the launch when that was known, and the folder it starts in.
  var declaredFolders: [String] {
    listedFolders.map { resolvedFolders[$0] ?? $0 } + (startFolder.map { [$0] } ?? [])
  }

  /// The same folders as they are written.
  var writtenFolders: [String] {
    listedFolders + (writtenStartFolder.map { [$0] } ?? [])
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

  /// The read scope the package declares, as absolute folders written as it writes them: the
  /// directories it lists and the folder it starts in, without those that could not be checked.
  /// Nil when none is left.
  var declaredReadScope: ReadScope? {
    var directories = listedFolders.filter { uncheckedFolders[$0] == nil }

    if let writtenStartFolder { directories.append(writtenStartFolder) }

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

  /// What decides whether a verified driver may ask to read a set of directories. A driver with
  /// no package has none.
  func readGate() -> DriverReadGate? {
    guard let run = packageRun else { return nil }

    return DriverReadGate(
      id: run.package.descriptor.id, declared: run.declaredFolders, written: run.writtenFolders)
  }
}

/// A verified driver's declared read scope. A request is compared with it by the directories' real
/// paths, so a link inside the declared folder that leads out of it, and a folder named through
/// `/var` and through `/private/var`, are judged by where they lead.
struct DriverReadGate: Sendable {
  let id: String
  let declared: [String]
  var written: [String] = []

  /// The refusal for a request outside what the package declared, or nil. `found` says where the
  /// requested directories lead. A declared folder that cannot be checked allows nothing, so a
  /// request that needs it is refused as not checked.
  ///
  /// A requested folder that could not be checked is judged by its spelling alone, against the
  /// declared folders as written. Only a remembered approval of a link on its path reads it.
  func refusal(
    of scope: ReadScope, found: ResolvedFolders, using resolve: @escaping FolderResolving
  ) async -> AppletCommandError? {
    guard !declared.isEmpty else {
      return AppletCommandError(
        .refused,
        "The package \(id) did not declare a read scope, so this driver may not ask to read paths.")
    }

    let silent = scope.directories.filter { found.unchecked[$0] != nil }

    if !silent.isEmpty {
      guard let asked = try? ReadScope(approved: silent),
        let holding = try? ReadScope(approved: Array(Set(written))), asked.isCovered(by: holding)
      else { return MainWindowController.readNotChecked }
    }

    let checked = scope.directories.filter { found.unchecked[$0] == nil }

    guard !checked.isEmpty else { return nil }

    let allowed = await ResolvedFolders.of(declared, using: resolve)
    let wanted = try? ReadScope(approved: checked.map { found.real[$0] ?? $0 })
    let holding = try? ReadScope(
      approved: Array(
        Set(declared.filter { allowed.unchecked[$0] == nil }.map { allowed.real[$0] ?? $0 })))

    if let wanted, let holding, wanted.isCovered(by: holding) { return nil }

    guard allowed.unchecked.isEmpty else { return MainWindowController.readNotChecked }

    return AppletCommandError(
      .refused,
      "The package \(id) did not declare these directories, so this driver may not ask to read "
        + "them.")
  }
}

extension MainWindowController {
  /// The launch the user is asked about. A package starts in the folder it resolved once, so the
  /// driver's working directory, the folder the review shows, and the scope of a package that reads
  /// its start folder are the same path.
  func makeLaunch(of attachment: ExecAttachment) throws -> ExecLaunch {
    let home = execEnvironment?.home ?? NSHomeDirectory()
    var declaration = attachment.declaration

    if let package = declaration.package, let folder = attachment.pendingPackage?.folder {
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

    let resolve = folderResolver
    let trace = linkResolver

    attachment.walks.hold { @MainActor [weak self, weak attachment] in
      let verified = await Task.detached {
        Self.verifyPackage(at: path, keys: keys, runsRoot: runsRoot)
      }.value

      let outcome: Result<ExecPackageRun, PackageFailure>

      switch verified {
      case .failure(let failure):
        outcome = .failure(failure)

      case .success(let package):
        // Looked up before anything asks about the launch, so the prompt names a folder that
        // answers.
        // Links are sought only for a folder an approval can name.
        let found = await (package.descriptor.readsStartFolder ? trace : resolve)(directory)
        let folder = Self.launchFolder(
          directory, found: found, isReadScope: package.descriptor.readsStartFolder)

        switch folder {
        case .failure(let failure):
          package.snapshot.remove()
          outcome = .failure(failure)

        case .success(let startFolder):
          outcome = .success(
            ExecPackageRun(
              package: package, startFolder: startFolder, folder: found.realPath,
              written: directory, answer: found))
        }
      }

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
    at path: String, keys: [String], runsRoot: URL
  ) -> Result<VerifiedDriverPackage, PackageFailure> {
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

    return .success(verified)
  }

  /// The folder a package's run starts in and reads, or nil for a package that reads no start
  /// folder. A folder that could not be checked starts nothing either way, since the start changes
  /// into it.
  nonisolated static func launchFolder(
    _ directory: String, found: FolderResolution, isReadScope: Bool
  ) -> Result<String?, PackageFailure> {
    switch found {
    case .unchecked(let reason), .unfollowed(let reason, _):
      return .failure(PackageFailure(text: uncheckedLaunchFolder(directory, reason: reason)))
    default:
      break
    }

    guard isReadScope else { return .success(nil) }

    if found == .notUTF8 {
      return .failure(
        PackageFailure(
          text:
            "The real path of the folder \(directory) is not valid UTF-8, and the package reads "
            + "the folder it starts in. Rename the part that is not. Nothing ran."))
    }

    guard case .real(let resolved, _, isFolder: true, _) = found else {
      return .failure(
        PackageFailure(
          text: "The folder \(directory) is not there, and the package reads the folder it starts "
            + "in. Nothing ran."))
    }

    return .success(resolved)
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

    let resolve = folderResolver
    let trace = linkResolver

    attachment.walks.hold { @MainActor [weak self, weak attachment] in
      await run.resolveFolders(using: trace)

      let declared = run.declaredPowers
      let lookup =
        await self?.driverTrust?.lookUp(
          declared: declared, for: run.trustIdentity, found: run.found, trace: trace,
          resolve: resolve) ?? .none
      let interpreter = await self?.interpreterReview(for: run)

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

      let offers = run.uncheckedFolders.isEmpty ? lookup.offers : []
      var review = DriverPackageReview(
        name: identity.name, id: identity.id, version: identity.version,
        keyFingerprint: identity.keyFingerprint, source: run.package.source,
        entry: descriptor.entryPath, powers: declared.sorted().map(\.displayText),
        startFolder: run.writtenStartFolder, held: lookup.held.sorted().map(\.displayText),
        offers: offers,
        trustNotice: Self.trustNotice(lookup.notice, unchecked: run.uncheckedFolders),
        interpreter: interpreter)

      if run.startFolder != run.writtenStartFolder { review.startFolderTarget = run.startFolder }

      review.folderNotes = LinkedFolderNotes(
        folders: declared.flatMap(\.linkedFolders), found: run.found,
        askedAgain: lookup.askedAgain, canRemember: !offers.isEmpty)

      let requested = launchAuthority.request(
        launch, in: target, paneTitle: paneArea.applet(for: pane)?.title ?? "Pane",
        review: review
      ) { [weak self, weak attachment] decision, picked in
        guard let self, let attachment, execAttachments[pane] === attachment,
          case .waitingForApproval = attachment.state
        else {
          run.release()

          if let attachment, attachment.pendingPackage === run { attachment.pendingPackage = nil }

          return
        }

        run.interpreterPath = picked ?? interpreter?.bound

        switch decision {
        case .allowOnce, .allowInPane:
          keep(pick: picked, review: interpreter, run: run, attachment: attachment, in: pane) {
            begin()
          }

        case .trustVersion, .trustIdentity:
          keep(pick: picked, review: interpreter, run: run, attachment: attachment, in: pane) {
            [weak self] in
            self?.remember(
              decision == .trustVersion ? .version : .identity, run: run, attachment: attachment,
              in: pane, begin: begin)
          }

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

  /// The store's notice, with a line for each listed folder that could not be checked. A
  /// remembered approval must rest on folders that are known, so none is offered then.
  private static func trustNotice(_ notice: String?, unchecked: [String: String]) -> String? {
    let lines = unchecked.keys.sorted().map { folder in
      "The package also reads \(folder), which could not be checked. \(unchecked[folder] ?? "") "
        + "So uniterm cannot remember this package's powers now."
    }

    let all = (notice.map { [$0] } ?? []) + lines

    return all.isEmpty ? nil : all.joined(separator: " ")
  }

  /// What the launch prompt shows of a script driver's interpreter: the command line the
  /// descriptor fixes, and the path the user bound, if any. Nil for a native entry.
  private func interpreterReview(for run: ExecPackageRun) async -> InterpreterReview? {
    guard let entry = run.package.descriptor.interpreter, let key = run.bindingKey else {
      return nil
    }

    let lookup =
      await interpreterBindings?.lookUp(key)
      ?? InterpreterBindingLookup(
        bound: nil, keeps: false, notice: "This window keeps no interpreter bindings.")

    return InterpreterReview(
      command: entry.command, flags: entry.flags, bound: lookup.bound,
      suggested: entry.suggestedPath, keeps: lookup.keeps, notice: lookup.notice)
  }

  /// Saves the interpreter the user picked, when the store can keep it, then goes on. A store that
  /// cannot keep it was named in the prompt, and the pick applies to this run. A save that fails
  /// after the prompt said it would be kept starts nothing and says why. A binding grants no
  /// power, so a failed save never leaves a half-made approval.
  private func keep(
    pick: String?, review: InterpreterReview?, run: ExecPackageRun, attachment: ExecAttachment,
    in pane: NodeID, then proceed: @escaping @MainActor () -> Void
  ) {
    guard let pick, review?.keeps == true, let key = run.bindingKey else { return proceed() }

    Task { @MainActor [weak self, weak attachment] in
      let failure: String?

      if let bindings = self?.interpreterBindings {
        failure = await bindings.bind(key, to: pick)
      } else {
        failure = "uniterm cannot save the interpreter now."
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

      proceed()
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
    let declared = Set(run.declaredPowers.map { $0.recordingFolders(run.found) })
    let unreached = run.found.compactMapValues(\.unreached)
    let name = run.identity.name

    Task { @MainActor [weak self, weak attachment] in
      let failure: String?

      if let trust = self?.driverTrust {
        failure = await trust.remember(
          choice, identity: identity, name: name, powers: declared, unreached: unreached)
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

  /// What the live policy says of reading `asked` for the run now, by what was found of its
  /// folders and the approved ones. Nil when the run can hold no remembered approval.
  func rememberedReadCoverage(
    of asked: ReadScope, found: [String: FolderResolution], places: ProtectedLocations?,
    attachment: ExecAttachment, run: UInt64
  ) -> DriverCoverage? {
    guard let trust = driverTrust, let package = attachment.packageRun, !package.isReleased,
      attachment.run == run, attachment.channel != nil, !attachment.revoked,
      let pane = attachment.pane, execAttachments[pane] === attachment
    else { return nil }

    return trust.coverage(
      of: [.pathRead(asked)], for: package.trustIdentity, found: found, places: places)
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

  /// Tells the driver's pane its reads ended, so what the pane kept under its commands' grant,
  /// such as a pin listing and the snapshot it holds, goes with the read grant. This path ends a
  /// run's read grant without a new control generation, which would free it.
  private func endListings(of attachment: ExecAttachment) {
    guard let grant = attachment.ownGrant else { return }

    attachment.drivenApplet?.driverReadsDidEnd(grant)
  }

  private func isStillRemembered(_ attachment: ExecAttachment) -> Bool {
    guard let grant = attachment.readGrant,
      let coverage = rememberedReadCoverage(
        of: grant.asked, found: grant.found, places: grant.places, attachment: attachment,
        run: attachment.run)
    else { return false }

    return coverage.uncovered.isEmpty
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

      // The read is judged by what the run was granted, which may be less than the package
      // declares and may name folders by where they lead.
      if attachment.readRemembered, !isStillRemembered(attachment) {
        attachment.readRemembered = false
        attachment.readState = .ended
        attachment.channel?.endRead(because: .revoked)
        endListings(of: attachment)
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
