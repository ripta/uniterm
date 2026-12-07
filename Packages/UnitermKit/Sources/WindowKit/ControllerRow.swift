import ControllerPackage
import PaneModel
import ScriptHost

/// One controller that has authority over a pane, as the Pane Inspector lists it.
///
/// The row says which kind of controller it is, so the panel never labels a claim as verified. A
/// controller package, a signed script file, and a driver started from a package have identities
/// uniterm verified. A plain script, a program that talks to the socket directly, and a driver
/// started from a bare executable have none. A name is always the controller's own claim.
struct ControllerRow: Equatable, Sendable {
  struct Identity: Equatable, Sendable {
    let id: String

    /// The descriptor's version digest, as lowercase hex.
    let version: String

    /// The signing key's fingerprint, or nil for an unsigned artifact.
    let keyFingerprint: String?
  }

  enum Kind: Equatable, Sendable {
    /// A run of a controller package. Its files and descriptor were verified.
    case package(Identity)

    /// A run of a script file. Its version digest is the file's. Its ID is a claim unless signed.
    case scriptFile(Identity)

    /// A program that talks to the socket directly. Nothing verifies the code it runs.
    case directClient(Identity)

    /// A connection with no live run: a plain script, or a run that has ended.
    case plainScript

    /// A driver started from a verified driver package.
    case driverPackage(Identity)

    /// A driver started from a bare executable, or one whose run has ended. The program is nil
    /// when the window no longer holds it.
    case bareDriver(program: String?)
  }

  let owner: GroupOwner
  let kind: Kind

  /// What the controller calls itself. It proves nothing. Nil when it has none to show.
  let claimedName: String?

  /// True when uniterm verified who the controller is. A claim is never verified.
  var isVerified: Bool {
    switch kind {
    case .package, .driverPackage: return true
    case .scriptFile(let identity): return identity.keyFingerprint != nil
    case .directClient, .plainScript, .bareDriver: return false
    }
  }

  /// The identity uniterm holds for the controller, verified or not, or nil when it holds none.
  var identity: Identity? {
    switch kind {
    case .package(let identity), .scriptFile(let identity), .directClient(let identity),
      .driverPackage(let identity):
      return identity
    case .plainScript, .bareDriver:
      return nil
    }
  }

  /// A driver's row. A driver started from a verified package has the package's identity. One
  /// started from a bare executable has none, whatever name it goes by.
  static func driver(_ owner: GroupOwner, program: String, identity: DriverIdentity?)
    -> ControllerRow
  {
    guard let identity else {
      return ControllerRow(owner: owner, kind: .bareDriver(program: program), claimedName: nil)
    }

    return ControllerRow(
      owner: owner,
      kind: .driverPackage(
        Identity(
          id: identity.id, version: identity.version, keyFingerprint: identity.keyFingerprint)),
      claimedName: identity.name)
  }

  /// A run's report as a row. The report's kind decides the label, never its fields.
  static func connection(_ owner: GroupOwner, report: ControllerRunReport?) -> ControllerRow {
    guard let report else {
      return ControllerRow(owner: owner, kind: .plainScript, claimedName: nil)
    }

    let identity = Identity(
      id: report.identity.controllerID, version: report.identity.version,
      keyFingerprint: report.identity.keyFingerprint)

    if report.isDirectClient {
      return ControllerRow(owner: owner, kind: .directClient(identity), claimedName: report.name)
    }

    switch report.identity.artifact {
    case .package, .driver:
      return ControllerRow(owner: owner, kind: .package(identity), claimedName: report.name)

    case .file:
      return ControllerRow(owner: owner, kind: .scriptFile(identity), claimedName: report.name)
    }
  }
}

extension MainWindowController {
  /// Every controller in `controllers(of:)`, with what uniterm verified of each, in the same
  /// order. It reads the live runs and the driver attachments and changes nothing.
  func controllerRows(of pane: NodeID) -> [ControllerRow] {
    controllers(of: pane).sorted().map { owner in
      switch owner.kind {
      case .connection:
        return ControllerRow.connection(
          owner, report: controllerAuthority?.controllerRunReport(owner.id))

      case .driver:
        guard let attachment = execAttachments.values.first(where: { $0.owner == owner }) else {
          return ControllerRow(owner: owner, kind: .bareDriver(program: nil), claimedName: nil)
        }

        return ControllerRow.driver(
          owner, program: attachment.program, identity: attachment.verifiedIdentity)
      }
    }
  }
}
