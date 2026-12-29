import Darwin
import Foundation
import Synchronization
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
    modifiedSeconds: -5, modifiedNanoseconds: 999, contentType: "public.plain-text",
    mode: 0o120755, ownerID: 501, groupID: UInt32.max)

  private let file = LookupInfo(
    kind: .regularFile, linkTarget: nil, size: 1 << 40, device: 7, inode: 1 << 50,
    modifiedSeconds: -5, modifiedNanoseconds: 999, contentType: "public.plain-text",
    mode: 0o100400, ownerID: UInt32.max - 1, groupID: 20)

  /// Catches a message whose encoding and decoding drift apart, and a 64-bit field cut to 32.
  func testEveryMessageDecodesToItself() throws {
    let path = try path()
    let requests: [LookupAppMessage] = [
      .hello(version: LookupProtocol.version), .info(request: 1 << 40, path: path),
      .list(request: 2, watch: 0, path: path),
      .list(request: 2, watch: 1 << 40, path: path),
      .watch(request: 3, watch: 1 << 40, path: path), .stop(watch: 1 << 40),
      .makeBookmark(request: 4, path: path),
      .resolveBookmark(request: 5, bookmark: Data([1, 0, 2])), .open(request: 6, path: path),
      .openHeld(request: 6, path: path),
      .openMember(request: 6, path: path, of: LookupFolderID(device: 1, inode: 1 << 50)),
      .list(request: 2, watch: 0, path: path, of: LookupFolderID(device: 1 << 31, inode: 2)),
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
      .listed(request: 2), .watching(request: 3), .changed(watch: 1 << 40),
      .unwatched(watch: 1 << 40),
      .bookmark(request: 4, bookmark: Data([9])),
      .resolved(request: 5, path: path, isStale: true, isInTrash: false),
      .resolved(request: 5, path: path, isStale: false, isInTrash: true),
      .opened(request: 6, facts: LookupOpenedFacts(info: file, realPath: path)),
      .opened(request: 6, facts: LookupOpenedFacts(info: file, realPath: nil)),
      .linked(request: 6, link: LookupLink(name: 40_000, target: Data([0x2F, 0xFF]))),
      .failed(request: 7, failure: .posix(EACCES)),
      .failed(request: 8, failure: .notRegularFile(.fifo)), .withdrawn(request: 9),
      .failed(request: 9, failure: .otherFolder),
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
          $0.put(UInt64(0))
          $0.put(bytes: Data("/a".utf8))
        }
      ),
      (
        4,
        body {
          $0.put(UInt64(1))
          $0.put(UInt64(2))
          $0.put(bytes: Data("a".utf8))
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

        for _ in 0..<3 { $0.put(UInt32(0)) }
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

    // What is opened is a file or a folder, and a link leads somewhere.
    func opened(_ kind: LookupKind, passes: Bool = false) -> Data {
      body {
        $0.put(UInt64(1))
        $0.put(kind.rawValue)
        $0.put(bytes: Data())

        for _ in 0..<4 { $0.put(UInt64(0)) }

        $0.put(UInt32(0))
        $0.put(bytes: Data())

        for _ in 0..<3 { $0.put(UInt32(0)) }
        $0.put(UInt8(0))
        $0.put(UInt8(1))
        $0.put(UInt8(passes ? 1 : 0))
      }
    }

    XCTAssertNoThrow(try LookupHelperMessage.decode(type: 10, body: opened(.folder)))
    XCTAssertNoThrow(
      try LookupHelperMessage.decode(type: 10, body: opened(.folder, passes: true)))
    XCTAssertThrowsError(
      try LookupHelperMessage.decode(type: 10, body: opened(.regularFile, passes: true)),
      "only a folder is passed as one")

    func linked(_ target: Data) -> Data {
      body {
        $0.put(UInt64(1))
        $0.put(UInt16(0))
        $0.put(bytes: target)
      }
    }

    let opens = [opened(.fifo), opened(.link), opened(.characterDevice)]
    let links = [
      linked(Data()), linked(Data([0x61, 0])),
      linked(Data(repeating: 0x61, count: LookupProtocol.maxPathBytes + 1)),
    ]

    for (type, bytes) in opens.map({ (UInt8(10), $0) }) + links.map({ (UInt8(16), $0) }) {
      XCTAssertThrowsError(try LookupHelperMessage.decode(type: type, body: bytes), "\(type)")
    }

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

  // XCTest keeps each test case to the end of the run, and its sockets with it.
  override func tearDown() {
    helper = nil
    channel = nil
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

  /// A file of the test's own, open for reading, and what an honest helper says of it.
  private func openedFile(_ text: String) throws -> (descriptor: Int32, facts: LookupOpenedFacts) {
    let path = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-wire-\(UUID().uuidString)")

    try Data(text.utf8).write(to: path)
    addTeardownBlock { try? FileManager.default.removeItem(at: path) }

    let descriptor = open(path.path, O_RDONLY)
    var found = stat()

    XCTAssertGreaterThanOrEqual(descriptor, 0)
    XCTAssertEqual(fstat(descriptor, &found), 0)

    let info = LookupInfo(
      kind: .regularFile, linkTarget: nil, size: UInt64(found.st_size),
      device: UInt64(UInt32(bitPattern: found.st_dev)), inode: found.st_ino, modifiedSeconds: 0,
      modifiedNanoseconds: 0, contentType: nil)

    return (descriptor, LookupOpenedFacts(info: info, realPath: nil))
  }

  private func send(_ facts: LookupOpenedFacts, request: UInt64 = 1, with descriptor: Int32?)
    throws
  {
    try helper.send(
      LookupHelperMessage.opened(request: request, facts: facts).frame(), descriptor: descriptor)
  }

  /// Catches descriptors lost or taken for another message's once more wait than the socket keeps
  /// unclaimed.
  func testEachOfManyOpenedFilesArrivesWithItsOwnMessage() throws {
    for number in 0..<12 {
      let file = try openedFile("file \(number)")

      try send(file.facts, request: UInt64(number), with: file.descriptor)
      close(file.descriptor)
    }

    try helper.send(LookupHelperMessage.listed(request: 99).frame())

    for number in 0..<12 {
      let incoming = try channel.receive()

      XCTAssertEqual(
        try incoming.file?.read(upTo: 16, at: 0), Data("file \(number)".utf8), "\(number)")
    }

    XCTAssertNil(try channel.receive().file)
  }

  /// Catches a file that is being written refused for having grown since its facts were read.
  func testAFileThatGrewSinceItsFactsWereReadIsTaken() throws {
    let file = try openedFile("short")
    var facts = file.facts
    facts.info.size = 1
    facts.info.modifiedSeconds = -1

    try send(facts, with: file.descriptor)
    close(file.descriptor)

    XCTAssertNotNil(try channel.receive().file)
  }

  func testAFolderArrivesWithNoFile() throws {
    var facts = try openedFile("").facts
    facts.info.kind = .folder

    try send(facts, with: nil)

    XCTAssertNil(try channel.receive().file)
  }

  /// Catches a file handed on that is not the one the message describes, or that no read of a file
  /// is safe on.
  func testAPassedFileThatIsNotWhatItsMessageSaysEndsTheConnection() throws {
    let file = try openedFile("a")
    let other = try openedFile("b")
    var ends: [Int32] = [0, 0]
    var found = stat()

    XCTAssertEqual(pipe(&ends), 0)
    XCTAssertEqual(fstat(ends[0], &found), 0)

    var piped = file.facts
    piped.info.device = UInt64(UInt32(bitPattern: found.st_dev))
    piped.info.inode = found.st_ino

    var folder = file.facts
    folder.info.kind = .folder

    var device = file.facts
    device.info.device += 1

    let cases: [(String, LookupOpenedFacts, Int32?)] = [
      ("another file", file.facts, other.descriptor), ("a pipe", piped, ends[0]),
      ("a folder with a file", folder, file.descriptor),
      ("another device", device, file.descriptor),
      ("a file with no descriptor", file.facts, nil),
    ]

    for (name, facts, descriptor) in cases {
      try setUpWithError()
      try send(facts, with: descriptor)

      do {
        _ = try channel.receive()
        XCTFail("\(name) was taken")
      } catch {
        assertClosed()
      }
    }

    for descriptor in [file.descriptor, other.descriptor] + ends { close(descriptor) }
  }

  /// Catches a descriptor that waits unclaimed and is then taken for a later file.
  func testADescriptorBesideAnyOtherMessageEndsTheConnection() throws {
    try helper.send(LookupHelperMessage.listed(request: 1).frame(), descriptor: STDIN_FILENO)

    XCTAssertThrowsError(try channel.receive())
    assertClosed()
  }

  /// Catches a reader held by the check of a passed file, which would hear neither of later messages
  /// nor of the connection's end, and a message delivered before its file was checked, or with
  /// another message's file.
  func testAFileBeingCheckedHoldsBackNothingAndArrivesWithItsOwnMessage() throws {
    let release = DispatchSemaphore(value: 0)
    let checks = LookupFileChecks { descriptor, found in
      _ = release.wait(timeout: .now() + 30)

      return fstat(descriptor, found)
    }
    let (app, helper) = try FramedSocket.pair()
    let reading = LookupChannel(socket: app, checks: checks)
    let delivered = Mutex<[String]>([])
    let both = expectation(description: "both files are delivered")
    both.expectedFulfillmentCount = 2

    for number in 0..<2 {
      let file = try openedFile("file \(number)")

      try helper.send(
        LookupHelperMessage.opened(request: UInt64(number), facts: file.facts).frame(),
        descriptor: file.descriptor)
      close(file.descriptor)
    }

    try helper.send(LookupHelperMessage.listed(request: 9).frame())
    helper.shutdownAndClose()

    let later: @Sendable (LookupIncoming) -> Void = { incoming in
      guard case .opened(let request, _) = incoming.message else { return }

      let text = (try? incoming.file?.read(upTo: 16, at: 0)) ?? Data()

      delivered.withLock { $0.append("\(request) \(String(decoding: text, as: UTF8.self))") }
      both.fulfill()
    }

    XCTAssertNil(try reading.receive(later: later))
    XCTAssertNil(try reading.receive(later: later))
    XCTAssertEqual(try reading.receive(later: later)?.message, .listed(request: 9))
    XCTAssertThrowsError(try reading.receive(later: later))
    XCTAssertEqual(delivered.withLock { $0 }, [])

    release.signal()
    release.signal()
    wait(for: [both], timeout: 30)
    XCTAssertEqual(delivered.withLock { $0 }, ["0 file 0", "1 file 1"])
  }

  /// Catches checks that pile up behind one that hangs, each holding its file open. Past the bound a
  /// reply is handed back unchecked, with no file, and the connection goes on.
  func testChecksPastTheBacklogOfADeviceAreRefusedWithNoFile() throws {
    let release = DispatchSemaphore(value: 0)
    let checks = LookupFileChecks(
      backlog: 2,
      status: { descriptor, found in
        _ = release.wait(timeout: .now() + 30)

        return fstat(descriptor, found)
      })
    let (app, helper) = try FramedSocket.pair()
    let reading = LookupChannel(socket: app, checks: checks)
    let both = expectation(description: "both files within the bound are delivered")
    both.expectedFulfillmentCount = 2

    for number in 0..<3 {
      let file = try openedFile("file \(number)")

      try helper.send(
        LookupHelperMessage.opened(request: UInt64(number), facts: file.facts).frame(),
        descriptor: file.descriptor)
      close(file.descriptor)
    }

    let later: @Sendable (LookupIncoming) -> Void = { _ in both.fulfill() }

    XCTAssertNil(try reading.receive(later: later))
    XCTAssertNil(try reading.receive(later: later))

    let refused = try XCTUnwrap(reading.receive(later: later))

    XCTAssertTrue(refused.isUnchecked)
    XCTAssertNil(refused.file)

    release.signal()
    release.signal()
    wait(for: [both], timeout: 30)
  }

  /// Catches a file that fails its check delivered all the same, or a connection that goes on.
  func testAFileThatFailsItsCheckLaterEndsTheConnection() throws {
    let file = try openedFile("a")
    let delivered = Mutex(0)

    var moved = file.facts
    moved.info.inode += 1 << 40

    try send(moved, with: file.descriptor)
    close(file.descriptor)

    // A connection that stays open fails the test rather than hanging it.
    var wait = timeval(tv_sec: 30, tv_usec: 0)
    XCTAssertEqual(
      setsockopt(
        helper.rawDescriptor, SOL_SOCKET, SO_RCVTIMEO, &wait,
        socklen_t(MemoryLayout<timeval>.size)), 0)

    XCTAssertNil(try channel.receive { _ in delivered.withLock { $0 += 1 } })
    assertClosed()
    XCTAssertEqual(delivered.withLock { $0 }, 0)
  }

  /// Catches a refused file closed behind what no drive is known for, where a close that hangs on
  /// one dead drive would hold back the refused files of every other.
  func testARefusedFileClosesOnTheDriveItsReplyNames() throws {
    let stuck: Int32 = 1_000_000
    let answers = DispatchSemaphore(value: 0)
    let file = try openedFile("a")
    let other = try openedFile("b")

    var folder = file.facts
    folder.info.kind = .folder

    var moved = file.facts
    moved.info.inode += 1 << 40

    for (name, facts) in [("a folder with a file", folder), ("another file", moved)] {
      let closed = DispatchSemaphore(value: 0)
      let closer = LookupFileCloser { descriptor in
        if descriptor == stuck {
          _ = answers.wait(timeout: .now() + 30)
        } else {
          close(descriptor)
          closed.signal()
        }
      }
      let (app, helper) = try FramedSocket.pair()
      let refusing = LookupChannel(socket: app, closer: closer)

      closer.close(stuck, device: nil)
      try helper.send(
        LookupHelperMessage.opened(request: 1, facts: facts).frame(), descriptor: other.descriptor)

      XCTAssertThrowsError(try refusing.receive(), name)
      XCTAssertEqual(closed.wait(timeout: .now() + 5), .success, name)
      answers.signal()
    }

    close(file.descriptor)
    close(other.descriptor)
  }

  /// Catches a refused descriptor closed by the reader itself, or never closed.
  func testARefusedDescriptorGoesToTheCloser() throws {
    let closed = DispatchSemaphore(value: 0)
    let (app, other) = try FramedSocket.pair()
    let refusing = LookupChannel(
      socket: app,
      closer: LookupFileCloser { descriptor in
        close(descriptor)
        closed.signal()
      })

    try other.send(
      LookupHelperMessage.listed(request: 1).frame(), descriptor: STDIN_FILENO)

    XCTAssertThrowsError(try refusing.receive())
    XCTAssertEqual(closed.wait(timeout: .now() + 30), .success)
  }
}

final class LookupFileTests: XCTestCase {
  /// The descriptors closed so far, in order.
  private final class Closed: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Int32] = []

    var numbers: [Int32] { lock.withLock { all } }

    func add(_ descriptor: Int32) {
      lock.withLock { all.append(descriptor) }
    }
  }

  /// Catches a close made by whoever drops the file, which on a dead mount would block the main
  /// thread or the pool's delivery, and a dead mount that holds back another device's closes or more
  /// than one thread.
  func testACloseThatBlocksHoldsBackOnlyItsOwnDevice() {
    let answers = DispatchSemaphore(value: 0)
    let other = expectation(description: "the other device's file closes")
    let waiting = expectation(description: "the dead device's files close")
    waiting.expectedFulfillmentCount = 2

    let closed = Closed()
    let closer = LookupFileCloser { descriptor in
      if descriptor == 1000 { _ = answers.wait(timeout: .now() + 10) }

      closed.add(descriptor)
      if descriptor == 2000 { other.fulfill() } else { waiting.fulfill() }
    }

    // Each is dropped at once, on the test's own thread.
    _ = LookupFile(descriptor: 1000, device: 1, closer: closer)
    _ = LookupFile(descriptor: 1001, device: 1, closer: closer)
    _ = LookupFile(descriptor: 2000, device: 2, closer: closer)

    wait(for: [other], timeout: 5)
    XCTAssertEqual(closed.numbers, [2000])

    answers.signal()
    wait(for: [waiting], timeout: 30)
    XCTAssertEqual(closed.numbers, [2000, 1000, 1001])
  }

  /// Catches two readers that move one position, and a read past the end that waits or fails.
  func testAReadAtAnOffsetMovesNoPosition() throws {
    let path = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-wire-\(UUID().uuidString)")

    try Data("0123456789".utf8).write(to: path)
    addTeardownBlock { try? FileManager.default.removeItem(at: path) }

    let file = LookupFile(descriptor: open(path.path, O_RDONLY), device: 0)

    XCTAssertEqual(try file.read(upTo: 4, at: 2), Data("2345".utf8))
    XCTAssertEqual(try file.read(upTo: 4, at: 2), Data("2345".utf8))
    XCTAssertEqual(try file.read(upTo: 40, at: 7), Data("789".utf8))
    XCTAssertEqual(try file.read(upTo: 4, at: 20), Data())
    XCTAssertEqual(file.withDescriptor { lseek($0, 0, SEEK_CUR) }, 0)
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
