import AppKit
import ChildGuardWire
internal import GhosttyKit
import OSLog
import ProcessInspection
import UniformTypeIdentifiers

/// One libghostty surface hosted in an NSView.
///
/// libghostty spawns the child process, owns the pty, and draws into this view. The view feeds it
/// keys, mouse events, and sizes. uniterm owns every key binding, so the view treats command-key
/// events as menu events and never as terminal bindings.
@MainActor
final class GhosttySurfaceView: NSView, TerminalSession, TerminalMenuActions, NSMenuItemValidation {
  private static let maximumAccessibilityCharacters = 65_536

  private var surface: ghostty_surface_t?

  /// The same surface for the reads that run off the main thread. `close` shuts it before it frees
  /// the surface.
  private(set) var gate: HandleGate<ghostty_surface_t>?
  private let copier: TerminalCommandCopier
  var onContextMenu: (@MainActor (NSEvent) -> Bool)?
  private var markedText = NSMutableAttributedString()
  private var keyTextAccumulator: [String]?
  private var cellSize = CGSize(width: 8, height: 16)

  /// The backing pixels per point that libghostty was last given.
  private var pushedScale: CGFloat

  /// True while a button event from beside the view is handled. See `forwardMouse`.
  private var withholdsCommand = false
  private var cursor = NSCursor.arrow
  private var focused = false
  private var visible = true
  private var windowObservers: [any NSObjectProtocol] = []

  /// True only while the view's own paste call runs. libghostty asks for the clipboard
  /// synchronously inside that call, which is how a read tells the user's paste apart from a read
  /// a program asked for.
  private var pasting = false

  /// How many times libghostty has applied a new config to this surface.
  private(set) var configChangeCount = 0

  /// The output the child was given to show first, until the terminal has taken all of it. It
  /// stands for the scrollback until then, so a quit or a close right after a launch keeps it.
  private var unshownReplay: TerminalScrollback?

  /// The output the launch asked for and the engine could not hand to the child. The engine sets
  /// it as the session starts.
  var undeliveredReplay: TerminalScrollback?

  /// A counter that increments each time a session starts in this view. It identifies the session
  /// instance for authority checks.
  private var sessionGeneration: UInt64 = 0

  /// The child libghostty spawned and when it started, in microseconds. Closing the surface needs
  /// them to continue the child's group first.
  private var child: (pid: pid_t, startedMicroseconds: Int)?

  /// What ends the child's session if the app dies, and the guard's handle for this child. The
  /// child leads a session of its own, and the shell it starts leads a group inside it, so the
  /// guard works by session.
  private let registrar: (any ChildRegistrar)?
  private var guardRegistration: UInt32?

  private(set) var clipboardPolicy: TerminalClipboardPolicy

  /// The clipboard that copies, pastes, and programs' clipboard requests use. The app passes the
  /// system's. Tests pass a private one, so another program's copy cannot change what they see.
  private let pasteboard: NSPasteboard

  /// The kinds of clipboard request the user allowed for the rest of the session, under the
  /// current policy. A new policy clears them.
  private var sessionAllowed: Set<TerminalClipboardRequest.Kind> = []

  /// The kinds of program clipboard request with a prompt waiting. While one waits, a later request
  /// of that kind is denied at once and its text dropped, so a program that loops cannot queue a
  /// prompt per escape sequence or hold its data in memory.
  private var asking: Set<TerminalClipboardRequest.Kind> = []

  var onEvent: (@MainActor (TerminalEvent) -> Void)?
  private(set) var title = ""
  private(set) var workingDirectory: String?
  private(set) var hasExited = false

  /// `shellCommand` replaces the login shell with a command libghostty runs as is, quotes and all,
  /// and picks shell integration for. A program launch ignores it.
  ///
  /// `baseEnvironment` is what the child starts from, in place of libghostty's copy of the process
  /// environment. Its bytes reach the child unchanged. libghostty still applies its own removals and
  /// its own variables to it, then the launch's environment. Nil starts the child from libghostty's
  /// copy.
  ///
  /// The child starts on the grid that fits `area`. An empty area leaves the first grid to
  /// libghostty.
  ///
  /// `replayNonce` is the nonce on the marks of the replay that `shellCommand` prints, which is
  /// `launch.replay`.
  init(
    app: ghostty_app_t, launch: TerminalLaunch, clipboardPolicy: TerminalClipboardPolicy,
    area: TerminalArea, pasteboard: NSPasteboard, copier: TerminalCommandCopier,
    shellCommand: String? = nil, replayNonce: String? = nil,
    baseEnvironment: BaseEnvironment? = nil, registrar: (any ChildRegistrar)? = nil
  ) throws {
    self.clipboardPolicy = clipboardPolicy
    self.pasteboard = pasteboard
    self.copier = copier
    self.registrar = registrar
    self.pushedScale = area.scale
    super.init(
      frame: NSRect(
        origin: .zero, size: area.isEmpty ? CGSize(width: 800, height: 600) : area.size))
    setAccessibilityIdentifier("terminal")

    var config = ghostty_surface_config_new()
    let retained = Unmanaged.passRetained(self)
    config.userdata = retained.toOpaque()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.platform = ghostty_platform_u(
      macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
    config.scale_factor = Double(area.scale)
    if !area.isEmpty {
      config.width = UInt32(area.size.width * area.scale)
      config.height = UInt32(area.size.height * area.scale)
    }
    config.font_size = 0
    config.command = nil
    config.wait_after_command = false

    var allocations: [UnsafeMutablePointer<CChar>] = []
    defer {
      for pointer in allocations {
        free(pointer)
      }
    }

    func copy(_ string: String) -> UnsafeMutablePointer<CChar> {
      let pointer = strdup(string)!
      allocations.append(pointer)
      return pointer
    }

    config.working_directory = UnsafePointer(copy(launch.workingDirectory.path))
    config.fallback_directory = UnsafePointer(copy(launch.fallbackDirectory.path))

    // libghostty runs a command through `/bin/sh -c` and has no call for an argument list. Every
    // word is quoted, so the shell sees the program and its arguments exactly as uniterm has them.
    //
    // libghostty would also keep the pane open after the program ends, until a key is pressed.
    // uniterm takes the child-exited action instead and reports the exit at once.
    if let program = launch.program {
      config.command = UnsafePointer(copy(ShellWords.quote(program)))
    } else if let shellCommand {
      config.command = UnsafePointer(copy(shellCommand))
    }

    if let replayNonce {
      config.replay_nonce = UnsafePointer(copy(replayNonce))
      unshownReplay = launch.replay
    }

    func copy(bytes: [UInt8]) -> UnsafeMutablePointer<CChar> {
      let pointer = malloc(bytes.count + 1)!.bindMemory(to: CChar.self, capacity: bytes.count + 1)
      for (index, byte) in bytes.enumerated() {
        pointer[index] = CChar(bitPattern: byte)
      }
      pointer[bytes.count] = 0
      allocations.append(pointer)
      return pointer
    }

    var launchVariables = launch.environment.sorted { $0.key < $1.key }.map {
      ghostty_env_var_s(key: UnsafePointer(copy($0.key)), value: UnsafePointer(copy($0.value)))
    }

    var baseVariables = (baseEnvironment?.variables ?? [:]).sorted {
      $0.key.lexicographicallyPrecedes($1.key)
    }.map {
      ghostty_env_var_s(
        key: UnsafePointer(copy(bytes: $0.key)), value: UnsafePointer(copy(bytes: $0.value)))
    }
    config.use_base_env = baseEnvironment != nil

    let created = launchVariables.withUnsafeMutableBufferPointer { launchBuffer in
      baseVariables.withUnsafeMutableBufferPointer { baseBuffer -> ghostty_surface_t? in
        config.env_vars = launchBuffer.baseAddress
        config.env_var_count = launchBuffer.count
        config.base_env_vars = baseBuffer.baseAddress
        config.base_env_var_count = baseBuffer.count
        return ghostty_surface_new(app, &config)
      }
    }

    guard let created else {
      retained.release()
      throw TerminalEngineError.surfaceCreateFailed
    }

    surface = created
    gate = HandleGate(created)
    sessionGeneration += 1
    updateTrackingAreas()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  // MARK: Session

  var view: NSView { self }

  var gridSize: TerminalGridSize {
    guard let surface else { return TerminalGridSize(columns: 0, rows: 0) }

    let size = ghostty_surface_size(surface)
    return TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows))
  }

  var gridGeometry: TerminalGridGeometry? {
    guard let surface else { return nil }

    let size = ghostty_surface_size(surface)
    guard size.cell_width_px > 0, size.cell_height_px > 0, pushedScale > 0 else { return nil }

    let padding = TerminalConfig.windowPadding

    return TerminalGridGeometry(
      cellSize: CGSize(
        width: CGFloat(size.cell_width_px) / pushedScale,
        height: CGFloat(size.cell_height_px) / pushedScale),
      origin: CGPoint(x: padding, y: padding))
  }

  var isRunningSomething: Bool {
    guard let surface else { return false }

    return ghostty_surface_needs_confirm_quit(surface)
  }

  /// While false, nothing reaches the child. Keys, paste, and composed text are dropped where they
  /// enter. A click, a drag, and a scroll always go to libghostty, marked so that they write
  /// nothing. Selection and the scrollback still work. No mouse report is written, and a click on
  /// a shell prompt moves no cursor. A middle click, which pastes, is dropped. The focus report
  /// waits until input is on again.
  var acceptsInput = true {
    didSet {
      guard acceptsInput, !oldValue, focusReportHeld, let surface else { return }

      focusReportHeld = false
      ghostty_surface_set_focus(surface, focused)
    }
  }

  /// True when a focus change came while input was off, so the child has not heard it yet.
  private var focusReportHeld = false

  /// The no-write argument of a button or a motion call, which a libghostty patch adds. While the
  /// pane takes no input, libghostty drops what the event would write: a mouse report, and the
  /// click event or the cursor keys of a click on a shell prompt.
  ///
  /// libghostty decides under its own lock. A check of the mouse mode from here could pass just
  /// before the child asks to hear the mouse, or prints a prompt that takes clicks.
  private var mouseWritesNothing: Bool { !acceptsInput }

  func send(text: String) {
    guard acceptsInput, let surface else { return }

    let length = text.utf8.count
    text.withCString { ghostty_surface_text(surface, $0, UInt(length)) }
  }

  func perform(_ action: TerminalAction) {
    if action == .paste, !acceptsInput { return }

    let name: String

    switch action {
    case .copy: name = "copy_to_clipboard"
    case .paste: name = "paste_from_clipboard"
    case .selectAll: name = "select_all"
    case .increaseFontSize: name = "increase_font_size:1"
    case .decreaseFontSize: name = "decrease_font_size:1"
    case .resetFontSize: name = "reset_font_size"
    case .clearScreen: name = "clear_screen"
    }

    pasting = action == .paste
    defer { pasting = false }

    bindingAction(name)
  }

  func resize(to size: CGSize) {
    setFrameSize(size)
  }

  func setFocused(_ focused: Bool) {
    guard let surface, self.focused != focused else { return }

    self.focused = focused

    if acceptsInput {
      ghostty_surface_set_focus(surface, focused)
    } else {
      focusReportHeld = true
    }
  }

  func setVisible(_ visible: Bool) {
    guard let surface, self.visible != visible else { return }

    self.visible = visible
    ghostty_surface_set_occlusion(surface, visible)
  }

  func setClipboardPolicy(_ policy: TerminalClipboardPolicy) {
    guard policy != clipboardPolicy else { return }

    clipboardPolicy = policy
    sessionAllowed = []
    asking = []
  }

  /// The replay, while the terminal has not taken all of it.
  private func replayStillShowing() -> TerminalScrollback? {
    guard let surface, let unshownReplay else { return nil }

    if ghostty_surface_replay_pending(surface) { return unshownReplay }

    self.unshownReplay = nil
    return nil
  }

  func scrollbackText() -> String? {
    if let replay = replayStillShowing() { return replay.text }

    return screenText()
  }

  func scrollbackWithCommands() -> TerminalScrollback? {
    if let replay = replayStillShowing() { return replay }

    guard let surface else { return nil }

    var raw = ghostty_shell_scrollback_s()
    guard ghostty_surface_read_scrollback_commands(surface, &raw) else {
      return screenText().map { TerminalScrollback(text: $0) }
    }

    defer { ghostty_surface_free_scrollback_commands(surface, &raw) }

    let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(raw.text), count: raw.text_len)
    let text = String(decoding: bytes, as: UTF8.self)

    // A byte that was not valid UTF-8 changed length in the decode, and every offset after it.
    let commands =
      text.utf8.count == raw.text_len
      ? UnsafeBufferPointer(start: raw.commands, count: raw.count).map(Self.savedCommand) : []

    return ScrollbackText.prepared(TerminalScrollback(text: text, commands: commands))
  }

  private static func savedCommand(_ raw: ghostty_shell_saved_command_s) -> TerminalSavedCommand {
    let line = raw.line.map {
      String(
        decoding: UnsafeRawBufferPointer(start: UnsafeRawPointer($0), count: raw.line_len),
        as: UTF8.self)
    }

    return TerminalSavedCommand(
      prompt: raw.prompt,
      input: UnsafeBufferPointer(start: raw.input, count: raw.input_count).map { Int($0) },
      output: raw.started ? Int(raw.output) : nil, end: Int(raw.end),
      release: raw.has_release ? Int(raw.release) : nil,
      exitCode: raw.has_exit_code ? Int(raw.exit_code) : nil, nanoseconds: raw.duration,
      line: line)
  }

  private func screenText() -> String? {
    guard let surface else { return nil }

    func corner(_ coord: ghostty_point_coord_e) -> ghostty_point_s {
      ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: coord, x: 0, y: 0)
    }

    var text = ghostty_text_s()
    let selection = ghostty_selection_s(
      top_left: corner(GHOSTTY_POINT_COORD_TOP_LEFT),
      bottom_right: corner(GHOSTTY_POINT_COORD_BOTTOM_RIGHT), rectangle: false)
    guard ghostty_surface_read_text(surface, selection, &text) else { return nil }

    defer { ghostty_surface_free_text(surface, &text) }

    guard let pointer = text.text else { return nil }

    let bytes = UnsafeBufferPointer(
      start: UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self),
      count: Int(text.text_len))
    return ScrollbackText.prepared(String(decoding: bytes, as: UTF8.self))
  }

  func commands() -> TerminalCommands? {
    guard let surface else { return nil }

    var raw = ghostty_shell_commands_s()
    guard ghostty_surface_commands(surface, &raw) else { return nil }

    defer { ghostty_surface_free_commands(surface, &raw) }

    return TerminalCommands(
      visible: UnsafeBufferPointer(start: raw.commands, count: raw.count).map(Self.command),
      lastFinished: raw.has_last_finished ? Self.result(raw.last_finished) : nil,
      hasMarks: raw.has_marks, isAlternateScreen: raw.alternate_screen,
      startedCount: raw.started_count)
  }

  func jumpToCommand(_ direction: TerminalCommandJump, from: TerminalCommandNumber?)
    -> TerminalCommandNumber?
  {
    guard let surface else { return nil }

    var landed: UInt32 = 0
    let jumped = ghostty_surface_jump_command(
      surface,
      direction == .previous
        ? GHOSTTY_SHELL_COMMAND_JUMP_PREVIOUS : GHOSTTY_SHELL_COMMAND_JUMP_NEXT,
      from?.rawValue ?? 0, &landed)

    guard jumped == GHOSTTY_SHELL_COMMAND_JUMPED_LANDED else { return nil }

    return TerminalCommandNumber(rawValue: landed)
  }

  private static func command(_ raw: ghostty_shell_command_s) -> TerminalCommand {
    func rows(_ raw: ghostty_shell_command_rows_s) -> Range<Int> { Int(raw.start)..<Int(raw.end) }

    let state: TerminalCommand.State =
      switch raw.state {
      case GHOSTTY_SHELL_COMMAND_RUNNING: .running
      case GHOSTTY_SHELL_COMMAND_FINISHED: .finished
      default: .prompt
      }

    return TerminalCommand(
      result: result(raw.result), state: state, rows: rows(raw.rows), prompt: rows(raw.prompt),
      line: rows(raw.line), output: rows(raw.output), startsInView: raw.first_row_in_view,
      firstRowTextEnd: Int(raw.first_row_text_end))
  }

  private static func result(_ raw: ghostty_shell_command_result_s) -> TerminalCommandResult {
    TerminalCommandResult(
      number: TerminalCommandNumber(rawValue: raw.number),
      exitCode: raw.has_exit_code ? Int(raw.exit_code) : nil,
      duration: .nanoseconds(raw.duration))
  }

  func readCommand(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) throws(TerminalCommandReadError) -> TerminalCommandText {
    guard let surface else { throw .gone }

    return try Self.read(surface, number, part: part, from: position, maxRows: maxRows).get()
  }

  func copyCommand(_ number: TerminalCommandNumber, part: TerminalCommandPart)
    -> Task<TerminalCommandCopyOutcome, Never>
  {
    guard let gate else { return Task { .closed } }

    return copier.copy(number, part: part, from: GhosttyCommandReader(gate: gate))
  }

  /// One piece of a command's text. libghostty takes the terminal's lock for this piece only, and
  /// sends no message to the app, so a thread that holds the gate never waits for the main thread.
  fileprivate nonisolated static func read(
    _ surface: ghostty_surface_t, _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) -> Result<TerminalCommandText, TerminalCommandReadError> {
    var raw = ghostty_shell_command_text_s()
    let status = ghostty_surface_read_command(
      surface, number.rawValue,
      part == .line ? GHOSTTY_SHELL_COMMAND_PART_LINE : GHOSTTY_SHELL_COMMAND_PART_OUTPUT,
      position?.rawValue ?? 0, max(1, maxRows), &raw)

    switch status {
    case GHOSTTY_SHELL_COMMAND_READ_OK: break
    case GHOSTTY_SHELL_COMMAND_READ_GONE: return .failure(.gone)
    case GHOSTTY_SHELL_COMMAND_READ_LINE_UNKNOWN: return .failure(.lineUnknown)
    default: return .failure(.failed)
    }

    defer { ghostty_surface_free_command_text(surface, &raw) }

    let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(raw.text), count: raw.text_len)
    return .success(
      TerminalCommandText(
        text: String(decoding: bytes, as: UTF8.self),
        next: raw.next == 0 ? nil : TerminalCommandReadPosition(rawValue: raw.next),
        isTrimmed: raw.trimmed))
  }

  /// Notifications libghostty handed to the main queue that `receive` has not yet run. They are
  /// counted as lost when the surface closes first.
  nonisolated let notificationsHandedOver = OSAllocatedUnfairLock(initialState: 0)

  static func clamped(_ count: UInt64) -> Int { count > UInt64(Int.max) ? Int.max : Int(count) }

  /// Reports every notification this terminal lost that no drop report has carried yet. It covers
  /// the drops, the notifications still in libghostty's mailbox, and the ones already queued on the
  /// main queue. The count is taken, so a second call reports only what is new.
  ///
  /// It must run while the surface is still in libghostty's list and the handler is set. After
  /// either is gone, a drop report has nowhere to go.
  func reportNotificationDrops() {
    guard let surface else { return }

    let queued = notificationsHandedOver.withLock { value -> Int in
      defer { value = 0 }
      return value
    }

    let lost = Self.clamped(ghostty_surface_take_notification_drops(surface))
    let total = lost.addingReportingOverflow(queued)

    if total.partialValue > 0 {
      onEvent?(.notificationsDropped(count: total.overflow ? Int.max : total.partialValue))
    }
  }

  /// Tells the guard the child is done. Its pid may be handed on once the child is reaped, so the
  /// guard drops it when the session ends or closes.
  private func releaseGuard() {
    guard let registrar, let guardRegistration else { return }

    self.guardRegistration = nil
    registrar.unregister(guardRegistration)
  }

  func close() {
    guard let surface else { return }

    reportNotificationDrops()

    self.surface = nil
    onEvent = nil
    onContextMenu = nil

    // Waits for the piece a copy may be reading. The free below must not run under it.
    gate?.close()

    // Freeing the surface hangs the child up and waits until the child is gone. A stopped child
    // cannot act on the hangup until it continues, so the free would block the main thread. A
    // continue to a running group does nothing.
    if let child {
      _ = ProcessInspection.signalGroup(
        SIGCONT, leader: child.pid, startedMicroseconds: child.startedMicroseconds)
    }

    ghostty_surface_free(surface)
    releaseGuard()
    FrameCaptureLedger.shared.failAll(owner: ObjectIdentifier(self))
    Unmanaged.passUnretained(self).release()
  }

  func captureFrame(
    completion: @escaping @MainActor (Result<TerminalFrame, TerminalFrameFailure>) -> Void
  ) {
    guard let surface else {
      DispatchQueue.main.async { MainActor.assumeIsolated { completion(.failure(.failed)) } }
      return
    }

    let token = FrameCaptureLedger.shared.register(
      owner: ObjectIdentifier(self), completion: completion)

    if !ghostty_surface_capture_frame(
      surface, ghosttyFrameCallback, UnsafeMutableRawPointer(bitPattern: token))
    {
      FrameCaptureLedger.shared.finish(token: token, result: .failure(.failed))
    }
  }

  /// Runs one of libghostty's own actions by name. A test uses it for the actions that uniterm has no
  /// command for.
  @discardableResult
  func bindingAction(_ action: String) -> Bool {
    guard let surface else { return false }

    return ghostty_surface_binding_action(surface, action, UInt(action.utf8.count))
  }

  /// Whether libghostty would take this key as one of its own bindings. uniterm clears them all, so
  /// this stays false. It exists so a test can prove that.
  func isLibraryBinding(keyCode: UInt16, character: Character, mods: NSEvent.ModifierFlags) -> Bool
  {
    guard let surface else { return false }

    var key = ghostty_input_key_s()
    key.action = GHOSTTY_ACTION_PRESS
    key.keycode = UInt32(keyCode)
    key.mods = Self.mods(mods)
    key.consumed_mods = GHOSTTY_MODS_NONE
    key.unshifted_codepoint = character.unicodeScalars.first?.value ?? 0
    key.composing = false
    key.text = nil

    return ghostty_surface_key_is_binding(surface, key, nil)
  }

  // MARK: Callbacks

  func receive(_ notice: SurfaceNotice) {
    // Lets go of the replay's text once the terminal has all of it.
    if unshownReplay != nil { _ = replayStillShowing() }

    switch notice {
    case .title(let value):
      title = value
      onEvent?(.titleChanged(value))

    case .workingDirectory(let value):
      workingDirectory = value
      onEvent?(.workingDirectoryChanged(value))

    case .processStarted(let pid):
      // The fork has returned by the time libghostty reports the PID, so the child's record
      // exists. A child that has already exited reports no start time, and gets no identity, so
      // nothing can bind to it.
      guard let started = TerminalProcessIdentity.startTime(of: pid_t(pid)) else { return }

      if let microseconds = ProcessInspection.startTimeMicroseconds(of: pid_t(pid)) {
        child = (pid_t(pid), microseconds)

        if let registrar, guardRegistration == nil {
          guardRegistration = registrar.register(
            leader: pid_t(pid), startedMicroseconds: microseconds, kind: .terminal)
        }
      }

      onEvent?(
        .processStarted(
          TerminalProcessIdentity(
            pid: pid_t(pid), started: started, sessionGeneration: sessionGeneration)))

    case .notification(let title, let body):
      notificationsHandedOver.withLock { $0 = max(0, $0 - 1) }
      onEvent?(.notification(title: title, body: body))

    case .notificationDrops(let count):
      onEvent?(.notificationsDropped(count: Self.clamped(count)))

    case .commandFinished(let exitCode, let nanoseconds):
      onEvent?(.commandFinished(exitCode: exitCode, duration: .nanoseconds(nanoseconds)))

    case .commandsChanged:
      onEvent?(.commandsChanged)

    case .bell:
      onEvent?(.bell)

    case .mouseShape(let shape):
      switch shape {
      case .standard: cursor = .arrow
      case .text: cursor = .iBeam
      case .pointer: cursor = .pointingHand
      case .crosshair: cursor = .crosshair
      case .notAllowed: cursor = .operationNotAllowed
      }

      window?.invalidateCursorRects(for: self)

    case .cellSize(let width, let height):
      let scale = window?.backingScaleFactor ?? 1
      cellSize = CGSize(width: Double(width) / scale, height: Double(height) / scale)

      // The rows can stay the same while each one moves, which the patch's check does not report.
      onEvent?(.commandsChanged)

    case .configChanged:
      configChangeCount += 1

    case .linkHovered(let text):
      onEvent?(.linkHovered(text.isEmpty ? nil : text))

    case .linkOpenRequested(let text):
      onEvent?(.linkOpenRequested(text))

    case .remoteHost(let host):
      onEvent?(.remoteHostReported(host))

    case .exited:
      guard !hasExited else { return }

      hasExited = true
      releaseGuard()
      onEvent?(.exited)
    }
  }

  /// Answers a read without asking. libghostty still asks the confirm callback before it sends a
  /// program any clipboard data, so serving the text here with `confirmed` false is safe.
  ///
  /// Two kinds of read never reach that callback, so they are settled here. A paste event during
  /// the user's own paste gets the clipboard's type names. A Kitty read for anything but plain text
  /// is denied, since a Kitty read for the type names alone is sent no prompt.
  func answerClipboardRead(
    _ request: ClipboardRead, state: OpaqueToken
  ) -> ghostty_clipboard_read_result_e {
    guard let surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }

    if pasting && request.isListingOnly {
      complete(state, surface: surface, text: nil, available: pasteboardMIMETypes())
      return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    guard request.isPlainText else {
      ghostty_surface_deny_clipboard_request(surface, state.pointer)
      return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    // An empty clipboard tells a program only that there is no text. libghostty answers it
    // without a prompt, so a Kitty read learns that much.
    guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
      return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
    }

    complete(state, surface: surface, text: text, confirmed: false)
    return GHOSTTY_CLIPBOARD_READ_STARTED
  }

  /// A read of a controlled session that the user allowed for the session is answered at once.
  /// Every other read and unsafe paste asks. A read that arrives while another read's prompt waits
  /// is denied at once.
  func askAboutClipboard(
    kind: TerminalClipboardRequest.Kind, text: String, state: OpaqueToken
  ) {
    let asked = clipboardPolicy

    if kind == .read, asked.controlled, sessionAllowed.contains(.read) {
      answerClipboard(text: text, state: state, answer: .allowOnce, asked: asked)
      return
    }

    if kind == .read {
      guard onEvent != nil, asking.insert(.read).inserted else {
        denyClipboard(state: state)
        return
      }
    }

    let request = TerminalClipboardRequest(
      kind: kind, text: text, offersSession: kind == .read && asked.controlled
    ) { [weak self] answer in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          if kind == .read { self?.doneAsking(.read, under: asked) }
          self?.answerClipboard(text: text, state: state, answer: answer, asked: asked)
        }
      }
    }

    guard let onEvent else {
      denyClipboard(state: state)
      return
    }

    onEvent(.clipboardRequest(request))
  }

  /// A prompt asked under an older policy was already cleared when the policy changed, so its
  /// answer must not clear a prompt asked since.
  private func doneAsking(
    _ kind: TerminalClipboardRequest.Kind, under asked: TerminalClipboardPolicy
  ) {
    if clipboardPolicy == asked { asking.remove(kind) }
  }

  /// True when an answer given under `asked` still holds: the session is open and its policy has
  /// not changed. Anything else makes the answer a denial.
  private func stillCurrent(_ asked: TerminalClipboardPolicy) -> Bool {
    surface != nil && !hasExited && clipboardPolicy == asked
  }

  /// libghostty keeps every request until the embedder answers it. A denial sends an OSC 52 read
  /// empty data, a Kitty request an `EPERM` status, and a paste nothing.
  func denyClipboard(state: OpaqueToken) {
    guard let surface else { return }

    ghostty_surface_deny_clipboard_request(surface, state.pointer)
  }

  private func answerClipboard(
    text: String, state: OpaqueToken, answer: TerminalClipboardAnswer,
    asked: TerminalClipboardPolicy
  ) {
    guard answer != .deny, stillCurrent(asked), let surface else {
      denyClipboard(state: state)
      return
    }

    if answer == .allowForSession, asked.controlled { sessionAllowed.insert(.read) }

    complete(state, surface: surface, text: text, confirmed: true)
  }

  /// Every pointer handed to libghostty is borrowed for this call only.
  private func complete(
    _ state: OpaqueToken, surface: ghostty_surface_t, text: String?, available: [String] = [],
    confirmed: Bool = false
  ) {
    let availablePointers: [UnsafePointer<CChar>?] = available.map { UnsafePointer(strdup($0)) }
    defer {
      for pointer in availablePointers {
        free(UnsafeMutablePointer(mutating: pointer))
      }
    }

    ClipboardRead.plainText.withCString { mime in
      (text ?? "").withCString { data in
        var content = ghostty_clipboard_content_s(
          mime: mime, data: data, len: text?.utf8.count ?? 0)

        withUnsafePointer(to: &content) { contentPointer in
          availablePointers.withUnsafeBufferPointer { availableBuffer in
            var completion = ghostty_clipboard_complete_s(
              contents: text == nil ? nil : contentPointer,
              contents_len: text == nil ? 0 : 1,
              available: availableBuffer.baseAddress,
              available_len: availableBuffer.count,
              confirmed: confirmed,
              remember: false)

            ghostty_surface_complete_clipboard_request(surface, &completion, state.pointer)
          }
        }
      }
    }
  }

  /// The clipboard's types as MIME types, for a paste event. A type with no MIME equivalent is
  /// left out.
  private func pasteboardMIMETypes() -> [String] {
    var seen: Set<String> = []
    return (pasteboard.types ?? []).compactMap { type in
      guard let mime = UTType(type.rawValue)?.preferredMIMEType, seen.insert(mime).inserted
      else { return nil }

      return mime
    }
  }

  /// A copy the user made always lands. A program's OSC 52 write lands at once in an interactive
  /// session. In a controlled session it asks, unless the user allowed writes for the session. A
  /// write that arrives while another write's prompt waits is dropped. A denied or stale write
  /// leaves the clipboard as it was.
  func writeClipboard(_ text: String, fromProgram: Bool) {
    let asked = clipboardPolicy

    guard fromProgram, asked.controlled, !sessionAllowed.contains(.write) else {
      store(text)
      return
    }

    guard onEvent != nil, asking.insert(.write).inserted else { return }

    let request = TerminalClipboardRequest(kind: .write, text: text, offersSession: true) {
      [weak self] answer in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self?.doneAsking(.write, under: asked)
          self?.answerWrite(text: text, answer: answer, asked: asked)
        }
      }
    }

    onEvent?(.clipboardRequest(request))
  }

  private func answerWrite(
    text: String, answer: TerminalClipboardAnswer, asked: TerminalClipboardPolicy
  ) {
    guard answer != .deny, stillCurrent(asked) else { return }

    if answer == .allowForSession { sessionAllowed.insert(.write) }

    store(text)
  }

  private func store(_ text: String) {
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  // MARK: Menu actions

  @objc func copy(_ sender: Any?) { perform(.copy) }
  @objc func paste(_ sender: Any?) { perform(.paste) }
  @objc override func selectAll(_ sender: Any?) { perform(.selectAll) }
  @objc func increaseTerminalFontSize(_ sender: Any?) { perform(.increaseFontSize) }
  @objc func decreaseTerminalFontSize(_ sender: Any?) { perform(.decreaseFontSize) }
  @objc func resetTerminalFontSize(_ sender: Any?) { perform(.resetFontSize) }
  @objc func clearTerminalScreen(_ sender: Any?) { perform(.clearScreen) }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    guard let surface else { return false }

    if item.action == #selector(copy(_:)) {
      return ghostty_surface_has_selection(surface)
    }

    return true
  }

  // MARK: View

  override var acceptsFirstResponder: Bool { true }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    pushSize()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()

    if let window {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer?.contentsScale = window.backingScaleFactor
      CATransaction.commit()
    }

    pushScale()
    pushSize()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    for token in windowObservers {
      NotificationCenter.default.removeObserver(token)
    }
    windowObservers = []

    guard let window else {
      setFocused(false)
      return
    }

    let center = NotificationCenter.default
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.syncFocus() }
      }
      windowObservers.append(token)
    }

    let screenToken = center.addObserver(
      forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.syncDisplay() }
    }
    windowObservers.append(screenToken)

    syncDisplay()
    pushScale()
    pushSize()
    syncFocus()
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result { syncFocus() }
    return result
  }

  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result { setFocused(false) }
    return result
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: cursor)
  }

  override func updateTrackingAreas() {
    for area in trackingAreas {
      removeTrackingArea(area)
    }

    addTrackingArea(
      NSTrackingArea(
        rect: frame,
        options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
        owner: self, userInfo: nil))
  }

  private func syncFocus() {
    setFocused(window?.isKeyWindow == true && window?.firstResponder === self)
  }

  private func syncDisplay() {
    guard let surface, let screen = window?.screen,
      let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
    else { return }

    ghostty_surface_set_display_id(surface, number)
  }

  private func pushScale() {
    guard let surface, frame.width > 0, frame.height > 0 else { return }

    let backing = convertToBacking(frame)
    pushedScale = backing.height / frame.height
    ghostty_surface_set_content_scale(
      surface, backing.width / frame.width, backing.height / frame.height)
  }

  private func pushSize() {
    guard let surface, frame.width > 0, frame.height > 0 else { return }

    let scaled = convertToBacking(frame.size)
    ghostty_surface_set_size(surface, UInt32(scaled.width), UInt32(scaled.height))
  }

  // MARK: Mouse

  override func mouseDown(with event: NSEvent) {
    guard let surface else { return }

    if window?.firstResponder !== self { window?.makeFirstResponder(self) }

    Self.linkLog.debug(
      "press mods=\(self.pointerMods(event).rawValue, privacy: .public)")

    ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, pointerMods(event),
      mouseWritesNothing)
  }

  override func mouseUp(with event: NSEvent) {
    guard let surface else { return }

    Self.linkLog.debug(
      "release mods=\(self.pointerMods(event).rawValue, privacy: .public)")

    ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, pointerMods(event),
      mouseWritesNothing)
    ghostty_surface_mouse_pressure(surface, 0, 0)
  }

  override func rightMouseDown(with event: NSEvent) {
    guard let surface else { return super.rightMouseDown(with: event) }

    let consumed = ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, pointerMods(event),
      mouseWritesNothing)
    guard !consumed else { return }

    guard onContextMenu?(event) == true else { return super.rightMouseDown(with: event) }

    // The menu takes the release, so libghostty would hold the button down. The session may have
    // closed while the menu was up.
    if let surface = self.surface {
      ghostty_surface_mouse_button(
        surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, pointerMods(event),
        mouseWritesNothing)
    }
  }

  override func rightMouseUp(with event: NSEvent) {
    guard let surface else { return super.rightMouseUp(with: event) }

    let consumed = ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, pointerMods(event),
      mouseWritesNothing)
    if !consumed { super.rightMouseUp(with: event) }
  }

  override func otherMouseDown(with event: NSEvent) {
    guard let surface, acceptsInput else { return }

    ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_PRESS, Self.button(event.buttonNumber),
      pointerMods(event), mouseWritesNothing)
  }

  override func otherMouseUp(with event: NSEvent) {
    guard let surface, acceptsInput else { return }

    ghostty_surface_mouse_button(
      surface, GHOSTTY_MOUSE_RELEASE, Self.button(event.buttonNumber),
      pointerMods(event), mouseWritesNothing)
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    reportMouse(event)
  }

  override func mouseExited(with event: NSEvent) {
    guard let surface, NSEvent.pressedMouseButtons == 0 else { return }

    ghostty_surface_mouse_pos(
      surface, -1, -1, pointerMods(event), mouseWritesNothing)
  }

  override func mouseMoved(with event: NSEvent) { reportMouse(event) }
  override func mouseDragged(with event: NSEvent) { reportMouse(event) }
  override func rightMouseDragged(with event: NSEvent) { reportMouse(event) }
  override func otherMouseDragged(with event: NSEvent) { reportMouse(event) }

  /// The surface's own handlers report no position with a press, since a press inside the view
  /// follows the pointer's reports. A pointer beside the view was last reported as gone, so each
  /// event here sends its position first.
  ///
  /// A button or a drag from beside the view carries no Command. It lands in the first column, where
  /// a Command-click would open a link whose target the user was never shown.
  func forwardMouse(_ event: NSEvent) {
    withholdsCommand = event.type != .scrollWheel
    defer { withholdsCommand = false }

    switch event.type {
    case .leftMouseDown:
      movePointer(for: event)
      mouseDown(with: event)

    case .rightMouseDown:
      movePointer(for: event)
      rightMouseDown(with: event)

    case .otherMouseDown:
      movePointer(for: event)
      otherMouseDown(with: event)

    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      movePointer(for: event)

    case .leftMouseUp:
      movePointer(for: event)
      mouseUp(with: event)
      leaveIfBeside(event)

    case .rightMouseUp:
      movePointer(for: event)
      rightMouseUp(with: event)
      leaveIfBeside(event)

    case .otherMouseUp:
      movePointer(for: event)
      otherMouseUp(with: event)
      leaveIfBeside(event)

    case .scrollWheel:
      movePointer(for: event)
      scrollWheel(with: event)

      // A wheel during a drag leaves the pointer to the drag.
      if NSEvent.pressedMouseButtons == 0 { leaveIfBeside(event) }

    default:
      break
    }
  }

  private func pointerMods(_ event: NSEvent) -> ghostty_input_mods_e {
    let flags = event.modifierFlags

    return Self.mods(withholdsCommand ? flags.subtracting(.command) : flags)
  }

  private func movePointer(for event: NSEvent) {
    guard let surface else { return }

    let position = convert(event.locationInWindow, from: nil)

    ghostty_surface_mouse_pos(
      surface, max(0, position.x), frame.height - position.y, pointerMods(event),
      mouseWritesNothing)
  }

  /// An event from beside the view that is over leaves no pointer in it, so no link stays hovered.
  private func leaveIfBeside(_ event: NSEvent) {
    guard let surface, convert(event.locationInWindow, from: nil).x < 0 else { return }

    ghostty_surface_mouse_pos(
      surface, -1, -1, pointerMods(event), mouseWritesNothing)
  }

  private func reportMouse(_ event: NSEvent) {
    guard let surface else { return }

    let position = convert(event.locationInWindow, from: nil)
    let mods = Self.mods(event.modifierFlags)
    Self.linkLog.debug(
      "pointer x=\(position.x, privacy: .public) y=\(self.frame.height - position.y, privacy: .public) mods=\(mods.rawValue, privacy: .public) type=\(event.type.rawValue, privacy: .public)"
    )
    ghostty_surface_mouse_pos(
      surface, position.x, frame.height - position.y, mods, mouseWritesNothing)
  }

  /// Debug-level only, so it costs nothing in release and is not stored. It carries positions,
  /// modifier bits, and lengths, never the text of a link.
  private static let linkLog = Logger(subsystem: "dev.uniterm.app", category: "terminal-link")

  /// The bit of `ghostty_input_scroll_mods_t` that makes a scroll write nothing to the pty. A
  /// libghostty patch adds it.
  private static let scrollWritesNothing: Int32 = 1 << 4

  /// A scroll always goes to libghostty, since moving the view over the scrollback is not input.
  /// While the pane takes no input, the scroll carries the no-write bit. libghostty then drops the
  /// two scrolls that would write: the cursor keys of the alternate screen, and a mouse report.
  ///
  /// libghostty decides under its own lock. A check of the screen or the mouse mode from here
  /// could pass just before the child changes either.
  override func scrollWheel(with event: NSEvent) {
    guard let surface else { return }

    var x = event.scrollingDeltaX
    var y = event.scrollingDeltaY
    let precise = event.hasPreciseScrollingDeltas

    if precise {
      x *= 2
      y *= 2
    }

    let momentum: Int32
    switch event.momentumPhase {
    case .began: momentum = 1
    case .stationary: momentum = 2
    case .changed: momentum = 3
    case .ended: momentum = 4
    case .cancelled: momentum = 5
    case .mayBegin: momentum = 6
    default: momentum = 0
    }

    let mods = (precise ? 1 : 0) | (momentum << 1) | (acceptsInput ? 0 : Self.scrollWritesNothing)

    ghostty_surface_mouse_scroll(surface, x, y, mods)
  }

  // MARK: Keyboard

  /// Command-key events are never terminal bindings, since uniterm's menu owns them. This returns
  /// false so the menu gets them, and an event that no menu item takes comes back as a plain key
  /// down.
  ///
  /// Two control combinations are rewritten, because AppKit would otherwise use them for itself.
  /// Control-Return becomes a carriage return, and Control-slash becomes Control-underscore, which
  /// stops the beep.
  ///
  /// Upstream also replays an unmatched Command-key event through the text input system, so that
  /// Command-period reaches the terminal as Escape. uniterm leaves that replay out on purpose. The
  /// plain key down still reaches the program, with the super modifier set. A program on the kitty
  /// keyboard protocol reads it, and a legacy program reads nothing.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, focused, acceptsInput else { return false }

    let equivalent: String

    switch event.charactersIgnoringModifiers {
    case "\r":
      guard event.modifierFlags.contains(.control) else { return false }

      equivalent = "\r"

    case "/":
      guard event.modifierFlags.contains(.control),
        event.modifierFlags.isDisjoint(with: [.shift, .command, .option])
      else { return false }

      equivalent = "_"

    default:
      return false
    }

    guard
      let rewritten = NSEvent.keyEvent(
        with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
        timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
        characters: equivalent, charactersIgnoringModifiers: equivalent,
        isARepeat: event.isARepeat, keyCode: event.keyCode)
    else { return false }

    keyDown(with: rewritten)
    return true
  }

  override func keyDown(with event: NSEvent) {
    guard acceptsInput else { return }

    guard let surface else {
      interpretKeyEvents([event])
      return
    }

    let translated = ghostty_surface_key_translation_mods(surface, Self.mods(event.modifierFlags))
    let translatedFlags = Self.flags(translated)

    var translationMods = event.modifierFlags
    for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
      if translatedFlags.contains(flag) {
        translationMods.insert(flag)
      } else {
        translationMods.remove(flag)
      }
    }

    let translationEvent: NSEvent
    if translationMods == event.modifierFlags {
      translationEvent = event
    } else {
      translationEvent =
        NSEvent.keyEvent(
          with: event.type, location: event.locationInWindow, modifierFlags: translationMods,
          timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
          characters: event.characters(byApplyingModifiers: translationMods) ?? "",
          charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
          isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
    }

    let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

    keyTextAccumulator = []
    defer { keyTextAccumulator = nil }

    let hadMarkedText = markedText.length > 0
    let layoutBefore = hadMarkedText ? nil : KeyboardLayout.id

    interpretKeyEvents([translationEvent])

    // An event that switched the input source belongs to the input method, not to the terminal.
    if !hadMarkedText, layoutBefore != KeyboardLayout.id {
      return
    }

    syncPreedit(clearIfNeeded: hadMarkedText)

    if let texts = keyTextAccumulator, !texts.isEmpty {
      for text in texts {
        _ = sendKey(action, event: event, translationEvent: translationEvent, text: text)
      }
    } else {
      _ = sendKey(
        action, event: event, translationEvent: translationEvent,
        text: Self.characters(of: translationEvent),
        composing: markedText.length > 0 || hadMarkedText)
    }
  }

  override func keyUp(with event: NSEvent) {
    guard acceptsInput else { return }

    _ = sendKey(GHOSTTY_ACTION_RELEASE, event: event)
  }

  override func flagsChanged(with event: NSEvent) {
    guard acceptsInput else { return }

    Self.linkLog.debug(
      "flags mods=\(Self.mods(event.modifierFlags).rawValue, privacy: .public) key=\(event.keyCode, privacy: .public)"
    )

    let mask: UInt32

    switch event.keyCode {
    case 0x39: mask = GHOSTTY_MODS_CAPS.rawValue
    case 0x38, 0x3C: mask = GHOSTTY_MODS_SHIFT.rawValue
    case 0x3B, 0x3E: mask = GHOSTTY_MODS_CTRL.rawValue
    case 0x3A, 0x3D: mask = GHOSTTY_MODS_ALT.rawValue
    case 0x37, 0x36: mask = GHOSTTY_MODS_SUPER.rawValue
    default: return
    }

    if markedText.length > 0 { return }

    var action = GHOSTTY_ACTION_RELEASE
    if Self.mods(event.modifierFlags).rawValue & mask != 0 {
      let rawFlags = event.modifierFlags.rawValue
      let sidePressed: Bool

      switch event.keyCode {
      case 0x3C: sidePressed = rawFlags & UInt(NX_DEVICERSHIFTKEYMASK) != 0
      case 0x3E: sidePressed = rawFlags & UInt(NX_DEVICERCTLKEYMASK) != 0
      case 0x3D: sidePressed = rawFlags & UInt(NX_DEVICERALTKEYMASK) != 0
      case 0x36: sidePressed = rawFlags & UInt(NX_DEVICERCMDKEYMASK) != 0
      default: sidePressed = true
      }

      if sidePressed { action = GHOSTTY_ACTION_PRESS }
    }

    _ = sendKey(action, event: event)
  }

  /// The libghostty key event for an AppKit event, as plain numbers. Kept apart from the C struct
  /// so a test can check the translation without a surface.
  struct KeyFields: Equatable {
    var action: UInt32
    var keycode: UInt32
    var mods: UInt32
    var consumedMods: UInt32
    var unshiftedCodepoint: UInt32
    var text: String?
    var composing: Bool
  }

  /// Control and command never contribute to the text of a key, so they are not consumed. Every other
  /// modifier of the translation event is.
  static func keyFields(
    action: ghostty_input_action_e, event: NSEvent, translationEvent: NSEvent? = nil,
    text: String? = nil, composing: Bool = false
  ) -> KeyFields {
    var unshifted: UInt32 = 0
    if event.type == .keyDown || event.type == .keyUp,
      let scalar = event.characters(byApplyingModifiers: [])?.unicodeScalars.first
    {
      unshifted = scalar.value
    }

    let consumed = (translationEvent?.modifierFlags ?? event.modifierFlags).subtracting([
      .control, .command,
    ])

    var sendable: String?
    if let text, let first = text.utf8.first, first >= 0x20 {
      sendable = text
    }

    return KeyFields(
      action: action.rawValue, keycode: UInt32(event.keyCode),
      mods: mods(event.modifierFlags).rawValue, consumedMods: mods(consumed).rawValue,
      unshiftedCodepoint: unshifted, text: sendable, composing: composing)
  }

  private func sendKey(
    _ action: ghostty_input_action_e, event: NSEvent, translationEvent: NSEvent? = nil,
    text: String? = nil, composing: Bool = false
  ) -> Bool {
    guard let surface else { return false }

    let fields = Self.keyFields(
      action: action, event: event, translationEvent: translationEvent, text: text,
      composing: composing)

    var key = ghostty_input_key_s()
    key.action = ghostty_input_action_e(fields.action)
    key.keycode = fields.keycode
    key.mods = ghostty_input_mods_e(fields.mods)
    key.consumed_mods = ghostty_input_mods_e(fields.consumedMods)
    key.unshifted_codepoint = fields.unshiftedCodepoint
    key.composing = fields.composing
    key.text = nil

    if let text = fields.text {
      return text.withCString {
        key.text = $0
        return ghostty_surface_key(surface, key)
      }
    }

    return ghostty_surface_key(surface, key)
  }

  /// The text of a key event, without control characters and without private-use function key
  /// codes. libghostty encodes those itself.
  private static func characters(of event: NSEvent) -> String? {
    guard let characters = event.characters else { return nil }

    if characters.count == 1, let scalar = characters.unicodeScalars.first {
      if scalar.value < 0x20 {
        return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
      }

      if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
        return nil
      }
    }

    return characters
  }

  private static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var mods: UInt32 = GHOSTTY_MODS_NONE.rawValue

    if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
    if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
    if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
    if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
    if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }

    let raw = flags.rawValue
    if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
    if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
    if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
    if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }

    return ghostty_input_mods_e(mods)
  }

  private static func flags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []

    if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
    if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
    if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
    if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }

    return flags
  }

  private static func button(_ number: Int) -> ghostty_input_mouse_button_e {
    switch number {
    case 2: return GHOSTTY_MOUSE_MIDDLE
    case 3: return GHOSTTY_MOUSE_FOUR
    case 4: return GHOSTTY_MOUSE_FIVE
    case 5: return GHOSTTY_MOUSE_SIX
    case 6: return GHOSTTY_MOUSE_SEVEN
    case 7: return GHOSTTY_MOUSE_EIGHT
    case 8: return GHOSTTY_MOUSE_NINE
    case 9: return GHOSTTY_MOUSE_TEN
    case 10: return GHOSTTY_MOUSE_ELEVEN
    default: return GHOSTTY_MOUSE_UNKNOWN
    }
  }

  // MARK: Text input

  func hasMarkedText() -> Bool {
    markedText.length > 0
  }

  func markedRange() -> NSRange {
    markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange()
  }

  func selectedRange() -> NSRange {
    NSRange()
  }

  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    guard acceptsInput else { return }

    switch string {
    case let value as NSAttributedString:
      markedText = NSMutableAttributedString(attributedString: value)
    case let value as String: markedText = NSMutableAttributedString(string: value)
    default: return
    }

    if keyTextAccumulator == nil {
      syncPreedit()
    }
  }

  func unmarkText() {
    if markedText.length > 0 {
      markedText.mutableString.setString("")
      syncPreedit()
    }
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  func attributedSubstring(
    forProposedRange range: NSRange, actualRange: NSRangePointer?
  ) -> NSAttributedString? {
    nil
  }

  func characterIndex(for point: NSPoint) -> Int {
    0
  }

  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let surface else { return .zero }

    var x = 0.0
    var y = 0.0
    var width = Double(cellSize.width)
    var height = Double(cellSize.height)
    ghostty_surface_ime_point(surface, &x, &y, &width, &height)

    let rect = NSRect(x: x, y: frame.height - y, width: width, height: max(height, cellSize.height))
    let inWindow = convert(rect, to: nil)
    return window?.convertToScreen(inWindow) ?? inWindow
  }

  func insertText(_ string: Any, replacementRange: NSRange) {
    guard NSApp.currentEvent != nil, acceptsInput else { return }

    let text: String
    switch string {
    case let value as NSAttributedString: text = value.string
    case let value as String: text = value
    default: return
    }

    unmarkText()

    if var accumulator = keyTextAccumulator {
      accumulator.append(text)
      keyTextAccumulator = accumulator
      return
    }

    send(text: text)
  }

  /// A key that AppKit maps to an editing command has no text. The key event still goes to the
  /// terminal afterwards, so this only has to keep AppKit from beeping.
  override func doCommand(by selector: Selector) {}

  private func syncPreedit(clearIfNeeded: Bool = true) {
    guard let surface else { return }

    if markedText.length > 0 {
      let string = markedText.string
      ghostty_surface_preedit(surface, string, UInt(string.utf8.count))
    } else if clearIfNeeded {
      ghostty_surface_preedit(surface, nil, 0)
    }
  }

  // MARK: Accessibility

  override func isAccessibilityElement() -> Bool { true }

  override func accessibilityRole() -> NSAccessibility.Role? { .textArea }

  /// Focused while typed keys reach this terminal: its window is key and it is first responder.
  /// UI tests check it before they type.
  override func isAccessibilityFocused() -> Bool {
    window?.isKeyWindow == true && window?.firstResponder === self
  }

  /// The visible screen text. UI tests read the terminal's output through it.
  override func accessibilityValue() -> Any? {
    guard let surface else { return nil }

    func corner(_ coord: ghostty_point_coord_e) -> ghostty_point_s {
      ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: coord, x: 0, y: 0)
    }

    var text = ghostty_text_s()
    let selection = ghostty_selection_s(
      top_left: corner(GHOSTTY_POINT_COORD_TOP_LEFT),
      bottom_right: corner(GHOSTTY_POINT_COORD_BOTTOM_RIGHT), rectangle: false)
    guard ghostty_surface_read_text(surface, selection, &text) else { return nil }

    defer { ghostty_surface_free_text(surface, &text) }

    guard let pointer = text.text else { return nil }

    let bytes = UnsafeBufferPointer(
      start: UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self),
      count: min(Int(text.text_len), Self.maximumAccessibilityCharacters))
    return String(decoding: bytes, as: UTF8.self)
  }
}

extension GhosttySurfaceView: @preconcurrency NSTextInputClient {}

/// Reads commands through a surface's gate, so a read never outlives the surface.
struct GhosttyCommandReader: TerminalCommandReader {
  let gate: HandleGate<ghostty_surface_t>

  var isClosed: Bool { gate.isClosed }

  func read(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) -> Result<TerminalCommandText, TerminalCommandReadError> {
    gate.withHandle { surface in
      GhosttySurfaceView.read(surface, number, part: part, from: position, maxRows: maxRows)
    } ?? .failure(.gone)
  }
}
