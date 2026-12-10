import Foundation

/// A tab the user closed, as undo needs it. The stamp orders it against every other close in the
/// window. The index is where the tab sat. The record holds what the tab saves, and no content.
public struct ClosedViewerTab<Record: Codable & Equatable & Sendable>: Codable, Equatable,
  Sendable
{
  public var stamp: UInt64
  public var index: Int
  public var title: String
  public var record: Record

  public init(stamp: UInt64, index: Int, title: String, record: Record) {
    self.stamp = stamp
    self.index = index
    self.title = title
    self.record = record
  }
}

/// The tabs a viewer remembers for Reopen Closed Tab, newest first. It holds at most `depth` of
/// them, and a close past that forgets the oldest.
public struct ClosedViewerTabs<Record: Codable & Equatable & Sendable>: Equatable, Sendable {
  public typealias Tab = ClosedViewerTab<Record>

  /// The most closed tabs a pane remembers. A policy value with no setting, equal to the window's
  /// pane undo depth.
  public static var depth: Int { 20 }

  public private(set) var items: [Tab]

  /// A list that holds `items`, newest first, cut to the depth.
  public init(_ items: [Tab] = []) {
    self.items = Array(items.prefix(Self.depth))
  }

  public var isEmpty: Bool { items.isEmpty }

  public var stamps: [UInt64] { items.map(\.stamp) }

  /// Remembers `tab` as the newest.
  public mutating func record(_ tab: Tab) {
    items.insert(tab, at: 0)

    if items.count > Self.depth { items.removeLast(items.count - Self.depth) }
  }

  public func entry(stamp: UInt64) -> Tab? {
    items.first { $0.stamp == stamp }
  }

  public mutating func remove(stamp: UInt64) {
    items.removeAll { $0.stamp == stamp }
  }

  /// The start of a reopen for a viewer whose tab needs no start directory.
  public func beginReopen(stamp: UInt64) -> TabReopenStart {
    guard let entry = entry(stamp: stamp) else { return .missing }

    return .noDirectory(title: entry.title)
  }
}
