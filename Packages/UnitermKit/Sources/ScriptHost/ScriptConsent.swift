import ControllerPackage
import ControllerTrust
import Foundation
import ScriptWire
import SourceAccess
import StatusKit

/// A controller run that the app verified and that waits for the user's review of its powers. Its
/// snapshot is kept until the run is admitted or refused.
/// What a controller's approval covered a launch with.
public struct LaunchCover: Sendable {
  /// Where the launch's folder led when it was judged.
  public let folder: String

  /// The host launches the run's standing approval held then.
  public let approval: Set<ControllerPermission>

  public init(folder: String, approval: Set<ControllerPermission>) {
    self.folder = folder
    self.approval = approval
  }
}

struct WaitingAdmission {
  let connection: ScriptConnection
  let artifact: RunArtifact
  let entryHash: Data?
  let entryPath: String?
  /// What the run asks for. An admitted run's also says what links its folders are followed
  /// through.
  var requested: Set<ControllerPermission>

  /// What the review shows of this run beyond its identity.
  var claim: ReviewClaim?

  /// True when the run started outside any uniterm tab. The review of such a run is its own, and
  /// only an approval that covers external runs admits it without one.
  var external = false

  /// True when the run was admitted before and lost its link to its tab. Its program already holds
  /// its admission message, so none is sent again.
  var reasked = false
}

/// What a review shows of one waiting run that its identity does not say. The path and the
/// origin come from the app. The arguments are only what the process was started with, so the
/// sheet marks them as claimed.
public struct ReviewClaim: Sendable, Equatable {
  /// The program's file: its executable, or the package or script the uniterm command was asked
  /// to run.
  public let path: String?

  /// The arguments a direct client was started with, bounded, never verified. Nil for a run
  /// through uniterm's command, and when the system gave none.
  public let arguments: [String]?

  public let origin: String

  public init(path: String?, arguments: [String]?, origin: String) {
    self.path = path
    self.arguments = arguments
    self.origin = origin
  }
}

/// One startup review: the powers a controller version asks for, shown to the user once. Runs of
/// the same version that ask for the same powers share it.
public struct ControllerReview: Identifiable, Equatable, Sendable {
  public let id: UInt64

  /// The descriptor's display name, or a script file's declared name or file name. It proves
  /// nothing.
  public let name: String

  public let identity: ControllerIdentity

  /// Every requested power, sorted.
  public internal(set) var requested: [ControllerPermission]

  /// The powers a remembered policy for this controller does not cover yet, when one exists. The
  /// review shows them as what is new.
  public let added: [ControllerPermission]

  /// The policy the request goes beyond, when one exists.
  public let revises: ControllerSelector?

  /// What the artifact is a version of: a package's ID, or a file's declared ID or absolute path.
  /// A version approval stores it, so a later version finds this one to offer to replace.
  public let versionOf: String

  /// The version approvals of the same thing at other versions. Trust This Version offers to
  /// replace them, which ends a live run of each.
  public let older: [ControllerPolicy]

  /// False when the policy file cannot take a new policy, or a folder of the request could not be
  /// checked, so only Allow once and Allow for this session are offered.
  public var canRemember: Bool { storeTakesPolicy && uncheckedNotice == nil && !isLooking }

  private let storeTakesPolicy: Bool

  /// What the review was shown with of the folders its request names. An answer records and holds
  /// a run to these, so nothing comes between what the user saw and what is saved.
  public internal(set) var folders: [String: FolderResolution] = [:]

  /// True until the first lookup of the folders lands. Nothing can be remembered before it.
  var isLooking = false

  /// Why an approval that covers the request as written asks again, in a stable order.
  public internal(set) var askedAgain: [FolderAskedAgain] = []

  /// Why each read-scope directory that could not be checked was not, by the directory as written.
  public internal(set) var uncheckedFolders: [String: String] = [:]

  /// True when the home folder could not be checked, so the protected places of an input folder
  /// are not all known.
  public internal(set) var homeUnchecked = false

  /// Why the input folder could not be checked when the run declared it. Its names are then
  /// compared exactly, and nothing of the review is remembered.
  public internal(set) var inputFolderUnchecked: String?

  /// What could not be checked, for the user, or nil when everything was.
  public var uncheckedNotice: String? {
    var lines = uncheckedFolders.keys.sorted().map { folder in
      "The folder \(folder) could not be checked. \(uncheckedFolders[folder] ?? "")"
    }

    if let inputFolderUnchecked {
      let folder = ScriptHost.inputFolder(in: requested) ?? "of the input file"

      lines.append("The folder \(folder) could not be checked. \(inputFolderUnchecked)")
    }

    if homeUnchecked { lines.append("Your home folder could not be checked.") }

    guard !lines.isEmpty else { return nil }

    return (lines + ["Nothing can be remembered now."]).joined(separator: " ")
  }

  /// Why nothing can be remembered, or why the policy file grants nothing.
  public let notice: String?

  /// The connections waiting, oldest first, with each one's process ID.
  public internal(set) var waiting: [(connection: UInt64, pid: pid_t)]

  /// The read-scope directories the request names, with their links resolved, by the directory as
  /// written. The review fills it in off the main thread after it is queued, so the panel can name
  /// the protected places a link leads into. It is empty until then.
  public var resolvedReadDirectories: [String: String] = [:]

  /// The protected places, with the home folder's links resolved. The review fills it in off the
  /// main thread when the request holds an input folder, so the panel names every place the grant
  /// leaves out. It is the plain list until then.
  public var protectedLocations: ProtectedLocations = .current

  public var isSigned: Bool { identity.keyFingerprint != nil }

  /// True when the waiting runs started outside any uniterm tab. Such a review is never shared
  /// with a run that started in one.
  public let external: Bool

  /// True for a program that talks to the socket directly. Nothing verifies the code it runs, so
  /// no trust choice is offered for it.
  public let isDirect: Bool

  /// True for the session of `uniterm ask`, which runs no code and only asks questions.
  public let isQuestions: Bool

  /// True when an approval of this controller covers runs started in a tab and none started
  /// outside one. The review says this run goes beyond it.
  public let revisesTabOnly: Bool

  /// The trust choices that would add this review's powers to an approval that already covers runs
  /// started outside a tab, and so would cover such runs with them. The review says so.
  public let extendsExternal: Set<ControllerReviewChoice>

  /// What each waiting run shows, by connection. The review shows the oldest one's.
  public internal(set) var claims: [UInt64: ReviewClaim] = [:]

  public init(
    id: UInt64, name: String, identity: ControllerIdentity, requested: [ControllerPermission],
    added: [ControllerPermission], revises: ControllerSelector?, canRemember: Bool,
    notice: String?, waiting: [(connection: UInt64, pid: pid_t)], versionOf: String? = nil,
    older: [ControllerPolicy] = [], external: Bool = false, isDirect: Bool = false,
    revisesTabOnly: Bool = false, extendsExternal: Set<ControllerReviewChoice> = [],
    claims: [UInt64: ReviewClaim] = [:], isQuestions: Bool = false
  ) {
    self.isQuestions = isQuestions
    self.external = external
    self.isDirect = isDirect
    self.revisesTabOnly = revisesTabOnly
    self.extendsExternal = extendsExternal
    self.claims = claims
    self.id = id
    self.name = name
    self.identity = identity
    self.requested = requested
    self.added = added
    self.revises = revises
    self.versionOf = versionOf ?? identity.controllerID
    self.older = older
    storeTakesPolicy = canRemember
    self.notice = notice
    self.waiting = waiting
  }

  public static func == (lhs: ControllerReview, rhs: ControllerReview) -> Bool {
    lhs.id == rhs.id && lhs.name == rhs.name && lhs.identity == rhs.identity
      && lhs.requested == rhs.requested && lhs.added == rhs.added
      && lhs.waiting.map(\.connection) == rhs.waiting.map(\.connection)
      && lhs.isLooking == rhs.isLooking && lhs.askedAgain == rhs.askedAgain
  }
}

/// The user's answer to a startup review.
public enum ControllerReviewChoice: Sendable, Equatable, Hashable {
  /// The oldest waiting run starts. Each later use of a power asks on its own.
  case allowOnce

  /// The oldest waiting run gets every requested power for its session.
  case allowForSession

  /// Every run of this exact verified version gets the requested powers, now and later. The older
  /// version approvals of the same thing are replaced, which ends a live run of each.
  case trustVersion

  /// The same, and every older version approval of the same thing stays.
  case trustVersionKeepingOlder

  /// Every correctly signed version of this controller ID, under this key, gets them.
  case trustIdentity

  case deny
}

/// What came of a call's power check.
enum PowerCheck {
  case allowed
  case refused(ScriptResult)

  /// The power is declared and not standing, so the operation asks the user.
  case needsApproval(ControllerPermission)
}

// MARK: Startup review

extension ScriptHost {
  /// The key of a controller version's startup denial. A run with an input folder is denied on
  /// that folder alone, and the key follows the folder's own volume rule for names. A run on
  /// another folder still gets a sheet.
  static func startupKey(
    _ identity: ControllerIdentity, inputFolder: InputFolderScope? = nil
  ) -> PermissionRequests.Key {
    PermissionRequests.Key(
      requester: .controllerVersion(
        controllerID: identity.controllerID, version: identity.version),
      power: inputFolder.map {
        "startup\u{0}" + InputFolder.comparisonKey($0.realFolder, using: $0.comparison)
      } ?? "startup")
  }

  /// The key of a run's startup denial. A direct client's is its code and its declared name. A
  /// controller's is its verified version, and the folder of its input file when it has one.
  static func startupKey(
    _ artifact: RunArtifact, inputFolder: InputFolderScope? = nil
  ) -> PermissionRequests.Key {
    if case .direct(let client) = artifact { return client.key }

    return startupKey(artifact.identity, inputFolder: inputFolder)
  }

  /// The folder of the input file a request holds, when it holds one, with its volume's rule.
  nonisolated static func inputFolderScope(
    in permissions: some Collection<ControllerPermission>
  ) -> InputFolderScope? {
    for permission in permissions {
      if case .inputFolder(let scope) = permission.kind { return scope }
    }

    return nil
  }

  /// The path of the folder of the input file a request holds, when it holds one.
  nonisolated static func inputFolder(in permissions: some Collection<ControllerPermission>)
    -> String?
  {
    inputFolderScope(in: permissions)?.folder
  }

  /// The uncovered permissions with each commands permission cut to the keys the approval does not
  /// hold, so the sheet lists the new keys and not every key the controller takes. A permission
  /// that holds no key the approval lacks stays whole, since the approval lacks the kind itself.
  static func narrowedToNewKeys(
    _ uncovered: [ControllerPermission], held: Set<ControllerPermission>
  ) -> [ControllerPermission] {
    uncovered.map { permission in
      guard let set = permission.commandSet else { return permission }

      let known = held.filter { $0.edition == permission.edition }.compactMap(\.commandSet)
        .reduce(into: Set<ControllerKey>()) { $0.formUnion($1.keys) }
      let new = set.keys.subtracting(known)

      guard !new.isEmpty, !known.isEmpty else { return permission }

      return ControllerPermission(
        .controllerCommands(ControllerCommandSet(approvedKeys: new)), edition: permission.edition)
    }
  }

  /// Puts a verified run before the user. A review of the same version and powers that already
  /// waits takes the run too, so a run started again joins the first question.
  func queueReview(_ waiting: WaitingAdmission, trust: TrustLookup) {
    let identity = waiting.artifact.identity
    let requested = waiting.requested.sorted()
    let peer = (waiting.connection.id, waiting.connection.peer.pid)

    waitingAdmissions[waiting.connection.id] = waiting

    let isDirect = waiting.artifact.isDirect

    if let index = controllerReviews.firstIndex(where: {
      $0.identity == identity && $0.requested == requested && $0.external == waiting.external
        && $0.isDirect == isDirect
    }) {
      controllerReviews[index].waiting.append(peer)
      controllerReviews[index].claims[peer.0] = waiting.claim

      // An answer that nothing could be checked is not kept, so a new run looks again. The run
      // that joins has just looked at its input folder, and its answer replaces the review's.
      if controllerReviews[index].inputFolderUnchecked != nil || trust.folderUnchecked != nil {
        controllerReviews[index].inputFolderUnchecked = trust.folderUnchecked

        if trust.folderUnchecked == nil { controllerReviews[index].requested = requested }
      }

      controllerReviews[index].folders.merge(trust.folders.filter { !$0.value.isUnchecked }) {
        old, _ in old
      }

      if !controllerReviews[index].uncheckedFolders.isEmpty
        || controllerReviews[index].homeUnchecked
      {
        resolveReads(ofReview: controllerReviews[index].id, requested: requested)
      }
    } else {
      lastReviewID += 1

      let nearest = trust.nearest
      let uncovered = nearest.map {
        Self.narrowedToNewKeys(trust.nearestUncovered, held: $0.scopes)
      }

      controllerReviews.append(
        ControllerReview(
          id: lastReviewID, name: waiting.artifact.name,
          identity: identity, requested: requested, added: uncovered ?? requested,
          revises: nearest?.selector,
          canRemember: !isDirect && trust.writable && controllerSettings?.trust != nil,
          notice: isDirect ? nil : trust.notice,
          waiting: [peer],
          versionOf: waiting.artifact.versionOf, older: trust.older, external: waiting.external,
          isDirect: isDirect,
          revisesTabOnly: waiting.external && nearest != nil && nearest?.coversExternal == false,
          extendsExternal: waiting.external ? [] : trust.extendedChoices,
          claims: waiting.claim.map { [peer.0: $0] } ?? [:],
          isQuestions: sessions[peer.0]?.kind == .questionOnly))
      controllerReviews[controllerReviews.count - 1].inputFolderUnchecked = trust.folderUnchecked
      controllerReviews[controllerReviews.count - 1].folders = trust.folders.filter {
        !$0.value.isUnchecked
      }
      controllerReviews[controllerReviews.count - 1].askedAgain = trust.askedAgain.sorted()
      controllerReviews[controllerReviews.count - 1].isLooking = requested.contains {
        !$0.linkedFolders.isEmpty
      }
      resolveReads(ofReview: lastReviewID, requested: requested)
    }

    if !waiting.reasked, !isDirect {
      waiting.connection.send(
        .controllerReviewing(
          "\(identity.controllerID) waits for your approval. Choose Window > Pending Requests in "
            + "uniterm to review what it asks for."))
    }

    pendingChanged()
  }

  /// Looks up where a review's folders lead, then lets the panel name the protected places a link
  /// leads into, and the folders that could not be checked.
  private func resolveReads(ofReview id: UInt64, requested: [ControllerPermission]) {
    let hasFolder = requested.contains { $0.isInputFolder }
    let review = controllerReviews.first { $0.id == id }
    // The run has just looked at its input folder. One that could not be checked is named by the
    // review already, so it is not looked at and named twice.
    let directories = requested.filter {
      !$0.isInputFolder || review?.inputFolderUnchecked == nil
    }.flatMap(\.linkedFolders)

    guard !directories.isEmpty || hasFolder else { return }

    let resolve = folderResolver
    let trace = linkResolver
    let shown = review?.folders ?? [:]
    let unseen = directories.filter { shown[$0] == nil }

    reviewLooks[id]?.cancel()
    reviewLooks[id] = Task { @MainActor [weak self, directories] in
      async let found = FolderResolution.of(unseen, using: trace)
      let protected =
        hasFolder ? await ProtectedLocations.current.looked(using: resolve) : .current
      let looked = await found

      guard let self, !Task.isCancelled,
        let index = controllerReviews.firstIndex(where: { $0.id == id })
      else { return }

      // A folder the sheet was already shown keeps that answer.
      controllerReviews[index].folders.merge(looked.filter { !$0.value.isUnchecked }) { old, _ in
        old
      }

      let folders = controllerReviews[index].folders.filter { directories.contains($0.key) }

      controllerReviews[index].isLooking = false
      controllerReviews[index].resolvedReadDirectories = ResolvedFolders(folders).real
      controllerReviews[index].uncheckedFolders = ResolvedFolders(looked).unchecked
      controllerReviews[index].homeUnchecked = protected == nil

      if let protected { controllerReviews[index].protectedLocations = protected }

      pendingChanged()
    }
  }

  /// Answers a startup review. Allow once and Allow for this run admit the oldest waiting
  /// run alone. A trust choice saves the policy first, then admits every run the review holds,
  /// since the new policy covers each of them. Returns why nothing happened, for the user.
  @discardableResult
  public func decideReview(_ id: UInt64, _ choice: ControllerReviewChoice) async -> String? {
    guard let review = controllerReviews.first(where: { $0.id == id }) else {
      return "The review is no longer waiting."
    }

    switch choice {
    case .allowOnce, .allowForSession:
      guard let first = review.waiting.first else { return nil }

      // A run kept for this run alone is held to what the sheet's lookups found, so they land
      // first. So does a run with an input folder, whose grant either choice gives.
      if review.isLooking,
        choice == .allowForSession || Self.inputFolderScope(in: review.requested) != nil
      {
        await reviewLooks[id]?.value
      }

      guard let shown = controllerReviews.first(where: { $0.id == id }),
        shown.waiting.contains(where: { $0.connection == first.connection })
      else { return nil }

      removeFromReviews([first.connection])

      guard var waiting = waitingAdmissions.removeValue(forKey: first.connection) else {
        return nil
      }

      waiting.requested = Set(waiting.requested.map { $0.followingAsShown(shown.folders) })

      let asksOnly = sessions[first.connection]?.kind == .questionOnly
      let standing =
        choice == .allowOnce && !asksOnly
        ? waiting.requested.filter {
          $0.capabilityName != nil || $0.isInputFolder || $0.commandSet != nil || $0.isMenuBar
        }
        : waiting.requested

      admitRun(waiting, approval: choice == .allowOnce ? .once : .session, standing: standing)

    case .trustVersion, .trustVersionKeepingOlder, .trustIdentity:
      guard !review.isDirect else {
        return
          "A program that talks to the socket directly cannot be trusted. Nothing verifies the "
          + "code it runs, so only Allow Once and Allow for This Run are offered."
      }

      // A look under way says whether anything may be remembered.
      await reviewLooks[id]?.value

      guard let review = controllerReviews.first(where: { $0.id == id }) else {
        return "The review is no longer waiting."
      }

      if let unchecked = review.uncheckedNotice { return unchecked }

      let selector: ControllerSelector

      let isFile = review.identity.artifact == .file

      if choice == .trustIdentity {
        guard let fingerprint = review.identity.keyFingerprint else {
          return "This \(isFile ? "file" : "controller") is not signed, so only its version can "
            + "be trusted."
        }

        selector =
          isFile
          ? .fileIdentity(fileID: review.identity.controllerID, keyFingerprint: fingerprint)
          : .identity(controllerID: review.identity.controllerID, keyFingerprint: fingerprint)
      } else {
        selector =
          isFile
          ? .fileVersion(version: review.identity.version)
          : .version(controllerID: review.identity.controllerID, version: review.identity.version)
      }

      guard review.canRemember, let store = controllerSettings?.trust else {
        return review.notice ?? "uniterm cannot save the trust now."
      }

      let approved = Set(review.requested.map { $0.recordingFolders(review.folders) })
      let policy = ControllerPolicy(
        selector: selector, name: review.name, scopes: approved,
        approved: ISO8601DateFormatter().string(from: Date()),
        versionOf: choice == .trustIdentity ? nil : review.versionOf,
        externalScopes: review.external ? approved : [])
      let shown = review.folders
      let unreached = shown.compactMapValues(\.unreached)
      let external = review.external
      let extending = review.extendsExternal.contains(choice)
      // Only the approvals the review named go. A review that named none replaces nothing, so a
      // version trusted after another one asked cannot remove what its own prompt never showed.
      let named =
        choice == .trustVersion && selector.kindName == "version"
        ? Set(review.older.map(\.selector)) : []
      let replacing = !named.isEmpty

      var protected = ProtectedLocations.current

      if policy.scopes.contains(where: { $0.isInputFolder }) {
        let resolve = folderResolver
        let found = await looked(for: .review(id)) {
          await ProtectedLocations.current.looked(using: resolve)
        }

        // A run may have joined during the lookup, with an input folder that could not be checked.
        guard let looked = controllerReviews.first(where: { $0.id == id }) else {
          return "The review is no longer waiting."
        }

        if let unchecked = looked.uncheckedNotice { return unchecked }

        guard let found else {
          return "Your home folder could not be checked, so nothing was remembered. Try again."
        }

        protected = found
      }

      let judged = Set(
        controllerReviews.first { $0.id == id }?.waiting.map(\.connection) ?? [])

      let revision = trustRemovals

      // A replacement is a revoke of each older version, so its removal counts as one while it is
      // saved, and a run that a replaced approval admitted ends.
      if replacing {
        trustRemovals += 1
        trustRemovalsUnderWay += 1
      }

      let outcome = await Task.detached {
        [protected] () -> (String?, [ControllerSelector], Bool, Set<ControllerPermission>) in
        do {
          let change = try store.update { policies throws(ControllerTrustStoreError) in
            let result = Self.trusting(
              policy, replacing: named, extendingExternal: extending, in: policies,
              protected: protected, unreached: unreached)

            try Self.checkFolderCap(of: policy, before: policies, after: result)

            return result
          }

          let saved = change.after.last { $0.selector == policy.selector }
          let recorded = external ? saved?.externalScopes : saved?.scopes

          return (nil, change.removedSelectors, false, recorded ?? [])
        } catch ControllerTrustStoreError.refused(let text) {
          return (text, [], true, [])
        } catch {
          return ("uniterm could not save the trust: \(error)", [], false, [])
        }
      }.value

      if replacing {
        trustRemovalsUnderWay -= 1

        // A refused remember removed nothing, so the count goes back to where it was.
        if outcome.2 { trustRemovals -= 1 } else { trustRemovals += 1 }
      }

      if let saved = outcome.0 { return saved }

      for replaced in outcome.1 { endRuns(admittedBy: replaced) }

      // The review may have changed while the policy was saved. Only runs still in it start.
      guard let current = controllerReviews.first(where: { $0.id == id }) else { return nil }

      // A run that joined during the save, with a folder that could not be checked, keeps waiting.
      let connections = current.waiting.map(\.connection).filter {
        current.uncheckedNotice == nil || judged.contains($0)
      }

      removeFromReviews(connections)
      trustChanged()

      // A removal that overlapped the save may have taken the policy away again. The user still
      // approved these runs here, so they start for this run, under no policy.
      // The replacement's own two counts are not such a removal.
      let overlapped =
        trustRemovalsUnderWay > 0 || trustRemovals != revision + (replacing ? 2 : 0)
      let approval: ControllerApproval = overlapped ? .session : .remembered(selector)

      for connection in connections {
        guard var waiting = waitingAdmissions.removeValue(forKey: connection) else { continue }

        waiting.requested = Set(
          waiting.requested.map { $0.followingAsShown(shown, recorded: outcome.3) })

        admitRun(waiting, approval: approval, standing: waiting.requested)
      }

    case .deny:
      let connections = review.waiting.map(\.connection)

      removeFromReviews(connections)
      let artifact = connections.lazy.compactMap { self.waitingAdmissions[$0]?.artifact }.first

      let folder = Self.inputFolderScope(in: review.requested)

      permissionRequests.recordDenial(
        artifact.map { Self.startupKey($0, inputFolder: folder) }
          ?? Self.startupKey(review.identity, inputFolder: folder),
        subject: review.isDirect
          ? "\(review.name) (direct client)" : "\(review.name) (\(review.identity.controllerID))",
        title: review.isDirect ? "Act as this program" : "Start this version",
        folder: folder?.realFolder)

      for connection in connections {
        guard let waiting = waitingAdmissions.removeValue(forKey: connection) else { continue }

        let subject =
          waiting.artifact.isDirect
          ? "program"
          : waiting.artifact.identity.artifact == .file ? "script file" : "controller"

        waiting.artifact.remove()
        refuseController(
          waiting.connection,
          "You denied this \(subject). To be asked again, choose Ask Again in Window > Pending "
            + "Requests, then run it again.")
      }
    }

    return nil
  }

  /// Takes connections out of every review, and drops reviews left with none.
  private func removeFromReviews(_ connections: [UInt64]) {
    for index in controllerReviews.indices {
      controllerReviews[index].waiting.removeAll { connections.contains($0.connection) }
    }

    for review in controllerReviews where review.waiting.isEmpty {
      withdrawLooks(of: .review(review.id))
    }

    controllerReviews.removeAll { $0.waiting.isEmpty }

    for (id, look) in reviewLooks where !controllerReviews.contains(where: { $0.id == id }) {
      look.cancel()
      reviewLooks[id] = nil
    }

    pendingChanged()
  }

  /// Ends a run that waits for review: its connection closed, its peer changed, or the user
  /// revoked it. Its snapshot goes.
  func dropWaitingAdmission(_ id: UInt64, refusal: String? = nil) {
    guard let waiting = waitingAdmissions.removeValue(forKey: id) else { return }

    removeFromReviews([id])
    waiting.artifact.remove()

    if let refusal, !waiting.connection.isClosed {
      refuseController(waiting.connection, refusal)
    } else {
      refuseHeldCalls(of: waiting.connection, Self.heldCallsEndedText)
    }
  }
}

// MARK: Remembered trust

extension ScriptHost {
  /// The policy file as it is now. It is read off the main actor.
  public func rememberedTrust() async -> ControllerTrustState {
    guard let store = controllerSettings?.trust else {
      return ControllerTrustState(
        policies: [], writable: false, notice: "This uniterm remembers no controller trust.")
    }

    return await Task.detached { store.read() }.value
  }

  /// The approvals after the user trusts `policy`. Every readable entry for its selector folds into
  /// one, so no readable scope is dropped, and the new approval names the thing it is a version of.
  /// The entries for `replacing`, the selectors the prompt named, go too. An entry added after the
  /// prompt was built, or one the prompt never named, stays. A named entry that is already gone is
  /// simply absent.
  ///
  /// The scopes that cover runs started outside a tab are the union of what the folded entries
  /// and the new approval hold, and nothing else. A trust on a tab run's sheet adds its scopes to
  /// them only when its sheet said it would, which `extendingExternal` carries. So an external
  /// run never gains a scope that no sheet said covers it, whatever order the sheets are answered
  /// in.
  nonisolated static func trusting(
    _ policy: ControllerPolicy, replacing: Set<ControllerSelector>,
    extendingExternal: Bool = false, in policies: [ControllerPolicy],
    protected: ProtectedLocations = .current, unreached: [String: String] = [:]
  ) -> [ControllerPolicy] {
    let same = policies.filter { $0.selector == policy.selector }
    let scopes = same.reduce(into: Set<ControllerPermission>()) {
      $0 = PermissionContainment.merged($0, with: $1.scopes, protected: protected)
    }
    var external = same.reduce(into: Set<ControllerPermission>()) {
      $0 = PermissionContainment.merged($0, with: $1.externalScopes, protected: protected)
    }

    external = PermissionContainment.merged(
      external, with: policy.externalScopes, protected: protected, unreached: unreached)

    if extendingExternal && !external.isEmpty {
      external = PermissionContainment.merged(
        external, with: policy.scopes, protected: protected, unreached: unreached)
    }

    let kept = policies.filter { entry in
      entry.selector != policy.selector && !replacing.contains(entry.selector)
    }

    return kept + [
      ControllerPolicy(
        selector: policy.selector, name: policy.name,
        scopes: PermissionContainment.merged(
          scopes, with: policy.scopes, protected: protected, unreached: unreached),
        approved: policy.approved, versionOf: policy.versionOf, externalScopes: external)
    ]
  }

  /// Refuses a remembered approval that adds a folder and would hold more than the cap, counted
  /// after a folder that covers held ones has replaced them. A remember that adds none is never
  /// refused, so an approval that already holds more, such as through folders this build keeps
  /// unchanged, can still take another power. The text names the policy and says what the run
  /// still gets.
  nonisolated static func checkFolderCap(
    of policy: ControllerPolicy, before: [ControllerPolicy], after: [ControllerPolicy]
  ) throws(ControllerTrustStoreError) {
    func folders(_ policies: [ControllerPolicy]) -> Int {
      policies.filter { $0.selector == policy.selector }
        .reduce(into: Set<String>()) { $0.formUnion($1.inputFolders.map(\.folder)) }.count
    }

    let held = folders(after)

    guard held > InputFolder.maxRemembered, held > folders(before) else { return }

    throw .refused(
      "\"\(policy.name)\" already remembers \(InputFolder.maxRemembered) input folders, which is "
        + "the most one approval holds, so this folder was not remembered. Allow Once or Allow "
        + "for This Run still grants it for this run.")
  }

  /// Removes a remembered policy, then ends the authority of every live run it admitted, with the
  /// work those runs have waiting. Returns why it failed, for the user. A policy that cannot be
  /// removed leaves the runs as they were, so the window never shows a revoke that did not happen.
  /// Every entry for the selector that this build reads goes. An entry it cannot read stays.
  @discardableResult
  public func forgetPolicy(_ selector: ControllerSelector) async -> String? {
    guard let store = controllerSettings?.trust else {
      return "No trust is remembered."
    }

    trustRemovals += 1
    trustRemovalsUnderWay += 1

    defer {
      trustRemovalsUnderWay -= 1
      trustRemovals += 1
    }

    let outcome = await StoreWrite.run("uniterm could not remove the policy") {
      try store.update { $0.filter { $0.selector != selector } }
    }

    if let failure = outcome.failure { return failure }

    if let change = outcome.value { driverTrust.adopt(change.after, sequence: change.sequence) }

    endRuns(admittedBy: selector)
    trustChanged()

    return nil
  }

  /// Ends every live run a remembered approval admitted, with the work it has waiting.
  func endRuns(admittedBy selector: ControllerSelector) {
    let admitted = controllerRuns.values.filter { $0.approval == .remembered(selector) }

    revokeControllers(Set(admitted.map(\.connection)))

    for (pid, launch) in nativeLaunches where launch.approval == .remembered(selector) {
      nativeLaunches[pid] = nil
      endNativeLaunch(launch, pid: pid)
    }
  }

  /// What covers a launch when a live controller run may have uniterm start this program in a pane
  /// of a group it owns, without asking, and nil when it may not. The run's own standing approval must hold a host launch that covers the
  /// executable, the directory, and every environment key. A run allowed once has none, so its
  /// launches ask one at a time.
  ///
  /// Both folders are compared with every link resolved, so a link inside the approved folder
  /// that leads out of it is not covered. An approved folder that a link has taken the place of
  /// since the user was shown it covers nothing, unless the user approved a link. A folder that
  /// does not exist, or could not be checked, is not covered, so the user is asked. The run is
  /// checked again once the folders are looked up.
  public func coversLaunch(
    connection id: UInt64, executable: String, directory: String, environmentKeys: [String]
  ) async -> LaunchCover? {
    guard let run = liveRun(id) else { return nil }

    let folders = run.standing.flatMap { permission -> [String] in
      guard case .hostLaunch(let approved) = permission.kind else { return [] }

      return [approved.directory] + (approved.followed?.below.map { [$0] } ?? [])
    }

    let resolve = folderResolver
    let trace = linkResolver
    let answers = await looked(for: .connection(id)) {
      // The folder asked about is only compared by where it leads, so its links are not sought.
      async let held = FolderResolution.of(folders, using: trace)
      let asked = await resolve(directory)

      return await held.merging([directory: asked]) { traced, _ in traced }
    }
    let found = ResolvedFolders(answers)

    // The run may have ended, or its standing changed, while the folders were looked up.
    guard let current = liveRun(id), let folder = found.real[directory],
      let scope = try? HostLaunchScope(
        executable: executable, directory: folder, environmentKeys: environmentKeys)
    else { return nil }

    let standing = Set(
      current.standing.compactMap { permission -> ControllerPermission? in
        guard case .hostLaunch(let approved) = permission.kind else { return permission }

        if let hold = approved.followed,
          !FolderHold.holds(approved.directory, to: hold, found: answers, leavingOut: nil)
        {
          return nil
        }

        guard let folder = found.real[approved.directory],
          let scope = try? HostLaunchScope(
            executable: approved.executable, directory: folder,
            environmentKeys: approved.environmentKeys)
        else { return nil }

        return ControllerPermission(.hostLaunch(scope), edition: permission.edition)
      })

    guard PermissionContainment.uncovered([.hostLaunch(scope)], by: standing).isEmpty else {
      return nil
    }

    return LaunchCover(
      folder: folder,
      approval: current.standing.filter {
        if case .hostLaunch = $0.kind { true } else { false }
      })
  }

  /// Whether the approval that covered a launch still stands: the run is live, and it has lost none
  /// of the host launches it held then. It looks at nothing, so a caller asks without suspending.
  public func stillStands(_ cover: LaunchCover, connection id: UInt64) -> Bool {
    guard let run = liveRun(id) else { return false }

    return cover.approval.isSubset(of: run.standing)
  }

  /// What a connection may read and be told. A live controller run holds the directories of the
  /// path-reading powers that stand for it. Anything else holds none, so it sees no user's file.
  /// An Allow once answer does not stand, so a run that wants to read starts under a choice that
  /// lasts for the run.
  func readAccess(for id: UInt64) -> ReadAccess {
    let sent = sentContentRoot

    guard let run = liveRun(id) else { return ReadAccess(scope: nil, controllerSentRoot: sent) }

    let scope = Self.readScope(of: run.standing)

    // A directory that could not be checked before is looked up again.
    if let scope, Self.lookedUp(for: scope).contains(where: { readFolders[$0] == nil }) {
      refreshReadResolutions()
    }

    let declared = run.scopes.contains { permission in
      if case .pathRead = permission.kind { return true }

      return false
    }

    return ReadAccess(
      scope: scope, controllerSentRoot: sent, isDeclaredButNotGranted: scope == nil && declared,
      resolvedDirectories: scope.map(resolvedDirectories(of:)) ?? [:])
  }

  /// Where each directory of a run's scope leads, leaving out one the run may no longer follow
  /// there. Its real path is then nothing the run is told about.
  private func resolvedDirectories(of scope: ReadScope) -> [String: String] {
    resolvedReadDirectories.filter { directory, _ in
      guard scope.directories.contains(directory) else { return false }

      guard let hold = scope.followed[directory] else { return true }

      return FolderHold.holds(directory, to: hold, found: readFolders, leavingOut: .current)
    }
  }

  /// The folders a scope's directories are judged by: each one, and the approved folder above it.
  private static func lookedUp(for scope: ReadScope) -> [String] {
    scope.directories + scope.followed.values.compactMap(\.below)
  }

  /// The folder of the input file that a live run's grant holds, or nil when it holds none. Both
  /// Allow Once and Allow for This Run put it there, and only for the run. The grant ends when the
  /// run is revoked or its connection closes, and nothing stores it. It grants no path read.
  public func inputFolderGrant(connection id: UInt64) -> String? {
    guard let run = liveRun(id) else { return nil }

    return Self.inputFolderScope(in: run.standing)?.realFolder
  }

  /// The input file's folder of a live run, with its volume's rule, or nil when the run holds none.
  /// The grant has the same life as `inputFolderGrant`. A command that names a base folder for
  /// slide images reads it at each use.
  public func inputFolderScope(connection id: UInt64) -> InputFolderScope? {
    guard let run = liveRun(id) else { return nil }

    return Self.inputFolderScope(in: run.standing)
  }

  /// Looks up where every read-scope directory a live run holds leads, and drops what no run needs.
  /// A reply that comes before the answer arrives compares the directories as written, which hides
  /// paths and never shows extra ones.
  func refreshReadResolutions() {
    let wanted = Set(
      controllerRuns.values.flatMap {
        Self.readScope(of: $0.standing).map(Self.lookedUp(for:)) ?? []
      })

    readFolders = readFolders.filter { wanted.contains($0.key) }

    for (directory, look) in readLooks where !wanted.contains(directory) {
      look.cancel()
      readLooks[directory] = nil
    }

    let resolve = linkResolver

    for directory in wanted
    where readFolders[directory] == nil && readLooks[directory] == nil {
      readLooks[directory] = Task { @MainActor [weak self] in
        let found = await resolve(directory)

        guard let self, !Task.isCancelled else { return }

        readLooks[directory] = nil

        guard !found.isUnchecked else { return }

        readFolders[directory] = found
      }
    }
  }

  /// The directories every path-reading power in `standing` covers together, or nil when none
  /// stands.
  static func readScope(of standing: Set<ControllerPermission>) -> ReadScope? {
    let scopes = standing.compactMap { permission -> ReadScope? in
      guard case .pathRead(let scope) = permission.kind else { return nil }

      return scope
    }

    guard let first = scopes.first else { return nil }

    return scopes.dropFirst().reduce(first) { $0.union($1) }
  }

  /// Who the connection's live run is, as uniterm verified it, and the name the run gave itself. It
  /// is nil for a connection with no run, for a program that talks to the socket directly, and for a
  /// run that ended or was revoked. A direct client's identity is a claim about an executable, never
  /// a verified controller, so it never stands for a selector.
  public func verifiedRun(of id: UInt64) -> (identity: ControllerIdentity, name: String)? {
    guard let run = liveRun(id), !run.isDirectClient else { return nil }

    return (run.identity, run.name)
  }

  /// What a connection's live run says it is, for a display that must not call a claim verified.
  /// Unlike `verifiedRun`, it also answers for a program that talks to the socket directly, and
  /// says so. Nil for a connection with no run, and for a run that ended or was revoked. Asking
  /// changes nothing.
  public func runSummary(of id: UInt64) -> (
    identity: ControllerIdentity, name: String, isDirectClient: Bool
  )? {
    guard let run = liveRun(id) else { return nil }

    return (run.identity, run.name, run.isDirectClient)
  }

  /// The run a connection is bound to, while its authority holds.
  func liveRun(_ id: UInt64) -> ControllerRun? {
    guard let run = controllerRuns[id], !isRevoked(id),
      let connection = listener.findConnection(id), !connection.isClosed,
      connection.peerGenerationHolds, run.generation == connection.peer.token?.pidVersion
    else { return nil }

    return run
  }

  func trustChanged() {
    changes.notify()
  }

  func pendingChanged() {
    onPendingRequestsChanged?()
    onPendingRequestsActiveChanged?(hasPendingWork)
    changes.notify()
  }

  /// True while anything waits for the user: a startup review or a permission question.
  public var hasPendingWork: Bool {
    !controllerReviews.isEmpty || !undeclaredReviews.isEmpty || permissionRequests.isWaiting
  }
}

// MARK: Powers at the call boundary

extension ScriptHost {
  /// The power a call uses, or nil for a call that needs none, such as posting status.
  static func power(for call: ScriptCall) -> ControllerPermission? {
    switch call.kind.power {
    case nil: return nil
    case .clipboardRead: return .clipboardRead
    case .clipboardWrite: return .clipboardWrite
    case .paneControl: return .paneControl
    case .paneZoom: return .paneZoom
    case .windowOpen: return .windowOpen
    case .windowPlacement: return .windowPlacement
    case .menuBar: return .menuBar
    case .askUser: return .askUser
    case .controllerCommands: return nil
    case .pathRead: return nil
    }
  }

  /// Checks a call's power against the live grant. `once` holds the powers an Allow once answer
  /// granted for this operation alone.
  ///
  /// A controller run may use only what it declared, and without asking only what stands. An
  /// ordinary script's pane calls follow the pane rules alone, and its clipboard calls need the
  /// user's answer each time, unless the user allowed them for the connection.
  func checkPower(
    _ call: ScriptCall, on connection: ScriptConnection, once: Set<ControllerPermission> = []
  ) -> PowerCheck {
    if controllerAdmissions.contains(connection.id) || waitingAdmissions[connection.id] != nil
      || waitingUndeclared[connection.id] != nil
    {
      let subject = sessions[connection.id]?.kind == .controllerRun ? "controller" : "script"

      return .refused(.failure(.refused, "uniterm has not admitted this \(subject) yet."))
    }

    if call.kind.power == .controllerCommands { return commandPowerCheck(call, on: connection) }

    let power = Self.power(for: call)

    let fileOnly =
      power == .paneZoom || power == .windowOpen || power == .windowPlacement || power == .menuBar

    guard let run = controllerRuns[connection.id] else {
      if power == .menuBar {
        return .refused(
          .failure(
            .refused,
            "Only an approved script file that declares :menu-bar can use the menu bar. Declare "
              + "{:kind :menu-bar} in its (declare-permissions ...) form."))
      }

      if fileOnly, let power {
        return .refused(
          .failure(.refused, "Only an approved script file can use \(power.kindName)."))
      }

      guard let power, power != .paneControl, power != .askUser else { return .allowed }

      if once.contains(power) || clipboardGrants[connection.id]?.contains(power) == true {
        return .allowed
      }

      return .needsApproval(power)
    }

    guard run.generation == connection.peer.token?.pidVersion, connection.peerGenerationHolds
    else {
      return .refused(.failure(.refused, "This controller run has ended."))
    }

    guard let power else { return .allowed }

    guard !fileOnly || (run.identity.artifact == .file && !run.isDirectClient),
      run.scopes.holdsGrant(power)
    else {
      let isFile = run.identity.artifact == .file && !run.isDirectClient

      if power == .menuBar, !isFile {
        return .refused(
          .failure(
            .refused,
            "This \(run.isDirectClient ? "program" : "controller") cannot use the menu bar yet. "
              + "Only a script file can."))
      }
      let subject = run.isDirectClient ? "program" : isFile ? "script" : "controller"
      let place =
        run.isDirectClient
        ? "its declaration" : isFile ? "its (declare-permissions ...) form" : "its controller.json"

      return .refused(
        .failure(
          .refused,
          "This \(subject) did not declare \(power.kindName) in \(place), so it "
            + "cannot \(Self.verb(for: power))."))
    }

    guard once.holdsGrant(power) || run.standing.holdsGrant(power) else {
      return .needsApproval(power)
    }

    return checkExtraPower(call, on: connection, run: run, once: once)
  }

  /// Checks the power to declare commands. A run holds it when it declared a command-declaring
  /// permission and the review gave it, whichever kind declares. It is never asked about on use,
  /// since the review that admitted the run was the question.
  private func commandPowerCheck(_ call: ScriptCall, on connection: ScriptConnection) -> PowerCheck
  {
    guard let run = controllerRuns[connection.id] else {
      return .refused(
        .failure(
          .refused,
          "Only a script file that declares controller-commands, and that you approved, can read "
            + "command events."))
    }

    guard run.generation == connection.peer.token?.pidVersion, connection.peerGenerationHolds
    else {
      return .refused(.failure(.refused, "This controller run has ended."))
    }

    guard CommandDeclarers.current.holdsPower(run.scopes) else {
      return .refused(
        .failure(
          .refused,
          "This script did not declare controller-commands in its (declare-permissions ...) form, "
            + "so it cannot read command events."))
    }

    guard CommandDeclarers.current.holdsPower(run.standing) else {
      return .refused(.failure(.refused, Self.commandPowerEndedText))
    }

    return .allowed
  }

  /// The power a command or layout needs beyond control of panes, such as a browser's. A power the
  /// run declared and does not yet hold is asked about, as pane control is. A power it never
  /// declared passes through, and the window refuses the call with a structured error, since the
  /// run holds nothing that names the power.
  private func checkExtraPower(
    _ call: ScriptCall, on connection: ScriptConnection, run: ControllerRun,
    once: Set<ControllerPermission>
  ) -> PowerCheck {
    guard let caller = caller(for: connection),
      let extra = windows?.extraPower(for: call, caller: caller), run.scopes.contains(extra)
    else { return .allowed }

    return once.contains(extra) || run.standing.contains(extra) ? .allowed : .needsApproval(extra)
  }

  /// The permissions a live run holds for a command or layout now: the ones that stand, and the
  /// ones the user allowed once for this call. A script that is not a controller run holds none.
  func heldPowers(
    for id: UInt64, once: Set<ControllerPermission>
  ) -> Set<ControllerPermission> {
    guard let run = liveRun(id) else { return [] }

    return run.standing.union(once.intersection(run.scopes))
  }

  /// Checks a call's powers and runs it, asks the user, or refuses it. Each answer of Allow once
  /// comes back here with the power added, so a call that needs two powers asks about each in
  /// turn and runs only when every one holds.
  func routeRequest(
    _ call: ScriptCall, id: UInt32, on connection: ScriptConnection,
    once: Set<ControllerPermission>
  ) {
    guard !connection.isClosed else { return }

    switch checkPower(call, on: connection, once: once) {
    case .allowed:
      dispatch(call, id: id, on: connection, once: once)

    case .refused(let result):
      connection.reply(id: id, result: result)

    case .needsApproval(let power):
      askForOperation(call, id: id, on: connection, power: power, once: once)
    }
  }

  private static func verb(for power: ControllerPermission) -> String {
    switch power.kind {
    case .paneControl: return "act on panes"
    case .paneZoom: return "hide other panes"
    case .windowOpen: return "open a window"
    case .windowPlacement: return "move the source window"
    case .menuBar: return "show a menu bar icon"
    case .askUser: return "ask you questions"
    case .clipboardRead: return "read the clipboard"
    default: return "replace the clipboard"
    }
  }

  /// Puts an operation that needs the user's answer in the Pending Requests panel. The call is
  /// answered when the user answers: Allow once runs this call alone, Allow for This Run or Allow
  /// for This Connection also keeps the power for the run or the connection, and Deny refuses it.
  func askForOperation(
    _ call: ScriptCall, id: UInt32, on connection: ScriptConnection, power: ControllerPermission,
    once: Set<ControllerPermission> = []
  ) {
    let key = PermissionRequests.Key(requester: .connection(connection.id), power: power.kindName)
    let run = controllerRuns[connection.id]
    let isRun = run != nil || sessions[connection.id]?.kind.lastsOneRun == true
    let subject = controllerName(connection.id) ?? "a script"

    var detail = "\(subject) asks to \(power.displayText.lowercased())."

    if case .writeClipboard(let text) = call {
      detail +=
        " It would write: \u{201C}\(StatusText.bounded(text, maximumBytes: 160))\u{201D}"
    }

    detail +=
      isRun
      ? " Allow for This Run lets this run do it again without asking, until it ends."
      : " Allow for This Connection lets this program do it again without asking, until it "
        + "disconnects."

    let outcome = permissionRequests.ask(
      key, deniedAs: denialKey(for: connection, run: run, power: power), subject: subject,
      pid: connection.peer.pid, title: power.displayText, detail: detail,
      sessionTitle: isRun ? "Allow for This Run" : "Allow for This Connection"
    ) { [weak self, weak connection] answer in
      guard let self, let connection else { return }

      switch answer {
      case .deny:
        connection.reply(id: id, result: .failure(.refused, "You denied this request."))

      case .withdrawn:
        connection.reply(
          id: id,
          result: .failure(
            .refused,
            "The request ended before you answered it, since this program lost the authority it "
              + "asked under."))

      case .allowOnce:
        routeRequest(call, id: id, on: connection, once: once.union([power]))

      case .allowForSession:
        grantStanding(power, to: connection.id)
        routeRequest(call, id: id, on: connection, once: once)
      }
    }

    switch outcome {
    case .waiting:
      pendingChanged()

    case .denied:
      connection.reply(
        id: id,
        result: .failure(
          .refused,
          "You denied this earlier. To be asked again, choose Ask Again in Window > Pending "
            + "Requests."))

    case .busy:
      connection.reply(
        id: id,
        result: .failure(
          .busy, "Too many of this program's requests wait for the user. Try again later."))
    }
  }

  /// What a denial of a connection's request is kept under, so that the program cannot ask
  /// again by reconnecting. A controller run's denial covers its verified version, as a denied
  /// startup review does. An ordinary script names nothing a reconnect could not, so its denial
  /// covers the scripts acting for its pane. Nil keeps the denial under the connection.
  private func denialKey(
    for connection: ScriptConnection, run: ControllerRun?, power: ControllerPermission
  ) -> PermissionRequests.Key? {
    if let client = directClients[connection.id] {
      return PermissionRequests.Key(
        requester: .directClient(code: client.code, name: client.name), power: power.kindName)
    }

    if let run {
      return PermissionRequests.Key(
        requester: .controllerVersion(
          controllerID: run.identity.controllerID, version: run.identity.version),
        power: power.kindName)
    }

    guard let caller = caller(for: connection), let window = caller.window,
      let pane = caller.pane
    else { return nil }

    return PermissionRequests.Key(
      requester: .paneScripts(window: window, pane: pane.rawValue),
      power: power.kindName)
  }

  /// Keeps a power the user allowed for the session.
  private func grantStanding(_ power: ControllerPermission, to id: UInt64) {
    if let run = controllerRuns[id] {
      if power.isMenuBar, let declared = run.scopes.first(where: \.isMenuBar) {
        controllerRuns[id]?.standing.insert(declared)
        registerCommands(for: controllerRuns[id] ?? run)
      } else {
        controllerRuns[id]?.standing.insert(power)
      }

      controllersChanged()
    } else if !(listener.findConnection(id)?.isClosed ?? true) {
      clipboardGrants[id, default: []].insert(power)
    }
  }

  /// Reads or writes the clipboard. This is the access boundary: the live grant is checked here,
  /// with nothing suspended before the clipboard is touched. A read waits off the main actor for
  /// the text, so the grant is checked again before any text goes to the program.
  func performClipboard(
    _ call: ScriptCall, on connection: ScriptConnection, once: Set<ControllerPermission>
  ) async -> ScriptResult {
    if let refusal = clipboardRefusal(call, on: connection, once: once) { return refusal }

    guard let clipboard else {
      return .failure(.refused, "uniterm has no clipboard to offer.")
    }

    switch call {
    case .readClipboard:
      let text = await clipboard.readText()

      if let refusal = clipboardRefusal(call, on: connection, once: once) { return refusal }

      guard let text else { return .ok(Data([0])) }

      let bytes = Data(text.utf8)

      guard bytes.count <= ScriptProtocol.maxClipboardBytes else {
        return .failure(
          .failed,
          "The clipboard holds \(bytes.count) bytes of text, more than the "
            + "\(ScriptProtocol.maxClipboardBytes) a script may read.")
      }

      return .ok(Data([1]) + bytes)

    case .writeClipboard(let text):
      clipboard.writeText(text)

      return .ok(Data())

    default:
      return .failure(.failed, "the call does not use the clipboard")
    }
  }

  /// Why a clipboard call may not touch the clipboard now, or nil when it may.
  private func clipboardRefusal(
    _ call: ScriptCall, on connection: ScriptConnection, once: Set<ControllerPermission>
  ) -> ScriptResult? {
    if connection.isClosed { return .failure(.refused, "The program has gone.") }

    if let refusal = authorize(connection) { return refusal }

    switch checkPower(call, on: connection, once: once) {
    case .allowed: return nil
    case .refused(let result): return result
    case .needsApproval: return .failure(.refused, "The permission for this request has ended.")
    }
  }
}
