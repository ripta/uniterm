import AppKit
import DirectoryTestSupport
import FileCallProbe
import Theme
import XCTest

@testable import TerminalSurface

/// Shows that creating a surface makes no file-system call on the start directory from the main
/// thread. A start directory can sit on a mount that does not answer, and the main thread creates
/// every surface, so one such call freezes the app.
///
/// The probe rewrites the call stubs of the test bundle, which holds libghostty. It records each
/// call that names the start directory, with the thread it ran on. A call libghostty makes through
/// another image, or by a raw system call, is not seen. The Zig standard library goes through libc,
/// and `nm -u` on the library lists the calls the probe watches.
@MainActor
final class SurfaceCreationFileCallTests: XCTestCase {
  private var sandbox: URL!
  private var engine: GhosttyTerminalEngine!
  private var pasteboard: NSPasteboard!
  private var window: NSWindow!
  private var sessions: [any TerminalSession] = []
  private var savedEnvironment: [String: String?] = [:]

  override func setUp() async throws {
    continueAfterFailure = false
    _ = NSApplication.shared

    sandbox = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-filecalls-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: sandbox.appending(path: "home"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: sandbox.appending(path: "start"), withIntermediateDirectories: true)
    try Data().write(to: sandbox.appending(path: "home/.zshrc"))

    for name in ["SHELL", "ZDOTDIR", "SSH_AUTH_SOCK", "SSH_ASKPASS", "MAKEFLAGS"] {
      savedEnvironment[name] = getenv(name).map { String(cString: $0) }
    }

    setenv("SHELL", "/bin/zsh", 1)
    setenv("ZDOTDIR", sandbox.appending(path: "home").path, 1)
    setenv("SSH_AUTH_SOCK", "", 1)
    unsetenv("SSH_ASKPASS")

    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let resources = package.appending(path: "Frameworks/GhosttyResources/ghostty")
    let helper = package.deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Support/ghostty-bin", directoryHint: .isDirectory)

    pasteboard = NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))
    engine = try GhosttyTerminalEngine(
      configStore: TerminalConfigStore(directory: sandbox.appending(path: "config")),
      resourcesDirectory: resources, helperDirectory: helper, palette: .latte,
      pasteboard: pasteboard)

    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
  }

  override func tearDown() async throws {
    fcp_uninstall()

    for session in sessions { session.close() }

    sessions = []
    engine = nil
    pasteboard.releaseGlobally()
    window.close()
    try? FileManager.default.removeItem(at: sandbox)

    for (name, value) in savedEnvironment {
      if let value {
        setenv(name, value, 1)
      } else {
        unsetenv(name)
      }
    }
  }

  private func events() -> [fcp_event] {
    (0..<fcp_event_count()).compactMap { index in
      var event = fcp_event()
      return fcp_event_at(index, &event) ? event : nil
    }
  }

  private func name(of event: fcp_event) -> String {
    withUnsafeBytes(of: event.call) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }

  private func describe(_ list: [fcp_event]) -> String {
    list.map { event in
      let target = withUnsafeBytes(of: event.path) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }

      return "\(name(of: event)) \(target) main=\(event.on_main_thread)"
    }.joined(separator: "\n")
  }

  /// Catches surface creation that opens, stats, resolves, or lists the start directory on the main
  /// thread. Two checks keep the probe from passing blind. Calls the test makes itself on the
  /// main thread, an `openat`, a `chdir`, and a `readlink`, must be recorded as main-thread calls.
  /// And libghostty's own access check of the directory must show up, on a thread that is not the
  /// main thread, once the session starts.
  ///
  /// It proves only the calls the probe watches. It cannot prove that a mount that stops answering
  /// leaves the main thread free, since no such mount exists here.
  func testSurfaceCreationMakesNoCallOnTheStartDirectoryOnTheMainThread() async throws {
    let start = sandbox.appending(path: "start", directoryHint: .isDirectory)
    let marker = sandbox.lastPathComponent

    XCTAssertTrue(fcp_install(marker), "the probe rebound no call stub")
    XCTAssertGreaterThan(fcp_rebound_count(), 0)

    XCTAssertGreaterThanOrEqual(fcp_selftest_openat(start.path), 0)
    XCTAssertTrue(
      events().contains { $0.on_main_thread },
      "the probe missed a main-thread openat the test made itself")
    XCTAssertEqual(fcp_selftest_chdir_readlink(start.path), 0)

    let selfTest = events().filter(\.on_main_thread).map { name(of: $0) }
    XCTAssertTrue(selfTest.contains("chdir"), "the probe missed a main-thread chdir: \(selfTest)")
    XCTAssertTrue(
      selfTest.contains("readlink"), "the probe missed a main-thread readlink: \(selfTest)")
    fcp_reset()

    let launch = TerminalLaunch.program(
      ["/bin/sleep", "30"], workingDirectory: .testing(start.path),
      fallbackDirectory: .testing(sandbox.appending(path: "home").path))
    let session = try engine.makeSession(launch: launch, clipboardPolicy: .interactive)
    sessions.append(session)

    session.view.frame = window.contentView!.bounds
    window.contentView!.addSubview(session.view)

    let mainCalls = events().filter(\.on_main_thread)
    XCTAssertTrue(
      mainCalls.isEmpty,
      "surface creation touched the start directory on the main thread:\n\(describe(mainCalls))")

    let deadline = ContinuousClock.now + .seconds(20)

    while !events().contains(where: { !$0.on_main_thread }) {
      if ContinuousClock.now > deadline {
        XCTFail("libghostty's access check never showed up, so the probe may not see libghostty")
        return
      }

      try await Task.sleep(for: .milliseconds(25))
    }

    let later = events()
    XCTAssertTrue(
      later.filter(\.on_main_thread).isEmpty,
      "a call on the start directory ran on the main thread:\n\(describe(later))")
    XCTAssertTrue(
      later.contains { name(of: $0) == "faccessat" },
      "the IO thread's access check was not the call seen:\n\(describe(later))")
  }
}
