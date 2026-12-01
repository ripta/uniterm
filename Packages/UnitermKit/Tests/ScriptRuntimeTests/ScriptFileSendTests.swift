import ControllerPackage
import ControllerTestSupport
import Darwin
import Foundation
import ScriptWire
import XCTest

@testable import ScriptRuntime

/// The command's send of a script file or a controller package to an app that stops reading it, or
/// that refuses it while it is still going.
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

  // MARK: Packages

  /// Catches a package stall limit that drops below the app's one deadline for the largest package,
  /// which would let the command give up before the app can refuse. The app's deadline is 5
  /// seconds plus half a second for each of 128 MiB, from
  /// `ScriptListener.declarationTimeout(forBytes:)`. This module cannot see that function, so the
  /// figure is written out.
  func testThePackageStallLimitOutlastsTheAppsDeadlineForTheLargestPackage() {
    XCTAssertGreaterThan(ScriptSession.packageSendStallLimit, 5 + 0.5 * 128)
  }

  /// A listening socket in a private path, and a thread that plays the app on its first
  /// connection. `play` gets the accepted socket after the app's hello was exchanged and the
  /// command's begin frame was read.
  private func serve(
    play: @escaping @Sendable (FramedSocket) -> Void
  ) -> (path: String, stop: () -> Void) {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-\(UUID().uuidString.prefix(8)).sock").path
    let listening = socket(AF_UNIX, SOCK_STREAM, 0)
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

    let server = Thread {
      let accepted = accept(listening, nil, nil)

      guard accepted >= 0 else { return }

      let peer = FramedSocket(descriptor: accepted)

      _ = try? peer.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))
      try? peer.send(ScriptAppMessage.hello(version: ScriptProtocol.version).frame())
      _ = try? peer.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))
      play(peer)
      peer.shutdownAndClose()
    }

    server.start()

    return (
      path,
      {
        close(listening)
        unlink(path)
      }
    )
  }

  private func package(bytes: Int = 4 * 1024 * 1024) throws -> PackageContents {
    var builder = ControllerPackageBuilder(files: [
      "main.janet": Data(repeating: 0x23, count: bytes)
    ])

    builder.permissions = []

    return try PackageSource.read(at: try builder.write().path)
  }

  /// Catches a command that reports a broken pipe, or a closed connection, when the app refused
  /// the package while it was still sending. The app writes its reason and closes without reading
  /// the rest, so the command reads the reason and throws it.
  func testAnAppThatRefusesWhileThePackageIsGoingIsReportedByItsOwnText() throws {
    let app = serve { peer in
      try? peer.send(ScriptAppMessage.controllerRefused("synthetic refusal").frame())
    }

    defer { app.stop() }

    let contents = try package()

    XCTAssertThrowsError(
      try ScriptSession.openController(
        path: app.path, begin: contents.begin(entry: .janet, capabilities: []),
        segments: contents.segments)
    ) { error in
      guard case ScriptSessionError.failed(.refused, let text) = error else {
        return XCTFail("not the app's refusal: \(error)")
      }

      XCTAssertEqual(text, "synthetic refusal")
    }
  }

  /// Catches a command that hangs, or reports a broken pipe, when the app takes the package's begin
  /// and then neither reads nor closes. The send is bounded by a stall limit the test shortens.
  func testAnAppThatStopsReadingAPackageEndsTheSendWithItsOwnText() throws {
    let hold = DispatchSemaphore(value: 0)
    let app = serve { _ in hold.wait() }

    defer {
      hold.signal()
      app.stop()
    }

    let contents = try package(bytes: 8 * 1024 * 1024)
    let started = Date()

    XCTAssertThrowsError(
      try ScriptSession.openController(
        path: app.path, begin: contents.begin(entry: .janet, capabilities: []),
        segments: contents.segments, stallLimit: 0.3)
    ) { error in
      guard case ScriptSessionError.failed(_, let text) = error else {
        return XCTFail("not the stopped-reading error: \(error)")
      }

      XCTAssertEqual(text, ScriptSession.appStoppedReadingPackageText)
    }

    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "the send was not bounded")
  }

  /// Catches a Janet run that goes ahead when the app admits another version than the descriptor
  /// the command sent. The command stops with a status of its own, and the entry never runs.
  func testAnAdmittedVersionThatIsNotTheDescriptorSentStopsTheRun() throws {
    let app = serve { peer in
      var timeout = timeval(tv_sec: 0, tv_usec: 500_000)

      _ = setsockopt(
        peer.rawDescriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout,
        socklen_t(MemoryLayout<timeval>.size))

      while (try? peer.readFrame(limit: ScriptHelperMessage.bodyLimit(type:))) != nil {}

      try? peer.send(
        ScriptAppMessage.controllerAdmitted(snapshot: nil, version: Data(count: 32)).frame())
    }

    defer { app.stop() }

    let package = try ControllerPackageBuilder(
      files: ["main.janet": Data("(print :ran)\n".utf8)]
    ).write()
    let status = ControllerCommands.runJanet(
      package: package.path, allowed: [], denied: 0, arguments: [],
      address: ScriptHelperMain.Address(path: app.path, isWellKnown: false), environment: [:])

    XCTAssertEqual(status, ScriptHelperMain.Exit.unavailable)
  }
}
