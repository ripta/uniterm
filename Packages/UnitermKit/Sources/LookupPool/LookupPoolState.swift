import Foundation
import LookupWire

/// The stated numbers of the pool.
public struct LookupPoolLimits: Sendable {
  /// The most calls out to one drive's helper at once, which is what a helper runs at once. So
  /// nothing waits unseen inside it.
  public var callsPerDrive = LookupProtocol.maxConcurrentLookups

  /// How many of those only a terminal's folder check may take.
  public var keptForTerminals = 2

  /// The most calls of `background` priority out to one drive's helper at once.
  public var backgroundCalls = 4

  /// How long after nobody waits on a drive a withdrawn lookup that has not returned makes its
  /// helper stuck.
  public var stuckAfter: Duration = .seconds(2)

  /// How long a lookup sent again after a crash has the helper to itself before the next goes. It
  /// doubles with each further crash the lookup was out for, up to `longestResendStep`, so one that
  /// crashes its helper slowly soon runs long enough to do so alone.
  public var resendStep: Duration = .milliseconds(500)

  public var longestResendStep: Duration = .seconds(8)

  /// The most crashes a lookup is out for beside others. Which one ends the helper is then never
  /// told, so the lookup fails rather than start and crash helpers without end.
  public var crashesBeside = 8

  /// The most links one path is followed through.
  public var links = 32

  public init() {}
}

/// Runs a closure once after a delay, and returns what cancels it. A test supplies its own clock.
public typealias LookupSchedule =
  @Sendable (Duration, @escaping @Sendable () -> Void) -> @Sendable () -> Void

/// The state the pool keeps. Every value here is read and written under the pool's lock.
extension LookupPool {
  /// One lookup a caller asked for. Following its links can take several calls, on several drives.
  final class Request {
    let lookup: Lookup
    let asker: LookupAsker
    let handle: LookupTicket

    /// The call under way, or the watch that runs.
    var call: Call?

    var priority = LookupPriority.normal
    var walk: Walk?
    var links = 0
    var sentEntries = false
    var isDone = false

    init(lookup: Lookup, asker: LookupAsker, handle: LookupTicket) {
      self.lookup = lookup
      self.asker = asker
      self.handle = handle
    }
  }

  /// A path being followed a name at a time.
  struct Walk {
    var resolved: [Data] = []
    var remaining: [Data]
  }

  /// One message to one drive's helper, and the reply it waits for.
  final class Call {
    enum Purpose {
      /// Looks at one name on the way.
      case step

      /// Asks what the caller asked.
      case answer
    }

    let number: UInt64
    let request: Request
    let purpose: Purpose

    /// Where the call goes, with its links followed once a walk has done so. Nil only for a
    /// bookmark with no hint.
    let path: LookupPath?

    let drive: Drive

    var crashes = 0
    var isWithdrawn = false

    /// The class of its drive's queue that it waits in. Only the queue writes it.
    var queuedIn: Int?

    /// Moves with each send, so a hold of an earlier one is told apart.
    var sends = 0

    /// Whether the folder of a listing's last send has been reported.
    var sawFolder = false

    init(number: UInt64, request: Request, purpose: Purpose, path: LookupPath?, drive: Drive) {
      self.number = number
      self.request = request
      self.purpose = purpose
      self.path = path
      self.drive = drive
    }

    var isTerminalCheck: Bool { request.asker == .terminalCheck }

    var isBackground: Bool { !isTerminalCheck && request.priority == .background }

    var message: LookupAppMessage {
      // Only a bookmark is routed with no path, and it needs none.
      let at = path ?? LookupPath("/")!

      if purpose == .step { return .info(request: number, path: at) }

      switch request.lookup {
      case .info: return .info(request: number, path: at)
      case .list(_, let listing): return .list(request: number, listing: listing, path: at)
      case .watch(_, let target): return .watch(request: number, target: target, path: at)
      case .makeBookmark: return .makeBookmark(request: number, path: at)
      case .resolveBookmark(let data, _): return .resolveBookmark(request: number, bookmark: data)
      case .open: return .open(request: number, path: at)
      }
    }
  }

  /// One helper process, from its start to its exit.
  final class Helper: @unchecked Sendable {
    /// Starts the helper first, then sends in order, off the pool's lock.
    let sends = DispatchQueue(label: "uniterm.lookup.pool.send")

    var link: (any LookupHelperLink)?
    var isGreeted = false

    /// Set once the pool is done with it, so one that finishes starting afterwards is ended.
    var isRetired = false
  }

  /// One drive and its helper.
  final class Drive {
    let key: LookupDriveKey

    var helper: Helper?

    /// Calls not yet sent.
    var queue = Queue()

    /// Calls to send again after a crash, one at a time, ahead of the queue.
    var line: [Call] = []

    /// The one call of the line that has the helper to itself.
    var current: Call?

    /// Calls sent and not yet finally answered, withdrawn ones included.
    var out: [UInt64: Call] = [:]

    var watches: [UInt64: Call] = [:]

    /// An ended helper that has not exited. The startup disk never keeps one.
    var ended: Helper?

    /// Whether `ended` has taken longer to exit than an exit takes.
    var isEndedDelayed = false

    var cancelStuckTimer: (@Sendable () -> Void)?
    var stuckTimer = 0
    var cancelStepTimer: (@Sendable () -> Void)?
    var stepTimer = 0

    init(key: LookupDriveKey) {
      self.key = key
    }

    var isStartupDisk: Bool { key == .startupDisk }

    /// Whether anybody still waits for an answer from this drive. A watch that runs does not count.
    var isAwaited: Bool {
      !queue.isEmpty || !line.isEmpty || out.values.contains { !$0.isWithdrawn }
    }
  }

  /// The calls of one drive that wait to be sent: terminal checks, then each priority, each in the
  /// order they arrived. Every call of one of these has a place or none has, so only the first of
  /// each is ever looked at, however many wait.
  ///
  /// A folder can have thousands of links waiting, and all are withdrawn when it is left. So a call
  /// leaves a class without the others moving: its slot stays, marked, until enough are marked.
  struct Queue {
    private struct Class {
      let index: Int
      private var slots: [Call] = []
      private var head = 0

      /// The calls that wait, which the slots may hold more than.
      private(set) var count = 0

      init(_ index: Int) {
        self.index = index
      }

      private func waits(_ call: Call) -> Bool { call.queuedIn == index }

      var all: [Call] { slots[head...].filter(waits) }

      mutating func append(_ call: Call) {
        call.queuedIn = index
        slots.append(call)
        count += 1
      }

      /// Puts a call back among the others by its age.
      mutating func insert(_ call: Call) {
        call.queuedIn = index
        let place = slots[head...].firstIndex { $0.number > call.number }
        slots.insert(call, at: place ?? slots.endIndex)
        count += 1
      }

      mutating func first() -> Call? {
        while head < slots.count, !waits(slots[head]) { head += 1 }

        return head < slots.count ? slots[head] : nil
      }

      /// Forgets a call that the caller has marked as no longer waiting here.
      mutating func dropped() {
        count -= 1
        compact()
      }

      /// Removes the slot itself, for a call that will wait in another class and may come back.
      mutating func removeSlot(of call: Call) {
        guard let found = slots[head...].firstIndex(where: { $0 === call }) else { return }

        slots.remove(at: found)
        count -= 1
      }

      mutating func removeFirst() {
        head += 1
        count -= 1
        compact()
      }

      /// Keeps the marked slots to a share of all, so each leaves at a cost that does not grow.
      private mutating func compact() {
        if count == 0 {
          slots = []
          head = 0
        } else if slots.count > 2 * count + 16 {
          slots = all
          head = 0
        }
      }
    }

    private var classes = (0..<4).map { Class($0) }

    private static func index(of call: Call) -> Int {
      call.isTerminalCheck ? 0 : 3 - call.request.priority.rawValue
    }

    var isEmpty: Bool { classes.allSatisfy { $0.count == 0 } }

    var all: [Call] { classes.flatMap(\.all) }

    mutating func append(_ call: Call) {
      classes[Self.index(of: call)].append(call)
    }

    /// Takes a call out, if it waits here.
    mutating func remove(_ call: Call) {
      guard let index = call.queuedIn else { return }

      call.queuedIn = nil
      classes[index].dropped()
    }

    /// Moves a waiting call to where its priority now puts it, by its age.
    mutating func reorder(_ call: Call) {
      let next = Self.index(of: call)

      guard let index = call.queuedIn, index != next else { return }

      classes[index].removeSlot(of: call)
      classes[next].insert(call)
    }

    /// The next call with a place. With `terminalsOnly`, only a terminal's check is taken.
    mutating func take(terminalsOnly: Bool, hasPlace: (Call) -> Bool) -> Call? {
      for index in classes.indices where !terminalsOnly || index == 0 {
        if let first = classes[index].first(), hasPlace(first) {
          first.queuedIn = nil
          classes[index].removeFirst()

          return first
        }
      }

      return nil
    }
  }
}
