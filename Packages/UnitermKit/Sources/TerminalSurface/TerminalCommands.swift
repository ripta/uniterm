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

/// Where one command sits in saved output, so a later session can mark it again. Every offset counts
/// bytes of the text's UTF-8 from its start.
public struct TerminalSavedCommand: Sendable, Equatable, Codable {
  /// The start of the line its prompt starts on.
  public var prompt: Int

  /// Where typed text starts and where it stops, in turn, between the prompt and the output.
  public var input: [Int]

  /// Where the output starts. Nil for a prompt that ran nothing.
  public var output: Int?

  /// Where the output ends.
  public var end: Int

  /// Where rows that belong to no command start, after this one's, such as what a later session
  /// wrote before its first prompt. Nil when the command's rows run to the next prompt.
  public var release: Int?

  /// Nil when the shell reported no code, such as for a command still running at the save.
  public var exitCode: Int?

  /// How long it ran, or had run at the save.
  public var nanoseconds: UInt64

  /// The command line the shell sent, or nil when it sent none.
  public var line: String?

  public init(
    prompt: Int, input: [Int] = [], output: Int? = nil, end: Int, release: Int? = nil,
    exitCode: Int? = nil, nanoseconds: UInt64 = 0, line: String? = nil
  ) {
    self.prompt = prompt
    self.input = input
    self.output = output
    self.end = end
    self.release = release
    self.exitCode = exitCode
    self.nanoseconds = nanoseconds
    self.line = line
  }
}

/// A terminal's output as plain text, with where each command is in it.
public struct TerminalScrollback: Sendable, Equatable {
  public var text: String

  /// In the order of the text. Empty for output with no marks, which shows as plain text.
  public var commands: [TerminalSavedCommand]

  public init(text: String, commands: [TerminalSavedCommand] = []) {
    self.text = text
    self.commands = commands
  }

  /// This output followed by `later`, with each of `later`'s commands moved past this text. This
  /// text ends its last line first, so a prompt of `later` still starts a line. This text's last
  /// command gives up the rows after it, which are `later`'s.
  public func followed(by later: TerminalScrollback) -> TerminalScrollback {
    var text = self.text

    if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }

    let shift = text.utf8.count
    var earlier = commands

    if let last = earlier.indices.last, earlier[last].release == nil {
      earlier[last].release = shift
    }

    let moved = later.commands.map { command in
      var command = command

      command.prompt += shift
      command.input = command.input.map { $0 + shift }
      command.output = command.output.map { $0 + shift }
      command.end += shift
      command.release = command.release.map { $0 + shift }

      return command
    }

    return TerminalScrollback(text: text + later.text, commands: earlier + moved)
  }

  /// True when the commands fit the text: in order, not overlapping, each offset inside the text
  /// and between two characters, and each prompt at the start of a line. A replay marks nothing
  /// otherwise, since a mark in a wrong place gives a wrong result.
  public var commandsFitText: Bool { fits(pastEnd: false) }

  /// `pastEnd` lets an offset point past the text, as the terminal does for the line after its
  /// last one.
  func fits(pastEnd: Bool) -> Bool {
    let bytes = Array(text.utf8)
    let count = bytes.count
    var previous = 0

    // Each offset in turn, without a list built for each command, since a save checks them all.
    func follows(_ offset: Int) -> Bool {
      guard offset >= previous, pastEnd || offset <= count else { return false }

      previous = offset

      // A byte that continues a character starts with the bits 10.
      return offset >= count || bytes[offset] & 0xC0 != 0x80
    }

    for command in commands {
      guard follows(command.prompt), command.input.allSatisfy(follows),
        command.output.map(follows) ?? true, follows(command.end),
        command.release.map(follows) ?? true
      else { return false }

      if command.prompt > 0, command.prompt <= count,
        bytes[command.prompt - 1] != UInt8(ascii: "\n")
      {
        return false
      }

      if let code = command.exitCode, Int32(exactly: code) == nil { return false }
    }

    return true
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

/// Where a read of a command goes on. Only the session that made it can use it. The session keeps
/// one, so a newer output read that comes in more than one piece ends it.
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
