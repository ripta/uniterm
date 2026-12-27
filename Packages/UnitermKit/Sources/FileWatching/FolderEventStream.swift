import CoreServices
import Foundation

/// What a folder's stream reported at once. The pointers hold only during the call that gets them.
public struct FolderEvents {
  public let count: Int
  public let paths: UnsafePointer<UnsafePointer<CChar>>
  public let flags: UnsafePointer<UInt32>

  public init(
    count: Int, paths: UnsafePointer<UnsafePointer<CChar>>, flags: UnsafePointer<UInt32>
  ) {
    self.count = count
    self.paths = paths
    self.flags = flags
  }
}

/// A stream of events under way.
public struct FolderEventStream: Sendable {
  /// Ends the stream. It is called once.
  public let end: @Sendable () -> Void

  public init(end: @escaping @Sendable () -> Void) {
    self.end = end
  }
}

/// What a `FolderWatcher` is built from. A test supplies streams it feeds itself and a clock it
/// advances by hand.
public struct FolderWatching: Sendable {
  /// Starts a stream on a folder's real path, or returns nil when none can be started. It can block
  /// for as long as the folder's mount takes to answer, so it never runs on the main thread.
  public typealias Open =
    @Sendable (_ realPath: String, _ deliver: @escaping @Sendable (FolderEvents) -> Void)
    -> FolderEventStream?

  public var open: Open
  public var clock: any WatchClock

  /// Runs the end of a stream somewhere that nothing waits on.
  public var retire: @Sendable (_ end: @escaping @Sendable () -> Void) -> Void

  public init(
    open: @escaping Open, clock: any WatchClock,
    retire: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
  ) {
    self.open = open
    self.clock = clock
    self.retire = retire
  }

  /// FSEvents, the real clock, and a queue that ends at most 8 streams at once. A stream that ends
  /// on a mount that no longer answers can then hold one of those threads, and no more than 8.
  public static let system = FolderWatching(
    open: FSEventsFolderStream.open, clock: DispatchWatchClock(),
    retire: { end in FSEventsFolderStream.ending.addOperation(end) })
}

/// One FSEvents stream with an event for each file.
private enum FSEventsFolderStream {
  /// How long FSEvents gathers events before it delivers them.
  static let latency = 0.1

  static let events = DispatchQueue(label: "dev.uniterm.folder-events", qos: .userInitiated)

  static let ending: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "dev.uniterm.folder-events.ending"
    queue.maxConcurrentOperationCount = 8

    return queue
  }()

  private final class Receiver: Sendable {
    let deliver: @Sendable (FolderEvents) -> Void

    init(_ deliver: @escaping @Sendable (FolderEvents) -> Void) {
      self.deliver = deliver
    }
  }

  /// A stream is ended once, on one thread, and nothing else uses the reference after it started.
  private struct Reference: @unchecked Sendable {
    let stream: FSEventStreamRef
  }

  static let open: FolderWatching.Open = { path, deliver in
    let receiver = Unmanaged.passRetained(Receiver(deliver))

    // The stream owns the receiver, and lets it go when the stream is released.
    var context = FSEventStreamContext(
      version: 0, info: receiver.toOpaque(), retain: nil,
      release: { info in
        if let info { Unmanaged<Receiver>.fromOpaque(info).release() }
      }, copyDescription: nil)

    let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
      guard let info else { return }

      let receiver = Unmanaged<Receiver>.fromOpaque(info).takeUnretainedValue()

      receiver.deliver(
        FolderEvents(
          count: count, paths: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self),
          flags: flags))
    }

    // Without the root flag, a folder that is removed or renamed reports nothing of itself.
    let options = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot

    guard
      let stream = FSEventStreamCreate(
        nil, callback, &context, [path] as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
        FSEventStreamCreateFlags(options))
    else {
      receiver.release()
      return nil
    }

    FSEventStreamSetDispatchQueue(stream, events)

    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      return nil
    }

    let reference = Reference(stream: stream)

    return FolderEventStream {
      FSEventStreamStop(reference.stream)
      FSEventStreamInvalidate(reference.stream)
      FSEventStreamRelease(reference.stream)
    }
  }
}
