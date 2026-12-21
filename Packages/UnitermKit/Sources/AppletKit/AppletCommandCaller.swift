import Foundation
import StatusKit

/// A power a command needs beyond the caller's control of the pane. Shared dispatch refuses a
/// command whose power the caller does not hold, before the applet sees it.
///
/// The raw value is the name of the controller permission that grants the power. AppletKit knows
/// no controller types, so the window maps the caller's held permissions to these by name.
public enum AppletCommandPermission: String, Sendable, Hashable, CaseIterable {
  /// Opening browser tabs and moving them. That is network access signed in as the user.
  case browserNavigation = "browser-navigation"

  /// Reading the addresses and titles of browser tabs, and the page events that carry addresses.
  case browserRead = "browser-read"

  /// Running script in a browser tab, answering its dialogs, and the events and frame list that carry
  /// a dialog's message and the frames a page embeds.
  case browserScript = "browser-script"

  /// Sending mouse, key, and scroll input to a browser tab.
  case browserInput = "browser-input"

  /// Reading and writing a browser tab's cookies.
  case browserCookies = "browser-cookies"

  /// Watching the loads a browser tab's page makes, without headers or bodies.
  case browserNetworkRead = "browser-network-read"

  /// Changing how a browser tab's page sees its screen, such as its device scale.
  case browserEmulation = "browser-emulation"

  /// Reading the console messages and uncaught exceptions of a browser tab's page, and of the
  /// dedicated workers that page owns.
  case browserConsole = "browser-console"

  /// Holding, changing, mocking, and failing the requests of a browser tab's page, and turning its
  /// cache off.
  case browserNetworkControl = "browser-network-control"

  /// Breakpoints, pauses, evaluation in a paused frame, profiles, and matched CSS rules of a browser
  /// tab's page.
  case browserDebug = "browser-debug"

  /// Raw inspector protocol reads and events of a browser tab's page, within the admitted table.
  /// A raw command that runs page code or changes the page needs browser script as well.
  case browserInspectorRaw = "browser-inspector-raw"

  /// Capturing what a pane shows. The browser's PDF output and find in page need it too.
  case paneCapture = "pane-capture"
}

/// Names one caller's grant over a pane, and nothing else about the caller. An applet that keeps
/// state for a caller keys it by this value and drops the state when the grant ends. Two grants
/// never share a value, so a state kept under one never serves another.
public struct AppletCaller: Sendable, Hashable, CustomStringConvertible {
  public let grant: String

  public init(grant: String) {
    self.grant = grant
  }

  public var description: String { grant }
}

/// What a command's caller brings besides what it reads: which grant it acts under, and the
/// powers that grant holds right now. The dispatcher asks again as it delivers the command.
public struct CommandCaller: Sendable, Equatable {
  public let identity: AppletCaller?
  public let permissions: Set<AppletCommandPermission>

  /// Which kind of program sent the command. A result an applet keeps is kept in the form this
  /// kind reads.
  public let kind: AppletCallerKind

  /// The powers the grant holds for its whole run. `permissions` also holds a power the user
  /// allowed once for this one command, which is not among them. An applet that keeps something
  /// across commands keeps it only under a standing power.
  public let standing: Set<AppletCommandPermission>

  /// The input file's folder the grant holds right now, or nil when it holds none. Dispatch turns
  /// it into a read of slide images, and only for a command that declares a granted folder.
  public let inputFolder: AppletInputFolder?

  /// Whose budget the command spends, as the host established it. Nil for a command that is not a
  /// program's. Such a command never reaches the gate.
  public let budget: ProgramBudgetSource?

  /// True when the host found that this caller owns the group the target pane belongs to. Only the
  /// host sets it, and a caller built without it never owns a group. A command that opens a tab
  /// reads it through `ValidatedAppletCommand.ownsPaneGroup`.
  public let ownsPaneGroup: Bool

  /// With no `standing`, every power the caller holds stands.
  public init(
    identity: AppletCaller?, permissions: Set<AppletCommandPermission> = [],
    standing: Set<AppletCommandPermission>? = nil, kind: AppletCallerKind = .script,
    inputFolder: AppletInputFolder? = nil, budget: ProgramBudgetSource? = nil,
    ownsPaneGroup: Bool = false
  ) {
    self.ownsPaneGroup = ownsPaneGroup
    self.budget = budget
    self.inputFolder = inputFolder
    self.kind = kind
    self.identity = identity
    self.permissions = permissions
    self.standing = standing.map { $0.intersection(permissions) } ?? permissions
  }

  /// A caller with no grant and no power.
  public static let none = CommandCaller(identity: nil)
}

extension AppletTabID {
  /// The ID as a reply spells it. `init(reply:)` reads it back.
  public var replyText: String { description }

  public init?(reply text: String) {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)

    guard parts.count == 2, let epoch = UInt64(parts[0], radix: 16), let serial = UInt64(parts[1])
    else { return nil }

    self.init(epoch: epoch, serial: serial)
  }
}
