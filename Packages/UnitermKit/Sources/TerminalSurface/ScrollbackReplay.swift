import Darwin
import Foundation

/// Prepares terminal output that a new tab shows again.
///
/// Only the marks uniterm writes itself can act in a replay. The saved text has every control
/// character taken out.
public enum ScrollbackText {
  /// The most UTF-8 bytes a saved scrollback keeps. A longer one keeps its newest lines.
  public static let limit = 1 << 20

  /// The text as a new tab shows it, or nil when nothing is left.
  ///
  /// Control characters other than newline and tab are dropped, so the text can never act as an
  /// escape sequence. Trailing blank lines go, and the text ends in one newline. Text over the limit
  /// keeps its newest whole lines.
  public static func prepared(_ raw: String, limit: Int = ScrollbackText.limit) -> String? {
    prepared(TerminalScrollback(text: raw), limit: limit)?.text
  }

  /// The text as above, with each command moved to where its place went. A command whose start
  /// the size limit cuts off is left out, so its rows show as plain text. Commands that do not fit
  /// the raw text are all left out.
  public static func prepared(
    _ raw: TerminalScrollback, limit: Int = ScrollbackText.limit
  ) -> TerminalScrollback? {
    var scalars = String.UnicodeScalarView()

    // Where each dropped character ended in the raw text, and how many bytes were dropped by then.
    var drops: [(end: Int, total: Int)] = []
    var offset = 0

    for scalar in raw.text.unicodeScalars {
      let width = UTF8.width(scalar)
      offset += width

      if isKept(scalar) {
        scalars.append(scalar)
      } else {
        drops.append((offset, (drops.last?.total ?? 0) + width))
      }
    }

    var text = String(scalars)

    while let last = text.unicodeScalars.last, last == "\n" || last == "\t" || last == " " {
      text.unicodeScalars.removeLast()
    }

    guard !text.isEmpty else { return nil }

    let trimmed = text.utf8.count
    text += "\n"

    var commands =
      raw.fits(pastEnd: true)
      ? raw.commands.compactMap { moved($0, drops: drops, trimmed: trimmed) } : []

    let bytes = Array(text.utf8)
    guard bytes.count > limit else { return TerminalScrollback(text: text, commands: commands) }

    let tail = bytes.suffix(limit)
    let start =
      tail.firstIndex(of: UInt8(ascii: "\n")).map { tail.index(after: $0) } ?? tail.endIndex
    let kept = String(decoding: tail[start...], as: UTF8.self)

    guard !kept.isEmpty else { return nil }

    commands = commands.filter { $0.prompt >= start }.map { shifted($0) { $0 - start } }

    return TerminalScrollback(text: kept, commands: commands)
  }

  /// A command's place once control characters are gone and trailing blank space is trimmed. The
  /// text then ends one byte past `trimmed`, with its final newline. Nil when the command starts
  /// in what was trimmed.
  private static func moved(
    _ command: TerminalSavedCommand, drops: [(end: Int, total: Int)], trimmed: Int
  ) -> TerminalSavedCommand? {
    func withoutDropped(_ offset: Int) -> Int {
      var low = 0
      var high = drops.count

      while low < high {
        let middle = (low + high) / 2

        if drops[middle].end <= offset { low = middle + 1 } else { high = middle }
      }

      return offset - (low > 0 ? drops[low - 1].total : 0)
    }

    var command = shifted(command, by: withoutDropped)
    guard command.prompt < trimmed else { return nil }

    // Typed text never starts after the final newline, and what ends past the text ends after it.
    command.input = command.input.map { min($0, trimmed) }
    command.output = command.output.map { $0 > trimmed ? trimmed + 1 : $0 }
    command.end = command.end > trimmed ? trimmed + 1 : command.end
    command.release = command.release.map { $0 > trimmed ? trimmed + 1 : $0 }

    return command
  }

  private static func shifted(
    _ command: TerminalSavedCommand, by move: (Int) -> Int
  ) -> TerminalSavedCommand {
    var command = command
    command.prompt = move(command.prompt)
    command.input = command.input.map(move)
    command.output = command.output.map(move)
    command.end = move(command.end)
    command.release = command.release.map(move)

    return command
  }

  private static func isKept(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0A, 0x09: return true
    case 0x00...0x1F, 0x7F...0x9F: return false
    default: return true
    }
  }
}

/// Starts a login shell that first shows saved output.
///
/// libghostty has no call that puts output on a surface. Only the child can print into the pty.
/// So the tab runs a launcher that prints the saved file, deletes it, and then becomes the user's
/// login shell.
///
/// libghostty picks shell integration from the base name of the command. Each launcher is named
/// after the shell it starts, such as `zsh`, so integration applies as it does without a replay.
/// `/bin/bash` gets no integration from libghostty, so its launcher has a name that matches none.
enum ScrollbackReplay {
  static let fileVariable = "UNITERM_REPLAY_FILE"
  static let shellVariable = "UNITERM_REPLAY_SHELL"

  /// A launcher whose name gets no shell integration.
  static let plainLauncher = "login-shell"

  static let launcherNames = ["bash", "elvish", "fish", "nu", "zsh", plainLauncher]

  /// Replay files older than this are left over from a launch that never ran its launcher.
  static let staleAge: TimeInterval = 600

  /// Runs under `/bin/bash`, as libghostty's own login step does. It unsets its variables, so the
  /// shell and its programs never see them. `exec -a` gives the shell a login name, as libghostty's
  /// `exec -l` does.
  static let script = """
    #!/bin/bash
    # Written by uniterm. Shows a restored terminal tab's earlier output, then starts the login shell.
    file=$\(fileVariable)
    shell=$\(shellVariable)
    unset \(fileVariable) \(shellVariable)
    if [ -n "$file" ]; then
      [ -f "$file" ] && cat -- "$file"
      rm -f -- "$file"
    fi
    [ -n "$shell" ] || shell=/bin/zsh
    exec -a "-${shell##*/}" "$shell" "$@"

    """

  /// The launcher for a shell. `/bin/bash` is Apple's, which libghostty's integration skips.
  static func launcherName(forShell path: String) -> String {
    let name = (path as NSString).lastPathComponent

    guard path != "/bin/bash", launcherNames.contains(name) else { return plainLauncher }

    return name
  }

  /// The command libghostty runs for a launcher, or nil when its path cannot be quoted safely.
  static func command(launcher: URL) -> String? {
    ShellPick.command(path: launcher.path)
  }

  /// Writes every launcher into `directory`, which is private to the user. Each write replaces the
  /// file in one rename, so a launch never runs half a script.
  static func installLaunchers(in directory: URL) throws {
    try makePrivateDirectory(directory)

    for name in launcherNames {
      let target = directory.appending(path: name)
      try write(Data(script.utf8), to: target, mode: 0o700)
    }
  }

  /// The most bytes of an encoded command line in a mark. libghostty drops a mark past 2048 bytes
  /// whole, so a longer line is left out of its mark.
  static let lineLimit = 1900

  /// What the launcher prints: the text, with an OSC 133 mark at each command's prompt, typed text,
  /// output, and end, and where rows of no command follow. Every mark carries the replay's nonce,
  /// and the last one says the replay is over. Commands that do not fit the text get no mark.
  static func compose(_ scrollback: TerminalScrollback, nonce: String) -> String {
    let bytes = Array(scrollback.text.utf8)
    var output: [UInt8] = []
    var written = 0

    func mark(_ body: String, key: String = "replay") {
      output += Array("\u{1B}]133;\(body);\(key)=\(nonce)\u{07}".utf8)
    }

    func advance(to offset: Int) {
      output += bytes[written..<offset]
      written = offset
    }

    for command in scrollback.commandsFitText ? scrollback.commands : [] {
      advance(to: command.prompt)
      mark("A")

      for (index, offset) in command.input.enumerated() {
        advance(to: offset)
        mark(index.isMultiple(of: 2) ? "B" : "P;k=s")
      }

      if let start = command.output {
        advance(to: start)

        let line = command.line.map(encoded)
        mark(line.map { $0.utf8.count <= lineLimit ? "C;cmdline_url=\($0)" : "C" } ?? "C")
      }

      advance(to: command.end)

      let code = command.exitCode.map { ";\($0)" } ?? ""
      mark(command.output == nil ? "D" : "D\(code);duration=\(command.nanoseconds)")

      if let release = command.release, release < bytes.count {
        advance(to: release)
        mark("P", key: "replay_detach")
      }
    }

    advance(to: bytes.count)
    mark("P", key: "replay_done")

    return String(decoding: output, as: UTF8.self)
  }

  /// Percent encoding, for a command line in a mark. A `;` would end the option, and only printable
  /// ASCII goes through an escape sequence unchanged.
  private static func encoded(_ line: String) -> String {
    var result = ""

    for byte in line.utf8 {
      if byte >= 0x20, byte < 0x7F, byte != UInt8(ascii: ";"), byte != UInt8(ascii: "%") {
        result.unicodeScalars.append(Unicode.Scalar(byte))
      } else {
        result += String(format: "%%%02X", byte)
      }
    }

    return result
  }

  /// Writes the text for one launch. The launcher deletes the file once it has shown it.
  static func writeReplayFile(_ text: String, in directory: URL) throws -> URL {
    try makePrivateDirectory(directory)

    let file = directory.appending(path: "replay-\(UUID().uuidString).txt")
    try write(Data(text.utf8), to: file, mode: 0o600)
    return file
  }

  /// Deletes replay files that no launcher took, such as after a session failed to start.
  static func removeStaleFiles(in directory: URL, now: Date = Date()) {
    let manager = FileManager.default
    let names = (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []

    for name in names where name.hasPrefix("replay-") {
      let url = directory.appending(path: name)
      let modified = (try? manager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date

      if let modified, now.timeIntervalSince(modified) > staleAge {
        try? manager.removeItem(at: url)
      }
    }
  }

  private static func makePrivateDirectory(_ directory: URL) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
  }

  private static func write(_ data: Data, to target: URL, mode: mode_t) throws {
    let temp = target.deletingLastPathComponent().appending(
      path: ".\(target.lastPathComponent).\(UUID().uuidString).tmp")

    let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, mode)
    guard descriptor >= 0 else {
      throw TerminalConfigStoreError.posix(operation: "open", code: errno)
    }

    var offset = 0
    let failure: Int32? = data.withUnsafeBytes { buffer in
      while offset < buffer.count {
        let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
        if written < 0 {
          if errno == EINTR { continue }
          return errno
        }
        offset += written
      }
      return nil
    }

    close(descriptor)

    if let failure {
      unlink(temp.path)
      throw TerminalConfigStoreError.posix(operation: "write", code: failure)
    }

    guard rename(temp.path, target.path) == 0 else {
      let code = errno
      unlink(temp.path)
      throw TerminalConfigStoreError.posix(operation: "rename", code: code)
    }
  }
}
