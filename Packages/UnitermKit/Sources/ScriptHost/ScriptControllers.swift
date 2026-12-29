import ControllerPackage
import ControllerTrust
import Darwin
import FileRouting
import Foundation
import PaneModel
import ProcessInspection
import ScriptWire
import SourceAccess

/// A native controller's launch, between the command's request and the entry's own connection.
///
/// The command asks for the run and sends the package it read. The app verifies the bytes and
/// writes the snapshot from them, and the command then execs the snapshot's entry in the same
/// process. The entry's connection is bound to the run only when it comes from that process, with
/// the same start time, after an exec, running the very code the snapshot holds at the snapshot's
/// path.
struct NativeLaunch {
  let snapshot: ControllerSnapshot
  let scopes: Set<ControllerPermission>
  let approval: ControllerApproval
  let standing: Set<ControllerPermission>
  let started: Int

  /// The command's process ID version. The entry's must differ, since an exec changes it.
  let launcherGeneration: Int32

  /// The entry's code directory hash and path, read from the snapshot.
  let entryHash: Data
  let entryPath: String

  let sourceRoot: ProcessIdentity?
  let window: UInt64?
  let pane: NodeID?

  /// The entry's process ID version, once its first connection is bound.
  var generation: Int32?

  let watch: any DispatchSourceProcess
}

extension ScriptHost {
  /// The most native launches the host tracks at once. Each one waits on a process that the
  /// listener already counts as a connection, so the bound matches the listener's.
  static let maxNativeLaunches = ScriptListener.maxConnections

  /// The run a connection is bound to, or nil when it is no controller run.
  public func controllerRun(connection id: UInt64) -> ControllerRun? {
    controllerRuns[id]
  }

  /// Every live controller run, oldest connection first.
  public func allControllerRuns() -> [ControllerRun] {
    controllerRuns.values.sorted { $0.connection < $1.connection }
  }

  /// Starts the admission of a controller run. The app authenticates the command first. The reader
  /// takes no chunk until `allowChunks`, so a peer that is not the command is refused with its bytes
  /// unread. Nothing the connection sends is answered until the run is admitted.
  ///
  /// The deadline starts here and is sized for the largest package. It covers the authentication
  /// and the stream, and ends when the last listed file verifies. The user's review that follows is
  /// never bounded by it.
  func beginController(_ connection: ScriptConnection, _ request: ControllerBegin) {
    guard let settings = controllerSettings else {
      return refuseController(connection, "This uniterm does not run controller packages.")
    }

    guard let token = connection.peer.token else {
      return refuseController(connection, "uniterm cannot tell which program asked.")
    }

    if request.entry == .native, nativeLaunches.count >= Self.maxNativeLaunches {
      return refuseController(connection, "Too many native controllers are starting at once.")
    }

    controllerAdmissions.insert(connection.id)

    let wait =
      transferDeadline
      ?? ScriptListener.declarationTimeout(forBytes: ControllerDescriptor.maxPackageBytes)
    let deadline = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(wait))

      guard !Task.isCancelled else { return }

      self?.packageTimedOut(connection.id)
    }

    pendingPackages[connection.id] = PendingPackage(request: request, deadline: deadline)

    Task { @MainActor [weak self] in
      let refusal = await Task.detached { settings.helper.refusal(forPeer: token) }.value

      self?.packageAuthenticated(connection, refusal: refusal, runsRoot: settings.runsRoot)
    }
  }

  private func packageAuthenticated(
    _ connection: ScriptConnection, refusal: String?, runsRoot: URL
  ) {
    guard pendingPackages[connection.id] != nil else { return }

    if let refusal {
      dropPendingPackage(connection.id)

      return refuseController(connection, refusal)
    }

    guard admissionStillWanted(connection) else {
      dropPendingPackage(connection.id)

      return refuseController(connection, "The program that asked for the run is gone.")
    }

    guard claimAfterFullCheck(connection) else {
      dropPendingPackage(connection.id)
      onRefusal(.secondSession)

      return refuseController(connection, Self.secondSessionText)
    }

    connection.allowChunks(StreamGrant(runsRoot: runsRoot))
  }

  private func packageTimedOut(_ id: UInt64) {
    guard let connection = listener.findConnection(id), !connection.isClosed else {
      return dropPendingPackage(id)
    }

    dropPendingPackage(
      id, refusal: "The uniterm command did not send the package and have it verified in time.")
  }

  /// Ends a package that waits for its bytes to verify. The reader removes what it wrote when its
  /// connection closes.
  func dropPendingPackage(_ id: UInt64, refusal: String? = nil) {
    guard let pending = pendingPackages.removeValue(forKey: id) else { return }

    pending.deadline.cancel()
    controllerAdmissions.remove(id)

    if let refusal, let connection = listener.findConnection(id), !connection.isClosed {
      refuseController(connection, refusal)
    }
  }

  /// A package whose every listed file verified. The deadline ends here. The code identity of a
  /// native entry and the lookup of remembered policies run off the main actor, and only then does
  /// the review start.
  func receivePackage(_ connection: ScriptConnection, _ received: ReceivedPackage) {
    guard let settings = controllerSettings,
      let pending = pendingPackages.removeValue(forKey: connection.id)
    else {
      received.snapshot?.remove()

      return connection.close()
    }

    pending.deadline.cancel()

    let request = pending.request
    let revision = trustRemovals
    let external = !connection.isBound
    let resolve = folderResolver
    let trace = linkResolver

    Task { @MainActor [weak self] in
      let outcome = await Task.detached {
        await Self.admit(
          received, request: request, settings: settings, external: external, resolve: resolve,
          trace: trace)
      }.value

      self?.finishController(connection, request, outcome: outcome, trustRevision: revision)
    }
  }

  /// What admission found, off the main actor.
  enum Admission: Sendable {
    case admitted(PackageArtifact, entryHash: Data?, entryPath: String?, trust: TrustLookup)
    case refused(String)
  }

  /// What the remembered policies say of a run, read when the run was admitted.
  struct TrustLookup: Sendable {
    /// The policy that covers the request, when one does. A version policy wins over an identity.
    var covering: ControllerSelector?

    /// The policy for this controller that leaves the least uncovered, to show what is new.
    var nearest: ControllerPolicy?

    /// What `nearest` leaves uncovered of the request, worked out where the lookup ran. A folder's
    /// coverage resolves the home folder's links, which the main actor does not.
    var nearestUncovered: [ControllerPermission] = []

    /// The request as a run the covering policy admits holds it.
    var grant: Set<ControllerPermission> = []

    /// What was looked up of the folders the policies and the request name. A review shows and
    /// records from these answers, so a folder is never looked up twice for one question.
    var folders: [String: FolderResolution] = [:]

    /// Why `nearest` no longer reaches folders it covers as they are written.
    var askedAgain: Set<FolderAskedAgain> = []

    /// The version approvals of the same thing at other versions, which trusting this version
    /// offers to replace.
    var older: [ControllerPolicy] = []

    /// False when the user cannot be offered a remembered choice.
    var writable: Bool

    /// True when the lookup was for a run that started outside a tab. Such a run is covered only
    /// by an approval that says so. The caller checks this against the run's source when it
    /// decides, since the source can change while the file is read.
    var external = false

    /// The trust choices that would write to an approval that already covers runs started
    /// outside a tab, so a sheet for a tab run can say its powers then cover such runs.
    var extendedChoices: Set<ControllerReviewChoice> = []

    var notice: String?

    /// How many entries the policy file holds that this build cannot read.
    var unreadable = 0

    /// Why the input folder of the request could not be checked, or nil.
    var folderUnchecked: String?

    static let none = TrustLookup(covering: nil, nearest: nil, writable: false, notice: nil)
  }

  /// The powers a run asks for: what its descriptor declares beyond capabilities, and the
  /// capabilities named with `--allow`.
  nonisolated static func requested(
    _ descriptor: ControllerDescriptor, capabilities: [String]
  ) -> Set<ControllerPermission> {
    requested(descriptor.permissions, capabilities: capabilities)
  }

  /// The powers a run asks for out of the permissions its artifact declares.
  nonisolated static func requested(
    _ permissions: Set<ControllerPermission>, capabilities: [String]
  ) -> Set<ControllerPermission> {
    // A capability is requested at the version the artifact declares it.
    var scopes = Set(
      capabilities.compactMap { name in
        permissions.first { $0.capabilityName == name }
      })

    for permission in permissions where permission.capabilityName == nil {
      scopes.insert(permission)
    }

    return scopes
  }

  /// Reads the policy file, and finds the policy that covers the request. Only an approval this
  /// build reads in full is ever covering, or the nearest to what a run asks for. `versionOf` is
  /// what the run is a version of, and only finds the older versions to offer to replace.
  ///
  /// A policy covers a folder when it covers it as written, and the links on its path are still
  /// ones the policy's approval recorded. An input folder is also covered when it is inside where an
  /// approved folder leads now. See `FolderCoverage`. `known` holds what the caller has already
  /// looked up, which is not looked up again.
  nonisolated static func lookUp(
    _ requested: Set<ControllerPermission>, for identity: ControllerIdentity,
    versionOf: String? = nil, external: Bool = false, in store: ControllerTrustStore?,
    protected: ProtectedLocations?, known: [String: FolderResolution] = [:],
    resolve: @escaping FolderResolving, trace: @escaping FolderResolving
  ) async -> TrustLookup {
    guard let store, !requested.isEmpty else {
      var none = TrustLookup.none

      none.external = external
      none.folders = known

      return none
    }

    let state = store.read()
    let matching = state.policies.filter { $0.selector.matches(identity) }

    // Nil protected places say that the home folder, or the input folder, could not be checked. No
    // approval then covers an input folder.
    func uncovered(_ policy: ControllerPolicy) -> [ControllerPermission] {
      let judged = protected == nil ? requested.filter { !$0.isInputFolder } : requested
      let places = protected ?? .current
      let rest =
        external
        ? policy.uncoveredExternal(judged, protected: places)
        : policy.uncovered(judged, protected: places)

      guard protected == nil else { return rest }

      return (rest + requested.filter(\.isInputFolder)).sorted()
    }

    func scopes(_ policy: ControllerPolicy) -> Set<ControllerPermission> {
      external ? policy.externalScopes : policy.scopes
    }

    let wanted = matching.reduce(into: Set<String>()) {
      $0.formUnion(FolderCoverage.folders(of: requested, approvedBy: scopes($1)))
    }
    let found = await FolderResolution.of(wanted.subtracting(known.keys), using: trace)
      .merging(known) { _, answer in answer }
    let places =
      wanted.isEmpty ? .current : await ProtectedLocations.current.looked(using: resolve)

    let judged = matching.map { policy in
      let folders = FolderCoverage.of(
        requested, approvedBy: scopes(policy), found: found, places: places)
      let written = uncovered(policy).filter {
        protected == nil || !folders.reachedByRealPath.contains($0)
      }

      return (
        policy: policy, written: written, folders: folders,
        count: written.count + folders.uncovered.count { !written.contains($0) }
      )
    }
    let covering = judged.filter { $0.count == 0 }.min { first, _ in
      first.policy.selector.kindName == "version"
    }
    let nearest = judged.min { $0.count < $1.count }

    var extended = Set<ControllerReviewChoice>()

    for policy in matching where policy.coversExternal {
      if policy.selector.kindName == "version" {
        extended.formUnion([.trustVersion, .trustVersionKeepingOlder])
      } else {
        extended.insert(.trustIdentity)
      }
    }

    let older =
      versionOf.map { thing in
        state.policies.filter {
          $0.versionOf == thing && $0.selector.kindName == "version"
            && $0.selector.artifact == identity.artifact && $0.selector.value != identity.version
        }
      } ?? []

    return TrustLookup(
      covering: covering?.policy.selector, nearest: nearest?.policy,
      nearestUncovered: nearest?.written ?? [], grant: covering?.folders.grant ?? [],
      folders: found, askedAgain: nearest?.folders.reasons ?? [], older: older,
      writable: state.writable, external: external, extendedChoices: extended,
      notice: state.notice, unreadable: state.unreadable)
  }

  /// Looks up what the policies say of a package whose bytes verified, and reads a native entry's
  /// code identity from its snapshot.
  nonisolated static func admit(
    _ received: ReceivedPackage, request: ControllerBegin, settings: ControllerSettings,
    external: Bool = false, resolve: @escaping FolderResolving,
    trace: @escaping FolderResolving
  ) async -> Admission {
    let controller = received.controller
    let artifact = PackageArtifact(controller: controller, snapshot: received.snapshot)
    // A package has no input folder, so no protected place bears on what covers it.
    let trust = await lookUp(
      requested(controller.descriptor, capabilities: request.capabilities),
      for: controller.identity, versionOf: controller.identity.controllerID, external: external,
      in: settings.trust, protected: nil, resolve: resolve, trace: trace)

    guard let snapshot = received.snapshot else {
      return .admitted(artifact, entryHash: nil, entryPath: nil, trust: trust)
    }

    let unsigned = "The native entry has no valid code signature, so uniterm cannot tell it runs."

    guard let entry = CodeIdentity.ofFile(at: snapshot.entryURL) else {
      snapshot.remove()

      return .refused(unsigned)
    }

    switch nativeEntryPath(snapshot.entryURL.path) {
    case .failure(let refusal):
      snapshot.remove()

      return .refused(refusal.text)

    case .success(let path):
      return .admitted(artifact, entryHash: entry.codeDirectoryHash, entryPath: path, trust: trust)
    }
  }

  struct NativeEntryRefusal: Error, Equatable {
    let text: String
  }

  /// The real path a native entry must run from, which its running process is matched against.
  nonisolated static func nativeEntryPath(
    _ path: String, reading: RealPath.Reader = RealPath.system
  ) -> Result<String, NativeEntryRefusal> {
    switch RealPath.of(path, reading: reading) {
    case .path(let resolved):
      return .success(resolved)

    case .notUTF8:
      return .failure(
        NativeEntryRefusal(
          text: "The native entry's path is not valid UTF-8, so uniterm cannot tell it runs."))

    case .failed(let code):
      return .failure(
        NativeEntryRefusal(
          text: "uniterm cannot find the native entry, so cannot tell it runs: "
            + String(cString: strerror(code))))
    }
  }

  private func finishController(
    _ connection: ScriptConnection, _ request: ControllerBegin, outcome: Admission,
    trustRevision: UInt64
  ) {
    controllerAdmissions.remove(connection.id)

    switch outcome {
    case .refused(let text):
      return refuseController(connection, text)

    case .admitted(let made, let hash, let path, let lookup):
      proceed(
        WaitingAdmission(
          connection: connection, artifact: .package(made), entryHash: hash, entryPath: path,
          requested: Self.requested(
            made.controller.descriptor, capabilities: request.capabilities),
          claim: ReviewClaim(path: nil, arguments: nil, origin: "")),
        trust: lookup, trustRevision: trustRevision)
    }
  }

  /// Admits a verified run, refuses it, or puts it before the user. A package and a declared file
  /// reach this point alike, with their powers read and their remembered trust looked up.
  func proceed(_ waiting: WaitingAdmission, trust: TrustLookup, trustRevision: UInt64) {
    var trust = trust
    var waiting = waiting
    let connection = waiting.connection

    // The command may have exited, started another executable, or been revoked while the package
    // was read. Its run then never starts.
    guard admissionStillWanted(connection) else {
      waiting.artifact.remove()

      return refuseController(connection, "The program that asked for the run is gone.")
    }

    let identity = waiting.artifact.identity

    // The source is read here, on the main actor, since the run can lose its tab while the policy
    // file is read. A lookup made for the other source covers nothing.
    waiting.external = !connection.isBound
    waiting.claim = ReviewClaim(
      path: waiting.claim?.path, arguments: waiting.claim?.arguments,
      origin: programOrigin(of: connection.id).line)

    if trust.external != waiting.external {
      trust.covering = nil
      trust.nearest = nil
      trust.older = []
      trust.extendedChoices = []
    }

    if waiting.requested.isEmpty {
      return admitRun(waiting, approval: .nothingRequested, standing: [])
    }

    let folder = Self.inputFolderScope(in: waiting.requested)
    let removed = trustRemoved(since: trustRevision)
    let isDenied = permissionRequests.isDenied(
      Self.startupKey(waiting.artifact, inputFolder: folder))
    let decision = Self.startupDecision(
      hasFolder: folder != nil, isCovered: trust.covering != nil && !waiting.artifact.isDirect,
      policyRemoved: removed, isDenied: isDenied)

    if removed, trust.covering != nil {
      // The policy that covered the run may be gone, so the user reviews the run instead.
      trust.covering = nil
      trust.nearest = nil
      trust.older = []
    }

    switch decision {
    case .admitRemembered:
      guard let selector = trust.covering else { return queueReview(waiting, trust: trust) }

      waiting.requested = trust.grant

      admitRun(waiting, approval: .remembered(selector), standing: waiting.requested)

    case .refuseDenied:
      waiting.artifact.remove()

      if waiting.artifact.isDirect {
        return refuseController(
          connection,
          "You denied this program. To be asked again, choose Ask Again in Window > Pending "
            + "Requests, then run it again.")
      }

      refuseController(
        connection,
        "You denied this version of \(identity.controllerID). To be asked again, choose Ask "
          + "Again in Window > Pending Requests, then run it again.")

    case .review:
      queueReview(waiting, trust: trust)
    }
  }

  /// What a verified run's startup comes to.
  enum StartupDecision: Equatable {
    case admitRemembered
    case refuseDenied
    case review
  }

  /// Orders the startup checks. A run on an input folder that a remembered approval covers is
  /// admitted before any denial is checked, so a denial of another folder cannot turn off the
  /// user's own trust. Every other run meets its denial first. A policy that went away while the
  /// run was admitted covers nothing, so such a run meets the denial check and then a review.
  nonisolated static func startupDecision(
    hasFolder: Bool, isCovered: Bool, policyRemoved: Bool, isDenied: Bool
  ) -> StartupDecision {
    let covers = isCovered && !policyRemoved

    if hasFolder && covers { return .admitRemembered }

    if isDenied { return .refuseDenied }

    return covers ? .admitRemembered : .review
  }

  /// True when a removal of a remembered policy began or ended after `revision` was taken, or is
  /// under way now. What the policy file said before then may cover nothing any more.
  func trustRemoved(since revision: UInt64) -> Bool {
    trustRemovalsUnderWay > 0 || trustRemovals != revision
  }

  /// True while a connection that asked for a run may still be admitted.
  func admissionStillWanted(_ connection: ScriptConnection) -> Bool {
    !connection.isClosed && connection.peerGenerationHolds && !isRevoked(connection.id)
      && connection.peer.token != nil
  }

  /// Starts an admitted run: a Janet run at once, or a native launch that waits for its entry.
  func admitRun(
    _ waiting: WaitingAdmission, approval: ControllerApproval,
    standing: Set<ControllerPermission>
  ) {
    let connection = waiting.connection
    let artifact = waiting.artifact

    guard admissionStillWanted(connection), let token = connection.peer.token else {
      artifact.remove()

      return refuseController(connection, "The program that asked for the run is gone.")
    }

    let caller = caller(for: connection)

    switch artifact {
    case .package(let package):
      let descriptor = package.controller.descriptor

      if let hash = waiting.entryHash, let path = waiting.entryPath, let snapshot = package.snapshot
      {
        startNativeLaunch(
          NativeLaunch(
            snapshot: snapshot, scopes: waiting.requested, approval: approval, standing: standing,
            started: connection.peerStartTime, launcherGeneration: token.pidVersion,
            entryHash: hash, entryPath: path, sourceRoot: connection.binding?.root,
            window: caller?.window, pane: caller?.pane, generation: nil,
            watch: watchNative(connection.peer.pid)),
          pid: connection.peer.pid)
      } else {
        controllerRuns[connection.id] = ControllerRun(
          identity: package.controller.identity, name: descriptor.name,
          entryKind: descriptor.entryKind, entryPath: descriptor.entryPath,
          scopes: waiting.requested, approval: approval, standing: standing,
          pid: connection.peer.pid, generation: token.pidVersion, connection: connection.id,
          sourceRoot: connection.binding?.root, window: caller?.window, pane: caller?.pane,
          snapshot: nil)
        runArtifacts[connection.id] = KeptRun(artifact: artifact, claim: waiting.claim)
        sessions[connection.id, default: Session()].name = Self.label(for: descriptor.name)
      }

      if !waiting.reasked {
        connection.send(
          .controllerAdmitted(
            snapshot: package.snapshot?.directory.path, version: descriptor.versionDigest))
      }

    case .file(let file):
      controllerRuns[connection.id] = ControllerRun(
        identity: file.identity, name: file.name, entryKind: .janet, entryPath: file.sourceName,
        scopes: waiting.requested, approval: approval, standing: standing,
        pid: connection.peer.pid, generation: token.pidVersion, connection: connection.id,
        sourceRoot: connection.binding?.root, window: caller?.window, pane: caller?.pane,
        snapshot: nil)
      runArtifacts[connection.id] = KeptRun(artifact: artifact, claim: waiting.claim)
      sessions[connection.id, default: Session()].name = Self.label(for: file.name)

      if !waiting.reasked {
        if file.declaration.takesInputFile { inputStates[connection.id] = .awaiting }

        connection.send(.fileRunAdmitted)
      }

    case .direct(let client):
      var run = ControllerRun(
        identity: client.identity, name: client.name, entryKind: .native,
        entryPath: client.path ?? "", scopes: waiting.requested, approval: approval,
        standing: standing, pid: connection.peer.pid, generation: token.pidVersion,
        connection: connection.id, sourceRoot: connection.binding?.root, window: caller?.window,
        pane: caller?.pane, snapshot: nil)

      run.isDirectClient = true
      controllerRuns[connection.id] = run
      runArtifacts[connection.id] = KeptRun(artifact: artifact, claim: waiting.claim)

      if sessions[connection.id]?.kind == .questionOnly {
        connection.send(.questionOnlyAdmitted)
      } else {
        sessions[connection.id, default: Session()].name = Self.label(for: client.name)
      }

      releaseHeldCalls(of: connection)
    }

    if let run = controllerRuns[connection.id] { registerCommands(for: run) }

    controllersChanged()
  }

  /// Sends the refusal and closes the connection after it. The close is queued behind the refusal,
  /// so the connection is marked refused here. A request that is already on the wire is dropped
  /// until the close lands.
  func refuseController(_ connection: ScriptConnection, _ text: String) {
    if directClients[connection.id] != nil, sessions[connection.id]?.kind != .questionOnly {
      return refuseDirect(connection, text)
    }

    if !connection.isClosed { sessions[connection.id, default: Session()].refused = true }

    connection.send(.controllerRefused(text))
    connection.closeAfterSending()
  }

  private func startNativeLaunch(_ launch: NativeLaunch, pid: pid_t) {
    if let earlier = nativeLaunches.removeValue(forKey: pid) { endNativeLaunch(earlier, pid: pid) }

    nativeLaunches[pid] = launch
    launch.watch.activate()
  }

  /// Watches a native controller's process. Its first exec is the command starting the entry.
  /// Any later one, or its exit, ends the run and removes the snapshot.
  private func watchNative(_ pid: pid_t) -> any DispatchSourceProcess {
    let watch = DispatchSource.makeProcessSource(
      identifier: pid, eventMask: [.exec, .exit], queue: .main)

    watch.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.nativeProcessChanged(pid) }
    }

    return watch
  }

  private func nativeProcessChanged(_ pid: pid_t) {
    guard let launch = nativeLaunches[pid] else { return }

    let running = ProcessInspection.isRunning(pid: pid, started: launch.started)

    if running, launch.generation == nil { return }

    // An exec notice can arrive after the entry's connection was bound. Its connections then
    // still hold their generation, and the notice is the one that started the entry.
    let connections = controllerRuns.values.filter { $0.pid == pid }.compactMap {
      listener.findConnection($0.connection)
    }

    if running, connections.contains(where: { $0.peerGenerationHolds }) { return }

    nativeLaunches[pid] = nil
    endNativeLaunch(launch, pid: pid)
  }

  func endNativeLaunch(_ launch: NativeLaunch, pid: pid_t) {
    launch.watch.cancel()

    for run in controllerRuns.values
    where run.pid == pid && run.snapshot == launch.snapshot.directory {
      controllerRuns[run.connection] = nil
      authorityEnded(run.connection)
    }

    launch.snapshot.remove()
  }

  /// Tells the bundled command running a plain script from any other program that begins a
  /// session.
  ///
  /// It runs on the main actor, before the connection's first call, so that call's question is
  /// already worded for the right kind. The command's file was validated once, and only the
  /// running code's dynamic signing information is read here. A native controller's process is
  /// never the command, so it skips the check. A missing setting or token leaves a generic peer.
  func plainPeerKind(of connection: ScriptConnection) -> SessionKind {
    guard let settings = controllerSettings, let token = connection.peer.token,
      nativeLaunches[connection.peer.pid] == nil,
      settings.helper.isRunningCommand(token)
    else { return .genericPeer }

    return .bundledRun
  }

  /// Binds a new connection to the native launch it comes from, when it does. A connection from
  /// the command itself, from another process at a reused ID, or from code that is not the
  /// snapshot's entry gets no run.
  ///
  /// It runs on the main actor, before the connection's first call, so that call already has its
  /// run. The code check asks only for the running code's dynamic signing information, and no
  /// check of the file on disk. The entry's hash was read off the main actor at admission.
  func adoptNativeRun(_ connection: ScriptConnection) {
    let pid = connection.peer.pid

    guard var launch = nativeLaunches[pid], let token = connection.peer.token,
      connection.peerStartTime == launch.started,
      token.pidVersion != launch.launcherGeneration,
      launch.generation == nil || launch.generation == token.pidVersion,
      let running = CodeIdentity.ofProcess(token: token, dynamicOnly: true),
      running.codeDirectoryHash == launch.entryHash,
      let path = running.path.flatMap({ RealPath.of($0).value }), path == launch.entryPath,
      connection.peerGenerationHolds
    else { return }

    launch.generation = token.pidVersion
    nativeLaunches[pid] = launch

    let descriptor = launch.snapshot.controller.descriptor

    controllerRuns[connection.id] = ControllerRun(
      identity: launch.snapshot.controller.identity, name: descriptor.name,
      entryKind: .native, entryPath: descriptor.entryPath, scopes: launch.scopes,
      approval: launch.approval, standing: launch.standing, pid: pid,
      generation: token.pidVersion, connection: connection.id, sourceRoot: launch.sourceRoot,
      window: launch.window, pane: launch.pane, snapshot: launch.snapshot.directory)
    sessions[connection.id, default: Session()].name = Self.label(for: descriptor.name)
    sessions[connection.id, default: Session()].kind = .controllerRun
    controllersChanged()
  }

  /// Ends a connection's run when the connection goes. A native run's snapshot stays while its
  /// process runs from it. A Janet run has none.
  func controllerConnectionClosed(_ id: UInt64) {
    withdrawLooks(of: .connection(id))
    controllerAdmissions.remove(id)
    controllerRuns[id] = nil
    runArtifacts[id] = nil
    directClients[id] = nil
    endInput(of: id)
    dropWaitingAdmission(id)
    dropPendingDeclaration(id)
    dropPendingPackage(id)
  }

  /// Ends the runs of revoked connections, and refuses the runs still waiting for review.
  /// Remembered policies are not touched: only the Controllers & Permissions window removes them.
  func controllerRunsRevoked(_ ids: Set<UInt64>) {
    for id in ids {
      withdrawLooks(of: .connection(id))
      controllerRuns[id] = nil
      endInput(of: id)
      dropWaitingAdmission(id, refusal: "You revoked this run before it started.")
      dropPendingDeclaration(id, refusal: "You revoked this program before it started.")
      dropPendingPackage(id, refusal: "You revoked this run before it started.")
      dropUndeclared(id, refusal: "You revoked this run before it started.")
    }
  }

  /// Ends every run and removes every snapshot, as the host stops.
  func stopControllers() {
    for owner in Array(looks.keys) { withdrawLooks(of: owner) }

    for (pid, launch) in nativeLaunches { endNativeLaunch(launch, pid: pid) }

    nativeLaunches = [:]

    controllerRuns = [:]
    runArtifacts = [:]
    directClients = [:]
    controllerAdmissions = []

    for id in Array(indexTasks.keys) { endInput(of: id) }

    inputStates = [:]

    for waiting in waitingAdmissions.values { waiting.artifact.remove() }

    waitingAdmissions = [:]

    for pending in pendingDeclarations.values { pending.deadline.cancel() }

    pendingDeclarations = [:]

    for pending in pendingPackages.values { pending.deadline.cancel() }

    pendingPackages = [:]
    controllerReviews = []
  }
}
