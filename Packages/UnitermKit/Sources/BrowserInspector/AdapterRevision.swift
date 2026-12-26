import CryptoKit
import Foundation

/// The identity of the adapter code a build ships. Each entry of the compatibility record names the
/// revision its smoke run exercised, as a note of when the result was seen. A result made at
/// another revision still counts.
///
/// The revision hashes a manifest built at run time from the same statics the calls use, so it
/// cannot drift from them. The manifest holds the selector table with encodings, each capability's
/// prerequisites, the bridge script, the admission and expectation tables, the value schemas, and
/// `callSiteRevision`, and a digest of the module's own Swift sources. Nothing derived from the
/// machine goes in it. The record's architecture field
/// is the compile-time slice, kept apart from the revision.
enum AdapterRevision {
  /// Bump this by hand when a call site changes in a way the manifest cannot see, such as new
  /// arguments to an existing selector or a different order of calls.
  static let callSiteRevision = 2

  /// The architecture this binary was compiled for. A process translated by Rosetta reports the
  /// machine's own architecture elsewhere, so the record keys on the compiled slice.
  static let architecture: String = {
    #if arch(arm64)
      return "arm64"
    #elseif arch(x86_64)
      return "x86_64"
    #else
      return "unknown"
    #endif
  }()

  static let digestResourceName = "adapter-source-digest.txt"

  /// The digest `scripts/adapter-digest.sh` wrote for the module's sources, or nil when the bundle
  /// does not hold it. A revision built without it matches no record, so the capabilities stay off.
  static let sourceDigest: String? = {
    guard case .success(let data) = BundledResource.read(digestResourceName, maxBytes: 256),
      let text = String(data: data, encoding: .utf8)
    else { return nil }

    let digest = text.trimmingCharacters(in: .whitespacesAndNewlines)

    return digest.isEmpty ? nil : digest
  }()

  static let current = revision(sourceDigest: sourceDigest)

  /// The revision for a manifest and a source digest. A missing digest is its own value.
  static func revision(sourceDigest: String?) -> String {
    hash(manifest + "\nsource digest \(sourceDigest ?? "none")")
  }

  static var manifest: String {
    var lines = ["call-site-revision \(callSiteRevision)"]

    for descriptor in PrivateSelector.all.map(\.descriptor).sorted() {
      lines.append("selector \(descriptor)")
    }

    for capability in PrivateCapability.allCases.sorted(by: { $0.rawValue < $1.rawValue }) {
      lines.append(
        "capability \(capability.capabilityName) \(capability.route.rawValue) "
          + capability.prerequisites.joined(separator: "; "))
    }

    lines.append(
      "ingress relay \(PrivateIngress.relayAllowed.map(\.rawValue).sorted().joined(separator: ","))"
    )
    lines.append(
      "ingress bulk \(PrivateIngress.bulkAllowed.map(\.rawValue).sorted().joined(separator: ","))")

    let surfaces: [(String, InspectorAdmission, InspectorExpectations)] = [
      ("proof", .established, .connectionProof), ("console", .established, .console),
      ("network", .established, .network), ("inspector", .established, .inspector),
    ]

    for (name, admission, expectations) in surfaces {
      lines.append(
        "\(name) admitted methods \((admission.methods ?? []).sorted().joined(separator: ","))")
      lines.append(
        "\(name) admitted events \((admission.events ?? []).sorted().joined(separator: ","))")

      for command in expectations.commands.sorted(by: { $0.name < $1.name }) {
        let parameters = command.parameters.sorted { $0.name < $1.name }.map {
          "\($0.name):\($0.type)\($0.isOptional ? "?" : "")"
        }

        lines.append(
          "\(name) expect command \(command.name) (\(parameters.joined(separator: ","))) "
            + "-> \(command.reply.sorted().joined(separator: ","))")
      }

      for event in expectations.events.sorted(by: { $0.name < $1.name }) {
        lines.append(
          "\(name) expect event \(event.name) \(event.parameters.sorted().joined(separator: ","))"
        )
      }
    }

    lines.append(
      "limits \(InspectorLimits.maxForwardedMessageBytes) \(InspectorLimits.maxEnvelopeBytes) "
        + "\(InspectorLimits.maxCommandBytes) \(InspectorLimits.maxPending) \(InspectorLimits.idBase)"
    )

    lines.append(InspectorSchemas.canonical)
    lines.append(InspectorRawAdmission.canonical)

    for (name, admission, expectations) in surfaces {
      let script = InspectorBridgeScript.source(
        handlerName: InspectorBridgeScript.handlerName, expectations: expectations,
        admission: admission)

      lines.append("\(name) bridge script \(hash(script))")
    }

    return lines.joined(separator: "\n")
  }

  static func hash(_ text: String) -> String { hash(data: Data(text.utf8)) }

  static func hash(data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
