import EasyListConversion
import Foundation
import XCTest

@testable import ListConverting
@testable import ListWire

/// Runs the helper's server on a socketpair in this process, the way the app's supervisor talks to
/// the real helper over the socket it hands over.
final class ListHelperServerTests: XCTestCase {
  private struct Session {
    let app: FramedSocket
    let thread: Thread

    func read() throws -> ListHelperMessage {
      let frame = try app.readFrame { ListHelperMessage.bodyLimit(type: $0) }

      return try ListHelperMessage.decode(type: frame.type, body: frame.body)
    }

    func send(_ message: ListAppMessage) throws { try app.send(message.frame()) }

    func finish() { app.shutdownAndClose() }
  }

  private func start() throws -> Session {
    let (app, helper) = try FramedSocket.pair()
    let server = ListHelperServer(socket: helper)
    let thread = Thread { _ = server.run() }

    thread.start()

    let session = Session(app: app, thread: thread)

    addTeardownBlock { app.shutdownAndClose() }

    return session
  }

  /// Reads until the reply for a request ends in `done` or `failure`.
  private func reply(_ session: Session) throws -> [ListHelperMessage] {
    var messages: [ListHelperMessage] = []

    while true {
      let message = try session.read()

      messages.append(message)

      switch message {
      case .done, .failure: return messages
      default: continue
      }
    }
  }

  func testTheServerSaysHelloFirstWithItsVersions() throws {
    let session = try start()

    XCTAssertEqual(
      try session.read(),
      .hello(version: ListProtocol.version, converter: ListProtocol.converterVersion))
  }

  func testAConversionAnswersWithTheReportThenTheLibrarysBytesThenDone() throws {
    let session = try start()
    let text = "[Adblock Plus 2.0]\n||ads.example^\n@@||ads.example/ok.js$script\n##.ad\n"

    _ = try session.read()
    try session.send(.convert(request: 5, text: Data(text.utf8)))

    let messages = try reply(session)
    let direct = EasyListConverter.convert(text: text, options: ConversionOptions())

    guard messages.count == 3, case .report(5, let summary) = messages[0],
      case .converted(5, let count, let json) = messages[1], messages[2] == .done(request: 5)
    else { return XCTFail("\(messages)") }

    XCTAssertEqual(json, Data(direct.output))
    XCTAssertEqual(Int(count), direct.ruleCount)
    XCTAssertEqual(summary.ruleCount, direct.ruleCount)
  }

  /// Catches a helper that sends rules for a list it should have refused.
  func testARejectedListSendsTheReportThenAFailureAndNoRules() throws {
    let session = try start()

    _ = try session.read()
    try session.send(
      .convert(request: 1, text: Data("||a.example^\n@@||a.example/x$newoption\n".utf8)))

    let messages = try reply(session)

    guard messages.count == 2, case .report(1, let summary) = messages[0],
      case .failure(1, .rejected, let text) = messages[1]
    else { return XCTFail("\(messages)") }

    XCTAssertEqual(summary.unboundedExceptions, 1)
    XCTAssertTrue(text.contains("cannot be bounded"), text)
  }

  func testATextThatIsNotUTF8IsRefusedAsUnreadable() throws {
    let session = try start()

    _ = try session.read()
    try session.send(.convert(request: 1, text: Data([0xFF, 0xFE, 0x41])))

    guard case .failure(1, .unreadable, _) = try session.read() else { return XCTFail() }
  }

  func testAPingIsAnsweredWhileTheHelperKeepsRunning() throws {
    let session = try start()

    _ = try session.read()
    try session.send(.ping(nonce: 42))

    XCTAssertEqual(try session.read(), .pong(nonce: 42))
  }

  func testAHelloOfAnotherVersionEndsTheServer() throws {
    let session = try start()

    _ = try session.read()
    try session.send(.hello(version: ListProtocol.version + 1, converter: 3))

    XCTAssertThrowsError(try session.read())
  }
}
