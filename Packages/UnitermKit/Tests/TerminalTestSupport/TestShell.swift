import Foundation
import XCTest

/// The shells whose integration uniterm patches, for tests that run each of them.
public enum TestShell: String, CaseIterable, Sendable {
  case zsh
  case bash
  case fish
  case elvish

  /// Where the shell is on this machine. macOS brings zsh. The others come from Homebrew, and
  /// Apple's own bash is too old for the integration.
  ///
  /// CI and the UI test VM install all of them, so a shell that is missing in CI fails the test. A
  /// developer's machine may lack one, and the test is then skipped there by name.
  private func path() throws -> String {
    let candidates =
      self == .zsh
      ? ["/bin/zsh"] : ["/opt/homebrew/bin", "/usr/local/bin"].map { "\($0)/\(rawValue)" }

    if let path = candidates.first(where: FileManager.default.isExecutableFile) { return path }

    let missing = "\(rawValue) is not installed. Run brew install \(rawValue)."

    if ProcessInfo.processInfo.environment["CI"] != nil {
      XCTFail(missing)
      throw CancellationError()
    }

    throw XCTSkip(missing)
  }

  /// A path to hand to the engine as its shell. It starts the shell with `home` as its home, so the
  /// shell reads the test's startup files and never the developer's.
  ///
  /// `login` sets `HOME` to the user's own, whatever the launch says. So this is a script that sets
  /// it back and turns into the shell. It has the shell's name, which is how Ghostty knows which
  /// integration to use.
  ///
  /// It also writes the one line elvish needs to load the integration, unless told not to. Ghostty
  /// can put its module on elvish's path but not load it.
  public func install(home: URL, loadsIntegration: Bool = true) throws -> String {
    let path = try path()
    let folder = home.appending(path: "launchers", directoryHint: .isDirectory)
    let launcher = folder.appending(path: rawValue)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(
      """
      #!/bin/bash
      export HOME='\(home.path)' XDG_CONFIG_HOME='\(home.path)/.config'
      exec -a '-\(rawValue)' '\(path)' "$@"

      """.utf8
    ).write(to: launcher)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

    if self == .elvish {
      let config = home.appending(path: ".config/elvish", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
      let line = loadsIntegration ? "use ghostty-integration\n" : ""
      try Data(line.utf8).write(to: config.appending(path: "rc.elv"))
    }

    return launcher.path
  }
}
