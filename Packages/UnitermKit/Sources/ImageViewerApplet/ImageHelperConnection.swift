import Darwin
import Foundation
import HelperHost
import ImageViewerModel
import ImageWire
import os

/// One pane's connection to its image helper, shared by every tab of the pane.
///
/// The helper starts when the pane first needs it. The connection sends one open and one decode at a
/// time, validates every reply against the request, and watches the request in flight. A crash, a
/// stopped process, a decode past the time bound, and a footprint past the cap each end the pane's
/// helper. The next request starts a fresh one.
///
/// Each tab talks through its own `ImageHelperClient`, which names the tab's channel. The
/// connection routes every reply to the channel that asked. Decodes wait in `PaneRequestQueue`, the
/// selected tab's first. An open from a tab that is not on screen waits until no other tab has an
/// open or a first still outstanding, so a drop of many files decodes each file before the helper's
/// limit on open sources drops the first ones.
@MainActor
final class ImageHelperConnection {
  private let settings: HelperSettings
  private let budget: ImageHelperBudget
  private let owner: Int

  private var process: HelperProcess?
  private var generation = 0
  private(set) var queue = PaneRequestQueue()
  private var sourceID: UInt32 = 0

  /// The sources the helper has opened and still keeps, with what it said about each. It mirrors
  /// the helper's own limit, so a source the helper dropped is gone here too. The mirror follows
  /// the helper's order of use: an open and a decode touch a source, and selecting one does not,
  /// since the helper never hears of a selection. An open that the helper has not answered yet
  /// already counts, because the helper orders requests as they arrive.
  private(set) var infos: [UInt32: SourceInfo] = [:]
  private var recentSources: [UInt32] = []

  /// The output space each source last decoded in, which sizes the level a zoom would hold.
  var outputSpaces: [UInt32: OutputSpace] = [:]

  private struct Opening {
    var id: UInt32
    var role: OpenRole
    var channel: Int
  }

  private struct DeferredOpen {
    var id: UInt32
    var role: OpenRole
    var channel: Int
    var keeping: UInt32
    var file: OpenedImageFile
  }

  private var openingSources: [Opening] = []
  private var deferredOpens: [DeferredOpen] = []
  private var liveness: HelperLiveness
  private var watchdog: Task<Void, Never>?

  /// The generation whose helper has sent anything, framed or not.
  private var heardGeneration: Int?

  private var requestCounter: UInt32 = 0
  private var expectation: ImageExpectation?

  private final class Member {
    weak var client: ImageHelperClient?

    init(_ client: ImageHelperClient) {
      self.client = client
    }
  }

  private var members: [Int: Member] = [:]
  private var channelCounter = 0

  /// The tab whose request started the helper, so a failure to start it reaches that tab.
  private var starter: Int?

  private let readLimit: OSAllocatedUnfairLock<Int>

  private static let owners = OSAllocatedUnfairLock(initialState: 0)

  /// How many tasks still read a helper's events. Each helper has one, and it ends when the helper
  /// is gone.
  private(set) var activePumps = 0

  /// How many decode requests reached the helper. A step to an image the pane already holds adds
  /// none.
  private(set) var decodesSent = 0

  /// The footprint last read, which tests report as the helper's resting size.
  private(set) var lastFootprint: Int?

  /// Types the helper listed at hello, once it has.
  private(set) var types: [String]?

  init(settings: HelperSettings, budget: ImageHelperBudget) {
    self.settings = settings
    self.budget = budget
    self.liveness = HelperLiveness(
      timeBound: settings.timeBound, pongGrace: settings.pongGrace,
      footprintCap: settings.footprintCap)
    self.readLimit = OSAllocatedUnfairLock(initialState: 0)
    self.owner = Self.owners.withLock {
      $0 += 1
      return $0
    }
  }

  var timeBound: Duration { settings.timeBound }
  var maxImageBytes: Int { settings.maxImageBytes }

  var currentFootprint: Int? { process?.footprint() }
  var peakFootprint: Int? { process?.peakFootprint() }
  var imageReadLimit: Int { readLimit.withLock { $0 } }
  var isRunning: Bool { process != nil }
  var processID: pid_t? { process?.pid }

  /// How many tabs talk through the connection.
  var clientCount: Int { members.values.filter { $0.client != nil }.count }

  /// How many opens wait for the helper to be free of other tabs' work.
  var deferredOpenCount: Int { deferredOpens.count }

  // MARK: Members

  /// Gives a client its channel. The first client is the selected one until the pane says otherwise.
  func attach(_ client: ImageHelperClient) -> Int {
    channelCounter += 1
    members[channelCounter] = Member(client)

    if queue.selected == nil { queue.selected = channelCounter }

    return channelCounter
  }

  /// Takes a client out, as when its tab closes. Its waiting requests and opens go. A decode it has
  /// in flight finishes, and its answer is dropped. The helper ends once no client is left.
  func detach(channel: Int) {
    members[channel] = nil
    queue.remove(channel: channel)
    deferredOpens.removeAll { $0.channel == channel }

    if members.isEmpty {
      shutdownProcess()
    } else {
      pumpDeferredOpens()
    }
  }

  /// Makes `channel` the tab on screen. Its waiting request goes first, and its deferred opens go
  /// at once.
  func select(channel: Int) {
    queue.selected = channel
    pumpDeferredOpens()
  }

  /// True when `channel` is the tab on screen.
  private func isSelected(_ channel: Int) -> Bool { queue.selected == channel }

  private func client(for channel: Int) -> ImageHelperClient? {
    members[channel]?.client
  }

  private func deliver(_ event: HelperEvent, to channel: Int) {
    client(for: channel)?.onEvent?(event)
  }

  private func deliverToAll(_ event: HelperEvent) {
    for channel in members.keys.sorted() { deliver(event, to: channel) }
  }

  // MARK: Starting

  /// Starts the helper if it is not running, and returns whether it is. `channel` is the tab whose
  /// request needs it.
  @discardableResult
  func ensureRunning(for channel: Int? = nil) -> Bool {
    if process != nil { return true }

    starter = channel

    guard let url = settings.location.url else {
      end(.unavailable("The image decoder is missing from this copy of uniterm."), lost: nil)
      return false
    }

    do {
      let spawned = try HelperProcess.spawn(executable: url, reaping: settings.reaping)
      generation += 1

      let current = generation
      let stream = AsyncStream<HelperRead<HelperMessage>>.makeStream()
      let limit = readLimit

      spawned.startReading(
        threadName: "uniterm.image-helper.reader",
        bodyLimit: { HelperMessage.bodyLimit(type: $0, maxImageBytes: limit.withLock { $0 }) },
        decode: HelperMessage.decode(type:body:),
        deliver: { event in
          stream.continuation.yield(event)

          switch event {
          case .exitDelayed, .exited: stream.continuation.finish()
          case .message, .violation, .closed: break
          }
        })

      process = spawned
      types = nil
      activePumps += 1

      Task { @MainActor [weak self] in
        for await event in stream.stream {
          self?.handle(event, generation: current)
        }

        self?.activePumps -= 1
      }

      return sent(AppMessage.hello(version: ImageProtocol.version), on: spawned)
    } catch {
      end(.unavailable("The image decoder could not start (\(error))."), lost: nil)
      return false
    }
  }

  /// Sends `message` and returns whether it went. A send fails only once the helper's end of the
  /// socket has closed. The reader then reports why the helper ended: a bad frame it refused, or an
  /// exit. That report wins, so a send that loses the race to the reader's kill never hides a
  /// misbehaving helper behind "stopped answering". The kill makes sure the report comes.
  @discardableResult
  private func sent(
    _ message: AppMessage, on process: HelperProcess, descriptor: Int32? = nil
  ) -> Bool {
    do {
      try process.socket.send(message.frame(), descriptor: descriptor)

      return true
    } catch {
      process.kill()
      return false
    }
  }

  // MARK: Opening

  /// Opens `file` in the helper for the tab on `channel`. Returns the source ID, or nil when the
  /// helper could not start or the descriptor could not go. A display open makes it the source the
  /// tab shows, which the caller records. An open from a tab that is not on screen may wait, and
  /// still answers with its ID at once.
  func open(
    _ file: OpenedImageFile, role: OpenRole, channel: Int, keeping: UInt32
  ) -> UInt32? {
    guard ensureRunning(for: channel), process != nil else { return nil }

    sourceID &+= 1

    let id = sourceID

    if !isSelected(channel), !canSendHiddenOpen {
      deferredOpens.append(
        DeferredOpen(id: id, role: role, channel: channel, keeping: keeping, file: file))

      return id
    }

    return sendOpen(id: id, role: role, channel: channel, keeping: keeping, file: file) ? id : nil
  }

  /// True when no tab has an open or a first still outstanding.
  private var canSendHiddenOpen: Bool {
    guard openingSources.isEmpty, deferredOpens.isEmpty else { return false }

    let outstanding = [queue.inFlight?.request] + queue.waiting.map { Optional($0.request) }

    return !outstanding.contains { $0?.kind == .still }
  }

  private func sendOpen(
    id: UInt32, role: OpenRole, channel: Int, keeping: UInt32, file: OpenedImageFile
  ) -> Bool {
    guard let process else { return false }

    openingSources.append(Opening(id: id, role: role, channel: channel))
    touch(id, keeping: keeping)

    if !liveness.isBusy { markBusy() }

    return withExtendedLifetime(file) {
      sent(AppMessage.open(source: id, keeping: keeping), on: process, descriptor: file.descriptor)
    }
  }

  /// Sends deferred opens that no longer need to wait: the selected tab's, and the oldest other one
  /// once the helper has nothing of another tab outstanding.
  private func pumpDeferredOpens() {
    while process != nil, let index = nextDeferred() {
      let next = deferredOpens.remove(at: index)

      guard
        sendOpen(
          id: next.id, role: next.role, channel: next.channel, keeping: next.keeping,
          file: next.file)
      else { return }
    }
  }

  private func nextDeferred() -> Int? {
    if let selected = deferredOpens.firstIndex(where: { isSelected($0.channel) }) {
      return selected
    }

    guard !deferredOpens.isEmpty, openingSources.isEmpty else { return nil }

    let outstanding = [queue.inFlight?.request] + queue.waiting.map { Optional($0.request) }

    return outstanding.contains { $0?.kind == .still } ? nil : 0
  }

  /// Marks `source` as used last and forgets what the helper drops past its limit. The helper
  /// drops the oldest source other than `keeping`, so this does too, and the two stay in step.
  private func touch(_ source: UInt32, keeping: UInt32 = 0) {
    recentSources.removeAll { $0 == source }
    recentSources.append(source)

    while recentSources.count > ImageProtocol.retainedSources,
      let oldest = recentSources.first(where: { $0 != keeping && $0 != source })
    {
      recentSources.removeAll { $0 == oldest }
      infos[oldest] = nil
      outputSpaces[oldest] = nil
    }
  }

  /// True while the helper keeps `source`, as far as the connection knows.
  func holds(source: UInt32) -> Bool {
    infos[source] != nil
  }

  // MARK: Requests

  /// Offers a request. A request that goes at once is sent. The caller reports a waiting request
  /// that this one replaced.
  func submit(_ request: DecodeRequest, channel: Int) {
    if let entry = queue.submit(request, channel: channel) { send(entry) }
  }

  func nextRequestID() -> UInt32 {
    requestCounter &+= 1

    return requestCounter
  }

  func setZoomedPastFit(_ value: Bool, channel: Int) {
    queue.setZoomedPastFit(value, channel: channel)
  }

  func dropWaiting(of channel: Int) {
    queue.dropWaiting(of: channel)
  }

  /// Tells the helper to drop the decode it keeps for tiles of `source`.
  func release(source: UInt32) {
    guard let process, infos[source] != nil else { return }

    try? process.socket.send(AppMessage.release(source: source).frame())
  }

  // MARK: Sending

  private func predictedBytes(for request: DecodeRequest) -> Int {
    guard let info = infos[request.source] else { return 0 }

    let native = PixelSize(width: Int(info.width), height: Int(info.height))
    let longer = request.maxPixel > 0 ? min(request.maxPixel, native.longer) : native.longer
    let scale = Double(longer) / Double(max(native.longer, 1))
    let width = max(1, Int((Double(native.width) * scale).rounded(.up)))
    let height = max(1, Int((Double(native.height) * scale).rounded(.up)))

    return ImageLimits.byteCount(width: width, height: height, format: .rgbaF16) ?? Int.max
  }

  /// The bytes of the whole decode a tile is cut from. The helper holds it while it cuts, so it
  /// sets what the request may cost.
  ///
  /// The level is in the output space the source decoded in, which the pane learned from the fit
  /// decode. A space that is not known yet counts as sixteen-bit floats, the larger of the two.
  static func levelBytes(longerSide: Int, native: PixelSize, space: OutputSpace?) -> Int {
    let ratio = Double(longerSide) / Double(max(native.longer, 1))
    let width = max(1, Int((Double(native.width) * ratio).rounded(.up)))
    let height = max(1, Int((Double(native.height) * ratio).rounded(.up)))

    return ImageLimits.byteCount(width: width, height: height, format: space?.format ?? .rgbaF16)
      ?? Int.max
  }

  private func levelBytes(for region: TileRegion, of info: SourceInfo) -> Int {
    let native = PixelSize(width: Int(info.width), height: Int(info.height))

    return Self.levelBytes(
      longerSide: region.level, native: native, space: outputSpaces[info.source])
  }

  private func send(_ entry: PaneRequestQueue.Entry) {
    let request = entry.request

    guard let process, let info = infos[request.source] else {
      refuse(entry, lostSource: true)
      return
    }

    let region = request.region
    let held = region.map { levelBytes(for: $0, of: info) } ?? predictedBytes(for: request)
    let predicted = region.map { $0.width * $0.height * PixelFormat.rgbaF16.bytesPerPixel } ?? held
    let estimate = held.multipliedReportingOverflow(by: 2).partialValue + (64 << 20)

    guard held <= settings.maxImageBytes else {
      refuse(entry, "This image is past the size uniterm will decode for it.")
      return
    }

    guard budget.admits(owner: owner, estimate: estimate) else {
      refuse(entry, "Image decoding is using all the memory it may. Close an image pane.")
      return
    }

    touch(request.source)

    expectation = ImageExpectation(
      request: request.id, source: request.source, frame: UInt32(request.frame),
      maxPixel: request.maxPixel, sourceWidth: Int(info.width), sourceHeight: Int(info.height),
      byteCap: region == nil ? settings.maxImageBytes : predicted,
      region: region.map { ($0.width, $0.height) })

    readLimit.withLock { $0 = predicted }
    decodesSent += 1
    markBusy()

    let message: AppMessage

    if let region {
      message = .region(
        request: request.id, source: request.source, level: UInt32(region.level),
        x: UInt32(region.x), y: UInt32(region.y), width: UInt32(region.width),
        height: UInt32(region.height))
    } else {
      message = .decode(
        request: request.id, source: request.source, maxPixel: UInt32(request.maxPixel),
        frame: UInt32(request.frame))
    }

    deliver(.sent(request), to: entry.channel)
    sent(message, on: process)
  }

  /// Ends a request the helper will not get. A request whose source the helper dropped for another
  /// tab is not a failure of its tab. The tab is told its source is gone, and opens it again when it
  /// needs it.
  private func refuse(
    _ entry: PaneRequestQueue.Entry, _ text: String = "", lostSource: Bool = false
  ) {
    expectation = nil
    readLimit.withLock { $0 = 0 }

    let next = queue.finish()

    deliver(lostSource ? .sourcesLost : .refused(entry.request, text), to: entry.channel)

    if let next {
      send(next)
    } else if openingSources.isEmpty, queue.inFlight == nil {
      markIdle()
    }

    pumpDeferredOpens()
  }

  // MARK: Receiving

  private func handle(_ event: HelperRead<HelperMessage>, generation current: Int) {
    guard current == generation else { return }

    heardGeneration = current

    switch event {
    case .message(let message):
      handle(message)

    case .violation(let text):
      end(.misbehaved(text), lost: queue.inFlight)

    case .closed:
      break

    case .exitDelayed:
      end(.crashed("The image decoder stopped."), lost: queue.inFlight)

    case .exited(let status):
      end(
        .crashed("The image decoder \(HelperProcess.describe(status: status))."),
        lost: queue.inFlight)
    }
  }

  private func handle(_ message: HelperMessage) {
    switch message {
    case .hello:
      do {
        types = try HelperHandshake.validate(message)
      } catch {
        end(.versionMismatch, lost: nil)
        return
      }

      starter = nil

      if let types { deliverToAll(.types(types)) }

    case .opened(let opened):
      guard !openingSources.isEmpty else {
        end(.misbehaved("an unrequested open reply"), lost: queue.inFlight)
        return
      }

      let expected = openingSources.removeFirst()

      if openingSources.isEmpty && queue.inFlight == nil { markIdle() }

      guard opened.source == expected.id else {
        end(.misbehaved("an open reply for the wrong source"), lost: queue.inFlight)
        return
      }

      guard validate(opened) else {
        end(.misbehaved("a source with impossible dimensions"), lost: queue.inFlight)
        return
      }

      // The helper answers the open of a source that later opens already dropped. The mirror then
      // never held it, so the tab learns that its source is gone and opens it again.
      guard recentSources.contains(opened.source) else {
        deliver(.sourcesLost, to: expected.channel)
        pumpDeferredOpens()
        return
      }

      infos[opened.source] = opened

      switch expected.role {
      case .display:
        if client(for: expected.channel)?.displaySource == opened.source {
          deliver(.opened(opened), to: expected.channel)
        }

      case .prefetch:
        deliver(.prefetchOpened(opened), to: expected.channel)

      case .aside:
        deliver(.asideOpened(opened), to: expected.channel)
      }

      pumpDeferredOpens()

    case .image(let header, let pixels):
      guard let entry = queue.inFlight, let expectation,
        expectation.request == header.request
      else {
        end(.misbehaved("an image nobody asked for"), lost: queue.inFlight)
        return
      }

      do {
        try expectation.validate(header, pixels: pixels)
      } catch {
        end(.misbehaved("\(error)"), lost: entry)
        return
      }

      self.expectation = nil

      if infos[header.source] != nil { outputSpaces[header.source] = header.space }

      completeDecode()
      deliver(.image(entry.request, header, pixels), to: entry.channel)

    case .failure(let id, let kind, let text):
      if id == 0 {
        guard !openingSources.isEmpty else {
          end(.misbehaved("an unrequested failure"), lost: queue.inFlight)
          return
        }

        let failed = openingSources.removeFirst()

        if openingSources.isEmpty && queue.inFlight == nil { markIdle() }

        let owner = client(for: failed.channel)

        switch failed.role {
        case .display:
          if owner?.displaySource == failed.id {
            deliver(.failed(nil, kind, text), to: failed.channel)
          }

        case .prefetch:
          deliver(.prefetchOpenFailed(failed.id, text), to: failed.channel)

        case .aside:
          deliver(.asideOpenFailed(failed.id, kind, text), to: failed.channel)
        }

        pumpDeferredOpens()

        return
      }

      guard let entry = queue.inFlight, entry.request.id == id else {
        end(.misbehaved("a failure nobody asked for"), lost: queue.inFlight)
        return
      }

      expectation = nil
      completeDecode()
      deliver(.failed(entry.request, kind, text), to: entry.channel)

    case .pong(let value):
      liveness.pong(value)
    }
  }

  private func validate(_ opened: SourceInfo) -> Bool {
    let limit = 1 << 20

    return opened.width > 0 && opened.height > 0 && Int(opened.width) <= limit
      && Int(opened.height) <= limit && opened.frameCount >= 1
  }

  private func completeDecode() {
    readLimit.withLock { $0 = 0 }

    let next = queue.finish()

    if let next {
      send(next)
    } else if openingSources.isEmpty {
      markIdle()
    }

    pumpDeferredOpens()
  }

  // MARK: Watching

  private func markBusy() {
    liveness.markBusy()

    guard watchdog == nil else { return }

    let interval = settings.probeInterval
    let current = generation

    watchdog = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)

        guard let self, !Task.isCancelled, current == self.generation else { return }

        self.probe()
      }
    }
  }

  private func markIdle() {
    liveness.markIdle()
    watchdog?.cancel()
    watchdog = nil

    if let footprint = process?.footprint() {
      lastFootprint = footprint
      budget.record(owner: owner, footprint: footprint)
    }
  }

  private func probe() {
    guard let process, liveness.isBusy else { return }

    if settings.holdsProbesUntilFirstFrame && heardGeneration != generation { return }

    let footprint = process.footprint()

    if let footprint {
      lastFootprint = footprint
      budget.record(owner: owner, footprint: footprint)
    }

    switch liveness.probe(footprint: footprint) {
    case .healthy:
      break

    case .end(let reason):
      end(reason, lost: queue.inFlight)

    case .sendPing(let value):
      try? process.socket.send(AppMessage.ping(nonce: value).frame())
    }
  }

  // MARK: Ending

  /// Ends the helper and tells the tabs why. The tab whose decode was lost, or else the one whose
  /// open was outstanding, or else the one whose request started the helper, is told the reason.
  /// Every other tab only learns that the helper lost its sources, and opens them again when it next
  /// needs them. A tab told nothing of its own is never shown an error for another tab's file.
  private func end(_ reason: HelperEnd, lost: PaneRequestQueue.Entry?) {
    let had = process
    let outstanding = openingSources.first?.channel
    let primary = lost?.channel ?? outstanding ?? starter

    readLimit.withLock { $0 = 0 }

    watchdog?.cancel()
    watchdog = nil
    liveness.markIdle()
    expectation = nil
    queue.reset()
    openingSources = []
    deferredOpens = []
    infos = [:]
    outputSpaces = [:]
    recentSources = []
    process = nil
    generation += 1

    had?.kill()
    budget.release(owner: owner)

    let tabs = members.keys.sorted()
    let only = tabs.count == 1 ? tabs.first : nil

    for channel in tabs {
      if channel == primary || channel == only {
        deliver(.ended(reason, lost: lost?.channel == channel ? lost?.request : nil), to: channel)
      } else {
        deliver(.sourcesLost, to: channel)
      }
    }
  }

  /// Ends the helper at once, as when the pane closes.
  func shutdownProcess() {
    watchdog?.cancel()
    watchdog = nil
    liveness.markIdle()

    if let process {
      process.kill()
      self.process = nil
    }

    generation += 1
    queue.reset()
    openingSources = []
    deferredOpens = []
    infos = [:]
    outputSpaces = [:]
    recentSources = []
    readLimit.withLock { $0 = 0 }
    budget.release(owner: owner)
  }
}
