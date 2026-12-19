import AppKit
import DirectoryTestSupport
import TerminalSurface
import XCTest

/// The environment one program in a terminal session saw, read from its own `env -0` dump.
public struct DumpedEnvironment {
  /// Each variable's value as the exact bytes the program held.
  public var bytes: [String: [UInt8]]

  /// Each variable's value as text. A byte that is not valid UTF-8 reads as U+FFFD.
  public var strings: [String: String] {
    bytes.mapValues { String(decoding: $0, as: UTF8.self) }
  }

  public subscript(name: String) -> String? { strings[name] }
}

/// Runs `/usr/bin/env -0` in a new session of `engine`, hosted in `window`, and returns what the
/// program saw. The program writes to a file in `directory` and renames it when done, so a partial
/// dump is never read.
///
/// The session ends with the program. `keep` gets it, so the caller can close it.
@MainActor
public func dumpChildEnvironment(
  of engine: any TerminalEngine, in directory: URL, window: NSWindow,
  launchEnvironment: [String: String] = [:], keep: (any TerminalSession) -> Void,
  wait: Duration = .seconds(10), file: StaticString = #filePath, line: UInt = #line
) async throws -> DumpedEnvironment {
  let name = "environment-\(UUID().uuidString)"
  let dump = directory.appending(path: name)
  let partial = directory.appending(path: "\(name).partial")

  let launch = TerminalLaunch.program(
    [
      "/bin/sh", "-c", "/usr/bin/env -0 > \"$0\" && /bin/mv \"$0\" \"$1\"", partial.path, dump.path,
    ],
    workingDirectory: .testing(directory.path), fallbackDirectory: .testing(directory.path),
    environment: launchEnvironment)

  let session = try engine.makeSession(
    launch: launch, clipboardPolicy: .interactive,
    area: TerminalArea(filling: window.contentView!))
  let (exited, signal) = AsyncStream<Void>.makeStream()
  session.onEvent = { event in
    if case .exited = event { signal.finish() }
  }
  keep(session)
  session.view.frame = window.contentView!.bounds
  window.contentView!.addSubview(session.view)

  let ended = await finishes(exited, by: .now + wait)
  guard ended, FileManager.default.fileExists(atPath: dump.path) else {
    XCTFail(
      "the program \(ended ? "exited" : "ran on") with no environment", file: file, line: line)
    throw CancellationError()
  }

  var bytes: [String: [UInt8]] = [:]
  for entry in try Data(contentsOf: dump).split(separator: 0) {
    guard let equals = entry.firstIndex(of: UInt8(ascii: "=")) else { continue }

    let key = String(decoding: entry[..<equals], as: UTF8.self)
    bytes[key] = Array(entry[entry.index(after: equals)...])
  }

  return DumpedEnvironment(bytes: bytes)
}

/// True when `stream` finishes by `deadline`. The deadline is a timer, the one wait that is not a
/// signal.
public func finishes(
  _ stream: AsyncStream<Void>, by deadline: ContinuousClock.Instant
) async -> Bool {
  await withTaskGroup(of: Bool.self) { group in
    group.addTask {
      for await _ in stream {}
      return !Task.isCancelled
    }
    group.addTask {
      try? await Task.sleep(until: deadline)
      return false
    }

    let first = await group.next() ?? false
    group.cancelAll()
    return first
  }
}
