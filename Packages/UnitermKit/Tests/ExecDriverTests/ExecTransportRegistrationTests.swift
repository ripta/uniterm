import ChildGuardWire
import Foundation
import ProcessInspection
import XCTest

@testable import ExecDriver

private final class RecordingRegistrar: ChildRegistrar, @unchecked Sendable {
  private let lock = NSLock()
  private var registrations: [ChildRegistration] = []
  private var released: [UInt32] = []

  func register(leader: pid_t, startedMicroseconds: Int, kind: ChildKind) -> UInt32? {
    lock.lock()
    defer { lock.unlock() }

    let id = UInt32(registrations.count + 1)

    registrations.append(
      ChildRegistration(id: id, pid: leader, startedMicroseconds: startedMicroseconds, kind: kind))

    return id
  }

  func unregister(_ id: UInt32) {
    lock.lock()
    released.append(id)
    lock.unlock()
  }

  var seen: [ChildRegistration] {
    lock.lock()
    defer { lock.unlock() }

    return registrations
  }

  var dropped: [UInt32] {
    lock.lock()
    defer { lock.unlock() }

    return released
  }
}

/// A driver that the app spawns is told to the guard as an exec child, and forgotten once it is
/// reaped. A driver that stayed registered after its pid was handed on could lead the guard to
/// signal an unrelated process.
final class ExecTransportRegistrationTests: XCTestCase {
  private func waitUntil(_ what: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(15)

    while !condition() {
      guard Date() < deadline else { return XCTFail("timed out until \(what)") }

      Thread.sleep(forTimeInterval: 0.01)
    }
  }

  func testASpawnedDriverIsRegisteredAsAnExecChildAndDroppedOnceItIsReaped() throws {
    let registrar = RecordingRegistrar()
    let transport = try ExecTransport.spawn(
      arguments: ["/bin/sh", "-c", "read line"], directory: "/",
      environment: ["PATH": "/usr/bin:/bin"], registrar: registrar, notify: { _ in })

    let started = try XCTUnwrap(ProcessInspection.startTimeMicroseconds(of: transport.pid))

    XCTAssertEqual(
      registrar.seen,
      [ChildRegistration(id: 1, pid: transport.pid, startedMicroseconds: started, kind: .exec)])
    XCTAssertEqual(getpgid(transport.pid), transport.pid, "the driver does not lead its group")
    XCTAssertEqual(registrar.dropped, [])

    transport.start()
    transport.close()

    waitUntil("the driver to be dropped from the guard") { registrar.dropped == [1] }
  }

  func testASpawnWithNoRegistrarRunsUnguarded() throws {
    let transport = try ExecTransport.spawn(
      arguments: ["/bin/sh", "-c", "exit 0"], directory: "/",
      environment: ["PATH": "/usr/bin:/bin"], notify: { _ in })

    transport.start()
    transport.close()
  }
}
