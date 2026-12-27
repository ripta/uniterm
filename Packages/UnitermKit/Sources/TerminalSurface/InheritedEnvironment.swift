import Foundation
import OSLog

/// The variables uniterm keeps out of every terminal's child, and out of libghostty's own copy of
/// the environment.
///
/// A terminal's child starts from the base environment its engine is given, and libghostty adds
/// its own variables on top. A launch's `environment` can add or replace a variable but never
/// remove one. So the engine filters its base by this list, once. uniterm's own process keeps
/// every variable.
///
/// Everything not listed stays, including `PATH`, `SSH_AUTH_SOCK`, and `LANG`. libghostty
/// overwrites `TERM`, `COLORTERM`, `TERM_PROGRAM`, and `TERM_PROGRAM_VERSION` for every child, so
/// those need no entry.
public enum InheritedEnvironment {
  private static let logger = Logger(subsystem: "dev.uniterm.app", category: "terminal")

  /// Variables that describe the process that started uniterm, not the user's session.
  ///
  /// - `MAKEFLAGS` and friends: a `make run` leaves them behind. A shell that runs `make` then
  ///   inherits the parent's jobserver and flags.
  /// - Other terminals' session variables: they name a window, tab, or pane of a terminal that
  ///   does not host this shell. Programs such as `tmux` and `wezterm` act on them.
  /// - `OS_ACTIVITY_DT_MODE`: a debugger or a test run sets it, and it copies every `os_log` line
  ///   of a process to its stderr. A pane's program would print system log lines into the pane.
  ///   uniterm's own lines still reach the debugger, since uniterm's process keeps the variable.
  public static let names: Set<String> = [
    "MAKEFLAGS", "MFLAGS", "MAKELEVEL", "MAKE_TERMOUT", "MAKE_TERMERR",
    "TERM_SESSION_ID", "ITERM_SESSION_ID", "ITERM_PROFILE",
    "TMUX", "TMUX_PANE",
    "KITTY_WINDOW_ID", "WEZTERM_PANE", "ALACRITTY_WINDOW_ID",
    "OS_ACTIVITY_DT_MODE",
  ]

  /// Name prefixes that are removed whole.
  ///
  /// - `GHOSTTY_`: a uniterm started from Ghostty, or from a uniterm shell, inherits Ghostty's
  ///   state. `GHOSTTY_RESOURCES_DIR` would win over uniterm's own bundle. libghostty's start
  ///   reads none of these, and it gives each child its own `GHOSTTY_RESOURCES_DIR`.
  /// - `UNITERM_`: debug knobs that uniterm reads from its own process, see `debugVariables`, and
  ///   `UNITERM_SOCKET`. Each pane's launch sets `UNITERM_SOCKET` to its own app's address. A
  ///   uniterm started from a pane must not inherit its parent's, since its own panes name its own
  ///   address, and a program it runs must never reach the parent by accident.
  public static let prefixes = ["GHOSTTY_", "UNITERM_"]

  public static func isScrubbed(_ name: String) -> Bool {
    names.contains(name) || prefixes.contains { name.hasPrefix($0) }
  }

  /// The `PATH` a pane starts from: the base's, without the entries equal to the pane command
  /// folder the base's `GHOSTTY_BIN_DIR` names. A uniterm started from a uniterm pane inherits its
  /// parent's folder, which would put the parent's `uniterm` ahead of its own. Pass the base before
  /// `filter`, which removes `GHOSTTY_BIN_DIR`. Nil when the base has no `PATH`, or nothing is
  /// left of it.
  ///
  /// An entry that is not valid UTF-8 is left out too, since its repair can name another folder,
  /// which every shell would then search.
  static func path(of base: BaseEnvironment) -> String? {
    guard let path = base.variables[Array("PATH".utf8)] else { return nil }

    let inherited = base.variables[Array("GHOSTTY_BIN_DIR".utf8)] ?? []
    var entries: [String] = []

    for entry in path.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false) {
      if !inherited.isEmpty, entry.elementsEqual(inherited) { continue }

      guard let text = String(validating: entry, as: UTF8.self) else {
        logger.warning("left a PATH entry out, since it is not valid UTF-8")
        continue
      }

      entries.append(text)
    }

    return entries.isEmpty ? nil : entries.joined(separator: ":")
  }

  /// `base` without any scrubbed variable.
  public static func filter(_ base: BaseEnvironment) -> BaseEnvironment {
    base.filter { !isScrubbed($0) }
  }

  /// The `UNITERM_` variables of `base`, which the app reads as its debug knobs. One whose value is
  /// not valid UTF-8 is left out, since several name a file or a folder.
  public static func debugVariables(in base: BaseEnvironment) -> [String: String] {
    var variables: [String: String] = [:]

    for (name, value) in base.variables {
      guard let name = String(validating: name, as: UTF8.self), name.hasPrefix("UNITERM_") else {
        continue
      }

      guard let text = String(validating: value, as: UTF8.self) else {
        logger.warning("ignored \(name, privacy: .public), since it is not valid UTF-8")
        continue
      }

      variables[name] = text
    }

    return variables
  }
}
