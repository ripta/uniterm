import Darwin
import FileWatching
import LookupPool
import LookupWire

/// Watches and looks for a viewer's `FileWatcher` through the lookup helpers. It follows no link,
/// so each name a watcher asks about goes to the helper of the drive that holds it.
struct HelperFileLooking: FileLooking {
  static let stoppedWatching =
    "The lookup helper kept stopping, so this file is no longer watched."

  let pool: LookupPool

  func makeWatch(
    report: @escaping @Sendable (FileNameEvent) -> Void
  ) -> any FileWatchHandle {
    Handle(
      watch: pool.makeWatch { event in
        switch event {
        case .changed: report(.changed)
        case .lost(.crashed): report(.lost(.crashed))
        case .lost(.ended): report(.lost(.ended))
        case .lost(.unwatched): report(.lost(.unwatched))
        case .lost(.crashedAgain): report(.lost(.givenUp(Self.stoppedWatching)))
        }
      })
  }

  func watch(_ path: String, on handle: any FileWatchHandle, ask: FileAsk) async -> FileWatchAnswer
  {
    guard let asked = LookupPath(path) else { return .refused(Self.refusal(of: path)) }

    // A handle of another looking, which no watcher passes.
    guard let handle = handle as? Handle else { return .refused(EINVAL) }

    switch await answer(.watch(asked, watch: handle.watch), ask) {
    case .yes(.watching):
      return .watching

    case .yes(.link(let at, let target)):
      guard let at = at.text, let target = String(data: target, encoding: .utf8) else {
        return .refused(EILSEQ)
      }

      return .link(at: at, target: target)

    case .no(.posix(let code)):
      return .refused(code)

    case .unchecked(let reason):
      return Self.givesUp(reason) ? .givenUp(reason.message) : .unchecked

    case .yes, .no(.notRegularFile), .no(.otherFolder):
      return .unchecked
    }
  }

  func look(_ path: String, ask: FileAsk) async -> FileLookAnswer {
    guard let asked = LookupPath(path) else { return .unchecked }

    switch await answer(.info(asked, followsLink: false), ask) {
    case .yes(.info(let info, _)):
      guard info.kind == .link else { return .found(FileSignature(info)) }

      guard let target = info.linkTarget.flatMap({ String(data: $0, encoding: .utf8) }) else {
        return .unchecked
      }

      return .link(target: target)

    case .yes(.link(let at, let target)):
      guard let at = at.text, let target = String(data: target, encoding: .utf8) else {
        return .unchecked
      }

      return .linkOnTheWay(at: at, target: target)

    case .no(.posix(let code)):
      return code == ENOENT || code == ENOTDIR ? .missing : .unchecked

    case .unchecked(let reason):
      return Self.givesUp(reason) ? .givenUp(reason.message) : .unchecked

    case .yes, .no(.notRegularFile), .no(.otherFolder):
      return .unchecked
    }
  }

  private func answer(_ lookup: Lookup, _ ask: FileAsk) async -> LookupAnswer {
    await pool.answer(
      lookup, for: .pane, priority: ask.isBackground ? .background : .normal, links: .report,
      skippingRestartWait: ask.skipsRestartWait)
  }

  /// The system takes no path that long, and every other refusal here is of the path's form.
  private static func refusal(of path: String) -> Int32 {
    path.utf8.count > LookupProtocol.maxPathBytes ? ENAMETOOLONG : EINVAL
  }

  private static func givesUp(_ reason: LookupUnchecked) -> Bool {
    switch reason {
    case .crashedAgain, .watchKeptStopping, .cannotStart, .versionMismatch: return true
    default: return false
    }
  }

  private final class Handle: FileWatchHandle {
    let watch: LookupWatchHandle

    init(watch: LookupWatchHandle) {
      self.watch = watch
    }

    func stop() {
      watch.stop()
    }

    func renew() {
      watch.renew()
    }
  }
}

extension FileSignature {
  fileprivate init(_ info: LookupInfo) {
    self.init(
      device: info.device, inode: info.inode, size: info.size, seconds: info.modifiedSeconds,
      nanoseconds: info.modifiedNanoseconds, mode: info.mode, owner: info.ownerID,
      group: info.groupID)
  }
}
