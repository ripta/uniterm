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
  var onWatch: @Sendable (@escaping @Sendable () -> Void) -> LookupWatch = { _ in LookupWatch {} }

  func info(_ path: LookupPath) -> Result<LookupInfo, LookupFailure> { onInfo(path) }

  func list(
    _ path: LookupPath, opened: (LookupPath?) -> Bool, wanted: () -> Bool,
    batch: ([LookupEntry]) -> Void
  ) -> LookupFailure? {
    guard opened(path) else { return nil }

    if let listing {
      listing(wanted, batch)
    } else {
      batch(onList(path))
    }

    return nil
  }

  func watch(
    _ target: LookupWatchTarget, _ path: LookupPath, changed: @escaping @Sendable () -> Void
  ) -> Result<LookupWatch, LookupFailure> {
    .success(onWatch(changed))
  }

  func makeBookmark(_ path: LookupPath) -> Result<Data, LookupFailure> { .success(path.bytes) }

  func resolveBookmark(_ bookmark: Data)
    -> Result<(path: LookupPath, isStale: Bool), LookupFailure>
  {
    guard let path = LookupPath(bytes: bookmark) else { return .failure(.posix(ENOENT)) }

    return .success((path, false))
  }

  func open(_ path: LookupPath) -> Result<Int32, LookupFailure> { .failure(.posix(ENOENT)) }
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

  /// Catches a name repaired or cut between the socket and the file-system call, either way.
  func testBytesThatAreNotTextReachTheLookupAndComeBackUnchanged() throws {
    let raw = Data([0x2F, 0xFF, 0xFE, 0x41])
    let name = Data([0xC0, 0x80, 0x42])
    let path = try XCTUnwrap(LookupPath(bytes: raw))
    let channel = try serve(
      ScriptedLookups(onList: { asked in
        [LookupEntry(name: asked.bytes == raw ? name : Data("wrong".utf8), kind: .folder)]
      }))

    try channel.send(.list(request: 1, listing: .plain, path: path))

    XCTAssertEqual(try channel.receive().message, .folder(request: 1, realPath: path))
    XCTAssertEqual(
      try channel.receive().message,
      .entries(request: 1, entries: [LookupEntry(name: name, kind: .folder)]))
    XCTAssertEqual(try channel.receive().message, .listed(request: 1))

    try channel.send(.makeBookmark(request: 2, path: path))

    XCTAssertEqual(try channel.receive().message, .bookmark(request: 2, bookmark: raw))
  }

  /// Catches a change reported while the watch was still starting being lost, or sent before the
  /// watch is said to be set up.
  func testAChangeDuringTheStartFollowsTheWatchingReply() throws {
    let channel = try serve(
      ScriptedLookups(onWatch: { changed in
        changed()

        return LookupWatch {}
      }))

    try channel.send(.watch(request: 1, target: .folder, path: try XCTUnwrap(LookupPath("/a"))))

    XCTAssertEqual(try channel.receive().message, .watching(request: 1))
    XCTAssertEqual(try channel.receive().message, .changed(request: 1))
  }

  /// Catches a watch that starts after its stop and is then left running.
  func testAWatchStoppedWhileItStartsIsEnded() throws {
    let release = DispatchSemaphore(value: 0)
    let started = DispatchSemaphore(value: 0)
    let ended = DispatchSemaphore(value: 0)
    let channel = try serve(
      ScriptedLookups(onWatch: { _ in
        started.signal()
        release.wait()

        return LookupWatch { ended.signal() }
      }))

    defer { release.signal() }

    let path = try XCTUnwrap(LookupPath("/a"))

    try channel.send(.watch(request: 1, target: .folder, path: path))
    XCTAssertEqual(started.wait(timeout: .now() + 30), .success)

    try channel.send(.stop(request: 1))

    // The next reply shows the stop was read, since the server reads in order.
    try channel.send(.info(request: 2, path: path))
    XCTAssertEqual(
      try channel.receive().message, .failed(request: 2, failure: .posix(ENOENT)))

    release.signal()

    XCTAssertEqual(ended.wait(timeout: .now() + 30), .success)
    XCTAssertEqual(try channel.receive().message, .withdrawn(request: 1))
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

    try channel.send(.list(request: 1, listing: .plain, path: path))
    XCTAssertEqual(try channel.receive().message, .folder(request: 1, realPath: path))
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

  /// Catches a held listing that reads its names before uniterm says to, so a change between the
  /// read and the watch is missed, and one that never ends once it is withdrawn instead.
  func testAHeldListingReadsNoNameUntilItMayProceed() throws {
    let read = DispatchSemaphore(value: 0)
    let channel = try serve(
      ScriptedLookups(listing: { _, batch in
        read.signal()
        batch([LookupEntry(name: Data("a".utf8), kind: .folder)])
      }))
    let path = try XCTUnwrap(LookupPath("/a"))

    for request in [UInt64(1), 2] {
      try channel.send(.list(request: request, listing: .held, path: path))
      XCTAssertEqual(try channel.receive().message, .folder(request: request, realPath: path))
    }

    XCTAssertEqual(read.wait(timeout: .now() + 0.2), .timedOut)

    try channel.send(.proceed(request: 1))
    XCTAssertEqual(
      try channel.receive().message,
      .entries(request: 1, entries: [LookupEntry(name: Data("a".utf8), kind: .folder)]))
    XCTAssertEqual(try channel.receive().message, .listed(request: 1))

    try channel.send(.withdraw(request: 2))
    XCTAssertEqual(try channel.receive().message, .withdrawn(request: 2))
    XCTAssertEqual(read.wait(timeout: .now()), .success)
    XCTAssertEqual(read.wait(timeout: .now()), .timedOut, "the withdrawn listing was read")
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

  /// Catches ends of watches on a dead mount taking every thread the lookups run on.
  func testStuckWatchEndsDoNotStopOtherLookups() throws {
    let release = DispatchSemaphore(value: 0)
    let count = 80
    let channel = try serve(
      ScriptedLookups(onWatch: { _ in LookupWatch { release.wait() } }))

    defer {
      for _ in 0..<count { release.signal() }
    }

    let path = try XCTUnwrap(LookupPath("/a"))

    for request in 1...UInt64(count) {
      try channel.send(.watch(request: request, target: .folder, path: path))
      XCTAssertEqual(try channel.receive().message, .watching(request: request))
    }

    for request in 1...UInt64(count) {
      try channel.send(.stop(request: request))
    }

    try channel.send(.info(request: 0, path: path))

    XCTAssertEqual(
      try channel.receive().message, .failed(request: 0, failure: .posix(ENOENT)))
  }

  func testStopEndsARunningWatch() throws {
    let ended = DispatchSemaphore(value: 0)
    let channel = try serve(
      ScriptedLookups(onWatch: { _ in LookupWatch { ended.signal() } }))

    try channel.send(.watch(request: 1, target: .file, path: try XCTUnwrap(LookupPath("/a"))))
    XCTAssertEqual(try channel.receive().message, .watching(request: 1))

    try channel.send(.stop(request: 1))

    XCTAssertEqual(ended.wait(timeout: .now() + 30), .success)
  }
}
