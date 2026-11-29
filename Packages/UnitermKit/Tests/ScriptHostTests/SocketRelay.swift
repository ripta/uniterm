import Darwin
import Foundation
import ProcessInspection
import ScriptTestSupport
import ScriptWire

@testable import ScriptHost

/// A perl process that holds a raw connection to the app and relays frames for the test. It can
/// fork and exit, leaving its child with the socket, which no Swift test can do without forking
/// the test process itself.
final class SocketRelay: @unchecked Sendable {
  private let process: HelperHandle
  private let input = Pipe()
  private let output = Pipe()
  private let lock = NSLock()
  private var buffered = ""
  private var lines: [String] = []
  private var taken = 0

  /// With `nested`, the relay connects from a grandchild of the process it starts, and that first
  /// process can stand for a session root.
  init(path: String, nested: Bool = false) throws {
    process = try HelperHandle.spawn(
      executable: URL(fileURLWithPath: "/usr/bin/perl"),
      arguments: [
        Bundle.module.resourceURL!.appendingPathComponent("Fixtures/socket-relay.pl").path, path,
      ] + (nested ? ["nested"] : []),
      environment: ProcessInfo.processInfo.environment,
      standardInput: .file(input.fileHandleForReading),
      standardOutput: .file(output.fileHandleForWriting), standardError: .null,
      deadlines: [HelperDeadline(after: .seconds(150), signal: SIGKILL)])

    try? input.fileHandleForReading.close()
    try? output.fileHandleForWriting.close()

    output.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let data = handle.availableData

      guard !data.isEmpty else {
        handle.readabilityHandler = nil

        return
      }

      self?.take(data)
    }
  }

  /// Ends the relay and any child it left. Closing its input ends the read loop of either one.
  func stop() {
    try? input.fileHandleForWriting.close()

    process.signal(SIGTERM)
  }

  private func take(_ data: Data) {
    lock.lock()
    defer { lock.unlock() }

    buffered += String(decoding: data, as: UTF8.self)

    while let newline = buffered.firstIndex(of: "\n") {
      lines.append(String(buffered[..<newline]))
      buffered = String(buffered[buffered.index(after: newline)...])
    }
  }

  private func nextLine() async throws -> String {
    var line: String?
    let arrived = await pollUntil(timeout: .seconds(10)) {
      line = takeLine()

      return line != nil
    }

    guard arrived, let line else { throw WireError.closed }

    return line
  }

  private func takeLine() -> String? {
    lock.lock()
    defer { lock.unlock() }

    guard lines.count > taken else { return nil }

    taken += 1

    return lines[taken - 1]
  }

  private func command(_ line: String) throws {
    try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
  }

  private func pid(after prefix: String) async throws -> pid_t {
    let line = try await nextLine()

    guard line.hasPrefix(prefix), let pid = pid_t(line.dropFirst(prefix.count)) else {
      throw WireError.badValue(line)
    }

    return pid
  }

  /// The PID of the process that connected.
  func connected() async throws -> pid_t {
    try await pid(after: "connected ")
  }

  /// The PID of a nested relay's first process.
  func root() async throws -> pid_t {
    try await pid(after: "root ")
  }

  /// Ends the connecting process's parent, so the process is moved to launchd.
  func unparent() async throws {
    try command("unparent")
    _ = try await pid(after: "unparented ")
  }

  func send(_ frame: Data) async throws {
    try command("send " + frame.map { String(format: "%02x", $0) }.joined())

    guard try await nextLine() == "sent" else { throw WireError.closed }
  }

  func read() async throws -> ScriptAppMessage {
    try command("read")

    let line = try await nextLine()

    guard line.hasPrefix("frame ") else { throw WireError.closed }

    let hex = Array(line.dropFirst(6).utf8)
    let bytes = stride(from: 0, to: hex.count, by: 2).compactMap {
      UInt8(String(decoding: hex[$0..<$0 + 2], as: UTF8.self), radix: 16)
    }

    return try ScriptAppMessage.decode(type: bytes[0], body: Data(bytes[5...]))
  }

  /// Starts perl again in the connecting process, with the socket kept open across the exec.
  /// Returns the PID the new program reports, which is the same process's.
  func exec() async throws -> pid_t {
    try command("exec")

    return try await pid(after: "execed ")
  }

  /// Forks the relay. The child writes `frame` on the inherited socket while the connecting
  /// process stays. Returns the child's PID.
  func forkSend(_ frame: Data) async throws -> pid_t {
    try command("forksend " + frame.map { String(format: "%02x", $0) }.joined())

    return try await pid(after: "childsent ")
  }

  /// Forks the relay. The connecting process exits, and the PID of the child that keeps the
  /// socket comes back.
  func orphan() async throws -> pid_t {
    try command("orphan")

    return try await pid(after: "orphaned ")
  }
}
