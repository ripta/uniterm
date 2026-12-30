import AppletKit
import PaneModel
import ScriptWire
import SourceAccess

/// What a script is told of a pane, taken from a snapshot.
///
/// The fields named here are the only ones that reach a script. A field the snapshot gains stays
/// out until it is added here with its own decision. Titles, directories, and tab titles are text
/// a program may set, so each is cleaned and bounded on the way out. Script identities are minted
/// here and nowhere earlier.
@MainActor
enum ListPanesProjection {
  /// Whether the caller may be told the pane's text. A pane showing a user's file outside the
  /// caller's read scope is listed, but without its titles and directory. So is any other pane
  /// whose directory the scope does not hold, such as a terminal, since its title can name the
  /// folder and its directory is the folder. A pane with no directory has no folder to keep back.
  static func shown(_ applet: any Applet, access: ReadAccess) -> Bool {
    guard let sourcing = applet as? any UserFileSourcing else {
      return access.mayShow(source: applet.currentDirectory)
    }

    // The path is asked first, since a pane it hides must have no tab of it read.
    guard access.mayShow(source: sourcing.userFileSource) else { return false }

    return sourcing.userFileRealPaths(of: sourcing.publishedTabs.selected)
      .allSatisfy { access.mayShow(source: $0) }
  }

  /// Whether the caller may be told the text of one tab. The pane's own title and directory follow
  /// the selected tab's answer, and every other tab is judged by its own file, or its own
  /// directory.
  static func shown(_ applet: any Applet, tab: AppletTabID, access: ReadAccess) -> Bool {
    guard let sourcing = applet as? any UserFileSourcing else {
      return access.mayShow(source: applet.currentDirectory(of: tab))
    }

    return sourcing.mayShow(access, tab: tab)
  }

  /// The name of a tab as a program is told it, which for some applets is not the published one.
  static func programTitle(of tab: AppletTab, in applet: any Applet) -> String {
    (applet as? any UserFileSourcing)?.programTitle(of: tab.id) ?? tab.title
  }

  /// The fields a pane record needs. A pane that is not shown has no title and no directory, so
  /// neither is read.
  static func fields(shown: Bool) -> PaneSnapshot.Fields {
    var fields: PaneSnapshot.Fields = [.focus, .control, .groupOwner, .tabs, .tabOwners]

    if shown { fields.formUnion([.title, .directory]) }

    return fields
  }

  /// The fields a member of an adopted group needs.
  static func memberFields(shown: Bool) -> PaneSnapshot.Fields {
    shown ? [.control, .title] : [.control]
  }

  static func idFields(
    window: UInt64, pane: NodeID, tab: AppletTabID? = nil, identities: PlaceIdentities
  ) -> [String: ScriptValue] {
    var fields: [String: ScriptValue] = [
      "window-id": .string(identities.window(window)),
      "pane-id": .string(identities.pane(pane, in: window)),
    ]

    if let tab {
      fields["tab-id"] = .string(identities.tab(tab, in: pane, of: window))
    }

    return fields
  }

  static func record(
    _ snapshot: PaneSnapshot, shown: Bool, tabShown: ((AppletTabID) -> Bool)? = nil,
    tabTitle: (AppletTab) -> String,
    controller: MainWindowController, finder: PlaceFinder, identities: PlaceIdentities
  ) -> ScriptValue {
    var fields = idFields(window: snapshot.window, pane: snapshot.pane, identities: identities)

    let paneOwner = controller.ownerKind(of: snapshot.groupOwner, for: finder)
    let tabs = snapshot.tabs

    fields["applet"] = .string(snapshot.typeID)
    fields["control"] = .string(snapshot.control.access.rawValue)
    fields["owner"] = .string(paneOwner.rawValue)
    fields["title"] = .string(shown ? WindowScripting.reported(snapshot.title) : "")
    fields["focused"] = .bool(snapshot.isFocused)

    fields["tabs"] = .array(
      tabs.all.map { tab in
        var fields = idFields(
          window: snapshot.window, pane: snapshot.pane, tab: tab.id, identities: identities)

        let owner = controller.ownerKind(
          tabOwner: snapshot.tabOwners[tab.id], paneOwner: paneOwner, for: finder)

        let tabIsShown = tabShown?(tab.id) ?? shown

        fields["title"] = .string(tabIsShown ? WindowScripting.reported(tabTitle(tab)) : "")
        fields["owner"] = .string(owner.rawValue)
        fields["selected"] = .bool(tab.id == tabs.selected)

        return .record(fields)
      })

    if shown, let directory = snapshot.currentDirectory {
      fields["held-directory"] = .string(WindowScripting.reported(directory))
    }

    return .record(fields)
  }

  /// One member of a group the caller adopted: its identity, applet type, title, and control mode.
  static func memberRecord(
    _ snapshot: PaneSnapshot, shown: Bool, identities: PlaceIdentities
  ) -> ScriptValue {
    var fields = idFields(window: snapshot.window, pane: snapshot.pane, identities: identities)

    fields["applet"] = .string(snapshot.typeID)
    fields["title"] = .string(shown ? WindowScripting.reported(snapshot.title) : "")
    fields["mode"] = .string(snapshot.control.access.rawValue)

    return .record(fields)
  }
}
