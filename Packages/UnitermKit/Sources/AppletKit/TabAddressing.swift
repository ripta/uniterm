import Foundation

/// An applet whose program commands name a tab. A command to it, a send to it, and a capture of one
/// of its tabs each carry the identity of the tab they act on. uniterm never picks the target from
/// the user's selection or focus.
///
/// An applet with one tab that is not a place to open more, such as the REPL, does not adopt it.
/// Its commands take the pane or its one tab. An applet that opens tabs adopts it through
/// `TabOpening`. A viewer adopts it directly, since it holds tabs of files and opens them with its
/// own command.
@MainActor
public protocol TabAddressing: Applet {}

/// An applet that has tabs but opens them from files, so a program's generic tab open is refused
/// with the applet's own words. The words name the command that does open a tab. The refusal
/// comes from this hook and from nothing that stubs `TabOpening`, and the host never switches on
/// an applet type to find it.
@MainActor
public protocol TabOpenRefusing: TabAddressing {
  /// Why a program may not open a blank tab here, and what to use instead.
  var programTabOpenRefusal: String { get }
}

extension TabAddressing {
  /// The tab a command names, checked against the applet's tabs. A command that names none is
  /// refused, and so is one that names a tab the applet does not hold. The applet never falls back
  /// to the selected tab, since a command that names its target means one thing whatever the user
  /// does meanwhile. The host refuses a call with no tab before it reaches the applet, and this
  /// is the applet's own check for every other route a command takes.
  public func namedTab(of command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletTabID
  {
    guard let tab = command.tab else {
      throw AppletCommandError(
        .badArgument, "This pane's applet has tabs, so the \(command.name) command names one.")
    }

    guard publishedTabs.contains(tab) else {
      throw AppletCommandError(.notFound, "the tab is not open")
    }

    return tab
  }
}
