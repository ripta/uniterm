import Foundation

/// Why a hidden inspector session is not available or has ended. Every case names the capability
/// it blocks, so a caller can report it without guessing.
public enum InspectorEnd: Equatable, Sendable {
  case requested
  case userInspector
  case cleanupFailed
  case frontendGone
  case connectFailed(String)
  case ingressViolation(String)
  case revalidationFailed(String)
}

public enum InspectorError: Error, Equatable, Sendable, CustomStringConvertible {
  case missingClass(String)
  case missingSelector(owner: String, selector: String)
  case incompatibleSelector(owner: String, selector: String, expected: String, actual: String)
  case notInspectedView
  case frontendNotReady(String)
  case frontendInHostProcess
  case metadataMismatch([String])
  case notReady
  case targetNotValidated
  case targetNeedsValidation
  case targetRefused(String)
  case methodRefused(String)
  case commandTooLarge(Int)
  case tooManyPending
  case userInspectorOpen
  case bridgeEnded(InspectorEnd)
  case timedOut
  case protocolError(String)
  case malformed(String)

  /// The frontend refused a control operation, by the fixed name it gave.
  case controlRefused(String)

  /// The frontend refused a raw call before it sent anything, by the fixed name it gave.
  case rawRefused(String)

  /// A raw call the frontend could not complete: a result past the limit, a busy slot, or a reply
  /// it could not use. Only that call fails.
  case rawFailed(String, size: Int?)

  /// A raw reply that failed the host's check. Only that call fails, and the session goes on.
  case invalidReply(String)

  public var description: String {
    switch self {
    case .rawRefused(let why): return "the raw call is refused: \(why)"
    case .rawFailed(let why, _): return "the raw call failed: \(why)"
    case .invalidReply(let why): return "the raw reply is not usable: \(why)"
    case .missingClass(let name): return "private class \(name) is missing"
    case .missingSelector(let owner, let selector):
      return "private selector \(owner) \(selector) is missing"
    case .incompatibleSelector(let owner, let selector, let expected, let actual):
      return "private selector \(owner) \(selector) has encoding \(actual), expected \(expected)"
    case .notInspectedView: return "the inspector does not belong to this web view"
    case .frontendNotReady(let why): return "the inspector frontend is not ready: \(why)"
    case .frontendInHostProcess: return "the inspector frontend runs in the app's own process"
    case .metadataMismatch(let items):
      return "the inspector frontend's registrations differ: \(items.joined(separator: "; "))"
    case .notReady: return "the inspector session is not ready"
    case .targetNotValidated: return "the target is not validated yet"
    case .targetNeedsValidation: return "the target changed and needs validation"
    case .targetRefused(let id): return "target \(id) is not owned by this tab"
    case .methodRefused(let method): return "method \(method) is not admitted"
    case .commandTooLarge(let bytes): return "the command is \(bytes) bytes, past the limit"
    case .tooManyPending: return "too many commands are waiting for a reply"
    case .userInspectorOpen: return "the user's Web Inspector is open on this tab"
    case .bridgeEnded(let end): return "the inspector bridge ended: \(end)"
    case .timedOut: return "the inspector did not reply in time"
    case .protocolError(let message): return "the inspector reported an error: \(message)"
    case .malformed(let why): return "a malformed inspector message: \(why)"
    case .controlRefused(let why): return "the inspector refused the control operation: \(why)"
    }
  }
}
