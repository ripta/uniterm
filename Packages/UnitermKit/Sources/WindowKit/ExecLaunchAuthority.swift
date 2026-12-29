import AppletKit
import ControllerPackage
import Foundation
import PaneModel
import ScriptHost

/// Who may start which exec driver in which pane. It is execution authority, a power of its own:
/// pane control, ownership, and a helper's runtime capabilities never imply it.
///
/// A launch the user asks for with Run is either covered by a grant the user made, or waits in the
/// Pending Requests panel. There the user allows it once, allows its program in its pane, or denies
/// it. Only the panel's buttons decide a request. No script call and no driver command reaches
/// this type, so a program can neither approve its own request nor ask for a launch.
///
/// Grants live for this launch of uniterm only.
@MainActor
public final class ExecLaunchAuthority {
  /// The pane a launch runs in. A pane ID is retired when the pane closes, so a grant for it can
  /// never cover a later pane.
  public struct Target: Hashable, Sendable {
    public let window: UInt64
    public let pane: NodeID
  }

  /// One launch waiting for the user. It binds the exact inputs it shows. A launch of a verified
  /// package carries the review of what uniterm verified and what the package declares, so the
  /// user answers both in one prompt. Such a request is answered once and never grants anything
  /// beyond its launch.
  public struct Request: Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let target: Target
    public let paneTitle: String
    public let launch: ExecLaunch
    public let review: DriverPackageReview?
  }

  /// What the user allowed for a pane's driver, apart from its arguments and values. A launch is
  /// covered when its program and directory are the grant's, its environment keys are among the
  /// grant's, and it runs in the grant's pane. Its arguments and its values may differ.
  public struct Grant: Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let target: Target
    public let paneTitle: String
    public let executable: String
    public let directory: String
    public let environmentKeys: Set<String>

    public func covers(_ launch: ExecLaunch, in target: Target) -> Bool {
      guard let program = launch.declaration.executable else { return false }

      return target == self.target && program == executable
        && launch.directory == directory
        && Set(launch.declaration.environmentKeys).isSubset(of: environmentKeys)
    }
  }

  public enum Decision: Sendable, Equatable {
    /// This launch, with these exact inputs, once.
    case allowOnce

    /// This launch now, and later launches its grant covers.
    case allowInPane

    case deny

    /// This launch once, and the declared powers remembered for this exact verified version. Only a
    /// verified driver package's request offers it. The launch itself is never remembered.
    case trustVersion

    /// This launch once, and the declared powers remembered for the package's signing key and ID.
    /// Only a signed driver package's request offers it.
    case trustIdentity
  }

  /// The most requests that wait at once. A pane holds at most one, so a repeated Run replaces its
  /// own request and never adds to the list.
  public static let maxRequests = 32

  public private(set) var requests: [Request] = []
  public private(set) var grants: [Grant] = []

  private var answers: [UInt64: @MainActor (Decision, String?) -> Void] = [:]
  private var lastID: UInt64 = 0

  /// Runs when a request or a grant appears or goes away.
  public var onChange: (() -> Void)?

  /// Runs after every change with true while any request waits, so the pending-permissions slot
  /// shows.
  public var onActiveChanged: ((Bool) -> Void)?

  private func changed() {
    onChange?()
    onActiveChanged?(!requests.isEmpty)
  }

  public init() {}

  /// The grant that covers the launch, if any.
  public func grant(covering launch: ExecLaunch, in target: Target) -> Grant? {
    grants.first { $0.covers(launch, in: target) }
  }

  /// Puts a launch before the user. `answer` runs once, with the user's decision, or with deny
  /// when the request is replaced or its pane closes. A script driver package that has no bound
  /// interpreter also gets the absolute path the user typed. Returns nil when the list is full,
  /// and nothing waits.
  @discardableResult
  public func request(
    _ launch: ExecLaunch, in target: Target, paneTitle: String,
    review: DriverPackageReview? = nil,
    answer: @escaping @MainActor (Decision, String?) -> Void
  ) -> UInt64? {
    withdraw(target: target)

    guard requests.count < Self.maxRequests else { return nil }

    lastID += 1

    requests.append(
      Request(
        id: lastID, target: target, paneTitle: paneTitle, launch: launch, review: review))
    answers[lastID] = answer
    changed()

    return lastID
  }

  /// The user's answer, from the Pending Requests panel. `interpreter` is the path the user typed
  /// for a script driver package that has none bound. An answer that allows the launch with no
  /// plain absolute path for such a package is ignored. A path for a package whose interpreter is
  /// already bound is dropped, so a bound path cannot be swapped through the authority.
  public func decide(_ id: UInt64, _ decision: Decision, interpreter: String? = nil) {
    guard let index = requests.firstIndex(where: { $0.id == id }) else { return }

    var picked: String?

    if let review = requests[index].review?.interpreter, review.bound == nil, decision != .deny {
      guard let interpreter, InterpreterEntry.isPath(interpreter) else { return }

      picked = interpreter
    }

    // A package launch offers Allow Once and Deny only. A grant for it would let later launches
    // of the pane skip the one prompt that shows their arguments.
    if decision == .allowInPane, requests[index].review != nil { return }

    switch decision {
    case .trustVersion where requests[index].review?.offers.contains(.version) != true,
      .trustIdentity where requests[index].review?.offers.contains(.identity) != true:
      return

    default:
      break
    }

    let request = requests.remove(at: index)
    let answer = answers.removeValue(forKey: id)

    if decision == .allowInPane, let executable = request.launch.declaration.executable {
      lastID += 1

      grants.removeAll { $0.target == request.target }
      grants.append(
        Grant(
          id: lastID, target: request.target, paneTitle: request.paneTitle,
          executable: executable, directory: request.launch.directory,
          environmentKeys: Set(request.launch.declaration.environmentKeys)))
    }

    changed()
    answer?(decision, picked)
  }

  public func revokeGrant(_ id: UInt64) {
    let before = grants.count

    grants.removeAll { $0.id == id }

    if grants.count != before { changed() }
  }

  /// Withdraws a pane's waiting request, which is answered deny.
  public func withdraw(target: Target) {
    let withdrawn = requests.filter { $0.target == target }

    guard !withdrawn.isEmpty else { return }

    requests.removeAll { $0.target == target }
    changed()

    for request in withdrawn {
      answers.removeValue(forKey: request.id)?(.deny, nil)
    }
  }

  /// A pane closed. Its request and its grant end.
  public func paneClosed(_ target: Target) {
    let hadGrant = grants.contains { $0.target == target }

    grants.removeAll { $0.target == target }
    withdraw(target: target)

    if hadGrant { changed() }
  }

  /// A window closed. Every request and grant for its panes ends.
  public func windowClosed(_ window: UInt64) {
    for target in Set(
      (requests.map(\.target) + grants.map(\.target)).filter { $0.window == window })
    {
      paneClosed(target)
    }
  }
}

/// What a user reads before a verified driver package starts: who uniterm verified, what it
/// verified, and the powers the package declares. It is built from the verified descriptor, never
/// from the pane's declaration, so the text names what the copy holds.
public struct DriverPackageReview: Equatable, Sendable {
  public let name: String
  public let id: String

  /// The version digest as lowercase hex.
  public let version: String

  /// The signing key's fingerprint, or nil for an unsigned package.
  public let keyFingerprint: String?

  /// The folder uniterm read the package from, with every link resolved.
  public let source: String

  /// The entry's path inside the package.
  public let entry: String

  /// What each declared power lets the driver ask for, in the order the review lists them.
  public let powers: [String]

  /// The folder the driver starts in, as it was written, when the package declares it as its read
  /// scope.
  public let startFolder: String?

  /// Where that folder leads, when it is not as written. The driver's working directory is this
  /// path.
  var startFolderTarget: String?

  /// What the prompt says of the links on the declared folders' paths.
  var folderNotes: LinkedFolderNotes?

  /// The declared powers a remembered approval already covers, in the order the review lists them.
  /// A use of one asks nothing.
  public let held: [String]

  /// The remembered choices the prompt offers. Empty for a package with nothing left to approve.
  public let offers: [DriverTrustChoice]

  /// Why the store grants nothing, when it does not.
  public let trustNotice: String?

  /// What the descriptor fixes of a script driver's command line, and where its interpreter stands.
  /// Nil for a native entry.
  public let interpreter: InterpreterReview?

  public init(
    name: String, id: String, version: String, keyFingerprint: String?, source: String,
    entry: String, powers: [String], startFolder: String?, held: [String] = [],
    offers: [DriverTrustChoice] = [], trustNotice: String? = nil,
    interpreter: InterpreterReview? = nil
  ) {
    self.interpreter = interpreter
    self.held = held
    self.offers = offers
    self.trustNotice = trustNotice
    self.name = name
    self.id = id
    self.version = version
    self.keyFingerprint = keyFingerprint
    self.source = source
    self.entry = entry
    self.powers = powers
    self.startFolder = startFolder
  }
}

/// What a script driver package fixes of its command line, and the interpreter the user bound to
/// it. The user chooses the interpreter's path, and a descriptor may only suggest one.
public struct InterpreterReview: Equatable, Sendable {
  /// The interpreter's command, such as `python3`.
  public let command: String

  /// The flags the descriptor fixes between the interpreter and the script.
  public let flags: [String]

  /// The absolute path the user bound earlier. Nil on a first launch, when the user picks one.
  public let bound: String?

  /// The descriptor's suggested path, which pre-fills the field.
  public let suggested: String?

  /// False when a pick cannot be saved, so it applies to this run only.
  public let keeps: Bool

  /// Why the binding store is not used in full, for the user.
  public let notice: String?

  public init(
    command: String, flags: [String], bound: String?, suggested: String?, keeps: Bool,
    notice: String?
  ) {
    self.command = command
    self.flags = flags
    self.bound = bound
    self.suggested = suggested
    self.keeps = keeps
    self.notice = notice
  }

  /// True when the user must pick the interpreter before the launch.
  public var needsPick: Bool { bound == nil }
}
