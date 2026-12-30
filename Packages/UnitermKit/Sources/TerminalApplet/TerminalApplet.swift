import AppKit
import AppletKit
import BrowserModel
import DirectoryResolution
import OSLog
import StatusKit
import TerminalSurface
import Theme

/// Lays out the tab bar above the terminals. A tab's view fills the space under the bar.
@MainActor
private final class TerminalContainerView: NSView {
  var onResize: (() -> Void)?

  override var isFlipped: Bool { true }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    super.resizeSubviews(withOldSize: oldSize)
    onResize?()
  }
}

/// The terminal applet. It talks to the terminal only through the session protocol.
///
/// Shell mode runs the user's login shell in any number of tabs. Each tab is its own session, so
/// each has its own tty. Program mode runs one program in one tab and opens no others. The tab bar
/// shows only while there is more than one tab.
@MainActor
public final class TerminalApplet: Applet, TabOpening, InputOwning, GroupMarkedTabOwning,
  QuitSettling
{
  /// The longest notification text that reaches the status bar.
  static let maximumMessageLength = 200

  /// One tab: a session, and what the applet knows about it.
  @MainActor
  final class Tab {
    /// Names the tab to the palette. A restored tab is a new tab, so it gets a new ID.
    let id = AppletTabID.make()

    /// The tab's published entry. The applet owns it and changes it in place, so the tab's
    /// accessibility element stays the same object for as long as the tab lives. The applet's store
    /// holds it while the tab is open.
    let entry: AppletTabEntry

    /// What the tab has to start. A tab whose directory is still being checked has no launch yet.
    /// The launch exists once the check answers, and the session starts from it. Only `started`
    /// writes it, so the saved record cannot go stale.
    private(set) var start: TabStart

    /// Counts the presses of "Start in Home Folder". A check reply carries the generation it began
    /// under, and a reply from an earlier one starts nothing.
    var generation = 0

    /// Why the tab's folder could not be checked, while the tab offers Try Again. Nil while it
    /// waits for an answer. A check that starts by itself leaves it in place until it answers.
    var unchecked: UncheckedFolder?

    /// How many checks uniterm has made by itself since the user last asked, and when the next may
    /// start.
    var automaticChecks = 0
    var nextAutomaticCheck: SuspendingClock.Instant?

    /// Ends when the tab is removed or its pane closes. A question the tab asked ends with it.
    let lifetime = LinkLifetime()
    var session: (any TerminalSession)?
    var title: String

    /// The directory the shell last reported, or the one the tab started in. Only `report` and
    /// `started` write it.
    private(set) var workingDirectory: String?

    /// What the shell itself last reported, such as through OSC 7. Unlike `workingDirectory`, it is
    /// never seeded from the launch or a restored description, so it is nil until a report arrives.
    var shellReportedDirectory: String?
    var failedExitCode: Int?

    /// The session's commands as of its last answer, and when that was.
    var commands: TerminalCommands?
    var commandsReadAt = SuspendingClock.now

    /// The command the last jump landed on, while the view stays on its first row and no other
    /// command starts.
    var jumpTarget: TerminalCommandNumber?

    /// How many commands had started when the last jump landed.
    var startedAtJump: UInt64 = 0
    var processIdentity: (pid: pid_t, started: Int)?

    /// The link under the pointer as of its last hover, exactly as libghostty reported it. A click
    /// opens only a link whose text equals it.
    var hoveredLink: String?

    /// True while a click's check of the file system runs. The check opens a path a program chose,
    /// and on a dead network mount it never returns. One check per tab bounds the threads a click
    /// loop can park.
    var verifyingLink = false

    /// Why this tab's output may be from another host. It is set once and lives as long as the
    /// session. libghostty cannot mark single rows, so it covers the whole tab.
    var remoteSource: RemoteSource?

    /// Looks for a remote client below the session's root process, until one is found.
    var remoteWatcher: (any RemoteClientWatching)?

    /// A program-mode tab restored from a description. It has no session until the user runs it.
    var awaitingRun = false

    /// Earlier output the tab's next session shows above its first prompt. The session takes it as
    /// it starts, so the text is not held for the tab's whole life. A session that could not show
    /// it hands it back, and it stays here ahead of that session's own output.
    var pendingReplay: TerminalScrollback?

    /// The ID of the scrollback this tab saved as the app quit. The tab's description names it.
    /// Only `saveScrollback` writes it.
    private(set) var savedScrollback: String?

    /// True when the owner of the pane's group opened this tab. The tab's saved part holds it, and
    /// no change of control clears it. Only `markOpenedByGroupOwner` writes it after the tab is
    /// built.
    private(set) var openedByGroupOwner: Bool

    /// The tab's saved part, encoded through `TerminalDescription.Tab`'s own coding. Every write to
    /// a saved field ends in `refreshRecord`, which rebuilds it only when a saved value really
    /// changed. A save copies it and encodes nothing.
    private(set) var record: JSONValue

    /// How many times the record was built. A test reads it to show a save builds none.
    private(set) var recordBuilds = 0

    /// What the record was built from, so an equal write rebuilds nothing.
    private var recorded: TerminalDescription.Tab

    /// Runs after the record changed, so the applet can move its saved-state revision.
    var onSavedChange: (@MainActor () -> Void)?

    init(start: TabStart, title: String, openedByGroupOwner: Bool = false) {
      self.start = start
      self.title = title
      self.entry = AppletTabEntry(id: id, title: title)
      self.workingDirectory = start.reportedPath
      self.openedByGroupOwner = openedByGroupOwner

      let first = TerminalDescription.Tab(
        workingDirectory: start.reportedPath, startDirectory: start.startPath,
        openedByGroupOwner: openedByGroupOwner)
      recorded = first
      record = Self.encode(first)
      recordBuilds = 1
    }

    /// The directory the tab's shell started in, or the one it was asked for while it waits.
    var startPath: String? { start.startPath }

    /// The tab as a description holds it. A closed tab's entry leaves the scrollback out, since
    /// only a quit writes one, and leaves the mark out, since a tab brought back by Reopen Closed
    /// Tab is the user's.
    func descriptionTab(forClosing closing: Bool = false) -> TerminalDescription.Tab {
      TerminalDescription.Tab(
        workingDirectory: workingDirectory, startDirectory: startPath,
        scrollback: closing ? nil : savedScrollback,
        openedByGroupOwner: closing ? false : openedByGroupOwner)
    }

    func markOpenedByGroupOwner() {
      guard !openedByGroupOwner else { return }

      openedByGroupOwner = true
      refreshRecord()
    }

    /// Takes the directory the shell reported. An equal report changes nothing.
    func report(directory: String?) {
      workingDirectory = directory
      refreshRecord()
    }

    /// Takes the launch the session starts from, and the directory it starts in.
    func started(from launch: TerminalLaunch) {
      start = .ready(launch)
      workingDirectory = launch.workingDirectory.path
      refreshRecord()
    }

    func saveScrollback(_ id: String?) {
      savedScrollback = id
      refreshRecord()
    }

    private func refreshRecord() {
      let fresh = descriptionTab()

      guard fresh != recorded else { return }

      recorded = fresh
      record = Self.encode(fresh)
      recordBuilds += 1
      onSavedChange?()
    }

    private static func encode(_ tab: TerminalDescription.Tab) -> JSONValue {
      do {
        return try JSONValue(encoding: tab)
      } catch {
        preconditionFailure("a terminal tab always encodes: \(error)")
      }
    }

    var isWaitingForDirectory: Bool {
      if case .waiting = start { return true }

      return false
    }

    var isRunningSomething: Bool {
      guard let session, !session.hasExited else { return false }

      return session.isRunningSomething
    }
  }

  /// A folder that could not be checked, or is not there, and why the tab still waits.
  struct UncheckedFolder: Equatable {
    static let goneReason = "No folder is at this path now."

    var path: String
    var reason: String
    var isGone = false
    var answers = false
  }

  /// Where a tab is in starting its session.
  enum TabStart {
    /// The tab's directory is being checked off the main thread. The hint is what it was asked
    /// for.
    case waiting(DirectoryHint)

    /// The directory is resolved, and the launch is what the session starts from.
    case ready(TerminalLaunch)

    var reportedPath: String? {
      switch self {
      case .waiting(let hint): return hint.reported
      case .ready(let launch): return launch.workingDirectory.path
      }
    }

    /// The directory the shell starts in, or the one it was asked for while it waits.
    var startPath: String? {
      switch self {
      case .waiting(let hint): return hint.starting
      case .ready(let launch): return launch.workingDirectory.path
      }
    }
  }

  /// What made a tab's output look remote.
  enum RemoteSource: Equatable {
    /// A remote client ran below the session's root. The value is its name.
    case client(String)

    /// A program reported a working directory on another host. The value is the host.
    case host(String)
  }

  /// What the preview says in place of a path while the tab's output may be remote.
  static let remoteNotice = "This output may be from another host. A click opens nothing."

  /// What the preview says below a web address from remote output whose host may be this Mac. The
  /// click still opens it, since under an `ssh -L` forward that is the address the user wants.
  static let localAddressNotice = "This address resolves on this Mac, not on the other host."

  private static let defaultTitle = "Terminal"

  /// Debug-level only. It logs outcomes and lengths, never the text of a link.
  private static let linkLog = Logger(subsystem: "dev.uniterm.app", category: "terminal-link")

  /// Logs a failed save, never the text.
  private static let scrollbackLog = Logger(subsystem: "dev.uniterm.app", category: "terminal")

  public let typeID = TerminalDescription.typeID
  public let view: NSView

  public weak var host: (any AppletHost)?

  public private(set) var segments: [AppletSegment] = []

  private let container = TerminalContainerView()

  /// Holds every session's view. Each one fills it through its autoresizing mask, so AppKit sizes
  /// every live session, hidden ones included, and a resize never walks the tab list.
  let sessionArea = NSView()

  private let tabBar = AppletTabBar()
  private let runPrompt = TerminalRunPrompt()
  static let waitingLabels = DirectoryWaitingView.Labels(
    buttonTitle: "Start in Home Folder", viewIdentifier: "terminal-waiting-view",
    folderIdentifier: "terminal-waiting-folder",
    buttonIdentifier: "terminal-waiting-home-button")

  let waitingView = DirectoryWaitingView(labels: TerminalApplet.waitingLabels)

  /// The waiting view's Try Again. It shows only while the selected tab's folder could not be
  /// checked.
  private var retryButton: NSButton?

  /// The time that spaces the checks uniterm makes by itself. A test moves it.
  var now: () -> SuspendingClock.Instant = { SuspendingClock.now }

  /// Waits out what is left between two checks that uniterm makes by itself. A test holds it.
  var pause: @MainActor (Duration) async throws -> Void = {
    try await Task.sleep(for: $0, clock: .suspending)
  }

  /// Asks VoiceOver to read why a folder could not be checked. A test reads what would be said.
  var postAnnouncement: (String) -> Void = { text in
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }

  private var announced: String?
  let linkPreview = TerminalLinkPreview()
  let commandGutter = TerminalCommandGutter()
  let commandDetails = TerminalCommandDetails()
  let commandRefresh = TerminalCommandRefresh()
  private let engine: any TerminalEngine
  let mode: TerminalDescription.Mode
  private let commandLine: String?
  private let shellEnvironment: [String: String]

  /// The program's words in program mode, and none in shell mode.
  private let programWords: [String]

  /// Checks every directory a tab starts in, off the main thread. The app has one.
  private let directories: DirectoryResolver

  /// Where shell tabs keep their scrollback from a quit to the next launch. Nil keeps none.
  private let scrollbackStore: ScrollbackStore?

  private var table: TerminalTabTable {
    didSet { savedStateChanged() }
  }

  /// Every tab, in the order the bar shows them. It is never empty. Only `splice` writes the table.
  var tabs: [Tab] { table.list }

  /// The tab with this ID, or nil when it closed. A hash, never a scan.
  func tabByID(_ id: AppletTabID) -> Tab? { table.byID[id] }

  private var selectedIndex: Int {
    didSet {
      if selectedIndex != oldValue { savedStateChanged() }

      if tabs.indices.contains(selectedIndex) { tabStore.selected = tabs[selectedIndex].id }
    }
  }

  /// Counts the saved changes. See `savedStateRevision`.
  private(set) var revision: UInt64 = 0

  public var savedStateRevision: UInt64? { revision }

  /// How many undo parts were encoded. A test reads it to show a save encodes none.
  private(set) var undoPartBuilds = 0

  /// Moves the revision. Every write to the tab list, the selection, or a tab's record reaches it.
  /// An extra move costs one save.
  private func savedStateChanged() {
    revision &+= 1
  }

  /// Wires a tab's record to the revision.
  private func watch(_ tab: Tab) {
    tab.onSavedChange = { [weak self] in self?.savedStateChanged() }
  }

  /// The tab and the session view that showed as of the last refresh. A refresh hides only that
  /// tab and shows only the selected one, so its work does not grow with the tab count. The view
  /// is kept too, since a tab that stays selected gains a session when its program runs.
  private weak var shownTab: Tab?
  private weak var shownView: NSView?

  private var started = false
  private var closed = false
  private var closingTab = false

  /// The waiting tab the host or the user last asked to take the keyboard. AppKit may also make the
  /// waiting view first responder on its own when a window opens, and that is not a request. Only a
  /// request lets the shell take the keyboard once its check answers.
  private var keyboardAskedFor: AppletTabID?

  /// The check each waiting tab runs, by tab. A test waits on them through `settleStarts`.
  private var pendingStarts: [AppletTabID: Task<Void, Never>] = [:]

  /// The one check that waits for the spacing to end, for the tab that has the keyboard.
  private var deferredCheck: (tab: AppletTabID, task: Task<Void, Never>)?

  /// The closed tabs whose reopen waits on its directory check. They are hidden from
  /// `closedTabStamps`, so a second request starts nothing, and the depth trim never evicts them.
  private var reopening: Set<UInt64> = []

  /// The close question being asked, with the tabs it names. It ends when none of them is left.
  private var closeQuestion: (tabs: [Tab], lifetime: LinkLifetime)?

  /// Makes the watcher that looks for a remote client in a session's process tree. Tests replace
  /// it.
  var makeRemoteWatcher: RemoteWatcherFactory = { root, found in
    RemoteClientWatcher(root: root, found: found)
  }

  /// The check and the open of the last click on a path, or the send of the last web link. A test
  /// waits on it.
  private(set) var linkClick: Task<Void, Never>?

  /// The most closed tabs the applet remembers. A policy value with no setting, equal to the
  /// window's pane undo depth.
  static let closedTabDepth = 20

  /// The tabs the user closed, newest first. They live in memory with the window's undo state and
  /// ride in the description's undo-only part, so a reopened pane brings them back.
  private var closedTabs: [TerminalDescription.ClosedTab] = []

  /// Notifications reach the status bar through this.
  private var alerts = AppletAlerts()

  /// Shows a command's context menu. A test records it instead.
  var presentContextMenu: (NSMenu, NSEvent, NSView) -> Void = {
    AppletContextMenu.present($0, event: $1, from: $2)
  }

  /// What says how the newest copy of a command went. A test waits for it.
  private(set) var pendingCopy: Task<Void, Never>?

  /// The pane's control state, as the host last pushed it. Every session gets the clipboard policy
  /// it implies, from its creation on.
  private var control = PaneControl.disconnected

  /// What the host last said about who acts for the pane. A terminal takes neither commands nor
  /// sent content, so only the tabs a controller acts for matter here.
  private var authority = PaneAuthority.none

  /// The program that opened each tab, or that a layout opened the pane's first tab for. A tab the
  /// user opened has no entry. A program's capture reaches only the tabs it owns and the tab it
  /// acts for. The entries end with the grant, with any change of the pane's control, and with the
  /// tab. After a change, the host gives the tabs the group's owner opened back to that owner while
  /// the pane is remote-controlled, through `handMarkedTabs(to:)`.
  var tabOwners: [AppletTabID: AppletCaller] = [:]

  /// The generation of the control the owners were recorded under.
  private var controlGeneration: UInt64?

  private var clipboardPolicy: TerminalClipboardPolicy {
    TerminalClipboardPolicy(controlled: control.isControlled, generation: control.generation)
  }

  /// A shell in one tab, with the launch as given. The launch already holds a resolved directory.
  public convenience init(
    engine: any TerminalEngine, launch: TerminalLaunch, directories: DirectoryResolver,
    scrollbackStore: ScrollbackStore? = nil
  ) {
    self.init(
      engine: engine, mode: .shell, commandLine: nil, programWords: [],
      shellEnvironment: launch.environment, starts: [.ready(launch)], selected: 0,
      directories: directories, scrollbackStore: scrollbackStore)
  }

  /// A shell in one tab. A resolved start begins at once. A held one is checked off the main thread
  /// when the pane starts, and the tab waits for the answer. With no start, the shell starts in
  /// the home folder. The terminal engine never picks a directory on its own.
  public convenience init(
    engine: any TerminalEngine, start: StartDirectory? = nil, directories: DirectoryResolver,
    scrollbackStore: ScrollbackStore? = nil
  ) {
    self.init(
      engine: engine, mode: .shell, commandLine: nil, programWords: [], shellEnvironment: [:],
      starts: [Self.firstStart(start, home: directories.home)], selected: 0,
      directories: directories, scrollbackStore: scrollbackStore)
  }

  /// One program in one tab. The line is split into words, and no shell interprets the user's
  /// text. It throws when the line is empty, has an unclosed quote, or holds shell syntax that is
  /// not quoted. The directory is chosen as for a shell.
  public convenience init(
    engine: any TerminalEngine, program line: String, start: StartDirectory? = nil,
    directories: DirectoryResolver
  ) throws {
    let words = try ShellWords.split(line)

    self.init(
      engine: engine, mode: .program, commandLine: line, programWords: words,
      shellEnvironment: [:], starts: [Self.firstStart(start, home: directories.home, words: words)],
      selected: 0, directories: directories)
  }

  /// Restores an applet from a description. A shell description starts a fresh shell in each tab.
  /// A program description starts nothing. It shows the command with a Run button.
  ///
  /// Each tab waits for its directory to be checked off the main thread, and starts when the check
  /// answers. The order is the directory its shell reported last, then the tab's starting
  /// directory, then the home directory.
  ///
  /// A shell tab saved at quit shows its scrollback above its first prompt. The restore value
  /// reads the store's file. The build deletes it. A program tab's saved file is deleted unread,
  /// since the tab comes back waiting to run.
  public convenience init(
    engine: any TerminalEngine, restoring description: AppletDescription,
    directories: DirectoryResolver, scrollbackStore: ScrollbackStore? = nil
  ) throws {
    try self.init(
      engine: engine, restored: TerminalRestoreValue(description, scrollbackStore: scrollbackStore),
      directories: directories, scrollbackStore: scrollbackStore)
  }

  /// The restore a launch uses. The value came from the step, which ran off the main thread.
  public convenience init(
    engine: any TerminalEngine, restored value: TerminalRestoreValue,
    directories: DirectoryResolver, scrollbackStore: ScrollbackStore? = nil
  ) throws {
    let decoded = value.description
    let carried = value.closedTabs

    let marks = decoded.tabs.map(\.openedByGroupOwner)

    let starts = decoded.tabs.map {
      TabStart.waiting(
        DirectoryHint(reported: $0.workingDirectory, starting: $0.startDirectory))
    }

    switch decoded.mode {
    case .shell:
      self.init(
        engine: engine, mode: .shell, commandLine: nil, programWords: [], shellEnvironment: [:],
        starts: starts, selected: decoded.selectedTab, marks: marks, directories: directories,
        scrollbackStore: scrollbackStore)

      for (tab, (saved, text)) in zip(tabs, zip(decoded.tabs, value.scrollback)) {
        tab.pendingReplay = text

        if let id = saved.scrollback { scrollbackStore?.remove(id) }
      }

    case .program:
      guard let line = decoded.command else {
        throw AppletRestoreError.corrupt("terminal description has a program with no command")
      }

      let words: [String]
      do {
        words = try ShellWords.split(line)
      } catch {
        throw AppletRestoreError.corrupt("terminal description has a command that does not parse")
      }

      self.init(
        engine: engine, mode: .program, commandLine: line, programWords: words,
        shellEnvironment: [:], starts: starts, selected: decoded.selectedTab, marks: marks,
        directories: directories, scrollbackStore: scrollbackStore)

      for saved in decoded.tabs {
        if let id = saved.scrollback { scrollbackStore?.remove(id) }
      }

      for tab in tabs { tab.awaitingRun = true }
      refreshTabs()
    }

    closedTabs = Array(carried.prefix(Self.closedTabDepth))
  }

  /// The restore pair the app registers: the step decodes and reads each shell tab's scrollback off
  /// the main thread, and the build makes the tabs and deletes the files.
  public static func restoration(
    engine: any TerminalEngine, directories: DirectoryResolver, scrollbackStore: ScrollbackStore?
  ) -> AppletRestoration {
    AppletRestoration(
      typeID: TerminalDescription.typeID,
      step: { try TerminalRestoreValue($0, scrollbackStore: scrollbackStore) },
      build: {
        try TerminalApplet(
          engine: engine, restored: $0, directories: directories, scrollbackStore: scrollbackStore)
      })
  }

  private init(
    engine: any TerminalEngine, mode: TerminalDescription.Mode, commandLine: String?,
    programWords: [String], shellEnvironment: [String: String], starts: [TabStart], selected: Int,
    marks: [Bool] = [], directories: DirectoryResolver, scrollbackStore: ScrollbackStore? = nil
  ) {
    self.engine = engine
    self.directories = directories
    self.scrollbackStore = scrollbackStore
    self.mode = mode
    self.commandLine = commandLine
    self.programWords = programWords
    self.shellEnvironment = shellEnvironment
    self.selectedIndex = selected
    self.view = container

    let title = Self.initialTitle(for: programWords)
    let first = starts.enumerated().map { index, start in
      Tab(
        start: start, title: title,
        openedByGroupOwner: marks.indices.contains(index) && marks[index])
    }
    let store = AppletTabStore(
      entries: first.map(\.entry),
      selected: first.indices.contains(selected) ? first[selected].id : nil)

    table = TerminalTabTable(first)
    tabStore = store
    publishedTabs = AppletTabList(following: store)

    store.details = { [weak self] id in
      self?.table.byID[id]?.workingDirectory.map { [$0] } ?? []
    }

    for tab in first { watch(tab) }

    container.setAccessibilityIdentifier("terminal-applet")
    container.addSubview(tabBar)
    container.addSubview(sessionArea)
    container.addSubview(commandGutter)
    container.addSubview(commandDetails)
    container.addSubview(runPrompt)
    container.addSubview(waitingView)
    container.addSubview(linkPreview)
    runPrompt.isHidden = true
    waitingView.isHidden = true
    runPrompt.onRun = { [weak self] in self?.runPendingProgram() }
    runPrompt.onClose = { [weak self] in self?.closePendingProgram() }
    waitingView.onStartInHome = { [weak self] in self?.startSelectedTabInHome() }
    retryButton = waitingView.addAction(
      title: "Try Again", identifier: "terminal-waiting-retry-button"
    ) { [weak self] in self?.tryAgain() }
    retryButton?.isHidden = true
    waitingView.onTakeKeyboard = { [weak self] in self?.waitingViewTookKeyboard() }
    waitingView.onGiveUpKeyboard = { [weak self] in self?.dropDeferredCheck() }
    waitingView.onPress = { [weak self] in self?.keyboardAskedFor = self?.selectedTab?.id }
    container.onResize = { [weak self] in self?.layoutContents() }
    commandRefresh.flush = { [weak self] due in self?.readCommands(of: due) }
    commandRefresh.interval = { [weak container] in
      let screen = container?.window?.screen ?? NSScreen.main
      let rate = screen?.maximumFramesPerSecond ?? 0

      return .seconds(1) / (rate > 0 ? rate : 60)
    }
    commandGutter.summary = { [weak self] number in self?.summary(of: number) ?? "" }
    commandGutter.forward = { [weak self] event in
      self?.selectedTab?.session?.forwardMouse(event)
    }
    commandGutter.openMenu = { [weak self] event in
      guard let self else { return false }

      return showCommandMenu(for: event)
    }

    tabBar.onSelect = { [weak self] id in
      guard let self, let index = self.tabByID(id)?.entry.position else { return }

      self.selectTab(at: index)
    }
    tabBar.onNew = { [weak self] in self?.openTab() }
    tabBar.onClose = { [weak self] id in
      guard let self, self.tabByID(id) != nil else { return }

      Task { @MainActor [weak self] in _ = await self?.closeTabs(ids: [id]) }
    }
    tabBar.onMenu = { [weak self] id in
      guard let self else { return nil }

      return self.host?.applet(self, menuForTab: id)
    }

    refreshTabs()
  }

  /// The first tab of a new applet. A resolved directory starts at once, a held one waits for its
  /// check, and none starts in home.
  private static func firstStart(
    _ start: StartDirectory?, home: ResolvedDirectory, words: [String] = []
  ) -> TabStart {
    switch start {
    case .resolved(let directory):
      return .ready(launch(in: directory, fallback: home, words: words, environment: [:]))

    case .held(let path):
      return .waiting(DirectoryHint(reported: path))

    case nil:
      return .ready(launch(in: home, fallback: home, words: words, environment: [:]))
    }
  }

  private static func launch(
    in directory: ResolvedDirectory, fallback: ResolvedDirectory, words: [String],
    environment: [String: String]
  ) -> TerminalLaunch {
    words.isEmpty
      ? .loginShell(
        workingDirectory: directory, fallbackDirectory: fallback, environment: environment)
      : .program(
        words, workingDirectory: directory, fallbackDirectory: fallback, environment: environment)
  }

  /// What a tab starts once its directory is resolved: a login shell, or the program.
  private func launch(in directory: ResolvedDirectory) -> TerminalLaunch {
    Self.launch(
      in: directory, fallback: directories.home, words: programWords, environment: shellEnvironment)
  }

  private static func initialTitle(for words: [String]) -> String {
    guard let first = words.first else { return defaultTitle }

    let name = (first as NSString).lastPathComponent
    return name.isEmpty ? first : sanitized(name, limit: 80)
  }

  // MARK: Applet

  var selectedTab: Tab? {
    tabs.indices.contains(selectedIndex) ? tabs[selectedIndex] : nil
  }

  public var title: String { selectedTab?.title ?? Self.defaultTitle }

  /// The directory the selected tab's shell last reported through OSC 7, when it is an absolute
  /// path. It is not checked. It may be gone, or from another machine after an ssh login whose
  /// shell reported `localhost`.
  public var currentDirectory: String? {
    AppletDirectory.absolute(selectedTab?.workingDirectory)
  }

  /// Each tab with its title and the directory its shell last reported. The directory is shown as
  /// reported, even one from another machine, since it is only text to search.
  public let publishedTabs: AppletTabList

  /// The one store of published entries. It outlives every title and selection change, so a tab's
  /// accessibility element is the same object throughout. `splice` is its only writer of inserts and
  /// removes. It journals each write, and `reportTabs` drains the journal to the host.
  let tabStore: AppletTabStore

  /// Recomputes a tab's entry from its title and the pane's authority. The entry notes the change in
  /// the store only when it really differs.
  private func publish(_ tab: Tab) {
    let published = authority.applyingChip(to: AppletTab(id: tab.id, title: tab.title))

    tab.entry.update(title: published.title, markers: published.markers)
  }

  /// The one writer of the tab list, its map, and the store's entries. Nothing calls out between
  /// the first write and the last, so no reader sees them disagree. `removing` is ascending, and
  /// `at` counts from the tabs that stay. The caller writes the selection after it.
  @discardableResult
  private func splice(
    removing indexes: [Int] = [], inserting new: [Tab] = [], at position: Int = 0
  ) -> [Tab] {
    let removed = table.splice(removing: indexes, inserting: new, at: position)

    tabStore.remove(at: indexes)
    tabStore.insert(new.map(\.entry), at: position)

    for tab in new { publish(tab) }

    return removed
  }

  /// Tells the host what changed in the tabs since the last report, and nothing when nothing did.
  private func reportTabs() {
    let change = tabStore.takeChange()

    guard !change.isNone else { return }

    host?.appletTabsDidChange(self, change: change)
  }

  /// Whether the applet holds this very tab.
  private func holds(_ tab: Tab) -> Bool {
    table.byID[tab.id] === tab
  }

  /// The position of a tab this applet holds. A tab that closed has none.
  private func position(of tab: Tab) -> Int? {
    holds(tab) ? tab.entry.position : nil
  }

  /// True when any tab is running something. A tab at an idle shell prompt is not.
  public var isRunningSomething: Bool {
    tabs.contains { $0.isRunningSomething }
  }

  /// What each tab running something is called: its title, or the command in program mode. A
  /// confirmation dialog lists them.
  public var runningTabLabels: [String] {
    tabs.filter { $0.isRunningSomething }.map { label(of: $0) }
  }

  public var runningLabels: [String] { runningTabLabels }

  public func start(origin: StartOrigin) {
    guard !started else { return }

    started = true

    var failure: (any Error)?

    for tab in tabs where tab.session == nil && !tab.awaitingRun {
      switch tab.start {
      case .ready(let launch):
        do {
          try startSession(for: tab, launch: launch)
        } catch {
          failure = error
        }

      case .waiting:
        beginCheck(of: tab)
      }
    }

    if let failure {
      alerts.deliver(
        AppletNotice(.warning, "The terminal could not start: \(failure)"),
        origin: origin.loadOrigin, from: self, to: host)
    }

    let failed = tabs.indices.filter { index in
      let tab = tabs[index]

      return tab.session == nil && !tab.awaitingRun && !tab.isWaitingForDirectory
    }

    guard failed.count < tabs.count else {
      host?.appletDidExit(self)
      return
    }

    if !failed.isEmpty {
      let selected = selectedTab

      splice(removing: failed)
      selectedIndex = selected.flatMap { position(of: $0) } ?? 0
    }

    refreshTabs()
    updateSegments()
    reportTabs()
  }

  public func close() {
    closed = true
    dropDeferredCheck()

    for task in pendingStarts.values { task.cancel() }

    pendingStarts = [:]

    for tab in tabs {
      tab.lifetime.end()

      if let identity = tab.processIdentity {
        host?.applet(self, sessionEnded: tab.id, pid: identity.pid, started: identity.started)
        tab.processIdentity = nil
      }
      tab.remoteWatcher?.stop()
      tab.remoteWatcher = nil
      tab.session?.view.removeFromSuperview()
      tab.session?.close()
      tab.session = nil
    }
  }

  public func focus() {
    if selectedTab?.awaitingRun == true {
      runPrompt.window?.makeFirstResponder(runPrompt.runButton)
      return
    }

    if isWaitingForDirectory {
      keyboardAskedFor = selectedTab?.id
      waitingView.window?.makeFirstResponder(waitingView)
      checkAgainForFocus()
      return
    }

    guard let terminalView = selectedTab?.session?.view else { return }

    terminalView.window?.makeFirstResponder(terminalView)
  }

  public func apply(_ palette: ThemePalette) {
    tabBar.apply(palette)
    runPrompt.apply(palette)
    waitingView.apply(palette)
    linkPreview.apply(palette)
    commandGutter.apply(palette)
    commandDetails.apply(palette)

    // The details carry their colors with them, so they are built again.
    commandDetails.show([])
    renderCommands()
  }

  public func hostBadgeReachDidChange(_ width: CGFloat) {
    tabBar.trailingReserve = width
  }

  /// Every running tab takes the new clipboard policy before this returns, so a tab in the
  /// background is covered as soon as the pane is.
  public func controlDidChange(_ control: PaneControl) {
    self.control = control

    if control.generation != controlGeneration {
      controlGeneration = control.generation
      tabOwners.removeAll()
    }

    for tab in tabs {
      tab.session?.setClipboardPolicy(clipboardPolicy)
    }
  }

  public func authorityDidChange(_ authority: PaneAuthority) {
    guard authority != self.authority else { return }

    self.authority = authority

    for tab in tabs { publish(tab) }

    tabStore.markWholeList()
    tabBar.update(list: publishedTabs, canOpenTab: canOpenTab)
    reportTabs()
  }

  public func adoptFirstTab(for caller: AppletCaller) {
    guard let first = tabs.first else { return }

    tabOwners[first.id] = caller
    first.markOpenedByGroupOwner()
  }

  public func markFirstTabOpenedByGroupOwner() {
    tabs.first?.markOpenedByGroupOwner()
  }

  public func handMarkedTabs(to caller: AppletCaller) {
    for tab in tabs where tab.openedByGroupOwner { tabOwners[tab.id] = caller }
  }

  public var markedTabTitles: [String] {
    tabs.filter(\.openedByGroupOwner).map(\.title)
  }

  public var tabOpenCommand: String { "open-tab" }

  public func grantDidEnd(_ caller: AppletCaller) {
    for (id, owner) in tabOwners where owner == caller { tabOwners[id] = nil }
  }

  public func tabOwner(of tab: AppletTabID) -> AppletCaller? {
    tabOwners[tab]
  }

  /// True while the selected tab shows its command and waits for the user to run it.
  var isAwaitingRun: Bool { selectedTab?.awaitingRun == true }

  /// Runs the program of a restored program-mode tab, as the Run button does. The tab then
  /// waits for its directory to be checked, and the program starts when the check answers.
  func runPendingProgram() {
    guard started, let tab = selectedTab, tab.awaitingRun else { return }

    switch tab.start {
    case .ready(let launch):
      do {
        try startSession(for: tab, launch: launch)
      } catch {
        alerts.deliver(.warning, "The program could not start: \(error)", from: self, to: host)
        return
      }

    case .waiting:
      beginCheck(of: tab)
    }

    tab.awaitingRun = false

    refreshTabs()
    updateSegments()
    host?.appletDidChange(self)
    reportTabs()
    focus()
  }

  /// Ends the selected tab while it waits to run. Nothing runs, so nothing needs asking. It goes the
  /// way a program that exited at once would, so the last tab takes its pane with it.
  func closePendingProgram() {
    guard let tab = selectedTab, tab.awaitingRun else { return }

    end(tab)
  }

  /// Removes a tab whose program is over, or the whole pane when it is the last tab.
  private func end(_ tab: Tab) {
    guard let index = position(of: tab) else { return }

    if let identity = tab.processIdentity {
      host?.applet(self, sessionEnded: tab.id, pid: identity.pid, started: identity.started)
      tab.processIdentity = nil
    }

    if tabs.count == 1 {
      host?.appletDidExit(self)
    } else {
      recordClosed(tab, at: index)
      removeTab(at: index)
    }
  }

  /// A quit closes no terminal view, so the close-time drop count of each live tab is taken here.
  /// Each tab pulls one counter and posts at most one history row. The work is bounded by the
  /// number of tabs.
  public func settleForQuit() {
    for tab in tabs { tab.session?.reportNotificationDrops() }
  }

  /// Saves each shell tab's scrollback and command marks, so the next launch shows them above the
  /// tab's first prompt. A tab whose session has not started saves what it was going to show. A
  /// program-mode terminal saves none, since its tab comes back waiting to run.
  public func willQuit() {
    guard mode == .shell, let scrollbackStore else { return }

    let writer = scrollbackStore.writer()

    for tab in tabs {
      if let previous = tab.savedScrollback {
        scrollbackStore.remove(previous)
        tab.saveScrollback(nil)
      }

      guard let scrollback = scrollback(of: tab) else { continue }

      do {
        tab.saveScrollback(try writer.write(scrollback))
      } catch {
        Self.scrollbackLog.error("a tab's scrollback was not saved: \(String(describing: error))")
      }
    }
  }

  /// What a quit saves and a close keeps: the session's scrollback, or what a tab whose session has
  /// not started is going to show. Earlier output the session could not show comes first.
  private func scrollback(of tab: Tab) -> TerminalScrollback? {
    guard let shown = tab.session?.scrollbackWithCommands() else { return tab.pendingReplay }

    return tab.pendingReplay?.followed(by: shown) ?? shown
  }

  /// The saved description with the undo-only part. A pane close and the Pane Inspector call it.
  /// The window's save and change check call `savedDescription()` instead.
  public func describe() -> AppletDescription {
    let saved = savedDescription()

    guard !closedTabs.isEmpty else { return saved }

    undoPartBuilds += 1

    return AppletDescription(
      type: saved.type, version: saved.version, payload: saved.payload,
      undoState: AppletUndoState(TerminalDescription.UndoState(closedTabs: closedTabs)))
  }

  /// The layout file's description, assembled from each tab's kept record. One pass over the tabs
  /// copies a tree per tab, and nothing is encoded. The top level is written by hand to match
  /// `TerminalDescription`'s coding, and a test holds the two together.
  public func savedDescription() -> AppletDescription {
    var payload: [String: JSONValue] = [
      "mode": .string(mode.rawValue),
      "tabs": .array(tabs.map(\.record)),
      "selectedTab": .number(Double(selectedIndex)),
    ]

    if let commandLine { payload["command"] = .string(commandLine) }

    let version = TerminalDescription.version(
      hasMarkedTab: tabs.contains(where: \.openedByGroupOwner))

    return AppletDescription(
      type: TerminalDescription.typeID, version: version, payload: .object(payload))
  }

  // MARK: Text actions

  /// False when the selected tab has no content to act on, such as a program that has not run.
  var hasSession: Bool {
    selectedTab?.session != nil
  }

  func perform(_ action: TerminalAction) {
    selectedTab?.session?.perform(action)
  }

  // MARK: Tabs

  public var tabCount: Int { tabs.count }

  public var selectedTabIndex: Int { selectedIndex }

  /// Program mode runs its one program in its one tab and never opens another.
  public var canOpenTab: Bool { mode == .shell }

  /// Opens a shell as `openTab(startingIn:for:)` does, with no directory named and no caller. The
  /// tab appears at once and waits for its directory to be checked.
  public func openTab() {
    openTab(startingIn: nil, for: nil)
  }

  /// The directories a new tab starts from when none is named: the selected tab's reported
  /// directory, then the one the tab started in.
  public var newTabHint: DirectoryHint? {
    DirectoryHint(reported: currentDirectory, starting: selectedTab?.startPath)
  }

  /// Opens a shell right after the selected tab and selects it. The caller has resolved the
  /// directory, as script `open-tab` does off the main thread, so the session starts at once and
  /// nothing is checked again. With none named, the tab appears at once and waits for its check of
  /// `newTabHint`, as a tab the user opens does. The tab's ID is nil when the applet cannot open a
  /// tab, or its session did not start. A program's tab is owned by that program. The tab also
  /// carries the group owner's mark when the host says the caller owns the pane's group.
  ///
  /// The user's own tab takes the keyboard. A program's tab takes it only when the pane held it,
  /// so a script cannot pull the keyboard from another pane.
  @discardableResult
  public func openTab(
    startingIn directory: ResolvedDirectory?, for caller: AppletCaller?, byGroupOwner: Bool
  ) -> AppletTabID? {
    guard canOpenTab else { return nil }

    let hadFocus = hasFocus
    let tab: Tab

    if let directory {
      tab = Tab(
        start: .ready(launch(in: directory)), title: Self.defaultTitle,
        openedByGroupOwner: byGroupOwner)

      if started {
        do {
          try startSession(for: tab, launch: launch(in: directory))
        } catch {
          alerts.deliver(.warning, "The tab could not open: \(error)", from: self, to: host)
          return nil
        }
      }
    } else {
      tab = Tab(
        start: .waiting(newTabHint ?? DirectoryHint()), title: Self.defaultTitle,
        openedByGroupOwner: byGroupOwner)
    }

    watch(tab)

    let position = min(selectedIndex + 1, tabs.count)
    splice(inserting: [tab], at: position)
    selectedIndex = position
    tabOwners[tab.id] = caller

    if started, tab.isWaitingForDirectory { beginCheck(of: tab) }

    refreshTabs()
    updateSegments()
    host?.appletDidChange(self)
    reportTabs()

    if caller == nil || hadFocus { focus() }

    return tab.id
  }

  public var tabsStartInDirectory: Bool { true }

  public func selectTab(at index: Int) {
    guard tabs.indices.contains(index) else { return }

    guard index != selectedIndex else {
      tabBar.revealSelected()
      return
    }

    let hadFocus = hasFocus
    selectedIndex = index

    commandRefresh.flushNow()
    refreshTabs()
    updateSegments()
    host?.appletDidChange(self)
    reportTabs()

    if hadFocus { focus() }
  }

  public func selectTab(id: AppletTabID) -> Bool {
    guard let index = tabByID(id)?.entry.position else { return false }

    selectTab(at: index)
    return true
  }

  public func closeCurrentTab() async -> TabCloseResult {
    await closeTab(at: selectedIndex)
  }

  public func closeTabs(ids: [AppletTabID]) async -> TabCloseResult {
    await closeTabs(tabs.filter { ids.contains($0.id) })
  }

  /// Closes a tab. It asks first when the tab is running something. A tab at an idle prompt closes
  /// at once. The last tab never closes here, since that is a pane close.
  ///
  /// A close that waits for an answer holds the applet's one question. A second request meanwhile
  /// is refused and says so. When the user agrees and the tabs left are the only ones, there is
  /// no tab left to close, and the host's pane close asks again.
  func closeTab(at index: Int) async -> TabCloseResult {
    guard tabs.count > 1 else { return .nothingToClose }

    guard tabs.indices.contains(index) else { return .declined }

    return await closeTabs([tabs[index]])
  }

  /// Closes `targets` wherever they sit when the close runs, with one question for the set. A
  /// caller that hops before closing resolves the tabs first, since they may shift before the hop
  /// lands. The tabs go from the right, so each records the index a reopen puts it back at.
  private func closeTabs(_ targets: [Tab]) async -> TabCloseResult {
    guard tabs.count > 1 else { return .nothingToClose }

    let live = targets.filter { holds($0) }

    guard !live.isEmpty else { return .declined }

    guard live.count < tabs.count else { return .nothingToClose }

    guard !closingTab else {
      alerts.deliver(.info, AppletTabClosing.questionPendingNotice, from: self, to: host)
      return .questionPending
    }

    let reasons = live.compactMap(closeReason(for:))

    if let confirmation = AppletTabClosing.confirmation(for: reasons, closing: live.count) {
      guard let host else { return .declined }

      let lifetime = LinkLifetime()

      closingTab = true
      closeQuestion = (live, lifetime)

      defer {
        closingTab = false
        closeQuestion = nil
      }

      guard await host.applet(self, confirm: confirmation, lifetime: lifetime) else {
        return lifetime.hasEnded ? .nothingToClose : .declined
      }
    }

    let remaining = live.filter { holds($0) }

    guard tabs.count > 1, remaining.count < tabs.count else { return .nothingToClose }

    let indexes = AppletTabClosing.closingIndexes(
      of: remaining.map(\.id), among: tabs, id: \.id)

    for index in indexes {
      recordClosed(tabs[index], at: index)
      removeTab(at: index)
    }

    return .closed
  }

  private func closeReason(for tab: Tab) -> AppletTabCloseReason? {
    guard tab.isRunningSomething else { return nil }

    return AppletTabCloseReason(
      tab: tab.id,
      sentence:
        "\u{201C}\(label(of: tab))\u{201D} is running something. Closing the tab ends it.")
  }

  /// Keeps a closed tab for reopening. The stamp, the index, and the scrollback are taken now, after
  /// any close question was answered, so they describe the tab as it left.
  private func recordClosed(_ tab: Tab, at index: Int) {
    guard let host else { return }

    closedTabs.insert(
      TerminalDescription.ClosedTab(
        stamp: host.issueCloseStamp(), index: index, title: tab.title,
        tab: tab.descriptionTab(forClosing: true),
        scrollback: scrollback(of: tab)),
      at: 0)

    while closedTabs.count > Self.closedTabDepth,
      let oldest = closedTabs.lastIndex(where: { !reopening.contains($0.stamp) })
    {
      closedTabs.remove(at: oldest)
    }
  }

  public var closedTabStamps: [UInt64] {
    closedTabs.map(\.stamp).filter { !reopening.contains($0) }
  }

  /// Starts to reopen a closed tab. The entry is held until the window finishes the reopen or ends
  /// it, so a second request meanwhile starts nothing. The window resolves the directory the tab
  /// last reported, then the one it started in, off the main thread.
  public func beginReopen(stamp: UInt64) -> TabReopenStart {
    guard !closed, !reopening.contains(stamp),
      let entry = closedTabs.first(where: { $0.stamp == stamp })
    else { return .missing }

    reopening.insert(stamp)

    return .directory(
      title: entry.title,
      hint: DirectoryHint(
        reported: entry.tab.workingDirectory, starting: entry.tab.startDirectory))
  }

  public func endReopen(stamp: UInt64) {
    reopening.remove(stamp)
  }

  /// Starts a fresh shell from the closed tab's description in the directory the window resolved,
  /// with no second check. The shell shows the tab's earlier output above its first prompt. The tab
  /// goes back to its former index, clamped to the tab count, and is selected when `select` is
  /// true.
  ///
  /// The session starts before anything changes. A session that fails to start leaves no tab, the
  /// entry stays in its place, and the selection is as it was. The hold ends either way.
  public func reopenTab(stamp: UInt64, startingIn folder: ReopenFolder, select: Bool)
    -> TabReopenResult
  {
    guard !closed, let entry = closedTabs.first(where: { $0.stamp == stamp }) else {
      reopening.remove(stamp)
      return .missing
    }

    let tab: Tab
    var reopened: TerminalLaunch?

    switch folder {
    case .none:
      reopened = launch(in: directories.home)
    case .resolved(let resolved):
      reopened = launch(in: resolved)
    case .unchecked:
      reopened = nil
    }

    if let reopened {
      tab = Tab(start: .ready(reopened), title: Self.defaultTitle)
    } else if case .unchecked(let hint, let path, let reason) = folder {
      tab = Tab(start: .waiting(hint), title: Self.defaultTitle)
      tab.unchecked = UncheckedFolder(path: path, reason: reason)
    } else {
      reopening.remove(stamp)

      return .missing
    }

    tab.pendingReplay = entry.scrollback
    watch(tab)

    if started, let reopened {
      do {
        try startSession(for: tab, launch: reopened)
      } catch {
        reopening.remove(stamp)

        return .failed(
          title: entry.title,
          reason: "\(error.localizedDescription). Check that the shell can start, then try again")
      }
    }

    reopening.remove(stamp)
    closedTabs.removeAll { $0.stamp == stamp }

    let position = min(max(entry.index, 0), tabs.count)
    splice(inserting: [tab], at: position)

    if select {
      selectedIndex = position
    } else if position <= selectedIndex {
      selectedIndex += 1
    }

    refreshTabs()
    updateSegments()
    host?.appletDidChange(self)
    reportTabs()
    return .reopened(title: entry.title)
  }

  /// A tab shows its title. In program mode the one tab shows the command.
  private func label(of tab: Tab) -> String {
    if mode == .program, let commandLine { return Self.sanitized(commandLine, limit: 80) }

    return tab.title
  }

  private func removeTab(at index: Int) {
    let hadFocus = hasFocus
    let tab = splice(removing: [index])[0]

    if index < selectedIndex {
      selectedIndex -= 1
    } else {
      selectedIndex = min(selectedIndex, tabs.count - 1)
    }

    tabOwners[tab.id] = nil
    pendingStarts.removeValue(forKey: tab.id)?.cancel()
    if deferredCheck?.tab == tab.id { dropDeferredCheck() }
    tab.lifetime.end()

    if let question = closeQuestion, !question.tabs.contains(where: { holds($0) }) {
      question.lifetime.end()
    }

    if let identity = tab.processIdentity {
      host?.applet(self, sessionEnded: tab.id, pid: identity.pid, started: identity.started)
      tab.processIdentity = nil
    }
    tab.remoteWatcher?.stop()
    tab.remoteWatcher = nil
    tab.session?.view.removeFromSuperview()
    tab.session?.close()
    tab.session = nil

    refreshTabs()
    updateSegments()
    host?.appletDidChange(self)
    reportTabs()

    if hadFocus { focus() }
  }

  /// Starts the tab's session from a resolved launch. The tab is ready afterward, and its directory
  /// is the one the shell starts in.
  /// What the status bar says when a session started without the tab's earlier output.
  static let undeliveredReplayNotice =
    "A terminal tab's earlier output could not be shown. It is kept for the next launch."

  private func startSession(for tab: Tab, launch: TerminalLaunch) throws {
    var replaying = launch
    replaying.replay = tab.pendingReplay

    let session = try engine.makeSession(
      launch: replaying, clipboardPolicy: clipboardPolicy, area: startArea(for: tab))

    // The saved files are gone by now, so a replay the session could not show lives only here. A
    // quit saves it again, and the tab's next session tries it again.
    tab.pendingReplay = session.undeliveredReplay

    if tab.pendingReplay != nil {
      alerts.deliver(.warning, Self.undeliveredReplayNotice, from: self, to: host)
    }

    let before = tab.workingDirectory

    tab.started(from: launch)

    if tab.workingDirectory != before { tabStore.markChanged(tab.id) }

    tab.remoteWatcher?.stop()
    tab.remoteWatcher = nil
    tab.remoteSource = nil
    tab.hoveredLink = nil
    tab.session = session
    tab.commands = nil
    tab.jumpTarget = nil
    session.onEvent = { [weak self, weak tab] event in
      guard let self, let tab else { return }

      self.handle(event, in: tab)
    }
    session.onContextMenu = { [weak self, weak tab] event in
      guard let self, tab === selectedTab else { return false }

      return showCommandMenu(for: event)
    }

    // A session starts hidden. The next refresh shows it when its tab is the selected one.
    session.view.isHidden = true
    session.setFocused(false)
    session.setVisible(false)

    session.view.frame = sessionArea.bounds
    session.view.autoresizingMask = [.width, .height]
    sessionArea.addSubview(session.view)
  }

  /// The area the tab's terminal fills once the tab is in place. A tab can start before it joins the
  /// others, and the tab bar it brings into view then has not taken its space yet.
  private func startArea(for tab: Tab) -> TerminalArea {
    let count = holds(tab) ? tabs.count : tabs.count + 1
    let content = contentFrame(showingBar: AppletTabList.barShows(forTabCount: count))

    return TerminalArea(size: gridFrame(in: content).size, in: container)
  }

  // MARK: Waiting for a directory

  /// True while the selected tab waits for its directory check, with no Run button in the way.
  var isWaitingForDirectory: Bool {
    guard let tab = selectedTab else { return false }

    return tab.isWaitingForDirectory && !tab.awaitingRun
  }

  /// Looks the tab's folder up, and starts its session when the lookup finds one. The reply finds
  /// the tab by its ID, so a tab or applet that closed meanwhile starts nothing. A check that
  /// replaces a running one withdraws it.
  ///
  /// `again` is for the user's own Try Again or Reload, which skips the wait before a new helper.
  /// `byItself` is for a check nobody asked for, which starts a shell only in a folder of the hint.
  private func beginCheck(of tab: Tab, again: Bool = false, byItself: Bool = false) {
    guard case .waiting(let hint) = tab.start else { return }

    let id = tab.id
    let directories = self.directories

    if deferredCheck?.tab == id { dropDeferredCheck() }

    tab.generation += 1
    let generation = tab.generation

    pendingStarts[id]?.cancel()
    pendingStarts[id] = Task { @MainActor [weak self] in
      let found =
        byItself
        ? await directories.folder(of: hint, as: .terminal)
        : await directories.resolve(hint, as: .terminal, again: again)

      self?.finishCheck(id: id, generation: generation, found: found, byItself: byItself)
    }
  }

  /// True while the selected tab's folder could not be checked, which is while Try Again is
  /// offered.
  var canTryAgain: Bool {
    !closed && isWaitingForDirectory && selectedTab?.unchecked != nil
  }

  /// The user's own Try Again or Reload. The tab waits again, with nothing held over.
  func tryAgain() {
    guard started, canTryAgain, let tab = selectedTab else { return }

    tab.unchecked = nil
    tab.automaticChecks = 0
    tab.nextAutomaticCheck = nil
    beginCheck(of: tab, again: true)
    refreshTabs()
    updateSegments()
  }

  /// The pane has the keyboard now, so the user hears why it waits, and its folder is checked again.
  private func waitingViewTookKeyboard() {
    announceFailure()
    checkAgainForFocus()
  }

  /// Checks a folder that could not be checked once more, because its tab gained the keyboard. It
  /// keeps to the wait before a new helper, as whatever uniterm does by itself does.
  ///
  /// The focus moves without the user too, as when a tab or a pane opens or closes, by a program as
  /// well. So the checks are spaced by waits that double up to the longest one, and only Try Again
  /// starts the count over. It needs no limit on its tries: it is one check at a time, at most one
  /// in each wait, and it ends with its tab.
  private func checkAgainForFocus() {
    guard started, canTryAgain, let tab = selectedTab, pendingStarts[tab.id] == nil else { return }

    let time = now()

    if let next = tab.nextAutomaticCheck, time < next {
      checkLater(tab.id, after: time.duration(to: next))
      return
    }

    checkByItself(tab, at: time)
  }

  private func checkByItself(_ tab: Tab, at time: SuspendingClock.Instant) {
    let wait = min(1 << min(tab.automaticChecks, 3), Self.longestCheckWait)
    tab.automaticChecks += 1
    tab.nextAutomaticCheck = time + .seconds(wait)
    beginCheck(of: tab, byItself: true)
  }

  /// A check that falls inside the spacing runs once at its end, while the pane keeps the keyboard.
  /// Giving the keyboard up drops it.
  private func checkLater(_ id: AppletTabID, after wait: Duration) {
    guard deferredCheck?.tab != id else { return }

    dropDeferredCheck()

    let pause = self.pause
    let task = Task { @MainActor [weak self] in
      do { try await pause(wait) } catch { return }

      guard !Task.isCancelled, let self else { return }

      deferredCheck = nil

      guard hasFocus, canTryAgain, let tab = selectedTab, tab.id == id, pendingStarts[id] == nil
      else { return }

      checkByItself(tab, at: now())
    }

    deferredCheck = (id, task)
  }

  private func dropDeferredCheck() {
    deferredCheck?.task.cancel()
    deferredCheck = nil
  }

  /// The longest wait between two checks that uniterm makes by itself, in seconds.
  private static let longestCheckWait = 8

  private func finishCheck(
    id: AppletTabID, generation: Int, found: DirectoryStart?, byItself: Bool
  ) {
    guard !closed, let tab = tabByID(id), tab.isWaitingForDirectory,
      tab.generation == generation
    else { return }

    pendingStarts[id] = nil

    let resolved: ResolvedDirectory

    switch found {
    case nil:
      // Only a check that uniterm made by itself finds nothing, so the tab has a path to show.
      tab.unchecked = UncheckedFolder(
        path: tab.unchecked?.path ?? "", reason: UncheckedFolder.goneReason, isGone: true)
      refreshTabs()
      return

    case .unchecked(let path, let reason):
      // The tab stays as it is, and the keyboard stays with the waiting view, which drops keys.
      tab.unchecked = UncheckedFolder(path: path, reason: reason)
      refreshTabs()
      return

    case .start(let directory):
      // A program runs only when the user asks for it at that moment. A check that uniterm made by
      // itself only says that the folder answers again, and Try Again runs the program.
      if byItself, !programWords.isEmpty {
        tab.unchecked = UncheckedFolder(
          path: tab.unchecked?.path ?? directory.path,
          reason: "Choose Try Again to run the program.", answers: true)
        refreshTabs()
        return
      }

      resolved = directory
    }

    // The waiting view held the keyboard because the host asked for it, so the shell takes it. A tab
    // that did not hold it never pulls the keyboard from wherever the user went.
    let heldFocus =
      tab === selectedTab && keyboardAskedFor == tab.id
      && waitingView.window?.firstResponder === waitingView

    if keyboardAskedFor == tab.id { keyboardAskedFor = nil }

    tab.unchecked = nil

    do {
      try startSession(for: tab, launch: launch(in: resolved))
    } catch {
      alerts.deliver(
        .warning, "The terminal could not start: \(error)", from: self, to: host)

      if tabs.count == 1 {
        host?.appletDidExit(self)
      } else if let index = position(of: tab) {
        removeTab(at: index)
      }

      return
    }

    refreshTabs()
    updateSegments()
    host?.appletDidChange(self)
    reportTabs()

    if heldFocus { focus() }
  }

  /// Starts the selected tab's shell in the home folder. Only the button does this. A typed key
  /// never does, since keys typed for another folder must not run in home.
  func startSelectedTabInHome() {
    guard started, let tab = selectedTab, tab.isWaitingForDirectory, !tab.awaitingRun else {
      return
    }

    tab.generation += 1
    pendingStarts.removeValue(forKey: tab.id)?.cancel()

    if deferredCheck?.tab == tab.id { dropDeferredCheck() }

    do {
      try startSession(for: tab, launch: launch(in: directories.home))
    } catch {
      alerts.deliver(
        .warning, "The terminal could not start: \(error)", from: self, to: host)
      return
    }

    tab.unchecked = nil
    refreshTabs()
    updateSegments()
    host?.appletDidChange(self)
    reportTabs()
    focus()
  }

  /// How many tabs have a directory check out. Tests read it.
  var checksOut: Int { pendingStarts.count }

  /// Waits for every directory check that runs now. Tests use it. The app never waits.
  func settleStarts() async {
    while let task = pendingStarts.values.first {
      await task.value
    }
  }

  /// Presses the waiting view's "Start in Home Folder" as the user would.
  func pressStartInHome() {
    waitingView.pressStartInHome()
  }

  private var hasFocus: Bool {
    guard let responder = view.window?.firstResponder as? NSView else { return false }

    return responder.isDescendant(of: view)
  }

  /// Shows the selected tab's terminal and hides the others, then updates the bar and the layout.
  private func refreshTabs() {
    let selected = selectedTab

    if let previous = shownTab, previous !== selected {
      previous.session?.view.isHidden = true
      previous.session?.setFocused(false)
      previous.session?.setVisible(false)

      // The pointer may leave a hidden tab's link with no report, so its hover cannot be trusted
      // when the tab shows again. The next hover sets it.
      previous.hoveredLink = nil
    }

    if let selected, selected !== shownTab || selected.session?.view !== shownView {
      // A hover that arrived while the tab was hidden is just as untrusted.
      if selected !== shownTab { selected.hoveredLink = nil }

      selected.session?.view.isHidden = false
      selected.session?.setVisible(true)
    }

    shownTab = selected
    shownView = selected?.session?.view

    tabBar.update(list: publishedTabs, canOpenTab: canOpenTab)

    runPrompt.command = commandLine ?? ""
    runPrompt.isHidden = !isAwaitingRun

    showWaiting()
    updateLinkPreview()
  }

  private func showWaiting() {
    let unchecked = isWaitingForDirectory ? selectedTab?.unchecked : nil

    waitingView.folder =
      unchecked?.path
      ?? selectedTab.map { tab in
        if case .waiting(let hint) = tab.start { return hint.reported ?? hint.starting ?? "" }

        return ""
      } ?? ""
    waitingView.isFolderGone = unchecked?.isGone == true
    waitingView.isFolderAnswering = unchecked?.answers == true
    waitingView.failure = unchecked?.reason
    retryButton?.isHidden = unchecked == nil
    waitingView.isHidden = !isWaitingForDirectory

    // A failure in a pane the user is not in waits to be read there.
    if currentFailure != announced { announced = nil }

    if hasFocus { announceFailure() }
  }

  /// The failure the selected tab shows, as it would be read.
  private var currentFailure: String? {
    guard isWaitingForDirectory, let unchecked = selectedTab?.unchecked else { return nil }

    return
      "\(waitingView.shownHeading). \(waitingView.shownFolder). \(unchecked.reason)"
  }

  /// Reads the failure to a user who is in the pane, once. It is taken for read only then.
  private func announceFailure() {
    guard let failure = currentFailure, failure != announced else { return }

    postAnnouncement(failure)
    announced = failure
  }

  private func layoutContents() {
    tabBar.frame = NSRect(
      x: 0, y: 0, width: container.bounds.width, height: AppletTabBar.height)

    let content = contentFrame(showingBar: !tabBar.isHidden)

    runPrompt.frame = content
    waitingView.frame = content

    let grid = gridFrame(in: content)

    sessionArea.frame = grid
    commandDetails.frame = grid
    commandGutter.frame = NSRect(
      x: content.minX, y: content.minY, width: grid.minX - content.minX, height: content.height)
    linkPreview.place(in: grid)
    renderCommands()
  }

  /// The terminal's part of `content`, right of the gutter.
  private func gridFrame(in content: NSRect) -> NSRect {
    let gutter = min(TerminalCommandGutter.width, content.width)

    return NSRect(
      x: content.minX + gutter, y: content.minY, width: content.width - gutter,
      height: content.height)
  }

  /// The space under the tab bar, or the whole applet when no bar shows.
  func contentFrame(showingBar: Bool) -> NSRect {
    let bounds = container.bounds
    let barHeight = showingBar ? AppletTabBar.height : 0

    return NSRect(
      x: 0, y: barHeight, width: bounds.width, height: max(0, bounds.height - barHeight))
  }

  // MARK: Events

  private static let unnamedDirectoryNotice =
    "The shell reported a folder whose name is not valid UTF-8, so this tab's folder is not known."

  private func handle(_ event: TerminalEvent, in tab: Tab) {
    let isSelected = tab === selectedTab

    switch event {
    case .titleChanged(let value):
      let cleaned = Self.sanitized(value, limit: 80)
      tab.title = cleaned.isEmpty ? Self.defaultTitle : cleaned
      publish(tab)
      tabBar.update(list: publishedTabs, canOpenTab: canOpenTab)

      if isSelected { host?.appletDidChange(self) }

      reportTabs()

    case .workingDirectoryChanged(let path):
      let before = tab.workingDirectory

      tab.report(directory: path)
      tab.shellReportedDirectory = path

      if tab.workingDirectory != before { tabStore.markChanged(tab.id) }

      if path == nil, before != nil {
        alerts.deliver(.warning, Self.unnamedDirectoryNotice, from: self, to: host)
      }

      reportTabs()

      if isSelected {
        rebuildSegments()
      } else {
        host?.appletDidChange(self)
      }

    case .linkHovered(let text):
      Self.linkLog.debug(
        "hover received present=\(text != nil, privacy: .public) selected=\(isSelected, privacy: .public)"
      )
      tab.hoveredLink = text

      if isSelected { updateLinkPreview() }

    case .linkOpenRequested(let text):
      guard let text else {
        refuse(.notUTF8)
        return
      }

      if let click = openLink(text, in: tab) { linkClick = click }

    case .remoteHostReported(let host):
      markRemote(.host(host), in: tab)

    case .processStarted(let identity):
      tab.processIdentity = (pid: identity.pid, started: identity.started)
      watchForRemoteClients(in: tab, root: identity.pid)
      host?.applet(
        self, sessionStarted: tab.id, pid: identity.pid, started: identity.started,
        generation: identity.sessionGeneration)

    // The exit code comes from the session's commands, so the status bar agrees with the stripes.
    // A command that ends while a program holds the alternate screen changes no commands the session
    // reports, so its end asks too.
    case .commandFinished, .commandsChanged:
      commandRefresh.request(tab.id)

    case .notification(let title, let body):
      let text = [title, body].map { Self.sanitized($0) }.filter { !$0.isEmpty }.joined(
        separator: ": ")
      guard !text.isEmpty else { return }

      alerts.deliver(.info, text, from: self, to: host)

    case .notificationsDropped(let count):
      guard count > 0 else { return }

      host?.applet(
        self, send: .historyOnly, level: .info,
        text: Self.droppedText(count: count, tab: tab.title))

    case .clipboardRequest(let request):
      confirm(request, from: tab)

    case .bell:
      break

    case .exited:
      end(tab)
    }
  }

  // MARK: Commands

  /// Takes each tab's commands as they are now. A session that cannot tell keeps its last answer.
  private func readCommands(of due: Set<AppletTabID>) {
    var redraw = false

    for id in due {
      guard let tab = tabByID(id), let commands = tab.session?.commands() else { continue }

      tab.commands = commands
      tab.commandsReadAt = SuspendingClock.now

      if let target = tab.jumpTarget,
        commands.startedCount != tab.startedAtJump || !commands.showsStart(of: target)
      {
        tab.jumpTarget = nil
      }

      let failed = commands.lastFinished?.exitCode.flatMap { $0 != 0 ? $0 : nil }
      let changed = failed != tab.failedExitCode
      tab.failedExitCode = failed

      guard tab === selectedTab else { continue }

      redraw = true

      if changed { rebuildSegments() }
    }

    if redraw { renderCommands() }
  }

  /// The selected tab's commands as its session has them this moment.
  var sessionCommands: TerminalCommands? { selectedTab?.session?.commands() }

  /// The selected tab's jump target, as of the session's last answer.
  var jumpTarget: TerminalCommandNumber? { selectedTab?.jumpTarget }

  /// Scrolls the selected tab to the previous or the next prompt. It starts from the target of the
  /// last jump while that stands, and otherwise where the session starts one. With no prompt that
  /// way, the target and the view stay as they are.
  func jump(_ direction: TerminalCommandJump) {
    guard let tab = selectedTab, let session = tab.session else { return }

    // The user may have scrolled since the last frame, so the target is checked again first.
    readCommands(of: [tab.id])

    if let landed = session.jumpToCommand(direction, from: tab.jumpTarget) {
      tab.jumpTarget = landed
      tab.startedAtJump = tab.commands?.startedCount ?? 0
    }

    // A jump to a prompt already on screen may move nothing, so no change is reported.
    readCommands(of: [tab.id])
  }

  /// The command a keyed copy acts on: the jump's target while it stands, and otherwise the one
  /// that finished last. Nil when there is neither.
  func copyTarget(in commands: TerminalCommands) -> TerminalCommandNumber? {
    if let tab = selectedTab, let target = tab.jumpTarget,
      commands.startedCount == tab.startedAtJump, commands.showsStart(of: target)
    {
      return target
    }

    return commands.lastFinished?.number
  }

  /// Copies the line or the output of the command a keyed copy acts on.
  func copyCommand(_ part: TerminalCommandPart) {
    guard let tab = selectedTab, let session = tab.session else { return }

    // The user may have scrolled since the last frame, so the target is checked against the answer
    // this takes.
    readCommands(of: [tab.id])

    guard let commands = tab.commands, let number = copyTarget(in: commands) else { return }

    copy(number, part: part, from: session)
  }

  private func copy(
    _ number: TerminalCommandNumber, part: TerminalCommandPart, from session: any TerminalSession
  ) {
    let copying = session.copyCommand(number, part: part)

    pendingCopy = Task { @MainActor [weak self] in
      let outcome = await copying.value

      guard let self, let notice = Self.notice(for: outcome, of: part) else { return }

      alerts.deliver(notice.level, notice.text, from: self, to: host)
    }
  }

  /// What to say about a copy. A copy that did what was asked says nothing, and neither does one
  /// that a newer copy or a closing tab ended.
  static func notice(
    for outcome: TerminalCommandCopyOutcome, of part: TerminalCommandPart
  ) -> (level: StatusLevel, text: String)? {
    let name = part == .line ? "command line" : "output"

    switch outcome {
    case .copied(trimmed: false), .superseded, .closed:
      return nil

    case .copied(trimmed: true):
      return (
        .info, "Copied what is left of the \(name). Its start is no longer in the scrollback."
      )

    case .clipboardChanged:
      return (
        .warning, "Nothing was copied. The clipboard changed while the \(name) was being read."
      )

    case .gone:
      return (.warning, "Nothing was copied. That command is no longer in the scrollback.")

    case .nothingToCopy:
      return (
        .warning,
        part == .line
          ? "Nothing was copied. The command line is empty."
          : "Nothing was copied. The command printed nothing."
      )

    case .lineUnknown:
      return (
        .warning,
        "Nothing was copied. This prompt ran nothing, or its shell did not report the command line."
      )

    case .failed:
      return (.warning, "Nothing was copied. The \(name) could not be copied.")
    }
  }

  /// Shows the menu of the command beside a right-click, from the terminal or from its gutter. False
  /// when no command is there, so the click keeps what it did before.
  private func showCommandMenu(for event: NSEvent) -> Bool {
    guard let tab = selectedTab, let session = tab.session, let geometry = session.gridGeometry,
      let commands = session.commands()
    else { return false }

    let point = session.view.convert(event.locationInWindow, from: nil)
    let fromTop = session.view.isFlipped ? point.y : session.view.bounds.height - point.y

    guard let command = commands.command(atY: fromTop, in: geometry) else { return false }

    // The number is taken now, so output that moves the view while the menu is up changes nothing.
    presentContextMenu(commandMenu(for: command.number, in: session), event, view)

    return true
  }

  private func commandMenu(
    for number: TerminalCommandNumber, in session: any TerminalSession
  ) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    // AppKit adds AutoFill and Services to the menu of a view that takes text, and this menu holds
    // the two copies only.
    menu.allowsContextMenuPlugIns = false

    for (title, part, identifier) in [
      (Self.copyLineTitle, TerminalCommandPart.line, "terminal-context-copy-line"),
      (Self.copyOutputTitle, .output, "terminal-context-copy-output"),
    ] {
      let action = MenuAction { [weak self, weak session] in
        guard let self, let session else { return }

        copy(number, part: part, from: session)
      }
      let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
      item.target = action
      item.representedObject = action
      item.identifier = NSUserInterfaceItemIdentifier(identifier)
      menu.addItem(item)
    }

    return menu
  }

  /// Draws the selected tab's stripes and details where its grid is now.
  private func renderCommands() {
    let session = selectedTab?.session

    commandGutter.isHidden = session == nil
    commandDetails.isHidden = session == nil

    guard let session, let commands = selectedTab?.commands, let geometry = session.gridGeometry
    else {
      commandGutter.show([], target: nil)
      commandDetails.show([])
      return
    }

    let rowHeight = geometry.cellSize.height

    commandGutter.show(
      CommandStripe.layout(commands, in: geometry),
      target: CommandJumpMark.layout(commands, target: selectedTab?.jumpTarget, in: geometry))
    commandDetails.show(
      CommandDetail.layout(commands, in: geometry, columns: session.gridSize.columns) {
        TerminalCommandDetails.width(of: $0, rowHeight: rowHeight)
      })
  }

  /// What a stripe of the selected tab says about its command. The line is read only when asked.
  private func summary(of number: TerminalCommandNumber) -> String? {
    guard let tab = selectedTab, let session = tab.session,
      let command = tab.commands?.visible.first(where: { $0.number == number })
    else { return nil }

    if command.state == .prompt { return "Empty prompt" }

    // A line comes whole, so the count of rows says nothing here.
    let line = try? session.readCommand(number, part: .line, from: nil, maxRows: 0)
    let running = command.state == .running

    return CommandSummary.text(
      line: line.map { Self.sanitized($0.text, limit: Self.maximumMessageLength) },
      command: command,
      duration: command.result.duration
        + (running ? tab.commandsReadAt.duration(to: SuspendingClock.now) : .zero))
  }

  // MARK: Links

  /// The history row for notifications a terminal sent past its bound. It names the tab by its
  /// title, which the tab's own program chose, so the text is cleaned like a notification's.
  static func droppedText(count: Int, tab: String) -> String {
    let noun = count == 1 ? "notification" : "notifications"
    let name = sanitized(tab, limit: 40)
    let from = name.isEmpty ? "a terminal tab" : "the terminal tab \u{2018}\(name)\u{2019}"

    let verb = count == 1 ? "was" : "were"

    return "\(count) \(noun) from \(from) \(verb) dropped to stay within the terminal's bound."
  }

  /// What the preview shows for a tab, or nil for nothing. It shows where a click would open: a
  /// path, or a web address as the window will receive it. For an OSC 8 link that is its target,
  /// never its text, since libghostty reports the target.
  ///
  /// A tab that may hold remote output shows a notice in place of a path, since a click on one
  /// opens nothing. A web address there still shows and still opens. When its host may be this
  /// Mac, the notice below it says so.
  private func previewText(for tab: Tab) -> (text: String, notice: String?)? {
    guard let hovered = tab.hoveredLink else { return nil }

    switch TerminalLinkTarget.classify(hovered) {
    case .notAFile:
      return nil

    case .refused(.notPlainAddress):
      return nil

    case .refused:
      return tab.remoteSource == nil ? nil : (Self.remoteNotice, nil)

    case .file(let path):
      return tab.remoteSource == nil ? (path, nil) : (Self.remoteNotice, nil)

    case .web(let url):
      guard tab.remoteSource != nil else { return (url.absoluteString, nil) }

      // Both spellings are judged, so a reading where Foundation and WebKit part still warns.
      let local =
        LocalHostClassifier.kind(ofWebAddress: hovered) != nil
        || LocalHostClassifier.kind(ofWebAddress: url.absoluteString) != nil

      return (url.absoluteString, local ? Self.localAddressNotice : nil)
    }
  }

  /// The start of a shown web address that the overlay never cuts: its scheme and the authority
  /// WebKit reads its host from. An address with no such reading is never cut at all.
  private func uncutPrefix(for tab: Tab) -> String? {
    guard let hovered = tab.hoveredLink, case .web(let url) = TerminalLinkTarget.classify(hovered)
    else { return nil }

    let address = url.absoluteString

    return LocalHostClassifier.authorityPrefix(ofWebAddress: address) ?? address
  }

  private func updateLinkPreview() {
    let shown = selectedTab.flatMap { previewText(for: $0) }

    linkPreview.text = shown?.text
    linkPreview.uncutPrefix = selectedTab.flatMap { uncutPrefix(for: $0) }
    linkPreview.notice = shown?.notice
    layoutContents()
  }

  /// Handles a click on a link. A click opens only a target that the preview showed.
  ///
  /// A web address goes to the window as the user's link, from this pane, on remote output too. A
  /// path opens only when the tab holds no output that may be remote. The window then checks it and
  /// routes it as an open from this pane, and the pane judges remote output once more before
  /// anything opens.
  ///
  /// Anything else says why nothing opened, except another scheme, which does nothing.
  @discardableResult
  private func openLink(_ text: String, in tab: Tab) -> Task<Void, Never>? {
    let target = TerminalLinkTarget.classify(text)

    if target == .notAFile {
      Self.linkLog.debug("click outcome=not-a-file")
      return nil
    }

    guard text == tab.hoveredLink else {
      Self.linkLog.debug(
        "click outcome=changed hovered=\(tab.hoveredLink != nil, privacy: .public)")
      refuse(.changed)
      return nil
    }

    // A web address is judged the same on remote output, so the remote refusal covers files only.
    if case .web(let url) = target {
      return openWebLink(url, in: tab)
    }

    if target == .refused(.notPlainAddress) {
      Self.linkLog.debug("click outcome=refused reason=notPlainAddress")
      refuse(.notPlainAddress)
      return nil
    }

    guard tab.remoteSource == nil else {
      Self.linkLog.debug("click outcome=remote")
      refuse(.remoteOutput)
      return nil
    }

    switch target {
    case .notAFile, .web:
      return nil

    case .refused(let refusal):
      Self.linkLog.debug(
        "click outcome=refused reason=\(String(describing: refusal), privacy: .public)")
      refuse(refusal)
      return nil

    case .file(let path):
      guard !tab.verifyingLink else {
        Self.linkLog.debug("click outcome=still-checking")
        refuse(.stillChecking)
        return nil
      }

      tab.verifyingLink = true

      let id = tab.id
      let shown = ShownPath(path: path, lifetime: tab.lifetime) { [weak self] in
        guard let self, let tab = self.tabByID(id) else { return false }

        tab.verifyingLink = false

        guard tab.remoteSource == nil else {
          Self.linkLog.debug("click outcome=remote-after-verify")
          self.refuse(.remoteOutput)
          return false
        }

        Self.linkLog.debug("click outcome=open")

        return true
      }

      return Task { @MainActor [weak self] in
        if let self, let host = self.host { await host.applet(self, openShown: shown) }

        tab.verifyingLink = false
      }
    }
  }

  /// Sends a shown web address to the window, which walks to the nearest pane that opens it. The
  /// click is the user's, so with no such pane the window may ask to hand it to macOS. The tab's
  /// lifetime ends that question when the tab closes.
  ///
  /// No bound is needed: nothing here parks a thread, and the window asks its questions one at a
  /// time.
  private func openWebLink(_ url: URL, in tab: Tab) -> Task<Void, Never> {
    let request = LinkRequest(url: url, caller: .user, lifetime: tab.lifetime)

    Self.linkLog.debug("click outcome=web")

    return Task { @MainActor [weak self] in
      guard let self, let host = self.host else { return }

      let outcome = await host.applet(self, openLink: request)

      Self.linkLog.debug("web click result=\(String(describing: outcome), privacy: .public)")
    }
  }

  private func refuse(_ refusal: TerminalLinkRefusal) {
    alerts.deliver(.warning, refusal.message, from: self, to: host)
  }

  /// Starts looking for a remote client below the session's root. The session root is the process
  /// libghostty spawned, so the tree is exactly what this tab runs.
  private func watchForRemoteClients(in tab: Tab, root: pid_t) {
    tab.remoteWatcher?.stop()
    tab.remoteWatcher = nil

    guard tab.remoteSource == nil else { return }

    let id = tab.id

    tab.remoteWatcher = makeRemoteWatcher(root) { [weak self] client in
      Task { @MainActor in
        guard let self, let tab = self.tabByID(id) else { return }

        self.markRemote(.client(client), in: tab)
      }
    }
  }

  /// Marks the tab's output as possibly remote for the rest of its session. The marker never
  /// clears, since the output a remote client wrote stays in the scrollback after it exits.
  private func markRemote(_ source: RemoteSource, in tab: Tab) {
    guard tab.remoteSource == nil else { return }

    tab.remoteSource = source
    tab.remoteWatcher?.stop()
    tab.remoteWatcher = nil

    if tab === selectedTab { updateLinkPreview() }
  }

  /// Whether the tab holds output that may be from another host, and why. Tests read it.
  func remoteSource(ofTabAt index: Int) -> RemoteSource? {
    tabs.indices.contains(index) ? tabs[index].remoteSource : nil
  }

  /// The terminal's state is its directory and the exit code of the last command when it failed.
  /// The directory shows as its last component, or `~` for the home folder. The selected tab
  /// supplies both.
  private func updateSegments() {
    var result: [AppletSegment] = []

    if let tab = selectedTab {
      if let workingDirectory = tab.workingDirectory {
        result.append(
          AppletSegment(
            symbolName: "folder", text: Self.directoryLabel(workingDirectory), style: .normal))
      }

      if let failedExitCode = tab.failedExitCode {
        result.append(
          AppletSegment(symbolName: "xmark.circle", text: "\(failedExitCode)", style: .error))
      }
    }

    segments = result
  }

  private func rebuildSegments() {
    updateSegments()
    host?.appletDidChange(self)
  }

  static func directoryLabel(_ path: String, home: String = NSHomeDirectory()) -> String {
    if path == home { return "~" }

    let last = (path as NSString).lastPathComponent
    return sanitized(last.isEmpty ? path : last, limit: 40)
  }

  /// A request is never answered without the user's say. With no host to ask, it is refused. The
  /// question names the tab the request came from, which need not be the selected one.
  private func confirm(_ request: TerminalClipboardRequest, from tab: Tab) {
    guard let host else {
      request.resolve(.deny)
      return
    }

    let subject = label(of: tab)

    if var permission = Self.permission(for: request, subject: subject) {
      permission.scope = "tab \(tab.id) \(request.kind) generation \(control.generation)"

      Task { @MainActor [weak self] in
        guard let self else {
          request.resolve(.deny)
          return
        }

        request.resolve(
          Self.answer(
            await host.applet(self, askPermission: permission, lifetime: tab.lifetime)))
      }

      return
    }

    let confirmation: AppletConfirmation

    switch request.kind {
    case .read:
      confirmation = AppletConfirmation(
        title: "Allow a program to read your clipboard?",
        detail:
          "A program in this tab asked for the clipboard with an escape sequence. It would receive: \(Self.preview(request.text))",
        confirmTitle: "Allow", cancelTitle: "Deny", subject: subject)

    case .write:
      confirmation = AppletConfirmation(
        title: "Allow a program to replace your clipboard?",
        detail:
          "A program in this tab asked to replace the clipboard with an escape sequence. It would write: \(Self.preview(request.text))",
        confirmTitle: "Allow", cancelTitle: "Deny", subject: subject)

    case .unsafePaste:
      confirmation = AppletConfirmation(
        title: "Paste text that could run commands?",
        detail:
          "The text holds control characters or a newline. It would be pasted as: \(Self.preview(request.text))",
        confirmTitle: "Paste", cancelTitle: "Cancel", subject: subject)
    }

    Task { @MainActor [weak self] in
      guard let self else {
        request.resolve(.deny)
        return
      }

      let allowed = await host.applet(self, confirm: confirmation, lifetime: tab.lifetime)
      request.resolve(allow: allowed)
    }
  }

  /// The question for a request from a controlled session, which can allow the rest of the
  /// session. Nil for a request that asks the plain question.
  ///
  /// An escape sequence names no program, so the session answer is labelled as covering every
  /// program in the tab, not the one that asked.
  static func permission(for request: TerminalClipboardRequest, subject: String)
    -> AppletPermissionRequest?
  {
    guard request.offersSession else { return nil }

    switch request.kind {
    case .read:
      return AppletPermissionRequest(
        title: "Allow a program to read your clipboard?",
        detail:
          "This pane is controlled by another program. A program in this tab asked for the clipboard with an escape sequence. It would receive: \(preview(request.text))",
        subject: subject, sessionTitle: "Allow Reads in This Tab")

    case .write:
      return AppletPermissionRequest(
        title: "Allow a program to replace your clipboard?",
        detail:
          "This pane is controlled by another program. A program in this tab asked to replace the clipboard with an escape sequence. It would write: \(preview(request.text))",
        subject: subject, sessionTitle: "Allow Writes in This Tab")

    case .unsafePaste:
      return nil
    }
  }

  static func answer(_ answer: AppletPermissionAnswer) -> TerminalClipboardAnswer {
    switch answer {
    case .deny: return .deny
    case .allowOnce: return .allowOnce
    case .allowForSession: return .allowForSession
    }
  }

  /// Removes control characters and caps the length. Text from a program is untrusted, so it must
  /// not forge a second line in the status bar.
  static func sanitized(_ text: String, limit: Int = maximumMessageLength) -> String {
    let cleaned = text.unicodeScalars.map { scalar -> Character in
      CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
        ? " " : Character(scalar)
    }

    let collapsed = String(cleaned).split(separator: " ", omittingEmptySubsequences: true)
      .joined(separator: " ")
    return String(collapsed.prefix(limit))
  }

  private static func preview(_ text: String) -> String {
    let shown = sanitized(text, limit: 120)
    return "\u{201C}\(shown)\u{201D}"
  }
}

/// What a context menu item does. The item keeps it, since a menu item holds its target weakly.
@MainActor
private final class MenuAction: NSObject {
  private let action: () -> Void

  init(_ action: @escaping () -> Void) {
    self.action = action
  }

  @objc func run() {
    action()
  }
}
