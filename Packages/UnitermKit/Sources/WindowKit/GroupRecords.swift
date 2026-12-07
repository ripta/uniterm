import ControllerPackage
import ControllerTrust
import LayoutKit

/// How a saved group's record and a verified selector stand for each other.
///
/// The record is a hint that grants nothing. Reading it is strict and never throws: a record that
/// is not exactly one of the spellings below counts as no record. An unsigned file's declared ID
/// is a claim, so it is never recorded.
extension ControllerSelector {
  /// The selector a saved record names, or nil when the record cannot be read as one.
  init?(record: SavedGroupRecord) {
    guard let artifact = ControllerArtifact(rawValue: record.artifact),
      artifact != .driver,
      record.kind == "version" || record.kind == "identity",
      Self.isDigest(record.value)
    else { return nil }

    if artifact == .file, record.kind == "version" {
      guard record.id == nil else { return nil }

      self = .fileVersion(version: record.value)
      return
    }

    guard let id = record.id, ControllerDescriptor.isValidID(id) else { return nil }

    switch (artifact, record.kind) {
    case (.package, "version"): self = .version(controllerID: id, version: record.value)
    case (.package, _): self = .identity(controllerID: id, keyFingerprint: record.value)
    default: self = .fileIdentity(fileID: id, keyFingerprint: record.value)
    }
  }

  /// The record that names this selector. A driver's group records nothing.
  var groupRecord: SavedGroupRecord? {
    guard artifact != .driver else { return nil }

    var id: String? = controllerID

    if case .fileVersion = self { id = nil }

    return SavedGroupRecord(artifact: artifact.rawValue, kind: kindName, id: id, value: value)
  }

  /// The selector a verified run is recorded under: its identity when it is signed, since that
  /// follows the controller across versions, and its version otherwise. A driver has none.
  static func groupSelector(for identity: ControllerIdentity) -> ControllerSelector? {
    switch (identity.artifact, identity.keyFingerprint) {
    case (.package, let fingerprint?):
      return .identity(controllerID: identity.controllerID, keyFingerprint: fingerprint)

    case (.package, nil):
      return .version(controllerID: identity.controllerID, version: identity.version)

    case (.file, let fingerprint?):
      return .fileIdentity(fileID: identity.controllerID, keyFingerprint: fingerprint)

    case (.file, nil):
      return .fileVersion(version: identity.version)

    case (.driver, _):
      return nil
    }
  }

  /// The selector in one line, naming the controller by what uniterm verified and never by a claim.
  var groupDescription: String {
    switch self {
    case .version(let id, let version), .driverVersion(let id, let version):
      return "\(Self.escaped(id)), version \(Self.short(version))"

    case .identity(let id, let key), .fileIdentity(let id, let key),
      .driverIdentity(let id, let key):
      return "\(Self.escaped(id)), key \(Self.short(key))"

    case .fileVersion(let version):
      return "script file, version \(Self.short(version))"
    }
  }

  private static func short(_ digest: String) -> String { String(digest.prefix(12)) }

  private static func escaped(_ text: String) -> String { LaunchApprovalText.escaped(text) }

  private static func isDigest(_ text: String) -> Bool {
    text.utf8.count == 64
      && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
  }
}
