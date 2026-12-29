import ControllerPackage
import ControllerTrust
import Foundation
import SourceAccess

/// Which remembered choice a user made for a verified driver package.
public enum DriverTrustChoice: Sendable, Equatable {
  /// The exact verified bytes.
  case version

  /// A signing key with the driver's ID, across every version that key signs.
  case identity
}

/// What the remembered approvals say of a driver package's declared powers, read when the launch
/// was prepared.
public struct DriverTrustLookup: Sendable, Equatable {
  /// The declared powers a remembered approval already covers.
  public var held: Set<ControllerPermission>

  /// The declared powers no remembered approval covers. This is the difference a newer version or
  /// another folder adds, and the only part a trust choice has left to approve.
  public var uncovered: [ControllerPermission]

  /// The choices the launch prompt may offer. Empty when nothing is left to approve, when the
  /// store cannot be written, or when the driver has no verified identity.
  public var offers: [DriverTrustChoice]

  /// Why the store grants nothing, for the user. Nil when it was read.
  public var notice: String?

  /// Why an approval that holds a declared folder as written asks again, in a stable order.
  public var askedAgain: [FolderAskedAgain] = []

  /// What was looked up of the declared folders and of the approved ones that bear on them.
  public var found: [String: FolderResolution] = [:]

  public static let none = DriverTrustLookup(held: [], uncovered: [], offers: [], notice: nil)
}

/// What the remembered approvals of a driver say of some powers, once the folders they name are
/// looked up.
public struct DriverCoverage: Sendable {
  public let held: Set<ControllerPermission>
  public let uncovered: [ControllerPermission]
  public let askedAgain: [FolderAskedAgain]

  /// The held powers as a run holds them, each folder with what it is held to.
  public let grant: Set<ControllerPermission>
}

/// The remembered approvals of verified driver packages, as the windows use them.
///
/// The store is read when a launch is prepared, and the driver entries are kept here as the live
/// policy. Every write and every revoke that this process makes updates them at once, so a check at
/// the effect reads the policy as it stands now and never the one the launch prompt showed. A
/// change made by another uniterm process is read at the next lookup or launch in this process,
/// and a removal it made ends live use then.
///
/// A driver without a verified identity never reaches this type, so it is never offered an
/// approval and never holds one.
@MainActor
public final class DriverTrust {
  public typealias Read = (state: ControllerTrustState, sequence: UInt64)
  public typealias Reader = @Sendable (ControllerTrustStore) -> Read

  public let changes = ChangeObservers()

  private let store: ControllerTrustStore?
  private let reader: Reader
  private var policies: [ControllerPolicy] = []

  /// The store sequence of the state `policies` holds. A read or a write finishes off the main
  /// actor and adopts later, so results can arrive in any order. A result older than this is
  /// dropped, so a stale read or an earlier write never undoes a newer one.
  private var adopted: UInt64 = 0

  /// `reader` reads the store off the main actor. Tests pass one that waits, to put a write between
  /// a lookup's read and its adoption.
  public init(store: ControllerTrustStore?, reader: @escaping Reader = { $0.readSequenced() }) {
    self.store = store
    self.reader = reader
  }

  /// The identity uniterm gives a verified driver package.
  public nonisolated static func identity(
    id: String, version: String, keyFingerprint: String?
  ) -> ControllerIdentity {
    ControllerIdentity(
      controllerID: id, version: version, keyFingerprint: keyFingerprint, artifact: .driver)
  }

  /// Reads the store off the main actor, makes its driver entries the live policy, and says which
  /// of `declared` they cover. `found` holds what the caller looked up of the declared folders,
  /// with their links. The approved folders that bear on them are looked up with `trace`, and the
  /// home folder with `resolve`.
  public func lookUp(
    declared: Set<ControllerPermission>, for identity: ControllerIdentity,
    found: [String: FolderResolution], trace: @escaping FolderResolving,
    resolve: @escaping FolderResolving
  ) async -> DriverTrustLookup {
    guard let store else {
      return DriverTrustLookup(
        held: [], uncovered: declared.sorted(), offers: [],
        notice: "This uniterm remembers no driver trust.")
    }

    let read = reader
    let (state, sequence) = await Task.detached { read(store) }.value

    adoptRead(state.policies, sequence: sequence)

    var looked = found
    let more = foldersToLook(for: declared, identity).subtracting(looked.keys)

    looked.merge(await FolderResolution.of(more, using: trace)) { first, _ in first }

    let places = await places(for: declared, identity, using: resolve)
    let coverage = coverage(of: declared, for: identity, found: looked, places: places)

    var offers: [DriverTrustChoice] = []

    if state.writable, !coverage.uncovered.isEmpty {
      offers.append(.version)

      if identity.keyFingerprint != nil { offers.append(.identity) }
    }

    var lookup = DriverTrustLookup(
      held: coverage.held, uncovered: coverage.uncovered, offers: offers, notice: state.notice)

    lookup.askedAgain = coverage.askedAgain
    lookup.found = looked

    return lookup
  }

  /// The approved folders to look up, beyond the asked ones, to judge `requested`.
  public func foldersToLook(
    for requested: Set<ControllerPermission>, _ identity: ControllerIdentity
  ) -> Set<String> {
    FolderCoverage.folders(of: requested, approvedBy: approved(identity), drivers: true)
  }

  /// The protected places to judge `requested` by, with the home folder's links resolved, or nil
  /// when home could not be checked. It is looked up only when an approved folder may bear.
  public func places(
    for requested: Set<ControllerPermission>, _ identity: ControllerIdentity,
    using resolve: @escaping FolderResolving
  ) async -> ProtectedLocations? {
    let kinds = Set(requested.filter { !$0.linkedFolders.isEmpty }.map(\.kindName))

    guard approved(identity).contains(where: { kinds.contains($0.kindName) }) else {
      return .current
    }

    return await ProtectedLocations.current.looked(using: resolve)
  }

  /// What the live policy says of `requested`, by what was found of its folders and of the approved
  /// ones. It reads no disk, so it is judged against the policy as it stands at the call.
  public func coverage(
    of requested: Set<ControllerPermission>, for identity: ControllerIdentity,
    found: [String: FolderResolution], places: ProtectedLocations?
  ) -> DriverCoverage {
    let approved = approved(identity)
    let folders = FolderCoverage.of(
      requested, approvedBy: approved, found: found, places: places, drivers: true)
    let written = PermissionContainment.uncovered(
      requested, by: approved, protected: places ?? .current
    )
    .filter { !folders.reachedByRealPath.contains($0) }
    let uncovered = Set(written).union(folders.uncovered)

    return DriverCoverage(
      held: requested.subtracting(uncovered), uncovered: uncovered.sorted(),
      askedAgain: folders.reasons.sorted(), grant: folders.grant)
  }

  private func approved(_ identity: ControllerIdentity) -> Set<ControllerPermission> {
    matching(identity).reduce(into: Set<ControllerPermission>()) { $0.formUnion($1.scopes) }
  }

  /// The declared powers a remembered approval covers now, by how their folders are written. It
  /// reads no disk, so a use of a power that names no folder can ask it at the effect.
  public func held(
    among declared: Set<ControllerPermission>, for identity: ControllerIdentity
  ) -> Set<ControllerPermission> {
    declared.subtracting(Self.uncovered(declared, in: matching(identity)))
  }

  /// Remembers `powers` for the identity, as a version or as an identity. Returns why it could not,
  /// for the user. `unreached` says, by folder, where the lookup behind `powers` stopped, so what
  /// an earlier approval records at or below there is kept.
  @discardableResult
  public func remember(
    _ choice: DriverTrustChoice, identity: ControllerIdentity, name: String,
    powers: Set<ControllerPermission>, unreached: [String: String] = [:]
  ) async -> String? {
    guard let store else { return "uniterm cannot save the trust now." }

    let selector: ControllerSelector

    switch choice {
    case .version:
      selector = .driverVersion(driverID: identity.controllerID, version: identity.version)

    case .identity:
      guard let fingerprint = identity.keyFingerprint else {
        return "This driver is not signed, so only its version can be trusted."
      }

      selector = .driverIdentity(driverID: identity.controllerID, keyFingerprint: fingerprint)
    }

    let policy = ControllerPolicy(
      selector: selector, name: name, scopes: powers,
      approved: ISO8601DateFormatter().string(from: Date()),
      versionOf: choice == .version ? identity.controllerID : nil)

    let outcome = await StoreWrite.run("uniterm could not save the trust") {
      try store.update { policies throws(ControllerTrustStoreError) in
        ScriptHost.trusting(policy, replacing: [], in: policies, unreached: unreached)
      }
    }

    if let failure = outcome.failure { return failure }

    if let change = outcome.value { adopt(change.after, sequence: change.sequence) }

    return nil
  }

  /// Takes the policies a write left as the live ones, and tells the observers. A removal calls it
  /// before anything else runs, so no use of a power sees the approval after the revoke. A write
  /// numbered at or below the last adoption finished out of order, and a newer state already holds
  /// its effect, so it adopts nothing.
  func adopt(_ all: [ControllerPolicy], sequence: UInt64) {
    guard sequence > adopted else { return }

    policies = all.filter { $0.selector.artifact == .driver }
    adopted = sequence

    changes.notify()
  }

  /// Takes what a lookup read, unless a newer write was adopted first. A read at the same number
  /// still adopts, since another process may have changed the file without taking a number. It
  /// tells the observers only when the read lost an approval the live policy held, as another
  /// uniterm process removing one does. Live runs then end what that approval held, the same as
  /// for a revoke made here.
  private func adoptRead(_ all: [ControllerPolicy], sequence: UInt64) {
    guard sequence >= adopted else { return }

    let read = all.filter { $0.selector.artifact == .driver }
    let lost = !Set(policies).isSubset(of: Set(read))

    policies = read
    adopted = sequence

    if lost { changes.notify() }
  }

  private func matching(_ identity: ControllerIdentity) -> [ControllerPolicy] {
    policies.filter { $0.selector.matches(identity) }
  }

  private static func uncovered(
    _ declared: Set<ControllerPermission>, in matching: [ControllerPolicy]
  ) -> Set<ControllerPermission> {
    let held = matching.reduce(into: Set<ControllerPermission>()) { $0.formUnion($1.scopes) }

    return Set(PermissionContainment.uncovered(declared, by: held))
  }
}
