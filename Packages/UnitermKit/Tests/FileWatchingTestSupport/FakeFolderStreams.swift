import CoreServices
import Darwin
import FileWatching
import Synchronization

/// Folder streams that report only what a test feeds them.
public final class FakeFolderStreams: Sendable {
  private struct Stream {
    var path: String
    var deliver: @Sendable (FolderEvents) -> Void
    var ended = false
  }

  private struct State {
    var streams: [Stream] = []
    var fails = false
  }

  private let state = Mutex(State())

  public let clock = ManualWatchClock()

  public init() {}

  /// Streams end as they are retired, so a test reads what is live at once.
  public var watching: FolderWatching {
    FolderWatching(open: open, clock: clock, retire: { $0() })
  }

  /// The paths of the streams that have not ended, in the order they started.
  public var live: [String] {
    state.withLock { $0.streams.filter { !$0.ended }.map(\.path) }
  }

  /// Every path a stream was started on.
  public var opened: [String] { state.withLock { $0.streams.map(\.path) } }

  /// Makes every later start fail, or succeed again.
  public func fail(_ fails: Bool) { state.withLock { $0.fails = fails } }

  private var open: FolderWatching.Open {
    { [self] path, deliver in
      let index = state.withLock { state -> Int? in
        guard !state.fails else { return nil }

        state.streams.append(Stream(path: path, deliver: deliver))

        return state.streams.count - 1
      }

      guard let index else { return nil }

      return FolderEventStream { self.state.withLock { $0.streams[index].ended = true } }
    }
  }

  /// Delivers one batch to every live stream on `path`. Each event is a path and its flags.
  public func deliver(to path: String, _ events: [(String, Int)]) {
    let streams = state.withLock { $0.streams.filter { !$0.ended && $0.path == path } }

    for stream in streams { Self.call(stream.deliver, with: events) }
  }

  /// Reports a change of `name` in `path` to its streams, and lets the burst come due.
  public func change(_ name: String, in path: String) {
    deliver(to: path, [("\(path)/\(name)", kFSEventStreamEventFlagItemModified)])
    clock.advance(by: FolderWatcher.settle)
  }

  public static func call(
    _ deliver: (FolderEvents) -> Void, with events: [(String, Int)]
  ) {
    let strings = events.map { strdup($0.0)! }
    defer {
      for string in strings { free(string) }
    }

    let paths = strings.map { UnsafePointer($0) }
    let flags = events.map { UInt32($0.1) }

    paths.withUnsafeBufferPointer { paths in
      flags.withUnsafeBufferPointer { flags in
        deliver(
          FolderEvents(count: events.count, paths: paths.baseAddress!, flags: flags.baseAddress!))
      }
    }
  }
}
