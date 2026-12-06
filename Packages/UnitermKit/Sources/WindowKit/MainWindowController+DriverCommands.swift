import AppKit
import AppletKit
import ControllerPackage
import ExecDriver
import PaneModel
import ScriptHost

/// What a run's declaration of commands has come to. A run declares its commands once, and the
/// user's answer holds for the rest of the run.
enum DriverCommandsState: Equatable {
  /// Nothing reached the panel. A declaration refused for its bounds, a repeated name, a
  /// malformed list, or a full panel leaves the run here, so the driver may send another.
  case none

  /// A declaration waits in the Pending Requests panel.
  case pending

  /// The user allowed these commands for this run.
  case granted([DeclaredCommand])

  /// The user denied the declaration. It holds for the run.
  case denied
}

extension ExecAttachment {
  /// The commands the user allowed for this run, or nil when the run holds none.
  var grantedCommands: [DeclaredCommand]? {
    if case .granted(let commands) = commandsState { return commands }

    return nil
  }
}

/// What the Pending Requests panel says about a driver's declaration.
enum DriverCommandsText {
  /// The most commands the row lists. The rest are counted.
  static let maximumListed = 8

  static let title = "Declare commands and keys"

  /// The power the row asks under, which no other power of a driver shares.
  static let power = "controller-commands"

  /// Every command with its keys, bounded, and a count of the rest. It names no pane. The titles
  /// are the driver's own words, so each is escaped as every name on a sheet is.
  static func detail(driver: String, commands: [DeclaredCommand]) -> String {
    func keyList(_ keys: [ControllerKey]) -> String {
      keys.isEmpty ? "no key" : keys.map(\.spelling).joined(separator: ", ")
    }

    var lines = [
      "The driver \(driver) asks to declare these commands. They list in the command palette, "
        + "and each key goes to the driver while its command is live.",
      "Allow for This Run lets it, until this run ends. Deny refuses it for the rest of this run.",
      "",
    ]

    for command in commands.prefix(maximumListed) {
      lines.append(
        "  \(LaunchApprovalText.escaped(command.title)) (\(command.name)): \(keyList(command.keys))"
      )
    }

    let rest = commands.dropFirst(maximumListed)

    if !rest.isEmpty {
      let keys = rest.reduce(0) { $0 + $1.keys.count }

      lines.append(
        "  and \(rest.count) more \(rest.count == 1 ? "command" : "commands"), with \(keys) "
          + "\(keys == 1 ? "key" : "keys")")
    }

    return lines.joined(separator: "\n")
  }
}

// MARK: A driver's declaration

extension MainWindowController {
  /// Answers a driver's declaration of commands. The user's answer is the reply, so the reply waits
  /// in the Pending Requests panel. Nothing goes live until the user chooses Allow for This Run, and
  /// the success reply is queued before the grant is, so no invocation can reach the driver ahead
  /// of it.
  ///
  /// Only a declaration that reaches the panel uses up the run's one declaration. One that is
  /// refused for its bounds never gets here. One refused because the panel is full leaves the run
  /// able to send another.
  func driverDeclared(
    _ commands: [DeclaredCommand], attachment: ExecAttachment, run: UInt64, pane: NodeID,
    drives: @escaping @MainActor () -> Bool, reply: @escaping ControlDispatcher.Reply
  ) {
    if let refusal = attachment.undeclaredRefusal(of: ControllerPermission(.driverCommands)) {
      return reply(.failure(refusal))
    }

    if let refusal = commandsRefusal(of: attachment) { return reply(.failure(refusal)) }

    if isRemembered(ControllerPermission(.driverCommands), attachment: attachment, run: run) {
      // The reply is queued before the grant makes anything live, as an answer's is.
      reply(.success(.object([:])))
      attachment.commandsRemembered = true
      attachment.commandsState = .granted(commands)

      refreshControlMarks()
      updateCommandPaletteInPlace()

      return
    }

    attachment.commandsState = .pending

    let name = Self.driverName(of: attachment)
    let outcome = permissionRequests.ask(
      PermissionRequests.Key(
        requester: .driver(window: scriptWindowID, pane: pane.rawValue, run: run),
        power: DriverCommandsText.power),
      subject: name, pid: attachment.channel?.pid, title: DriverCommandsText.title,
      detail: DriverCommandsText.detail(driver: name, commands: commands),
      sessionTitle: "Allow for This Run", offering: .runOnly
    ) { [weak self, weak attachment] answer in
      guard let self, let attachment, attachment.run == run else {
        return reply(.failure(Self.commandsEnded))
      }

      driverAnsweredCommands(
        answer, commands: commands, attachment: attachment, drives: drives, reply: reply)
    }

    switch outcome {
    case .waiting:
      break

    case .denied:
      attachment.commandsState = .denied
      reply(.failure(Self.commandsDenied))

    case .busy:
      attachment.commandsState = .none
      reply(
        .failure(
          AppletCommandError(
            .busy,
            "Too many of this driver's requests wait. Send the declaration again after the user "
              + "answers some.")))
    }
  }

  private static let commandsDenied = AppletCommandError(
    .refused, "You denied this driver's commands. It stays denied until this run ends.")

  private static let commandsEnded = AppletCommandError(
    .refused, "The request ended before you answered it.")

  /// Why a declaration cannot reach the panel now, or nil when it can.
  private func commandsRefusal(of attachment: ExecAttachment) -> AppletCommandError? {
    guard !attachment.revoked else {
      return AppletCommandError(
        .refused, "You revoked this driver. It needs a new run to declare commands.")
    }

    switch attachment.commandsState {
    case .none:
      return nil

    case .pending:
      return AppletCommandError(
        .refused, "A declaration already waits for your answer. A run declares its commands once.")

    case .granted:
      return AppletCommandError(
        .refused, "This run already declared its commands. A run declares them once.")

    case .denied:
      return Self.commandsDenied
    }
  }

  private func driverAnsweredCommands(
    _ answer: PermissionRequests.Answer, commands: [DeclaredCommand], attachment: ExecAttachment,
    drives: @MainActor () -> Bool, reply: ControlDispatcher.Reply
  ) {
    guard case .pending = attachment.commandsState else {
      return reply(.failure(Self.commandsEnded))
    }

    switch answer {
    case .deny:
      attachment.commandsState = .denied
      reply(.failure(Self.commandsDenied))

    case .withdrawn:
      attachment.commandsState = .none
      reply(.failure(Self.commandsEnded))

    case .allowOnce:
      // The store never delivers Allow Once to a run-only row.
      assertionFailure("a run-only row never answers Allow Once")
      attachment.commandsState = .none
      reply(.failure(Self.commandsEnded))

    case .allowForSession:
      guard drives(), !attachment.revoked else {
        attachment.commandsState = .none

        return reply(.failure(Self.commandsEnded))
      }

      // The reply is queued before the grant makes anything live, so the driver hears yes before
      // it can hear of an invocation.
      reply(.success(.object([:])))
      attachment.commandsState = .granted(commands)

      refreshControlMarks()
      updateCommandPaletteInPlace()
    }
  }
}
