import DirectoryResolution
import Foundation

/// An applet that opens another tab when the host asks. The terminal in shell mode and the browser
/// adopt it. The host never switches on a concrete applet type to find them.
///
/// A viewer does not adopt it. A viewer's Cmd-T asks for a file, which cannot answer at once, and a
/// blank tab is one no user can make. A program opens a viewer tab with the viewer's own `open`
/// command, and a tab open on a viewer is refused through `TabOpenRefusing`.
@MainActor
public protocol TabOpening: TabAddressing {
  /// False when the applet has tabs but cannot open another now, as a terminal that runs one
  /// program cannot.
  var canOpenTab: Bool { get }

  /// True when a tab starts in a directory. A browser tab has none, so a directory the caller
  /// names is refused for it instead of dropped.
  var tabsStartInDirectory: Bool { get }

  /// The directories a tab opened with none named starts from: the selected tab's reported
  /// directory, then the one it started in. Nil for an applet whose tabs have no directory. A
  /// caller resolves the hint off the main thread, then opens the tab in the answer. An applet
  /// that checks its own folders also answers nil, and checks the folder of a tab opened with none
  /// named.
  var newTabHint: DirectoryHint? { get }

  /// Opens a tab after the selected one and selects it. The directory is where the tab starts, and
  /// the caller has resolved it, so the applet checks nothing it is given. Returns the new tab's
  /// ID, or nil when the tab did not open. The tab starts its session at once.
  ///
  /// The caller is the program that asked, or nil for the user. An applet that keeps tab owners
  /// records it as the new tab's owner.
  ///
  /// `byGroupOwner` is the host's fact that the caller owns the group the pane belongs to. An
  /// applet that marks the tabs its group's controller opened marks this one when it is true. The
  /// applet never infers it from the caller, and a nil caller never has it.
  @discardableResult
  func openTab(
    startingIn directory: ResolvedDirectory?, for caller: AppletCaller?, byGroupOwner: Bool
  ) -> AppletTabID?

  /// Why a program may not open a tab through the generic tab open, or nil when it may. This is
  /// not the user's New Tab, which never consults it. An applet whose tabs need a power of their
  /// own, as the browser's do, names the command that opens one.
  var programOpenRefusal: String? { get }
}

extension TabOpening {
  public var programOpenRefusal: String? { nil }

  public var newTabHint: DirectoryHint? { nil }

  /// An open for a caller the host did not say owns the pane's group.
  @discardableResult
  public func openTab(startingIn directory: ResolvedDirectory?, for caller: AppletCaller?)
    -> AppletTabID?
  {
    openTab(startingIn: directory, for: caller, byGroupOwner: false)
  }

  /// The user's own tab open, which has no caller.
  @discardableResult
  public func openTab(startingIn directory: ResolvedDirectory?) -> AppletTabID? {
    openTab(startingIn: directory, for: nil)
  }
}

/// An applet that records which program owns each of its tabs. Every such applet reads the same way,
/// and each has its own rule for when an owner ends. See `CallerOwning` and `ViewerTabOwning`.
@MainActor
public protocol TabOwning: Applet {
  /// True when owners outlast a new control generation. The host asks it to decide when a pane's
  /// first tab is adopted. An applet whose owners end with a change of control is adopted only once
  /// its pane is controlled, since the adoption would be cleared otherwise.
  var ownersSurviveControlChange: Bool { get }

  /// A pane a program opens starts with its first tab owned by that program. This covers a pane
  /// its layout created and a pane it opened by itself. The host adopts after it tells the applet
  /// the pane's control.
  func adoptFirstTab(for caller: AppletCaller)

  /// Marks the pane's first tab as opened by the owner of the group the pane belongs to. The host
  /// calls it for a pane its group owner opened, including one that starts disconnected, where
  /// `adoptFirstTab(for:)` waits for control. An applet that adopts the first tab marks it there
  /// too. A viewer has no mark.
  func markFirstTabOpenedByGroupOwner()

  /// The program that owns the tab, or nil for a tab the user opened or one the applet does not
  /// track.
  func tabOwner(of tab: AppletTabID) -> AppletCaller?
}

/// An applet that keeps state for the controller that made it, such as the tabs a controller
/// opened. The state belongs to one grant. It ends with the grant, and with any change of the
/// pane's control. The terminal and the browser follow this rule.
///
/// One exception is a tab marked as opened by the owner of the pane's group, which an applet that
/// takes `GroupMarkedTabOwning` gives back. The change of control still clears the owner. Right
/// after it, while the pane is remote-controlled and its group has an owner, the host hands each
/// marked tab to that owner again. While the pane is not remote-controlled, a marked tab has no
/// owner.
@MainActor
public protocol CallerOwning: TabOwning {}

/// A `CallerOwning` applet whose tabs carry the group owner's mark. The host hands the marked tabs
/// to the group's owner each time the pane is remote-controlled under it, and names them in the
/// consent text first. An applet that adopts its first tab marks that tab too.
@MainActor
public protocol GroupMarkedTabOwning: CallerOwning {
  /// Makes `caller` the owner of every tab marked as opened by the group's owner. A tab with no
  /// mark keeps its owner, or none. The host calls it after a change of control and never while
  /// the pane is disconnected.
  func handMarkedTabs(to caller: AppletCaller)

  /// The titles of the marked tabs, in tab order, for the text that tells the user what a
  /// hand-over gives.
  var markedTabTitles: [String] { get }

  /// The command a controller opens its own tab with in this applet, for the consent text of a
  /// pane that has no marked tab.
  var tabOpenCommand: String { get }
}

/// A `GroupMarkedTabOwning` applet that also adds a tab for a routed source. A tab the group's
/// owner adds that way carries the mark, as one it opens with a tab open does.
@MainActor
public protocol GroupMarkedTabAdding: GroupMarkedTabOwning, TabAdding {
  /// Marks `tab` as opened by the owner of the group the pane belongs to.
  func markTabOpenedByGroupOwner(_ tab: AppletTabID)
}

extension TabOwning {
  public func markFirstTabOpenedByGroupOwner() {}
}

extension CallerOwning {
  public var ownersSurviveControlChange: Bool { false }

  public func tabOwner(of tab: AppletTabID) -> AppletCaller? { nil }
}

/// A viewer that records the owner of each of its tabs in a pane a program reaches as a member of
/// its group.
///
/// Its rule differs from `CallerOwning`, which clears every owner at any change of control. Enable,
/// Disconnect, Revoke, and a driver's attach all change the generation, and the user uses
/// Disconnect and Enable as a pause. So owners survive a new generation. The generation still voids
/// queued work. Owners end with the grant, through `grantDidEnd`.
///
/// Each tab has one owner: the program that opened it, or the user. The first tab of a pane a
/// program opens is the program's from creation, enabled or disconnected. A tab the user adds to
/// the pane stays the user's. Give Group, and a reclaim once there is one, hand every tab the pane
/// holds at that moment to the new owner through `handOverTabs`. Enable and Run hand over nothing.
/// A tab brought back by Reopen Closed Tab is the user's, whoever owned it before.
///
/// A driver's own pane never checks these owners. The host marks the driver's commands as the
/// driver's, and the applet reads the mark from `ValidatedAppletCommand.callerKind`.
@MainActor
public protocol ViewerTabOwning: TabOwning, TabAddressing {
  /// Gives every tab the pane holds now to `caller`.
  func handOverTabs(to caller: AppletCaller)
}

extension ViewerTabOwning {
  public var ownersSurviveControlChange: Bool { true }
}

/// The owners of a viewer's tabs. A viewer keeps one and answers the `ViewerTabOwning` calls from
/// it, so every viewer applies one rule.
public struct ViewerTabOwners: Sendable, Equatable {
  private var owners: [AppletTabID: AppletCaller] = [:]

  public init() {}

  public func owner(of tab: AppletTabID) -> AppletCaller? { owners[tab] }

  public var isEmpty: Bool { owners.isEmpty }

  /// Records `caller` as the owner of `tab`, or the user for a nil caller.
  public mutating func set(_ caller: AppletCaller?, for tab: AppletTabID) {
    owners[tab] = caller
  }

  /// Gives each tab in `tabs` to `caller`.
  public mutating func handOver(_ tabs: [AppletTabID], to caller: AppletCaller) {
    for tab in tabs { owners[tab] = caller }
  }

  /// Forgets a tab that closed. A tab brought back is a new tab with no owner.
  public mutating func forget(_ tab: AppletTabID) {
    owners[tab] = nil
  }

  /// Drops the owner of every tab the applet no longer publishes. A viewer calls it whenever it
  /// reports a change to its tabs, so a tab that closes loses its owner whatever closed it, and a
  /// tab brought back, even under the same ID, is the user's.
  @MainActor
  public mutating func prune(keeping tabs: AppletTabList) {
    owners = owners.filter { tabs.contains($0.key) }
  }

  /// Ends a grant. Returns the tabs that lost their owner, which the user owns again.
  @discardableResult
  public mutating func grantEnded(_ caller: AppletCaller) -> [AppletTabID] {
    let ended = owners.filter { $0.value == caller }.map(\.key)

    for tab in ended { owners[tab] = nil }

    return ended
  }
}
