import Foundation
import HelperWire
import XCTest

@testable import ChildGuardWire

/// Holds the guard's wire to one reading of the same bytes on both sides. A frame the guard
/// misreads would register the wrong leader, and the sweep would signal the wrong process.
final class ChildGuardWireTests: XCTestCase {
  private func decode(_ frame: Data) throws -> GuardMessage {
    let header = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    XCTAssertLessThanOrEqual(header.length, GuardMessage.bodyLimit(header.type))

    return try GuardMessage.decode(type: header.type, body: frame.dropFirst(FrameHeader.size))
  }

  func testEveryMessageRoundTrips() throws {
    let registration = ChildRegistration(
      id: 7, pid: 4242, startedMicroseconds: 1_786_000_123_456_789, kind: .terminal)

    for message in [
      GuardMessage.register(registration),
      .register(
        ChildRegistration(id: UInt32.max, pid: Int32.max, startedMicroseconds: 0, kind: .exec)),
      .unregister(id: 9), .standDown, .registered(id: 11),
    ] {
      XCTAssertEqual(try decode(message.frame), message)
    }
  }

  func testAStartTimeAbove32BitsKeepsEveryDigit() throws {
    let started = (1 << 52) + 12345
    let message = GuardMessage.register(
      ChildRegistration(id: 1, pid: 500, startedMicroseconds: started, kind: .exec))

    guard case .register(let read) = try decode(message.frame) else {
      return XCTFail("the frame did not read back as a registration")
    }

    XCTAssertEqual(read.startedMicroseconds, started)
  }

  func testAUnknownFrameTypeIsRefused() {
    XCTAssertThrowsError(try GuardMessage.decode(type: 0x55, body: Data())) { error in
      XCTAssertEqual(error as? WireError, .unknownType(0x55))
    }

    XCTAssertEqual(GuardMessage.bodyLimit(0x55), 0)
  }

  func testATruncatedOrLongBodyIsRefused() {
    let frame = GuardMessage.unregister(id: 3).frame
    let body = frame.dropFirst(FrameHeader.size)

    XCTAssertThrowsError(try GuardMessage.decode(type: 0x02, body: body.dropLast()))
    XCTAssertThrowsError(try GuardMessage.decode(type: 0x02, body: body + Data([0])))
    XCTAssertThrowsError(try GuardMessage.decode(type: 0x03, body: Data([0])))
  }

  func testALeaderThatCouldNameInitOrNoProcessIsRefused() {
    for pid in [Int32(0), 1, -1] {
      var writer = ByteWriter()

      writer.put(UInt32(1))
      writer.put(UInt32(bitPattern: pid))
      writer.put(UInt32(0))
      writer.put(UInt32(0))
      writer.put(UInt8(1))

      XCTAssertThrowsError(try GuardMessage.decode(type: 0x01, body: writer.bytes), "pid \(pid)")
    }
  }

  func testAnUnknownKindIsRefused() {
    var writer = ByteWriter()

    writer.put(UInt32(1))
    writer.put(UInt32(500))
    writer.put(UInt32(0))
    writer.put(UInt32(0))
    writer.put(UInt8(9))

    XCTAssertThrowsError(try GuardMessage.decode(type: 0x01, body: writer.bytes))
  }
}
