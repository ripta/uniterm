import ControllerPackage
import ControllerTestSupport
import Darwin
import Foundation
import LookupWire
import ScriptTestSupport
import ScriptWire
import SourceAccess
import SourceTestSupport
import StatusKit
import Synchronization
import XCTest

@testable import ScriptHost

private final class CloseCount: Sendable {
  private let count = Mutex(0)

  func next() -> Int {
    count.withLock { count in
      count += 1

      return count
    }
  }
}

/// The app's side of a PDF input's descriptor, with a raw peer that plays the command. Each test
/// proves what the app does with a descriptor it was handed, and that it closes every descriptor
/// it took. The close is proved by the process's own descriptor count returning to what it was
/// before the peer connected.
@MainActor
final class InputDescriptorHostTests: XCTestCase {
  private var directory: URL!
  private var work: URL!
  private var folder: String!
  private var host: ScriptHost!
  private let recorder = IndexRecorder()

  private let reads = DriveReads()

  /// What the host's page indexer does. A test sets it.
  private var indexer: ScriptHost.PageIndexer?

  private let script = Data("(declare-permissions {:kind :input-file})\n(print :ran)\n".utf8)
  private let marked = #"{"permissions":[{"kind":"input-file"}]}"#

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    work = try ControllerFixtures.temporaryFolder()

    let talks = work.appendingPathComponent("talks")

    try FileManager.default.createDirectory(at: talks, withIntermediateDirectories: true)
    folder = String(cString: realpath(talks.path, nil))

    host = try ScriptFixtures.makeFileHost(
      directory: directory, work: work, helper: AcceptingHelper(),
      pageIndexer: { [weak self] descriptor in
        guard let indexer = self?.indexer else {
          return .failure(.init(text: "no indexer in this test"))
        }

        return await indexer(descriptor)
      }, reads: reads)

    let warmup = try await ScriptFixtures.openPeer(host: host)

    warmup.shutdownAndClose()

    var last = -1

    _ = await waitUntil(timeout: .seconds(5)) {
      let now = self.openDescriptorCount()

      defer { last = now }

      return now == last
    }
  }

  override func tearDown() async throws {
    host?.stop()
    try? FileManager.default.removeItem(at: directory)
    try? FileManager.default.removeItem(at: work)
  }

  /// Records what the indexer was given and whether it was cancelled.
  final class IndexRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var numbers: [Int32] = []
    private var cancelled = false

    var callCount: Int { locked { calls } }
    var descriptors: [Int32] { locked { numbers } }
    var wasCancelled: Bool { locked { cancelled } }

    func record(_ descriptor: Int32) {
      locked {
        calls += 1
        numbers.append(descriptor)
      }
    }

    func markCancelled() {
      locked { cancelled = true }
    }

    func resetCancelled() {
      locked { cancelled = false }
    }

    private func locked<T>(_ body: () -> T) -> T {
      lock.lock()
      defer { lock.unlock() }

      return body()
    }
  }

  // MARK: Helpers

  /// How many descriptors the process holds. A peer's socket closes only when the peer object is
  /// released, so a test keeps each peer in a scope that ends before it counts.
  private func openDescriptorCount() -> Int {
    var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: 4096)
    let bytes = entries.withUnsafeMutableBytes {
      proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
    }

    guard bytes > 0 else { return 0 }

    return Int(bytes) / MemoryLayout<proc_fdinfo>.size
  }

  /// Fails when the process holds more descriptors than `baseline` once the peer and the host's
  /// side of it are gone. A descriptor the host took and kept would show here.
  private func expectNoDescriptorLeft(
    baseline: Int, file: StaticString = #filePath, line: UInt = #line
  ) async {
    let settled = await waitUntil(timeout: .seconds(10)) { self.openDescriptorCount() <= baseline }

    XCTAssertTrue(
      settled,
      "the process holds \(openDescriptorCount()) descriptors, not \(baseline): \(describeOpen())",
      file: file, line: line)
  }

  private func describeOpen() -> String {
    var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: 4096)
    let bytes = entries.withUnsafeMutableBytes {
      proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
    }

    guard bytes > 0 else { return "none" }

    return entries.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.size).map { entry in
      var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      let named = fcntl(entry.proc_fd, F_GETPATH, &path) == 0 ? String(cString: path) : ""

      return "\(entry.proc_fd)/t\(entry.proc_fdtype) \(named)"
    }.joined(separator: ", ")
  }

  /// Connects a peer whose run is declared, reviewed, and admitted, as the command does before it
  /// passes the PDF.
  private func admittedPeer() async throws -> FramedSocket {
    let peer = try await ScriptFixtures.openPeer(host: host)

    try ScriptFixtures.sendFile(peer, bytes: script)
    try peer.send(
      ScriptHelperMessage.fileDeclaration(
        marked, inputFolder: SentInputFolder(written: folder, canonical: folder)
      )
      .frame())

    try await answerReview()

    for _ in 0..<4 {
      switch try await ScriptFixtures.readMessage(peer) {
      case .fileRunAdmitted: return peer
      case .controllerReviewing: continue
      case let other:
        XCTFail("the run was not admitted: \(other)")

        throw CancellationError()
      }
    }

    XCTFail("the run was never admitted")

    throw CancellationError()
  }

  private func answerReview() async throws {
    expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")

    let review = try XCTUnwrap(host.controllerReviews.first)

    let answered = await host.decideReview(review.id, .allowForSession)

    XCTAssertNil(answered)
  }

  /// Reads until the app refuses the run, and returns its text.
  private func refusal(_ peer: FramedSocket) async throws -> String {
    for _ in 0..<8 {
      if case .controllerRefused(let text) = try await ScriptFixtures.readMessage(peer) {
        return text
      }
    }

    XCTFail("the app never refused the run")

    return ""
  }

  private func pdfFile(_ name: String = "deck.pdf") throws -> String {
    let path = folder + "/" + name

    try Data("%PDF-1.4 synthetic".utf8).write(to: URL(fileURLWithPath: path))

    return path
  }

  /// Sends one frame with every descriptor in `descriptors` in one `sendmsg`, which the framed
  /// socket's own send cannot do.
  private func send(_ frame: Data, descriptors: [Int32], over socket: FramedSocket) throws {
    let header = MemoryLayout<cmsghdr>.size
    let length = header + descriptors.count * MemoryLayout<Int32>.size
    var control = [UInt8](repeating: 0, count: length)
    var bytes = [UInt8](frame)

    try control.withUnsafeMutableBytes { raw in
      let cmsg = raw.baseAddress!.assumingMemoryBound(to: cmsghdr.self)

      cmsg.pointee.cmsg_len = socklen_t(length)
      cmsg.pointee.cmsg_level = SOL_SOCKET
      cmsg.pointee.cmsg_type = SCM_RIGHTS

      descriptors.withUnsafeBytes {
        memcpy(raw.baseAddress! + header, $0.baseAddress!, $0.count)
      }

      try bytes.withUnsafeMutableBytes { payload in
        var vector = iovec(iov_base: payload.baseAddress, iov_len: payload.count)

        try withUnsafeMutablePointer(to: &vector) { vectorPointer in
          var message = msghdr()

          message.msg_iov = vectorPointer
          message.msg_iovlen = 1
          message.msg_control = raw.baseAddress
          message.msg_controllen = socklen_t(length)

          guard sendmsg(socket.rawDescriptor, &message, 0) == frame.count else {
            throw POSIXError(.EIO)
          }
        }
      }
    }
  }

  private func sameFile(_ descriptor: Int32, as path: String) -> Bool {
    var open = stat()
    var named = stat()

    return fstat(descriptor, &open) == 0 && stat(path, &named) == 0
      && open.st_ino == named.st_ino && open.st_dev == named.st_dev
  }

  /// True once `descriptor` no longer names the file at `path`.
  private func closedSoon(_ descriptor: Int32, was path: String) async -> Bool {
    await waitUntil(timeout: .seconds(10)) { !self.sameFile(descriptor, as: path) }
  }

  // MARK: The drive's turn

  /// Catches a look at the passed file on the main thread, where a drive that stopped answering
  /// stops the app, instead of in the drive's turns.
  func testTheLookAtThePassedFileWaitsItsDrivesTurn() async throws {
    indexer = { [recorder] descriptor in
      recorder.record(descriptor)

      return .failure(.init(text: "reached the indexer"))
    }

    var found = stat()
    XCTAssertEqual(stat(folder, &found), 0)

    let held = await HeldDrive(reads, device: FileIdentity(found).device)
    let path = try pdfFile()
    let descriptor = open(path, O_RDONLY)
    defer { close(descriptor) }

    let peer = try await admittedPeer()
    try peer.send(ScriptHelperMessage.inputDescriptor.frame(), descriptor: descriptor)

    let inLine = await waitUntil(timeout: .seconds(10)) { self.reads.waiting == 1 }
    XCTAssertTrue(inLine)
    XCTAssertEqual(recorder.callCount, 0)

    await held.release()

    let text = try await refusal(peer)
    XCTAssertTrue(text.contains("reached the indexer"), text)
    XCTAssertEqual(reads.held, 0)
  }

  /// Catches a passed file that closes behind descriptors of no known drive, so one of those that
  /// hangs keeps every passed file open.
  func testAPassedFileClosesBehindItsOwnDriveAlone() throws {
    let gate = DispatchSemaphore(value: 0)
    let closed = DispatchSemaphore(value: 0)
    let calls = CloseCount()
    let closer = LookupFileCloser { descriptor in
      let call = calls.next()

      if call == 1 { gate.wait() }

      Darwin.close(descriptor)

      if call == 2 { closed.signal() }
    }
    defer { gate.signal() }

    _ = LookupFile(descriptor: Darwin.open("/dev/null", O_RDONLY), device: 0, closer: closer)

    let passed = work.appendingPathComponent("passed.pdf")
    try Data("x".utf8).write(to: passed)
    ScriptInputDescriptor(Darwin.open(passed.path, O_RDONLY), closer: closer).close()

    XCTAssertEqual(closed.wait(timeout: .now() + 5), .success)
  }

  // MARK: Descriptors that are not regular files

  /// Catches a descriptor that is not a regular file reaching the page indexer, or kept open. A
  /// folder, a pipe end, a socket, and the null device are each refused by name, and the indexer
  /// is never called. The process holds no descriptor it did not hold before the peer connected.
  func testADescriptorThatIsNotARegularFileIsRefusedAndTheIndexerNeverRuns() async throws {
    indexer = { [recorder] descriptor in
      recorder.record(descriptor)

      return .failure(.init(text: "reached the indexer"))
    }

    var pipeEnds: [Int32] = [0, 0]
    var sockets: [Int32] = [0, 0]

    XCTAssertEqual(pipe(&pipeEnds), 0)
    XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets), 0)
    close(pipeEnds[1])
    close(sockets[1])

    let kinds: [(String, Int32)] = [
      ("a folder", open(folder, O_RDONLY)), ("a pipe", pipeEnds[0]), ("a socket", sockets[0]),
      ("the null device", open("/dev/null", O_RDONLY)),
    ]

    for (_, descriptor) in kinds { XCTAssertGreaterThanOrEqual(descriptor, 0) }

    let baseline = openDescriptorCount() - kinds.count

    for (name, descriptor) in kinds {
      let peer = try await admittedPeer()

      try peer.send(ScriptHelperMessage.inputDescriptor.frame(), descriptor: descriptor)

      let text = try await refusal(peer)

      XCTAssertTrue(text.contains("not a regular file"), "\(name): \(text)")

      peer.shutdownAndClose()
      host.processSessions = [:]
    }

    XCTAssertEqual(recorder.callCount, 0, "a descriptor that is not a regular file was indexed")

    for (_, descriptor) in kinds { close(descriptor) }

    await expectNoDescriptorLeft(baseline: baseline)
  }

  // MARK: The wrong count, and the wrong time

  /// Catches a message with no descriptor, or with two, being taken for a PDF. Each is refused
  /// with the count it needs, and every descriptor that arrived is closed, so a peer cannot park a
  /// spare.
  func testAMessageWithNoDescriptorOrTwoIsRefusedAndEveryDescriptorIsClosed() async throws {
    indexer = { [recorder] descriptor in
      recorder.record(descriptor)

      return .failure(.init(text: "reached the indexer"))
    }

    let path = try pdfFile()
    let baseline = openDescriptorCount()

    do {
      let none = try await admittedPeer()

      try none.send(ScriptHelperMessage.inputDescriptor.frame())

      let noneText = try await refusal(none)

      XCTAssertTrue(noneText.contains("exactly one descriptor"), noneText)
      none.shutdownAndClose()
    }

    host.processSessions = [:]

    let first = open(path, O_RDONLY)
    let second = open(path, O_RDONLY)

    do {
      let two = try await admittedPeer()

      try send(
        try ScriptHelperMessage.inputDescriptor.frame(), descriptors: [first, second], over: two)

      let twoText = try await refusal(two)

      XCTAssertTrue(twoText.contains("exactly one descriptor"), twoText)
      two.shutdownAndClose()
    }

    close(first)
    close(second)

    XCTAssertEqual(recorder.callCount, 0)
    await expectNoDescriptorLeft(baseline: baseline)
  }

  /// Catches a descriptor taken at the wrong time: before the run was admitted, a second time, and
  /// after a call. Each is refused, the indexer runs at most once, and every descriptor is closed.
  func testADescriptorBeforeAdmissionASecondOneOrOneAfterACallIsRefused() async throws {
    indexer = { [recorder] descriptor in
      recorder.record(descriptor)

      await withTaskCancellationHandler {
        try? await Task.sleep(for: .seconds(30))
      } onCancel: {
        recorder.markCancelled()
      }

      return .failure(.init(text: "ended"))
    }

    let path = try pdfFile()
    let baseline = openDescriptorCount()
    let file = open(path, O_RDONLY)

    do {
      let early = try await ScriptFixtures.openPeer(host: host)

      try ScriptFixtures.sendFile(early, bytes: script)
      try early.send(
        ScriptHelperMessage.fileDeclaration(
          marked, inputFolder: SentInputFolder(written: folder, canonical: folder)
        )
        .frame())
      expect(await waitUntil { !self.host.controllerReviews.isEmpty }, "no review was queued")
      try early.send(ScriptHelperMessage.inputDescriptor.frame(), descriptor: file)

      let earlyText = try await refusal(early)

      XCTAssertTrue(earlyText.contains("wrong time"), earlyText)
      early.shutdownAndClose()
    }

    host.processSessions = [:]

    do {
      let afterCall = try await admittedPeer()

      try afterCall.send(
        ScriptHelperMessage.request(id: 1, call: .postStatus(level: .info, text: "first")).frame())
      try afterCall.send(ScriptHelperMessage.inputDescriptor.frame(), descriptor: file)

      let callText = try await refusal(afterCall)

      XCTAssertTrue(callText.contains("wrong time"), callText)
      afterCall.shutdownAndClose()
    }

    host.processSessions = [:]

    XCTAssertEqual(recorder.callCount, 0, "a descriptor at the wrong time was indexed")

    do {
      let second = try await admittedPeer()

      try second.send(ScriptHelperMessage.inputDescriptor.frame(), descriptor: file)
      expect(
        await waitUntil { self.recorder.callCount == 1 }, "the first descriptor was not indexed")

      try second.send(ScriptHelperMessage.inputDescriptor.frame(), descriptor: file)

      let secondText = try await refusal(second)

      XCTAssertTrue(secondText.contains("wrong time"), secondText)
      XCTAssertEqual(recorder.callCount, 1, "a second descriptor started a second index")
      expect(
        await waitUntil { self.recorder.wasCancelled }, "the refused run's index kept running")

      second.shutdownAndClose()
    }

    close(file)
    await expectNoDescriptorLeft(baseline: baseline)
  }

  /// Catches a descriptor that rides in with a frame that is not the input message being kept
  /// for it. The listener drains and closes it on the spot.
  func testADescriptorOnAnotherFrameIsDrainedAndClosed() async throws {
    let path = try pdfFile()
    let baseline = openDescriptorCount()
    let file = open(path, O_RDONLY)

    do {
      let peer = try await admittedPeer()

      try peer.send(
        ScriptHelperMessage.request(id: 1, call: .postStatus(level: .info, text: "stray")).frame(),
        descriptor: file)
      close(file)
      _ = try await ScriptFixtures.readMessage(peer)

      peer.shutdownAndClose()
    }

    await expectNoDescriptorLeft(baseline: baseline)
  }

  // MARK: The end of a read under way

  /// Catches an index that keeps running after the run goes, or a descriptor that outlives it. A
  /// revoke and a closed connection each cancel the indexer, and the descriptor it was given no
  /// longer names the file once the run is over.
  func testARevokeOrAClosedConnectionCancelsTheIndexAndClosesTheDescriptor() async throws {
    let path = try pdfFile()

    indexer = { [recorder] descriptor in
      recorder.record(descriptor)

      await withTaskCancellationHandler {
        try? await Task.sleep(for: .seconds(30))
      } onCancel: {
        recorder.markCancelled()
      }

      return .failure(.init(text: "ended"))
    }

    let baseline = openDescriptorCount()

    for ending in ["a revoke", "a closed connection"] {
      let before = recorder.callCount

      recorder.resetCancelled()

      let file = open(path, O_RDONLY)
      let peer = try await admittedPeer()

      try peer.send(ScriptHelperMessage.inputDescriptor.frame(), descriptor: file)
      close(file)
      expect(
        await waitUntil { self.recorder.callCount == before + 1 },
        "\(ending): the index never began")

      let received = try XCTUnwrap(recorder.descriptors.last)

      XCTAssertTrue(
        sameFile(received, as: path), "\(ending): the indexer's descriptor is not the file")

      if ending == "a revoke" {
        let run = try XCTUnwrap(host.allControllerRuns().first)

        host.revokeControllers([run.connection])
      } else {
        peer.shutdownAndClose()
      }

      expect(
        await waitUntil { self.recorder.wasCancelled }, "\(ending): the indexer was not cancelled")
      expect(await closedSoon(received, was: path), "\(ending): the descriptor stayed open")

      peer.shutdownAndClose()
      host.processSessions = [:]
    }

    await expectNoDescriptorLeft(baseline: baseline)
  }

  // MARK: What the user reads

  /// Catches a helper's words reaching the user's terminal. An indexer that fails with an escape
  /// and a line break gives the run's refusal neither.
  func testAFailureTextWithControlCharactersReachesTheRunWithNone() async throws {
    indexer = { _ in .failure(.init(text: "locked\u{1B}[31m\ninjected\r\u{85}")) }

    let path = try pdfFile()
    let file = open(path, O_RDONLY)

    defer { close(file) }

    let peer = try await admittedPeer()

    defer { peer.shutdownAndClose() }

    try peer.send(ScriptHelperMessage.inputDescriptor.frame(), descriptor: file)

    let text = try await refusal(peer)

    XCTAssertEqual(text, "locked [31m injected  ")
    XCTAssertFalse(text.unicodeScalars.contains { $0.properties.generalCategory == .control })
  }
}
