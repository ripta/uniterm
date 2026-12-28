import Foundation

/// A viewer's swap to a file the user picked or dropped, waiting for the file's start directory.
///
/// The start directory needs a `stat`, which can wait as long as the file's mount takes to answer.
/// So it runs off the main thread, and the swap lands when it answers. The swap may wait again for
/// the pane to load the file. `isCurrent` tells it whether a later swap or a cancel came in the
/// meantime.
///
/// A load that fails after a later choice took its place stays silent. A later swap supersedes one
/// still waiting, so the last file the user chose is the one the pane shows. `cancel()` drops a
/// swap still waiting, as a closing pane does.
@MainActor
public final class SourceSwap {
  /// The swap in flight, until it lands or is superseded.
  public private(set) var pending: Task<Void, Never>?

  private var generation = 0

  /// Stands in for the caller's lookup. Tests set it to hold the answer.
  var startDirectory: SourceStartLookup?

  public init() {}

  /// Learns `file`'s start directory, then calls `replace` with both, unless a later swap or a
  /// cancel came first. `replace` may suspend. It asks `isCurrent` before it changes the pane.
  @discardableResult
  public func start(
    _ file: URL, lookingWith lookup: @escaping SourceStartLookup,
    then replace:
      @escaping @MainActor (URL, SourceStart, _ isCurrent: @MainActor () -> Bool) async -> Void
  ) -> Task<Void, Never> {
    pending?.cancel()
    generation += 1

    let current = generation
    let resolve = startDirectory ?? lookup

    let task = Task { @MainActor [weak self] in
      let directory = await resolve(file)

      guard let self, current == self.generation else { return }

      // A cancelled lookup answers that nothing could be checked, which says nothing of the file.
      guard !Task.isCancelled else {
        self.pending = nil
        return
      }

      await replace(file, directory) { [weak self] in self?.generation == current }

      if self.generation == current { self.pending = nil }
    }

    pending = task

    return task
  }

  /// Drops any swap still waiting.
  public func cancel() {
    pending?.cancel()
    generation += 1
    pending = nil
  }
}
