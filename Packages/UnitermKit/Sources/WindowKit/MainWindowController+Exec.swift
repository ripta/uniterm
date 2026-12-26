import AppKit
import AppletKit
import ControllerPackage
import ExecDriver
import PaneModel
import ScriptHost
import SourceAccess
import StatusKit

/// Asks the user for the values of a driver's environment keys before a run. Nil means the user
/// cancelled. The values live in memory for the pane's life and are never saved.
typealias ExecValuesAsker =
  @MainActor (_ keys: [String], _ program: String, _ window: NSWindow?) async -> [String: String]?

/// One pane's exec driver: what it declares, the values the user gave it, and where it stands.
///
/// The declaration is inert. Nothing runs until the user chooses Run in the pane, and a launch
/// then needs execution authority from the Pending Requests panel or a grant made there.
@MainActor
final class ExecAttachment {
  enum State {
    /// Not running. The note says why, and Run starts it.
    case idle(String)

    case waitingForValues

    /// A package is being copied and verified, off the main thread.
    case verifying
    case waitingForApproval

    case running(ExecDriverChannel)

    /// The driver stopped. The reason is shown, and Restart starts it again. Nothing restarts it
    /// by itself.
    case ended(String)
  }

  let declaration: ExecDeclaration
  var values: [String: String] = [:]
  var state: State

  /// Counts runs, so the end of an earlier run never changes a later one.
  var run: UInt64 = 0

  /// The owner the running driver's groups have. Each run gets its own, and loses it when it ends,
  /// so a later run never inherits an earlier run's groups.
  var owner: GroupOwner?

  /// The grant the running driver's commands to its own pane act under. Each run gets its own, and
  /// the pane hears it end when the run ends. A revoke leaves it, since the driver keeps its pane.
  var ownGrant: AppletCaller?

  /// The applet the running driver drives. The run's end tells it that `ownGrant` ended, even after
  /// it left this window's pane, as a pane that pops out takes its applet along.
  weak var drivenApplet: (any Applet)?

  /// True once the user revoked this run's control of other panes. It holds for the rest of the
  /// run, as a revoke holds for a connection, so the run lays out and commands nothing beyond its
  /// own pane again, layouts still in preparation included. A new run starts clear.
  var revoked = false

  /// The clipboard powers the user allowed for this run. A new run starts with none.
  var clipboardGrants: Set<ControllerPermission> = []

  /// The browser powers the user allowed for this run. A new run starts with none.
  var browserGrants: Set<ControllerPermission> = []

  /// True once the user allowed this run to capture panes. A new run starts without it.
  var capturePower = false

  /// True while the run's granted commands stand on a remembered approval, which a revoke ends.
  var commandsRemembered = false

  /// True once a capture ran on a remembered approval. Only then does a revoke of the approval end
  /// the run's capture work, since a capture the user allowed once outlives a change elsewhere.
  var captureRemembered = false

  /// True while the run's read grant stands on a remembered approval, which a revoke ends.
  var readRemembered = false

  /// What the run's one declaration of commands has come to. A new run starts with none.
  var commandsState: DriverCommandsState = .none

  /// What the run's one request to have paths read has come to. A new run starts with none.
  var readState: DriverReadState = .none {
    didSet {
      if case .granted = oldValue, readState != oldValue { readGeneration &+= 1 }
    }
  }

  /// Counts the read grants this attachment has held and lost, so a grant's end changes the
  /// name that `readGrantToken` gives.
  private(set) var readGeneration: UInt64 = 0

  /// The path walks this run has running. A new run starts with its own.
  var walks = DriverWalks()

  /// The launch the running driver was approved for, which relative paths resolve against.
  var launch: ExecLaunch?

  /// The keys whose loss to another owner the user was told of in this run, so each is told once.
  var droppedKeys: Set<ControllerKey> = []

  /// The verified copy of the declaration's package that waits for the user's answer or for its
  /// values. It is released when the launch ends before a run starts.
  var pendingPackage: ExecPackageRun?

  /// The verified copy the current or the last run was made from. Its identity is what the pane
  /// shows. Its folder is removed once the run's transport ends, and not before.
  var packageRun: ExecPackageRun?

  /// Drops every per-run driver power and the questions that waited for one. A new run starts
  /// from this, and a run's end or a revoke returns to it.
  func resetPowers() {
    clipboardGrants = []
    browserGrants = []
    capturePower = false
    commandsState = .none
    readState = .none
    commandsRemembered = false
    captureRemembered = false
    readRemembered = false
  }

  /// True while the run holds any power that makes it a controller of its own pane.
  var holdsPower: Bool {
    !clipboardGrants.isEmpty || !browserGrants.isEmpty || capturePower || grantedCommands != nil
      || readGrant != nil
  }

  /// The pane the attachment drives.
  let pane: NodeID?

  init(declaration: ExecDeclaration, note: String, pane: NodeID? = nil) {
    self.declaration = declaration
    self.pane = pane
    state = .idle(note)
  }

  /// What the pane and the panel call the driver. A verified package gives its own name and ID,
  /// never the folder its copy sits in or the entry's file name. The name is the author's own text,
  /// so it is escaped as the launch prompt escapes it.
  var program: String {
    if let identity = verifiedIdentity {
      return "\(LaunchApprovalText.escaped(identity.name)) (\(identity.id))"
    }

    return declaration.programName
  }

  var isBusy: Bool {
    switch state {
    case .idle, .ended: return false
    case .waitingForValues, .verifying, .waitingForApproval, .running: return true
    }
  }

  var channel: ExecDriverChannel? {
    if case .running(let channel) = state { return channel }

    return nil
  }
}

// MARK: Exec drivers

extension MainWindowController {
  /// Gives the pane an exec driver declaration. It runs nothing. The pane's applet must take
  /// commands and its type must support an exec driver. A declaration already there is replaced,
  /// and a driver it was running is stopped.
  func declareExecDriver(_ declaration: ExecDeclaration, for pane: NodeID, restored: Bool = false)
    throws
  {
    guard let applet = paneArea.applet(for: pane), contains(pane: pane) else {
      throw ExecPaneError.notOpen
    }

    guard applet is any AppletCommandHandling,
      supportedControl(of: pane).contains(where: { $0.driver == .exec })
    else { throw ExecPaneError.unsupported(applet.typeID) }

    execAttachments[pane]?.channel?.close()
    execAttachments[pane]?.walks.cancelAll()
    execAttachments[pane]?.discardPendingPackage()

    let note =
      restored
      ? "Restored. Nothing runs until you choose Run."
      : "Not running. Choose Run to start it."

    execAttachments[pane] = ExecAttachment(declaration: declaration, note: note, pane: pane)

    // A declaration given in this build, not restored, changes the pane's control, so held bytes
    // are not written. A move's destination takes this path before it carries the pane's control.
    if !restored { paneControls.dropHeldBytes(of: pane) }

    refreshExecStatus(of: pane)
    onLayoutChange?()
  }

  /// The user's Run or Restart. It is a local action only: no script call and no driver command
  /// reaches it. A driver that needs environment values asks for them first, then the launch
  /// needs execution authority.
  func runExecDriver(_ pane: NodeID) {
    guard let attachment = execAttachments[pane], !attachment.isBusy else { return }

    let combination = ControlCombination(access: control(of: pane).access, driver: .exec)

    guard supportedControl(of: pane).contains(combination) else {
      attachment.state = .idle(
        "This pane does not support an exec driver while it is \(combination.access.rawValue).")
      refreshExecStatus(of: pane)
      return
    }

    if attachment.declaration.package != nil, attachment.pendingPackage?.isReleased != false {
      attachment.pendingPackage = nil

      return verifyDriverPackage(for: attachment, in: pane) { [weak self] in
        self?.runExecDriver(pane)
      }
    }

    let missing = attachment.declaration.environmentKeys.filter { attachment.values[$0] == nil }

    guard missing.isEmpty else {
      attachment.state = .waitingForValues
      refreshExecStatus(of: pane)

      Task { @MainActor [weak self, weak attachment] in
        guard let self, let attachment else { return }

        let values = await execValuesAsker(
          attachment.declaration.environmentKeys, attachment.program, window)

        guard execAttachments[pane] === attachment, case .waitingForValues = attachment.state
        else { return }

        guard let values else {
          attachment.discardPendingPackage()
          attachment.state = .idle("Not running. Choose Run to start it.")
          refreshExecStatus(of: pane)
          return
        }

        attachment.values = values
        attachment.state = .idle("Not running.")
        runExecDriver(pane)
      }

      return
    }

    let launch: ExecLaunch

    do {
      launch = try makeLaunch(of: attachment)
    } catch {
      attachment.discardPendingPackage()
      attachment.state = .ended("The driver cannot run: \(error).")
      refreshExecStatus(of: pane)
      return
    }

    if let pending = attachment.pendingPackage {
      return askToLaunchPackage(launch, pending, for: attachment, in: pane) {
        [weak self, weak attachment] in
        guard let self, let attachment else { return }

        start(launch, on: .once, decided: pending.folder, for: attachment, in: pane)
      }
    }

    attachment.state = .verifying
    refreshExecStatus(of: pane)

    let resolve = folderResolver

    // The folder is looked up first, and everything after judges the launch by where it leads. The
    // prompt then names the folder an approval covers, and a link pointed elsewhere takes no
    // approval with it.
    attachment.walks.hold { @MainActor [weak self, weak attachment] in
      let found = await resolve(launch.directory)

      guard let self, let attachment, execAttachments[pane] === attachment,
        case .verifying = attachment.state
      else { return }

      if case .unchecked(let reason) = found {
        return refuseUncheckedLaunch(launch, reason: reason, for: attachment, in: pane)
      }

      let resolved = found.realPath.flatMap { Self.launch(launch, in: $0) }
      let asked = resolved ?? launch
      let target = ExecLaunchAuthority.Target(window: scriptWindowID, pane: pane)

      if let resolved, launchAuthority.grant(covering: resolved, in: target) != nil {
        return start(resolved, on: .grant, decided: found.realPath, for: attachment, in: pane)
      }

      attachment.state = .waitingForApproval
      refreshExecStatus(of: pane)

      guard let resolved, let connection = owner(of: pane)?.connection, let controllerAuthority
      else {
        return askToLaunch(asked, decided: found.realPath, for: attachment, in: pane)
      }

      let cover = await Self.covered(resolved, by: connection, authority: controllerAuthority)

      guard execAttachments[pane] === attachment, case .waitingForApproval = attachment.state
      else { return }

      if cover != nil, owner(of: pane)?.connection == connection {
        start(resolved, on: .run(connection), decided: found.realPath, for: attachment, in: pane)
      } else {
        askToLaunch(asked, decided: found.realPath, for: attachment, in: pane)
      }
    }
  }

  /// The same launch with its folder named by where it leads, so that what is asked, granted,
  /// covered, and started is one folder.
  private static func launch(_ launch: ExecLaunch, in folder: String) -> ExecLaunch? {
    guard launch.declaration.package == nil,
      let declaration = try? ExecDeclaration(
        arguments: launch.arguments, directory: folder,
        environmentKeys: launch.declaration.environmentKeys)
    else { return nil }

    return try? ExecLaunch(declaration: declaration, environment: launch.environment, home: folder)
  }

  /// Ends a launch whose folder could not be checked. Nothing was asked or started, so Run tries
  /// again.
  private func refuseUncheckedLaunch(
    _ launch: ExecLaunch, reason: String, for attachment: ExecAttachment, in pane: NodeID
  ) {
    attachment.discardPendingPackage()
    attachment.state = .ended(
      Self.uncheckedLaunchFolder(launch.directory, reason: reason))
    refreshExecStatus(of: pane)
  }

  nonisolated static func uncheckedLaunchFolder(_ directory: String, reason: String) -> String {
    "The folder \(directory) could not be checked, so the driver was not started. \(reason) "
      + "Choose Run to try again."
  }

  /// Puts a launch that nothing covers before the user in the Pending Requests panel.
  private func askToLaunch(
    _ launch: ExecLaunch, decided: String?, for attachment: ExecAttachment, in pane: NodeID
  ) {
    let target = ExecLaunchAuthority.Target(window: scriptWindowID, pane: pane)
    let requested = launchAuthority.request(
      launch, in: target, paneTitle: paneArea.applet(for: pane)?.title ?? "Pane"
    ) { [weak self, weak attachment] decision, _ in
      guard let self, let attachment, execAttachments[pane] === attachment,
        case .waitingForApproval = attachment.state
      else { return }

      switch decision {
      case .allowOnce:
        start(launch, on: .once, decided: decided, for: attachment, in: pane)

      case .allowInPane:
        start(launch, on: .grant, decided: decided, for: attachment, in: pane)

      case .deny, .trustVersion, .trustIdentity:
        attachment.state = .idle("Not allowed. Choose Run to ask again.")
        refreshExecStatus(of: pane)
      }
    }

    if requested == nil {
      attachment.state = .idle("Too many launches wait for approval. Answer some, then try again.")
      refreshExecStatus(of: pane)
    }
  }

  /// Whether the live controller run owning the pane's group may start this launch without asking,
  /// under its own approval. A remembered policy reaches a pane only this way: through a live run
  /// that owns it now, never through a path or a saved pane.
  ///
  /// The launch names its folder by where it leads, and the driver starts there. A link inside the
  /// approved folder then cannot lead the driver out of it, at the check or after it. A folder that
  /// led elsewhere while it was judged is not covered.
  private static func covered(
    _ launch: ExecLaunch, by connection: UInt64, authority: any ControllerAuthority
  ) async -> LaunchCover? {
    guard let program = launch.declaration.executable else { return nil }

    let cover = await authority.coversLaunch(
      connection: connection, executable: program, directory: launch.directory,
      environmentKeys: launch.declaration.environmentKeys)

    return cover?.folder == launch.directory ? cover : nil
  }

  /// What a launch may start on.
  private enum LaunchBasis {
    /// The user's answer to this launch alone.
    case once

    /// The pane's grant.
    case grant

    /// The approval of the controller run that owns the pane.
    case run(UInt64)
  }

  /// Starts exactly the launch that was approved. The applet learns of the driver before the
  /// driver can reach it, so its clipboard policy tightens first.
  ///
  /// The start waits on lookups, so what the launch rests on is asked again after the last one,
  /// right before the driver starts. The folder must still lead where it did when the launch was
  /// judged, which is `decided`. A launch that fails either check ends, and Run judges it afresh.
  /// Asking again from here would put up a prompt in the middle of a start the user already saw
  /// allowed.
  ///
  /// This is private to the file that decides a launch, so nothing a script reaches can start a
  /// driver. A package's entry is checked once more here, since the copy sat on disk while the user
  /// answered.
  private func start(
    _ launch: ExecLaunch, on basis: LaunchBasis, decided: String?,
    for attachment: ExecAttachment, in pane: NodeID
  ) {
    let pending = attachment.declaration.package == nil ? nil : attachment.pendingPackage
    let resolve = folderResolver

    attachment.state = .verifying
    refreshExecStatus(of: pane)

    attachment.walks.hold { @MainActor [weak self, weak attachment] in
      var unchanged = true
      var interpreterFailure: String?

      if let pending {
        unchanged = await Task.detached { pending.package.copyIsUnchanged() }.value
        interpreterFailure = await Task.detached { pending.interpreterProblem() }.value
      }

      let stillStarting = { () -> Bool in
        guard let self, let attachment, self.execAttachments[pane] === attachment,
          case .verifying = attachment.state,
          pending == nil || attachment.pendingPackage === pending
        else { return false }

        return true
      }

      var cover: LaunchCover?

      if case .run(let connection) = basis, stillStarting(),
        let authority = self?.controllerAuthority
      {
        cover = await Self.covered(launch, by: connection, authority: authority)
      }

      // The start changes into the folder on the main thread, and a drive that stopped answering
      // would hold it there.
      //
      // This lookup is the last wait. An approval's other folders may take far longer to answer, and
      // the folder could be replaced meanwhile. Everything after it is checked without suspending.
      let found = await resolve(launch.directory)

      guard stillStarting(), let self, let attachment else {
        pending?.release()

        return
      }

      if case .unchecked(let reason) = found {
        return refuseUncheckedLaunch(launch, reason: reason, for: attachment, in: pane)
      }

      let target = ExecLaunchAuthority.Target(window: scriptWindowID, pane: pane)
      let holds =
        switch basis {
        case .once: true
        case .grant: launchAuthority.grant(covering: launch, in: target) != nil
        case .run(let connection):
          owner(of: pane)?.connection == connection
            && cover.map { controllerAuthority?.stillStands($0, connection: connection) == true }
              == true
        }

      guard found.realPath == decided else {
        return endBeforeStart(
          Self.movedLaunchFolder(launch.directory), for: attachment, in: pane)
      }

      guard holds else {
        return endBeforeStart(Self.launchNoLongerApproved, for: attachment, in: pane)
      }

      guard unchanged else {
        return endBeforeStart(
          "The driver's entry changed after you were asked, so it did not run. Choose Run to "
            + "verify the package again.", for: attachment, in: pane)
      }

      if let interpreterFailure {
        return endBeforeStart(interpreterFailure, for: attachment, in: pane)
      }

      begin(launch, for: attachment, in: pane)
    }
  }

  private func endBeforeStart(_ text: String, for attachment: ExecAttachment, in pane: NodeID) {
    attachment.discardPendingPackage()
    attachment.state = .ended(text)
    refreshExecStatus(of: pane)
  }

  nonisolated static func movedLaunchFolder(_ directory: String) -> String {
    "The folder \(directory) now leads somewhere else, so the driver was not started. Choose Run to "
      + "try again."
  }

  nonisolated static let launchNoLongerApproved =
    "The approval for this launch ended before the driver started. Choose Run to ask again."

  /// Ends a launch that has not started, in a pane whose controller no longer stands behind it.
  func endUnstartedLaunch(in pane: NodeID) {
    guard let attachment = execAttachments[pane] else { return }

    switch attachment.state {
    case .verifying, .waitingForApproval: break
    default: return
    }

    attachment.walks.cancelAll()
    attachment.discardPendingPackage()
    attachment.state = .idle(
      "Not started. The controller that held this pane no longer does. Choose Run to ask again.")
    refreshExecStatus(of: pane)
  }

  private func begin(_ launch: ExecLaunch, for attachment: ExecAttachment, in pane: NodeID) {
    guard let applet = paneArea.applet(for: pane) as? any AppletCommandHandling,
      let environment = execEnvironment
    else {
      attachment.discardPendingPackage()
      attachment.state = .ended("The driver cannot run in this pane.")
      refreshExecStatus(of: pane)
      return
    }

    if attachment.declaration.package != nil, attachment.pendingPackage?.isReleased != false {
      attachment.discardPendingPackage()
      attachment.state = .ended("The driver cannot run: its package was not verified.")
      refreshExecStatus(of: pane)
      return
    }

    if attachment.declaration.package != nil, attachment.pendingPackage?.command == nil {
      attachment.discardPendingPackage()
      attachment.state = .ended("The driver cannot run: no interpreter was chosen for it.")
      refreshExecStatus(of: pane)
      return
    }

    attachment.run += 1

    attachment.packageRun = attachment.pendingPackage
    attachment.pendingPackage = nil

    let run = attachment.run
    let owner = GroupOwner(driver: nextDriverOwner())
    let packageRun = attachment.packageRun

    let paneIdentity = placeIdentities.pane(pane, in: scriptWindowID)

    attachment.owner = owner
    attachment.ownGrant = ExecDriverChannel.caller(paneIdentity: paneIdentity, run: owner.id)
    attachment.drivenApplet = applet
    attachment.revoked = false
    attachment.resetPowers()
    attachment.walks = DriverWalks()
    attachment.launch = launch
    attachment.droppedKeys = []
    pushControl(paneControls.set(driver: .exec, for: pane), to: pane)

    let drives: @MainActor () -> Bool = { [weak self, weak attachment] in
      guard let self, let attachment else { return false }

      return execAttachments[pane] === attachment && attachment.run == run
        && contains(pane: pane)
    }

    let beyond: @MainActor () -> ScriptCallError? = { [weak self] in
      guard let self else { return .refused("the driver no longer drives this pane") }

      switch driverStanding(of: owner) {
      case .ended:
        return .refused("the driver no longer drives this pane")

      case .revoked:
        return .refused(
          "You revoked this driver's control of other panes. It keeps its own pane, and needs a "
            + "new run to act beyond it.")

      case nil:
        return nil
      }
    }

    let places = ExecDriverChannel.Places(
      resolveTab: { [weak self] text in
        guard let self, case .tab(scriptWindowID, pane, let tab)? = placeIdentities.place(of: text),
          paneArea.applet(for: pane)?.publishedTabs.contains(tab) == true
        else { return nil }

        return tab
      },
      describe: { [weak self] value in self?.referencingPlaces(in: value, pane: pane) ?? value })

    let center = statusCenter

    let channel = ExecDriverChannel(
      launch: launch, command: packageRun.flatMap { $0.command },
      transportEnded: { packageRun?.release() }, environment: environment, applet: applet,
      paneIdentity: paneIdentity, run: owner.id,
      budget: driverBudget(owner: owner, pane: pane), places: places,
      dispatcher: dispatcher,
      authority: {
        drives() ? nil : AppletCommandError(.refused, "the driver no longer drives this pane")
      },
      producer: { [weak attachment] pid in
        guard let attachment else { return nil }

        return center.issueProducer(
          kind: .applet, name: Self.driverName(of: attachment, pid: pid))
      },
      killGrace: execKillGrace, registrar: childRegistrar,
      host: { [weak self] request, reply in
        guard let self else {
          return reply(.failure(AppletCommandError(.refused, "uniterm is quitting")))
        }

        switch request {
        case .clipboardRead, .clipboardWrite:
          return driverAskedClipboard(
            request, attachment: attachment, run: run, pane: pane, drives: drives, reply: reply)

        case .find(let query):
          return driverFound(query, from: pane, as: owner, reply: reply)

        case .declareCommands(let commands):
          return driverDeclared(
            commands, attachment: attachment, run: run, pane: pane, drives: drives, reply: reply)

        case .requestRead(let scope):
          return driverRequestedRead(
            scope, attachment: attachment, run: run, pane: pane, drives: drives, reply: reply)

        case .capture, .readResult, .discard:
          return driverAskedCapture(
            request, attachment: attachment, run: run, pane: pane, owner: owner, drives: drives,
            reply: reply)

        case .layout, .command:
          break
        }

        if let refusal = beyond() ?? driverRefusal(for: request, from: pane, as: owner) {
          return reply(.failure(Self.driverFailure(refusal)))
        }

        driverAsked(request, from: pane, as: owner, beyond: beyond, reply: reply)
      },
      reads: { [weak self, weak attachment] paths in
        guard let self, let attachment else { return .none }

        return await driverOpenedPaths(paths, attachment: attachment)
      },
      currentReads: { [weak attachment] in Self.driverReads(of: attachment) },
      onEnd: { [weak self, weak attachment] end in
        self?.windowSet?.programBudgets.end(source: Self.driverBudgetKey(of: owner))

        guard let self, let attachment else { return }

        driverEnded(end, attachment: attachment, run: run, pane: pane)
      })

    channel.onSuspensionChange = { [weak self, weak attachment] _ in
      guard let self, let attachment, execAttachments[pane] === attachment, attachment.run == run
      else { return }

      suspensionDidChange(of: pane)
    }

    attachment.state = .running(channel)

    do {
      try channel.start()
    } catch {
      packageRun?.release()
      attachment.state = .ended("The driver did not start: \(error).")
      attachment.owner = nil
      attachment.ownGrant = nil
      attachment.drivenApplet = nil
      pushControl(paneControls.set(driver: .none, for: pane), to: pane)
      statusCenter.post(level: .warning, text: "The driver did not start: \(error).")
    }

    if case .ended = channel.phase, channel.pid == nil {
      packageRun?.release()
    }

    refreshExecStatus(of: pane)
    refreshControlMarks()
  }

  private func driverEnded(
    _ end: ExecDriverChannel.End, attachment: ExecAttachment, run: UInt64, pane: NodeID
  ) {
    guard execAttachments[pane] === attachment, attachment.run == run, contains(pane: pane) else {
      return
    }

    attachment.state = .ended(end.description)
    releaseDriverOwner(of: attachment)
    pushControl(paneControls.set(driver: .none, for: pane), to: pane)
    refreshExecStatus(of: pane)
    refreshControlMarks()
  }

  /// A run's groups lose their owner when the run ends, however it ends. Its clipboard questions
  /// and the clipboard powers it was allowed go with it.
  private func releaseDriverOwner(of attachment: ExecAttachment) {
    endDriverPowers(of: attachment)

    if let grant = attachment.ownGrant {
      attachment.ownGrant = nil
      attachment.drivenApplet?.grantDidEnd(grant)
      attachment.drivenApplet = nil
    }

    guard let owner = attachment.owner else { return }

    attachment.owner = nil
    windowSet?.programBudgets.end(source: Self.driverBudgetKey(of: owner))
    ownerEnded(owner)
  }

  /// Ends a driver run's questions and powers: the clipboard, browser, capture, commands, and read
  /// powers. A revoke does this too. A declaration that waits is answered as ended, since the
  /// run's questions end with it.
  func endDriverPowers(of attachment: ExecAttachment) {
    attachment.resetPowers()
    attachment.walks.cancelAll()

    // A reply built under the read grant fails with it, whichever path ended the grant.
    dispatcher.revalidatePending()

    guard let pane = attachment.pane else { return }

    permissionRequests.end(
      .driver(window: scriptWindowID, pane: pane.rawValue, run: attachment.run))
  }

  /// A pane left the window. Its driver's authority ends at once, since nothing names the
  /// attachment any more, and so does its authority over the groups it owns. The applet's own
  /// close shuts the child down.
  func execPaneClosed(_ pane: NodeID) {
    for check in reopenChecks[pane]?.values ?? [:].values { check.cancel() }

    if let attachment = execAttachments.removeValue(forKey: pane) {
      attachment.walks.cancelAll()
      attachment.discardPendingPackage()
      releaseDriverOwner(of: attachment)
    }

    permissionRequests.end(.terminal(window: scriptWindowID, pane: pane.rawValue))
    permissionRequests.end(.paneScripts(window: scriptWindowID, pane: pane.rawValue))

    launchAuthority.paneClosed(ExecLaunchAuthority.Target(window: scriptWindowID, pane: pane))
    dispatcher.revalidatePending()
    programCapturesEnded(pane: pane)
  }

  // MARK: What a driver asks of the window

  /// Answers a driver's layout request or its command to another pane. `beyond` says why the run
  /// may no longer act beyond its own pane, and is asked again at every authority check. It holds
  /// for every request. A layout also needs the driver's own pane remote-controlled. A command
  /// needs that only while the run owns no group, and then reaches only a remote-controlled
  /// member of a group this run owns. Its authority is checked again when it is delivered.
  private func driverAsked(
    _ request: ExecDriverChannel.HostRequest, from pane: NodeID, as owner: GroupOwner,
    beyond: @escaping @MainActor () -> ScriptCallError?, reply: @escaping ControlDispatcher.Reply
  ) {
    switch request {
    case .layout(let layout):
      let parsed: LayoutRequest

      do {
        parsed = try LayoutRequest.parse(
          layout, window: scriptWindowID, declarations: appletTypes, identities: placeIdentities)
      } catch {
        return reply(.failure(Self.driverFailure(error)))
      }

      guard parsed.plan.existingPanes.contains(pane) else {
        return reply(
          .failure(
            AppletCommandError(
              .badArgument,
              "The layout names no pane of the driver's own. Place the driver's own pane with the "
                + "pane-id its hello carried.")))
      }

      let power = ControllerPermission.browserNavigation

      if parsed.needsBrowserNavigation,
        let refusal = execAttachments[pane]?.undeclaredRefusal(of: power)
      {
        return reply(.failure(refusal))
      }

      guard parsed.needsBrowserNavigation, let attachment = execAttachments[pane],
        !attachment.browserGrants.contains(power),
        !isRemembered(power, attachment: attachment, run: attachment.run)
      else {
        return driverLayout(
          parsed, from: pane, as: owner, beyond: beyond, once: false, reply: reply)
      }

      let run = attachment.run

      askDriver(
        power: power,
        detail: "The driver \(attachment.program) asks to \(power.displayText.lowercased()).",
        attachment: attachment, run: run, pane: pane,
        drives: { [weak self, weak attachment] in
          guard let self, let attachment else { return false }

          return execAttachments[pane] === attachment && attachment.run == run
            && attachment.owner == owner
        },
        grant: { $0.browserGrants.insert(power) },
        proceed: { [weak self] once in
          self?.driverLayout(
            parsed, from: pane, as: owner, beyond: beyond, once: once, reply: reply)
        }, reply: reply)

    case .clipboardRead, .clipboardWrite:
      reply(.failure(AppletCommandError(.failed, "the clipboard is answered elsewhere")))

    case .find:
      reply(.failure(AppletCommandError(.failed, "a find is answered elsewhere")))

    case .declareCommands:
      reply(.failure(AppletCommandError(.failed, "a declaration is answered elsewhere")))

    case .requestRead:
      reply(.failure(AppletCommandError(.failed, "a read request is answered elsewhere")))

    case .capture, .readResult, .discard:
      reply(.failure(AppletCommandError(.failed, "a capture is answered elsewhere")))

    case .command(let target, let tabIdentity, let sent):
      guard case .pane(scriptWindowID, let member)? = placeIdentities.place(of: target) else {
        return reply(.failure(AppletCommandError(.notFound, ExecDriverChannel.noSuchPlace)))
      }

      var tab: AppletTabID?

      let authority: ControlDispatcher.Authority = { [weak self] in
        guard let self else { return AppletCommandError(.refused, "uniterm is quitting") }

        if let refusal = beyond() ?? driverRefusal(for: request, from: pane, as: owner) {
          return Self.driverFailure(refusal)
        }

        switch driverMemberRefusal(member, as: owner) {
        case .notMember:
          return AppletCommandError(.notFound, ExecDriverChannel.noSuchPlace)

        case .disconnected:
          return AppletCommandError(
            .refused, "The pane is disconnected. The user must enable remote control on it.")

        case nil:
          return nil
        }
      }

      guard authority() == nil, let applet = paneArea.applet(for: member) else {
        return reply(
          .failure(authority() ?? AppletCommandError(.notFound, ExecDriverChannel.noSuchPlace)))
      }

      // A relative path means a place under the folder the driver started in. It resolves before
      // the arguments are checked, since a path argument must be absolute.
      let launch = execAttachments[pane]?.launch
      let submission = dispatcher.transformingPaths(of: sent, for: applet) {
        launch?.resolving($0) ?? $0
      }

      let finder = driverFinder(from: pane, as: owner)

      if let tabIdentity {
        guard
          case .tab(scriptWindowID, member, let named)? = placeIdentities.place(of: tabIdentity),
          applet.publishedTabs.contains(named),
          tabScope(of: applet, in: member, for: finder).contains(named)
        else {
          return reply(.failure(AppletCommandError(.notFound, ExecDriverChannel.noSuchPlace)))
        }

        tab = named
      }

      if let handler = applet as? any AppletCommandHandling,
        let refusal = handler.commandSchema.targetRefusal(
          for: submission.name, in: applet, tab: tab)
      {
        return reply(.failure(AppletCommandError(.badArgument, refusal)))
      }

      let named = tab
      let sentRun = execAttachments[pane]?.run

      let generation = control(of: member).generation
      let grant = AppletCaller(grant: owner.description)
      let budget = driverBudget(owner: owner, pane: pane)

      let submit: @MainActor (_ once: Set<ControllerPermission>) -> Void = {
        [weak self, weak applet] once in
        guard let self, let applet else { return reply(.failure(Self.gone)) }

        let send: @MainActor (CommandReads) -> Void = { [weak self, weak applet] reads in
          guard let self, let applet else { return reply(.failure(Self.gone)) }

          dispatcher.submit(
            submission, to: applet,
            authority: { [weak self, weak applet] in
              if let refusal = authority() { return refusal }

              guard let self, let applet, paneArea.applet(for: member) === applet,
                control(of: member).generation == generation
              else {
                return AppletCommandError(
                  .refused, "the pane's control changed after the command was sent")
              }

              return nil
            },
            reads: reads,
            caller: { [weak self] in
              var held = self?.execAttachments[pane]?.browserGrants ?? []

              if let self, let attachment = execAttachments[pane], let sentRun {
                held.formUnion(rememberedBrowserPowers(of: attachment, run: sentRun))
              }

              return CommandCaller(
                identity: grant,
                permissions: WindowScripting.appletPermissions(held.union(once)),
                standing: WindowScripting.appletPermissions(held), kind: .driver,
                budget: budget)
            },
            tab: named,
            reply: { [weak self] result in
              guard let self else { return reply(result) }

              reply(result.map { referencingPlaces(in: $0, pane: member) })
            })
        }

        let paths = dispatcher.pathArguments(of: submission, for: applet)

        guard !paths.isEmpty, let attachment = execAttachments[pane] else {
          return send(Self.driverReads(of: execAttachments[pane]))
        }

        // The walk reads the disk off the main thread, so the command is submitted when it returns.
        Task { @MainActor [weak self, weak attachment] in
          guard let self, let attachment else { return reply(.failure(Self.gone)) }

          send(await driverOpenedPaths(paths, attachment: attachment))
        }
      }

      guard
        let needed = (applet as? any AppletCommandHandling)?.commandSchema
          .command(named: submission.name)?.permission,
        let attachment = execAttachments[pane]
      else { return submit([]) }

      let power = WindowScripting.controllerPermission(for: needed)

      if let refusal = attachment.undeclaredRefusal(of: power) { return reply(.failure(refusal)) }

      let run = attachment.run

      guard !attachment.browserGrants.contains(power),
        !isRemembered(power, attachment: attachment, run: run)
      else { return submit([]) }

      askDriver(
        power: power,
        detail: "The driver \(attachment.program) asks to \(power.displayText.lowercased()).",
        attachment: attachment, run: run, pane: pane,
        drives: { [weak self, weak attachment] in
          guard let self, let attachment else { return false }

          return execAttachments[pane] === attachment && attachment.run == run
            && attachment.owner == owner
        },
        grant: { $0.browserGrants.insert(power) },
        proceed: { once in submit(once ? [power] : []) }, reply: reply)
    }
  }

  private static let gone = AppletCommandError(.notFound, "the pane closed")

  /// Lays out a driver's request and answers with the panes it made. A layout that seeds a
  /// browser page needs browser navigation: the run holds it, or the user allowed it once for
  /// this request.
  private func driverLayout(
    _ parsed: LayoutRequest, from pane: NodeID, as owner: GroupOwner,
    beyond: @escaping @MainActor () -> ScriptCallError?, once: Bool,
    reply: @escaping ControlDispatcher.Reply
  ) {
    // The run's end withdraws the lookups the layout waits on.
    let walks = execAttachments[pane]?.walks ?? DriverWalks()

    walks.hold { @MainActor [weak self] in
      guard let self else { return }

      do {
        let panes = try await requestLayout(
          parsed, anchor: pane, owner: owner, budget: driverBudget(owner: owner, pane: pane),
          authorize: { [self] in
            if let refusal = beyond() ?? sourceRefusal(pane, doing: "lay out other panes") {
              throw refusal
            }

            if parsed.needsBrowserNavigation, !once,
              execAttachments[pane]?.browserGrants.contains(.browserNavigation) != true,
              !(execAttachments[pane].map {
                isRemembered(.browserNavigation, attachment: $0, run: $0.run)
              } ?? false)
            {
              throw ScriptCallError.refused(LayoutRequest.navigationRefusal)
            }

            try checkPlacedPanes(of: parsed) { $0 == pane || owns($0, owner) }
          })

        reply(
          .success(
            .object([
              "window-id": .string(placeIdentities.window(scriptWindowID)),
              "panes": .array(
                panes.map { pane in
                  var fields: [String: JSONValue] = [
                    "pane-id": .string(placeIdentities.pane(pane, in: scriptWindowID))
                  ]

                  if let tab = paneArea.applet(for: pane)?.publishedTabs[0]?.id {
                    fields["tab-id"] = .string(
                      placeIdentities.tab(tab, in: pane, of: scriptWindowID))
                  }

                  return .object(fields)
                }),
            ])))
      } catch {
        reply(.failure(Self.driverFailure(error)))
      }
    }
  }

  /// Answers a driver's typed clipboard request. Reads and writes are separate powers. Each one
  /// asks the user in the Pending Requests panel unless the user allowed that power for this run.
  /// The grant is checked again at the clipboard itself: the run must still drive the pane, and
  /// a revoke ends the run's clipboard powers for the rest of the run.
  private func driverAskedClipboard(
    _ request: ExecDriverChannel.HostRequest, attachment: ExecAttachment, run: UInt64,
    pane: NodeID, drives: @escaping @MainActor () -> Bool,
    reply: @escaping ControlDispatcher.Reply
  ) {
    let power: ControllerPermission = request == .clipboardRead ? .clipboardRead : .clipboardWrite

    if let refusal = attachment.undeclaredRefusal(of: power) { return reply(.failure(refusal)) }

    let allowed: @MainActor (Bool) -> Bool = { [weak self, weak attachment] once in
      guard let self, let attachment else { return false }

      return drives() && !attachment.revoked
        && (once || attachment.clipboardGrants.contains(power)
          || isRemembered(power, attachment: attachment, run: run))
    }

    let ended = AppletCommandError(.refused, "The permission for this request has ended.")

    let access: @MainActor (Bool) -> Void = { [weak self] once in
      guard let self, allowed(once) else { return reply(.failure(ended)) }

      guard let clipboard else {
        return reply(.failure(AppletCommandError(.refused, "uniterm has no clipboard to offer.")))
      }

      switch request {
      case .clipboardRead:
        // The read can wait on another app, so it runs off the main actor. The grant is checked
        // again before the text goes to the driver.
        Task { @MainActor in
          let text = await clipboard.readText()

          guard allowed(once) else { return reply(.failure(ended)) }

          guard let text else { return reply(.success(.object(["text": .null]))) }

          guard text.utf8.count <= ExecProtocol.maxClipboardBytes else {
            return reply(
              .failure(
                AppletCommandError(
                  .failed,
                  "The clipboard holds more than the \(ExecProtocol.maxClipboardBytes) bytes a "
                    + "driver may read.")))
          }

          reply(.success(.object(["text": .string(text)])))
        }

      case .clipboardWrite(let text):
        clipboard.writeText(text)
        reply(.success(.object([:])))

      case .layout, .command, .find, .declareCommands, .requestRead, .capture, .readResult,
        .discard:
        reply(.failure(AppletCommandError(.failed, "not a clipboard request")))
      }
    }

    guard !attachment.revoked else {
      return reply(
        .failure(
          AppletCommandError(
            .refused, "You revoked this driver. It needs a new run to use the clipboard.")))
    }

    if attachment.clipboardGrants.contains(power)
      || isRemembered(power, attachment: attachment, run: run)
    {
      return access(false)
    }

    var detail = "The driver \(attachment.program) asks to \(power.displayText.lowercased())."

    if case .clipboardWrite(let text) = request {
      detail += " It would write: \u{201C}\(StatusText.bounded(text, maximumBytes: 160))\u{201D}"
    }

    askDriver(
      power: power, detail: detail, attachment: attachment, run: run, pane: pane, drives: drives,
      grant: { $0.clipboardGrants.insert(power) }, proceed: access, reply: reply)
  }

  /// The reasons a power's refusals carry, for a power whose callers act on them. Nil sends none.
  struct AskReasons {
    var denied: String?
    var withdrawn: String?
  }

  /// Asks the user about one power a driver wants, in the Pending Requests panel. Allow once lets
  /// `proceed` run for this request alone. Allow for This Run keeps the power through `grant`,
  /// and `proceed` then runs. Any other answer fails the request.
  ///
  /// A verified driver is never asked about a power its package did not declare. The check sits
  /// here, so every power that asks goes through it, including one added later, such as a pane
  /// capture. The callers check first where they have work to skip.
  func askDriver(
    power: ControllerPermission, detail: String, attachment: ExecAttachment, run: UInt64,
    pane: NodeID, drives: @escaping @MainActor () -> Bool,
    grant: @escaping @MainActor (ExecAttachment) -> Void,
    proceed: @escaping @MainActor (_ once: Bool) -> Void,
    reasons: AskReasons = AskReasons(),
    reply: @escaping ControlDispatcher.Reply
  ) {
    if let refusal = attachment.undeclaredRefusal(of: power) { return reply(.failure(refusal)) }

    let detail =
      detail + " Allow for This Run lets this run do it again without asking, until it ends."

    let outcome = permissionRequests.ask(
      PermissionRequests.Key(
        requester: .driver(window: scriptWindowID, pane: pane.rawValue, run: run),
        power: power.kindName),
      subject: Self.driverName(of: attachment), pid: attachment.channel?.pid,
      title: power.displayText, detail: detail, sessionTitle: "Allow for This Run"
    ) { [weak attachment] answer in
      switch answer {
      case .deny:
        reply(
          .failure(AppletCommandError(.refused, "You denied this request.", reason: reasons.denied))
        )

      case .withdrawn:
        reply(
          .failure(
            AppletCommandError(
              .refused, "The request ended before you answered it.", reason: reasons.withdrawn)))

      case .allowOnce:
        proceed(true)

      case .allowForSession:
        if let attachment, drives(), !attachment.revoked { grant(attachment) }

        proceed(false)
      }
    }

    switch outcome {
    case .waiting:
      break

    case .denied:
      reply(
        .failure(
          AppletCommandError(
            .refused,
            "You denied this earlier. To be asked again, choose Ask Again in Window > Pending "
              + "Requests.",
            reason: reasons.denied)))

    case .busy:
      reply(.failure(AppletCommandError(.busy, "Too many of this driver's requests wait.")))
    }
  }

  /// Why a driver's pane keeps this request from running, once `beyond` allows it. A layout needs
  /// the driver's own pane remote-controlled. A command rests on the groups the run owns, so it
  /// needs that only while the run owns none.
  private func driverRefusal(
    for request: ExecDriverChannel.HostRequest, from pane: NodeID, as owner: GroupOwner
  ) -> ScriptCallError? {
    switch request {
    case .layout:
      return sourceRefusal(pane, doing: "lay out other panes")

    case .command:
      guard !paneArea.tree.groups.contains(where: { $0.owner == owner }) else { return nil }

      return sourceRefusal(pane, doing: "command other panes")

    case .clipboardRead, .clipboardWrite, .find, .declareCommands, .requestRead, .capture,
      .readResult, .discard:
      return nil
    }
  }

  /// What a find needs to know of a driver: it drives every tab of its own pane, which it may
  /// address however the user set its control, and it may address the remote-controlled members of
  /// the groups it owns while it keeps its standing.
  private func driverFinder(from pane: NodeID, as owner: GroupOwner) -> PlaceFinder {
    PlaceFinder(
      grant: AppletCaller(grant: owner.description), owner: owner, sourcePane: pane,
      sourceTab: nil, drivesAllTabsOfSourcePane: true,
      mayAddress: { [weak self] candidate in
        guard let self else { return false }

        return candidate == pane ? contains(pane: pane) : driverMayAddress(candidate, as: owner)
      })
  }

  /// Answers a driver's find with the identities it may name. A driver may always find its own
  /// pane, the way it may always command it.
  private func driverFound(
    _ query: ExecFindQuery, from pane: NodeID, as owner: GroupOwner,
    reply: @escaping ControlDispatcher.Reply
  ) {
    do {
      let results = try find(
        PlaceQuery(query), for: driverFinder(from: pane, as: owner),
        access: execAttachments[pane]?.readAccess ?? .none)

      reply(.success(.object(["results": .array(results.map(\.json))])))
    } catch {
      reply(.failure(Self.driverFailure(error)))
    }
  }

  /// A driver lays out, or commands without a group, only while the user has its own pane
  /// remote-controlled.
  private func sourceRefusal(_ pane: NodeID, doing action: String) -> ScriptCallError? {
    guard contains(pane: pane) else { return .notFound("the driver's pane is closed") }

    guard control(of: pane).access == .remoteControlled else {
      return .refused(
        "This driver's pane is disconnected, so it cannot \(action). To allow it, choose Enable "
          + "Remote Control from the pane's control badge or the File menu.")
    }

    return nil
  }

  private func owns(_ pane: NodeID, _ owner: GroupOwner) -> Bool {
    isMember(pane, ofGroupOwnedBy: owner)
  }

  /// The key a driver run spends its budgets under. A run's owner ID is new for each Run and
  /// Restart, so its budgets never carry over, and they end with the run.
  static func driverBudgetKey(of owner: GroupOwner) -> String { "driver-run:\(owner.id)" }

  /// The budget a driver's commands spend, on its own pane and on any other pane it commands.
  func driverBudget(owner: GroupOwner, pane: NodeID) -> ProgramBudgetSource {
    let program = execAttachments[pane]?.program ?? "driver"

    return ProgramBudgetSource(
      key: Self.driverBudgetKey(of: owner), name: "Driver \(program)", window: scriptWindowID,
      pane: pane.rawValue)
  }

  private static func driverFailure(_ error: any Error) -> AppletCommandError {
    guard let error = error as? ScriptCallError else {
      return AppletCommandError(.failed, "\(error)")
    }

    switch error.kind {
    case .badArgument: return AppletCommandError(.badArgument, error.text)
    case .notFound: return AppletCommandError(.notFound, error.text)
    case .unsupported: return AppletCommandError(.unsupportedApplet, error.text)
    case .refused: return AppletCommandError(.refused, error.text)
    case .busy: return AppletCommandError(.busy, error.text)
    case .rateLimited: return AppletCommandError(.rateLimited, error.text)
    case .failed, .replyLost, .ended: return AppletCommandError(.failed, error.text)
    }
  }

  /// What the pane's exec strip shows now.
  func execStatus(of pane: NodeID) -> PaneExecStatus? {
    guard let attachment = execAttachments[pane] else { return nil }

    let program = attachment.program

    switch attachment.state {
    case .idle(let note):
      return PaneExecStatus(text: "Driver \(program): \(note)", action: "Run")

    case .waitingForValues:
      return PaneExecStatus(text: "Driver \(program) needs its environment values.", action: nil)

    case .verifying:
      let checking =
        attachment.declaration.package == nil ? "waits for its folder." : "is being verified."

      return PaneExecStatus(text: "Driver \(program) \(checking)", action: nil)

    case .waitingForApproval:
      return PaneExecStatus(
        text: "Driver \(program) waits for approval in Window > Pending Requests.", action: nil)

    case .running(let channel):
      guard channel.suspension.isSuspended else {
        return PaneExecStatus(text: "Driver \(program) is running.", action: nil)
      }

      return PaneExecStatus(
        text: SuspensionWording.suspended("Driver \(program)"), action: "Resume",
        isSuspended: true)

    case .ended(let reason):
      return PaneExecStatus(text: "Driver \(program): \(reason)", action: "Restart")
    }
  }

  func refreshExecStatus(of pane: NodeID) {
    paneArea.paneView(for: pane)?.execStatus = execStatus(of: pane)
  }
}

/// Why a pane cannot take an exec driver.
enum ExecPaneError: Error, Equatable {
  case notOpen
  case unsupported(String)
}

/// Asks for the values of a driver's environment keys in a sheet. Each field is secure, since a
/// value is often a token.
@MainActor
enum ExecValuesSheet {
  static func present(keys: [String], program: String, window: NSWindow?) async -> [String: String]?
  {
    guard let window else { return nil }

    let alert = NSAlert()
    let stack = NSStackView()
    var fields: [(String, NSSecureTextField)] = []

    stack.orientation = .vertical
    stack.alignment = .leading

    for key in keys {
      let label = NSTextField(labelWithString: key)
      let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))

      field.setAccessibilityIdentifier("exec-value-\(key)")
      field.widthAnchor.constraint(equalToConstant: 260).isActive = true
      stack.addArrangedSubview(label)
      stack.addArrangedSubview(field)
      fields.append((key, field))
    }

    stack.frame = NSRect(x: 0, y: 0, width: 260, height: CGFloat(keys.count) * 48)

    alert.messageText = "Values for \(program)"
    alert.informativeText =
      "The driver needs these environment variables. They are kept only while this pane is open, "
      + "and never saved."
    alert.accessoryView = stack
    alert.addButton(withTitle: "Continue")
    alert.addButton(withTitle: "Cancel")

    let response = await alert.beginSheetModal(for: window)

    guard response == .alertFirstButtonReturn else { return nil }

    return Dictionary(uniqueKeysWithValues: fields.map { ($0.0, $0.1.stringValue) })
  }
}
