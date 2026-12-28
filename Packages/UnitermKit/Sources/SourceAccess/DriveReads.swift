import Darwin
import Foundation
import LookupWire
import Synchronization

/// What a read is for, which decides its place in a drive's line.
public enum ReadKind: Sendable, CaseIterable {
  /// A map's read of its file before it saves over it.
  case beforeSave

  /// Content that someone asked to see.
  case view

  case tableLoad

  /// A table load that starts again after it was stopped for low memory.
  case resumedTableLoad

  case prefetch

  /// A read that renews something already shown.
  case renewal

  /// True for a read that nobody waits on to see a file at once, or that can run long.
  fileprivate var leavesAPlaceFree: Bool {
    switch self {
    case .beforeSave, .view: return false
    case .tableLoad, .resumedTableLoad, .prefetch, .renewal: return true
    }
  }

  /// Where a waiting read stands, lowest first. Work ahead of need, a renewal, and a load that was
  /// stopped stand behind every file somebody opened, whatever their caller says is selected.
  fileprivate func rank(isSelected: () -> Bool) -> Int {
    switch self {
    case .beforeSave: return 0
    case .view, .tableLoad: return isSelected() ? 1 : 2
    case .prefetch, .renewal, .resumedTableLoad: return 3
    }
  }
}

/// What the body of a read is told while it runs.
public final class ReadTurn: Sendable {
  private let cancelled = Atomic(false)

  /// False for a file on any other drive, which a reader must not leave to a process that maps it.
  public let isOnStartupDisk: Bool

  /// What is free on the volume of a local copy that the body makes.
  public let freeSpace: @Sendable (Int32) throws -> Int

  fileprivate init(
    isOnStartupDisk: Bool, freeSpace: @escaping @Sendable (Int32) throws -> Int
  ) {
    self.isOnStartupDisk = isOnStartupDisk
    self.freeSpace = freeSpace
  }

  /// True once the read's caller is gone. The body stops at its next chunk, which frees the place.
  /// `Task.isCancelled` says nothing here, since no task runs the body.
  public var isCancelled: Bool { cancelled.load(ordering: .relaxed) }

  fileprivate func cancel() {
    cancelled.store(true, ordering: .relaxed)
  }
}

/// Told that a read must wait for a place on `drive`, a name made to be read out, such as a quoted
/// volume name. What it returns is called once that wait is over, however it ended.
public typealias DriveWaiting = @MainActor (_ drive: String) -> @MainActor () -> Void

/// The turns that viewers' reads of file contents take, a few at a time for each drive.
///
/// A read of a file on a drive that stopped answering cannot be ended, and holds its thread until
/// the drive answers. So each read runs on a thread of its drive's own, never on Swift's shared
/// threads or the global queue, and holds one of the drive's places until it returns. A dead drive
/// then holds back reads of its own files and no others.
///
/// The bookkeeping is on the main actor, and no file is read or looked at there. Waiting for a place
/// has no time limit, since the read is withdrawn when its viewer closes.
@MainActor
public final class DriveReads {
  nonisolated public static let placesPerDrive = 4

  /// One line for the whole app. Its limits hold only while every viewer uses the same one.
  nonisolated public static let shared = DriveReads()

  nonisolated static let queueLabel = "uniterm.drive-read"

  /// One of a drive's places, from the grant until its read has returned. `giveBack(_:)` is the one
  /// way it is given up.
  private struct Place: Sendable {
    let drive: LookupDriveKey
    let kind: ReadKind
    let queue: DispatchQueue
  }

  private struct Waiter {
    let kind: ReadKind
    let order: UInt64
    let isSelected: @MainActor () -> Bool
    let granted: Answer<Place>
    let telling: Telling?
  }

  /// What one waiting read was told, so it is said only while it is true.
  @MainActor
  private final class Telling {
    private let waiting: DriveWaiting
    private var over: (@MainActor () -> Void)?

    init(_ waiting: @escaping DriveWaiting) {
      self.waiting = waiting
    }

    func say(_ drive: String) {
      if over == nil { over = waiting(drive) }
    }

    func unsay() {
      over?()
      over = nil
    }
  }

  private struct Line {
    var waiting: [Waiter] = []
    var idle: [DispatchQueue] = []
    var held = 0

    /// The places held by reads that are done with the drive and wait for something else.
    var parked = 0
    var leavingAPlaceFree = 0
    var resumedLoads = 0

    func admits(_ kind: ReadKind) -> Bool {
      if held >= DriveReads.placesPerDrive { return false }

      // One place never goes to a load or to work ahead of need, so a few long ones on a healthy
      // drive hold back no file that somebody opens.
      if kind.leavesAPlaceFree, leavingAPlaceFree >= DriveReads.placesPerDrive - 1 { return false }

      // A prefetch takes no last place whatever holds the others, since nobody has asked for it and
      // the user's next open is to find one.
      if kind == .prefetch, held >= DriveReads.placesPerDrive - 1 { return false }

      // Loads stopped for low memory come back one at a time, not in one burst.
      return kind != .resumedTableLoad || resumedLoads == 0
    }

    mutating func count(_ kind: ReadKind, by change: Int) {
      held += change

      if kind.leavesAPlaceFree { leavingAPlaceFree += change }

      if kind == .resumedTableLoad { resumedLoads += change }
    }
  }

  /// Bounds the files that reads hold open while they wait for a place.
  nonisolated public let lookedFiles = CheckedFileBudget()

  /// What a read's local copy asks for the free space. A test replaces it.
  public var freeSpace: @Sendable (Int32) throws -> Int = { try LocalCopy.freeSpace(of: $0) }

  private let volumes: @Sendable () -> [MountedVolume]
  nonisolated private let lookups = Mutex<(@Sendable (String) -> LookupWaitDrive?)?>(nil)
  /// The drives of the reads under way, by path and then by read, for words that are asked for off
  /// the main actor.
  nonisolated private let reading = Mutex<[String: [UInt64: LookupDriveKey]]>([:])
  private var lines: [LookupDriveKey: Line] = [:]
  private var arrivals: UInt64 = 0

  /// How long a viewer's words for an open stand before the drive is asked after again.
  nonisolated let openingPause: @Sendable () async throws -> Void

  /// `volumes` is the mount table, which is read without asking any server.
  nonisolated public init(
    volumes: @escaping @Sendable () -> [MountedVolume] = { MountTable.read() ?? [] },
    openingPause: @escaping @Sendable () async throws -> Void = {
      try await Task.sleep(for: .milliseconds(500))
    }
  ) {
    self.volumes = volumes
    self.openingPause = openingPause
  }

  /// How many places are held now, over all drives.
  public var held: Int { lines.values.reduce(0) { $0 + $1.held } }

  /// How many reads wait for a place, over all drives.
  public var waiting: Int {
    lines.values.reduce(0) { total, line in
      total + line.waiting.count { !$0.granted.isAnswered }
    }
  }

  /// True where a file of `device` is on the startup disk, which a process can map and read without
  /// waiting on a drive that stopped answering. A file there that a sync service has not downloaded
  /// can still make its reader wait.
  public func isOnStartupDisk(device: UInt64) -> Bool {
    drive(of: device) == .startupDisk
  }

  /// Gives `driveName` what the lookups know of the drive one of them waits on.
  nonisolated public func askLookups(
    _ find: @escaping @Sendable (String) -> LookupWaitDrive?
  ) {
    lookups.withLock { $0 = find }
  }

  /// The name, in quotes, of the drive that holds `path`, told with no call on any drive. Nil on the
  /// startup disk and where no name is known.
  ///
  /// A lookup of the path that is still out says which drive it has reached, links followed. A read
  /// of it under way knows the drive of its file, and so does a caller that gives the `device` of the
  /// open file or folder. With none of these, the mount table tells it from the path as written.
  nonisolated public func driveName(of path: String, heldOn device: UInt64? = nil) -> String? {
    switch lookups.withLock({ $0 })?(path) {
    case .named(let name): return "\u{201C}\(name)\u{201D}"
    case .unnamed: return nil
    case nil: break
    }

    let volumes = volumes()
    var held = reading.withLock { Set($0[path, default: [:]].values) }

    if held.isEmpty, let device {
      held = [LookupDriveKey.holding(device: device, in: volumes)]
    }

    let drive: LookupDriveKey

    if let first = held.first {
      // Reads of one path that are on different drives say nothing sure of either.
      guard held.count == 1 else { return nil }

      drive = first
    } else {
      guard let path = LookupPath(path), let volume = MountTable.volume(of: path, in: volumes)
      else { return nil }

      drive = LookupDriveKey(volume: volume)
    }

    return drive.shownName(in: volumes).map { "\u{201C}\($0)\u{201D}" }
  }

  /// What a viewer says in place of content while it opens the file at `path`.
  nonisolated public func openingText(of path: String?) -> String {
    guard let path, let drive = driveName(of: path) else { return "Opening\u{2026}" }

    return "Opening \u{201C}\((path as NSString).lastPathComponent)\u{201D} on \(drive)\u{2026}"
  }

  /// Runs `body` over the file of `source`, on a thread of the file's drive, once that drive has a
  /// place. A file that was let go is looked up again first. `body` never gets a file by its path.
  ///
  /// Cancelling the task answers at once. A read that waits leaves the line. One that runs keeps its
  /// place until `body` returns, and its result is dropped.
  ///
  /// `isSelected` is asked whenever a place comes free, and puts the tab in view first. Only a view
  /// or a table load can be put first.
  public func read<Value: Sendable>(
    _ source: SourceFile, as kind: ReadKind,
    isSelected: @escaping @MainActor () -> Bool = { false }, waiting: DriveWaiting? = nil,
    _ body: @escaping @Sendable (CheckedFile, ReadTurn) throws -> Value
  ) async throws -> Value {
    try await read(
      source, as: kind, isSelected: isSelected, waiting: waiting, parks: false, body, then: { $0 })
  }

  /// As above, and runs `then` over what `body` made while the place is still held, so a caller that
  /// has more to wait for takes no further read of this drive meanwhile. `then` must not touch the
  /// drive, and must end when its task is cancelled.
  public func read<Value: Sendable, Kept>(
    _ source: SourceFile, as kind: ReadKind,
    isSelected: @escaping @MainActor () -> Bool = { false }, waiting: DriveWaiting? = nil,
    _ body: @escaping @Sendable (CheckedFile, ReadTurn) throws -> Value,
    then: @MainActor (Value) async throws -> Kept
  ) async throws -> Kept {
    try await read(
      source, as: kind, isSelected: isSelected, waiting: waiting, parks: true, body, then: then)
  }

  /// `parks` is true where `then` waits for something that is not the drive.
  private func read<Value: Sendable, Kept>(
    _ source: SourceFile, as kind: ReadKind, isSelected: @escaping @MainActor () -> Bool,
    waiting: DriveWaiting?, parks: Bool,
    _ body: @escaping @Sendable (CheckedFile, ReadTurn) throws -> Value,
    then: @MainActor (Value) async throws -> Kept
  ) async throws -> Kept {
    // With no place held, so a look at a drive that does not answer takes none.
    await source.lookAhead()
    try Task.checkCancellation()

    // Without an identity there is no file to read, and `take()` says why.
    guard let seen = source.lookedIdentity else {
      _ = try await source.take()

      throw Self.noFile(source)
    }

    arrivals += 1

    let number = arrivals
    let path = source.url.path
    note(drive(of: seen), of: path, for: number)
    defer { note(nil, of: path, for: number) }

    var place: Place? = try await wait(
      on: drive(of: seen), as: kind, isSelected: isSelected, waiting: waiting)
    defer { if let place { giveBack(place) } }

    guard let file = try await source.take() else { throw Self.noFile(source) }

    try Task.checkCancellation()

    // A file that was looked up again can be on another drive by now, and waits in that line. The
    // file is held meanwhile, so it cannot move again.
    let drive = drive(of: file.identity)
    note(drive, of: path, for: number)

    if let held = place, held.drive != drive {
      place = nil
      giveBack(held)
      place = try await wait(on: drive, as: kind, isSelected: isSelected, waiting: waiting)
    }

    guard let handed = place else { throw CancellationError() }

    place = nil

    // The place goes with the body. It comes back here unless the caller left while the body ran.
    let made = try await run(on: handed) { turn in try body(file, turn) }
    place = handed

    let value = try made.get()

    guard parks else { return try await then(value) }

    // Undone before the place is given back, which looks at the line again.
    lines[handed.drive]?.parked += 1
    defer { lines[handed.drive]?.parked -= 1 }
    tell(handed.drive)

    return try await then(value)
  }

  /// Runs `body` on a thread of the drive that holds `identity`, once that drive has a place. It is
  /// for a read that opens its own files, such as a walk confined to a folder. Cancelling the task
  /// does what it does for `read`.
  public func run<Value: Sendable>(
    onDriveOf identity: FileIdentity, as kind: ReadKind,
    isSelected: @escaping @MainActor () -> Bool = { false }, waiting: DriveWaiting? = nil,
    _ body: @escaping @Sendable (ReadTurn) throws -> Value
  ) async throws -> Value {
    try await run(
      on: drive(of: identity), as: kind, isSelected: isSelected, waiting: waiting, body)
  }

  /// As above, for a file that is held open and whose drive nothing has looked up. The drive is told
  /// by the file's path, which the system gives without asking the drive.
  public func run<Value: Sendable>(
    onDriveOfOpen descriptor: Int32, as kind: ReadKind,
    isSelected: @escaping @MainActor () -> Bool = { false },
    _ body: @escaping @Sendable (ReadTurn) throws -> Value
  ) async throws -> Value {
    let device = MountTable.device(ofOpen: descriptor, in: volumes())

    return try await run(
      on: drive(of: device), as: kind, isSelected: isSelected, waiting: nil, body)
  }

  private func run<Value: Sendable>(
    on drive: LookupDriveKey, as kind: ReadKind, isSelected: @escaping @MainActor () -> Bool,
    waiting: DriveWaiting?, _ body: @escaping @Sendable (ReadTurn) throws -> Value
  ) async throws -> Value {
    let place = try await wait(on: drive, as: kind, isSelected: isSelected, waiting: waiting)
    let made = try await run(on: place, body)
    giveBack(place)

    return try made.get()
  }

  private func note(_ drive: LookupDriveKey?, of path: String, for number: UInt64) {
    reading.withLock { reading in
      reading[path, default: [:]][number] = drive

      if reading[path]?.isEmpty == true { reading[path] = nil }
    }
  }

  private static func noFile(_ source: SourceFile) -> any Error {
    source.whyNoFile
      ?? SourceUncheckedError(file: source.url, reason: "uniterm has no open file to read.")
  }

  private func drive(of identity: FileIdentity) -> LookupDriveKey {
    drive(of: identity.device)
  }

  private func drive(of device: UInt64) -> LookupDriveKey {
    LookupDriveKey.holding(device: device, in: volumes())
  }

  /// What a drive is called where uniterm says that it waits for it, from the mount table alone.
  private func name(of drive: LookupDriveKey) -> String {
    if drive == .startupDisk { return "the startup disk" }

    return drive.shownName(in: volumes()).map { "\u{201C}\($0)\u{201D}" }
      ?? "a drive that is not answering"
  }

  private func wait(
    on drive: LookupDriveKey, as kind: ReadKind, isSelected: @escaping @MainActor () -> Bool,
    waiting: DriveWaiting?
  ) async throws -> Place {
    let granted = Answer<Place>()
    let telling = waiting.map(Telling.init)

    arrivals += 1
    lines[drive, default: Line()].waiting.append(
      Waiter(
        kind: kind, order: arrivals, isSelected: isSelected, granted: granted, telling: telling))
    pump(drive)
    defer { telling?.unsay() }

    let place = try await withTaskCancellationHandler {
      try await granted.value()
    } onCancel: {
      // The answer is settled here, so a place that comes free now passes this read by.
      if granted.resolve(.failure(CancellationError())) {
        Task { @MainActor in self.dropCancelled(on: drive) }
      }
    }

    // A place granted to a read that was cancelled before it resumed goes back.
    if Task.isCancelled {
      giveBack(place)

      throw CancellationError()
    }

    return place
  }

  private func dropCancelled(on drive: LookupDriveKey) {
    lines[drive]?.waiting.removeAll { $0.granted.isAnswered }
    pump(drive)
  }

  /// Grants the places that are free, by each read's rank and then by who asked first.
  private func pump(_ drive: LookupDriveKey) {
    while var line = lines[drive] {
      line.waiting.removeAll { $0.granted.isAnswered }

      let ranked = line.waiting.indices.filter { line.admits(line.waiting[$0].kind) }.map {
        let waiter = line.waiting[$0]
        let rank = waiter.kind.rank(isSelected: waiter.isSelected)

        return (index: $0, rank: rank, order: waiter.order)
      }

      guard let next = ranked.min(by: { ($0.rank, $0.order) < ($1.rank, $1.order) }) else {
        // A drive with nothing held and nothing waiting is forgotten, with its threads.
        lines[drive] = line.held == 0 && line.waiting.isEmpty ? nil : line
        tell(drive)

        return
      }

      let waiter = line.waiting.remove(at: next.index)
      let queue =
        line.idle.popLast() ?? DispatchQueue(label: Self.queueLabel, qos: .userInitiated)
      let place = Place(drive: drive, kind: waiter.kind, queue: queue)

      if waiter.granted.resolve(.success(place)) {
        line.count(waiter.kind, by: 1)
      } else {
        line.idle.append(queue)
      }

      lines[drive] = line
    }
  }

  /// Tells each read that waits on `drive` that it does, but only while some place there is held by a
  /// read that is still reading. With none, the wait is for what comes after a read, and words that
  /// name the drive would be untrue.
  private func tell(_ drive: LookupDriveKey) {
    guard let line = lines[drive] else { return }

    for waiter in line.waiting where !waiter.granted.isAnswered {
      guard let telling = waiter.telling else { continue }

      if line.held > line.parked {
        telling.say(name(of: drive))
      } else {
        telling.unsay()
      }
    }
  }

  private func giveBack(_ place: Place) {
    lines[place.drive]?.count(place.kind, by: -1)
    lines[place.drive]?.idle.append(place.queue)
    pump(place.drive)
  }

  /// Gives the caller what the body made, and the place with it. A caller that is gone takes nothing,
  /// and what was made is let go on the place's thread before the place returns, since unmapping or
  /// closing a file of a dead drive can block.
  private func deliver<Value: Sendable>(
    _ late: Late<Value>, to answer: Answer<Result<Value, any Error>>, from place: Place
  ) {
    if answer.resolve(.success(late.take())) { return }

    place.queue.async {
      late.drop()

      DispatchQueue.main.async {
        MainActor.assumeIsolated { self.giveBack(place) }
      }
    }
  }

  /// Runs `body` on the place's thread. What it returns or throws comes back with the place, which
  /// the caller then gives back. A call that throws has seen to the place itself, which stays held
  /// until `body` has returned.
  private func run<Value: Sendable>(
    on place: Place, _ body: @escaping @Sendable (ReadTurn) throws -> Value
  ) async throws -> Result<Value, any Error> {
    if Task.isCancelled {
      giveBack(place)

      throw CancellationError()
    }

    let turn = ReadTurn(
      isOnStartupDisk: place.drive == .startupDisk, freeSpace: freeSpace)
    let told = ReadDrive(drive: place.drive, volumes: volumes)
    let answer = Answer<Result<Value, any Error>>()

    place.queue.async {
      let late = Late(
        Result { () throws -> Value in
          if turn.isCancelled { throw CancellationError() }

          return try ReadDrive.$current.withValue(told) { try body(turn) }
        })

      DispatchQueue.main.async {
        MainActor.assumeIsolated { self.deliver(late, to: answer, from: place) }
      }
    }

    return try await withTaskCancellationHandler {
      try await answer.value()
    } onCancel: {
      turn.cancel()
      answer.resolve(.failure(CancellationError()))
    }
  }
}

/// A result on its way from a place's thread, in one holder so that it is in one hand at a time.
private final class Late<Value: Sendable>: Sendable {
  private let result: Mutex<Result<Value, any Error>?>

  init(_ result: Result<Value, any Error>) {
    self.result = Mutex(result)
  }

  /// Empty only once taken or dropped, and each happens once.
  func take() -> Result<Value, any Error> {
    result.withLock { result in
      defer { result = nil }

      return result ?? .failure(CancellationError())
    }
  }

  func drop() {
    result.withLock { $0 = nil }
  }
}

/// An answer given once, by whichever of its givers is first, to the one caller that waits for it.
private final class Answer<Value: Sendable>: Sendable {
  private struct State {
    var result: Result<Value, any Error>?
    var continuation: CheckedContinuation<Value, any Error>?
    var isAnswered = false
  }

  private let state = Mutex(State())

  var isAnswered: Bool { state.withLock { $0.isAnswered } }

  /// False when the answer was given already, and then `result` is not asked for.
  @discardableResult
  func resolve(_ result: @autoclosure () -> Result<Value, any Error>) -> Bool {
    state.withLock { state in
      guard !state.isAnswered else { return false }

      state.isAnswered = true

      if let continuation = state.continuation {
        state.continuation = nil
        continuation.resume(with: result())
      } else {
        state.result = result()
      }

      return true
    }
  }

  func value() async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      let ready = state.withLock { state -> Result<Value, any Error>? in
        guard let result = state.result else {
          state.continuation = continuation

          return nil
        }

        state.result = nil

        return result
      }

      if let ready { continuation.resume(with: ready) }
    }
  }
}
