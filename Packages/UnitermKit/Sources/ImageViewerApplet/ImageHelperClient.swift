import Darwin
import Foundation
import HelperHost
import ImageViewerModel
import ImageWire

/// Why the pane opens a file: to show it, to have it ready for the next step, or to decode it
/// beside the one on screen before it takes its place.
enum OpenRole: Equatable, Sendable {
  case display
  case prefetch
  case aside
}

/// What the client tells the pane.
enum HelperEvent: Equatable, Sendable {
  case types([String])
  case opened(SourceInfo)

  /// The helper opened a file the pane asked for ahead of time. The pane decides what to decode.
  case prefetchOpened(SourceInfo)

  /// A prefetch decode that was waiting for the helper was replaced or dropped before it was sent.
  /// The ID is the request's.
  case prefetchDropped(UInt32)

  /// The helper could not open a file the pane asked for ahead of time.
  case prefetchOpenFailed(UInt32, String)

  /// The helper opened the file the pane loads beside the one it shows.
  case asideOpened(SourceInfo)

  /// The helper could not open the file the pane loads beside the one it shows.
  case asideOpenFailed(UInt32, FailureKind, String)

  /// An aside decode that was waiting for the helper was replaced before it was sent. The ID is
  /// the request's.
  case asideDropped(UInt32)

  /// A decoded image that matched its request. The pane builds the bitmap from the bytes.
  case image(DecodeRequest, ImageHeader, Data)

  /// The helper declined a request or an open and kept running.
  case failed(DecodeRequest?, FailureKind, String)

  /// The decode was not started because a memory limit would be passed.
  case refused(DecodeRequest, String)

  /// The helper is gone. The request in flight, if any, was lost with it.
  case ended(HelperEnd, lost: DecodeRequest?)

  /// The helper is gone, or dropped the sources this tab had opened, and the loss was not the
  /// tab's own. The tab keeps what it shows and opens its source again when it next needs it.
  case sourcesLost

  /// The request left the queue for the helper, which is when its time bound starts.
  case sent(DecodeRequest)
}

extension HelperLocation {
  /// The image decoder in the app bundle. A debug build honors `UNITERM_IMAGE_HELPER`.
  static var bundledImageDecoder: HelperLocation {
    bundled(named: "ImageDecoder", debugOverride: "UNITERM_IMAGE_HELPER")
  }
}

/// Tuning for one client. Tests shorten the times and the cap to reach each limit.
struct HelperSettings: Sendable {
  var location: HelperLocation
  var reaping = HelperReaping.system
  var timeBound: Duration = ImageHelperPolicy.decodeTimeBound

  /// How often a request in flight is probed and its footprint read.
  var probeInterval: Duration = .milliseconds(250)

  /// How long a ping may go unanswered before the helper counts as stopped.
  var pongGrace: Duration = .seconds(3)

  /// Whether probes wait for the helper's first frame. Only tests set it, since they shorten the
  /// pong grace to reach a limit fast. On a loaded machine, a helper's start, or a stand-in shell's,
  /// can take longer than that short grace. The watchdog would then end it as unresponsive before
  /// the frame under test arrived. The app keeps the full grace, so it never sets it.
  var holdsProbesUntilFirstFrame = false

  var footprintCap = ImageHelperPolicy.perHelperCap
  var maxImageBytes = 512 << 20
}

/// One tab's view of its pane's image helper.
///
/// The client keeps what is the tab's own: the source it shows, whether it shows more than a fit,
/// and the callback for what the helper tells it. The process, the queue, the sources the helper
/// keeps, and the liveness checks belong to `ImageHelperConnection`, which every tab of a pane
/// shares. A client built from settings makes a connection of its own, so a lone client works as a
/// pane with one tab.
@MainActor
final class ImageHelperClient {
  var onEvent: ((HelperEvent) -> Void)?

  let connection: ImageHelperConnection
  private(set) var channel = 0

  /// The source the tab shows. Its info is in the connection's mirror once the helper has opened it.
  private(set) var displaySource: UInt32 = 0

  init(settings: HelperSettings, budget: ImageHelperBudget) {
    connection = ImageHelperConnection(settings: settings, budget: budget)
    channel = connection.attach(self)
  }

  /// A client for one more tab of the pane that owns `connection`.
  init(connection: ImageHelperConnection) {
    self.connection = connection
    channel = connection.attach(self)
  }

  /// The helper's footprint now, for tests that check it lets go of what it sent.
  var currentFootprint: Int? { connection.currentFootprint }

  /// The most the helper's footprint has been, for tests that measure a decode.
  var peakFootprint: Int? { connection.peakFootprint }

  /// The most bytes the reader accepts for an image body now.
  var imageReadLimit: Int { connection.imageReadLimit }

  var isRunning: Bool { connection.isRunning }
  var processID: pid_t? { connection.processID }
  var source: SourceInfo? { info }
  var activePumps: Int { connection.activePumps }
  var decodesSent: Int { connection.decodesSent }
  var lastFootprint: Int? { connection.lastFootprint }
  var types: [String]? { connection.types }
  var timeBound: Duration { connection.timeBound }

  var outputSpaces: [UInt32: OutputSpace] {
    get { connection.outputSpaces }
    set { connection.outputSpaces = newValue }
  }

  /// True while a prefetch decode is the one in flight.
  var prefetchInFlight: Bool { connection.queue.inFlight(of: channel)?.kind == .prefetch }

  /// Whether the tab shows more than a fit. A tab that does is never prefetched for.
  var isZoomedPastFit = false {
    didSet {
      guard isZoomedPastFit != oldValue else { return }

      let waiting = connection.queue.pending(of: channel)

      connection.setZoomedPastFit(isZoomedPastFit, channel: channel)
      reportDropped(waiting)
    }
  }

  /// Makes this tab the one on screen. Its waiting request goes first from here on.
  func select() {
    connection.select(channel: channel)
  }

  private var info: SourceInfo? { connection.infos[displaySource] }

  /// Offers `request` to the queue. A prefetch it was holding that the request replaced is
  /// reported, since nothing else would tell the tab it will never be decoded.
  private func submit(_ request: DecodeRequest) {
    let waiting = connection.queue.pending(of: channel)

    connection.submit(request, channel: channel)
    reportDropped(waiting)
  }

  private func reportDropped(_ waiting: DecodeRequest?) {
    guard let waiting, waiting.kind == .prefetch || waiting.kind == .aside,
      connection.queue.pending(of: channel)?.id != waiting.id,
      connection.queue.inFlight(of: channel)?.id != waiting.id
    else { return }

    onEvent?(waiting.kind == .aside ? .asideDropped(waiting.id) : .prefetchDropped(waiting.id))
  }

  /// Starts the helper if it is not running, and returns whether it is.
  @discardableResult
  func ensureRunning() -> Bool {
    connection.ensureRunning(for: channel)
  }

  /// Opens `file` in the helper. A display open makes it the source the tab shows, and anything
  /// the tab shows from an earlier source is stale. A prefetch or an aside open leaves the shown
  /// source alone.
  /// Returns the source ID, or nil when the helper could not start or the descriptor could not go.
  @discardableResult
  func open(_ file: OpenedImageFile, role: OpenRole = .display) -> UInt32? {
    let keeping: UInt32 = role == .display ? 0 : displaySource
    let previous = displaySource

    guard let id = connection.open(file, role: role, channel: channel, keeping: keeping) else {
      displaySource = role == .display ? previous : displaySource
      return nil
    }

    if role == .display { displaySource = id }

    return id
  }

  /// Forgets the source the tab was about to show, so its open answers nothing. A request waiting
  /// to be sent goes. One already in flight may finish, and the tab drops its answer.
  func dropDisplay() {
    cancelPending()
    displaySource = 0
  }

  /// Shows a source the helper opened earlier, as when the tab steps to an image it already holds.
  /// Returns false when the helper no longer keeps it.
  func select(source: UInt32) -> Bool {
    guard connection.infos[source] != nil else { return false }

    displaySource = source

    return true
  }

  /// Asks for the fit decode of a source that is not the one on screen. Returns false when the
  /// scheduler drops the request, as it does for a tab zoomed past fit or one with a request
  /// already waiting.
  @discardableResult
  func prefetch(_ opened: SourceInfo, maxPixel: Int) -> UInt32? {
    guard connection.infos[opened.source] != nil, connection.isRunning else { return nil }

    let request = DecodeRequest(
      id: connection.nextRequestID(), source: opened.source, maxPixel: maxPixel, frame: 0,
      kind: .prefetch)

    submit(request)

    return isOutstanding(request) ? request.id : nil
  }

  /// Asks for the fit decode of the source an aside open made, at the priority of a still. Returns
  /// nil when the queue does not take the request, as when a still is already waiting. The tab
  /// asks again once the helper has answered something.
  ///
  /// `asking` is told the request's number before the request goes, since a send and a refusal are
  /// reported during this call.
  @discardableResult
  func decodeAside(
    _ opened: SourceInfo, maxPixel: Int, asking: (UInt32) -> Void = { _ in }
  ) -> UInt32? {
    guard connection.infos[opened.source] != nil, connection.isRunning else { return nil }

    let request = DecodeRequest(
      id: connection.nextRequestID(), source: opened.source, maxPixel: maxPixel, frame: 0,
      kind: .aside)

    asking(request.id)
    submit(request)

    return isOutstanding(request) ? request.id : nil
  }

  private func isOutstanding(_ request: DecodeRequest) -> Bool {
    connection.queue.inFlight(of: channel)?.id == request.id
      || connection.queue.pending(of: channel)?.id == request.id
  }

  /// True while the helper keeps `source`, as far as the client knows.
  func holds(source: UInt32) -> Bool {
    connection.holds(source: source)
  }

  /// Asks for `frame` of the current source with the longer side at most `maxPixel`. Returns the
  /// request, or nil when the source is not open.
  @discardableResult
  func decode(maxPixel: Int, frame: Int, kind: DecodeRequest.Kind) -> DecodeRequest? {
    guard let info, connection.isRunning else { return nil }

    let request = DecodeRequest(
      id: connection.nextRequestID(), source: info.source, maxPixel: maxPixel, frame: frame,
      kind: kind)

    submit(request)

    return request
  }

  /// Asks for a rectangle of the zoomed image. A tile already waiting is replaced, so only the newest
  /// viewport's request is ever sent after the one in flight. Returns nil when the source is not
  /// open.
  @discardableResult
  func decodeRegion(_ region: TileRegion) -> DecodeRequest? {
    guard let info, connection.isRunning else { return nil }

    let request = DecodeRequest(
      id: connection.nextRequestID(), source: info.source, maxPixel: region.level, frame: 0,
      kind: .tile, region: region)

    submit(request)

    return request
  }

  /// The tile in flight or waiting, if there is one. The tab does not ask twice for it.
  var tileRegionsOutstanding: [TileRegion] {
    [connection.queue.inFlight(of: channel), connection.queue.pending(of: channel)]
      .compactMap { $0?.kind == .tile ? $0?.region : nil }
  }

  /// The frame requests in flight or waiting, so the tab does not ask for one twice.
  var outstandingFrames: [DecodeRequest] {
    [connection.queue.inFlight(of: channel), connection.queue.pending(of: channel)]
      .compactMap { $0?.kind == .frame ? $0 : nil }
  }

  /// The frame request waiting for the helper, if one is.
  var pendingFrame: DecodeRequest? {
    let waiting = connection.queue.pending(of: channel)

    return waiting?.kind == .frame ? waiting : nil
  }

  var tileInFlightRegion: TileRegion? {
    let flying = connection.queue.inFlight(of: channel)

    return flying?.kind == .tile ? flying?.region : nil
  }

  /// True while any request of this tab is in flight or waiting.
  var hasRequestOutstanding: Bool {
    connection.queue.inFlight(of: channel) != nil || connection.queue.pending(of: channel) != nil
  }

  /// Tells the helper to drop the decode it keeps for tiles of the shown source. A tile waiting to
  /// be sent is dropped too.
  func releaseLevel() {
    if connection.queue.pending(of: channel)?.kind == .tile { cancelPending() }

    connection.release(source: displaySource)
  }

  /// Drops the waiting request without touching the one in flight.
  func cancelPending() {
    connection.dropWaiting(of: channel)
  }

  /// Ends the tab's use of the helper, as when the tab or the pane closes. The helper ends with its
  /// last client.
  func shutdown() {
    onEvent = nil
    connection.detach(channel: channel)
  }

  static func levelBytes(longerSide: Int, native: PixelSize, space: OutputSpace?) -> Int {
    ImageHelperConnection.levelBytes(longerSide: longerSide, native: native, space: space)
  }
}
