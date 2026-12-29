/// Draws a viewer's words for an open once more, after the wait by which its lookup or its read has
/// reached the drive. The words are written as the open starts, when a path through a link into
/// another drive tells nothing of that drive.
@MainActor
public final class OpeningRedraw {
  private var armed: AnyHashable?
  private var task: Task<Void, Never>?

  public init() {}

  /// Forgets the open, once nothing is being opened.
  public func end() {
    task?.cancel()
    task = nil
    armed = nil
  }

  /// Runs `redraw` once for the open that `open` tells apart. A later open replaces it, and asking
  /// again for the same one does nothing, so the words may ask each time they are drawn.
  public func after(
    _ open: some Hashable, in reads: DriveReads, redraw: @escaping @MainActor () -> Void
  ) {
    guard AnyHashable(open) != armed else { return }

    armed = AnyHashable(open)
    task?.cancel()

    let pause = reads.openingPause

    task = Task {
      do { try await pause() } catch { return }

      if !Task.isCancelled { redraw() }
    }
  }
}
