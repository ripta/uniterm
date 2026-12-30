import AppKit
import ChildGuardWire
import Foundation
internal import GhosttyKit
import OSLog
import Theme

public enum TerminalEngineError: Error {
  case initFailed(code: Int32)

  /// libghostty already started with other options. `started` says which: the resources directory
  /// of the first start, or that another caller started it.
  case startedWithOtherOptions(started: String)
  case invalidConfig([String])
  case appCreateFailed
  case surfaceCreateFailed
}

/// libghostty's one-time start, and the environment the process had right after it.
///
/// libghostty starts once per process. The app starts it first in `main`, so its own `LANG` and
/// `LANGUAGE` edits happen before any uniterm or AppKit thread exists. The environment taken
/// after them holds the `LANG` it chose.
public struct TerminalEngineStart: Sendable {
  /// libghostty's result, 0 for success. An engine given any other result refuses to start.
  public let code: Int32

  /// The process environment right after the start, unfiltered. The app gives it to its engine
  /// as the base of every child.
  public let environment: BaseEnvironment

  /// Starts libghostty with uniterm's resources directory and its scrub list, then reads the
  /// process environment. A later call returns the first call's result.
  ///
  /// - Throws: `TerminalEngineError.startedWithOtherOptions` when libghostty already started with
  ///   another resources directory, or was started some other way. libghostty keeps the first
  ///   start's options for the process.
  @MainActor
  public static func start(resourcesDirectory: URL) throws -> TerminalEngineStart {
    if let first {
      guard first.resources == resourcesDirectory.standardizedFileURL.path else {
        throw TerminalEngineError.startedWithOtherOptions(started: first.resources)
      }

      return first.start
    }

    guard !GhosttyGlobal.hasStarted else {
      throw TerminalEngineError.startedWithOtherOptions(started: "another caller's options")
    }

    let code = GhosttyGlobal.start(
      resourcesDirectory: resourcesDirectory, scrubbedNames: InheritedEnvironment.names.sorted(),
      scrubbedPrefixes: InheritedEnvironment.prefixes)
    let start = TerminalEngineStart(code: code, environment: .ofThisProcess())

    first = (resourcesDirectory.standardizedFileURL.path, start)
    return start
  }

  @MainActor private static var first: (resources: String, start: TerminalEngineStart)?
}

/// Runs libghostty's one-time global setup. It passes a fixed argv, so command-line flags of
/// uniterm never reach libghostty.
///
/// At its start libghostty copies the process environment, and its own code reads only that copy.
/// C libraries it links, such as its crash reporter and gettext, may still read the process.
///
/// Only `TerminalEngineStart` and single-process probes call this.
@MainActor
enum GhosttyGlobal {
  private static var result: Int32?

  /// True once anything has started libghostty in this process.
  static var hasStarted: Bool { result != nil }

  /// Starts libghostty with the directory of its resources, which wins over an inherited
  /// `GHOSTTY_RESOURCES_DIR`, and the variables it must never read from the process environment.
  /// Returns the earlier result when libghostty has already started.
  static func start(
    resourcesDirectory: URL?, scrubbedNames: [String], scrubbedPrefixes: [String]
  ) -> Int32 {
    if let result { return result }

    var strings: [UnsafeMutablePointer<CChar>] = []
    defer {
      for string in strings {
        free(string)
      }
    }

    func copy(_ string: String) -> UnsafePointer<CChar> {
      let pointer = strdup(string)!
      strings.append(pointer)
      return UnsafePointer(pointer)
    }

    let resources = resourcesDirectory.map { copy($0.path) }
    let names: [UnsafePointer<CChar>?] = scrubbedNames.map(copy)
    let prefixes: [UnsafePointer<CChar>?] = scrubbedPrefixes.map(copy)

    let started = names.withUnsafeBufferPointer { names in
      prefixes.withUnsafeBufferPointer { prefixes in
        var options = ghostty_init_options_s(
          resources_dir: resources, scrub_names: names.baseAddress, scrub_name_count: names.count,
          scrub_prefixes: prefixes.baseAddress, scrub_prefix_count: prefixes.count)

        return withProgramArguments { ghostty_init_with_options(1, $0, &options) }
      }
    }

    result = started
    return started
  }

  private static func withProgramArguments(
    _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
  ) -> Int32 {
    var program = Array("uniterm".utf8CString)

    return program.withUnsafeMutableBufferPointer { buffer in
      var argv: [UnsafeMutablePointer<CChar>?] = [buffer.baseAddress, nil]
      return argv.withUnsafeMutableBufferPointer { body($0.baseAddress) }
    }
  }
}

/// The libghostty implementation of the terminal engine.
///
/// uniterm builds the libghostty config from its own theme tokens and loads no other file. The
/// config goes in a per-instance file because libghostty reads config only from a file path.
@MainActor
public final class GhosttyTerminalEngine: TerminalEngine {
  private let logger = Logger(subsystem: "dev.uniterm.app", category: "terminal")
  private let store: TerminalConfigStore
  private let pasteboard: NSPasteboard

  /// One for every session, so a copy in one terminal takes the place of a copy in another.
  private let copier: TerminalCommandCopier
  private let wakeupTarget = WakeupTarget()
  private var app: ghostty_app_t?
  private var config: ghostty_config_t?
  private var palette: ThemePalette
  private let sessions = NSHashTable<GhosttySurfaceView>.weakObjects()
  private var notificationTokens: [any NSObjectProtocol] = []
  private let paneCommandDirectory: URL
  private let scriptAddress: String?
  private let registrar: (any ChildRegistrar)?

  /// True once this instance has written the replay launchers. A later uniterm build may change
  /// them, so each instance writes them once before its first replay.
  private var launchersInstalled = false

  /// The shell every tab runs, new or restored. It is chosen once, as the engine starts.
  private let shell: String

  /// What each new session's child starts its environment from: the given base without the
  /// scrubbed variables. Nil starts the child from libghostty's own copy of the environment. Only
  /// a test changes it, to see what libghostty does with a base of its own.
  var childBase: BaseEnvironment?

  /// The `PATH` every shell gets, from the given base.
  private let basePath: String?

  /// The search path a shell gets when the base has none.
  static let defaultPath = "/usr/bin:/bin:/usr/sbin:/sbin"

  /// - Parameters:
  ///   - start: libghostty's start. A failed start makes this throw `initFailed`, before the
  ///     engine writes anything.
  ///   - base: The environment every child starts from. The app gives the environment of `start`.
  ///     The engine filters it by `InheritedEnvironment` once, and takes `PATH` from it.
  ///   - shell: The shell every tab runs. Nil picks by `ShellPick`'s rule from the filtered base.
  ///   - paneCommandDirectory: The pane command folder, which holds uniterm's `ghostty` helper and
  ///     the `uniterm` command's link. Ghostty's shell integration finds it through
  ///     `GHOSTTY_BIN_DIR`. See `launchEnvironment`.
  ///   - scriptAddress: The address every pane's `UNITERM_SOCKET` names, decided before the first
  ///     pane can launch. Nil sets none. See `launchEnvironment`.
  /// `pasteboard` is the clipboard every session copies to, pastes from, and answers programs
  /// with. The app uses the system's.
  ///
  /// `registrar` is told of every session's child, so the child ends if the app dies. Nil leaves
  /// the sessions unguarded.
  public init(
    start: TerminalEngineStart, base: BaseEnvironment, shell: String? = nil,
    configStore: TerminalConfigStore, paneCommandDirectory: URL, scriptAddress: String?,
    palette: ThemePalette, pasteboard: NSPasteboard = .general,
    registrar: (any ChildRegistrar)? = nil
  ) throws {
    guard start.code == 0 else {
      throw TerminalEngineError.initFailed(code: start.code)
    }

    let filtered = InheritedEnvironment.filter(base)

    self.childBase = filtered
    self.basePath = InheritedEnvironment.path(of: base)
    self.shell = shell ?? ShellPick.forThisProcess(environment: filtered)
    self.pasteboard = pasteboard
    self.copier = TerminalCommandCopier(pasteboard: pasteboard)
    self.registrar = registrar
    self.store = configStore
    self.palette = palette
    self.paneCommandDirectory = paneCommandDirectory
    self.scriptAddress = scriptAddress

    store.removeStaleFiles()
    let config = try makeConfig(for: palette)
    self.config = config

    wakeupTarget.engine = self

    var runtime = GhosttyCallbacks.runtimeConfig(
      userdata: Unmanaged.passRetained(wakeupTarget).toOpaque())

    guard let app = ghostty_app_new(&runtime, config) else {
      Unmanaged.passUnretained(wakeupTarget).release()
      ghostty_config_free(config)
      self.config = nil
      throw TerminalEngineError.appCreateFailed
    }

    self.app = app
    ghostty_app_set_focus(app, NSApp?.isActive ?? true)
    observeApplication()
  }

  isolated deinit {
    for token in notificationTokens {
      NotificationCenter.default.removeObserver(token)
    }

    if let app {
      ghostty_app_free(app)
      Unmanaged.passUnretained(wakeupTarget).release()
    }

    if let config {
      ghostty_config_free(config)
    }

    store.removeOwnFile()
  }

  /// Deletes this instance's generated config. The app calls it as it quits.
  public func removeConfigFile() {
    store.removeOwnFile()
  }

  public var anySessionRunningSomething: Bool {
    sessions.allObjects.contains { !$0.hasExited && $0.isRunningSomething }
  }

  public func makeSession(
    launch: TerminalLaunch, clipboardPolicy: TerminalClipboardPolicy, area: TerminalArea
  ) throws -> any TerminalSession {
    guard let app else { throw TerminalEngineError.appCreateFailed }

    var launch = launch
    launch.environment = Self.launchEnvironment(
      launch.environment, paneCommandDirectory: paneCommandDirectory, inheritedPath: basePath,
      scriptAddress: scriptAddress)

    let wanted = launch.program == nil ? launch.replay.flatMap { ScrollbackText.prepared($0) } : nil
    let replay = wanted.flatMap(prepareReplay)

    if let replay {
      launch.environment.merge(replay.environment) { $1 }
    }

    launch.replay = replay?.scrollback

    let view: GhosttySurfaceView
    do {
      view = try GhosttySurfaceView(
        app: app, launch: launch, clipboardPolicy: clipboardPolicy, area: area,
        pasteboard: pasteboard, copier: copier,
        shellCommand: replay?.command ?? ShellPick.command(path: shell),
        replayNonce: replay?.nonce, baseEnvironment: childBase, registrar: registrar)
    } catch {
      if let file = replay?.file { try? FileManager.default.removeItem(at: file) }
      throw error
    }

    // The shell started without the output it was to show. The session says so, and the owner
    // keeps the text.
    if replay == nil { view.undeliveredReplay = wanted }

    sessions.add(view)
    return view
  }

  /// Where the replay launchers and the files they show live, inside the config directory.
  var replayDirectory: URL {
    store.directory.appending(path: "replay", directoryHint: .isDirectory)
  }

  /// Makes the nonce of one replay's marks, 32 lowercase hex digits. A test sets it to know what to
  /// look for.
  var makeReplayNonce: () -> String = {
    (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
  }

  /// Writes the launch's prepared output and picks the launcher that shows it. Nil when the files
  /// cannot be written. The shell then starts without it, since saved output is never worth a tab
  /// that fails to open.
  private func prepareReplay(_ scrollback: TerminalScrollback) -> (
    command: String, environment: [String: String], file: URL, nonce: String,
    scrollback: TerminalScrollback
  )? {
    let launcher = replayDirectory.appending(path: ScrollbackReplay.launcherName(forShell: shell))

    guard let command = ScrollbackReplay.command(launcher: launcher) else {
      logger.warning("the replay folder's path cannot be quoted, so no output is shown")
      return nil
    }

    do {
      if !launchersInstalled {
        ScrollbackReplay.removeStaleFiles(in: replayDirectory)
        try ScrollbackReplay.installLaunchers(in: replayDirectory)
        launchersInstalled = true
      }

      // The nonce reaches libghostty in the surface's config, and the marks in the file that the
      // launcher deletes before it becomes the shell. No environment holds it.
      let nonce = makeReplayNonce()
      let file = try ScrollbackReplay.writeReplayFile(
        ScrollbackReplay.compose(scrollback, nonce: nonce), in: replayDirectory)

      return (
        command,
        [ScrollbackReplay.fileVariable: file.path, ScrollbackReplay.shellVariable: shell],
        file, nonce, scrollback
      )
    } catch {
      logger.error("the saved output was not written: \(String(describing: error))")
      return nil
    }
  }

  /// libghostty points `GHOSTTY_BIN_DIR` at the host executable's directory and appends that
  /// directory to `PATH`, assuming the host is Ghostty itself. uniterm sets both instead, so every
  /// shell sees values uniterm chose. A launch's own value still wins.
  ///
  /// `GHOSTTY_BIN_DIR` names the pane command folder, whose `ghostty` stands in for
  /// `ghostty +ssh` and whose `uniterm` is the app's command. `PATH` is the base's with that
  /// folder appended, so a program a pane launches directly finds the command, and a shell with no
  /// integration does too. It never includes uniterm's own executable directory. An installed
  /// `uniterm` earlier on the base's `PATH` still wins.
  ///
  /// `UNITERM_SOCKET` names the address of the app that owns the pane, so a command run there talks
  /// to that app. It is left out when the app has no address to name.
  static func launchEnvironment(
    _ environment: [String: String], paneCommandDirectory: URL, inheritedPath: String?,
    scriptAddress: String?
  ) -> [String: String] {
    let base = inheritedPath ?? defaultPath
    let path = base.isEmpty ? paneCommandDirectory.path : "\(base):\(paneCommandDirectory.path)"

    var chosen = [
      "GHOSTTY_BIN_DIR": paneCommandDirectory.path,
      "PATH": path,
    ]

    if let scriptAddress {
      chosen["UNITERM_SOCKET"] = scriptAddress
    }

    return chosen.merging(environment) { $1 }
  }

  public func apply(palette: ThemePalette) throws {
    guard let app, palette != self.palette else { return }

    let updated = try makeConfig(for: palette)
    ghostty_app_update_config(app, updated)

    if let previous = config {
      ghostty_config_free(previous)
    }

    config = updated
    self.palette = palette
  }

  func tick() {
    guard let app else { return }

    ghostty_app_tick(app)
  }

  private func makeConfig(for palette: ThemePalette) throws -> ghostty_config_t {
    let file = try store.write(try TerminalConfig.make(palette: palette).render())

    guard let config = ghostty_config_new() else {
      throw TerminalEngineError.appCreateFailed
    }

    ghostty_config_load_file(config, file.path)
    ghostty_config_finalize(config)

    let count = ghostty_config_diagnostics_count(config)
    if count > 0 {
      var messages: [String] = []
      for index in 0..<count {
        if let message = ghostty_config_get_diagnostic(config, index).message {
          messages.append(String(cString: message))
        }
      }

      ghostty_config_free(config)
      throw TerminalEngineError.invalidConfig(messages)
    }

    return config
  }

  private func observeApplication() {
    let center = NotificationCenter.default

    let active = center.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.setApplicationFocus(true) }
    }

    let inactive = center.addObserver(
      forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.setApplicationFocus(false) }
    }

    let keyboard = center.addObserver(
      forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        if let app = self?.app {
          ghostty_app_keyboard_changed(app)
        }
      }
    }

    notificationTokens = [active, inactive, keyboard]
  }

  private func setApplicationFocus(_ focused: Bool) {
    guard let app else { return }

    ghostty_app_set_focus(app, focused)
  }
}
