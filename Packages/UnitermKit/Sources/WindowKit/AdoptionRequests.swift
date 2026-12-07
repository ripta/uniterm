import ControllerTrust
import PaneModel
import ScriptHost

/// The runs that asked to adopt a restored group, and wait for the user.
///
/// Only the Pending Requests panel decides one. No script call reaches `decide`, so a program
/// cannot answer its own request. A request is taken out of the list before its answer runs, so
/// the answer runs once, whatever else changes while it does.
///
/// The panel builds a request's text from the window each time it shows, so the member list is
/// always the one the user would adopt now. The store holds only who asks and for what.
@MainActor
public final class AdoptionRequests {
  public struct Request: Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let window: UInt64
    public let group: NodeID
    public let source: NodeID
    public let connection: UInt64
    public let selector: ControllerSelector
    public let facts: ControllerAdoptionFacts
  }

  /// How a request ended.
  public enum Decision: Sendable, Equatable {
    case allow
    case deny

    /// The user never answered: the run ended, or the group stopped being one the run may adopt.
    case withdrawn
  }

  public enum Filed: Sendable, Equatable {
    case waiting(UInt64)

    /// The run already has a request waiting, or too many wait.
    case busy
  }

  /// The most requests that wait at once, all windows together.
  public static let maxRequests = 32

  public private(set) var requests: [Request] = []

  private var answers: [UInt64: @MainActor (Decision) -> Void] = [:]
  private var lastID: UInt64 = 0

  public let changes = ChangeObservers()

  public init() {}

  /// Puts one run's request before the user. A run holds at most one, so a loop of calls cannot
  /// fill the list. `answer` runs once.
  func file(
    window: UInt64, group: NodeID, source: NodeID, connection: UInt64,
    selector: ControllerSelector, facts: ControllerAdoptionFacts,
    answer: @escaping @MainActor (Decision) -> Void
  ) -> Filed {
    guard requests.count < Self.maxRequests,
      !requests.contains(where: { $0.connection == connection })
    else { return .busy }

    lastID += 1

    requests.append(
      Request(
        id: lastID, window: window, group: group, source: source, connection: connection,
        selector: selector, facts: facts))
    answers[lastID] = answer
    changes.notify()

    return .waiting(lastID)
  }

  public func request(of connection: UInt64) -> Request? {
    requests.first { $0.connection == connection }
  }

  public func request(for group: NodeID, in window: UInt64) -> Request? {
    requests.first { $0.window == window && $0.group == group }
  }

  /// The user's answer, from the panel only. Withdrawal is never the user's to give.
  public func decide(_ id: UInt64, _ decision: Decision) {
    guard decision != .withdrawn else { return }

    finish(id, decision)
  }

  /// Ends the requests that match, answered as withdrawn, with no denial recorded.
  func withdraw(where matches: (Request) -> Bool) {
    for request in requests.filter(matches) { finish(request.id, .withdrawn) }
  }

  private func finish(_ id: UInt64, _ decision: Decision) {
    guard let index = requests.firstIndex(where: { $0.id == id }) else { return }

    requests.remove(at: index)

    let answer = answers.removeValue(forKey: id)

    changes.notify()
    answer?(decision)
  }
}
