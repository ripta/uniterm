import Synchronization

/// The lookups that a program's open is on, so the window's banner names the drive of the present
/// step, which a link can have led far from the path the program named.
final class OpenSteps: Sendable {
  /// The open that the running task belongs to.
  @TaskLocal static var current: OpenSteps?

  private struct State {
    var out: [UInt64: String] = [:]
    var number: UInt64 = 0
    var last: String?
  }

  private let state = Mutex(State())
  private let changed: @Sendable ([String]) -> Void

  /// `changed` is told the paths asked about now, as each step starts.
  init(changed: @escaping @Sendable ([String]) -> Void) {
    self.changed = changed
  }

  /// The paths asked about now, or the last one where none is out. Empty before the first step.
  var present: [String] {
    state.withLock { $0.out.isEmpty ? $0.last.map { [$0] } ?? [] : Array($0.out.values) }
  }

  /// Runs `ask`, a lookup of `path`, as a step of the current open, where there is one.
  nonisolated(nonsending) static func step<Value: Sendable>(
    _ path: String, _ ask: () async -> Value
  ) async -> Value {
    guard let current else { return await ask() }

    return await current.during(path, ask)
  }

  /// Runs `ask`, a lookup of `path`, as a step of the open.
  nonisolated(nonsending) func during<Value: Sendable>(
    _ path: String, _ ask: () async -> Value
  ) async -> Value {
    let (number, present) = state.withLock { state -> (UInt64, [String]) in
      state.number += 1
      state.out[state.number] = path
      state.last = path

      return (state.number, Array(state.out.values))
    }
    changed(present)
    defer { state.withLock { $0.out[number] = nil } }

    return await ask()
  }
}
