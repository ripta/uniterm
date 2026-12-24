import Darwin
import Foundation

/// Starts the `uniterm` command without any dyld variable.
///
/// dyld removes every `DYLD_` variable before a hardened process runs, but only while System
/// Integrity Protection is on. With it off, the kernel leaves them, and a library named by
/// `DYLD_INSERT_LIBRARIES` loads into the command that the app admits by its code hash. A command
/// built without the hardened runtime, such as the package tests' helper, keeps them on every Mac.
///
/// A command that finds a `DYLD_` key in its process environment execs its own executable once,
/// with every `DYLD_` key removed and a marker added. The marker lets the second image tell the
/// re-exec from a start. It is removed before anything else reads the environment, so it never
/// reaches a script, a native entry, or a child. A key still there after the one re-exec refuses
/// the run, so nothing loops. A re-exec that fails refuses it too.
///
/// With SIP on, dyld has already dropped the keys and this does nothing. With SIP off, a library's
/// initializers run once in the discarded image. A CI runner with SIP off loaded an ad hoc signed
/// library into the hardened command this way. Library validation did not kill the command, and
/// the re-exec then ran clean. A command that library validation did kill would die before `main`,
/// and nothing here could change that.
///
/// Only each executable's `main` calls `enforce`. No library entry point does, so a test that
/// runs the command's code in-process never execs the test runner.
public enum LoaderScrub {
  /// Set in the environment of the re-exec'd image, and removed from its own at once.
  static let marker = "UNITERM_LOADER_SCRUBBED"

  /// One `KEY=value` entry of the process environment, as the bytes the kernel holds. A dictionary
  /// of strings would merge duplicate keys, drop an entry with no `=`, and repair invalid UTF-8, so
  /// the re-exec would hand the second image a different environment than the first held.
  typealias Entry = [UInt8]

  enum Plan: Equatable {
    case proceed
    case reexec(entries: [Entry])
    case refuse(key: String)
  }

  private static let equals = UInt8(ascii: "=")

  private static func key(of entry: Entry) -> ArraySlice<UInt8> {
    entry.prefix { $0 != equals }
  }

  private static func isLoaderEntry(_ entry: Entry) -> Bool {
    key(of: entry).starts(with: Array("DYLD_".utf8))
  }

  /// What a command with `entries` does. It reads nothing but the argument. Every entry that is
  /// not a `DYLD_` key goes through to the second image unchanged, in order.
  static func plan(entries: [Entry]) -> Plan {
    guard let first = entries.first(where: isLoaderEntry) else { return .proceed }

    if entries.contains(where: { key(of: $0).elementsEqual(marker.utf8) }) {
      return .refuse(key: String(decoding: key(of: first), as: UTF8.self))
    }

    return .reexec(entries: entries.filter { !isLoaderEntry($0) } + [Array("\(marker)=1".utf8)])
  }

  /// The raw entries of this process's environment.
  static func currentEntries() -> [Entry] {
    var entries: [Entry] = []
    var cursor = environ

    while let pointer = cursor.pointee {
      entries.append(bytes(of: pointer))
      cursor += 1
    }

    return entries
  }

  /// This process's arguments as the kernel holds them. `CommandLine.arguments` repairs one that is
  /// not valid UTF-8, into text that can name another file.
  static func currentArguments() -> [[UInt8]] {
    (0..<Int(CommandLine.argc)).compactMap { CommandLine.unsafeArgv[$0].map(bytes(of:)) }
  }

  private static func bytes(of string: UnsafeMutablePointer<CChar>) -> [UInt8] {
    UnsafeRawBufferPointer(start: string, count: strlen(string)).map { $0 }
  }

  /// Runs the plan for this process. It returns when the command may go on, and ends the process
  /// when it may not. Call it first in `main`, before any argument or input is read.
  public static func enforce() {
    switch plan(entries: currentEntries()) {
    case .proceed:
      unsetenv(marker)

    case .reexec(let entries):
      let failure = exec(
        path: ScriptCommandLocation.currentExecutableBytes(), arguments: currentArguments(),
        entries: entries)

      exit(
        ScriptHelperMain.fail(
          "uniterm cannot start without the DYLD_ variables in its environment: \(failure)",
          status: ScriptHelperMain.Exit.unavailable))

    case .refuse(let key):
      exit(
        ScriptHelperMain.fail(
          "uniterm will not run while \(key) is set. Unset it and run again.",
          status: ScriptHelperMain.Exit.usage))
    }
  }

  /// Execs `path` with `arguments` and `entries`. It returns only when the exec failed, with the
  /// reason.
  static func exec(path: [UInt8]?, arguments: [[UInt8]], entries: [Entry]) -> String {
    guard let path else { return "the command's own path is unknown" }

    var failure: Int32 = 0

    ControllerCommands.withCStringArray([path]) { pathPointer in
      ControllerCommands.withCStringArray(arguments) { argv in
        ControllerCommands.withCStringArray(entries) { envp in
          _ = execve(pathPointer[0]!, argv, envp)
          failure = errno
        }
      }
    }

    return String(cString: strerror(failure))
  }
}
