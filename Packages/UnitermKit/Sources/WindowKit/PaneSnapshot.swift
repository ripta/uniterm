import AppletKit
import LayoutKit
import PaneModel

/// What one pane is, read at one moment: the window's state for it, the applet's contract fields,
/// its description, and its tabs.
///
/// A snapshot holds only the fields its reader asked for, named by `read`. Each is read once, and
/// only when asked for, so a reader that projects a few fields never pays for the rest. Asking a
/// snapshot for a field it did not read is a programming error. Debug builds trap on it. Release
/// builds answer with a safe default and never crash on a forgotten field.
///
/// Building one is a local, main-thread read. It sends the applet no lifecycle event, changes no
/// applet state, and runs no program. An inert restored pane is read as it stands. It also mints
/// no script identity for a window, a pane, or a tab. The snapshot names tabs by their applet-side
/// IDs, and only a projection that hands them to a program turns them into identities.
///
/// A field the snapshot gains does not reach a script by that alone. Each projection names the
/// fields it uses.
struct PaneSnapshot: Sendable, Equatable {
  struct Fields: OptionSet, Sendable {
    let rawValue: UInt32

    static let focus = Fields(rawValue: 1 << 0)
    static let control = Fields(rawValue: 1 << 1)
    static let groupOwner = Fields(rawValue: 1 << 2)
    static let controllers = Fields(rawValue: 1 << 3)
    static let title = Fields(rawValue: 1 << 4)
    static let segments = Fields(rawValue: 1 << 5)
    static let running = Fields(rawValue: 1 << 6)
    static let runningLabels = Fields(rawValue: 1 << 7)
    static let unsavedWork = Fields(rawValue: 1 << 8)
    static let directory = Fields(rawValue: 1 << 9)
    static let closedTabStamps = Fields(rawValue: 1 << 10)
    static let description = Fields(rawValue: 1 << 11)
    static let tabs = Fields(rawValue: 1 << 12)
    static let tabOwners = Fields(rawValue: 1 << 13)

    /// Each controller's identity and what uniterm verified of it. For the inspector only.
    static let controllerRows = Fields(rawValue: 1 << 14)

    /// The saved controller record of the pane's group. For the inspector only.
    static let groupRecord = Fields(rawValue: 1 << 15)

    /// The adoption request waiting on the pane's group. For the inspector only.
    static let adoption = Fields(rawValue: 1 << 16)

    /// The control the pane had when its layout was saved, which is shown and never applied. For
    /// the inspector only.
    static let controlIntent = Fields(rawValue: 1 << 17)

    /// What the applet publishes about itself at pane level. For the inspector only.
    static let paneSections = Fields(rawValue: 1 << 18)

    /// What the applet publishes about each tab the reader opened. For the inspector only.
    static let tabSections = Fields(rawValue: 1 << 19)

    /// The markers beside the pane's badge, as the window draws them. For the inspector only.
    static let paneMarkers = Fields(rawValue: 1 << 20)

    /// The saves the applet has running.
    static let savesUnderWay = Fields(rawValue: 1 << 21)

    static let all: Fields = [
      .focus, .control, .groupOwner, .controllers, .title, .segments, .running, .runningLabels,
      .unsavedWork, .savesUnderWay, .directory, .closedTabStamps, .description, .tabs, .tabOwners,
      .controllerRows, .groupRecord, .adoption, .controlIntent, .paneSections, .tabSections,
      .paneMarkers,
    ]
  }

  let window: UInt64
  let pane: NodeID
  let typeID: String
  let read: Fields

  private var storedIsFocused = false
  private var storedControl: PaneControl?
  private var storedGroupOwner: GroupOwner?
  private var storedControllers: [GroupOwner] = []
  private var storedTitle = ""
  private var storedSegments: [AppletSegment] = []
  private var storedIsRunning = false
  private var storedRunningLabels: [String] = []
  private var storedUnsavedWork: [AppletUnsavedWork] = []
  private var storedSavesUnderWay: [AppletUnsavedWork] = []
  private var storedDirectory: String?
  private var storedClosedTabStamps: [UInt64] = []
  private var storedDescription: AppletDescription?
  private var storedTabs: AppletTabSnapshot?
  private var storedTabOwners: [AppletTabID: AppletCaller] = [:]
  private var storedControllerRows: [ControllerRow] = []
  private var storedGroupRecord: SavedGroupRecord?
  private var storedAdoption: AdoptionRequests.Request?
  private var storedControlIntent: SavedPaneControl?
  private var storedPaneSections: [AppletInspectionSection] = []
  private var storedTabSections: [AppletTabID: [AppletInspectionSection]] = [:]
  private var storedPaneMarkers: [AppletMarker] = []

  var isFocused: Bool { require(.focus, storedIsFocused) }

  var control: PaneControl { require(.control, storedControl ?? .disconnected) }

  /// The owner of the innermost group the pane is a member of, when it has one.
  var groupOwner: GroupOwner? { require(.groupOwner, storedGroupOwner) }

  /// Every controller that has authority over the pane, in a fixed order. Which identity each
  /// carries is not part of the snapshot.
  var controllers: [GroupOwner] { require(.controllers, storedControllers) }

  /// Untrusted text. A program may set it.
  var title: String { require(.title, storedTitle) }

  var segments: [AppletSegment] { require(.segments, storedSegments) }
  var isRunningSomething: Bool { require(.running, storedIsRunning) }
  var runningLabels: [String] { require(.runningLabels, storedRunningLabels) }
  var unsavedWork: [AppletUnsavedWork] { require(.unsavedWork, storedUnsavedWork) }
  var savesUnderWay: [AppletUnsavedWork] { require(.savesUnderWay, storedSavesUnderWay) }

  /// Untrusted text. A program may set it. The path is as the applet holds it, and nothing has
  /// checked that it exists.
  var currentDirectory: String? { require(.directory, storedDirectory) }

  var closedTabStamps: [UInt64] { require(.closedTabStamps, storedClosedTabStamps) }

  /// The description with its in-memory parts, which its Codable form drops.
  var description: AppletDescription? { require(.description, storedDescription) }

  /// Each tab carries its markers, in `AppletTab.markers`. `list-panes` never projects them.
  var tabs: AppletTabSnapshot { require(.tabs, storedTabs ?? Self.noTabs) }

  /// The markers the pane draws beside its badge, from the one `publishedTabs` read and the
  /// window's driver names. A driver's chip shows here whatever the tab count, and is on no tab.
  /// The names on a chip are the controllers' own claims.
  var paneMarkers: [AppletMarker] { require(.paneMarkers, storedPaneMarkers) }

  /// The program that opened each tab, for the tabs of an applet that tracks it. It is the raw
  /// grant. Whether the grant is the reader's own is the reader's to decide.
  var tabOwners: [AppletTabID: AppletCaller] { require(.tabOwners, storedTabOwners) }

  /// Every controller in `controllers`, with what uniterm verified of it. It is for display. A
  /// script never sees it, and nothing decides on it.
  var controllerRows: [ControllerRow] { require(.controllerRows, storedControllerRows) }

  /// The record the pane's group was saved with, as the layout file holds it. It is a hint that
  /// grants nothing.
  var groupRecord: SavedGroupRecord? { require(.groupRecord, storedGroupRecord) }

  /// The request a run filed to adopt the pane's group, while it waits for the user.
  var pendingAdoption: AdoptionRequests.Request? { require(.adoption, storedAdoption) }

  /// The control the pane had when its layout was saved. It is shown and never applied.
  var controlIntent: SavedPaneControl? { require(.controlIntent, storedControlIntent) }

  /// What the applet publishes at pane level. Untrusted values. A program may set them.
  var paneSections: [AppletInspectionSection] { require(.paneSections, storedPaneSections) }

  /// What the applet publishes for each tab the reader opened, and only those. A tab the reader
  /// left collapsed is absent, and so is a tab the applet no longer publishes.
  var tabSections: [AppletTabID: [AppletInspectionSection]] {
    require(.tabSections, storedTabSections)
  }

  /// What `tabs` answers when it was not read. A list always holds one tab, so this is one blank
  /// tab with an ID no applet issues.
  private static let noTabs = AppletTabSnapshot(
    first: AppletTab(id: AppletTabID(epoch: 0, serial: 0), title: ""))

  private func require<Value>(_ field: Fields, _ value: Value) -> Value {
    assert(read.contains(field), "the snapshot did not read this field")

    return value
  }

  /// Reads the fields from the pane's applet and the window. Nil when the pane has no applet.
  ///
  /// Only getters are called here, and `describe()` and the two inspection members. Never add a
  /// call that changes the applet or the window, and never touch the window's script identities.
  ///
  /// `expanding` names the tabs whose sections are read. A tab that stays collapsed is not asked,
  /// which bounds the poll's work. Only IDs from the one `publishedTabs` read below are asked.
  @MainActor
  init?(
    of pane: NodeID, in controller: MainWindowController, reading fields: Fields,
    expanding: TabExpansion = .selectedOnly
  ) {
    guard let applet = controller.paneArea.applet(for: pane) else { return nil }

    window = controller.scriptWindowID
    self.pane = pane
    typeID = applet.typeID
    read = fields

    if fields.contains(.focus) { storedIsFocused = pane == controller.focusedPane }
    if fields.contains(.control) { storedControl = controller.control(of: pane) }
    if fields.contains(.groupOwner) { storedGroupOwner = controller.owner(of: pane) }

    if fields.contains(.controllers) {
      storedControllers = controller.controllers(of: pane).sorted()
    }

    if fields.contains(.title) { storedTitle = applet.title }
    if fields.contains(.segments) { storedSegments = applet.segments }
    if fields.contains(.running) { storedIsRunning = applet.isRunningSomething }
    if fields.contains(.runningLabels) { storedRunningLabels = applet.runningLabels }
    if fields.contains(.unsavedWork) { storedUnsavedWork = applet.unsavedWork }
    if fields.contains(.savesUnderWay) { storedSavesUnderWay = applet.savesUnderWay }
    if fields.contains(.directory) { storedDirectory = applet.currentDirectory }
    if fields.contains(.closedTabStamps) { storedClosedTabStamps = applet.closedTabStamps }
    if fields.contains(.description) { storedDescription = applet.describe() }
    if fields.contains(.paneSections) { storedPaneSections = applet.inspectionSections() }

    if fields.contains(.controllerRows) {
      storedControllerRows = controller.controllerRows(of: pane)
    }

    if !fields.isDisjoint(with: [.groupRecord, .adoption]),
      let group = controller.paneArea.tree.enclosingGroups(of: pane).last(where: {
        $0.members.contains(pane)
      })
    {
      if fields.contains(.groupRecord) {
        storedGroupRecord = controller.groupRecords.saved(of: group.id)
      }

      if fields.contains(.adoption) {
        storedAdoption = controller.adoptionRequests.request(for: group.id, in: window)
      }
    }

    if fields.contains(.controlIntent) {
      storedControlIntent = controller.paneControls.intent(of: pane)
    }

    guard !fields.isDisjoint(with: [.tabs, .tabOwners, .tabSections, .paneMarkers]) else { return }

    let published = applet.publishedTabs

    if fields.contains(.tabs) { storedTabs = published.snapshot() }

    if fields.contains(.paneMarkers) {
      storedPaneMarkers = MainWindowController.paneLevelMarkers(
        of: published, driverNames: controller.driverNames(for: pane))
    }

    if fields.contains(.tabSections) {
      for tab in published.all where expanding.isOpen(tab.id, selected: published.selected) {
        storedTabSections[tab.id] = applet.inspectionSections(of: tab.id)
      }
    }

    if fields.contains(.tabOwners), let owning = applet as? any TabOwning {
      for tab in published.all {
        if let owner = owning.tabOwner(of: tab.id) { storedTabOwners[tab.id] = owner }
      }
    }
  }
}

extension MainWindowController {
  /// A snapshot of the pane, or nil when it has no applet. See `PaneSnapshot`.
  func snapshot(
    of pane: NodeID, reading fields: PaneSnapshot.Fields,
    expanding: TabExpansion = .selectedOnly
  ) -> PaneSnapshot? {
    PaneSnapshot(of: pane, in: self, reading: fields, expanding: expanding)
  }
}

/// Which tab sections the panel shows open. The selected tab and the picked tab start open, and a
/// hand toggle overrides either default.
///
/// One value decides both what the snapshot reads and what the inspection draws open, so a tab
/// that draws open always has its sections read.
struct TabExpansion: Sendable, Equatable {
  /// The sections the user opened or closed by hand, by section ID.
  var overrides: [String: Bool] = [:]

  /// The tab a pick landed on, when it landed on one.
  var picked: AppletTabID?

  static let selectedOnly = TabExpansion()

  func isOpen(_ tab: AppletTabID, selected: AppletTabID) -> Bool {
    overrides[PaneInspection.tabSectionID(tab)] ?? (tab == selected || tab == picked)
  }
}
