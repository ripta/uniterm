import AppletKit
import ExecDriver
import Foundation
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess

/// What a find asks for, on either wire. The query names no place. It returns identities, which
/// the program then names in its later calls.
struct PlaceQuery: Equatable, Sendable {
  enum Subject: Sendable, Equatable {
    case tabs
    case panes
  }

  enum Owner: String, Sendable, Equatable {
    case caller = "me"
    case otherProgram = "other"
    case user
  }

  enum Order: Sendable, Equatable {
    case first
    case last
    case nearest
  }

  var subject: Subject
  var applet: String?
  var owner: Owner?
  var title: String?
  var order: Order = .first

  init(
    subject: Subject, applet: String? = nil, owner: Owner? = nil, title: String? = nil,
    order: Order = .first
  ) {
    self.subject = subject
    self.applet = applet
    self.owner = owner
    self.title = title
    self.order = order
  }

  init(_ query: ExecFindQuery) {
    subject = query.subject == .tabs ? .tabs : .panes
    applet = query.applet
    title = query.title

    switch query.owner {
    case .me?: owner = .caller
    case .other?: owner = .otherProgram
    case .user?: owner = .user
    case nil: owner = nil
    }

    switch query.order {
    case .first: order = .first
    case .last: order = .last
    case .nearest: order = .nearest
    }
  }

  init(_ query: ScriptFindQuery) {
    subject = query.subject == .tabs ? .tabs : .panes
    applet = query.applet
    title = query.title

    switch query.owner {
    case .caller?: owner = .caller
    case .otherProgram?: owner = .otherProgram
    case .user?: owner = .user
    case nil: owner = nil
    }

    switch query.order {
    case .first: order = .first
    case .last: order = .last
    case .nearest: order = .nearest
    }
  }
}

/// Who finds, as the window needs to know it. A script and an exec driver differ only in these.
struct PlaceFinder {
  /// The grant the caller acts under, which tab owners are recorded by.
  let grant: AppletCaller

  /// The owner of the groups the caller made.
  let owner: GroupOwner

  /// The caller's own pane. Nearest ordering measures from it.
  let sourcePane: NodeID?

  /// The tab the caller acts for in its source pane, when it runs in one.
  let sourceTab: AppletTabID?

  /// True for an exec driver, which drives every tab of its own pane.
  let drivesAllTabsOfSourcePane: Bool

  /// Whether the caller may address a pane at pane level now.
  let mayAddress: @MainActor (NodeID) -> Bool
}

/// One tab or pane a find returns.
struct PlaceResult: Equatable {
  var window: String
  var pane: String
  var tab: String?
  var applet: String
  var title: String
  var owner: PlaceQuery.Owner
  var selected: Bool?
  var control: String?

  var script: ScriptValue {
    var fields: [String: ScriptValue] = [
      "window-id": .string(window), "pane-id": .string(pane), "applet": .string(applet),
      "title": .string(title), "owner": .string(owner.rawValue),
    ]

    if let tab { fields["tab-id"] = .string(tab) }

    if let selected { fields["selected"] = .bool(selected) }

    if let control { fields["control"] = .string(control) }

    return .record(fields)
  }

  var json: JSONValue {
    var fields: [String: JSONValue] = [
      "window-id": .string(window), "pane-id": .string(pane), "applet": .string(applet),
      "title": .string(title), "owner": .string(owner.rawValue),
    ]

    if let tab { fields["tab-id"] = .string(tab) }

    if let selected { fields["selected"] = .bool(selected) }

    if let control { fields["control"] = .string(control) }

    return .object(fields)
  }
}

extension MainWindowController {
  /// Finds the tabs or panes a caller may name.
  ///
  /// A tab result is a tab in the caller's tab scope, and names its pane. A pane result is a pane
  /// the caller may address at pane level, listed once however many tabs it holds. Neither result
  /// is a place the caller's next call would refuse. A title the caller may not see matches
  /// nothing and is returned empty.
  func find(_ query: PlaceQuery, for finder: PlaceFinder, access: ReadAccess)
    throws(ScriptCallError)
    -> [PlaceResult]
  {
    var order = paneIDs

    if query.order == .nearest {
      guard let origin = finder.sourcePane, let nearest = paneArea.tree.nearestOrder(from: origin)
      else {
        throw .refused(
          "A nearest order measures from the program's own pane, and this program has none that "
            + "is open. Order by first or last instead.")
      }

      order = nearest
    }

    var results: [PlaceResult] = []

    for pane in order where finder.mayAddress(pane) {
      guard let applet = paneArea.applet(for: pane) else { continue }

      if let kind = query.applet, applet.typeID != kind { continue }

      let shown = access.mayShow(source: (applet as? any UserFileSourcing)?.userFileSource)
      let paneOwner = ownerKind(of: owner(of: pane), for: finder)

      switch query.subject {
      case .panes:
        guard query.owner == nil || query.owner == paneOwner,
          Self.titleMatches(applet.title, query: query, shown: shown)
        else { continue }

        results.append(
          PlaceResult(
            window: placeIdentities.window(scriptWindowID),
            pane: placeIdentities.pane(pane, in: scriptWindowID), tab: nil,
            applet: applet.typeID, title: shown ? Self.reported(applet.title) : "",
            owner: paneOwner, selected: nil, control: control(of: pane).access.rawValue))

      case .tabs:
        let scope = tabScope(of: applet, in: pane, for: finder)
        let tabs = applet.publishedTabs

        for tab in tabs.all where scope.contains(tab.id) {
          let tabOwner = ownerKind(ofTab: tab.id, in: applet, paneOwner: paneOwner, for: finder)

          guard query.owner == nil || query.owner == tabOwner,
            Self.titleMatches(tab.title, query: query, shown: shown)
          else { continue }

          results.append(
            PlaceResult(
              window: placeIdentities.window(scriptWindowID),
              pane: placeIdentities.pane(pane, in: scriptWindowID),
              tab: placeIdentities.tab(tab.id, in: pane, of: scriptWindowID),
              applet: applet.typeID, title: shown ? Self.reported(tab.title) : "",
              owner: tabOwner, selected: tab.id == tabs.selected, control: nil))
        }
      }
    }

    return query.order == .last ? results.reversed() : results
  }

  /// The tabs of a pane the caller may act on. The applet owns the rule when it has one. An
  /// applet that keeps tab owners is scoped by them. An applet with one tab for its whole session
  /// belongs to the caller when the caller made its pane.
  func tabScope(of applet: any Applet, in pane: NodeID, for finder: PlaceFinder) -> Set<AppletTabID>
  {
    if finder.drivesAllTabsOfSourcePane, pane == finder.sourcePane {
      return Set(applet.publishedTabs.all.map(\.id))
    }

    if let scoping = applet as? any TabScoping {
      let sourceTab = pane == finder.sourcePane ? finder.sourceTab : nil

      return scoping.tabScope(of: CaptureCaller(identity: finder.grant, sourceTab: sourceTab))
    }

    if let owning = applet as? any CallerOwning {
      return Set(
        applet.publishedTabs.all.map(\.id).filter { owning.tabOwner(of: $0) == finder.grant })
    }

    guard isMember(pane, ofGroupOwnedBy: finder.owner) else { return [] }

    return Set(applet.publishedTabs.all.map(\.id))
  }

  /// Who owns a pane, as a script reads it: `me`, `other`, or `user`.
  func ownerName(of pane: NodeID, for finder: PlaceFinder) -> String {
    ownerKind(of: owner(of: pane), for: finder).rawValue
  }

  /// Who owns a tab, as a script reads it. A tab no program owns belongs to its pane's owner.
  func ownerName(ofTab tab: AppletTabID, in pane: NodeID, for finder: PlaceFinder) -> String {
    guard let applet = paneArea.applet(for: pane) else { return PlaceQuery.Owner.user.rawValue }

    return ownerKind(
      ofTab: tab, in: applet, paneOwner: ownerKind(of: owner(of: pane), for: finder), for: finder
    ).rawValue
  }

  private func ownerKind(of groupOwner: GroupOwner?, for finder: PlaceFinder) -> PlaceQuery.Owner {
    guard let groupOwner else { return .user }

    return groupOwner == finder.owner ? .caller : .otherProgram
  }

  private func ownerKind(
    ofTab tab: AppletTabID, in applet: any Applet, paneOwner: PlaceQuery.Owner,
    for finder: PlaceFinder
  ) -> PlaceQuery.Owner {
    guard let named = (applet as? any CallerOwning)?.tabOwner(of: tab) else { return paneOwner }

    return named == finder.grant ? .caller : .otherProgram
  }

  private static func titleMatches(_ title: String, query: PlaceQuery, shown: Bool) -> Bool {
    guard let wanted = query.title else { return true }

    return shown && title.contains(wanted)
  }

  /// A reply that names a tab by its applet-side ID gets that tab's identity instead, with the
  /// identities of its pane and window beside it, since a program names a tab by identity. Any
  /// other reply passes as it is. A command that fills a tab without naming it in its reply is for
  /// the applet's own schema to answer, and its answers are not rewritten here.
  func referencingPlaces(in value: JSONValue, pane: NodeID) -> JSONValue {
    guard case .object(var fields) = value, case .string(let text)? = fields["tab"],
      let tab = AppletTabID(reply: text),
      paneArea.applet(for: pane)?.publishedTabs.contains(tab) == true
    else { return value }

    fields["tab"] = nil
    fields["window-id"] = .string(placeIdentities.window(scriptWindowID))
    fields["pane-id"] = .string(placeIdentities.pane(pane, in: scriptWindowID))
    fields["tab-id"] = .string(placeIdentities.tab(tab, in: pane, of: scriptWindowID))

    return .object(fields)
  }

  static func reported(_ text: String) -> String {
    WindowScripting.reported(text)
  }
}
