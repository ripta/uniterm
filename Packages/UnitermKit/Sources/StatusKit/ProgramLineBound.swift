import Foundation

/// The kinds of line that a program makes uniterm post, apart from any budget of its own. Each
/// kind has one bound, so a loop of one kind never fills the bar with uniterm's own lines.
public enum ProgramLineKind: Sendable, Hashable, CaseIterable {
  case pendingRequest
  case refusal
  case hiddenMenuBarIcon

  fileprivate var noun: (one: String, many: String) {
    switch self {
    case .pendingRequest: return ("request", "requests")
    case .refusal: return ("refusal", "refusals")
    case .hiddenMenuBarIcon: return ("hidden icon", "hidden icons")
    }
  }
}

/// Keeps one kind of program-driven line bounded. A loop posts one line per interval, and the line
/// counts the ones it folded. State stays two numbers, whatever the loop sends.
///
/// The caller keeps every folded event in its own record, such as the Pending Requests list or the
/// log.
public struct ProgramLineBound: Sendable {
  public let kind: ProgramLineKind
  public let interval: TimeInterval

  private var lastPost: TimeInterval?
  private var folded = 0

  public init(
    kind: ProgramLineKind, interval: TimeInterval = StatusPolicy.standard.programLineInterval
  ) {
    self.kind = kind
    self.interval = interval
  }

  /// The text to post for a line at `now`, or nil when an earlier line covers it.
  public mutating func note(_ text: String, at now: TimeInterval) -> String? {
    if let lastPost, now - lastPost < interval, now >= lastPost {
      folded += 1
      return nil
    }

    let result: String

    if folded == 0 {
      result = text
    } else {
      let noun = folded == 1 ? "earlier \(kind.noun.one) was" : "earlier \(kind.noun.many) were"
      result = "\(text) \(folded) \(noun) folded into this."
    }

    lastPost = now
    folded = 0
    return result
  }
}
