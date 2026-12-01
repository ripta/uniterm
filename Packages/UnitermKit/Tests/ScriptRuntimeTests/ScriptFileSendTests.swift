import Darwin
import Foundation
import ScriptWire
import XCTest

@testable import ScriptRuntime

/// The command's send of a script file to an app that stops reading it.
final class ScriptFileSendTests: XCTestCase {
  /// Catches a stall limit that drops below the app's deadline for the largest allowed file, which
  /// would let the command give up before the app can refuse. The app's deadline is 5 seconds plus
  /// half a second for each of 32 MiB, from `ScriptListener.declarationTimeout(forBytes:)`. This
  /// module cannot see that function, so the figure is written out.
  func testTheStallLimitOutlastsTheAppsDeadlineForTheLargestFile() {
    XCTAssertGreaterThan(ScriptSession.fileSendStallLimit, 5 + 0.5 * 32)
  }

  /// Catches a command that hangs, or reports a broken pipe, when the app takes the begin and then
  /// neither reads nor closes. The send is bounded by a stall limit the test shortens. The command
  /// returns within a few limits, with text that says the app stopped reading, and it reads no
  /// refusal because the app sent none.
  func testAnAppThatStopsReadingWithoutClosingEndsTheSendWithItsOwnText() throws {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-\(UUID().uuidString.prefix(8)).sock").path
    let listening = socket(AF_UNIX, SOCK_STREAM, 0)

    XCTAssertGreaterThanOrEqual(listening, 0)

    var address = sockaddr_un()

    address.sun_family = sa_family_t(AF_UNIX)
    _ = withUnsafeMutablePointer(to: &address.sun_path) {
      $0.withMemoryRebound(to: CChar.self, capacity: 104) { strncpy($0, path, 103) }
    }

    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listening, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }

    XCTAssertEqual(bound, 0)
    XCTAssertEqual(listen(listening, 1), 0)

    let hold = DispatchSemaphore(value: 0)
    let server = Thread {
      let accepted = accept(listening, nil, nil)

      guard accepted >= 0 else { return }

      let peer = FramedSocket(descriptor: accepted)

      _ = try? peer.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))
      try? peer.send(ScriptAppMessage.hello(version: ScriptProtocol.version).frame())
      hold.wait()
      peer.shutdownAndClose()
    }

    server.start()

    defer {
      hold.signal()
      close(listening)
      unlink(path)
    }

    let bytes = Data(repeating: 0x23, count: 4 * 1024 * 1024)
    let begin = FileBegin(path: "/synthetic/a.janet", name: "a.janet", byteCount: bytes.count)
    let started = Date()

    XCTAssertThrowsError(
      try ScriptSession.openFile(path: path, begin: begin, bytes: bytes, stallLimit: 0.3)
    ) { error in
      guard case ScriptSessionError.failed(_, let text) = error else {
        return XCTFail("not the stopped-reading error: \(error)")
      }

      XCTAssertEqual(text, ScriptSession.appStoppedReadingText)
    }

    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "the send was not bounded")
  }
}
