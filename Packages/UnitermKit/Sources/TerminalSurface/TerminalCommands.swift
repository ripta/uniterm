import Foundation

/// Names one shell command of one terminal session. A session never uses a number twice, so a
/// number taken before a clear or a reset finds nothing afterwards.
public struct TerminalCommandNumber: Hashable, Sendable {
  public let rawValue: UInt32

  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }
}

/// How one command went.
public struct TerminalCommandResult: Sendable, Equatable {
  public let number: TerminalCommandNumber

  /// What the shell reported, not capped to a byte. Nil while the command runs, and when the shell
  /// reported its end with no code.
  public let exitCode: Int?

  /// How long the command ran, or has run so far.
  public let duration: Duration

  public init(number: TerminalCommandNumber, exitCode: Int?, duration: Duration) {
    self.number = number
    self.exitCode = exitCode
    self.duration = duration
  }
}

/// One shell command with rows in view, from its prompt to the row above the next prompt.
///
/// Rows count from the top of the view. A range with nothing in view is empty.
public struct TerminalCommand: Sendable, Equatable {
  public enum State: Sendable, Equatable {
    /// A prompt that has run nothing.
    case prompt
    case running
    case finished
  }

  public let result: TerminalCommandResult
  public let state: State

  /// Every row of the command in view.
  public let rows: Range<Int>

  /// The rows of the prompt that hold no typed text.
  public let prompt: Range<Int>

  /// The rows with typed text. The first of them can start with the prompt. Empty for a shell that
  /// does not mark where typing starts, such as fish, where `prompt` holds the typed text too.
  public let line: Range<Int>
  public let output: Range<Int>

  /// True when the first of `rows` is the command's own first row, not only the first in view.
  public let startsInView: Bool

  /// The column after the last text on the first of `rows`.
  public let firstRowTextEnd: Int

  public var number: TerminalCommandNumber { result.number }

  public init(
    result: TerminalCommandResult, state: State, rows: Range<Int>, prompt: Range<Int>,
    line: Range<Int>, output: Range<Int>, startsInView: Bool, firstRowTextEnd: Int
  ) {
    self.result = result
    self.state = state
    self.rows = rows
    self.prompt = prompt
    self.line = line
    self.output = output
    self.startsInView = startsInView
    self.firstRowTextEnd = firstRowTextEnd
  }
}

/// What a session knows about its shell's commands at one moment.
public struct TerminalCommands: Sendable, Equatable {
  /// The commands in view, from the top. Empty on the alternate screen.
  public let visible: [TerminalCommand]

  /// The command that finished last. Its rows may be gone.
  public let lastFinished: TerminalCommandResult?

  /// False until the shell marks a prompt. A shell with no integration never does.
  public let hasMarks: Bool

  /// True while a program such as vim holds the alternate screen.
  public let isAlternateScreen: Bool

  /// How many commands the shell has started. It only grows, so a change means one started, even
  /// one that is nowhere in view.
  public let startedCount: UInt64

  public init(
    visible: [TerminalCommand], lastFinished: TerminalCommandResult?, hasMarks: Bool,
    isAlternateScreen: Bool, startedCount: UInt64 = 0
  ) {
    self.startedCount = startedCount
    self.visible = visible
    self.lastFinished = lastFinished
    self.hasMarks = hasMarks
    self.isAlternateScreen = isAlternateScreen
  }
}

/// Which way a jump goes from where it starts.
public enum TerminalCommandJump: Sendable, Equatable {
  case previous
  case next
}

public enum TerminalCommandPart: Sendable, Equatable {
  /// The command line as it was typed.
  case line

  /// What the command printed.
  case output
}

/// Where a read of a command goes on. Only the session that made it can use it, and a newer read
/// ends it.
public struct TerminalCommandReadPosition: Sendable, Equatable {
  let rawValue: UInt64
}

/// Some rows of a command's text.
public struct TerminalCommandText: Sendable, Equatable {
  public let text: String

  /// Nil once the text is complete.
  public let next: TerminalCommandReadPosition?

  /// True when scrollback no longer holds the start of the text.
  public let isTrimmed: Bool
}

/// How a copy of a command's line or output to the clipboard went. Only `copied` wrote it.
public enum TerminalCommandCopyOutcome: Sendable, Equatable {
  /// `trimmed` says that scrollback no longer held the start of the text, so what was left of it
  /// was copied.
  case copied(trimmed: Bool)

  /// A newer copy took its place.
  case superseded

  /// Something else wrote the clipboard after the copy began.
  case clipboardChanged

  /// No row holds the command.
  case gone

  /// The command printed nothing.
  case nothingToCopy

  /// The prompt ran nothing, or its shell never told what the line was.
  case lineUnknown

  /// The session closed.
  case closed

  /// The text could not be read, or the clipboard did not take it.
  case failed
}

/// Why a command could not be read.
public enum TerminalCommandReadError: Error, Sendable, Equatable {
  /// No row holds the command, the session is closed, or a newer read replaced this one.
  case gone

  /// The prompt ran nothing, or its shell never told what the line was.
  case lineUnknown

  /// The engine ran out of memory.
  case failed
}
