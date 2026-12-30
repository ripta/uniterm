import Foundation
import XCTest

@testable import ScriptWire

/// The script wire codec as the app and the helper share it. These tests prove that every
/// message survives a round trip, that a version mismatch is refused by name, and that each
/// size and value check holds. They cannot prove either side behaves. The integration tests
/// run a real helper for that.
final class ScriptCodecTests: XCTestCase {
  /// One of each call, with and without its optional parts, and an ID at the top of the range.
  static let calls: [ScriptCall] = {
    let top = ScriptProtocol.maxID
    let pane = ScriptTarget.place("p:0000000000000003" + String(repeating: "f", count: 16))
    let tab = ScriptTarget.place("t:" + String(repeating: "0", count: 31) + "9")
    let nearest = ScriptTarget.ownTab

    return [
      .listWindows,
      .zoomPane(pane: pane),
      .openWindow(layout: #"{"open":"text-viewer"}"#),
      .placeWindow,
      .adoptGroup,
      .setMenuBarIcon(symbol: "hammer", tint: nil),
      .setMenuBarIcon(symbol: "hammer.fill", tint: "red"),
      .removeMenuBarIcon,
      .setMenuBarMenu(
        layout: #"[{"title":"Build","value":"Failing"},"separator",{"action":"rerun"}]"#),
      .unzoomPane(pane: pane),
      .listPanes(window: "w:0"),
      .listPanes(window: "w:" + String(repeating: "f", count: 32)),
      .find(ScriptFindQuery(subject: .tabs)),
      .find(
        ScriptFindQuery(
          subject: .panes, applet: "browser", owner: .otherProgram, title: "docs", order: .nearest)),
      .find(ScriptFindQuery(subject: .tabs, owner: .caller, order: .last)),
      .find(ScriptFindQuery(subject: .panes, owner: .user)),
      .openPane(kind: "terminal", beside: pane, axis: nil, directory: nil, access: .disconnected),
      .openPane(
        kind: "data-viewer", beside: tab, axis: .row, directory: "/synthetic/dir",
        access: .remoteControlled),
      .openPane(
        kind: "browser", beside: nearest, axis: .column, directory: nil, access: .disconnected),
      .openPane(
        kind: "terminal", beside: .ownWindow, axis: nil, directory: nil,
        access: .remoteControlled),
      .openTab(pane: .ownWindow, directory: nil),
      .openTab(pane: pane, directory: nil),
      .openTab(pane: tab, directory: "/synthetic/tab"),
      .openTab(pane: nearest, directory: nil),
      .openFile(path: "/synthetic/notes.txt", pane: nil),
      .openFile(path: "/synthetic/project", pane: pane),
      .openFile(
        path: "/" + String(repeating: "a", count: ScriptProtocol.maxDirectoryBytes - 1), pane: nil),
      .send(pane: pane, name: "report.csv", content: Data("a,b\n1,2\n".utf8)),
      .send(pane: tab, name: "empty.txt", content: Data()),
      .send(pane: nearest, name: "near.csv", content: Data("a\n".utf8)),
      .sendCommand(
        pane: pane, appletType: "fixture-slides",
        schemaVersion: ScriptSchemaVersion(major: 1, minor: 0),
        command: "show-slide",
        arguments: #"{"index":2}"#),
      .sendCommand(
        pane: nearest, appletType: "fixture-chart",
        schemaVersion: ScriptSchemaVersion(
          major: UInt32(Int32.max), minor: UInt32(Int32.max)),
        command: "set-series", arguments: "{}"),
      .sendCommand(
        pane: pane, appletType: "fixture-notes",
        schemaVersion: ScriptSchemaVersion(major: 1, minor: 7),
        command: "clear", arguments: "{}"),
      .requestLayout(
        pane: pane,
        layout: #"{"split":"row","children":[{"pane-id":"p:3"},{"open":"fixture-notes"}]}"#),
      .requestLayout(pane: nearest, layout: "{}"),
      .readClipboard,
      .writeClipboard(text: ""),
      .writeClipboard(text: String(repeating: "x", count: ScriptProtocol.maxClipboardBytes)),
      .openForm(spec: #"{"items":[{"id":"a","text":"A?","type":"boolean"}]}"#),
      .openForm(spec: String(repeating: " ", count: ScriptProtocol.maxFormBytes)),
      .waitForm(form: 1),
      .waitForm(form: top),
      .discardForm(form: 0),
      .discardForm(form: top),
      .capture(of: .tab, place: tab),
      .capture(of: .pane, place: pane),
      .capture(of: .fullPage, place: nearest),
      .readCapture(handle: "h1", offset: 0),
      .readCapture(handle: String(repeating: "h", count: ScriptCall.maxHandleBytes), offset: top),
      .discardCapture(handle: "h7"),
      .readCommandEvents(cursor: nil, timeoutMilliseconds: 0),
      .readCommandEvents(cursor: 0, timeoutMilliseconds: 1),
      .readCommandEvents(cursor: top, timeoutMilliseconds: ScriptCall.maxCommandEventWait),
      .cancelCommandEvents,
    ]
  }()

  private func roundTrip(_ message: ScriptHelperMessage) throws -> ScriptHelperMessage {
    let frame = message.frame()
    let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    XCTAssertEqual(frame.count, FrameHeader.size + length)

    return try ScriptHelperMessage.decode(type: type, body: frame.dropFirst(FrameHeader.size))
  }

  private func roundTrip(_ message: ScriptAppMessage) throws -> ScriptAppMessage {
    let frame = message.frame()
    let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    XCTAssertEqual(frame.count, FrameHeader.size + length)

    return try ScriptAppMessage.decode(type: type, body: frame.dropFirst(FrameHeader.size))
  }

  /// Catches a field that is encoded but decoded into a different value.
  func testEveryHelperMessageRoundTrips() throws {
    var messages: [ScriptHelperMessage] = [
      .hello(version: ScriptProtocol.version),
      .begin(name: "tidy-up.janet"),
      .begin(name: ""),
      .attach(token: Data((0..<UInt8(ScriptProtocol.tokenBytes)).map { $0 })),
      .replLine("(+ 1 2)"),
      .replLine(""),
      .replEvaluating(true),
      .replEvaluating(false),
      .pong(0),
      .pong(UInt32.max),
      .memoryLimit,
      .controllerBegin(ControllerBegin(entry: .janet, descriptorBytes: 812, countsBytes: 60)),
      .controllerBegin(
        ControllerBegin(
          entry: .native, capabilities: ["fs-read", "net-connect"], descriptorBytes: 64 * 1024,
          signatureBytes: ScriptProtocol.maxSignatureBytes, countsBytes: 64 * 1024)),
      .controllerBegin(
        ControllerBegin(
          entry: .janet, descriptorBytes: 1, signatureBytes: 0, countsBytes: 1)),
      .fileBegin(FileBegin(path: "/Users/synthetic/tidy.janet", name: "tidy.janet", byteCount: 1)),
      .fileBegin(
        FileBegin(
          path: "/tmp/caf\u{00E9}.janet", name: "caf\u{00E9}.janet", byteCount: 32 * 1024 * 1024,
          signature: Data(repeating: 0x7B, count: ScriptProtocol.maxSignatureBytes),
          capabilities: ["fs-read", "net-connect"])),
      .fileBegin(
        FileBegin(path: "/tmp/signed.janet", name: "signed.janet", byteCount: 9, signature: Data())),
      .chunk(Data([0])),
      .chunk(Data(repeating: 0xC3, count: ScriptProtocol.maxChunkBytes)),
      .fileDeclaration(#"{"permissions":[{"kind":"pane-control"}]}"#, inputFolder: nil),
      .fileDeclaration(
        #"{"permissions":[{"kind":"input-file"}]}"#,
        inputFolder: SentInputFolder(
          written: "/Users/synthetic/shown", canonical: "/private/synthetic/talks")),
      .fileDeclaration("", inputFolder: nil),
      .undeclaredBegin(UndeclaredBegin(name: "tidy.janet")),
      .undeclaredBegin(
        UndeclaredBegin(name: "caf\u{00E9}.janet", capabilities: ["fs-read", "net-connect"])),
      .openBegin(OpenBegin(paths: ["/Users/synthetic/notes.md"])),
      .openBegin(OpenBegin(paths: ["/tmp/caf\u{00E9}", "/a b/c", "/"])),
      .questionBegin,
    ]

    for level in ScriptStatusLevel.allCases {
      messages.append(.request(id: 41, call: .postStatus(level: level, text: "synthetic text")))
    }

    messages += Self.calls.map { .request(id: 7, call: $0) }

    for message in messages {
      XCTAssertEqual(try roundTrip(message), message)
    }
  }

  /// Catches a reply whose request ID, failure kind, or payload is lost on the wire.
  func testEveryAppMessageRoundTrips() throws {
    let messages: [ScriptAppMessage] = [
      .hello(version: ScriptProtocol.version),
      .reply(id: 41, result: .ok(Data())),
      .reply(id: 42, result: .ok(Data([1, 2, 3]))),
      .reply(id: 43, result: .failure(.badArgument, "the level is not known")),
      .reply(id: 44, result: .failure(.refused, "no window")),
      .reply(id: 45, result: .failure(.failed, "")),
      .reply(id: 46, result: .failure(.notFound, "the pane is not open in that window")),
      .attachRefused("synthetic refusal"),
      .history(lines: [], final: true),
      .history(lines: ["(+ 1 2)", "(def x 1)"], final: false),
      .ping(0),
      .ping(UInt32.max),
      .stop,
      .controllerAdmitted(
        snapshot: "/tmp/run.synthetic", version: Data(repeating: 0xA5, count: 32)),
      .controllerAdmitted(snapshot: nil, version: Data(repeating: 0x5A, count: 32)),
      .controllerRefused("synthetic refusal"),
      .controllerReviewing("synthetic review notice"),
      .fileRunAdmitted,
      .undeclaredAdmitted,
      .openDone,
      .openRateLimited("synthetic rate limit"),
      .questionOnlyAdmitted,
      .reply(id: 47, result: .failure(.ended, "the form ended")),
    ]

    for message in messages {
      XCTAssertEqual(try roundTrip(message), message)
    }
  }

  /// Catches a program built before the reset that the version 0 side accepts. Versions 1 through
  /// 14 counted breaking revisions made before any program outside the project relied on them.
  /// Each side refuses all of them at the hello, before any call or admission, and the version
  /// the hello carries keeps its one field.
  func testEveryVersionBeforeTheResetIsRefusedAtTheHello() {
    XCTAssertEqual(ScriptProtocol.version, 0)

    for other: UInt16 in 1...14 {
      XCTAssertThrowsError(try ScriptHelperMessage.validateHello(.hello(version: other)))
      XCTAssertThrowsError(try ScriptAppMessage.validateHello(.hello(version: other)))
    }

    XCTAssertNoThrow(
      try ScriptHelperMessage.validateHello(.hello(version: ScriptProtocol.version)))
    XCTAssertNoThrow(try ScriptAppMessage.validateHello(.hello(version: ScriptProtocol.version)))
  }

  /// Catches a form spec that is cut to fit, which would hand the app a different form than the
  /// script wrote. A spec past the bound, or one shorter than it declares, is refused whole. A spec
  /// at the bound is read exactly.
  func testAFormSpecIsRefusedWholeAndNeverCut() throws {
    func body(declared: Int, actual: Int) -> Data {
      var body = ByteWriter()

      body.put(UInt16(11))
      body.put(UInt32(declared))
      body.put(raw: Data(repeating: 0x20, count: actual))

      return body.bytes
    }

    let limit = ScriptProtocol.maxFormBytes
    var over = ByteReader(body(declared: limit + 1, actual: limit + 1))
    var short = ByteReader(body(declared: 10, actual: 9))
    var exact = ByteReader(body(declared: limit, actual: limit))

    XCTAssertThrowsError(try ScriptCall.decode(from: &over))
    XCTAssertThrowsError(try ScriptCall.decode(from: &short))

    guard case .openForm(let spec) = try ScriptCall.decode(from: &exact) else {
      return XCTFail("a spec at the bound was not read")
    }

    XCTAssertEqual(spec.utf8.count, limit)
  }

  /// Catches a form handle that is read short or with bytes left over, which would name another
  /// form than the script meant.
  func testAFormHandleIsReadExactly() {
    for code: UInt16 in [12, 13] {
      var writer = ByteWriter()

      writer.put(code)
      writer.put(id: 5)

      var whole = ByteReader(writer.bytes)

      XCTAssertNoThrow(try ScriptCall.decode(from: &whole))

      var shortWriter = ByteWriter()

      shortWriter.put(code)
      shortWriter.put(UInt32(5))

      var cut = ByteReader(shortWriter.bytes)

      XCTAssertThrowsError(try ScriptCall.decode(from: &cut))
    }
  }

  /// Catches an open begin that changes what the user named. A list or a path that does not fit is
  /// refused whole, and never cut or trimmed to fit, since a shorter list opens different files and
  /// a cut path names another file. A raw peer can skip the command's own checks, so the reader
  /// holds the same ones.
  func testAnOpenBeginIsRefusedWholeAndNeverCut() throws {
    func decode(paths: [String]) throws -> ScriptHelperMessage {
      let frame = ScriptHelperMessage.openBegin(OpenBegin(paths: paths)).frame()
      let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

      return try ScriptHelperMessage.decode(
        type: type, body: frame.dropFirst(FrameHeader.size).prefix(length))
    }

    let atTheLimit = (0..<OpenBegin.maxPaths).map { "/synthetic/\($0)" }

    XCTAssertEqual(try decode(paths: atTheLimit), .openBegin(OpenBegin(paths: atTheLimit)))

    let refused: [(String, [String])] = [
      ("an empty list", []),
      ("one path too many", atTheLimit + ["/one/more"]),
      ("a relative path", ["/ok", "relative/path"]),
      ("an empty path", ["/ok", ""]),
      ("a NUL byte", ["/ok\0/bad"]),
      (
        "a path past the path limit",
        ["/" + String(repeating: "a", count: ScriptProtocol.maxDirectoryBytes)]
      ),
      (
        "too many bytes together",
        (0..<60).map { "/" + String(repeating: "b", count: 999) + "\($0)" }
      ),
    ]

    for (name, paths) in refused {
      XCTAssertThrowsError(try decode(paths: paths), name)
      XCTAssertNotNil(OpenBegin.problem(with: paths), name)
    }

    XCTAssertNil(OpenBegin.problem(with: atTheLimit))

    var trailing = ByteWriter()

    trailing.put(UInt16(1))
    trailing.put(UInt16(2))
    trailing.put(raw: Data("/a".utf8))
    trailing.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 14, body: trailing.bytes))
  }

  /// Catches a hello that accepts another version, in either direction. The refusal names both
  /// versions so the message to the user can be exact.
  func testAMismatchedHelloIsRefusedByVersion() {
    XCTAssertThrowsError(
      try ScriptHelperMessage.validateHello(.hello(version: ScriptProtocol.version + 1))
    ) { error in
      XCTAssertEqual(
        error as? WireError,
        .versionMismatch(found: ScriptProtocol.version + 1, expected: ScriptProtocol.version))
    }

    XCTAssertThrowsError(
      try ScriptAppMessage.validateHello(.hello(version: ScriptProtocol.version &+ 2))
    ) { error in
      XCTAssertEqual(
        error as? WireError,
        .versionMismatch(found: ScriptProtocol.version &+ 2, expected: ScriptProtocol.version))
    }

    XCTAssertNoThrow(try ScriptHelperMessage.validateHello(.hello(version: ScriptProtocol.version)))
    XCTAssertNoThrow(try ScriptAppMessage.validateHello(.hello(version: ScriptProtocol.version)))
  }

  /// Catches a connection that starts with anything but a hello and still passes validation.
  func testAFirstMessageThatIsNotAHelloIsRefused() {
    XCTAssertThrowsError(try ScriptHelperMessage.validateHello(.begin(name: "x")))
    XCTAssertThrowsError(
      try ScriptHelperMessage.validateHello(
        .request(id: 1, call: .postStatus(level: .info, text: "x"))))
    XCTAssertThrowsError(
      try ScriptAppMessage.validateHello(.reply(id: 1, result: .ok(Data()))))
  }

  /// Catches a writer that emits a field the reader refuses. The writer cuts text at a character
  /// boundary, so a long message degrades instead of killing the connection.
  func testLongStatusTextIsCutAtACharacterBoundary() throws {
    let text = String(repeating: "\u{00E9}", count: ScriptProtocol.maxStatusBytes)
    let decoded = try roundTrip(.request(id: 1, call: .postStatus(level: .info, text: text)))

    guard case .request(_, .postStatus(_, let carried)) = decoded else {
      return XCTFail("the request did not decode as a status post")
    }

    XCTAssertEqual(carried.utf8.count, ScriptProtocol.maxStatusBytes)
    XCTAssertTrue(text.hasPrefix(carried))
  }

  /// Catches a reader that allocates for a string longer than the limit the sender may write.
  func testAStringPastItsLimitIsRefused() {
    var body = ByteWriter()
    body.put(UInt32(1))
    body.put(UInt16(1))
    body.put(UInt8(0))
    body.put(UInt16(ScriptProtocol.maxStatusBytes + 1))
    body.put(raw: Data(repeating: 0x61, count: ScriptProtocol.maxStatusBytes + 1))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: body.bytes)) { error in
      XCTAssertEqual(
        error as? WireError,
        .tooLong(
          declared: ScriptProtocol.maxStatusBytes + 1, limit: ScriptProtocol.maxStatusBytes))
    }
  }

  /// Catches a reader that guesses at a call, a level, or a failure kind it does not know, or
  /// that accepts bytes after a message.
  func testUnknownValuesAndTrailingBytesAreRefused() {
    var unknownCall = ByteWriter()
    unknownCall.put(UInt32(1))
    unknownCall.put(UInt16(999))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: unknownCall.bytes))

    var unknownLevel = ByteWriter()
    unknownLevel.put(UInt32(1))
    unknownLevel.put(UInt16(1))
    unknownLevel.put(UInt8(9))
    unknownLevel.put(string: "x", limit: 16)

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: unknownLevel.bytes))

    var unknownKind = ByteWriter()
    unknownKind.put(UInt32(1))
    unknownKind.put(UInt8(77))
    unknownKind.put(string: "x", limit: 16)

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 2, body: unknownKind.bytes))

    var trailing = ByteWriter()
    trailing.put(UInt16(1))
    trailing.put(UInt8(0xFF))

    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: 1, body: trailing.bytes), .hello(version: 1),
      "a hello of another version is read for its version alone")

    var current = ByteWriter()
    current.put(ScriptProtocol.version)
    current.put(UInt8(0xFF))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 1, body: current.bytes)) { error in
      guard case WireError.notRecognized(let text) = error else { return XCTFail("\(error)") }

      XCTAssertTrue(text.contains("hello"), text)
    }

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 99, body: Data())) { error in
      guard case WireError.notRecognized(let text) = error else { return XCTFail("\(error)") }

      XCTAssertTrue(text.contains("tag 99"), text)
    }

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 99, body: Data())) { error in
      guard case WireError.notRecognized(let text) = error else { return XCTFail("\(error)") }

      XCTAssertTrue(text.contains("tag 99"), text)
    }
  }

  /// Catches a path in `/` that starts with a combining mark refused as not absolute.
  func testAMarkedNameInTheRootCanBeSentToOpen() {
    XCTAssertNil(OpenBegin.problem(with: ["/\u{301}x"]))
  }
}

extension ScriptCodecTests {
  /// Catches a send that rides in an ordinary frame, which would cap content at the small limit
  /// every other call has, or an ordinary call that rides in the large frame, which would let any
  /// call make the reader allocate a megabyte.
  func testOnlyASendHasTheLargeFrame() throws {
    let pane = ScriptTarget.place("p:2")
    let send = ScriptHelperMessage.request(
      id: 1, call: .send(pane: pane, name: "a.txt", content: Data("x".utf8)))
    let other = ScriptHelperMessage.request(id: 1, call: .listWindows)

    XCTAssertEqual(send.wireType, ScriptHelperMessage.sendType)
    XCTAssertEqual(other.wireType, 3)

    XCTAssertGreaterThan(
      ScriptHelperMessage.bodyLimit(type: ScriptHelperMessage.sendType),
      ScriptProtocol.maxSendBytes)
    XCTAssertEqual(ScriptHelperMessage.bodyLimit(type: 3), ScriptProtocol.maxControlBody)

    let sendFrame = send.frame()
    let otherFrame = other.frame()

    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 3, body: sendFrame.dropFirst(FrameHeader.size)))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(
        type: ScriptHelperMessage.sendType, body: otherFrame.dropFirst(FrameHeader.size)))
  }

  /// Catches content past the limit that the decoder still carries, and the largest content that
  /// it refuses.
  func testSentContentIsHeldToItsLimit() throws {
    let pane = ScriptTarget.place("p:2")
    let largest = Data(repeating: 0x61, count: ScriptProtocol.maxSendBytes)

    let message = ScriptHelperMessage.request(
      id: 1, call: .send(pane: pane, name: "a.bin", content: largest))
    let frame = message.frame()
    let (type, length) = try FrameHeader.parse(frame.prefix(FrameHeader.size))

    XCTAssertLessThanOrEqual(length, ScriptHelperMessage.bodyLimit(type: type))
    XCTAssertEqual(
      try ScriptHelperMessage.decode(type: type, body: frame.dropFirst(FrameHeader.size)), message)

    let tooMuch = ScriptHelperMessage.request(
      id: 1,
      call: .send(
        pane: pane, name: "a.bin", content: Data(repeating: 0x61, count: largest.count + 1))
    ).frame()

    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(
        type: ScriptHelperMessage.sendType, body: tooMuch.dropFirst(FrameHeader.size))
    ) { error in
      XCTAssertEqual(
        error as? WireError,
        .tooLong(declared: largest.count + 1, limit: ScriptProtocol.maxSendBytes))
    }
  }

  /// Catches an ID above 2^53 - 1 that reaches the app, where it would name a pane by rounding.
  /// The helper checks the same limit, but the app does not trust it.
  func testAnIDTooLargeForAJanetNumberIsRefused() {
    for id in [ScriptProtocol.maxID + 1, UInt64.max] {
      var body = ByteWriter()
      body.put(UInt32(1))
      body.put(UInt16(12))
      body.put(id: id)

      XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: body.bytes), "\(id)") {
        XCTAssertEqual(
          $0 as? WireError, .badValue("an ID is too large for a script number"))
      }
    }
  }

  /// Catches a reader that guesses at a split axis, a tab flag, a target form, or a pane access it
  /// does not know.
  func testUnknownAxisAndFlagsAreRefused() {
    var axis = ByteWriter()
    axis.put(UInt32(1))
    axis.put(UInt16(4))
    axis.put(string: "terminal", limit: 32)
    axis.put(target: .place("p:2"))
    axis.put(UInt8(3))
    axis.put(UInt8(0))
    axis.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: axis.bytes)) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(text.contains("split axis 3"), text)
    }

    for (tag, name) in [(UInt8(0), "pane reference"), (UInt8(1), "nearest pane")] {
      var retired = ByteWriter()
      retired.put(UInt32(1))
      retired.put(UInt16(5))
      retired.put(tag)
      retired.put(id: 1)
      retired.put(id: 2)
      retired.put(UInt8(0))
      retired.put(UInt8(0))

      XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: retired.bytes)) {
        guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

        XCTAssertTrue(text.contains("retired"), text)
        XCTAssertTrue(text.contains(name), text)
      }
    }

    var form = ByteWriter()
    form.put(UInt32(1))
    form.put(UInt16(5))
    form.put(UInt8(9))
    form.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: form.bytes)) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(text.contains("target form 9"), text)
    }

    var access = ByteWriter()
    access.put(UInt32(1))
    access.put(UInt16(4))
    access.put(string: "terminal", limit: 32)
    access.put(target: .ownTab)
    access.put(UInt8(0))
    access.put(UInt8(0))
    access.put(UInt8(2))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: access.bytes)) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(text.contains("pane access 2"), text)
    }
  }

  /// Catches a file open whose pane flag, pane form, or end is read loosely. A flag other than 0 or
  /// 1, a retired target form, and bytes after the last field are refused by name. A build that
  /// does not know the call refuses its tag by name too, and no build retired the tag.
  func testAFileOpenIsReadExactly() {
    func body(flag: UInt8, target: (inout ByteWriter) -> Void = { _ in }, extra: [UInt8] = [])
      -> Data
    {
      var writer = ByteWriter()
      writer.put(UInt32(1))
      writer.put(UInt16(28))
      writer.put(string: "/synthetic/a.txt", limit: ScriptProtocol.maxDirectoryBytes)
      writer.put(flag)
      target(&writer)

      for byte in extra { writer.put(byte) }

      return writer.bytes
    }

    func assertRefused(_ data: Data, naming needle: String, line: UInt = #line) {
      XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 3, body: data), line: line) {
        guard case WireError.notRecognized(let text) = $0 else {
          return XCTFail("\($0)", line: line)
        }

        XCTAssertTrue(text.contains(needle), text, line: line)
      }
    }

    assertRefused(body(flag: 2), naming: "pane flag 2")
    assertRefused(
      body(
        flag: 1,
        target: {
          $0.put(UInt8(1))
          $0.put(id: 1)
          $0.put(id: 2)
        }),
      naming: "nearest pane")
    assertRefused(body(flag: 0, extra: [0]), naming: "bytes after its last field")

    XCTAssertFalse(ScriptRetiredNames.current.calls.contains { $0.tag == 28 })

    let older = ScriptRetiredNames().refusal(callTag: 28)

    guard case WireError.notRecognized(let text) = older else { return XCTFail("\(older)") }

    XCTAssertTrue(text.contains("tag 28"), text)
    XCTAssertTrue(text.contains(ScriptRetiredNames.advice), text)
  }

  /// Catches a reply value that does not survive the bytes the shim reads, including the largest
  /// ID, and nesting that a record of records of arrays needs.
  func testValuesRoundTrip() throws {
    let values: [ScriptValue] = [
      .null,
      .bool(true),
      .bool(false),
      .integer(0),
      .integer(ScriptProtocol.maxID),
      .number(-1.5),
      .number(0.1),
      .number(-Double.greatestFiniteMagnitude),
      .string(""),
      .string("caf\u{00E9} \u{1F600}"),
      .array([]),
      .array([.integer(1), .string("two"), .null]),
      .record([:]),
      .record([
        "window": .integer(9),
        "tabs": .array([.record(["tab": .integer(1), "selected": .bool(true)])]),
      ]),
    ]

    for value in values {
      XCTAssertEqual(try ScriptValue.decode(try value.encoded()), value)
    }
  }

  /// Catches a byte value that does not survive the wire, or one that is cut as a string would be. A
  /// chunk taken at a byte offset can start or end inside a UTF-8 sequence, so every byte value must
  /// travel as it is.
  func testBytesTravelWholeIncludingBytesThatAreNotUTF8() throws {
    let all = Data((0...255).map { UInt8($0) })
    let split = Data("\u{00E9}".utf8).prefix(1)

    for data in [Data(), all, split, Data(repeating: 0xFF, count: ScriptValue.maxByteStringBytes)] {
      let value = ScriptValue.record(["data": .bytes(data), "offset": .integer(7)])

      XCTAssertEqual(try ScriptValue.decode(try value.encoded()), value)
    }
  }

  /// Catches a byte value past its bound that is sent or read. A reply is better refused than cut.
  func testBytesPastTheBoundAreRefusedInBothDirections() throws {
    let long = Data(count: ScriptValue.maxByteStringBytes + 1)

    XCTAssertThrowsError(try ScriptValue.bytes(long).encoded())

    var wire = Data([8])

    for shift in stride(from: 24, through: 0, by: -8) {
      wire.append(UInt8((long.count >> shift) & 0xFF))
    }

    wire.append(long)

    XCTAssertThrowsError(try ScriptValue.decode(wire))
    XCTAssertThrowsError(try ScriptValue.decode(Data([8, 0, 0, 0, 5, 1, 2])))
  }

  /// Catches a find with an empty title, which would match nothing and read as a filter. The shim
  /// refuses it, and the app does not trust the shim, so the decoder refuses it too.
  func testAFindWithAnEmptyTitleIsRefusedWhenDecoded() throws {
    var writer = ByteWriter()

    writer.put(UInt16(15))
    writer.put(UInt8(1))
    writer.put(UInt8(0))
    writer.put(UInt8(0))
    writer.put(UInt8(1))
    writer.put(string: "", limit: ScriptProtocol.maxFindTitleBytes)
    writer.put(UInt8(1))

    var reader = ByteReader(writer.bytes)

    XCTAssertThrowsError(try ScriptCall.decode(from: &reader)) {
      guard case WireError.badValue(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(text.contains("title"), text)
    }
  }

  /// Catches a send-command whose arguments pass the bound, or whose schema major or minor is
  /// past the largest a script can name, being read as a call.
  func testSendCommandBoundsAreRefusedWhenDecoded() throws {
    func command(major: UInt32, minor: UInt32) -> ByteReader {
      var writer = ByteWriter()

      writer.put(UInt16(7))
      writer.put(target: .ownTab)
      writer.put(string: "fixture-slides", limit: ScriptProtocol.maxKindBytes)
      writer.put(major)
      writer.put(minor)
      writer.put(string: "status", limit: ScriptProtocol.maxCommandNameBytes)
      writer.put(UInt32(2))
      writer.put(raw: Data("{}".utf8))

      return ByteReader(writer.bytes)
    }

    var fine = command(
      major: ScriptProtocol.maxSchemaVersion, minor: ScriptProtocol.maxSchemaVersion)

    XCTAssertNoThrow(try ScriptCall.decode(from: &fine))

    var bigMajor = command(major: ScriptProtocol.maxSchemaVersion + 1, minor: 0)
    var bigMinor = command(major: 1, minor: ScriptProtocol.maxSchemaVersion + 1)

    XCTAssertThrowsError(try ScriptCall.decode(from: &bigMajor))
    XCTAssertThrowsError(try ScriptCall.decode(from: &bigMinor))

    var body = ByteWriter()

    body.put(UInt16(7))
    body.put(target: .ownTab)
    body.put(string: "fixture-slides", limit: ScriptProtocol.maxKindBytes)
    body.put(UInt32(1))
    body.put(UInt32(0))
    body.put(string: "status", limit: ScriptProtocol.maxCommandNameBytes)
    body.put(UInt32(ScriptProtocol.maxCommandArgumentBytes + 1))
    body.put(raw: Data(repeating: 0x20, count: ScriptProtocol.maxCommandArgumentBytes + 1))

    var reader = ByteReader(body.bytes)

    XCTAssertThrowsError(try ScriptCall.decode(from: &reader))
  }

  /// Catches a layout past its bound, or one whose length runs past the body, being read as a
  /// call. A layout exactly at the bound is read.
  func testRequestLayoutBoundsAreRefusedWhenDecoded() throws {
    func body(declared: Int, actual: Int) -> Data {
      var body = ByteWriter()

      body.put(UInt16(8))
      body.put(target: .ownTab)
      body.put(UInt32(declared))
      body.put(raw: Data(repeating: 0x20, count: actual))

      return body.bytes
    }

    let limit = ScriptProtocol.maxLayoutBytes
    var over = ByteReader(body(declared: limit + 1, actual: limit + 1))
    var short = ByteReader(body(declared: 10, actual: 9))
    var exact = ByteReader(body(declared: limit, actual: limit))

    XCTAssertThrowsError(try ScriptCall.decode(from: &over))
    XCTAssertThrowsError(try ScriptCall.decode(from: &short))

    guard case .requestLayout(_, let layout) = try ScriptCall.decode(from: &exact) else {
      return XCTFail("a layout at the bound was not read")
    }

    XCTAssertEqual(layout.utf8.count, limit)
  }

  /// Catches a value the shim could not read being sent anyway: an integer a Janet number cannot
  /// hold, a key that is not a name, and nesting past the depth the shim allows.
  func testValuesThatCannotBeSentAreRefusedWhenEncoded() {
    XCTAssertThrowsError(try ScriptValue.integer(ScriptProtocol.maxID + 1).encoded())
    XCTAssertThrowsError(try ScriptValue.record(["two words": .null]).encoded())
    XCTAssertThrowsError(try ScriptValue.record(["": .null]).encoded())
    XCTAssertThrowsError(try ScriptValue.number(.infinity).encoded())
    XCTAssertThrowsError(try ScriptValue.number(.nan).encoded())

    var deep = ScriptValue.null

    for _ in 0...ScriptValue.maxDepth + 1 { deep = .array([deep]) }

    XCTAssertThrowsError(try deep.encoded())
  }

  /// Catches a string past its limit that is carried whole, or cut inside a character.
  func testALongValueStringIsCutAtACharacterBoundary() throws {
    let text = String(repeating: "\u{00E9}", count: ScriptValue.maxStringBytes)

    guard case .string(let carried) = try ScriptValue.decode(try ScriptValue.string(text).encoded())
    else { return XCTFail("the string did not decode as a string") }

    XCTAssertEqual(carried.utf8.count, ScriptValue.maxStringBytes)
    XCTAssertTrue(text.hasPrefix(carried))
  }

  /// Catches a value reader that accepts bytes the shim would have to guess at.
  func testMalformedValuesAreRefused() {
    let bad: [Data] = [
      Data(),
      Data([9]),
      Data([0, 0]),
      Data([3, 0, 0, 0]),
      Data([3, 0, 0x20, 0, 0, 0, 0, 0, 0]),
      Data([4, 0, 0, 0, 5, 0x61]),
      Data([4, 0, 0, 0, 1, 0xFF]),
      Data([5, 0, 2, 0]),
      Data([6, 0, 1, 1, 0x61]),
      Data([6, 0, 1, 0, 0]),
    ]

    for data in bad {
      XCTAssertThrowsError(try ScriptValue.decode(data), "\(Array(data))")
    }
  }
}

extension ScriptCodecTests {
  /// Catches a token of the wrong size being accepted, which would let a helper bind with less
  /// than the entropy the app issued.
  func testATokenOfTheWrongSizeIsRefused() {
    for size in [0, 1, ScriptProtocol.tokenBytes - 1, ScriptProtocol.tokenBytes + 1] {
      XCTAssertThrowsError(
        try ScriptHelperMessage.decode(type: 5, body: Data(repeating: 1, count: size)), "\(size)")
    }
  }

  /// Catches a REPL line past the editor's own limit, an evaluating flag that is not 0 or 1, and a
  /// history that declares more lines per message than the app sends or the helper reads.
  func testReplMessagesRefuseValuesPastTheirLimits() {
    var long = ByteWriter()
    long.put(UInt16(ScriptProtocol.maxReplLineBytes + 1))
    long.put(raw: Data(repeating: 0x61, count: ScriptProtocol.maxReplLineBytes + 1))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 6, body: long.bytes))
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 7, body: Data([2])))

    var many = ByteWriter()
    many.put(UInt8(1))
    many.put(UInt16(ScriptProtocol.historyLinesPerMessage + 1))

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 4, body: many.bytes))
    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 4, body: Data([2, 0, 0])))
  }

  /// Catches a writer whose history message passes the control frame, which the reader would
  /// refuse and so end the REPL before it started.
  func testAFullHistoryMessageFitsTheControlFrame() {
    let line = String(repeating: "x", count: ScriptProtocol.maxReplLineBytes)
    let message = ScriptAppMessage.history(
      lines: Array(repeating: line, count: ScriptProtocol.historyLinesPerMessage), final: true)

    XCTAssertLessThanOrEqual(
      message.frame().count - FrameHeader.size, ScriptProtocol.maxControlBody)
  }
}

extension ScriptCodecTests {
  /// Catches a liveness or stop message that tolerates a body of the wrong size, which a peer could
  /// use to smuggle bytes past the decoder. A ping holds exactly one nonce, a stop and a memory
  /// notice hold nothing, and a pong holds exactly one nonce.
  func testLivenessAndStopMessagesRefuseABodyOfTheWrongSize() {
    for size in [0, 1, 3, 5] {
      XCTAssertThrowsError(
        try ScriptAppMessage.decode(type: 5, body: Data(repeating: 1, count: size)), "ping \(size)")
      XCTAssertThrowsError(
        try ScriptHelperMessage.decode(type: 8, body: Data(repeating: 1, count: size)),
        "pong \(size)")
    }

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 6, body: Data([0])))
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 9, body: Data([0])))
  }

  /// Catches a kill margin that drifts from the cap it is a share of. The app kills a REPL helper
  /// at the cap plus a quarter, which is the 1.25 GiB the design names.
  func testTheKillMarginIsAQuarterOfTheCap() {
    XCTAssertEqual(ScriptProtocol.helperMemoryCap, 1 << 30)
    XCTAssertEqual(ScriptProtocol.helperMemoryCap + ScriptProtocol.footprintKillMargin, 5 << 28)
  }
}

extension ScriptCodecTests {
  /// Catches a declaration past its bound, or one whose length runs past the body, being read. A
  /// declaration exactly at the bound is read, and one that is not UTF-8 is refused.
  func testDeclarationBoundsAreRefusedWhenDecoded() throws {
    func body(declared: Int, actual: Int, byte: UInt8 = 0x20) -> Data {
      var body = ByteWriter()

      body.put(UInt32(declared))
      body.put(raw: Data(repeating: byte, count: actual))
      body.put(UInt8(0))

      return body.bytes
    }

    let limit = ScriptProtocol.maxDeclarationBytes

    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 23, body: body(declared: limit + 1, actual: limit + 1)))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 23, body: body(declared: 10, actual: 9)))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 23, body: body(declared: 2, actual: 2, byte: 0xFF)))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 23, body: body(declared: 2, actual: 3)))

    guard
      case .fileDeclaration(let text, _) = try ScriptHelperMessage.decode(
        type: 23, body: body(declared: limit, actual: limit))
    else { return XCTFail("a declaration at the bound was not read") }

    XCTAssertEqual(text.utf8.count, limit)
  }

  /// Catches a file begin whose capability count, path, name, or signature passes its bound, whose
  /// signature flag is unknown, or that carries trailing bytes, being read.
  func testFileBeginBoundsAreRefusedWhenDecoded() {
    func begin(
      path: String = "/tmp/a.janet", nameBytes: Int = 1,
      signature: (flag: UInt8, count: Int)? = nil,
      capabilities: UInt8 = 0, trailing: Bool = false
    ) -> Data {
      var body = ByteWriter()

      body.put(string: path, limit: ScriptProtocol.maxDirectoryBytes)
      body.put(UInt16(nameBytes))
      body.put(raw: Data(repeating: 0x61, count: nameBytes))
      body.put(UInt32(5))

      if let signature {
        body.put(signature.flag)

        if signature.flag == 1 {
          body.put(UInt16(signature.count))
          body.put(raw: Data(repeating: 0x7B, count: signature.count))
        }
      } else {
        body.put(UInt8(0))
      }

      body.put(capabilities)

      if trailing { body.put(UInt8(0)) }

      return body.bytes
    }

    XCTAssertNoThrow(try ScriptHelperMessage.decode(type: 19, body: begin()))
    XCTAssertNoThrow(
      try ScriptHelperMessage.decode(
        type: 19,
        body: begin(
          nameBytes: ScriptProtocol.maxFileNameBytes,
          signature: (1, ScriptProtocol.maxSignatureBytes))))

    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(
        type: 19, body: begin(capabilities: UInt8(ControllerBegin.maxCapabilities + 1))))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(
        type: 19, body: begin(nameBytes: ScriptProtocol.maxFileNameBytes + 1)))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(
        type: 19, body: begin(signature: (1, ScriptProtocol.maxSignatureBytes + 1))))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 19, body: begin(signature: (2, 0))))
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 19, body: begin(trailing: true)))

    var long = ByteWriter()

    long.put(UInt16(ScriptProtocol.maxDirectoryBytes + 1))
    long.put(raw: Data(repeating: 0x61, count: ScriptProtocol.maxDirectoryBytes + 1))
    long.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 19, body: long.bytes))
  }

  /// Catches a signature too long for its bound being cut by the encoder. A cut signature would
  /// still parse as shorter bytes, so the frame carries the true length and the reader refuses it.
  func testASignatureOverTheBoundIsNeverCutByTheEncoder() {
    let begin = FileBegin(
      path: "/tmp/a.janet", name: "a.janet", byteCount: 5,
      signature: Data(repeating: 0x7B, count: ScriptProtocol.maxSignatureBytes + 1))
    let frame = ScriptHelperMessage.fileBegin(begin).frame()

    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(type: 19, body: Data(frame.dropFirst(FrameHeader.size))))
  }

  /// Catches a chunk that is empty or past its bound being read. An empty chunk would let a peer
  /// hold a reader with frames that make no progress, and the bound is checked before the body is
  /// allocated.
  func testAChunkIsOneToItsBoundInBytes() {
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 20, body: Data()))
    XCTAssertThrowsError(
      try ScriptHelperMessage.decode(
        type: 20, body: Data(repeating: 1, count: ScriptProtocol.maxChunkBytes + 1)))
    XCTAssertEqual(ScriptHelperMessage.bodyLimit(type: 20), ScriptProtocol.maxChunkBytes)
    XCTAssertEqual(ScriptHelperMessage.bodyLimit(type: 19), ScriptProtocol.maxControlBody)
  }

  /// Catches an undeclared begin whose name or capabilities pass their bounds, or that carries
  /// trailing bytes, being read.
  func testUndeclaredBeginBoundsAreRefusedWhenDecoded() {
    var many = ByteWriter()

    many.put(string: "a.janet", limit: ScriptProtocol.maxNameBytes)
    many.put(UInt8(ControllerBegin.maxCapabilities + 1))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 13, body: many.bytes))

    var long = ByteWriter()

    long.put(UInt16(ScriptProtocol.maxNameBytes + 1))
    long.put(raw: Data(repeating: 0x61, count: ScriptProtocol.maxNameBytes + 1))
    long.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 13, body: long.bytes))

    var trailing = ByteWriter()

    trailing.put(string: "a.janet", limit: ScriptProtocol.maxNameBytes)
    trailing.put(UInt8(0))
    trailing.put(UInt8(0))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 13, body: trailing.bytes))

    var admitted = ByteWriter()

    admitted.put(UInt8(0))

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 11, body: admitted.bytes))
  }

  /// Catches an older command's file begin, which names a path for the app to read, being read
  /// under the new layout, and an older app's admission that names a copy being read by a newer
  /// command. Each tag is retired and named, so the user is told to rebuild or update.
  func testTheOldFileBeginAndAdmissionTagsAreRefusedByName() {
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 11, body: Data([0, 0, 0, 0]))) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(text.contains("file begin that names a path for the app to read"), text)
    }

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 10, body: Data())) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(text.contains("file admitted with a copy of the file"), text)
    }
  }

  /// Catches an older command's controller begin, which names a package path for the app to read,
  /// being read under the new layout, and an older app's admission that names a snapshot for every
  /// entry being read by a newer command. Each tag is retired and named, so the user is told to
  /// rebuild or update.
  func testTheOldControllerBeginAndAdmissionTagsAreRefusedByName() {
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 10, body: Data([1, 0, 0]))) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(
        text.contains("controller begin that names a package path for the app to read"), text)
    }

    XCTAssertThrowsError(try ScriptAppMessage.decode(type: 7, body: Data())) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(
        text.contains("controller admitted that names a snapshot for every entry"), text)
    }
  }

  /// Catches an old command's declaration, which carries no input folder field, being read under
  /// the new layout. Its tag is retired and named, so the user is told to rebuild or update.
  func testTheOldFileDeclarationTagIsRefusedByName() {
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 12, body: Data([0, 0, 0, 0]))) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(text.contains("file declaration with no input folder field"), text)
    }
  }

  /// Catches a folder cut to fit the frame, which would name another folder. When either path is
  /// past the bound, both are sent empty, so the app refuses them, and a flag byte that is not 0 or
  /// 1 is refused.
  func testAFolderThatDoesNotFitIsNeverCutAndABadFlagIsRefused() throws {
    let long = "/" + String(repeating: "a", count: ScriptProtocol.maxDirectoryBytes)

    for sent in [
      SentInputFolder(written: long, canonical: "/a"),
      SentInputFolder(written: "/a", canonical: long),
    ] {
      let frame = ScriptHelperMessage.fileDeclaration("{}", inputFolder: sent).frame()
      let body = frame.dropFirst(FrameHeader.size)

      guard
        case .fileDeclaration(_, let folder) = try ScriptHelperMessage.decode(
          type: 23, body: Data(body))
      else { return XCTFail("the frame was not read") }

      XCTAssertEqual(folder, SentInputFolder(written: "", canonical: ""))
    }

    var bad = ByteWriter()

    bad.put(UInt32(2))
    bad.put(raw: Data("{}".utf8))
    bad.put(UInt8(2))

    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 23, body: bad.bytes))
  }

  /// Catches a declaration that names one folder for the input file being read as one that names
  /// two. Its tag is retired and named.
  func testTheDeclarationWithNoWrittenFolderIsRefusedByName() {
    XCTAssertThrowsError(try ScriptHelperMessage.decode(type: 18, body: Data([0, 0, 0, 0]))) {
      guard case WireError.notRecognized(let text) = $0 else { return XCTFail("\($0)") }

      XCTAssertTrue(text.contains("file declaration with no written input folder"), text)
    }
  }
}
