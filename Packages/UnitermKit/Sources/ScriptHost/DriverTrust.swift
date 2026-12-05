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
/// change made by another uniterm process is read at the next launch.
///
/// A driver without a verified identity never reaches this type, so it is never offered an
/// approval and never holds one.
@MainActor
public final class DriverTrust {
  public let changes = ChangeObservers()

  private let store: ControllerTrustStore?
  private var policies: [ControllerPolicy] = []

  public init(store: ControllerTrustStore?) {
    self.store = store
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

    let state = await Task.detached { store.read() }.value

    adopt(state.policies, notify: false)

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

    let outcome = await Task.detached { () -> (String?, [ControllerPolicy]) in
      do {
        let change = try store.update { policies throws(ControllerTrustStoreError) in
          ScriptHost.trusting(policy, replacing: [], in: policies)
        }

        return (nil, change.after)
      } catch {
        return ("uniterm could not save the trust: \(error)", [])
      }
    }.value

    if let failure = outcome.0 { return failure }

    adopt(outcome.1)

    return nil
  }

  /// Takes the policies a write left as the live ones, and tells the observers. A removal calls it
  /// before anything else runs, so no use of a power sees the approval after the revoke.
  func adopt(_ all: [ControllerPolicy], notify: Bool = true) {
    policies = all.filter { $0.selector.artifact == .driver }

    if notify { changes.notify() }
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
