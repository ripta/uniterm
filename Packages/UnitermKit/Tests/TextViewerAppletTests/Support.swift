import AppKit
import AppletKit
import AppletTestSupport
import BrowserApplet
import Darwin
import DirectoryTestSupport
import DocumentTestSupport
import FileWatching
import HelperHost
import LookupWire
import SourceAccess
import SourceTestSupport
import XCTest

@testable import TextViewerApplet
@testable import TextViewerModel

extension OpenedDocumentFile {
  /// Opens a file from this Mac's disk for the helper, accepting only a regular file after symlinks
  /// are followed.
  static func open(path: String) -> Result<OpenedDocumentFile, SourceAccessError> {
    RegularFile.open(path: path).map {
      OpenedDocumentFile(owning: .passed($0.descriptor), path: path, size: $0.info.size)
    }
  }
}

final class Scratch {
  let url: URL

  init(_ test: XCTestCase) throws {
    url = try DocumentFixtures.makeFolder().resolvingSymlinksInPath()

    let folder = url
    test.addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
  }

  @discardableResult
  func write(_ name: String, _ data: Data) throws -> URL {
    try DocumentFixtures.write(data, named: name, in: url)
  }
}

@MainActor
enum Harness {
  /// Settings that point a pane at the unsandboxed helper SwiftPM builds beside the tests. The
  /// times are short so a limit is reached in a fraction of a second.
  ///
  /// Probes wait for the helper's first frame. A freshly started helper on a loaded machine can take
  /// longer than the short pong grace to send its hello, and the watchdog would then end it as
  /// unresponsive before any decode began. The helper sends its hello before it reads a request, so
  /// every fault a test injects still comes after probes start.
  static func settings(
    location: HelperLocation? = nil, limits: TextViewerLimits = .standard
  ) -> DocumentHelperSettings {
    var made = DocumentHelperSettings(
      location: location ?? HelperLocation(url: DocumentFixtures.packageHelper()),
      limits: limits, probeInterval: .milliseconds(40), pongGrace: .milliseconds(500))

    made.holdsProbesUntilFirstFrame = true

    return made
  }

  /// Settings for a script that stands in for a helper. The script waits `startDelay` seconds,
  /// writes `octal` to the socket, and then waits. A delay stands for a shell that is slow to start
  /// on a loaded machine.
  ///
  /// A script cannot answer a ping. Probes wait for its first frame, as `settings` makes them, so a
  /// slow shell is not ended as unresponsive before the frame under test arrives.
  static func standIn(
    writing octal: String, startDelay: Double = 0, in scratch: Scratch
  ) throws -> DocumentHelperSettings {
    let path = scratch.url.appendingPathComponent("fake-helper-\(UUID().uuidString)").path
    let script = "#!/bin/sh\nsleep \(startDelay)\nprintf '\(octal)' >&3\nexec /bin/sleep 30\n"

    try script.write(toFile: path, atomically: true, encoding: .utf8)
    chmod(path, 0o755)

    return settings(location: HelperLocation(url: URL(fileURLWithPath: path)))
  }

  /// A watch that never fires inside a test and never looks for a missing path, so a pane that a
  /// test leaves open cannot reload or poll after its folder is deleted. A test that needs the
  /// watch asks for `fastWatch`.
  static let silentWatch = WatchPolicy(
    settle: 600, ceiling: 600, retryInterval: 600, longestRetryInterval: 600)

  /// A watch whose windows are a fraction of a second.
  static let fastWatch = WatchPolicy(
    settle: 0.05, ceiling: 0.4, retryInterval: 0.05)

  static func applet(
    startDirectory: String? = nil, settings: DocumentHelperSettings = settings(),
    host: RecordingHost? = nil, watching: WatchPolicy = silentWatch,
    sources: SourceResolver = .testing()
  ) -> TextViewerApplet {
    let applet = TextViewerApplet(
      startDirectory: startDirectory, settings: settings, directories: DirectoryResolver.testing(),
      sources: sources)

    applet.watchPolicy = watching
    applet.host = host

    return applet
  }

  static func restored(
    _ description: TextViewerDescription, settings: DocumentHelperSettings = settings(),
    host: RecordingHost? = nil, watching: WatchPolicy = silentWatch
  ) throws -> TextViewerApplet {
    let applet = try TextViewerApplet(
      restoring: description.appletDescription(), settings: settings,
      directories: DirectoryResolver.testing(), sources: .testing())

    applet.watchPolicy = watching
    applet.host = host

    return applet
  }

  /// Rebuilds a pane from the description another pane described, undo-only part included.
  static func restoredDescription(
    _ description: AppletDescription, settings: DocumentHelperSettings = settings(),
    host: RecordingHost? = nil, watching: WatchPolicy = silentWatch
  ) throws -> TextViewerApplet {
    let applet = try TextViewerApplet(
      restoring: description, settings: settings, directories: DirectoryResolver.testing(),
      sources: .testing())

    applet.watchPolicy = watching
    applet.host = host

    return applet
  }

  /// Polls until `condition` holds or `seconds` pass. The helper is a real process, so a wait for
  /// its reply polls, since nothing else says when another process has answered.
  static func eventually(seconds: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)

    while ContinuousClock.now < deadline {
      if condition() { return true }

      try? await Task.sleep(for: .milliseconds(10))
    }

    return condition()
  }

  static func settled(_ applet: TextViewerApplet) async -> Bool {
    await eventually {
      switch applet.content.body {
      case .pdf, .text, .markdown: return true
      case .message(let text, _, _): return text != "Opening\u{2026}"
      }
    }
  }

  static func message(_ applet: TextViewerApplet) -> String? {
    if case .message(let text, _, _) = applet.content.body { return text }

    return nil
  }

  static func isAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0
  }
}
