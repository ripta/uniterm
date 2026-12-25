import Darwin
import XCTest

@testable import ImageWire

final class FramedSocketTests: XCTestCase {
  /// Catches frames that arrive split, merged, or out of order across the socketpair.
  func testFramesCrossTheSocketInOrder() throws {
    let (left, right) = try FramedSocket.pair()

    try left.send(AppMessage.ping(nonce: 1).frame())
    try left.send(AppMessage.ping(nonce: 2).frame())

    for expected in [UInt32(1), 2] {
      let frame = try right.readFrame { _ in 64 }

      XCTAssertEqual(
        try AppMessage.decode(type: frame.type, body: frame.body), .ping(nonce: expected))
    }
  }

  /// Catches a frame that declares a body past the limit being allocated. The length is checked
  /// before the body is read, so a hostile header cannot make the reader allocate.
  func testAFrameOverTheLimitIsRefusedBeforeItsBodyIsRead() throws {
    let (left, right) = try FramedSocket.pair()

    try left.send(Data([3, 0x7F, 0xFF, 0xFF, 0xFF]))

    XCTAssertThrowsError(try right.readFrame { _ in 1000 }) {
      XCTAssertEqual($0 as? WireError, .tooLong(declared: 0x7FFF_FFFF, limit: 1000))
    }
  }

  /// Catches a descriptor that does not arrive beside its frame, or that arrives unusable. The
  /// file is read through the received descriptor, as the helper reads the image.
  func testADescriptorTravelsBesideAFrameAndReadsTheSameFile() throws {
    let (left, right) = try FramedSocket.pair()
    let path = NSTemporaryDirectory() + "uniterm-wire-\(UUID().uuidString)"
    try Data("pixels".utf8).write(to: URL(fileURLWithPath: path))
    defer { unlink(path) }

    let file = open(path, O_RDONLY)
    defer { close(file) }

    try left.send(AppMessage.open(source: 1, keeping: 0).frame(), descriptor: file)
    _ = try right.readFrame { _ in 64 }

    let received = try XCTUnwrap(right.takeDescriptor())
    defer { close(received) }

    var buffer = [UInt8](repeating: 0, count: 6)

    XCTAssertEqual(read(received, &buffer, 6), 6)
    XCTAssertEqual(String(decoding: buffer, as: UTF8.self), "pixels")
    XCTAssertNil(right.takeDescriptor())
  }

  /// Catches an image reply written in two parts decoding differently from the same reply framed
  /// whole. The helper sends the pixels from the buffer they were drawn into, so no joined copy of
  /// a large image is made, and the app reads the frame as one message either way.
  func testAnImageSentInTwoPartsReadsAsOneFrame() throws {
    let (left, right) = try FramedSocket.pair()
    let header = ImageHeader(
      request: 3, source: 1, frame: 0, width: 2, height: 2, space: .sRGB, format: .rgba8)
    let pixels = Data((0..<16).map { UInt8($0) })
    let parts = HelperMessage.imageParts(header, pixels: pixels)

    XCTAssertEqual(parts.pixels, pixels)
    XCTAssertEqual(
      parts.prefix + parts.pixels, HelperMessage.image(header, pixels: pixels).frame())

    try left.send(prefix: parts.prefix, trailer: parts.pixels)

    let frame = try right.readFrame { _ in 1 << 20 }

    XCTAssertEqual(
      try HelperMessage.decode(type: frame.type, body: frame.body), .image(header, pixels: pixels))
  }

  /// Catches a closed peer reading as anything but a clean end. A helper exits on this, so a
  /// crashed app leaves no helper behind.
  func testAClosedPeerReadsAsEndOfFile() throws {
    let (left, right) = try FramedSocket.pair()

    left.shutdownAndClose()

    XCTAssertThrowsError(try right.readFrame { _ in 64 }) {
      XCTAssertEqual($0 as? WireError, .closed)
    }
  }

  /// Catches descriptors beyond the waiting bound piling up in the reader. Extras are closed, so a
  /// peer cannot exhaust the descriptor table by sending them without frames.
  func testDescriptorsBeyondTheWaitingBoundAreClosed() throws {
    let (left, right) = try FramedSocket.pair()
    let null = open("/dev/null", O_RDONLY)
    defer { close(null) }

    for _ in 0..<8 {
      try left.send(AppMessage.ping(nonce: 1).frame(), descriptor: null)
      _ = try right.readFrame { _ in 64 }
    }

    var taken = 0

    while let fd = right.takeDescriptor() {
      close(fd)
      taken += 1
    }

    XCTAssertEqual(taken, 4)
  }
}

/// Sends one byte with `count` copies of `descriptor` in a single control message, as no sender of
/// ours does.
private func send(_ frame: Data, copies count: Int, of descriptor: Int32, to socket: Int32) {
  let header = MemoryLayout<cmsghdr>.size
  let length = header + count * MemoryLayout<Int32>.size
  var control = [UInt8](repeating: 0, count: length)
  var bytes = frame

  let sent = control.withUnsafeMutableBytes { raw in
    raw.storeBytes(
      of: cmsghdr(
        cmsg_len: socklen_t(length), cmsg_level: SOL_SOCKET,
        cmsg_type: SCM_RIGHTS), as: cmsghdr.self)

    for index in 0..<count {
      raw.storeBytes(of: descriptor, toByteOffset: header + index * 4, as: Int32.self)
    }

    return bytes.withUnsafeMutableBytes { body in
      var iov = iovec(iov_base: body.baseAddress, iov_len: body.count)

      return withUnsafeMutablePointer(to: &iov) { iov in
        var message = msghdr()
        message.msg_iov = iov
        message.msg_iovlen = 1
        message.msg_control = raw.baseAddress
        message.msg_controllen = socklen_t(length)

        return sendmsg(socket, &message, 0)
      }
    }
  }

  XCTAssertEqual(sent, frame.count)
}

final class PassedDescriptorTests: XCTestCase {
  /// Catches descriptors that the reader's control buffer cannot hold staying open with nothing
  /// that knows of them. A pipe reads as ended only once every copy of its write end is closed.
  func testNoDescriptorOfALargeMessageStaysOpen() throws {
    for count in [5, 8, 253] {
      let (left, right) = try FramedSocket.pair()
      var ends: [Int32] = [0, 0]

      XCTAssertEqual(pipe(&ends), 0)
      XCTAssertEqual(fcntl(ends[0], F_SETFL, O_NONBLOCK), 0)

      defer { close(ends[0]) }

      send(AppMessage.ping(nonce: 1).frame(), copies: count, of: ends[1], to: left.rawDescriptor)
      close(ends[1])
      _ = try right.readFrame { _ in 64 }

      for descriptor in right.drainDescriptors() {
        close(descriptor)
      }

      var byte: UInt8 = 0

      XCTAssertEqual(read(ends[0], &byte, 1), 0, "\(count) sent, and a copy is still open")
    }
  }
}

final class PageBufferTests: XCTestCase {
  /// Catches a page buffer that is not zero filled or not the size asked for. A bitmap drawn into it
  /// relies on the transparent background, and a message body is read into it by length.
  func testLargeAndSmallBuffersAreZeroFilledAtTheSizeAsked() {
    for count in [10, PageBuffer.threshold - 1, PageBuffer.threshold, 3 * PageBuffer.threshold + 5]
    {
      var data = PageBuffer.data(count: count)

      XCTAssertEqual(data.count, count)
      XCTAssertTrue(data.allSatisfy { $0 == 0 }, "\(count)")

      data[0] = 9
      data[count - 1] = 7

      XCTAssertEqual([data.first, data.last], [9, 7])
    }
  }
}
