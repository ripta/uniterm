import Foundation

/// A rectangle of a decode level that a tile request asks for.
public struct TileRegion: Equatable, Sendable {
  /// The longer side of the decode the rectangle is cut from, in pixels.
  public var level: Int
  public var x: Int
  public var y: Int
  public var width: Int
  public var height: Int

  public init(level: Int, x: Int, y: Int, width: Int, height: Int) {
    self.level = level
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}

/// One decode the pane asks its helper for.
public struct DecodeRequest: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// The image the user is looking at, at the size it shows.
    case still

    /// The next frame of an animation. It yields to a still.
    case frame

    /// The next image in the stepping direction, at fit size, while nothing else waits. It yields
    /// to every other kind.
    case prefetch

    /// A tile of the zoomed image. It yields to a still, and replaces a waiting frame or prefetch.
    case tile

    /// The first decode of a file the pane loads beside the one it shows. It runs at the priority
    /// of a still, so a zoomed pane decodes it too. It never replaces another waiting decode, and
    /// the pane's own requests replace it, which the pane learns of through the client.
    case aside
  }

  public var id: UInt32
  public var source: UInt32
  public var maxPixel: Int
  public var frame: Int
  public var kind: Kind

  /// The rectangle a tile request asks for. Nil for every other kind.
  public var region: TileRegion?

  public init(
    id: UInt32, source: UInt32, maxPixel: Int, frame: Int, kind: Kind, region: TileRegion? = nil
  ) {
    self.id = id
    self.source = source
    self.maxPixel = maxPixel
    self.frame = frame
    self.kind = kind
    self.region = region
  }
}

/// Latest-wins scheduling for one helper. At most one decode is in flight and one waits. A decode
/// cannot be cancelled without killing the helper, so a newer request replaces the waiting one and
/// never the one in flight.
///
/// A frame request never replaces a waiting still, so an animation cannot starve a resize or a
/// step. A frame request that finds a still waiting is dropped, and the player asks again.
///
/// A tile request never replaces a waiting still, so a step or a resize is not held up by the tiles
/// of the image the pane is leaving. It replaces any other waiting request, so the newest viewport
/// wins and tiles for a viewport the user has left are never sent.
///
/// An aside decode takes the idle slot, or the waiting slot when it is empty or holds a prefetch.
/// Any other request replaces a waiting aside decode. A pane zoomed past fit still decodes it.
///
/// A prefetch takes the idle slot only. It waits behind the decode in flight when nothing else
/// waits, and any other request replaces it. A prefetch that finds another request waiting is
/// dropped. A pane zoomed past fit never prefetches, so the owner sets `isZoomedPastFit` and the
/// scheduler refuses prefetches while it holds.
public struct RequestScheduler: Sendable, Equatable {
  public private(set) var inFlight: DecodeRequest?
  public private(set) var pending: DecodeRequest?

  /// Whether the pane shows more than a fit. Turning it on drops a waiting prefetch.
  public var isZoomedPastFit = false {
    didSet {
      if isZoomedPastFit, pending?.kind == .prefetch { pending = nil }
    }
  }

  public init() {}

  /// Offers a request. Returns the request to send now, or nil when it waits or is dropped.
  public mutating func submit(_ request: DecodeRequest) -> DecodeRequest? {
    if request.kind == .prefetch {
      guard !isZoomedPastFit else { return nil }

      guard inFlight != nil else {
        inFlight = request
        return request
      }

      if pending == nil { pending = request }

      return nil
    }

    if request.kind == .aside {
      guard inFlight != nil else {
        inFlight = request
        return request
      }

      if pending == nil || pending?.kind == .prefetch { pending = request }

      return nil
    }

    guard inFlight != nil else {
      inFlight = request
      return request
    }

    pending = Self.waiting(after: request, replacing: pending, isZoomedPastFit: isZoomedPastFit)

    return nil
  }

  /// The request that waits once `request` is offered while a decode is in flight and `pending`
  /// waits. It is the rule of the waiting slot, so a pane with several tabs applies it to each tab's
  /// slot and gets the same answers as a pane with one.
  public static func waiting(
    after request: DecodeRequest, replacing pending: DecodeRequest?, isZoomedPastFit: Bool
  ) -> DecodeRequest? {
    switch request.kind {
    case .prefetch:
      guard !isZoomedPastFit else { return pending }

      return pending ?? request

    case .aside:
      return pending == nil || pending?.kind == .prefetch ? request : pending

    case .frame, .tile:
      return pending?.kind == .still ? pending : request

    case .still:
      return request
    }
  }

  /// The decode in flight is done, answered or failed. Returns the waiting request to send next.
  public mutating func finish() -> DecodeRequest? {
    inFlight = pending
    pending = nil

    return inFlight
  }

  /// Forgets both requests, as when the helper dies.
  public mutating func reset() {
    inFlight = nil
    pending = nil
  }

  public var isIdle: Bool { inFlight == nil && pending == nil }
}

/// The decodes of every tab of a pane, for the pane's one helper.
///
/// One decode is in flight at a time, and it cannot be cancelled without ending the helper. Each tab,
/// called a channel here, has one waiting slot that follows `RequestScheduler`'s replacement rules,
/// so a tab's newest request replaces its own waiting one and never another tab's.
///
/// When the decode in flight ends, the selected channel's waiting request goes next. A hidden
/// channel's request goes behind it, and the hidden channel that has waited longest goes first. A
/// request that was passed over `agingBound` times goes before the selected channel's, so a
/// selected animation cannot starve a hidden tab's `show` until its time bound fails it.
public struct PaneRequestQueue: Sendable, Equatable {
  /// How many times a hidden channel's waiting request may be passed over before it goes first.
  public static let agingBound = 8

  public struct Entry: Sendable, Equatable {
    public var channel: Int
    public var request: DecodeRequest
  }

  private struct Slot: Sendable, Equatable {
    var request: DecodeRequest
    var stamp: Int
    var passedOver = 0
  }

  public private(set) var inFlight: Entry?

  /// The channel whose waiting request goes first. Nil when no channel is on screen.
  public var selected: Int?

  private var slots: [Int: Slot] = [:]
  private var zoomed: Set<Int> = []
  private var clock = 0

  public init() {}

  public var isIdle: Bool { inFlight == nil && slots.isEmpty }

  /// The request `channel` has waiting, if it has one.
  public func pending(of channel: Int) -> DecodeRequest? {
    slots[channel]?.request
  }

  /// The channel's request in flight, if the decode in flight is its own.
  public func inFlight(of channel: Int) -> DecodeRequest? {
    inFlight?.channel == channel ? inFlight?.request : nil
  }

  /// Every request waiting, with its channel.
  public var waiting: [Entry] {
    slots.map { Entry(channel: $0.key, request: $0.value.request) }
      .sorted { $0.channel < $1.channel }
  }

  /// Whether the channel shows more than a fit. A channel that does never prefetches. Turning it on
  /// drops the channel's waiting prefetch.
  public mutating func setZoomedPastFit(_ value: Bool, channel: Int) {
    if value {
      zoomed.insert(channel)

      if slots[channel]?.request.kind == .prefetch { slots[channel] = nil }
    } else {
      zoomed.remove(channel)
    }
  }

  /// Offers a request for `channel`. Returns the entry to send now, or nil when it waits or is
  /// dropped.
  public mutating func submit(_ request: DecodeRequest, channel: Int) -> Entry? {
    let busy = inFlight != nil
    let isZoomed = zoomed.contains(channel)

    if request.kind == .prefetch, isZoomed { return nil }

    guard busy else {
      let entry = Entry(channel: channel, request: request)

      inFlight = entry

      return entry
    }

    let before = slots[channel]
    let after = RequestScheduler.waiting(
      after: request, replacing: before?.request, isZoomedPastFit: isZoomed)

    guard let after else {
      slots[channel] = nil
      return nil
    }

    if let before, before.request == after {
      return nil
    }

    // A request that replaces a waiting one keeps its place in line, so replacing never restarts the
    // wait that aging counts.
    if var kept = before {
      kept.request = after
      slots[channel] = kept
    } else {
      clock += 1
      slots[channel] = Slot(request: after, stamp: clock)
    }

    return nil
  }

  /// The decode in flight is done, answered or failed. Returns the request to send next.
  public mutating func finish() -> Entry? {
    inFlight = nil

    guard let channel = nextChannel() else { return nil }

    for other in slots.keys where other != channel { slots[other]?.passedOver += 1 }

    let slot = slots.removeValue(forKey: channel)

    inFlight = slot.map { Entry(channel: channel, request: $0.request) }

    return inFlight
  }

  private func nextChannel() -> Int? {
    let aged = slots.filter { $0.value.passedOver >= Self.agingBound }
      .min { ($0.value.stamp, $0.key) < ($1.value.stamp, $1.key) }

    if let aged { return aged.key }

    if let selected, slots[selected] != nil { return selected }

    return slots.min { ($0.value.stamp, $0.key) < ($1.value.stamp, $1.key) }?.key
  }

  /// Drops the request `channel` has waiting. The decode in flight stays.
  public mutating func dropWaiting(of channel: Int) {
    slots[channel] = nil
  }

  /// Forgets a channel, as when its tab closes. Its decode in flight stays, since only the helper's
  /// end cancels it.
  public mutating func remove(channel: Int) {
    slots[channel] = nil
    zoomed.remove(channel)

    if selected == channel { selected = nil }
  }

  /// Forgets every request, as when the helper dies.
  public mutating func reset() {
    inFlight = nil
    slots = [:]
  }
}
