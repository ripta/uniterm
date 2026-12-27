import Foundation
import SourceAccess

/// Holds lookups until a test lets them go. A cancelled lookup goes at once, as a withdrawn one
/// does, and is counted.
public actor LookupGate {
  private var isOpen = false
  private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

  /// The lookups that came to the gate.
  public private(set) var arrived = 0

  /// The ones that were withdrawn while they were held.
  public private(set) var withdrawn = 0

  public init() {}

  public func wait() async {
    let id = UUID()

    arrived += 1

    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if isOpen || Task.isCancelled {
          continuation.resume()
        } else {
          waiters[id] = continuation
        }
      }
    } onCancel: {
      Task { await self.drop(id) }
    }

    if Task.isCancelled { withdrawn += 1 }
  }

  public func release() {
    isOpen = true

    for waiter in waiters.values { waiter.resume() }

    waiters = [:]
  }

  private func drop(_ id: UUID) {
    waiters.removeValue(forKey: id)?.resume()
  }
}

extension SourceLookups {
  /// These lookups, with the look at `path` held at `gate`.
  public func holdingLooks(of path: String, at gate: LookupGate) -> SourceLookups {
    var held = self

    held.look = { asked, ask in
      if asked == path { await gate.wait() }

      return await look(asked, ask)
    }

    return held
  }

  /// These lookups, with every follow of a bookmark held at `gate`, as over a bookmark whose drive
  /// stopped answering.
  public func holdingFollows(at gate: LookupGate) -> SourceLookups {
    var held = self

    held.follow = { bookmark, path, ask in
      await gate.wait()

      return await follow(bookmark, path, ask)
    }

    return held
  }
}

/// Waits until a lookup has come to `gate`, or has been withdrawn there. False past the deadline.
public func reached(
  _ gate: LookupGate, withdrawn: Bool = false, timeout: Duration = .seconds(10)
) async -> Bool {
  let deadline = ContinuousClock.now + timeout

  while ContinuousClock.now < deadline {
    if await (withdrawn ? gate.withdrawn : gate.arrived) > 0 { return true }

    await Task.yield()
  }

  return false
}
