import Dispatch
import Foundation
import os

/// The memory budget of the data viewer's tables.
///
/// Each file takes a lease and reserves bytes through it as its pages seal. The limit bounds one
/// lease on its own, so a file never counts another file's bytes against it. A lease still gets its
/// floor when it is past the limit, so a file that opens late still loads a minimum of rows. A
/// file a program sends into a tab loads beside the table it may replace, and takes a lease of its
/// own like any other.
///
/// The system's memory-pressure level guards every lease together. See `Policy`. An optional
/// ceiling bounds the bytes held by all leases at once, for a machine whose pressure signal
/// arrives too late to matter.
public final class TableBudget: Sendable {
  public enum Reservation: Sendable, Equatable {
    case granted
    case overBudget
    case memoryPressure

    /// All leases together hold the ceiling, and this lease is past its floor.
    case overCeiling

    /// The lease was released. A load that was slow to notice its cancellation gets this.
    case released
  }

  /// The system's memory-pressure level.
  public enum PressureLevel: Sendable, Equatable {
    case normal
    case warning
    case critical
  }

  /// What the pressure level does to reservations.
  public enum Policy: Sendable, Equatable {
    /// The level is a state. While it is not normal, a lease gets no byte past its floor, for a load
    /// and for a sort alike, and every load that reaches the refusal stops. The level returning to
    /// normal lets a session start the stopped work again.
    case stateGuard

    /// The level is an event. A warning ends only the loads running at that moment. A lease made
    /// afterward loads normally, work on loaded rows ignores it, and a return to normal changes
    /// nothing.
    case eventFallback
  }

  private struct State {
    var used = 0
    var epoch = 0
    var level = PressureLevel.normal
    var nextLease = 0
    var leases: [Int: Int] = [:]
    var nextObserver = 0
    var observers: [Int: @Sendable (PressureLevel) -> Void] = [:]
  }

  public let limit: Int
  public let floor: Int
  public let policy: Policy

  /// The most bytes all leases may hold together past their floors, or nil for no ceiling.
  public let ceiling: Int?

  /// Starts and orders the loads of the sessions that use this budget.
  public let loadGate: TableLoadGate

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(
    limit: Int, floor: Int, policy: Policy = .stateGuard, ceiling: Int? = nil,
    concurrentLoads: Int = .max, concurrentResumes: Int = 1
  ) {
    self.limit = limit
    self.floor = floor
    self.policy = policy
    self.ceiling = ceiling
    loadGate = TableLoadGate(loads: concurrentLoads, resumes: concurrentResumes)
  }

  /// The budget the app uses. A file is bounded by a quarter of physical memory, at most 1 GiB, with
  /// a 32 MiB floor. All files together are bounded by `sharedCeilingFraction` of physical memory,
  /// and at most four loads read at once. The guard follows the system's pressure level.
  public static let shared: TableBudget = {
    let physical = Int(clamping: ProcessInfo.processInfo.physicalMemory)
    let budget = TableBudget(
      limit: min(1 << 30, physical / 4), floor: 32 << 20, policy: .stateGuard,
      ceiling: Int(Double(physical) * sharedCeilingFraction), concurrentLoads: 4)
    MemoryPressureWatch.start(budget)
    return budget
  }()

  /// The share of physical memory that charged bytes may reach across every file. `DataFootprintTests`
  /// measured the footprint a loaded file adds at 1.05 to 1.06 times its charge for files of 8 and
  /// 32 MiB, and 0.77 to 0.79 times for 128 and 512 MiB. Small files can exceed their charge by up
  /// to 6 percent, so half of physical memory in charge is at most about 0.53 of it in footprint,
  /// plus the process's own baseline.
  static let sharedCeilingFraction = 0.5

  /// Bytes reserved by every lease together.
  public var used: Int { state.withLock { $0.used } }

  /// The pressure level now.
  public var level: PressureLevel { state.withLock { $0.level } }

  /// A new lease.
  public func makeLease() -> Lease {
    let (id, epoch) = state.withLock { state -> (Int, Int) in
      state.nextLease += 1
      state.leases[state.nextLease] = 0

      return (state.nextLease, state.epoch)
    }

    return Lease(budget: self, id: id, epoch: epoch)
  }

  /// Sets the pressure level. The system's dispatch source calls this, and so does a test. Under
  /// `eventFallback`, a move to warning or critical ends the loads running now, and a return to
  /// normal does nothing. An observer hears every change of level under either policy.
  public func setPressureLevel(_ level: PressureLevel) {
    let changed = state.withLock { state -> [@Sendable (PressureLevel) -> Void]? in
      if policy == .eventFallback, level != .normal { state.epoch += 1 }

      guard state.level != level else { return nil }

      state.level = level
      return Array(state.observers.values)
    }

    for observer in changed ?? [] { observer(level) }
  }

  /// Calls `handler` after each change of level, on the thread that changed it. The registration
  /// ends when the returned token is dropped.
  public func observePressure(
    _ handler: @escaping @Sendable (PressureLevel) -> Void
  ) -> PressureObservation {
    let id = state.withLock { state -> Int in
      state.nextObserver += 1
      state.observers[state.nextObserver] = handler

      return state.nextObserver
    }

    return PressureObservation(budget: self, id: id)
  }

  /// The registration of an observer of the pressure level.
  public final class PressureObservation: Sendable {
    private let budget: TableBudget
    private let id: Int

    fileprivate init(budget: TableBudget, id: Int) {
      self.budget = budget
      self.id = id
    }

    deinit {
      budget.state.withLock { $0.observers[id] = nil }
    }
  }

  fileprivate func reserve(_ bytes: Int, lease: Int, epoch: Int, forWork: Bool) -> Reservation {
    state.withLock { state in
      guard let held = state.leases[lease] else { return .released }

      let wanted = held + bytes

      switch policy {
      case .stateGuard:
        if state.level != .normal, wanted > floor { return .memoryPressure }

      case .eventFallback:
        if !forWork, state.epoch != epoch { return .memoryPressure }
      }

      guard wanted <= limit || wanted <= floor else { return .overBudget }

      if let ceiling, state.used + bytes > ceiling, wanted > floor { return .overCeiling }

      state.leases[lease] = wanted
      state.used += bytes
      return .granted
    }
  }

  fileprivate func release(lease: Int) {
    state.withLock { state in
      state.used -= state.leases.removeValue(forKey: lease) ?? 0
    }
  }

  fileprivate func giveBack(_ bytes: Int, lease: Int) {
    state.withLock { state in
      guard let held = state.leases[lease] else { return }

      let given = min(bytes, held)
      state.leases[lease] = held - given
      state.used -= given
    }
  }

  /// One file's claim on the budget. Dropping the lease gives its bytes back.
  public final class Lease: Sendable {
    private let budget: TableBudget
    fileprivate let id: Int
    private let epoch: Int

    fileprivate init(budget: TableBudget, id: Int, epoch: Int) {
      self.budget = budget
      self.id = id
      self.epoch = epoch
    }

    deinit {
      budget.release(lease: id)
    }

    public func reserve(_ bytes: Int) -> Reservation {
      budget.reserve(bytes, lease: id, epoch: epoch, forWork: false)
    }

    /// Reserves bytes for work on rows already loaded, such as a sort's keys. Under the state guard
    /// this follows the level like a load does, so a sort past the floor is refused while pressure
    /// holds. Under the event fallback a warning ends loads and nothing else, so this ignores it.
    /// The limit and floor still apply, and a released lease is still refused.
    public func reserveForWork(_ bytes: Int) -> Reservation {
      budget.reserve(bytes, lease: id, epoch: epoch, forWork: true)
    }

    /// Gives bytes back that were reserved for work that is done, such as a sort's keys.
    public func giveBack(_ bytes: Int) {
      budget.giveBack(bytes, lease: id)
    }

    /// Gives every reserved byte back at once and ends the lease. A later `reserve` is refused, so a
    /// loader that has not yet noticed its cancellation cannot take bytes back.
    public func release() {
      budget.release(lease: id)
    }
  }
}

private enum MemoryPressureWatch {
  /// The source lives as long as the process. The shared budget is never torn down.
  nonisolated(unsafe) private static var source: (any DispatchSourceMemoryPressure)?

  static func start(_ budget: TableBudget) {
    let source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))

    source.setEventHandler { [unowned source] in
      let event = source.data

      if event.contains(.critical) {
        budget.setPressureLevel(.critical)
      } else if event.contains(.warning) {
        budget.setPressureLevel(.warning)
      } else if event.contains(.normal) {
        budget.setPressureLevel(.normal)
      }
    }

    source.resume()

    Self.source = source
  }
}
