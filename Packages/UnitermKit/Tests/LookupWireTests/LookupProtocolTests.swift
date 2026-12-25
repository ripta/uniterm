import Darwin
import Foundation
import XCTest

@testable import LookupWire

final class LookupProtocolTests: XCTestCase {
  /// A name that is not valid UTF-8, as a network volume can hold.
  private static let raw = Data([0x2F, 0x6D, 0x2F, 0xFF, 0xC0, 0x80, 0x41])

  private func path(_ text: String = "/tmp/a") throws -> LookupPath {
    try XCTUnwrap(LookupPath(text))
  }

  private func split(_ frame: Data) throws -> (type: UInt8, body: Data) {
    let header = try FrameHeader.parse(Data(frame.prefix(FrameHeader.size)))

    XCTAssertEqual(header.length, frame.count - FrameHeader.size)

    return (header.type, Data(frame.dropFirst(FrameHeader.size)))
  }

  private let info = LookupInfo(
    kind: .link, linkTarget: Data([0x2F, 0xFF, 0x41]), size: 1 << 40, device: 7, inode: 1 << 50,
    modifiedSeconds: -5, modifiedNanoseconds: 999, contentType: "public.plain-text")

  /// Catches a message whose encoding and decoding drift apart, and a 64-bit field cut to 32.
  func testEveryMessageDecodesToItself() throws {
    let path = try path()
    let requests: [LookupAppMessage] = [
      .hello(version: LookupProtocol.version), .info(request: 1 << 40, path: path),
      .list(request: 2, watch: 0, path: path),
      .list(request: 2, watch: 1 << 40, path: path),
      .watch(request: 3, target: .file, path: path), .stop(request: 3),
      .makeBookmark(request: 4, path: path),
      .resolveBookmark(request: 5, bookmark: Data([1, 0, 2])), .open(request: 6, path: path),
      .withdraw(request: 9),
      .reach(request: 10, folder: path, names: [Data("a".utf8), Data([0xFF, 0xC0, 0x80])]),
      .reach(request: 1 << 40, folder: path, names: []),
    ]

    for message in requests {
      let frame = try split(message.frame())

      XCTAssertEqual(try LookupAppMessage.decode(type: frame.type, body: frame.body), message)
    }

    let details = LookupEntryDetails(
      size: 1 << 40, modifiedSeconds: -5, modifiedNanoseconds: 999)
    let entries = [
      LookupEntry(
        name: Data("b".utf8), kind: .folder, details: details, contentType: "public.folder"),
      LookupEntry(name: Data("c".utf8), kind: .regularFile, details: details),
      LookupEntry(name: Data("a".utf8), kind: .folder),
      LookupEntry(name: Data([0xFF]), kind: .link),
    ]
    let replies: [LookupHelperMessage] = [
      .hello(version: LookupProtocol.version), .refused(text: "no"),
      .info(request: 1, info: info), .folder(request: 2, realPath: path, isWatched: true),
      .folder(request: 2, realPath: nil, isWatched: false),
      .entries(request: 2, entries: entries),
      .listed(request: 2), .watching(request: 3), .changed(request: 3),
      .bookmark(request: 4, bookmark: Data([9])),
      .resolved(request: 5, path: path, isStale: true), .opened(request: 6),
      .failed(request: 7, failure: .posix(EACCES)),
      .failed(request: 8, failure: .notRegularFile(.fifo)), .withdrawn(request: 9),
      .reached(request: 10, elsewhere: [0, 511]), .reached(request: 11, elsewhere: []),
      .unreached(request: 10, row: 511, failure: .posix(EIO)),
      .unreached(request: 11, row: 0, failure: .notRegularFile(.folder)),
    ]

    for message in replies {
      let frame = try split(message.frame())

      XCTAssertEqual(try LookupHelperMessage.decode(type: frame.type, body: frame.body), message)
    }
  }

  /// Catches a path or a name that is turned into text, repaired, or cut on its way across.
  func testBytesThatAreNotTextCrossUnchangedBothWays() throws {
    let path = try XCTUnwrap(LookupPath(bytes: Self.raw))

    XCTAssertNil(path.text)

    let request = try split(LookupAppMessage.info(request: 1, path: path).frame())

    XCTAssertEqual(
      try LookupAppMessage.decode(type: request.type, body: request.body),
      .info(request: 1, path: path))

    let name = Data(Self.raw.suffix(4))
    let reply = try split(
      LookupHelperMessage.entries(request: 1, entries: [LookupEntry(name: name, kind: .unknown)])
        .frame())

    guard
      case .entries(_, let entries) = try LookupHelperMessage.decode(
        type: reply.type, body: reply.body)
    else { return XCTFail("not a listing") }

    XCTAssertEqual(entries.map(\.name), [name])
  }

  /// Catches a drag of many long names that the bound on every other request would refuse, which
  /// ends the helper.
  func testADragOfTheMostLongNamesCrosses() throws {
    let names = (0..<LookupProtocol.maxReachNames).map { number in
      Data(String(repeating: "n", count: 1000).utf8) + Data("\(number)".utf8)
    }
    let message = LookupAppMessage.reach(request: 1, folder: try path(), names: names)
    let frame = try split(message.frame())

    XCTAssertGreaterThan(frame.body.count, LookupProtocol.maxRequestBody)
    XCTAssertLessThanOrEqual(frame.body.count, LookupAppMessage.bodyLimit(type: frame.type))
    XCTAssertEqual(try LookupAppMessage.decode(type: frame.type, body: frame.body), message)
    XCTAssertEqual(LookupAppMessage.bodyLimit(type: 2), LookupProtocol.maxRequestBody)
  }

  /// Catches a long name cut to a 16-bit length, which would name another file.
  func testALongPathCrossesWholeAndOnePastTheBoundIsRefused() throws {
    let longest = Data("/".utf8) + Data(repeating: 0x61, count: LookupProtocol.maxPathBytes - 1)
    let path = try XCTUnwrap(LookupPath(bytes: longest))
    let frame = try split(LookupAppMessage.info(request: 1, path: path).frame())

    XCTAssertEqual(
      try LookupAppMessage.decode(type: frame.type, body: frame.body),
      .info(request: 1, path: path))
    XCTAssertNil(LookupPath(bytes: longest + Data([0x61])))
  }

  /// Catches a path that a C call would read as another one.
  func testAPathWithAZeroByteOrNoRootCannotBeMade() {
    XCTAssertNil(LookupPath(""))
    XCTAssertNil(LookupPath("relative/name"))
    XCTAssertNil(LookupPath("/etc/passwd\0.png"))
  }

  /// Catches a helper or app that takes a bad message as a good one.
  func testMalformedBodiesAreRefused() throws {
    func body(_ build: (inout ByteWriter) -> Void) -> Data {
      var writer = ByteWriter()
      build(&writer)

      return writer.bytes
    }

    let requests: [(UInt8, Data)] = [
      (99, Data()),
      (2, body { $0.put(UInt64(1)) }),
      (
        2,
        body {
          $0.put(UInt64(1))
          $0.put(bytes: Data("relative".utf8))
        }
      ),
      (
        2,
        body {
          $0.put(UInt64(1))
          $0.put(bytes: Data([0x2F, 0, 0x61]))
        }
      ),
      (
        2,
        body {
          $0.put(UInt64(1))
          $0.put(UInt32.max)
        }
      ),
      (
        4,
        body {
          $0.put(UInt64(1))
          $0.put(UInt8(9))
          $0.put(bytes: Data("/a".utf8))
        }
      ),
      (
        5,
        body {
          $0.put(UInt64(1))
          $0.put(UInt8(0))
        }
      ),
      (
        1,
        body {
          $0.put(LookupProtocol.version)
          $0.put(UInt8(0))
        }
      ),
    ]

    func reach(_ names: [String], count: UInt16? = nil) -> Data {
      body {
        $0.put(UInt64(1))
        $0.put(bytes: Data("/a".utf8))
        $0.put(count ?? UInt16(names.count))

        for name in names { $0.put(bytes: Data(name.utf8)) }
      }
    }

    // A name that leads out of the folder would be looked at wherever it leads.
    let reaches = [
      reach([""]), reach(["."]), reach([".."]), reach(["a/b"]), reach(["a\0b"]),
      reach(["a"], count: 2),
      reach(Array(repeating: "a", count: LookupProtocol.maxReachNames + 1)),
    ]

    for (type, bytes) in requests + reaches.map({ (UInt8(10), $0) }) {
      XCTAssertThrowsError(try LookupAppMessage.decode(type: type, body: bytes), "\(type)")
    }

    func listing(_ name: String) -> Data {
      body {
        $0.put(UInt64(1))
        $0.put(UInt16(1))
        $0.put(bytes: Data(name.utf8))
        $0.put(LookupKind.folder.rawValue)
      }
    }

    let replies: [(UInt8, Data)] = [
      (99, Data()), (4, listing("")), (4, listing(".")), (4, listing("..")), (4, listing("a/b")),
      (4, listing("a\0b")),
      (
        4,
        body {
          $0.put(UInt64(1))
          $0.put(UInt16.max)
        }
      ),
      (6, body { $0.put(UInt32(1)) }),
      (
        11,
        body {
          $0.put(UInt64(1))
          $0.put(UInt8(7))
          $0.put(UInt32(0))
        }
      ),
      (
        11,
        body {
          $0.put(UInt64(1))
          $0.put(UInt8(2))
          $0.put(UInt32(300))
        }
      ),
    ]

    func found(_ kind: LookupKind, target: String) -> Data {
      body {
        $0.put(UInt64(1))
        $0.put(kind.rawValue)
        $0.put(bytes: Data(target.utf8))

        for _ in 0..<4 { $0.put(UInt64(0)) }

        $0.put(UInt32(0))
        $0.put(bytes: Data())
      }
    }

    XCTAssertNoThrow(try LookupHelperMessage.decode(type: 3, body: found(.link, target: "a")))

    let targets = [
      (3, found(.link, target: "")), (3, found(.regularFile, target: "a")),
      (3, found(.link, target: "a\0b")),
    ]

    let reached = [
      body {
        $0.put(UInt64(1))
        $0.put(UInt16(LookupProtocol.maxReachNames + 1))

        for index in 0...LookupProtocol.maxReachNames { $0.put(UInt16(index)) }
      },
      body {
        $0.put(UInt64(1))
        $0.put(UInt16(1))
      },
    ]

    let unreached = [
      body {
        $0.put(UInt64(1))
        $0.put(UInt16(LookupProtocol.maxReachNames))
        $0.put(UInt8(1))
        $0.put(UInt32(EIO))
      },
      body {
        $0.put(UInt64(1))
        $0.put(UInt16(0))
        $0.put(UInt8(3))
        $0.put(UInt32(EIO))
      },
      body {
        $0.put(UInt64(1))
        $0.put(UInt16(0))
      },
    ]

    for (type, bytes) in replies + targets.map({ (UInt8($0.0), $0.1) })
      + reached.map({ (UInt8(14), $0) }) + unreached.map({ (UInt8(15), $0) })
    {
      XCTAssertThrowsError(try LookupHelperMessage.decode(type: type, body: bytes), "\(type)")
    }
  }

  /// Catches a newer hello that reads as malformed, which would hide that the versions differ.
  func testAHelloOfAnotherVersionWithMoreFieldsIsStillAVersion() throws {
    var writer = ByteWriter()
    writer.put(LookupProtocol.version + 1)
    writer.put(UInt32(5))

    XCTAssertEqual(
      try LookupAppMessage.decode(type: 1, body: writer.bytes),
      .hello(version: LookupProtocol.version + 1))
    XCTAssertEqual(
      try LookupHelperMessage.decode(type: 1, body: writer.bytes),
      .hello(version: LookupProtocol.version + 1))
  }

  /// Catches a hello that grows a build or a revision. Both sides compare the message version and
  /// nothing else, so a helper from another build with the same version serves.
  func testAHelloCarriesTheMessageVersionAlone() throws {
    var writer = ByteWriter()
    writer.put(LookupProtocol.version)

    let version = LookupProtocol.version

    XCTAssertEqual(
      try split(LookupHelperMessage.hello(version: version).frame()).body, writer.bytes)
    XCTAssertEqual(try split(LookupAppMessage.hello(version: version).frame()).body, writer.bytes)
  }
}

/// uniterm's end of the connection, against a socket the test writes to as a helper would.
final class LookupChannelTests: XCTestCase {
  private var helper: FramedSocket!
  private var channel: LookupChannel!

  override func setUpWithError() throws {
    let (app, other) = try FramedSocket.pair()

    helper = other
    channel = LookupChannel(socket: app)
  }

  private func assertClosed(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertThrowsError(
      try helper.readFrame { _ in LookupProtocol.maxRequestBody }, file: file, line: line
    ) { error in
      XCTAssertEqual(error as? WireError, .closed, file: file, line: line)
    }
  }

  func testTheSameVersionConnectsAndTheAppAnswersWithItsOwn() throws {
    try helper.send(LookupHelperMessage.hello(version: LookupProtocol.version).frame())
    try channel.connect()

    let frame = try helper.readFrame { _ in LookupProtocol.maxRequestBody }

    XCTAssertEqual(
      try LookupAppMessage.decode(type: frame.type, body: frame.body),
      .hello(version: LookupProtocol.version))
  }

  func testAnotherVersionIsRefusedAndTheConnectionEnds() throws {
    let other = LookupProtocol.version + 1

    try helper.send(LookupHelperMessage.hello(version: other).frame())

    XCTAssertThrowsError(try channel.connect()) { error in
      XCTAssertEqual(
        error as? WireError, .versionMismatch(found: other, expected: LookupProtocol.version))
    }
    assertClosed()
  }

  /// Catches a bad message that traps, or one after which the connection is still read.
  func testAMalformedMessageEndsTheConnection() throws {
    try helper.send(FrameHeader.frame(type: 4, body: Data([1, 2, 3])))

    XCTAssertThrowsError(try channel.receive())
    assertClosed()
  }

  func testAFrameDeclaringMoreThanTheBoundEndsTheConnection() throws {
    try helper.send(Data([3, 0xFF, 0xFF, 0xFF, 0xFF]))

    XCTAssertThrowsError(try channel.receive())
    assertClosed()
  }

  func testAnOpenedFileArrivesWithItsOwnMessage() throws {
    var ends: [Int32] = [0, 0]

    XCTAssertEqual(pipe(&ends), 0)
    XCTAssertEqual(write(ends[1], "x", 1), 1)
    close(ends[1])

    try helper.send(LookupHelperMessage.opened(request: 1).frame(), descriptor: ends[0])
    try helper.send(LookupHelperMessage.listed(request: 2).frame())
    close(ends[0])

    let opened = try channel.receive()
    let descriptor = try XCTUnwrap(opened.file?.take())
    var byte: UInt8 = 0

    XCTAssertEqual(read(descriptor, &byte, 1), 1)
    XCTAssertEqual(byte, UInt8(ascii: "x"))
    close(descriptor)

    XCTAssertNil(try channel.receive().file)
  }

  /// Catches a descriptor that waits unclaimed and is then taken for a later file.
  func testADescriptorBesideAnyOtherMessageEndsTheConnection() throws {
    try helper.send(LookupHelperMessage.listed(request: 1).frame(), descriptor: STDIN_FILENO)

    XCTAssertThrowsError(try channel.receive())
    assertClosed()
  }

  func testAnOpenedMessageWithNoFileEndsTheConnection() throws {
    try helper.send(LookupHelperMessage.opened(request: 1).frame())

    XCTAssertThrowsError(try channel.receive())
    assertClosed()
  }
}

final class MountTableTests: XCTestCase {
  func testTheTableHoldsTheRootVolumeAndTheDevices() throws {
    let volumes = try XCTUnwrap(MountTable.read())
    let root = try XCTUnwrap(volumes.first { $0.mountPoint == Data("/".utf8) })
    let devices = try XCTUnwrap(volumes.first { $0.mountPoint == Data("/dev".utf8) })

    XCTAssertTrue(root.isLocal)
    XCTAssertEqual(devices.fileSystemType, "devfs")
    XCTAssertNotEqual(root.identifier, devices.identifier)
  }
}
