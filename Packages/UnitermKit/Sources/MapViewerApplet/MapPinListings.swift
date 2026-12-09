import AppletKit
import Foundation
import GeoData

/// The pin listings programs hold on one map, one per caller.
///
/// `pins` snapshots the document and answers at once with a handle. The listing builds off the main
/// thread from that snapshot, and `read-pins` reads it a page at a time, so a listing finishes
/// whatever edits land meanwhile and every page comes from the bytes the call saw. A read of a
/// listing that is still building waits for it, which ADR-11 allows for a command with no effect.
///
/// A caller's listing ends when the caller asks for another, when its grant ends, when the pane's
/// control changes, and when the pane closes or drops its document. Every wait on it then fails, so
/// a caller that waited learns that nothing was read.
@MainActor
final class MapPinListings {
  /// Builds the listing of a document off the main thread. Tests replace it to hold a build open.
  var build: @Sendable (Data) async throws -> [ListedPin] = {
    try await MapPinListings.buildListing($0)
  }

  /// The most reads one listing holds while it builds.
  static let maxWaiters = 16

  private enum Phase {
    case building
    case ready([ListedPin])
    case failed(String)
  }

  private struct Waiter {
    let serial: Int
    let reply: PendingReply
    let offset: Int

    /// The caller's access as it was delivered with this read, asked when the wait settles.
    let mayShow: @MainActor (String?) -> Bool
  }

  private final class Listing {
    let handle: String
    let path: String?
    var task: Task<Void, Never>?
    var phase = Phase.building
    var waiters: [Waiter] = []

    init(handle: String, path: String?) {
      self.handle = handle
      self.path = path
    }
  }

  private var listings: [AppletCaller: Listing] = [:]
  private var nextHandle = 0
  private var nextWaiter = 0

  /// The path the pane shows now, which a read is checked against beside the listing's own.
  private let currentPath: @MainActor () -> String?

  init(currentPath: @escaping @MainActor () -> String?) {
    self.currentPath = currentPath
  }

  /// How many callers hold a listing.
  var heldCount: Int { listings.count }

  // MARK: Beginning and ending

  /// Takes a snapshot for `caller`, replacing the one it held, and starts building. Returns the
  /// handle the caller reads it by.
  func begin(for caller: AppletCaller, snapshot: Data, path: String?) -> String {
    end(caller, because: "a newer pins call replaced this listing")

    nextHandle += 1

    let listing = Listing(handle: "p\(nextHandle)", path: path)
    let build = build

    listings[caller] = listing

    listing.task = Task { [weak self, weak listing] in
      let result: Result<[ListedPin], any Error>

      do {
        result = .success(try await build(snapshot))
      } catch is CancellationError {
        return
      } catch {
        result = .failure(error)
      }

      guard !Task.isCancelled, let self, let listing else { return }

      finish(listing, with: result)
    }

    return listing.handle
  }

  func end(_ caller: AppletCaller, because reason: String) {
    guard let listing = listings.removeValue(forKey: caller) else { return }

    drop(listing, because: reason)
  }

  func endAll(because reason: String) {
    let all = listings.values

    listings = [:]

    for listing in all { drop(listing, because: reason) }
  }

  private func drop(_ listing: Listing, because reason: String) {
    listing.task?.cancel()

    let waiting = listing.waiters

    listing.waiters = []

    for waiter in waiting {
      waiter.reply.fail(AppletCommandError(.notFound, reason))
    }
  }

  // MARK: Reading

  /// Answers a read of one page. The gate is the caller's access over the snapshot's file and the
  /// pane's file now, since the pane may have switched to another file since the snapshot.
  func read(
    handle: String, offset: Int, for caller: AppletCaller?,
    mayShow: @escaping @MainActor (String?) -> Bool
  ) throws(AppletCommandError) -> AppletCommandReply {
    guard let caller, let listing = listings[caller], listing.handle == handle else {
      throw AppletCommandError(.notFound, "there is no listing under that handle")
    }

    guard mayShow(listing.path), mayShow(currentPath()) else { throw ControlDispatcher.unreadable }

    switch listing.phase {
    case .ready(let pins):
      return .immediate(try Self.page(of: pins, from: offset))

    case .failed(let reason):
      throw AppletCommandError(.failed, reason)

    case .building:
      guard listing.waiters.count < Self.maxWaiters else {
        throw AppletCommandError(
          .busy, "\(Self.maxWaiters) reads already wait for this listing. Try again")
      }

      nextWaiter += 1

      let serial = nextWaiter
      let reply = PendingReply()

      listing.waiters.append(Waiter(serial: serial, reply: reply, offset: offset, mayShow: mayShow))

      reply.onCancel = { [weak listing] in
        listing?.waiters.removeAll { $0.serial == serial }
      }

      return .pending(reply)
    }
  }

  private func finish(_ listing: Listing, with result: Result<[ListedPin], any Error>) {
    let waiting = listing.waiters

    listing.waiters = []

    switch result {
    case .success(let pins):
      listing.phase = .ready(pins)

      for waiter in waiting {
        guard waiter.mayShow(listing.path), waiter.mayShow(currentPath()) else {
          waiter.reply.fail(ControlDispatcher.unreadable)
          continue
        }

        do {
          waiter.reply.complete(try Self.page(of: pins, from: waiter.offset))
        } catch {
          waiter.reply.fail(error)
        }
      }

    case .failure(let error):
      let reason = Self.reason(for: error)

      listing.phase = .failed(reason)

      for waiter in waiting { waiter.reply.fail(AppletCommandError(.failed, reason)) }
    }
  }

  static func reason(for error: any Error) -> String {
    if let error = error as? JSONSpanError {
      return "the map's document could not be read for listing: \(error.reason) at byte "
        + "\(error.offset)"
    }

    return "the map's document could not be read for listing"
  }

  // MARK: Pages

  /// One page of a listing as a reply. An entry carries the address that edits the pin: its stored
  /// ID when that alone names it, else its position with the coordinate the file holds there.
  static func page(of pins: [ListedPin], from offset: Int) throws(AppletCommandError) -> JSONValue {
    guard offset <= pins.count else {
      throw AppletCommandError(
        .badArgument, "the offset is past the end of the listing, which holds \(pins.count) pins")
    }

    let range = ListedPinPaging.page(of: pins, from: offset)

    return .object([
      "pins": .array(pins[range].map(entry(for:))),
      "offset": .number(Double(offset)),
      "total": .number(Double(pins.count)),
    ])
  }

  static func entry(for pin: ListedPin) -> JSONValue {
    var fields: [String: JSONValue] = [
      "label": .string(pin.label),
      "coordinate": coordinate(pin.coordinate),
      "editable": .bool(pin.editable),
    ]

    if let id = pin.storedID {
      fields["id"] = .string(id)
    } else {
      fields["at"] = address(position: pin.position, coordinate: pin.coordinate)
    }

    return .object(fields)
  }

  static func address(position: String, coordinate value: GeoCoordinate) -> JSONValue {
    .object(["position": .string(position), "coordinate": coordinate(value)])
  }

  private static func coordinate(_ value: GeoCoordinate) -> JSONValue {
    .object(["latitude": .number(value.latitude), "longitude": .number(value.longitude)])
  }

  @concurrent
  private static func buildListing(_ data: Data) async throws -> [ListedPin] {
    try GeoJSONPatcher.listing(of: data)
  }
}
