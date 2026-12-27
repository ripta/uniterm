import Foundation
import LookupWire

/// The stated numbers of the pool.
public struct LookupPoolLimits: Sendable {
  /// The most calls out to one drive's helper at once, which is what a helper runs at once. So
  /// nothing waits unseen inside it.
  public var callsPerDrive = LookupProtocol.maxConcurrentLookups

  /// How many of those only a terminal's folder check may take.
  public var keptForTerminals = 2

  /// The most calls of `background` and `drag` priority, taken together, out to one drive's helper
  /// at once.
  public var backgroundCalls = 4

  /// How long after nobody waits on a drive a withdrawn lookup that has not returned makes its
  /// helper stuck.
  public var stuckAfter: Duration = .seconds(2)

  /// How long a lookup sent again after a crash has the helper to itself before the next goes. It
  /// doubles with each further crash the lookup was out for, up to `longestResendStep`, so one that
  /// crashes its helper slowly soon runs long enough to do so alone.
  public var resendStep: Duration = .milliseconds(500)

  public var longestResendStep: Duration = .seconds(8)

  /// The most crashes a lookup is out for beside other calls or watches. Which one ends the helper is
  /// then never told, so the lookup fails rather than start and crash helpers without end.
  ///
  /// It is also the most crashes no lookup explains that a folder watch is set up for, since the
  /// user last asked for its folder or it last ran for `watchQuiet`.
  public var crashesBeside = 8

  /// How long a folder watch that was set up again after a crash runs before the crashes so far stop
  /// counting toward giving it a turn of its own, or giving it up as the one found alone.
  public var watchTrial: Duration = .seconds(10)

  /// How long a folder watch runs without a crash before all the crashes counted against it are
  /// forgotten. One that crashes less often than this costs at most one helper each such time.
  public var watchQuiet: Duration = .seconds(600)

  /// How long after its second crash in a row a drive's helper is not started again. The first has no
  /// wait, and each further one doubles it, up to `longestRestartWait`.
  public var restartWait: Duration = .milliseconds(500)

  /// The longest wait before a new helper. A user is waiting, so it stays a few seconds.
  public var longestRestartWait: Duration = .seconds(8)

  /// How long a helper runs without a crash before its drive's crashes are no longer in a row.
  public var restartReset: Duration = .seconds(10)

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

    /// The folder a listing or an open must find at the path.
    var folder: LookupFolderID?

    var linkRule = LookupLinks.follow

    /// Set once the user asked for this by name, so no drive it is placed on waits to start a helper.
    var skipsRestartWait = false

    var walk: Walk?
    var links = 0
    var sentEntries = false
    var isDone = false

    var watch: LookupWatchHandle? {
      switch lookup {
      case .list(_, let watch): return watch
      case .watch(_, let watch): return watch
      default: return nil
      }
    }

    /// Whether the lookup is for the watch of a name, which is all it sets up.
    var watchesName: Bool {
      if case .watch = lookup { return true }

      return false
    }

    init(lookup: Lookup, asker: LookupAsker, handle: LookupTicket) {
      self.lookup = lookup
      self.asker = asker
      self.handle = handle
    }
  }

  /// A path uniterm follows itself: a name at a time up to a link, and then what is left whole
  /// where one helper may be asked about it.
  struct Walk {
    var resolved: [Data] = []
    var remaining: [Data]

    /// Set once a link's target has joined what remains, until the whole of it has been refused.
    var triesWhole = false
  }

  /// One message to one drive's helper, and the reply it waits for.
  final class Call {
    enum Purpose {
      /// Looks at one name on the way.
      case step

      /// Asks what the caller asked.
      case answer

      /// Asks what the caller asked about all that is left of a walk. A link on the way sends the
      /// walk on a name at a time.
      case whole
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

    /// Set on a listing or a `watch` call that sets a watch up again in its turn of the line. It
    /// keeps the turn for the whole step, although the call may end sooner.
    var keepsTurn = false

    /// Set on a call that was let ahead of a watch's turn, which waits for it.
    var wentAhead = false

    /// Set while a call sent again after a crash keeps new watches out of its helper, and the number
    /// of the send that set it.
    var keepsWatchesOut = false
    var watchHold = 0

    /// Whether this call starts a watch in the helper.
    var startsWatch: Bool {
      return watch.map { !$0.isStopped } ?? false
    }

    /// The class of its drive's queue that it waits in. Only the queue writes it.
    var queuedIn: Int?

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

    var isDragCheck: Bool { !isTerminalCheck && request.priority == .drag }

    /// Whether this call is one of the few that may not take every place.
    var isCapped: Bool {
      isDragCheck || !isTerminalCheck && request.priority == .background
    }

    /// The watch this call sets up, which only the listing or the `watch` call itself does, and no
    /// step on its way.
    var watch: LookupWatchHandle? { purpose == .step ? nil : request.watch }

    var message: LookupAppMessage {
      // Only a bookmark is routed with no path, and it needs none.
      let at = path ?? LookupPath("/")!

      if purpose == .step { return .info(request: number, path: at) }

      switch request.lookup {
      case .info: return .info(request: number, path: at)
      case .list(_, let watch):
        return .list(
          request: number, watch: watch.map { $0.isStopped ? 0 : $0.number } ?? 0, path: at,
          of: request.folder)
      case .watch(_, let watch): return .watch(request: number, watch: watch.number, path: at)
      case .makeBookmark: return .makeBookmark(request: number, path: at)
      case .resolveBookmark(let data, _): return .resolveBookmark(request: number, bookmark: data)
      case .open, .openHeld:
        if let folder = request.folder {
          return .openMember(request: number, path: at, of: folder)
        }

        if case .open = request.lookup { return .open(request: number, path: at) }

        return .openHeld(request: number, path: at)
      case .reach(_, let names): return .reach(request: number, folder: at, names: names)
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

  /// A timer of one drive. Its number is one the pool never hands out again, so a timer that fires
  /// after it was cancelled matches none, also on a drive made anew under the same key.
  struct DriveTimer {
    let number: UInt64
    let cancel: @Sendable () -> Void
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

    /// The watches the helper has been told of, by their numbers. A watch is one from the moment
    /// its listing or its own request is sent, so a change that comes before the reply is delivered.
    var watches: [UInt64: LookupWatchHandle] = [:]

    /// An ended helper that has not exited. The startup disk never keeps one.
    var ended: Helper?

    /// Whether `ended` has taken longer to exit than an exit takes.
    var isEndedDelayed = false

    var cancelStuckTimer: (@Sendable () -> Void)?
    var stuckTimer = 0
    var cancelStepTimer: (@Sendable () -> Void)?
    var stepTimer = 0
    var cancelHoldTimer: (@Sendable () -> Void)?
    var holdTimer = 0

    /// Set once a turn has waited long enough for what went ahead of it.
    var isHoldOver = false

    /// The crashes of this drive's helpers with no long enough run between two of them.
    var crashesInARow = 0

    /// Runs while a new helper may not yet be started.
    var restartWait: DriveTimer?

    /// Runs while the helper has not yet run for long enough to end the crashes in a row.
    var steadyRun: DriveTimer?

    init(key: LookupDriveKey) {
      self.key = key
    }

    var isStartupDisk: Bool { key == .startupDisk }

    /// Whether a call sent again is out that no new watch may join.
    var isKeptFromWatches: Bool {
      out.values.contains { $0.keepsWatchesOut && !$0.isWithdrawn }
    }

    /// Whether anybody still waits for an answer from this drive. A watch that runs does not count.
    var isAwaited: Bool {
      !queue.isEmpty || !line.isEmpty || out.values.contains { !$0.isWithdrawn }
    }
  }

  /// The calls of one drive that wait to be sent: terminal checks, then each priority, each in the
  /// order they arrived. Every call of one of these has a place or none has, so only one call of
  /// each is ever offered a place, however many wait. A take with a condition reads past the calls
  /// it does not want, and only the classes a user waits for are read so.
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

      mutating func first(where isWanted: (Call) -> Bool) -> Call? {
        while head < slots.count, !waits(slots[head]) { head += 1 }

        return slots[head...].first { waits($0) && isWanted($0) }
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

    private var classes = (0..<5).map { Class($0) }

    private static func index(of call: Call) -> Int {
      call.isTerminalCheck ? 0 : 4 - call.request.priority.rawValue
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

    /// Puts a call that waited elsewhere among the others by its age.
    mutating func insert(_ call: Call) {
      classes[Self.index(of: call)].insert(call)
    }

    /// The classes a call is taken from.
    enum Taken {
      /// Terminal checks and drag checks.
      case urgent

      /// What a user asked for, which is all but what runs in the background.
      case asked

      case all

      fileprivate var classes: Range<Int> {
        switch self {
        case .urgent: return 0..<2
        case .asked: return 0..<4
        case .all: return 0..<5
        }
      }
    }

    /// The next call with a place among those taken and wanted.
    mutating func take(
      _ taken: Taken, hasPlace: (Call) -> Bool, where isWanted: (Call) -> Bool = { _ in true }
    ) -> Call? {
      for index in taken.classes {
        if let next = classes[index].first(where: isWanted), hasPlace(next) {
          next.queuedIn = nil
          classes[index].dropped()

          return next
        }
      }

      return nil
    }
  }
}
