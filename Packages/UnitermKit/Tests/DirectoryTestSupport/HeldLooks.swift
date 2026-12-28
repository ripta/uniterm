import DirectoryResolution
import Foundation
import Synchronization
import XCTest

/// Folder lookups that wait until the test answers them. It records what was asked, and which
/// lookups were withdrawn. Nothing here sleeps.
public final class HeldLooks: Sendable {
  private struct Held {
    var number: Int
    var question: FolderQuestion
    var continuation: CheckedContinuation<FolderVerdict, Never>
  }

  private struct State {
    var asked: [FolderQuestion] = []
    var held: [Held] = []
    var withdrawn: [String] = []
    var registered = 0
    var cancelledEarly: Set<Int> = []
    var waiting: [(ready: @Sendable (State) -> Bool, resume: CheckedContinuation<Void, Never>)] = []
  }

  private let state = Mutex(State())

  public init() {}

  public func resolver(home: String = "/synthetic/home") -> DirectoryResolver {
    DirectoryResolver(look: look, home: home)
  }

  public var look: DirectoryResolver.Look {
    { [self] question in
      let number = state.withLock { state in
        state.asked.append(question)

        return state.asked.count
      }

      return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          change { state in
            state.registered += 1

            if state.cancelledEarly.contains(number) {
              state.withdrawn.append(question.path)
              continuation.resume(returning: .unchecked("Withdrawn."))
            } else {
              state.held.append(
                Held(number: number, question: question, continuation: continuation))
            }
          }
        }
      } onCancel: {
        change { state in
          guard let index = state.held.firstIndex(where: { $0.number == number }) else {
            state.cancelledEarly.insert(number)
            return
          }

          let held = state.held.remove(at: index)
          state.withdrawn.append(held.question.path)
          held.continuation.resume(returning: .unchecked("Withdrawn."))
        }
      }
    }
  }

  /// Every question asked, in order.
  public var asked: [FolderQuestion] { state.withLock { $0.asked } }

  /// The paths of the lookups that were withdrawn.
  public var withdrawn: [String] { state.withLock { $0.withdrawn } }

  /// Answers the oldest lookup of `path` that waits.
  public func answer(_ path: String, _ verdict: FolderVerdict) {
    change { state in
      guard let index = state.held.firstIndex(where: { $0.question.path == path }) else { return }

      state.held.remove(at: index).continuation.resume(returning: verdict)
    }
  }

  /// Returns once `count` lookups have reached their wait.
  public func waitForAsked(_ count: Int) async {
    await wait { $0.registered >= count }
  }

  /// Returns once `count` lookups have been withdrawn.
  public func waitForWithdrawn(_ count: Int) async {
    await wait { $0.withdrawn.count >= count }
  }

  /// A wait that is never met fails the test after ten seconds, and answers every lookup that is
  /// held, so a test whose code is wrong fails instead of hanging.
  private func wait(_ ready: @escaping @Sendable (State) -> Bool) async {
    let deadline = Task {
      try await Task.sleep(for: .seconds(10))

      XCTFail("the lookups never got there: \(asked.map(\.path)), withdrawn \(withdrawn)")
      giveUp()
    }

    await withCheckedContinuation { continuation in
      change { state in state.waiting.append((ready, continuation)) }
    }

    deadline.cancel()
  }

  private func giveUp() {
    let (held, waiting) = state.withLock { state in
      defer {
        state.held = []
        state.waiting = []
      }

      return (state.held, state.waiting)
    }

    for lookup in held { lookup.continuation.resume(returning: .unchecked("The test gave up.")) }
    for waiter in waiting { waiter.resume.resume() }
  }

  private func change(_ body: (inout State) -> Void) {
    let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      body(&state)

      let seen = state
      let now = seen.waiting.filter { $0.ready(seen) }
      state.waiting.removeAll { $0.ready(seen) }

      return now.map(\.resume)
    }

    for continuation in ready { continuation.resume() }
  }
}
