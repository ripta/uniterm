import Darwin
import Foundation
import LookupWire
import XCTest

/// What the running helper does with a peer that breaks the protocol. Each test reads the exit
/// status, so a helper that crashes on a bad message fails by its signal.
final class LookupHelperProcessTests: XCTestCase {
  private func assertExits(
    _ helper: RunningHelper, status: Int32, file: StaticString = #filePath, line: UInt = #line
  ) {
    let found = helper.exitStatus()

    XCTAssertEqual(found & 0x7F, 0, "ended by a signal", file: file, line: line)
    XCTAssertEqual((found >> 8) & 0xFF, status, file: file, line: line)
  }

  func testAnAppOfAnotherVersionIsRefusedWithAMessage() throws {
    let helper = try RunningHelper(self, connects: false)

    XCTAssertEqual(
      try helper.channel.receive().message, .hello(version: LookupProtocol.version))
    try helper.channel.send(.hello(version: LookupProtocol.version + 1))

    XCTAssertEqual(
      try helper.channel.receive().message, .refused(text: LookupProtocol.mismatchText))
    assertExits(helper, status: 4)
  }

  func testEachMalformedMessageEndsTheHelperWithoutACrash() throws {
    let zeroByte: Data = {
      var body = ByteWriter()
      body.put(UInt64(1))
      body.put(bytes: Data([0x2F, 0]))

      return FrameHeader.frame(type: 2, body: body.bytes)
    }()

    let frames = [
      FrameHeader.frame(type: 200, body: Data()),
      FrameHeader.frame(type: 2, body: Data([1])),
      zeroByte,
      LookupAppMessage.hello(version: LookupProtocol.version).frame(),
    ]

    for frame in frames {
      let helper = try RunningHelper(self)

      try helper.process.socket.send(frame)

      assertExits(helper, status: 3)
    }
  }

  func testAFrameDeclaringMoreThanTheBoundEndsTheHelper() throws {
    let helper = try RunningHelper(self)

    try helper.process.socket.send(Data([2, 0xFF, 0xFF, 0xFF, 0xFF]))

    assertExits(helper, status: 2)
  }

  func testAPassedFileEndsTheHelper() throws {
    let helper = try RunningHelper(self)
    let path = try XCTUnwrap(LookupPath("/"))

    try helper.process.socket.send(
      LookupAppMessage.info(request: 1, path: path).frame(), descriptor: STDIN_FILENO)

    assertExits(helper, status: 3)
  }

  func testARequestBeforeTheHelloEndsTheHelper() throws {
    let helper = try RunningHelper(self, connects: false)

    _ = try helper.channel.receive()
    try helper.channel.send(.stop(request: 1))

    assertExits(helper, status: 3)
  }

  func testTheHelperExitsWhenUnitermClosesTheConnection() throws {
    let helper = try RunningHelper(self)

    helper.channel.close()

    assertExits(helper, status: 0)
  }
}
