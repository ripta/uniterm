/// A step a test holds open: whoever reaches it waits until the test lets it go.
public actor HeldStep {
  private var held: [CheckedContinuation<Void, Never>] = []
  private var arrivals: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
  private var reached = 0
  private var isOpen = false

  public init() {}

  /// Waits for `open`. A step that is already open waits for nothing.
  public func wait() async {
    reached += 1

    for arrival in arrivals where arrival.count <= reached { arrival.continuation.resume() }

    arrivals.removeAll { $0.count <= reached }

    guard !isOpen else { return }

    await withCheckedContinuation { held.append($0) }
  }

  /// Returns once `count` callers have reached the step.
  public func entered(_ count: Int = 1) async {
    guard reached < count else { return }

    await withCheckedContinuation { arrivals.append((count, $0)) }
  }

  public func open() {
    isOpen = true

    for continuation in held { continuation.resume() }

    held = []
  }
}
