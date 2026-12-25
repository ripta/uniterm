import CoreGraphics
import TerminalSurface

/// How a command's stripe reads. Each has its own color, and only a failure has its own width, so a
/// failure does not rest on color alone.
enum CommandStripeStyle: Equatable {
  case succeeded
  case failed
  case noExitCode
  case running

  /// Nil for a prompt that has run nothing, which has no stripe.
  init?(_ command: TerminalCommand) {
    switch command.state {
    case .prompt: return nil
    case .running: self = .running
    case .finished:
      switch command.result.exitCode {
      case nil: self = .noExitCode
      case 0: self = .succeeded
      default: self = .failed
      }
    }
  }

  var width: CGFloat { self == .failed ? 5 : 3 }
}

struct CommandStripe: Equatable {
  let number: TerminalCommandNumber
  let style: CommandStripeStyle

  /// In the gutter's coordinates, whose top is the top of the session's view.
  let frame: CGRect

  static let leading: CGFloat = 1

  /// The space left below a stripe, so two neighbors of one color read as two commands.
  static let spacing: CGFloat = 1

  static func layout(
    _ commands: TerminalCommands, in geometry: TerminalGridGeometry
  ) -> [CommandStripe] {
    guard !commands.isAlternateScreen else { return [] }

    return commands.visible.compactMap { command in
      guard let style = CommandStripeStyle(command), !command.rows.isEmpty else { return nil }

      let height = CGFloat(command.rows.count) * geometry.cellSize.height

      return CommandStripe(
        number: command.number, style: style,
        frame: CGRect(
          x: leading, y: geometry.top(ofRow: command.rows.lowerBound), width: style.width,
          height: max(1, height - spacing)))
    }
  }
}

extension TerminalCommands {
  /// The command whose rows hold the point `y` points down the view. A prompt that has run nothing
  /// is none.
  func command(atY y: CGFloat, in geometry: TerminalGridGeometry) -> TerminalCommand? {
    guard geometry.cellSize.height > 0 else { return nil }

    let row = ((y - geometry.origin.y) / geometry.cellSize.height).rounded(.down)

    guard row >= 0, row < CGFloat(Int32.max) else { return nil }

    return visible.first { $0.rows.contains(Int(row)) && $0.state != .prompt }
  }

  /// Whether the command's own first row is in view, which is what keeps it a jump's target.
  func showsStart(of number: TerminalCommandNumber) -> Bool {
    visible.contains { $0.number == number && $0.startsInView && !$0.rows.isEmpty }
  }
}

/// The arrowhead beside the prompt a jump landed on. It is drawn over the gutter's whole width and
/// over the stripe, which keeps its color. A prompt that has run nothing has one too.
struct CommandJumpMark: Equatable {
  let number: TerminalCommandNumber

  /// In the gutter's coordinates, as tall as the prompt's row.
  let frame: CGRect

  static func layout(
    _ commands: TerminalCommands, target: TerminalCommandNumber?, in geometry: TerminalGridGeometry
  ) -> CommandJumpMark? {
    guard !commands.isAlternateScreen, let target, commands.showsStart(of: target),
      let command = commands.visible.first(where: { $0.number == target })
    else { return nil }

    return CommandJumpMark(
      number: target,
      frame: CGRect(
        x: 0, y: geometry.top(ofRow: command.rows.lowerBound), width: TerminalCommandGutter.width,
        height: geometry.cellSize.height))
  }
}

/// The exit code and the duration shown after the text on a command's first row.
struct CommandDetail: Equatable {
  let number: TerminalCommandNumber

  /// The cross mark and the code of a failed command.
  let failure: String?
  let duration: String?

  /// In the grid's coordinates, whose top is the top of the session's view: the row's full height,
  /// and as wide as the text.
  let frame: CGRect

  /// The cells left between the row's last text and the details.
  static let gap = 2

  var text: String {
    [failure, duration].compactMap { $0 }.joined(separator: separator)
  }

  private var separator: String { " \u{00B7} " }

  /// The details of every finished command whose first row is in view and has room for them. The
  /// text never covers the terminal's own, so a row without room shows none.
  ///
  /// `width` measures a string in the font the details are drawn in.
  static func layout(
    _ commands: TerminalCommands, in geometry: TerminalGridGeometry, columns: Int,
    width: (String) -> CGFloat
  ) -> [CommandDetail] {
    guard !commands.isAlternateScreen else { return [] }

    let edge = geometry.origin.x + CGFloat(columns) * geometry.cellSize.width

    return commands.visible.compactMap { command in
      guard command.state == .finished, command.startsInView, !command.rows.isEmpty else {
        return nil
      }

      let code = command.result.exitCode
      let failure = code.flatMap { $0 != 0 ? "\u{2717} \($0)" : nil }
      let duration = CommandDuration.shown(command.result.duration)

      guard failure != nil || duration != nil else { return nil }

      let detail = CommandDetail(
        number: command.number, failure: failure, duration: duration, frame: .zero)

      let start =
        geometry.origin.x
        + CGFloat(command.firstRowTextEnd + gap) * geometry.cellSize.width
      let needed = width(detail.text)

      guard start + needed <= edge else { return nil }

      return CommandDetail(
        number: command.number, failure: failure, duration: duration,
        frame: CGRect(
          x: start, y: geometry.top(ofRow: command.rows.lowerBound), width: needed,
          height: geometry.cellSize.height))
    }
  }
}

/// What a stripe's tooltip and its VoiceOver label say. `line` is the command line, when the shell
/// gave one, and `duration` how long it ran or has run.
enum CommandSummary {
  static func text(line: String?, command: TerminalCommand, duration: Duration) -> String {
    let name = line.flatMap { $0.isEmpty ? nil : $0 } ?? "Command"

    if command.state == .running {
      return "\(name), running for \(CommandDuration.spoken(duration))"
    }

    let code = command.result.exitCode.map { "exit code \($0)" } ?? "no exit code"

    return "\(name), \(code), ran \(CommandDuration.spoken(duration))"
  }
}
