import AppKit
import ChildGuardWire
import TerminalSurface
import Theme

/// The one way a package test starts libghostty and builds a terminal engine.
///
/// libghostty starts once per process, with the resources directory the app's bundle would give
/// it. Every engine a test builds gets that start, a base made from the environment read right
/// after it, and a shell the test names. So no test edits the process environment to shape what
/// a shell sees.
///
/// The start is made on first use, from a test's own setup. A probe that runs in a process of its
/// own starts libghostty itself, with the options it checks, so nothing here runs before it.
@MainActor
public enum TestTerminal {
  /// The package's root folder.
  public static let package = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// Ghostty's resources, which `make build` puts beside the GhosttyKit framework.
  public static let resources = package.appending(path: "Frameworks/GhosttyResources/ghostty")

  /// The folder that holds uniterm's `ghostty` helper.
  public static let helper = package.deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Support/ghostty-bin", directoryHint: .isDirectory)

  /// libghostty's start for this test process.
  public static func start() throws -> TerminalEngineStart {
    try TerminalEngineStart.start(resourcesDirectory: resources)
  }

  /// The base a test's shell starts from: this process's environment after the start, with three
  /// changes that keep a shell off the developer's own setup.
  ///
  /// - `ZDOTDIR` names `home`, so zsh reads that folder's startup files and not the developer's.
  ///   It goes in the base, not the launch, since Ghostty's zsh integration reads it there and
  ///   restores it for the user's startup files. A `ZDOTDIR` in the launch would replace the
  ///   integration's own.
  /// - `SSH_AUTH_SOCK` is empty and `SSH_ASKPASS` is gone, so nothing a shell runs asks for an ssh
  ///   passphrase.
  public static func shellBase(home: URL) throws -> BaseEnvironment {
    var base = try start().environment
    base["ZDOTDIR"] = home.path
    base["SSH_AUTH_SOCK"] = ""
    base["SSH_ASKPASS"] = nil

    return base
  }

  /// A pane command folder for a test: a copy of uniterm's `ghostty` helper, and a `uniterm` that
  /// stands in for the command. The stand-in prints `PC:42:` and the `UNITERM_SOCKET` it was run
  /// with, or `unset`. A real command would need a built app.
  public static func makePaneCommandFolder(in directory: URL) throws -> URL {
    let folder = directory.appending(path: "pane-command", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.copyItem(
      at: helper.appending(path: "ghostty"), to: folder.appending(path: "ghostty"))

    let command = folder.appending(path: "uniterm")

    try Data("#!/bin/sh\necho \"PC:$((6*7)):${UNITERM_SOCKET-unset}\"\n".utf8).write(to: command)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)

    return folder
  }

  /// An engine with this process's start, `shellBase(home:)` unless `base` is given, and `shell`.
  /// A nil `shell` leaves the pick to the engine, as the app does. Its generated config lives in
  /// `configDirectory`.
  public static func makeEngine(
    configDirectory: URL, home: URL, base: BaseEnvironment? = nil, shell: String? = "/bin/zsh",
    paneCommandDirectory: URL = TestTerminal.helper, scriptAddress: String? = nil,
    palette: ThemePalette = .latte, pasteboard: NSPasteboard,
    registrar: (any ChildRegistrar)? = nil
  ) throws -> GhosttyTerminalEngine {
    try GhosttyTerminalEngine(
      start: start(), base: base ?? shellBase(home: home), shell: shell,
      configStore: TerminalConfigStore(directory: configDirectory),
      paneCommandDirectory: paneCommandDirectory,
      scriptAddress: scriptAddress,
      palette: palette, pasteboard: pasteboard, registrar: registrar)
  }
}
