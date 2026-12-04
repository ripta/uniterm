import Foundation
import XCTest

@testable import ExecDriver

/// The transport's outbound queue against a real child that reads its stdin late. It proves that a
/// revocation drops the invocation frames still queued, keeps every other frame in order, and
/// neither cuts nor repeats the frame the writer is writing. It cannot prove what the window decides
/// to drop. The window's tests prove that.
final class ExecTransportQueueTests: XCTestCase {
  private var scratch: URL!
  private var transport: ExecTransport?

  override func setUpWithError() throws {
    scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
      "queue-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDown() {
    transport?.close()
    transport = nil
    try? FileManager.default.removeItem(at: scratch)
  }

  private func waitUntil(
    _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
  ) {
    let deadline = Date().addingTimeInterval(timeout)

    while !condition() {
      guard Date() < deadline else {
        return XCTFail("timed out until \(what)", file: file, line: line)
      }

      Thread.sleep(forTimeInterval: 0.01)
    }
  }

  /// Catches a drop that cuts the frame the writer holds, repeats it, or reorders what is left.
  ///
  /// The child reads ten bytes of the first frame and then stops reading, so the writer is blocked
  /// inside a frame far larger than a pipe holds. Frames queued behind it are two invocations and
  /// three others. The drop must take the two invocations and nothing else. The child reads on
  /// once the test releases it through a named pipe, and every byte arrives once, in order.
  func testADropTakesQueuedInvocationsAndLeavesTheFrameBeingWrittenWhole() throws {
    let output = scratch.appendingPathComponent("received")
    let ready = scratch.appendingPathComponent("ready")
    let go = scratch.appendingPathComponent("go")
    let script =
      #"dd bs=1 count=10 of="$1" 2>/dev/null; : > "$2"; read hold < "$3"; cat >> "$1""#

    XCTAssertEqual(mkfifo(go.path, 0o600), 0)

    let transport = try ExecTransport.spawn(
      arguments: ["/bin/sh", "-c", script, "sh", output.path, ready.path, go.path],
      directory: scratch.path, environment: ["PATH": "/usr/bin:/bin"], notify: { _ in })

    self.transport = transport
    transport.start()

    let big = String(repeating: "B", count: 1 << 20) + "\n"

    XCTAssertTrue(transport.send(Data(big.utf8), kind: .invocation))

    waitUntil("the child has read the first ten bytes of the frame") {
      FileManager.default.fileExists(atPath: ready.path)
    }

    for (text, kind) in [
      ("reply-a\n", ExecOutboundKind.ordinary), ("invocation-1\n", .invocation),
      ("event-e\n", .ordinary), ("invocation-2\n", .invocation), ("reply-b\n", .ordinary),
    ] {
      XCTAssertTrue(transport.send(Data(text.utf8), kind: kind))
    }

    XCTAssertEqual(transport.dropQueuedInvocations(), 2)
    XCTAssertEqual(
      transport.retainedOutbound, big.utf8.count + "reply-a\nevent-e\nreply-b\n".utf8.count)

    let expected = big + "reply-a\nevent-e\nreply-b\n"

    // The test holds both ends of the named pipe, so the byte waits for the child's read and the
    // open never blocks. Closing early would discard the byte.
    let release = open(go.path, O_RDWR)

    XCTAssertGreaterThanOrEqual(release, 0)
    defer { Darwin.close(release) }
    XCTAssertEqual(write(release, "go\n", 3), 3)

    waitUntil("every kept frame is written") {
      ((try? Data(contentsOf: output).count) ?? 0) >= expected.utf8.count
    }

    XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), expected)

    waitUntil("the writer settles its count") { transport.retainedOutbound == 0 }
  }

  /// Catches a revoke that leaves a queued chunk to go out after it, one that cuts or repeats the
  /// frame the writer holds, and one that moves another frame. Queued chunk replies become error
  /// replies in their own places, and every other frame keeps its order.
  func testReplacingQueuedCaptureReadsKeepsOrderAndTheFrameBeingWritten() throws {
    let output = scratch.appendingPathComponent("received")
    let ready = scratch.appendingPathComponent("ready")
    let go = scratch.appendingPathComponent("go")
    let script =
      #"dd bs=1 count=10 of="$1" 2>/dev/null; : > "$2"; read hold < "$3"; cat >> "$1""#

    XCTAssertEqual(mkfifo(go.path, 0o600), 0)

    let transport = try ExecTransport.spawn(
      arguments: ["/bin/sh", "-c", script, "sh", output.path, ready.path, go.path],
      directory: scratch.path, environment: ["PATH": "/usr/bin:/bin"], notify: { _ in })

    self.transport = transport
    transport.start()

    let big = String(repeating: "B", count: 1 << 20) + "\n"

    XCTAssertTrue(transport.send(Data(big.utf8), kind: .captureRead(id: .number(1))))

    waitUntil("the child has read the first ten bytes of the frame") {
      FileManager.default.fileExists(atPath: ready.path)
    }

    for (text, kind) in [
      ("reply-a\n", ExecOutboundKind.ordinary),
      ("chunk-2-" + String(repeating: "C", count: 4000) + "\n", .captureRead(id: .number(2))),
      ("event-e\n", .ordinary), ("chunk-3\n", .captureRead(id: .string("three"))),
      ("reply-b\n", .ordinary),
    ] {
      XCTAssertTrue(transport.send(Data(text.utf8), kind: kind))
    }

    let replaced = transport.replaceQueuedCaptureReads { id in
      Data("error-\(id == .number(2) ? "2" : "three")\n".utf8)
    }

    XCTAssertEqual(replaced, 2)

    let expected = big + "reply-a\nerror-2\nevent-e\nerror-three\nreply-b\n"

    XCTAssertEqual(transport.retainedOutbound, expected.utf8.count)

    let release = open(go.path, O_RDWR)

    XCTAssertGreaterThanOrEqual(release, 0)
    defer { Darwin.close(release) }
    XCTAssertEqual(write(release, "go\n", 3), 3)

    waitUntil("every kept frame is written") {
      ((try? Data(contentsOf: output).count) ?? 0) >= expected.utf8.count
    }

    XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), expected)

    waitUntil("the writer settles its count") { transport.retainedOutbound == 0 }
  }

  /// Catches a drop that frees room and never says so, and one that says so when it freed nothing.
  /// A channel that holds reads asks to hear when the queue has room, and a drop is one way room
  /// appears. It is told once for the room a drop frees. A drop that frees nothing tells it nothing
  /// and leaves its request standing, so the next drop that does free room still tells it.
  func testADropThatFreesRoomTellsAChannelThatAsked() throws {
    let rooms = RoomCount()

    let transport = try ExecTransport.spawn(
      arguments: ["/bin/sh", "-c", "sleep 30"], directory: scratch.path,
      environment: ["PATH": "/usr/bin:/bin"],
      notify: { event in
        if case .outboundRoom = event { rooms.add() }
      })

    self.transport = transport
    transport.start()

    XCTAssertTrue(transport.send(Data(String(repeating: "B", count: 1 << 20).utf8)))
    XCTAssertTrue(transport.send(Data("invocation\n".utf8), kind: .invocation))

    transport.requestRoomSignal()

    XCTAssertEqual(transport.dropQueuedInvocations(), 1)
    XCTAssertEqual(rooms.value, 1)

    transport.requestRoomSignal()

    XCTAssertEqual(transport.dropQueuedInvocations(), 0)
    XCTAssertEqual(rooms.value, 1, "a drop that freed nothing told the channel there was room")

    XCTAssertTrue(transport.send(Data("invocation\n".utf8), kind: .invocation))
    XCTAssertEqual(transport.dropQueuedInvocations(), 1)
    XCTAssertEqual(rooms.value, 2, "the drop that freed nothing used up the channel's request")
  }
}

private final class RoomCount: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func add() {
    lock.lock()
    count += 1
    lock.unlock()
  }

  var value: Int {
    lock.lock()
    defer { lock.unlock() }

    return count
  }
}
