import LookupPool
import LookupWire

/// One lookup of the explorer's under way.
protocol FolderTicket: Sendable {
  func withdraw()
  func setPriority(_ priority: LookupPriority)

  /// The user asked for this by name, so it does not wait for a helper that is started again.
  func skipRestartWait()
}

/// What the explorer asks of the lookup helpers. A test supplies its own.
protocol FolderLooking: Sendable {
  /// Starts a lookup. It returns at once, and reads the mount table, so it is not called on the
  /// main thread.
  func look(
    up lookup: Lookup, for asker: LookupAsker, priority: LookupPriority,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> any FolderTicket

  /// A folder watch that a listing given it starts. It returns at once and looks at nothing.
  func makeFolderWatch(
    deliver: @escaping @Sendable (LookupWatchEvent) -> Void
  ) -> LookupWatchHandle

  /// The volume that holds a path, read from the mount table alone.
  func volume(of path: LookupPath) -> MountedVolume?

  /// Returns once what was asked so far is sent and what has arrived is handed on. Tests use it.
  func settle()
}

extension FolderLooking {
  /// Starts a lookup that a pane waits for.
  func look(
    up lookup: Lookup, priority: LookupPriority,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> any FolderTicket {
    look(up: lookup, for: .pane, priority: priority, deliver: deliver)
  }

  /// One answer, for a lookup that has one. A cancelled task withdraws it.
  func answer(_ lookup: Lookup, priority: LookupPriority = .normal) async -> LookupAnswer {
    let waiting = LookupWaiting()

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        waiting.set(continuation)

        let ticket = look(up: lookup, priority: priority) { event in
          if case .finished(let answer) = event { waiting.resume(answer) }
        }

        waiting.set { ticket.withdraw() }
      }
    } onCancel: {
      waiting.cancel()
    }
  }
}

extension LookupTicket: FolderTicket {}

extension LookupPool: FolderLooking {
  func look(
    up lookup: Lookup, for asker: LookupAsker, priority: LookupPriority,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> any FolderTicket {
    start(lookup, for: asker, priority: priority, deliver: deliver)
  }

  func makeFolderWatch(
    deliver: @escaping @Sendable (LookupWatchEvent) -> Void
  ) -> LookupWatchHandle {
    makeWatch(deliver: deliver)
  }
}
