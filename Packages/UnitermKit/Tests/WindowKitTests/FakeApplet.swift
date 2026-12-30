import AppKit
import AppletKit
import DirectoryTestSupport
import StatusKit
import Theme

@testable import WindowKit

/// Stands in for any applet. It holds one tab and cannot open another, as a plain applet would,
/// until a test says otherwise.
@MainActor
class FakeApplet: Applet {
  var typeID = "fake"
  let view: NSView = WindowEntryView()
  private var storedTitle = "Fake"

  var title: String {
    get {
      titleReads += 1
      return storedTitle
    }
    set {
      storedTitle = newValue
      reportTabs()
    }
  }

  /// How often the host read each getter. A test resets them right before the call it counts.
  var titleReads = 0
  var segmentsReads = 0
  var directoryReads = 0
  var unsavedWorkReads = 0
  var closedTabStampsReads = 0
  var describeCalls = 0

  private var storedSegments: [AppletSegment] = []

  var segments: [AppletSegment] {
    get {
      segmentsReads += 1
      return storedSegments
    }
    set { storedSegments = newValue }
  }

  var isRunningSomething = false
  weak var host: (any AppletHost)?

  /// The size the applet's view had when it first joined a window, or nil before it has.
  var sizeOnEntry: CGSize? { (view as? WindowEntryView)?.sizeOnEntry }

  /// What the applet reports as its current directory. Nil says nothing.
  private var storedDirectory: String?

  var currentDirectory: String? {
    get {
      directoryReads += 1
      return storedDirectory
    }
    set { storedDirectory = newValue }
  }

  /// The directory of each tab by its place, for a fake whose tabs sit in different folders. A tab
  /// with no entry is in the pane's directory.
  var tabDirectories: [Int: String] = [:]

  func currentDirectory(of tab: AppletTabID) -> String? {
    guard let index = publishedTabs.all.firstIndex(where: { $0.id == tab }) else { return nil }

    return tabDirectories[index] ?? storedDirectory
  }

  var started = false
  var closed = false

  /// Unsaved work the applet reports, and what its save answers.
  private var storedUnsavedWork: [AppletUnsavedWork] = []

  var unsavedWork: [AppletUnsavedWork] {
    get {
      unsavedWorkReads += 1
      return storedUnsavedWork
    }
    set { storedUnsavedWork = newValue }
  }

  /// Gives the applet one tab's worth of unsaved work, or none, for a test that needs no more.
  func holdUnsaved(_ label: String?) {
    unsavedWork = label.map { [AppletUnsavedWork(label: $0, tab: .make())] } ?? []
  }

  var saveSucceeds = true
  var saves = 0

  /// The entries each save was handed, oldest first.
  var savedEntries: [[AppletUnsavedWork]] = []

  func saveUnsavedWork(_ listed: [AppletUnsavedWork]) async -> Bool {
    saves += 1
    savedEntries.append(listed)

    if let saveHold { await saveHold(listed) }

    if saveSucceeds, !stopped { unsavedWork.removeAll { listed.contains($0) } }

    return saveSucceeds && !stopped
  }

  /// The saves under way, and what the host did with them.
  var savesUnderWay: [AppletUnsavedWork] = [] {
    didSet {
      if savesUnderWay != oldValue { host?.appletDidChange(self) }

      guard savesUnderWay.isEmpty else { return }

      let waiting = saveWaiters

      saveWaiters = []

      for waiter in waiting { waiter.resume() }
    }
  }

  private var saveWaiters: [CheckedContinuation<Void, Never>] = []
  var stops = 0
  var stopped = false

  /// Holds a save until a test lets it go.
  var saveHold: (@MainActor ([AppletUnsavedWork]) async -> Void)?

  func untilSavesEnd() async {
    guard !savesUnderWay.isEmpty else { return }

    await withCheckedContinuation { saveWaiters.append($0) }
  }

  func stopSavesUnderWay(of tabs: Set<AppletTabID>) {
    stops += 1
    stopped = true
    savesUnderWay.removeAll { tabs.contains($0.tab) }
    onStop?()
  }

  /// Runs at each stop, so a held save can end as a real one does.
  var onStop: (@MainActor () -> Void)?

  /// What a dialog calls the running parts. Without it, a running applet names its title.
  var labels: [String]?

  var runningLabels: [String] {
    isRunningSomething ? (labels ?? [title]) : []
  }

  /// Each tab's ID and title, in order. A test sets `tabCount` or `tabTitles` and the tabs follow.
  ///
  /// Changing them tells the host, as a real applet does. The report names the whole list, which is
  /// the form for an applet that does not track what changed. A test that wants a tab to close with
  /// no report calls `removeTab(at:)`.
  private(set) var tabIDs: [AppletTabID] = [.make()]

  var tabTitles: [String] = [] {
    didSet { reportTabs() }
  }

  var tabDetails: [Int: [String]] = [:] {
    didSet { reportTabs() }
  }

  var tabCount: Int {
    get { tabIDs.count }
    set {
      while tabIDs.count < newValue { tabIDs.append(.make()) }
      tabIDs.removeLast(tabIDs.count - max(newValue, 1))
      reportTabs()
    }
  }

  var selectedTabIndex = 0 {
    didSet { if selectedTabIndex != oldValue { reportTabs(.selection) } }
  }

  /// How many reports a multi-step change holds back. The report goes out once, when the change is
  /// done, so the host never reads a list that was half written.
  private var heldReports = 0

  private func reportTabs(_ change: AppletTabChange = .all) {
    guard heldReports == 0 else { return }

    host?.appletTabsDidChange(self, change: change)
  }

  private func holdingReports(_ body: () -> Void) {
    heldReports += 1
    body()
    heldReports -= 1
    reportTabs()
  }

  /// Whether a program's scope holds the tab it runs in, as a terminal's does. A plain fake leaves it
  /// out, so a test can scope a program to others' tabs alone.
  var scopeIncludesSourceTab = false

  /// The grant each tab belongs to, as a browser's tabs do. While any is set, a tab carries the
  /// authority marker of its own grant instead of the one-tab marker.
  var tabOwners: [AppletTabID: AppletCaller] = [:] {
    didSet { reportTabs() }
  }

  /// The first tab shows the applet's title, and the rest show their own or a numbered name.
  var publishedTabs: AppletTabList {
    let tabs = tabIDs.enumerated().map { index, id in
      let title =
        index < tabTitles.count
        ? tabTitles[index] : (index == 0 ? self.title : "\(self.title) \(index + 1)")
      var tab = authority.applyingChip(
        to: AppletTab(id: id, title: title, details: tabDetails[index] ?? []))

      for marker in tabMarkers[id] ?? [] { tab.markers.insert(marker) }

      if !tabOwners.isEmpty {
        if let marker = authority.marker(forTabOwnedBy: tabOwners[id]) {
          tab.markers.insert(marker)
        }

        return tab
      }

      guard tabIDs.count == 1 else { return tab }

      for marker in extraMarkers { tab.markers.insert(marker) }

      return authority.applyingOneTabMarker(to: tab)
    }

    return AppletTabList(
      first: tabs[0], rest: Array(tabs.dropFirst()), selected: tabIDs[selectedTabIndex])
  }

  /// A tab that closed without telling the host, so the palette's list is stale.
  func removeTab(at index: Int) {
    heldReports += 1
    defer { heldReports -= 1 }

    tabIDs.remove(at: index)
    selectedTabIndex = min(selectedTabIndex, tabIDs.count - 1)
  }

  /// A title that changed without telling the host, for a test that then sends the precise report.
  func retitleWithoutReport(at index: Int, to title: String) {
    heldReports += 1
    defer { heldReports -= 1 }

    var titles = tabTitles

    while titles.count <= index { titles.append("\(self.title) \(titles.count + 1)") }

    titles[index] = title
    tabTitles = titles
  }

  /// A tab that opened without telling the host, so the palette's index misses it.
  @discardableResult
  func openTabWithoutReport() -> AppletTabID {
    heldReports += 1
    defer { heldReports -= 1 }

    let id = AppletTabID.make()

    tabIDs.append(id)

    return id
  }

  /// Every tab becomes a new tab, as when an applet is restored from its description.
  func renewTabIDs() {
    tabIDs = tabIDs.map { _ in .make() }
    reportTabs()
  }

  /// The ID of the tab at an index, for a test that aims at it.
  func tabID(_ index: Int) -> AppletTabID { tabIDs[index] }

  /// Tells the host the tab list changed, as an applet would. The caller names the true change.
  func tabsChanged(_ change: AppletTabChange) { host?.appletTabsDidChange(self, change: change) }

  /// Makes `selectTab(id:)` return false even for a tab the applet lists.
  var refusesTabSelection = false

  func selectTab(id: AppletTabID) -> Bool {
    guard !refusesTabSelection, let index = tabIDs.firstIndex(of: id) else { return false }

    selectedTabIndex = index
    return true
  }

  var canOpenTab = false

  /// Whether the applet's tabs start in a directory, as a terminal's do and a browser's do not.
  var tabsStartInDirectory = true

  /// The directory each tab opened through the tab-opening capability was asked to start in.
  var openedTabDirectories: [String?] = []

  /// The directories a tab opened with none named starts from. Nil leaves the choice to the applet.
  var newTabHintValue: DirectoryHint?

  /// When set, the applet cannot start the tab it was asked to open and answers none.
  var refusesOpenedTab = false

  /// The caller each `openTab(startingIn:for:)` was given, in order. Nil is the user's own open.
  var openedTabCallers: [AppletCaller?] = []

  /// What the host said about each open: whether the caller owns the group the pane belongs to.
  var openedTabByGroupOwner: [Bool] = []
  var openedTabs = 0
  var tabsClosed = 0

  func openTab() {
    openedTabs += 1

    holdingReports {
      tabIDs.append(.make())
      selectedTabIndex = tabCount - 1
    }
  }

  func selectTab(at index: Int) {
    guard (0..<tabCount).contains(index) else { return }

    selectedTabIndex = index
  }

  /// When set, the applet answers a tab close with this and changes nothing. A test uses it to stand
  /// in for a dialog the user declined.
  var tabCloseOverride: TabCloseResult?
  var tabCloseRequests = 0

  func closeCurrentTab() async -> TabCloseResult {
    tabCloseRequests += 1

    if let tabCloseOverride { return tabCloseOverride }

    guard tabCount > 1 else { return .nothingToClose }

    tabsClosed += 1

    if let host {
      closedTabs.insert(
        ClosedTab(stamp: host.issueCloseStamp(), title: "\(title) tab \(selectedTabIndex + 1)"),
        at: 0)
    }

    holdingReports {
      tabIDs.remove(at: selectedTabIndex)
      tabTitles = tabTitles.enumerated().filter { $0.offset != selectedTabIndex }.map(\.element)
      selectedTabIndex = min(selectedTabIndex, tabCount - 1)
    }

    return .closed
  }

  /// Every set the host asked the applet to close by ID, oldest first.
  var closeTabsRequests: [[AppletTabID]] = []

  func closeTabs(ids: [AppletTabID]) async -> TabCloseResult {
    closeTabsRequests.append(ids)

    if let tabCloseOverride { return tabCloseOverride }

    let doomed = Set(ids).intersection(tabIDs)

    guard !doomed.isEmpty else { return .declined }

    guard doomed.count < tabCount else { return .nothingToClose }

    tabsClosed += doomed.count

    let kept = tabIDs.indices.filter { !doomed.contains(tabIDs[$0]) }

    holdingReports {
      tabTitles = tabTitles.enumerated().filter { kept.contains($0.offset) }.map(\.element)
      tabIDs = kept.map { tabIDs[$0] }
      selectedTabIndex = min(selectedTabIndex, tabCount - 1)
    }

    return .closed
  }

  struct ClosedTab: Equatable {
    let stamp: UInt64
    let title: String
  }

  /// The tabs the applet closed, newest first.
  var closedTabs: [ClosedTab] = []

  /// Stamps whose reopen fails, as a session that does not start would.
  var failingReopens: Set<UInt64> = []

  /// The stamps reopened, oldest first.
  var reopened: [UInt64] = []

  /// The stamps whose reopen waits on its directory, as the contract holds them.
  var holdingReopens: Set<UInt64> = []

  /// The directories a closed tab asks the window to resolve. A stamp with none reopens with no
  /// directory.
  var closedTabHints: [UInt64: DirectoryHint] = [:]

  /// The directory and selection each finished reopen was handed, by stamp.
  var reopenedDirectories: [UInt64: ResolvedDirectory?] = [:]
  var reopenedSelection: [UInt64: Bool] = [:]
  var reopenedFolders: [UInt64: ReopenFolder] = [:]

  /// The stamps whose reopen ended with no tab, as when the pane went away during the check.
  var endedReopens: [UInt64] = []

  var closedTabStamps: [UInt64] {
    closedTabStampsReads += 1
    return closedTabs.map(\.stamp).filter { !holdingReopens.contains($0) }
  }

  func beginReopen(stamp: UInt64) -> TabReopenStart {
    guard !holdingReopens.contains(stamp),
      let closed = closedTabs.first(where: { $0.stamp == stamp })
    else { return .missing }

    holdingReopens.insert(stamp)

    return closedTabHints[stamp].map { .directory(title: closed.title, hint: $0) }
      ?? .noDirectory(title: closed.title)
  }

  func endReopen(stamp: UInt64) {
    holdingReopens.remove(stamp)
    endedReopens.append(stamp)
  }

  func reopenTab(stamp: UInt64, startingIn folder: ReopenFolder, select: Bool)
    -> TabReopenResult
  {
    reopenedFolders[stamp] = folder
    let directory: ResolvedDirectory? = if case .resolved(let found) = folder { found } else { nil }

    holdingReopens.remove(stamp)

    guard let closed = closedTabs.first(where: { $0.stamp == stamp }) else { return .missing }

    if failingReopens.contains(stamp) {
      return .failed(title: closed.title, reason: "the session did not start")
    }

    closedTabs.removeAll { $0.stamp == stamp }
    reopened.append(stamp)
    reopenedDirectories[stamp] = directory
    reopenedSelection[stamp] = select

    holdingReports {
      tabIDs.append(.make())

      if select { selectedTabIndex = tabCount - 1 }
    }

    return .reopened(title: closed.title)
  }

  /// Why the fake's Clear Screen and Jump Up cannot run, when a test says.
  var commandReason: AppletCommandUnavailable?
  var jumps = 0

  /// The text actions the applet performed, oldest first.
  var textActions: [String] = []
  var canPerformText = true

  /// Whether the fake's Find command is on, and how often it ran.
  var canFind = true
  var finds = 0

  /// The sections the fake publishes, at pane level and for each tab. A test sets them.
  var paneSections: [AppletInspectionSection] = []
  var tabSections: [AppletTabID: [AppletInspectionSection]] = [:]

  /// How the host read them. A read of a tab the applet does not publish now is an unpublished ask.
  var paneSectionCalls = 0
  var tabSectionCalls: [AppletTabID] = []
  var unpublishedAsks = 0

  func inspectionSections() -> [AppletInspectionSection] {
    paneSectionCalls += 1

    return paneSections
  }

  func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection] {
    tabSectionCalls.append(tab)

    if !tabIDs.contains(tab) { unpublishedAsks += 1 }

    return tabSections[tab] ?? []
  }

  func start(origin: StartOrigin) {
    started = true
    startOrigin = origin
    controlAtStart = controls.last ?? .disconnected
  }

  /// Markers the fake's one tab carries besides the authority marker, as a test publishes them.
  var extraMarkers: [AppletMarker] = [] {
    didSet { host?.appletTabsDidChange(self, change: .all) }
  }

  /// Markers a tab carries whatever the tab count, set without telling the host, so a test shows
  /// what a poll finds that no change announced.
  var tabMarkers: [AppletTabID: [AppletMarker]] = [:]

  /// Every marker action the host asked the fake to perform, oldest first.
  var performedMarkerActions: [AppletMarkerAction] = []

  /// The tab each marker action was aimed at, oldest first.
  var performedMarkerTabs: [AppletTabID] = []

  /// What the fake answers a marker action. False says the tab no longer offers it.
  var performsMarkerActions = false

  func performMarkerAction(
    _ action: AppletMarkerAction, kind: AppletMarkerKind, on tab: AppletTabID
  ) -> Bool {
    performedMarkerActions.append(action)
    performedMarkerTabs.append(tab)

    return performsMarkerActions
  }

  /// Every badge reach the host reported, oldest first.
  var badgeReaches: [CGFloat] = []

  func hostBadgeReachDidChange(_ width: CGFloat) {
    badgeReaches.append(width)
  }

  /// The grants the host last said can act on the pane. A one-tab fake marks its tab by them, as a
  /// viewer does.
  var authority = PaneAuthority.none

  /// The budget the window gave the applet for the results it keeps under handles.
  var sharedBudget: ResultBudget?

  func shareResults(_ budget: ResultBudget) {
    sharedBudget = budget
  }

  func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority
    host?.appletTabsDidChange(self, change: .all)
  }

  /// Every control the host pushed, oldest first, and the one the applet had when it started.
  var controls: [PaneControl] = []
  var controlAtStart: PaneControl?

  func controlDidChange(_ control: PaneControl) {
    controls.append(control)
  }

  /// What the host said built the applet when it started it.
  var startOrigin: StartOrigin?
  func close() { closed = true }

  /// How many times the host said the app is quitting, and the title the applet takes then, as an
  /// applet that saves something only at quit.
  var willQuitCount = 0
  var titleAtQuit: String?

  func willQuit() {
    willQuitCount += 1
    if let titleAtQuit { title = titleAtQuit }
  }
  var focusCount = 0

  func focus() { focusCount += 1 }

  /// The palettes the host handed over, oldest first.
  var palettes: [ThemePalette] = []

  func apply(_ palette: ThemePalette) { palettes.append(palette) }

  /// When set, the description stays fixed while the title changes, as a terminal's does.
  var fixedDescription: AppletDescription?

  /// The sources the pane-local Open handed the applet, and the error it throws, when set.
  var replacedSources: [(file: URL, start: String)] = []
  var replaceFailure: Error?

  /// The requests the pane-local Open asked its panel with, and what the panel answers.
  var pickerRequests: [OpenPanelRequest] = []
  var pickerAnswer: [URL] = []
  var directoryResolver = DirectoryResolver.testing()

  /// When set, the applet loads a source aside, and this makes the load. The applet never calls
  /// `replaceSource` for a source it loads aside.
  var beginsAside: ((URL, String) -> AsideLoad?)?

  /// The description carries the title, so a test can tell which applet a reopened pane came from.
  func describe() -> AppletDescription {
    describeCalls += 1

    return fixedDescription
      ?? AppletDescription(
        type: "fake", version: 1, payload: .string(title),
        undoState: undoState.map(AppletUndoState.init))
  }

  /// What the window's save and change check ask for. A test sets `savedStateRevision` to make the
  /// applet one that keeps a revision, and reads the count to show how often the window asked.
  var savedStateRevision: UInt64?
  var savedDescriptionCalls = 0

  func savedDescription() -> AppletDescription {
    savedDescriptionCalls += 1

    return fixedDescription?.withoutUndoState
      ?? AppletDescription(type: "fake", version: 1, payload: .string(title))
  }

  /// The undo-only part of the description: the closed tabs, newest first, as a terminal carries
  /// them.
  var undoState: JSONValue? {
    guard !closedTabs.isEmpty else { return nil }

    return .array(
      closedTabs.map {
        .object(["stamp": .number(Double($0.stamp)), "title": .string($0.title)])
      })
  }

  /// Takes the closed tabs back from a description, as a reopened pane does.
  func restoreClosedTabs(from description: AppletDescription) {
    guard case .array(let entries)? = description.undoState?.value(as: JSONValue.self) else {
      return
    }

    closedTabs = entries.compactMap { entry in
      guard case .object(let fields) = entry, case .number(let stamp)? = fields["stamp"],
        case .string(let title)? = fields["title"]
      else { return nil }

      return ClosedTab(stamp: UInt64(stamp), title: title)
    }
  }
}

extension FakeApplet {
  /// Commands shaped like the terminal's, so the window's tab and text size paths have something
  /// to run. The type is `fake`, so the IDs are `fake.new-tab` and so on.
  static let commandSet: AppletCommandSet = {
    @MainActor func fake(_ applet: any Applet) -> FakeApplet? { applet as? FakeApplet }

    @MainActor func several(_ applet: any Applet) -> Bool { (fake(applet)?.tabCount ?? 1) > 1 }

    @MainActor func text(
      _ name: String, _ title: String, _ key: KeyChord?, _ home: AppletMenuHome = .view
    )
      -> AppletCommand
    {
      AppletCommand(
        name: name, title: title, key: key, home: home,
        isAvailable: { fake($0)?.canPerformText == true },
        run: { fake($0)?.textActions.append(name) })
    }

    var commands = [
      AppletCommand(
        name: "new-tab", title: "New Tab", key: KeyChord("t"), home: .file, section: 1,
        isAvailable: { fake($0)?.canOpenTab == true }, run: { fake($0)?.openTab() }),
      AppletCommand(
        name: "next-tab", title: "Select Next Tab", home: .window, section: 1,
        isAvailable: several,
        run: { fake($0)?.step(by: 1) }),
      AppletCommand(
        name: "previous-tab", title: "Select Previous Tab", home: .window, section: 1,
        isAvailable: several,
        run: { fake($0)?.step(by: -1) }),
      text("bigger-text", "Bigger Text", KeyChord("+")),
      text("actual-size", "Actual Size", KeyChord("0")),
      AppletCommand(
        name: "clear", title: "Clear Screen", key: KeyChord("l"), home: .applet,
        isAvailable: { fake($0)?.canPerformText == true },
        unavailable: { fake($0)?.commandReason },
        run: { fake($0)?.textActions.append("clear") }),
      AppletCommand(
        name: "jump-up", title: "Jump Up", key: KeyChord("\u{F700}"), home: .applet,
        listedInPalette: false, unavailable: { fake($0)?.commandReason },
        run: { fake($0)?.jumps += 1 }),
      AppletCommand(
        name: "find", title: "Find\u{2026}", key: KeyChord("f"), home: .editFind,
        isAvailable: { fake($0)?.canFind == true }, run: { fake($0)?.finds += 1 }),
    ]

    for number in 1...9 {
      commands.append(
        AppletCommand(
          name: number == 9 ? "last-tab" : "tab-\(number)", title: "Select Tab \(number)",
          key: KeyChord(String(number)), home: .window, section: 1, listedInPalette: false,
          isAvailable: several,
          run: { fake($0)?.selectTab(at: number == 9 ? (fake($0)?.tabCount ?? 1) - 1 : number - 1) }
        ))
    }

    return AppletCommandSet(typeID: "fake", menuTitle: "Fake", commands: commands)
  }()

  fileprivate func step(by step: Int) {
    selectedTabIndex = (selectedTabIndex + step + tabCount) % tabCount
  }
}

extension CommandRegistry {
  /// A registry with the fake applet's commands, for windows whose panes are fake applets.
  static func testing() -> CommandRegistry {
    let registry = CommandRegistry(
      screenshots: ScreenshotService(
        pasteboard: NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)"))))
    registry.register(FakeApplet.commandSet)
    return registry
  }
}

extension CommandID {
  static let fakeNewTab: CommandID = "fake.new-tab"
  static let fakeNextTab: CommandID = "fake.next-tab"
  static let fakePreviousTab: CommandID = "fake.previous-tab"
  static let fakeBiggerText: CommandID = "fake.bigger-text"
  static let fakeActualSize: CommandID = "fake.actual-size"
  static let fakeClear: CommandID = "fake.clear"
  static let fakeJumpUp: CommandID = "fake.jump-up"
  static let fakeFind: CommandID = "fake.find"

  static func fakeTab(_ number: Int) -> CommandID {
    CommandID(number == 9 ? "fake.last-tab" : "fake.tab-\(number)")
  }
}

extension FakeApplet {
  /// Posts through the host the window handed this applet, as a real applet does.
  func say(_ level: StatusLevel, _ text: String) {
    host?.applet(self, post: level, text: text)
  }

  /// Records in the history through the host, as a real applet does.
  func note(_ level: StatusLevel, _ text: String) {
    host?.applet(self, recordInHistory: level, text: text)
  }
}

extension AppletHost {
  /// Records `text` in the window's history without a turn on the bar and without an unseen
  /// signal. Returns the record's ID.
  @discardableResult
  func applet(
    _ applet: any Applet, recordInHistory level: StatusLevel, text: String
  ) -> StatusRecordID? {
    self.applet(applet, send: .historyOnly, level: level, text: text)
  }
}

extension FakeApplet: TabOpening {
  var newTabHint: DirectoryHint? { newTabHintValue }

  func openTab(
    startingIn directory: ResolvedDirectory?, for caller: AppletCaller?, byGroupOwner: Bool
  ) -> AppletTabID? {
    guard canOpenTab, !refusesOpenedTab else { return nil }

    openedTabDirectories.append(directory?.path)
    openedTabCallers.append(caller)
    openedTabByGroupOwner.append(byGroupOwner)
    openTab()

    return tabID(tabCount - 1)
  }
}

/// A member that follows the terminal's and the browser's owner rule. Every new control generation
/// clears its owners, and a tab marked as opened by the group's owner has an owner again only when
/// the host hands it back. A test marks tabs through `mark`, or the host does through the first tab.
@MainActor
final class MarkedTabsApplet: FakeApplet, GroupMarkedTabOwning {
  private(set) var marked: Set<AppletTabID> = []
  private var generation: UInt64?

  /// The grants the host handed the marked tabs to, oldest first.
  private(set) var handBacks: [AppletCaller] = []

  var tabOpenCommand = "open-tab"

  /// The title every marked tab reports to the consent text.
  var markedTitle = "Marked"

  var markedTabTitles: [String] { tabIDs.filter { marked.contains($0) }.map { _ in markedTitle } }

  func mark(_ index: Int) { marked.insert(tabID(index)) }

  func markFirstTabOpenedByGroupOwner() { mark(0) }

  func adoptFirstTab(for caller: AppletCaller) {
    tabOwners[tabID(0)] = caller
    mark(0)
  }

  func tabOwner(of tab: AppletTabID) -> AppletCaller? { tabOwners[tab] }

  func handMarkedTabs(to caller: AppletCaller) {
    handBacks.append(caller)

    for id in marked { tabOwners[id] = caller }
  }

  override func controlDidChange(_ control: PaneControl) {
    super.controlDidChange(control)

    if control.generation != generation {
      generation = control.generation
      tabOwners = [:]
    }
  }
}

/// An applet that owns its input and could also take a source, as a REPL that shows a transcript
/// would. It proves the refusal is the declared property and not a missing capability.
@MainActor
final class OwnedInputApplet: FakeApplet, InputOwning {}

/// A view that records its size when it first joins a window. AppKit solves an applet's
/// constraints from that moment, so a zero size there breaks any constraint that needs room.
final class WindowEntryView: NSView {
  private(set) var sizeOnEntry: CGSize?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    if window != nil, sizeOnEntry == nil { sizeOnEntry = frame.size }
  }
}

/// Every tab of a fake belongs to whoever asks, until a test gives tabs owners. Then a program's
/// scope is the tabs it owns, as a browser's is, plus the tab it runs in when a test turns that on.
extension FakeApplet: TabScoping {
  func tabScope(of caller: CaptureCaller) -> Set<AppletTabID> {
    guard !tabOwners.isEmpty, let identity = caller.identity else { return Set(tabIDs) }

    var scope = Set(tabOwners.filter { $0.value == identity }.keys)

    if scopeIncludesSourceTab, let source = caller.sourceTab, tabIDs.contains(source) {
      scope.insert(source)
    }

    return scope
  }
}

/// An aside load that a test holds open. It returns once `commit()` runs, throws what `fail`
/// gives, and throws a cancellation when it is cancelled first.
@MainActor
final class HeldAside {
  let file: URL
  private(set) var task: AsideLoad?
  private let gate: AsyncThrowingStream<Void, any Error>.Continuation

  init(_ file: URL) {
    self.file = file

    let (stream, gate) = AsyncThrowingStream<Void, any Error>.makeStream()
    self.gate = gate

    task = Task {
      for try await _ in stream {}

      try Task.checkCancellation()
    }
  }

  func commit() { gate.finish() }

  func fail(_ error: any Error) { gate.finish(throwing: error) }
}
