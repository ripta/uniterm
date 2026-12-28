import Darwin
import Foundation
import LookupWire
import XCTest

@testable import LookupServing

/// Answers from closures, so a test can record what was asked or hold an answer back.
private struct ScriptedLookups: LookupOperations {
  var onInfo: @Sendable (LookupPath) -> Result<LookupInfo, LookupFailure> = { _ in
    .failure(.posix(ENOENT))
  }
  var onList: @Sendable (LookupPath) -> [LookupEntry] = { _ in [] }
  var listing: (@Sendable (() -> Bool, ([LookupEntry]) -> Void) -> Void)?
  var onNameWatch:
    @Sendable (
      LookupPath, @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
      @escaping @Sendable (LookupNameEvent) -> Void
    ) -> LookupNameWatch = { _, _, _ in LookupNameWatch(arm: { nil }, stop: {}) }
  var onFolderWatch: @Sendable (@escaping @Sendable () -> Void) -> LookupFolderWatch = { _ in
    LookupFolderWatch(arm: { _ in true }, stop: {})
  }

  var onReach: @Sendable (LookupPath, [Data], () -> Bool) -> Result<[Int], LookupReachFailure> = {
    _, _, _ in .success([])
  }

  func info(_ path: LookupPath) -> Result<LookupInfo, LookupFailure> { onInfo(path) }

  func openMember(_ path: LookupPath, of folder: LookupFolderID)
    -> Result<LookupOpenedFile, LookupFailure>
  {
    .failure(.otherFolder)
  }

  func reach(_ folder: LookupPath, names: [Data], wanted: () -> Bool)
    -> Result<[Int], LookupReachFailure>
  {
    onReach(folder, names, wanted)
  }

  func list(
    _ path: LookupPath, of folder: LookupFolderID?, opened: (LookupPath?) -> Bool,
    wanted: () -> Bool, batch: ([LookupEntry]) -> Void
  ) -> LookupFailure? {
    guard opened(path) else { return nil }

    if let listing {
      listing(wanted, batch)
    } else {
      batch(onList(path))
    }

    return nil
  }

  func nameWatch(
    _ path: LookupPath,
    retire: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
    report: @escaping @Sendable (LookupNameEvent) -> Void
  ) -> LookupNameWatch {
    onNameWatch(path, retire, report)
  }

  func folderWatch(changed: @escaping @Sendable () -> Void) -> LookupFolderWatch {
    onFolderWatch(changed)
  }

  func makeBookmark(_ path: LookupPath) -> Result<Data, LookupFailure> { .success(path.bytes) }

  func resolveBookmark(_ bookmark: Data)
    -> Result<LookupBookmarkTarget, LookupFailure>
  {
    guard let path = LookupPath(bytes: bookmark) else { return .failure(.posix(ENOENT)) }

    return .success(LookupBookmarkTarget(path: path, isStale: false, isInTrash: false))
  }

  var onOpen: @Sendable (LookupPath) -> Result<LookupOpenedFile, LookupFailure> = { _ in
    .failure(.posix(ENOENT))
  }
  var onLink: @Sendable (LookupPath) -> LookupLink? = { _ in nil }

  func open(_ path: LookupPath) -> Result<LookupOpenedFile, LookupFailure> { onOpen(path) }
  func openHeld(_ path: LookupPath) -> Result<LookupOpenedFile, LookupFailure> { onOpen(path) }

  func link(on path: LookupPath) -> LookupLink? { onLink(path) }
}

private final class Steps: @unchecked Sendable {
  private let lock = NSLock()
  private var steps: [String] = []

  var all: [String] { lock.withLock { steps } }

  func add(_ step: String) {
    lock.withLock { steps.append(step) }
  }
}

private final class Reports: @unchecked Sendable {
  private let lock = NSLock()
  private var reports: [String: @Sendable (LookupNameEvent) -> Void] = [:]

  func set(_ name: String, _ report: @escaping @Sendable (LookupNameEvent) -> Void) {
    lock.withLock { reports[name] = report }
  }

  func report(_ name: String, _ event: LookupNameEvent) {
    lock.withLock { reports[name] }?(event)
  }
}

private final class Changes: @unchecked Sendable {
  private let lock = NSLock()
  private var changed: (@Sendable () -> Void)?

  func set(_ body: @escaping @Sendable () -> Void) {
    lock.withLock { changed = body }
  }

  func report() {
    lock.withLock { changed }?()
  }
}

/// The server in this process, on one end of a socketpair.
final class LookupServerTests: XCTestCase {
  private func serve(_ operations: ScriptedLookups) throws -> LookupChannel {
    let (app, helper) = try FramedSocket.pair()
    let server = LookupServer(socket: helper, operations: operations)
    let channel = LookupChannel(socket: app)
    let ended = DispatchSemaphore(value: 0)

    Thread {
      _ = server.run()
      ended.signal()
    }.start()

    addTeardownBlock {
      channel.close()
      XCTAssertEqual(ended.wait(timeout: .now() + 30), .success)
    }

    limitReads(app)
    try channel.connect()

    return channel
  }

  /// Catches a stuck lookup that holds up the thread that reads messages, or the one other lookups
  /// run on.
  func testAStuckLookupDoesNotBlockAnother() throws {
    let release = DispatchSemaphore(value: 0)
    let stuck = try XCTUnwrap(LookupPath("/stuck"))
    let healthy = try XCTUnwrap(LookupPath("/healthy"))
    let channel = try serve(
      ScriptedLookups(onInfo: { path in
        if path == stuck { release.wait() }

        return .failure(.posix(ENOENT))
      }))

    defer { release.signal() }

    try channel.send(.info(request: 1, path: stuck))
    try channel.send(.info(request: 2, path: healthy))

    XCTAssertEqual(
      try channel.receive().message, .failed(request: 2, failure: .posix(ENOENT)))

    release.signal()

    XCTAssertEqual(
      try channel.receive().message, .failed(request: 1, failure: .posix(ENOENT)))
  }

  /// Catches a request refused for a link answered without saying where the link is, which costs
  /// uniterm a lookup for each name before it, or a link told of for another failure.
  func testARequestRefusedForALinkSaysWhereTheLinkIs() throws {
    let link = LookupLink(name: 1, target: Data("/elsewhere".utf8))
    let asked = try XCTUnwrap(LookupPath("/a/b/c"))
    let channel = try serve(
      ScriptedLookups(
        onInfo: { _ in .failure(.posix(ELOOP)) },
        onReach: { _, _, _ in .failure(LookupReachFailure(failure: .posix(ELOOP))) },
        onOpen: { path in .failure(.posix(path == asked ? ELOOP : EACCES)) },
        onLink: { $0 == asked ? link : nil }))

    for message: LookupAppMessage in [
      .info(request: 1, path: asked), .open(request: 2, path: asked),
      .reach(request: 3, folder: asked, names: []),
    ] {
      try channel.send(message)

      guard case .linked(_, let found) = try channel.receive().message else {
        return XCTFail("\(message)")
      }

      XCTAssertEqual(found, link)
    }

    let other = try XCTUnwrap(LookupPath("/other"))

    try channel.send(.info(request: 4, path: other))
    XCTAssertEqual(
      try channel.receive().message, .failed(request: 4, failure: .posix(ELOOP)),
      "no link was found")
    try channel.send(.open(request: 5, path: other))
    XCTAssertEqual(try channel.receive().message, .failed(request: 5, failure: .posix(EACCES)))
  }

  /// Catches a name repaired or cut between the socket and the file-system call, either way.
  func testBytesThatAreNotTextReachTheLookupAndComeBackUnchanged() throws {
    let raw = Data([0x2F, 0xFF, 0xFE, 0x41])
    let name = Data([0xC0, 0x80, 0x42])
    let path = try XCTUnwrap(LookupPath(bytes: raw))
    let channel = try serve(
      ScriptedLookups(onList: { asked in
        [LookupEntry(name: asked.bytes == raw ? name : Data("wrong".utf8), kind: .folder)]
      }))

    try channel.send(.list(request: 1, watch: 0, path: path))

    XCTAssertEqual(
      try channel.receive().message, .folder(request: 1, realPath: path, isWatched: false))
    XCTAssertEqual(
      try channel.receive().message,
      .entries(request: 1, entries: [LookupEntry(name: name, kind: .folder)]))
    XCTAssertEqual(try channel.receive().message, .listed(request: 1))

    try channel.send(.makeBookmark(request: 2, path: path))

    XCTAssertEqual(try channel.receive().message, .bookmark(request: 2, bookmark: raw))
  }

  /// Catches a name of a drag repaired or cut on its way to the file-system call.
  func testAReachCarriesItsNamesAsBytes() throws {
    let folder = try XCTUnwrap(LookupPath("/a"))
    let names = [Data([0xC0, 0x80, 0x42]), Data("b".utf8)]
    let channel = try serve(
      ScriptedLookups(onReach: { asked, found, _ in
        asked == folder && found == names
          ? .success([1]) : .failure(LookupReachFailure(failure: .posix(EBADF)))
      }))

    try channel.send(.reach(request: 1, folder: folder, names: names))

    XCTAssertEqual(try channel.receive().message, .reached(request: 1, elsewhere: [1]))
  }

  /// Catches a name that could not be looked at answered as if the whole folder could not.
  func testAReachSaysWhichNameCouldNotBeLookedAt() throws {
    let folder = try XCTUnwrap(LookupPath("/a"))
    let channel = try serve(
      ScriptedLookups(onReach: { _, _, _ in
        .failure(LookupReachFailure(row: 1, failure: .posix(EIO)))
      }))

    try channel.send(.reach(request: 1, folder: folder, names: [Data("b".utf8), Data("c".utf8)]))

    XCTAssertEqual(
      try channel.receive().message, .unreached(request: 1, row: 1, failure: .posix(EIO)))
  }

  /// Catches a withdrawn reach that is not told to stop, or is answered as if it were still wanted.
  func testAWithdrawnReachIsToldToStop() throws {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let folder = try XCTUnwrap(LookupPath("/a"))
    let stopped = Steps()
    let channel = try serve(
      ScriptedLookups(onReach: { _, _, wanted in
        started.signal()
        _ = release.wait(timeout: .now() + 30)
        stopped.add(wanted() ? "wanted" : "unwanted")

        return .success([])
      }))

    defer { release.signal() }

    try channel.send(.reach(request: 1, folder: folder, names: [Data("b".utf8)]))
    XCTAssertEqual(started.wait(timeout: .now() + 30), .success)
    try channel.send(.withdraw(request: 1))

    // The next reply shows the withdrawal was read, since the server reads in order.
    try channel.send(.info(request: 2, path: folder))
    XCTAssertEqual(
      try channel.receive().message, .failed(request: 2, failure: .posix(ENOENT)))

    release.signal()

    XCTAssertEqual(try channel.receive().message, .withdrawn(request: 1))
    XCTAssertEqual(stopped.all, ["unwanted"])
  }

  /// Catches a change told while the watch was still starting being lost, and one that waits for
  /// the reply.
  func testAChangeDuringTheStartReachesUniterm() throws {
    let channel = try serve(
      ScriptedLookups(onNameWatch: { _, _, report in
        LookupNameWatch(
          arm: {
            report(.changed)

            return nil
          }, stop: {})
      }))

    try channel.send(.watch(request: 1, watch: 5, path: try XCTUnwrap(LookupPath("/a"))))

    XCTAssertEqual(try channel.receive().message, .changed(watch: 5))
    XCTAssertEqual(try channel.receive().message, .watching(request: 1))
  }

  /// Catches a stop that waits for the start of its watch, which can block for as long as a mount
  /// does not answer, and a watch that was stopped and still tells.
  func testAWatchStoppedWhileItStartsIsStoppedAtOnceAndTellsNothing() throws {
    let release = DispatchSemaphore(value: 0)
    let started = DispatchSemaphore(value: 0)
    let stopped = DispatchSemaphore(value: 0)
    let channel = try serve(
      ScriptedLookups(onNameWatch: { _, _, report in
        LookupNameWatch(
          arm: {
            started.signal()
            release.wait()
            report(.changed)

            return .posix(ECANCELED)
          }, stop: { stopped.signal() })
      }))

    defer { release.signal() }

    let path = try XCTUnwrap(LookupPath("/a"))

    try channel.send(.watch(request: 1, watch: 5, path: path))
    XCTAssertEqual(started.wait(timeout: .now() + 30), .success)

    try channel.send(.stop(watch: 5))
    XCTAssertEqual(stopped.wait(timeout: .now() + 30), .success)

    release.signal()

    XCTAssertEqual(
      try channel.receive().message, .failed(request: 1, failure: .posix(ECANCELED)))
  }

  /// Catches a second request for a number that leaves the first watch running, or lets it go on
  /// telling, and a watch that lost its folder still held or not said.
  func testAWatchSetUpAgainReplacesTheOneItsNumberHad() throws {
    let steps = Steps()
    let reports = Reports()
    let channel = try serve(
      ScriptedLookups(onNameWatch: { path, _, report in
        let name = path.text ?? "?"
        reports.set(name, report)

        return LookupNameWatch(arm: { nil }, stop: { steps.add("stopped \(name)") })
      }))

    for (request, name) in [(UInt64(1), "/a"), (2, "/b")] {
      try channel.send(
        .watch(request: request, watch: 5, path: try XCTUnwrap(LookupPath(name))))
      XCTAssertEqual(try channel.receive().message, .watching(request: request))
    }

    XCTAssertEqual(steps.all, ["stopped /a"])

    reports.report("/a", .changed)
    reports.report("/b", .lost)
    XCTAssertEqual(try channel.receive().message, .unwatched(watch: 5))

    // It is gone, so a stop finds nothing, and neither does what it tells later.
    reports.report("/b", .changed)
    try channel.send(.stop(watch: 5))
    try channel.send(.info(request: 3, path: try XCTUnwrap(LookupPath("/a"))))
    XCTAssertEqual(
      try channel.receive().message, .failed(request: 3, failure: .posix(ENOENT)))
    XCTAssertEqual(steps.all, ["stopped /a"])
  }

  /// Catches a withdrawn lookup answered before its call returns, which would free its place while a
  /// worker is still stuck, answered with what it found, or not answered at all.
  func testAWithdrawnLookupIsAnsweredOnceItsCallReturns() throws {
    let release = DispatchSemaphore(value: 0)
    let started = DispatchSemaphore(value: 0)
    let stuck = try XCTUnwrap(LookupPath("/stuck"))
    let channel = try serve(
      ScriptedLookups(onInfo: { path in
        if path == stuck {
          started.signal()
          release.wait()
        }

        return .failure(.posix(ENOENT))
      }))

    defer { release.signal() }

    try channel.send(.info(request: 1, path: stuck))
    XCTAssertEqual(started.wait(timeout: .now() + 30), .success)

    try channel.send(.withdraw(request: 1))
    try channel.send(.info(request: 2, path: try XCTUnwrap(LookupPath("/a"))))
    XCTAssertEqual(
      try channel.receive().message, .failed(request: 2, failure: .posix(ENOENT)))

    release.signal()

    XCTAssertEqual(try channel.receive().message, .withdrawn(request: 1))
  }

  /// Catches a lookup that waits for a worker being left unanswered, or made after it was withdrawn.
  func testAWithdrawnLookupThatWaitsForAWorkerIsAnsweredAtOnceAndNeverMade() throws {
    let release = DispatchSemaphore(value: 0)
    let started = DispatchSemaphore(value: 0)
    let made = DispatchSemaphore(value: 0)
    let count = LookupProtocol.maxConcurrentLookups
    let queued = try XCTUnwrap(LookupPath("/queued"))
    let channel = try serve(
      ScriptedLookups(onInfo: { path in
        if path == queued {
          made.signal()
        } else {
          started.signal()
          release.wait()
        }

        return .failure(.posix(ENOENT))
      }))

    defer {
      for _ in 0..<count { release.signal() }
    }

    for request in 1...count {
      try channel.send(.info(request: UInt64(request), path: try XCTUnwrap(LookupPath("/a"))))
    }

    for _ in 1...count {
      XCTAssertEqual(started.wait(timeout: .now() + 30), .success)
    }

    try channel.send(.info(request: 100, path: queued))
    try channel.send(.withdraw(request: 100))

    XCTAssertEqual(try channel.receive().message, .withdrawn(request: 100))

    for _ in 0..<count { release.signal() }

    for _ in 1...count { _ = try channel.receive() }

    XCTAssertEqual(made.wait(timeout: .now()), .timedOut)
  }

  /// Catches a listing that reads on after nobody wants it.
  func testAWithdrawnListingStops() throws {
    let listing = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let channel = try serve(
      ScriptedLookups(listing: { wanted, batch in
        batch([LookupEntry(name: Data("a".utf8), kind: .folder)])
        listing.signal()
        release.wait()

        // The withdraw has been read once the barrier's reply arrived.
        XCTAssertFalse(wanted())
        batch([LookupEntry(name: Data("b".utf8), kind: .folder)])
      }))

    defer { release.signal() }

    let path = try XCTUnwrap(LookupPath("/a"))

    try channel.send(.list(request: 1, watch: 0, path: path))
    XCTAssertEqual(
      try channel.receive().message, .folder(request: 1, realPath: path, isWatched: false))
    XCTAssertEqual(
      try channel.receive().message,
      .entries(request: 1, entries: [LookupEntry(name: Data("a".utf8), kind: .folder)]))
    XCTAssertEqual(listing.wait(timeout: .now() + 30), .success)

    try channel.send(.withdraw(request: 1))
    try channel.send(.info(request: 2, path: path))
    XCTAssertEqual(
      try channel.receive().message, .failed(request: 2, failure: .posix(ENOENT)))

    release.signal()

    XCTAssertEqual(try channel.receive().message, .withdrawn(request: 1))
  }

  /// Catches a watch armed after a name is read, so a change between the two is missed.
  func testTheFolderIsWatchedBeforeItsFirstNameIsRead() throws {
    let steps = Steps()
    let channel = try serve(
      ScriptedLookups(
        listing: { _, batch in
          steps.add("read")
          batch([LookupEntry(name: Data("a".utf8), kind: .folder)])
        },
        onFolderWatch: { _ in
          LookupFolderWatch(
            arm: { path in
              steps.add("arm \(path.text ?? "?")")
              return true
            }, stop: {})
        }))
    let path = try XCTUnwrap(LookupPath("/a"))

    try channel.send(.list(request: 1, watch: 5, path: path))

    XCTAssertEqual(
      try channel.receive().message, .folder(request: 1, realPath: path, isWatched: true))
    _ = try channel.receive()
    XCTAssertEqual(try channel.receive().message, .listed(request: 1))
    XCTAssertEqual(steps.all, ["arm /a", "read"])
  }

  /// Catches a second listing of a watch that opens a second watch, a change reported under another
  /// number, a stop that leaves the watch running, and a number used again that finds the old one.
  func testListingsOfOneWatchShareItUntilItIsStopped() throws {
    let steps = Steps()
    let changes = Changes()
    let channel = try serve(
      ScriptedLookups(
        listing: { _, _ in },
        onFolderWatch: { changed in
          steps.add("made")
          changes.set(changed)

          return LookupFolderWatch(arm: { _ in false }, stop: { steps.add("stopped") })
        }))
    let path = try XCTUnwrap(LookupPath("/a"))

    for request in [UInt64(1), 2] {
      try channel.send(.list(request: request, watch: 5, path: path))
      XCTAssertEqual(
        try channel.receive().message,
        .folder(request: request, realPath: path, isWatched: false))
      XCTAssertEqual(try channel.receive().message, .listed(request: request))
    }

    XCTAssertEqual(steps.all, ["made"])

    changes.report()
    XCTAssertEqual(try channel.receive().message, .changed(watch: 5))

    try channel.send(.stop(watch: 5))
    try channel.send(.list(request: 3, watch: 5, path: path))
    _ = try channel.receive()
    _ = try channel.receive()

    XCTAssertEqual(steps.all, ["made", "stopped", "made"])
  }

  /// Catches a stop that waits for the start of its watch, which can block for as long as a mount
  /// does not answer.
  func testAWatchThatIsStillStartingIsStoppedWithoutWaiting() throws {
    let release = DispatchSemaphore(value: 0)
    let started = DispatchSemaphore(value: 0)
    let stopped = DispatchSemaphore(value: 0)
    let channel = try serve(
      ScriptedLookups(onFolderWatch: { _ in
        LookupFolderWatch(
          arm: { _ in
            started.signal()
            release.wait()

            return false
          }, stop: { stopped.signal() })
      }))

    defer { release.signal() }

    let path = try XCTUnwrap(LookupPath("/a"))

    try channel.send(.list(request: 1, watch: 5, path: path))
    XCTAssertEqual(started.wait(timeout: .now() + 30), .success)

    try channel.send(.stop(watch: 5))

    XCTAssertEqual(stopped.wait(timeout: .now() + 30), .success)
    release.signal()
  }

  /// Catches a second request under a number that is still out, whose replies uniterm could not
  /// tell apart.
  func testANumberStillInUseEndsTheConnection() throws {
    let release = DispatchSemaphore(value: 0)
    let channel = try serve(
      ScriptedLookups(onInfo: { _ in
        release.wait()

        return .failure(.posix(ENOENT))
      }))

    defer { release.signal() }

    let path = try XCTUnwrap(LookupPath("/a"))

    try channel.send(.info(request: 1, path: path))
    try channel.send(.info(request: 1, path: path))

    XCTAssertThrowsError(try channel.receive())
  }

  /// Catches closes of watches on a dead mount taking every thread the lookups run on.
  func testStuckWatchClosesDoNotStopOtherLookups() throws {
    let release = DispatchSemaphore(value: 0)
    let count = 80
    let channel = try serve(
      ScriptedLookups(onNameWatch: { _, retire, _ in
        LookupNameWatch(arm: { nil }, stop: { retire { release.wait() } })
      }))

    defer {
      for _ in 0..<count { release.signal() }
    }

    let path = try XCTUnwrap(LookupPath("/a"))

    for request in 1...UInt64(count) {
      try channel.send(.watch(request: request, watch: request, path: path))
      XCTAssertEqual(try channel.receive().message, .watching(request: request))
    }

    for watch in 1...UInt64(count) {
      try channel.send(.stop(watch: watch))
    }

    try channel.send(.info(request: 100, path: path))

    XCTAssertEqual(
      try channel.receive().message, .failed(request: 100, failure: .posix(ENOENT)))
  }

  func testStopEndsARunningWatch() throws {
    let ended = DispatchSemaphore(value: 0)
    let channel = try serve(
      ScriptedLookups(onNameWatch: { _, _, _ in
        LookupNameWatch(arm: { nil }, stop: { ended.signal() })
      }))

    try channel.send(.watch(request: 1, watch: 5, path: try XCTUnwrap(LookupPath("/a"))))
    XCTAssertEqual(try channel.receive().message, .watching(request: 1))

    try channel.send(.stop(watch: 5))

    XCTAssertEqual(ended.wait(timeout: .now() + 30), .success)
  }
}
