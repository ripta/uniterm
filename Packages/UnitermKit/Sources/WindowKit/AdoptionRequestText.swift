import ControllerPackage
import ControllerTrust
import Foundation

/// The text of a request to adopt a restored group. Every title and name comes from a pane or a
/// program, so each is escaped as a launch's inputs are, and only the lines written here start a
/// line.
enum AdoptionRequestText {
  /// One member the group holds now.
  struct Member: Equatable {
    /// The applet's display name, which uniterm writes.
    let kind: String
    let title: String

    /// The mode Allow sets, in words.
    let mode: String

    /// True when keys pressed in this pane reach the controller's declared commands.
    let passesKeys: Bool

    /// The titles of the tabs the act gives the controller in this pane. A viewer gives every tab,
    /// and a terminal or browser gives the tabs its group's controller opened.
    var tabs: [String] = []

    /// The command the controller opens its own tab with, for a terminal or browser pane. Nil for
    /// a pane whose tabs the act always gives.
    var openCommand: String?

    /// A title escaped as other consent text is, with the curly quotes it is shown between written as
    /// escapes too, so a title cannot close its own quotes and go on in the host's voice.
    private static func quotable(_ title: String) -> String {
      LaunchApprovalText.escaped(title)
        .replacingOccurrences(of: "\u{201C}", with: "\\u{201C}")
        .replacingOccurrences(of: "\u{201D}", with: "\\u{201D}")
    }

    /// What the act gives in this pane, in words, or nil when the pane says nothing about tabs.
    /// The request row and the Give Group subtitle both use it, so they say the same thing.
    var tabPhrase: String? {
      if !tabs.isEmpty {
        let names = tabs.map { "\u{201C}\(Self.quotable($0))\u{201D}" }

        return "Gives \(tabs.count == 1 ? "tab" : "tabs") \(names.joined(separator: ", "))."
      }

      guard let openCommand else { return nil }

      return "Gives no tab. It can open its own with \(LaunchApprovalText.escaped(openCommand))."
    }
  }

  /// The tabs the act gives, pane by pane, as one line for the Give Group item's subtitle.
  static func tabSummary(_ members: [Member]) -> String {
    members.compactMap { member in
      member.tabPhrase.map { "\(LaunchApprovalText.escaped(member.title)): \($0)" }
    }.joined(separator: " ")
  }

  static func text(
    facts: ControllerAdoptionFacts, window: String, members: [Member], outerGroups: Int
  ) -> String {
    var lines = controller(facts)

    lines.append(
      "Asks to adopt the restored group in window \(LaunchApprovalText.escaped(window)).")
    lines.append(
      "Allow gives it these panes and sets each one to the mode shown, and the tabs named under "
        + "them. It opens nothing and starts no program.")
    lines.append("Panes:")

    for member in members {
      lines.append(
        "  \(member.kind): \(LaunchApprovalText.escaped(member.title)). "
          + "Becomes \(member.mode)")

      if let phrase = member.tabPhrase { lines.append("    \(phrase)") }
    }

    for member in members where member.passesKeys {
      lines.append(
        "Keys pressed in \(LaunchApprovalText.escaped(member.title)) reach the controller's "
          + "declared commands.")
    }

    if outerGroups > 0 {
      let noun = outerGroups == 1 ? "group" : "groups"

      lines.append(
        "\(outerGroups) older \(noun) of this controller stays around the pane after Allow. "
          + "Close it by hand when it is no longer wanted.")
    }

    return lines.joined(separator: "\n")
  }

  /// Who asks, by what uniterm verified. An unsigned file is named by its version alone. The name
  /// and the ID it declares are claims, and each says so.
  static func controller(_ facts: ControllerAdoptionFacts) -> [String] {
    let identity = facts.identity

    if identity.artifact == .file, identity.keyFingerprint == nil {
      return [
        "Script file version \(identity.version)",
        "Unsigned. Only this exact version is offered the group.",
        "Declared name, claimed: \(LaunchApprovalText.escaped(facts.name))",
        "Declared ID, claimed: \(LaunchApprovalText.escaped(identity.controllerID))",
      ]
    }

    let subject = identity.artifact == .file ? "Script file" : "Controller"

    return [
      "\(subject): \(LaunchApprovalText.escaped(facts.name)) "
        + "(\(LaunchApprovalText.escaped(identity.controllerID)))",
      "Version: \(identity.version)",
      identity.keyFingerprint.map { "Signed by key: \($0)" } ?? "Unsigned.",
    ]
  }
}
