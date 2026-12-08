import Foundation
import XCTest

@testable import ScriptWire

/// ScriptWire at version 0 reads a message with its old meaning or refuses it, by name. These tests
/// prove the refusals a stale program meets: an unknown or retired tag, a value or a byte the
/// message does not hold, and a hello of another version. They cannot prove that a changed meaning
/// takes a new tag. Review of each change to the wire holds that, and the retired table records
/// the result.
final class ScriptStrictDecodeTests: XCTestCase {
  private static func parts(_ frame: Data) throws -> (type: UInt8, body: Data) {
    let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    return (type, Data(frame.dropFirst(FrameHeader.size).prefix(length)))
  }

  /// A call tag far above every live one. A new call takes the next tag in line, so this one stays
  /// unknown, and a test that expects its refusal does not go stale when a call is added.
  private static let unknownCallTag: UInt16 = 999

  private func text(_ error: any Error, file: StaticString = #filePath, line: UInt = #line)
    -> String
  {
    guard case WireError.notRecognized(let text) = error else {
      XCTFail("not refused by name: \(error)", file: file, line: line)

      return ""
    }

    return text
  }

  private func assertAdvises(
    _ text: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      text.contains("Rebuild the program against this uniterm"), text, file: file, line: line)
    XCTAssertTrue(text.contains("update uniterm"), text, file: file, line: line)
    XCTAssertFalse(text.contains("Relaunch"), text, file: file, line: line)
  }

  /// One message of each kind that ends in fixed fields, so a byte after it is unread.
  private static let helperMessages: [ScriptHelperMessage] = [
    .hello(version: ScriptProtocol.version),
    .begin(name: "synthetic.janet"),
    .request(id: 1, call: .listWindows),
    .request(id: 2, call: .postStatus(level: .info, text: "synthetic")),
    .attach(token: Data(repeating: 7, count: ScriptProtocol.tokenBytes)),
    .replLine("(+ 1 2)"), .replEvaluating(true), .pong(3), .memoryLimit,
    .controllerBegin(
      ControllerBegin(entry: .janet, descriptorBytes: 10, signatureBytes: 5, countsBytes: 6)),
    .fileBegin(FileBegin(path: "/synthetic/f.janet", name: "f.janet", byteCount: 1)),
    .fileDeclaration("{}", inputFolder: nil),
    .undeclaredBegin(UndeclaredBegin(name: "synthetic.janet")),
    .openBegin(OpenBegin(paths: ["/synthetic/a"])),
    .questionBegin,
    .identity(codeDirectoryHash: Data(repeating: 9, count: 20)),
  ]

  private static let appMessages: [ScriptAppMessage] = [
    .hello(version: ScriptProtocol.version),
    .reply(id: 1, result: .failure(.refused, "synthetic")),
    .attachRefused("synthetic"),
    .history(lines: ["(+ 1 2)"], final: true),
    .ping(4), .stop,
    .controllerAdmitted(snapshot: "/synthetic/s", version: Data(repeating: 1, count: 32)),
    .controllerRefused("synthetic"), .controllerReviewing("synthetic"),
    .fileRunAdmitted, .undeclaredAdmitted, .openDone, .openRateLimited("synthetic"),
    .questionOnlyAdmitted,
  ]

  /// Catches a decoder that ignores a byte after a message's last field, which a program that
  /// appended a field could use to change a meaning without a new tag. Every message ends in
  /// fixed fields here, so one extra byte must be refused, and the text must name the message.
  func testAByteAfterAMessageIsRefusedByNameForEveryMessage() throws {
    for message in Self.helperMessages {
      let (type, body) = try Self.parts(message.frame())

      XCTAssertNoThrow(try ScriptHelperMessage.decode(type: type, body: body), "\(message)")

      XCTAssertThrowsError(
        try ScriptHelperMessage.decode(type: type, body: body + [0x00]), "\(message)"
      ) { error in
        let said = text(error)

        XCTAssertTrue(said.contains(ScriptHelperMessage.name(ofType: type)), said)
        XCTAssertTrue(said.contains("after its last field"), said)
        assertAdvises(said)
      }
    }

    for message in Self.appMessages {
      let (type, body) = try Self.parts(message.frame())

      XCTAssertNoThrow(try ScriptAppMessage.decode(type: type, body: body), "\(message)")

      XCTAssertThrowsError(
        try ScriptAppMessage.decode(type: type, body: body + [0x00]), "\(message)"
      ) { error in
        let said = text(error)

        XCTAssertTrue(said.contains(ScriptAppMessage.name(ofType: type)), said)
        assertAdvises(said)
      }
    }
  }

  /// Catches a name table that falls behind the tags, which would turn a trailing-byte refusal for
  /// a live message into one that names only its number.
  func testEveryLiveTagHasAName() throws {
    for message in Self.helperMessages {
      let (type, _) = try Self.parts(message.frame())

      XCTAssertFalse(ScriptHelperMessage.name(ofType: type).hasPrefix("tag "), "\(message)")
    }

    for message in Self.appMessages {
      let (type, _) = try Self.parts(message.frame())

      XCTAssertFalse(ScriptAppMessage.name(ofType: type).hasPrefix("tag "), "\(message)")
    }
  }

  /// Catches a token or a digest that reads whatever follows it. These fields have one size, so a
  /// longer body is refused and a shorter one is truncated.
  func testAFixedSizeFieldHasExactlyItsSize() throws {
    let token = Data(repeating: 7, count: ScriptProtocol.tokenBytes)

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 5, body: token + [1])) {
      XCTAssertTrue(self.text($0).contains("attach"))
    }

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 5, body: token.dropLast())) {
      XCTAssertEqual($0 as? WireError, .truncated)
    }

    var admitted = ByteWriter()
    admitted.put(string: "/s", limit: 16)
    admitted.put(raw: Data(repeating: 1, count: ScriptProtocol.versionDigestBytes + 1))

    for type in [UInt8(7), 10] {
      XCTAssertThrowsError(try ScriptAppMessage.decode(type: type, body: admitted.bytes)) {
        _ = self.text($0)
      }
    }
  }

  /// Catches a hello that is read past its version field when the version is not this build's.
  /// A hello of another version may hold fields this build has no name for. The refusal must name
  /// the versions, so the decoder returns the version and stops.
  func testAHelloOfAnotherVersionIsReadForItsVersionAlone() throws {
    var other = ByteWriter()
    other.put(UInt16(14))
    other.put(raw: Data("fields from a later hello".utf8))

    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: 1, body: other.bytes), .hello(version: 14))
    XCTAssertEqual(try ScriptAppMessage.decode(type: 1, body: other.bytes), .hello(version: 14))

    XCTAssertThrowsError(
      try ScriptHelperMessage.validateHello(.hello(version: 14))
    ) { error in
      XCTAssertEqual(
        error as? WireError, .versionMismatch(found: 14, expected: ScriptProtocol.version))
    }

    let said = ScriptProtocol.versionMismatchText(program: 14, uniterm: ScriptProtocol.version)

    XCTAssertTrue(said.contains("version 14"), said)
    XCTAssertTrue(said.contains("version \(ScriptProtocol.version)"), said)

    assertAdvises(said)

    let newer = ScriptProtocol.versionMismatchText(program: ScriptProtocol.version, uniterm: 14)

    XCTAssertTrue(newer.contains("version 14"), newer)

    assertAdvises(newer)
  }

  /// Catches an enumerated byte that falls back to a default, or one refused without its value.
  func testAnUnknownEnumeratedValueIsRefusedByNameWithItsValue() {
    var level = ByteWriter()
    level.put(UInt32(1))
    level.put(UInt16(1))
    level.put(UInt8(9))
    level.put(string: "x", limit: 16)

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: level.bytes)) {
      let said = self.text($0)

      XCTAssertTrue(said.contains("status level 9"), said)
      self.assertAdvises(said)
    }

    var failure = ByteWriter()
    failure.put(UInt32(1))
    failure.put(UInt8(77))
    failure.put(string: "x", limit: 16)

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 2, body: failure.bytes)) {
      XCTAssertTrue(self.text($0).contains("failure kind 77"))
    }

    var entry = ByteWriter()
    entry.put(UInt8(9))
    entry.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 21, body: entry.bytes)) {
      XCTAssertTrue(self.text($0).contains("controller entry kind 9"))
    }
  }

  /// Catches a call tag that reads as another call or as nothing, or an unknown call that does
  /// not say its tag.
  func testAnUnknownCallTagIsRefusedByName() {
    var unknown = ByteWriter()
    unknown.put(UInt32(1))
    unknown.put(Self.unknownCallTag)

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: unknown.bytes)) {
      let said = self.text($0)

      XCTAssertTrue(said.contains("tag \(Self.unknownCallTag)"), said)
      self.assertAdvises(said)
    }
  }

  /// Catches an adopt call that reads as another call, takes fields it has none of, or is read
  /// loosely. It has its own tag, 27. A build that predates it refuses that tag by name and says to
  /// update uniterm, as for any tag it does not know. A byte after the tag is refused.
  func testTheAdoptCallHasItsOwnTagAndTakesNoFields() throws {
    var body = ByteWriter()

    body.put(UInt32(1))
    body.put(UInt16(27))

    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: 3, body: body.bytes),
      .request(id: 1, call: .adoptGroup))

    body.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: body.bytes))
  }

  /// Catches a read of command events that reads as another call, takes a reused tag, or is read
  /// loosely. The read has its own call tag, 19. A build that predates it refuses that tag by name
  /// and says to update uniterm, which a tag no call takes stands in for here. A cursor flag other
  /// than 0 or 1, a cursor under a flag of 0, a wait past the bound, and bytes after the fields are
  /// each refused before any effect.
  func testTheCommandEventReadHasItsOwnTagAndIsReadStrictly() throws {
    func call(flag: UInt8, cursor: UInt64, timeout: UInt32, extra: [UInt8] = []) -> Data {
      var body = ByteWriter()

      body.put(UInt32(1))
      body.put(UInt16(19))
      body.put(flag)
      body.put(id: cursor)
      body.put(timeout)
      body.put(raw: Data(extra))

      return body.bytes
    }

    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: 3, body: call(flag: 1, cursor: 7, timeout: 30_000)),
      .request(id: 1, call: .readCommandEvents(cursor: 7, timeoutMilliseconds: 30_000)))
    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: 3, body: call(flag: 0, cursor: 0, timeout: 0)),
      .request(id: 1, call: .readCommandEvents(cursor: nil, timeoutMilliseconds: 0)))

    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: 3, body: call(flag: 2, cursor: 0, timeout: 0)),
      .request(id: 1, call: .cancelCommandEvents))

    for bad in [
      call(flag: 3, cursor: 0, timeout: 0), call(flag: 2, cursor: 5, timeout: 0),
      call(flag: 2, cursor: 0, timeout: 1), call(flag: 0, cursor: 5, timeout: 0),
      call(flag: 1, cursor: 1, timeout: ScriptCall.maxCommandEventWait + 1),
      call(flag: 1, cursor: 1, timeout: 0, extra: [0]),
    ] {
      XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: bad))
    }

    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(
        type: 3,
        body: {
          var unused = ByteWriter()

          unused.put(UInt32(1))
          unused.put(Self.unknownCallTag)

          return unused.bytes
        }())
    ) {
      let said = self.text($0)

      XCTAssertTrue(said.contains("tag \(Self.unknownCallTag)"), said)
      self.assertAdvises(said)
    }
  }

  /// Catches an identity that is empty, past its bound, or short of its own length. The message
  /// has one form, so its length byte is checked and nothing follows it.
  func testTheIdentityHasOneForm() throws {
    let hash = Data(repeating: 0x42, count: 20)
    let (type, body) = try Self.parts(ScriptHelperMessage.identity(codeDirectoryHash: hash).frame())

    XCTAssertEqual(type, 16)
    XCTAssertEqual(body, Data([20]) + hash)
    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: type, body: body), .identity(codeDirectoryHash: hash))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 16, body: Data([0])))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(
        type: 16,
        body: Data([UInt8(ScriptProtocol.maxIdentityBytes + 1)])
          + Data(repeating: 1, count: ScriptProtocol.maxIdentityBytes + 1)))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 16, body: Data([20]) + hash.dropLast())
    ) {
      XCTAssertEqual($0 as? WireError, .truncated)
    }

    XCTAssertFalse(ScriptHelperMessage.identity(codeDirectoryHash: hash).declaresRole)
  }

  /// Catches a declaration that reads as another message, takes a reused tag, or is read loosely.
  /// The declaration has its own tag, 17, and declares a role. A decoder that does not know the tag
  /// refuses it by name with text that says to update uniterm. The next unused tag stands in for
  /// it here, since this build knows 22. Bytes after the text are refused by name.
  func testTheDeclarationHasItsOwnTagAndAnUnknownTagIsRefusedByName() throws {
    let json = #"{"permissions":[]}"#
    let message = ScriptHelperMessage.directDeclaration(json)
    let (type, body) = try Self.parts(message.frame())

    XCTAssertEqual(type, 17)
    XCTAssertEqual(try ScriptHelperMessage.decode(type: type, body: body), message)
    XCTAssertTrue(message.declaresRole)

    for reused in 1...16 {
      XCTAssertNotEqual(UInt8(reused), type)
    }

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 17, body: body + Data([0]))) {
      self.assertAdvises(self.text($0))
    }

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 23, body: body)) {
      let said = self.text($0)

      XCTAssertTrue(said.contains("tag 23"), said)
      self.assertAdvises(said)
    }
  }

  /// Catches a retired tag that is read, or one that is refused without its name. Each entry of
  /// the shipped table is sent as a message. The second half of the
  /// test builds a table of its own to prove the refusal itself, and it fails when the mechanism
  /// stops naming what it retires.
  func testEveryRetiredNameIsRefusedByNameAndTheMechanismWorks() throws {
    let shipped = ScriptRetiredNames.current

    for retired in shipped.messages {
      switch retired.sender {
      case .helper:
        XCTAssertThrowsError(
          try ScriptHelperMessage.decode(type: retired.tag, body: Data())
        ) {
          let said = self.text($0)

          XCTAssertTrue(said.contains("\"\(retired.name)\""), said)
          XCTAssertTrue(said.contains("retired"), said)
        }

      case .app:
        XCTAssertThrowsError(try ScriptAppMessage.decode(type: retired.tag, body: Data())) {
          XCTAssertTrue(self.text($0).contains("\"\(retired.name)\""))
        }
      }
    }

    for retired in shipped.calls {
      var body = ByteWriter()
      body.put(UInt32(1))
      body.put(retired.tag)

      XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: body.bytes)) {
        XCTAssertTrue(self.text($0).contains("\"\(retired.name)\""))
      }
    }

    for retired in shipped.targets {
      var body = ByteWriter()
      body.put(UInt32(1))
      body.put(UInt16(5))
      body.put(retired.tag)
      body.put(string: "x", limit: 8)

      XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: body.bytes)) {
        let said = self.text($0)

        XCTAssertTrue(said.contains(retired.name), said)
        XCTAssertTrue(said.contains("retired"), said)
        XCTAssertTrue(said.contains("find-tabs"), said)
      }
    }

    XCTAssertEqual(Set(shipped.targets.map(\.tag)), [0, 1], "a window number and nearest")

    let synthetic = ScriptRetiredNames(
      messages: [
        .init(sender: .helper, tag: 90, name: "old-begin"),
        .init(sender: .app, tag: 91, name: "old-admitted"),
      ],
      calls: [.init(tag: 900, name: "old-list")])

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 90, body: Data(), retired: synthetic))
    {
      let said = self.text($0)

      XCTAssertTrue(said.contains("\"old-begin\" (tag 90)"), said)
      XCTAssertTrue(said.contains("retired"), said)
      self.assertAdvises(said)
    }

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 91, body: Data(), retired: synthetic)) {
      XCTAssertTrue(self.text($0).contains("\"old-admitted\" (tag 91)"))
    }

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 90, body: Data(), retired: synthetic)) {
      let said = self.text($0)

      XCTAssertFalse(said.contains("old-begin"), "a retired name belongs to its sender: \(said)")
      XCTAssertTrue(said.contains("does not know"), said)
    }

    var call = ByteWriter()
    call.put(UInt32(1))
    call.put(UInt16(900))

    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 3, body: call.bytes, retired: synthetic)
    ) {
      XCTAssertTrue(self.text($0).contains("\"old-list\" (tag 900)"))
    }
  }

  /// Catches a retired tag that is still assigned to a live message, which would read an old
  /// program's message under a new meaning.
  func testNoRetiredTagIsLive() throws {
    let chunk = ScriptHelperMessage.chunk(Data([1]))
    let live = Set(try (Self.helperMessages + [chunk]).map { try Self.parts($0.frame()).type })
    let liveApp = Set(try Self.appMessages.map { try Self.parts($0.frame()).type })

    for retired in ScriptRetiredNames.current.messages {
      switch retired.sender {
      case .helper: XCTAssertFalse(live.contains(retired.tag), retired.name)
      case .app: XCTAssertFalse(liveApp.contains(retired.tag), retired.name)
      }
    }
  }

  /// Catches a capture that names a target this build does not know, which would be read as another.
  /// It is refused by name, and a read or discard that trails bytes is refused too.
  func testACaptureWithAnUnknownTargetOrTrailingBytesIsRefusedByName() {
    var unknown = ByteWriter()
    unknown.put(UInt32(1))
    unknown.put(UInt16(16))
    unknown.put(UInt8(9))
    unknown.put(UInt8(4))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: unknown.bytes)) {
      let said = self.text($0)

      XCTAssertTrue(said.contains("a capture target 9"), said)
    }

    var trailing = ByteWriter()
    trailing.put(UInt32(1))
    trailing.put(UInt16(18))
    trailing.put(string: "h1", limit: 32)
    trailing.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: trailing.bytes))
  }
}
