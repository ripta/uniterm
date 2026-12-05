import ControllerPackage
import ControllerTrust
import Foundation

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

  public static let none = DriverTrustLookup(held: [], uncovered: [], offers: [], notice: nil)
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
  /// of `declared` they cover.
  public func lookUp(
    declared: Set<ControllerPermission>, for identity: ControllerIdentity
  ) async -> DriverTrustLookup {
    guard let store else {
      return DriverTrustLookup(
        held: [], uncovered: declared.sorted(), offers: [],
        notice: "This uniterm remembers no driver trust.")
    }

    let read = reader
    let (state, sequence) = await Task.detached { read(store) }.value

    adoptRead(state.policies, sequence: sequence)

    let uncovered = Self.uncovered(declared, in: matching(identity))
    let held = declared.subtracting(uncovered)

    var offers: [DriverTrustChoice] = []

    if state.writable, !uncovered.isEmpty {
      offers.append(.version)

      if identity.keyFingerprint != nil { offers.append(.identity) }
    }

    return DriverTrustLookup(
      held: held, uncovered: uncovered.sorted(), offers: offers, notice: state.notice)
  }

  /// The declared powers a remembered approval covers now. It reads no disk, so a use of a power
  /// can ask it at the effect.
  public func held(
    among declared: Set<ControllerPermission>, for identity: ControllerIdentity
  ) -> Set<ControllerPermission> {
    declared.subtracting(Self.uncovered(declared, in: matching(identity)))
  }

  /// Remembers `powers` for the identity, as a version or as an identity. Returns why it could not,
  /// for the user.
  @discardableResult
  public func remember(
    _ choice: DriverTrustChoice, identity: ControllerIdentity, name: String,
    powers: Set<ControllerPermission>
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
        ScriptHost.trusting(policy, replacing: [], in: policies)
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
