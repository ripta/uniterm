import Foundation

/// One click on a live scene: where it landed in the scene's own coordinates, the revision it hit,
/// and the topmost clickable shape there, or nil when it hit none.
public struct CanvasClick: Equatable, Sendable {
  public let x: Double
  public let y: Double
  public let revision: Int
  public let shape: String?

  public init(x: Double, y: Double, revision: Int, shape: String?) {
    self.x = x
    self.y = y
    self.revision = revision
    self.shape = shape
  }
}

/// The clicks one program has not read yet, oldest first, in a bounded queue.
///
/// Each click takes the next position, starting at 1, and positions only grow. A reader names the
/// last position it read as its cursor, and cursor 0 reads from the oldest click the queue holds.
/// Past the bound the oldest click goes, and a reader learns how many went after its cursor before
/// it could read them.
///
/// It is pure, so a test drives the bound without a view.
public struct CanvasClickQueue: Equatable, Sendable {
  public let capacity: Int

  private var clicks: [CanvasClick] = []

  /// The position of the newest click, or 0 before the first.
  public private(set) var newest: UInt64 = 0

  public init(capacity: Int = CanvasLimits.maxQueuedClicks) {
    precondition(capacity > 0, "a click queue holds at least one click")

    self.capacity = capacity
  }

  /// How many clicks the queue holds now.
  public var count: Int { clicks.count }

  /// The position of the oldest click the queue holds, or the position the next click takes when
  /// it holds none.
  public var oldest: UInt64 { newest + 1 - UInt64(clicks.count) }

  /// Adds a click at the next position. Past the bound, the oldest click goes.
  public mutating func append(_ click: CanvasClick) {
    newest += 1
    clicks.append(click)

    if clicks.count > capacity { clicks.removeFirst(clicks.count - capacity) }
  }

  /// True when a click came after `cursor`, read or dropped.
  public func hasNews(after cursor: UInt64) -> Bool { newest > cursor }

  /// How many clicks after `cursor` went before anyone could read them.
  public func dropped(after cursor: UInt64) -> Int {
    oldest > cursor + 1 ? Int(oldest - cursor - 1) : 0
  }

  /// The clicks after `cursor`, oldest first and at most `max` of them, and the cursor that reads
  /// on from the last one. With nothing after `cursor`, the cursor stays as it was.
  public func read(after cursor: UInt64, max: Int = CanvasLimits.maxClicksPerReply) -> (
    clicks: [CanvasClick], cursor: UInt64
  ) {
    guard newest > cursor else { return ([], cursor) }

    let first = Swift.max(cursor + 1, oldest)
    let start = Int(first - oldest)
    let taken = Array(clicks[start..<Swift.min(clicks.count, start + max)])

    return (taken, first + UInt64(taken.count) - 1)
  }
}
