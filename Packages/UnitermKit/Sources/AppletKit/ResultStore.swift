import Foundation

/// The bounds on what an applet keeps for its callers' handles. Every number is a policy value.
public struct ResultLimits: Sendable, Equatable {
  /// Handles one tab may hold at once, pending or done. A tab over the bound refuses the next
  /// one, so a caller that never frees its handles stops at a clear error.
  public var handlesPerTab = 16

  /// The most bytes one result may keep. A larger result is refused.
  public var bytesPerResult = 16 * 1024 * 1024

  /// The most bytes one grant's results may keep together.
  public var bytesPerRun = 32 * 1024 * 1024

  /// The most raw bytes a chunk holds for a script, which fits a script reply with its other
  /// fields.
  public var scriptChunkBytes = 48 * 1024

  /// The most raw bytes a chunk holds for an exec driver. It fits the frame cap after base64 and
  /// the envelope, per the exec wire's documentation.
  public var driverChunkBytes = 512 * 1024

  public init() {}

  public static let live = ResultLimits()

  /// The most reads one exec driver may have held, which is the bytes a run may keep divided by the
  /// chunk ceiling, plus a margin for a read sent again. A driver that sends every read for every
  /// handle it holds is never refused.
  public var heldReads: Int {
    (bytesPerRun + driverChunkBytes - 1) / driverChunkBytes + 16
  }

  func chunkBytes(for kind: AppletCallerKind) -> Int {
    kind == .script ? scriptChunkBytes : driverChunkBytes
  }
}

/// What a read of a handle answers with.
public enum ResultRead: Equatable, Sendable {
  /// The work behind the handle has not finished.
  case pending

  /// The work finished with an error of its own, such as a page's exception, and keeps no bytes.
  case failed(JSONValue)

  /// A chunk of the result starting at `offset`.
  case chunk(Data, offset: Int)
}

/// The accounting that stores sharing one grant's results add up in. Each store keeps its own
/// slots, and the budget sums them, so a grant's run bytes and a tab's handles are counted once
/// however many stores hold them. The window owns one and hands it to every store it hosts, so a
/// grant that keeps a PDF in a browser pane and a capture in the window's own store spends one
/// run cap and one per-tab cap, not one of each.
///
/// A store holds its budget strongly, and the budget holds its stores weakly. A store that is gone
/// adds nothing.
@MainActor
public final class ResultBudget {
  private struct Member {
    weak var store: ResultStore?
  }

  private var members: [Member] = []

  public init() {}

  func register(_ store: ResultStore) {
    members.removeAll { $0.store == nil || $0.store === store }
    members.append(Member(store: store))
  }

  func unregister(_ store: ResultStore) {
    members.removeAll { $0.store == nil || $0.store === store }
  }

  func count(on tab: AppletTabID) -> Int {
    members.reduce(0) { $0 + ($1.store?.heldCount(on: tab) ?? 0) }
  }

  func retainedBytes(of owner: AppletCaller) -> Int {
    members.reduce(0) { $0 + ($1.store?.heldBytes(of: owner) ?? 0) }
  }
}

/// The results an applet keeps for handles it handed out. A command whose work finishes later
/// replies at once with a handle. The result goes into a slot here, outside any event buffer, so
/// no burst of events can push it out. A read-result command reads it back in chunks.
///
/// A slot belongs to one grant, one tab, and one kind of caller. Another grant never reads it, and
/// a script and an exec driver never read each other's, since a result is kept in the form its
/// caller reads. A slot is freed on discard, when its grant ends, when its tab closes, and when
/// the applet closes. A completed read does not free it, so a caller can read a chunk again.
@MainActor
public final class ResultStore {
  private enum Phase {
    case pending
    case ready(Data)
    case failed(JSONValue)
  }

  private struct Slot {
    let owner: AppletCaller
    let tab: AppletTabID
    let kind: AppletCallerKind
    var phase: Phase

    /// What a pending slot holds back from its grant's run budget while its work runs.
    var reserved = 0
  }

  public let limits: ResultLimits

  /// What the run's bytes and a tab's handles are counted in. A store made alone has a budget of
  /// its own. `share` moves it into the window's.
  public private(set) var budget: ResultBudget

  private var slots: [String: Slot] = [:]
  private var serial = 0

  public init(limits: ResultLimits = .live, budget: ResultBudget? = nil) {
    self.limits = limits
    self.budget = budget ?? ResultBudget()
    self.budget.register(self)
  }

  /// Counts this store's results in `shared` from now on, with every other store in it.
  public func share(_ shared: ResultBudget) {
    guard shared !== budget else { return }

    budget.unregister(self)
    budget = shared
    shared.register(self)
  }

  /// Handles in use, pending or done.
  public var count: Int { slots.count }

  /// Every handle in use with the tab that holds it. An applet reads it right before a change of
  /// control frees them, so it can say later which handles that change ended.
  public var heldHandles: [(handle: String, tab: AppletTabID)] {
    slots.map { ($0.key, $0.value.tab) }
  }

  /// The handles a tab holds, in this store and every store that shares its budget.
  public func count(on tab: AppletTabID) -> Int {
    budget.count(on: tab)
  }

  /// Bytes the grant's finished results keep, in this store and every store that shares its budget.
  public func retainedBytes(of owner: AppletCaller) -> Int {
    budget.retainedBytes(of: owner)
  }

  func heldCount(on tab: AppletTabID) -> Int {
    slots.values.filter { $0.tab == tab }.count
  }

  func heldBytes(of owner: AppletCaller) -> Int {
    slots.values.reduce(0) { total, slot in
      guard slot.owner == owner else { return total }

      switch slot.phase {
      case .ready(let data): return total + data.count
      case .pending: return total + slot.reserved
      case .failed: return total
      }
    }
  }

  /// Makes a slot for work that will finish later. Refused with `busy` when the tab holds its most
  /// handles already, and the error says how to free one.
  ///
  /// Work that holds memory while it runs, such as a body being assembled, passes the bytes it may
  /// hold. They count toward the grant's run budget from now until the slot finishes, so work in
  /// flight cannot take the budget twice over. A reservation past the budget is refused with
  /// `busy`.
  public func reserve(
    owner: AppletCaller, tab: AppletTabID, kind: AppletCallerKind, holding bytes: Int = 0
  ) throws(AppletCommandError) -> String {
    guard count(on: tab) < limits.handlesPerTab else {
      throw AppletCommandError(
        .busy,
        "this tab already holds \(limits.handlesPerTab) result handles. Free one with the "
          + "discard-result command, and retry")
    }

    let held = retainedBytes(of: owner)

    guard bytes <= 0 || held + bytes <= limits.bytesPerRun else {
      throw AppletCommandError(
        .busy,
        "this run already keeps \(held) bytes of results and transfers, and the most is "
          + "\(limits.bytesPerRun). Discard results you have read, and retry")
    }

    serial += 1

    let handle = "h\(serial)"

    slots[handle] = Slot(
      owner: owner, tab: tab, kind: kind, phase: .pending, reserved: max(bytes, 0))

    return handle
  }

  /// Lowers what a pending slot holds back, as when the work copy that doubled it is released. The
  /// reservation never grows.
  public func shrinkReservation(of handle: String, to bytes: Int) {
    guard var slot = slots[handle], case .pending = slot.phase, bytes < slot.reserved else {
      return
    }

    slot.reserved = max(bytes, 0)
    slots[handle] = slot
  }

  /// Raises what a pending slot holds back, as when the size of the result it waits for is known.
  /// Returns false when the slot is gone or finished, or when the grant's run budget cannot take
  /// the larger amount, and then the slot keeps what it held.
  @discardableResult
  public func growReservation(of handle: String, to bytes: Int) -> Bool {
    guard var slot = slots[handle], case .pending = slot.phase else { return false }

    guard bytes > slot.reserved else { return true }

    let others = retainedBytes(of: slot.owner) - slot.reserved

    guard bytes <= limits.bytesPerResult, others + bytes <= limits.bytesPerRun else { return false }

    slot.reserved = bytes
    slots[handle] = slot

    return true
  }

  /// Finishes a slot with its bytes. A result over the per-result or per-run bound is refused, and
  /// the slot reads as failed with the reason. Returns the stored byte count, or nil when the slot
  /// is gone or already finished.
  @discardableResult
  public func complete(_ handle: String, with data: Data) -> Int? {
    guard var slot = slots[handle], case .pending = slot.phase else { return nil }

    if data.count > limits.bytesPerResult {
      slot.phase = .failed(
        .object([
          "message": .string(
            "the result is \(data.count) bytes, and the most one result may keep is "
              + "\(limits.bytesPerResult)")
        ]))
      slots[handle] = slot

      return nil
    }

    let others = retainedBytes(of: slot.owner) - slot.reserved

    if others + data.count > limits.bytesPerRun {
      slot.phase = .failed(
        .object([
          "message": .string(
            "this run already keeps \(others) bytes of results, and the "
              + "most is \(limits.bytesPerRun). Discard results you have read")
        ]))
      slots[handle] = slot

      return nil
    }

    slot.phase = .ready(data)
    slots[handle] = slot

    return data.count
  }

  /// Finishes a slot with an error that belongs to the work, not to the applet.
  public func fail(_ handle: String, with error: JSONValue) {
    guard var slot = slots[handle], case .pending = slot.phase else { return }

    slot.phase = .failed(error)
    slots[handle] = slot
  }

  /// The error a failed slot holds, or nil.
  public func failure(of handle: String) -> JSONValue? {
    guard case .failed(let error)? = slots[handle]?.phase else { return nil }

    return error
  }

  /// The size of a finished result, or nil while pending, failed, or gone.
  public func size(of handle: String) -> Int? {
    guard case .ready(let data)? = slots[handle]?.phase else { return nil }

    return data.count
  }

  /// Reads one chunk. The handle must belong to this grant and this kind of caller. A handle that is
  /// gone, one that belongs to another grant, and one that belongs to the other kind of caller each
  /// answer as a freed handle does.
  public func read(
    _ handle: String, by owner: AppletCaller?, kind: AppletCallerKind, offset: Int
  ) throws(AppletCommandError) -> ResultRead {
    guard let slot = slots[handle], slot.owner == owner else {
      throw AppletCommandError(.notFound, "no result is held under that handle")
    }

    guard slot.kind == kind else {
      throw AppletCommandError(
        .refused,
        "that handle was made by another kind of program, and a result is read in the form its "
          + "caller reads")
    }

    switch slot.phase {
    case .pending:
      return .pending

    case .failed(let error):
      return .failed(error)

    case .ready(let data):
      guard offset >= 0, offset <= data.count else {
        throw AppletCommandError(
          .badArgument, "the offset is past the end of the result, which is \(data.count) bytes")
      }

      let end = min(data.count, offset + limits.chunkBytes(for: kind))

      return .chunk(
        data.subdata(in: data.startIndex.advanced(by: offset)..<data.startIndex.advanced(by: end)),
        offset: offset)
    }
  }

  /// Frees a slot the grant holds. A handle that is gone answers as not found.
  public func discard(_ handle: String, by owner: AppletCaller?) throws(AppletCommandError) {
    guard let slot = slots[handle], slot.owner == owner else {
      throw AppletCommandError(.notFound, "no result is held under that handle")
    }

    slots[handle] = nil
  }

  /// Frees every slot the grant holds, as at run end and revocation.
  public func end(owner: AppletCaller) {
    slots = slots.filter { $0.value.owner != owner }
  }

  /// Frees every slot of a tab, as when the tab closes or leaves its owner.
  public func end(tab: AppletTabID) {
    slots = slots.filter { $0.value.tab != tab }
  }

  /// Frees every slot, as when the applet closes.
  public func removeAll() {
    slots = [:]
  }

  /// The tab a handle belongs to, or nil when it is gone.
  public func tab(of handle: String) -> AppletTabID? { slots[handle]?.tab }

  /// Whether the handle is held, in any state.
  public func holds(_ handle: String) -> Bool { slots[handle] != nil }
}
