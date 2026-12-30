import AppKit
import Darwin
import DirectoryResolution
import ProcessInspection
import Theme

/// What a terminal session starts. The directory and environment are applied to the child process.
///
/// The directory is a resolved one, which only the app's directory resolver makes. A raw path
/// cannot reach a session start, so libghostty never opens a directory nobody checked.
public struct TerminalLaunch: Sendable, Equatable {
  public var workingDirectory: ResolvedDirectory

  /// The folder the shell starts in when it cannot enter `workingDirectory`. It is the resolver's
  /// home. It travels in a surface field of its own, never in `environment`, and it never changes
  /// the child's `HOME`.
  ///
  /// libghostty checks the working directory again on its IO thread and in the child, and a mount
  /// can die after uniterm's check. Either place starts the shell here. When the child cannot
  /// enter this folder either, it starts in `/` and its `PWD` is `/`.
  public var fallbackDirectory: ResolvedDirectory
  public var environment: [String: String]

  /// The program and its arguments, or nil for the user's login shell. libghostty starts a program
  /// through `/bin/sh -c` with every word single-quoted, so no shell interprets the user's text.
  ///
  /// libghostty picks shell integration from the first word of the command. The quotes keep that
  /// word from reading as `zsh` or `fish`, so a program launch gets no integration scripts. It
  /// still inherits `GHOSTTY_SHELL_FEATURES`, which libghostty sets for every child.
  public var program: [String]?

  /// Output the terminal shows before the login shell starts, such as a closed tab's earlier
  /// output, with the commands it marks again. A program launch ignores it. See
  /// `ScrollbackText.prepared`.
  public var replay: TerminalScrollback?

  /// Starts the user's default login shell, from `$SHELL` or the passwd entry. The launch reports
  /// uniterm as the terminal program. A variable in `environment` replaces that.
  public static func loginShell(
    workingDirectory: ResolvedDirectory, fallbackDirectory: ResolvedDirectory,
    environment: [String: String] = [:], replay: TerminalScrollback? = nil,
    version: String = TerminalIdentity.bundleVersion
  ) -> TerminalLaunch {
    TerminalLaunch(
      workingDirectory: workingDirectory, fallbackDirectory: fallbackDirectory,
      environment: TerminalIdentity.environment(version: version).merging(environment) { $1 },
      program: nil, replay: replay)
  }

  /// Starts one program. The words are the program and its arguments, exactly as given.
  ///
  /// A program that is `ssh`, by name or by path, gets `TERM=xterm-256color`. Ghostty's `ssh-env`
  /// fallback lives in the shell integration, which a program launch bypasses. A host without the
  /// `xterm-ghostty` terminfo entry would otherwise break the remote session. Other routes to a
  /// remote host, such as `mosh` or a wrapper script, are not covered.
  public static func program(
    _ words: [String], workingDirectory: ResolvedDirectory, fallbackDirectory: ResolvedDirectory,
    environment: [String: String] = [:], version: String = TerminalIdentity.bundleVersion
  ) -> TerminalLaunch {
    var environment = TerminalIdentity.environment(version: version).merging(environment) { $1 }

    if let name = words.first.map({ ($0 as NSString).lastPathComponent }), name == "ssh" {
      environment["TERM"] = "xterm-256color"
    }

    return TerminalLaunch(
      workingDirectory: workingDirectory, fallbackDirectory: fallbackDirectory,
      environment: environment, program: words, replay: nil)
  }
}

/// A terminal action that uniterm's own key bindings and menus call.
public enum TerminalAction: Sendable, Equatable, CaseIterable {
  case copy
  case paste
  case selectAll
  case increaseFontSize
  case decreaseFontSize
  case resetFontSize
  case clearScreen
}

public struct TerminalGridSize: Sendable, Equatable {
  public var columns: Int
  public var rows: Int

  public init(columns: Int, rows: Int) {
    self.columns = columns
    self.rows = rows
  }
}

/// Where a session draws its grid inside its view, in points.
public struct TerminalGridGeometry: Sendable, Equatable {
  public let cellSize: CGSize

  /// The top left corner of the first cell, measured from the top left of the view.
  public let origin: CGPoint

  public init(cellSize: CGSize, origin: CGPoint) {
    self.cellSize = cellSize
    self.origin = origin
  }

  /// The top of a row, counted from the top of the view.
  public func top(ofRow row: Int) -> CGFloat {
    origin.y + CGFloat(row) * cellSize.height
  }
}

/// How a session treats programmatic clipboard use. The host sets it per session, before the
/// session starts and before any change to the pane's control takes effect.
///
/// An interactive session asks before an OSC 52 read and lets an OSC 52 write through. A
/// controlled session asks before both, and its prompt can allow the rest of the session. Kitty
/// clipboard requests are denied either way, and the user's own copy and paste never ask.
public struct TerminalClipboardPolicy: Sendable, Equatable {
  public var controlled: Bool

  /// The pane's authority generation. A prompt answered under another generation is stale and
  /// counts as a denial.
  public var generation: UInt64

  public init(controlled: Bool, generation: UInt64) {
    self.controlled = controlled
    self.generation = generation
  }

  public static let interactive = TerminalClipboardPolicy(controlled: false, generation: 0)
}

/// The user's answer to a clipboard request.
public enum TerminalClipboardAnswer: Sendable, Equatable {
  case deny
  case allowOnce

  /// Allows this request and later ones of the same kind for the rest of the session, under the
  /// same policy. Only a request that `offersSession` honors it. Any other treats it as once.
  case allowForSession
}

/// A request from the program in the terminal to use the clipboard. The user's answer completes it
/// exactly once. A request that is dropped without an answer stays unanswered.
public final class TerminalClipboardRequest: @unchecked Sendable {
  public enum Kind: Sendable, Equatable {
    /// A program asked to read the clipboard with OSC 52. The text is what it would receive.
    case read
    /// A paste that libghostty judged unsafe.
    case unsafePaste
    /// A program in a controlled session asked to write the clipboard with OSC 52. The text is
    /// what it would write.
    case write
  }

  public let kind: Kind
  public let text: String

  /// True when the session is controlled, so the prompt may offer this-session permission. It
  /// covers every program in the terminal session, which is all an escape sequence can name.
  public let offersSession: Bool

  private let lock = NSLock()
  private var completion: (@Sendable (TerminalClipboardAnswer) -> Void)?

  init(
    kind: Kind, text: String, offersSession: Bool = false,
    completion: @escaping @Sendable (TerminalClipboardAnswer) -> Void
  ) {
    self.kind = kind
    self.text = text
    self.offersSession = offersSession
    self.completion = completion
  }

  /// Answers the request. A second call does nothing.
  public func resolve(_ answer: TerminalClipboardAnswer) {
    lock.lock()
    let completion = self.completion
    self.completion = nil
    lock.unlock()

    completion?(answer)
  }

  /// Allows the one request, or denies it.
  public func resolve(allow: Bool) {
    resolve(allow ? .allowOnce : .deny)
  }
}

/// The process a terminal session spawned: its PID, the second it started, and the session's
/// generation within its surface. The PID alone can be reused, so the start time tells a later
/// process with the same PID apart.
public struct TerminalProcessIdentity: Sendable, Equatable {
  public let pid: pid_t
  public let started: Int
  public let sessionGeneration: UInt64

  public init(pid: pid_t, started: Int, sessionGeneration: UInt64) {
    self.pid = pid
    self.started = started
    self.sessionGeneration = sessionGeneration
  }

  static func startTime(of pid: pid_t) -> Int? {
    ProcessInspection.startTime(of: pid)
  }
}

/// Something that happened in the terminal. The session reports it on the main actor.
public enum TerminalEvent: Sendable {
  case titleChanged(String)

  /// The shell reported its directory with OSC 7. The value is a path. It is nil when the reported
  /// path is not valid UTF-8, so the directory is not known.
  case workingDirectoryChanged(String?)

  /// The session's child process started. The identity names the process libghostty spawned,
  /// never one a program claims. It arrives on the main actor shortly after the session starts,
  /// so no identity exists at launch.
  case processStarted(TerminalProcessIdentity)

  /// The shell reported that a command ended, with OSC 133. This is the only prompt mark that
  /// libghostty passes to its embedder. Whether the cursor sits at a prompt is answered by
  /// `isRunningSomething`.
  case commandFinished(exitCode: Int?, duration: Duration)

  /// The commands in view, or their results, may have changed. `commands()` gives them as they are
  /// by then. A program that takes the alternate screen causes one, and one more when it gives the
  /// screen back. What it does in between causes none. A change of the text size causes one too,
  /// since every row then moves.
  case commandsChanged

  /// With Command held, the pointer moved onto a link, or off it. The text is the link's target for
  /// an OSC 8 hyperlink, and the text on screen for any other link, so a hyperlink's text can differ
  /// from it. Nothing is looked up for it. A program chose it.
  case linkHovered(String?)

  /// The user clicked a link with Command held. The text is the same kind as the hover's, and nil
  /// when the link is not valid UTF-8. The engine opens nothing, so the owner decides what the click
  /// does.
  case linkOpenRequested(String?)

  /// A program reported a working directory that names another host with OSC 7. The engine does not
  /// adopt it, and `workingDirectory` keeps its value.
  case remoteHostReported(String)

  /// A program sent OSC 9 or OSC 777.
  case notification(title: String, body: String)

  /// A terminal's notifications went past its bound and were dropped. The count is only a count.
  /// It arrives once the terminal goes quiet, and again as the terminal closes, where it also
  /// counts the notifications that never reached the receiver.
  case notificationsDropped(count: Int)

  case clipboardRequest(TerminalClipboardRequest)
  case bell

  /// The child process ended. The session is spent and needs `close()`.
  case exited
}

/// One terminal session: a child process on a pty, drawn into a view.
///
/// This is uniterm's boundary with the terminal engine. No engine type appears in it. The session
/// level is the only level that works, since the engine spawns the child and owns the pty.
@MainActor
public protocol TerminalSession: AnyObject {
  var view: NSView { get }

  var onEvent: (@MainActor (TerminalEvent) -> Void)? { get set }

  var title: String { get }
  var workingDirectory: String? { get }
  var gridSize: TerminalGridSize { get }

  /// Where the grid is drawn in the view. Nil when the session cannot tell, or is closed.
  var gridGeometry: TerminalGridGeometry? { get }

  /// True unless the cursor sits at an idle shell prompt. Shell integration marks the prompt with
  /// OSC 133. A shell without those marks always reads as running.
  var isRunningSomething: Bool { get }

  var hasExited: Bool { get }

  /// Sends text to the child the way a paste does. A shell with bracketed paste does not run a pasted
  /// newline. Real key presses reach the child through the hosted view.
  func send(text: String)

  /// False while the pane takes no input for the child: a typed key, a paste, dragged text, and
  /// composed text are all dropped. Scrolling, selection, and copy still work.
  var acceptsInput: Bool { get set }

  func perform(_ action: TerminalAction)

  /// Takes a mouse or wheel event that a view beside this one received, such as a click on the
  /// gutter. A pointer left of the view counts as one at its left edge.
  func forwardMouse(_ event: NSEvent)

  /// Sets the view's size in points. The child sees the new grid size.
  func resize(to size: CGSize)

  func setFocused(_ focused: Bool)

  /// Tells the renderer whether the view can be seen.
  func setVisible(_ visible: Bool)

  /// How the session treats programmatic clipboard use now.
  var clipboardPolicy: TerminalClipboardPolicy { get }

  /// Replaces the session's clipboard policy. It applies to every request answered from now on,
  /// including one already waiting for the user, whose answer is then stale if the generation or
  /// the mode changed. A session permission the user gave ends with the old policy.
  func setClipboardPolicy(_ policy: TerminalClipboardPolicy)

  /// The screen and its scrollback as plain text, prepared by `ScrollbackText.prepared`. Colors and
  /// other attributes are lost. While a program such as vim uses the alternate screen, this is that
  /// screen. While the session's replay is still being shown, it is the replay. Nil when there is no
  /// text.
  ///
  /// The app saves through `scrollbackWithCommands`, and nothing in it calls this. Tests read a
  /// session's text here, and measure what the text alone costs.
  func scrollbackText() -> String?

  /// `scrollbackText` with where each command is in it, read under one lock. No commands come with
  /// the alternate screen's text. It walks the whole scrollback.
  func scrollbackWithCommands() -> TerminalScrollback?

  /// The earlier output the launch asked the session to show, when the session started without
  /// it, such as when its replay file could not be written. Nil when the output was shown, or none
  /// was asked for. The session's scrollback never holds it, so the owner keeps it.
  var undeliveredReplay: TerminalScrollback? { get }

  /// The shell commands in view and their results. It reads only the rows in view, so its cost does
  /// not grow with the scrollback. Nil when the session cannot tell, or is closed.
  func commands() -> TerminalCommands?

  /// Scrolls to the nearest prompt that way and returns its command. It starts from the command
  /// `from` while that one still has rows, and otherwise from the top of the view. From a view at
  /// the bottom with no such command, a jump back lands on the newest command that ran or runs, and
  /// a jump forward goes nowhere.
  ///
  /// Nil when no prompt lies that way, the shell has marked none, or a program holds the alternate
  /// screen.
  ///
  /// Only the view moves. Nothing is written to the child, and the selection stays.
  func jumpToCommand(_ direction: TerminalCommandJump, from: TerminalCommandNumber?)
    -> TerminalCommandNumber?

  /// Reads a command's line, or the next `maxRows` rows of its output, from the primary screen. It
  /// works while a program holds the alternate screen too.
  ///
  /// An output can be as large as the scrollback, so it comes in pieces and the terminal runs on in
  /// between. Pass nil for the first piece, then each piece's `next`. `maxRows` applies to output
  /// only. A line comes whole.
  func readCommand(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) throws(TerminalCommandReadError) -> TerminalCommandText

  /// Copies a command's line, or its whole output, to the clipboard. Blank lines at the end are left
  /// out. The output is read off the main thread in pieces, so a large one never holds the main
  /// thread, and the output of a running command ends where it stood when the copy began.
  ///
  /// Nothing is written when another write reached the clipboard after this call, or when a newer
  /// copy began or the session closed first.
  func copyCommand(_ number: TerminalCommandNumber, part: TerminalCommandPart)
    -> Task<TerminalCommandCopyOutcome, Never>

  /// Asked for a right-click that the program in the terminal does not take. A handler that answers
  /// true has shown a menu, and the click goes no further.
  var onContextMenu: (@MainActor (NSEvent) -> Bool)? { get set }

  /// Draws the session's current frame and hands it back. It returns before the frame is done. The
  /// completion runs once on the main actor.
  ///
  /// The frame is current, not the last one shown. The terminal brings its cells up to date and
  /// draws again, so a session that is hidden, or whose output changed while it was hidden, gives
  /// what the screen would show. A session with no size gives `empty`. The image is in pixels, at
  /// the view's backing scale.
  func captureFrame(
    completion: @escaping @MainActor (Result<TerminalFrame, TerminalFrameFailure>) -> Void)

  /// Reports the notifications this session lost and no report has carried yet, as one
  /// `notificationsDropped` event. The app calls it as it quits, where no terminal view closes. A
  /// second call reports only what is new. A session with no bound has nothing to report.
  func reportNotificationDrops()

  /// Hangs up the child and releases the session. The session is unusable afterwards.
  func close()
}

extension TerminalSession {
  public func reportNotificationDrops() {}

  /// A session that takes no replay has none to hand back.
  public var undeliveredReplay: TerminalScrollback? { nil }

  /// A session that knows no commands keeps its text.
  public func scrollbackWithCommands() -> TerminalScrollback? {
    scrollbackText().map { TerminalScrollback(text: $0) }
  }

  public func commands() -> TerminalCommands? { nil }

  public func jumpToCommand(_ direction: TerminalCommandJump, from: TerminalCommandNumber?)
    -> TerminalCommandNumber?
  { nil }

  public var gridGeometry: TerminalGridGeometry? { nil }

  public var onContextMenu: (@MainActor (NSEvent) -> Bool)? {
    get { nil }
    set {}
  }

  public func copyCommand(_ number: TerminalCommandNumber, part: TerminalCommandPart)
    -> Task<TerminalCommandCopyOutcome, Never>
  {
    Task { .gone }
  }

  public func forwardMouse(_ event: NSEvent) {}

  public func readCommand(
    _ number: TerminalCommandNumber, part: TerminalCommandPart,
    from position: TerminalCommandReadPosition?, maxRows: Int
  ) throws(TerminalCommandReadError) -> TerminalCommandText {
    throw .gone
  }

  /// A session that cannot read its frame back says so, on a later turn of the main actor, so the
  /// completion never runs before the call returns. The libghostty session overrides this.
  public func captureFrame(
    completion: @escaping @MainActor (Result<TerminalFrame, TerminalFrameFailure>) -> Void
  ) {
    DispatchQueue.main.async { MainActor.assumeIsolated { completion(.failure(.unsupported)) } }
  }
}

/// One drawn frame of a terminal session.
public struct TerminalFrame: @unchecked Sendable {
  /// BGRA pixels in the display's color space. The image is immutable.
  public let image: CGImage

  public init(image: CGImage) {
    self.image = image
  }
}

/// Why a session gave no frame.
public enum TerminalFrameFailure: Error, Sendable, Equatable {
  /// The session has no size, no display, or is gone, so there is nothing to draw.
  case empty

  /// The draw failed, or the session closed before it finished.
  case failed

  /// The frame would hold more pixels than a capture may.
  case tooLarge

  /// The session cannot read its frame back.
  case unsupported
}

/// The space a session's view will fill: its size in points, and its window's backing scale.
public struct TerminalArea: Sendable, Equatable {
  public let size: CGSize
  public let scale: CGFloat

  public init(size: CGSize, scale: CGFloat) {
    self.size = size
    self.scale = scale
  }

  /// The area of `size` inside `view`. The scale is that of the view's own window, which may sit on
  /// another display than the main one. A view in no window takes the main display's.
  @MainActor
  public init(size: CGSize, in view: NSView) {
    self.init(
      size: size,
      scale: view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
  }

  /// The whole of `view`.
  @MainActor
  public init(filling view: NSView) {
    self.init(size: view.bounds.size, in: view)
  }

  /// True when there is no space to draw in, as in a pane that was never laid out.
  public var isEmpty: Bool { size.width <= 0 || size.height <= 0 }
}

/// Owns the engine and makes sessions.
@MainActor
public protocol TerminalEngine: AnyObject {
  /// Makes a session that runs `launch`. The clipboard policy is in place before the child can
  /// write any output, so its first escape sequence already meets it.
  ///
  /// The child starts on the grid that fits `area`. Pass the area the view is about to fill. A later
  /// resize reaches the child late, and a child that draws once before it arrives never draws the
  /// rest. An empty area starts the child on a grid of the engine's choice.
  func makeSession(
    launch: TerminalLaunch, clipboardPolicy: TerminalClipboardPolicy, area: TerminalArea
  ) throws -> any TerminalSession

  /// Updates the palette of every running session, and of sessions made later.
  func apply(palette: ThemePalette) throws

  /// True when any running session is running something.
  var anySessionRunningSomething: Bool { get }
}

/// The menu actions that the focused terminal answers. A menu item with a nil target finds them on
/// the first responder, so uniterm's menu owns the key bindings and the terminal only reacts.
@MainActor @objc public protocol TerminalMenuActions {
  func copy(_ sender: Any?)
  func paste(_ sender: Any?)
  func selectAll(_ sender: Any?)
  func increaseTerminalFontSize(_ sender: Any?)
  func decreaseTerminalFontSize(_ sender: Any?)
  func resetTerminalFontSize(_ sender: Any?)
  func clearTerminalScreen(_ sender: Any?)
}
