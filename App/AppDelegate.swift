import AppKit
import AppletCatalog
import AppletKit
import BrowserApplet
import CanvasApplet
import ChildGuard
import DataViewerApplet
import DirectoryResolution
import FileExplorerApplet
import FileRouting
import ImageViewerApplet
import LookupPool
import MapViewerApplet
import OSLog
import PlaceSearch
import Preferences
import QuestionsApplet
import ReplApplet
import ScriptHost
import SettingsKit
import StatusKit
import TerminalApplet
import TerminalSurface
import TextViewerApplet
import WindowKit

#if DEBUG
  import AppletFixtures
#endif

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let logger = Logger(subsystem: "dev.uniterm.app", category: "app")
  private let settings: SettingsStore
  private let defaults: UserDefaults

  /// The app's resolver of directories. Every terminal start, panel start folder, script, layout,
  /// and reopen checks a directory through it, off the main thread.
  private let directories: DirectoryResolver
  private var appearance: AppearanceController?
  private var appearanceToken: UUID?
  private var paletteSync: TerminalPaletteSync?
  private var terminalEngine: GhosttyTerminalEngine?

  /// Ends the app's children if the app dies without cleaning up. An orderly quit stands it down.
  private var childGuard: ChildGuardClient?

  /// The one owner of the lookup helpers. A helper starts with the first lookup on its drive.
  private let lookupPool = LookupPool()
  private var windowSet: WindowSet?
  private var routedOpener: RoutedOpener?
  private var launchOpens: LaunchOpenCoordinator?
  private var fileOpens: FileOpenCommands?

  #if DEBUG
    private var questionsTestHook: QuestionsTestHook?
    private var browserTestHook: BrowserTestHook?
    private var menuActionLog: MenuActionLog?
  #endif

  /// Holds the commands and entry points that arrive before the launch finishes.
  ///
  /// Launch Services can deliver the open event of a cold launch ahead of the end of launching.
  /// The gate keeps those opens until the coordinator exists. The sender is identified when the
  /// event arrives. A sender that exits afterward cannot be identified.
  private let launchGate = LaunchGate()
  private var commands: CommandRegistry?
  private var commandMenu: CommandMenu?
  private var layoutPersistence: LayoutPersistence?
  private var settingsWindowController: SettingsWindowController?
  private var pendingRequestsWindowController: PendingRequestsWindowController?
  private var controllersWindowController: ControllersWindowController?
  private var contentBlockingWindowController: ContentBlockingWindowController?
  private var browserServicesForManager: BrowserServices?
  private var pickerForManager: OpenPicker?
  private var paneInspector: PaneInspectorController?
  private let clipboard = PasteboardClipboard()
  private var pendingObserver: ChangeObservers.Token?
  private var adoptionObserver: ChangeObservers.Token?
  private var pendingIndicator: PendingRequestsIndicator?
  private var browserWebsiteData: BrowserWebsiteData?
  private var scriptHost: ScriptHost?
  private var askingToQuit = false

  /// The `UNITERM_` variables the process started with, read once in `main`. Only debug builds
  /// honor them.
  private let debugEnvironment: [String: String]

  /// libghostty's start, made first in `main`. The terminal engine is built from it.
  private let terminalStart: TerminalEngineStart

  init(debugEnvironment: [String: String], terminalStart: TerminalEngineStart) {
    self.debugEnvironment = debugEnvironment
    self.terminalStart = terminalStart
    let defaults = Self.makeDefaults(debugEnvironment)
    self.defaults = defaults
    self.settings = SettingsStore(defaults: defaults)
    self.directories = Self.makeDirectoryResolver(debugEnvironment, looking: lookupPool)
    super.init()

    HelperFolderLooker.nameWaits(over: lookupPool)

    #if DEBUG
      ImageViewerScrollLog.enabled = debugEnvironment["UNITERM_DEBUG_SCROLL"] == "1"
    #endif
  }

  /// UI tests set `UNITERM_DEFAULTS_PATH` to a plist path inside the test runner's container, so
  /// they never touch the developer's real preferences. Only debug builds honor it.
  ///
  /// `UNITERM_DEFAULTS_SEED` holds the settings a test starts with, as a JSON object of strings.
  /// They are stored as given, even when invalid, the way `defaults write` would store them. The
  /// app writes them itself, so it is the suite's only writer. On macOS 26.7, a suite opened by
  /// path keeps answering with a value another process wrote, even after this process overwrites
  /// it, so a seed written by the runner would hide every later change.
  ///
  /// `UNITERM_DEFAULTS_SEED_PLIST` holds stored values a string cannot express, as an XML property
  /// list whose top level is a dictionary. A test uses it to start from a value of another kind,
  /// such as a saved Open With choice this build cannot read. The app writes it after the JSON seed.
  private static func makeDefaults(_ environment: [String: String]) -> UserDefaults {
    #if DEBUG
      if let path = environment["UNITERM_DEFAULTS_PATH"],
        let defaults = UserDefaults(suiteName: path)
      {
        if let seed = environment["UNITERM_DEFAULTS_SEED"] {
          for (key, value) in decodeSeed(seed) {
            defaults.set(value, forKey: key)
          }
        }

        if let seed = environment["UNITERM_DEFAULTS_SEED_PLIST"] {
          for (key, value) in decodePropertyListSeed(seed) {
            defaults.set(value, forKey: key)
          }
        }

        return defaults
      }
    #endif

    return .standard
  }

  #if DEBUG
    /// A seed that does not decode stops the launch. Ignoring it would start the test from the
    /// wrong settings, and the test would then fail far from the cause.
    private static func decodeSeed(_ json: String) -> [String: String] {
      guard let seed = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8))
      else {
        fatalError("UNITERM_DEFAULTS_SEED is not a JSON object of strings: \(json)")
      }

      return seed
    }

    /// A seed that is not a property list dictionary stops the launch. Ignoring it would start the
    /// test from the wrong defaults.
    private static func decodePropertyListSeed(_ xml: String) -> [String: Any] {
      guard
        let seed = try? PropertyListSerialization.propertyList(
          from: Data(xml.utf8), format: nil) as? [String: Any]
      else {
        fatalError("UNITERM_DEFAULTS_SEED_PLIST is not a property list dictionary: \(xml)")
      }

      return seed
    }
  #endif

  /// The app's resolver of directories, which looks folders up through the lookup helpers. Debug
  /// builds let a UI test name a folder whose checks never answer, as a dead network mount's would,
  /// and one that could not be checked. See `StalledDirectoryTestHook`.
  private static func makeDirectoryResolver(
    _ environment: [String: String], looking: LookupPool
  ) -> DirectoryResolver {
    let look = HelperFolderLooker.look(over: looking)

    #if DEBUG
      if let hooked = StalledDirectoryTestHook.look(environment: environment, otherwise: look) {
        return DirectoryResolver(look: hooked)
      }
    #endif

    return DirectoryResolver(look: look)
  }

  /// How a file is looked at before it is routed. UI tests set `UNITERM_TEST_STALLED_OPEN` to a
  /// file whose look never answers, as one on a dead network mount would. Only debug builds honor
  /// it.
  private static func makeFileLooker(
    _ environment: [String: String], looking: LookupPool
  ) -> FileLooker {
    let looker = HelperFileLooker.looker(over: looking)

    #if DEBUG
      if let stalled = StalledOpenTestHook.looker(environment: environment, otherwise: looker) {
        return stalled
      }
    #endif

    return looker
  }

  /// The lister that every File Explorer pane shares. UI tests set `UNITERM_TEST_DRAG_PATIENCE` to
  /// raise how long its drags wait. Only debug builds honor it.
  private static func makeFolderLister(
    _ environment: [String: String], looking: LookupPool
  ) -> FolderLister {
    #if DEBUG
      if let patience = DragPatienceTestHook.patience(environment: environment) {
        return FolderLister(looking: looking, dragPatience: patience)
      }
    #endif

    return FolderLister(looking: looking)
  }

  /// UI tests set `UNITERM_TERMINAL_DIR` so the generated terminal config stays out of the
  /// developer's Application Support folder. Only debug builds honor it, since a release build has
  /// no test to serve.
  private func terminalConfigDirectory() throws -> URL {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_TERMINAL_DIR"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif

    return try TerminalConfigStore.defaultDirectory()
  }

  /// The open panel that viewers and File > Open ask through.
  ///
  /// UI tests set `UNITERM_OPEN_PANEL_ANSWER` to a file that holds the answer, so a test that is
  /// about what uniterm does with a chosen file never drives the system's panel. That panel runs in
  /// another process, and each accessibility query of it takes seconds. Only debug builds honor it.
  private func openPicker() -> OpenPicker {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_OPEN_PANEL_ANSWER"] {
        return OpenPanelTestHook(answerFile: URL(fileURLWithPath: path)).pick
      }
    #endif

    return SystemOpenPanel.pick
  }

  /// The save panel that the screenshot commands ask through.
  ///
  /// UI tests set `UNITERM_SAVE_PANEL_ANSWER` to a file that holds the answer, for the reason the
  /// open panel has one. Only debug builds honor it.
  private func screenshotSavePicker() -> ScreenshotSavePicker {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_SAVE_PANEL_ANSWER"] {
        return SavePanelTestHook(answerFile: URL(fileURLWithPath: path)).pick
      }
    #endif

    return SystemScreenshotPanel.pick
  }

  /// The save panel that a canvas's Export as SVG asks through. A debug build honors
  /// `UNITERM_SAVE_PANEL_ANSWER` as the screenshot panel does.
  private func canvasSavePicker() -> SavePicker {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_SAVE_PANEL_ANSWER"] {
        let hook = SavePanelTestHook(answerFile: URL(fileURLWithPath: path))

        return { request, window in await hook.pick(request, over: window) }
      }
    #endif

    return { request, window in await SystemSavePanel.pick(request, over: window) }
  }

  /// UI tests set `UNITERM_LAYOUT_DIR` so the saved layout stays out of the developer's Application
  /// Support folder. Only debug builds honor it, for the same reason as the terminal folder.
  private func layoutDirectory() throws -> URL {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_LAYOUT_DIR"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif

    return try LayoutPersistence.defaultDirectory()
  }

  /// UI tests set `UNITERM_SCRIPT_DIR` so the script socket stays out of the developer's Application
  /// Support folder. The folder must be short, since a socket path holds 104 bytes. Only debug
  /// builds honor it, for the same reason as the layout folder.
  private func scriptDirectory() throws -> URL {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_SCRIPT_DIR"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif

    return try ScriptSocketDirectory.defaultDirectory()
  }

  /// UI tests set `UNITERM_SENT_DIR` so content that scripts send stays out of the developer's
  /// Application Support folder. Only debug builds honor it, for the same reason as the layout
  /// folder.
  private func sentContentDirectory() throws -> URL {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_SENT_DIR"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif

    return try ScriptSentContent.defaultRoot()
  }

  /// The folder for content scripts send. A failure leaves scripting running without sends, and
  /// says so in the log.
  private func makeSentContent() -> ScriptSentContent? {
    do {
      return try ScriptSentContent(root: try sentContentDirectory())
    } catch {
      logger.error("sent content is off: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  /// UI tests set `UNITERM_CONTROLLER_RUNS_DIR` so the snapshots of controller runs stay out of the
  /// developer's caches folder. Only debug builds honor it, for the same reason as the layout
  /// folder.
  private func controllerRunsDirectory() throws -> URL {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_CONTROLLER_RUNS_DIR"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif

    return try ControllerSettings.defaultRunsRoot()
  }

  /// Where remembered controller approvals live.
  ///
  /// UI tests set `UNITERM_CONTROLLER_POLICY_DIR` so remembered controller approvals stay out of
  /// the developer's own policy file. Only debug builds honor it, for the same reason as the
  /// layout folder.
  private func controllerPolicyDirectory() -> URL? {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_CONTROLLER_POLICY_DIR"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif

    do {
      return try ControllerSettings.defaultTrustDirectory()
    } catch {
      logger.error("controller trust is off: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  /// Where controller runs keep their snapshots, and the bundle command that may ask for one. The
  /// snapshots that ended instances left are removed first. A failure leaves scripting running
  /// without controller packages, and says so in the log.
  private func makeControllerSettings(helper: BundleHelperIdentity) -> ControllerSettings? {
    do {
      return try ControllerSettings.atLaunch(
        root: try controllerRunsDirectory(), trustDirectory: controllerPolicyDirectory(),
        helper: helper)
    } catch {
      logger.error("controller runs are off: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  /// Starts the script host on the listener that `scripting` began before the terminal engine was
  /// built. A failure to listen leaves the app running without scripting, and says so.
  private func startScripting(
    windows: WindowSet, scripting: ScriptStartup, command: BundleHelperIdentity
  ) {
    // The verified copies of driver packages live beside the controllers' snapshots, so a
    // failed listener leaves a pane able to run a package.
    let controllerSettings = makeControllerSettings(helper: command)

    windows.driverRunsRoot = controllerSettings?.runsRoot

    let listener: ScriptListener

    switch scripting.listener {
    case .success(let value):
      listener = value

    case .failure(let error):
      logger.error("scripting did not start: \(String(describing: error), privacy: .public)")
      windows.post(level: .warning, text: "Scripts cannot connect to uniterm: \(error)")

      return
    }

    let host = ScriptHost(
      listener: listener,
      issueProducer: { [weak windows] request in
        windows?.requestProducer(for: request) ?? .noWindow
      },
      windows: WindowScripting(windows: windows, directories: directories),
      sentContent: makeSentContent(),
      onRefusal: { [weak self] refusal in
        self?.logger.error("a script connection was refused: \(refusal.text, privacy: .public)")
        self?.windowSet?.post(.refusal, level: .warning, text: refusal.text)
      },
      endStatusSource: { [weak windows] window, key in
        windows?.endScriptSource(window: window, key: key)
      },
      endBudgetSource: { [weak windows] key in
        windows?.programBudgets.end(source: key)
      },
      controllers: controllerSettings, clipboard: clipboard,
      permissionRequests: windows.permissionRequests, settings: settings,
      pageIndexer: { descriptor in
        switch await PDFPageIndexer.index(descriptor: descriptor) {
        case .success(let index):
          return .success(
            ScriptHost.PageIndexResult(
              pageCount: index.pageCount,
              titles: index.titles.map { .init(page: $0.page, title: $0.title) }))

        case .failure(.declined(let text)), .failure(.helper(let text)):
          return .failure(ScriptHost.PageIndexFailure(text: text))

        case .failure(.cancelled):
          return .failure(ScriptHost.PageIndexFailure(text: "The PDF read was cancelled."))
        }
      })

    host.folderResolver = LookupFolderResolver.resolving(over: lookupPool)
    host.linkResolver = LookupFolderResolver.tracing(over: lookupPool)
    host.installMenuBar(presenter: StatusItemMenuBar(route: menuBarTintRoute))
    host.onMenuBarIconHidden = { [weak windows] controller in
      windows?.post(
        .hiddenMenuBarIcon, level: .warning,
        text: "macOS hid the menu bar icon of \(controller). Make room in the menu bar, or "
          + "revoke the controller from Controllers & Permissions.")
    }

    host.start()
    scriptHost = host

    windows.wireControllers(to: host)

    host.onPendingRequestsActiveChanged = { [weak self] _ in self?.refreshPendingSlot() }
    pendingObserver = windows.permissionRequests.changes.add { [weak self] in
      self?.refreshPendingSlot()
    }

    windows.wireSessionReporting(
      onStarted: { [weak host] windowID, pane, _, pid, started, generation in
        host?.recordSessionRoot(
          ProcessIdentity(pid: pid, started: started), sessionGeneration: generation,
          window: windowID, pane: pane)
      },
      onEnded: { [weak host] windowID, pane, _, pid, started in
        host?.removeSessionRoot(
          ProcessIdentity(pid: pid, started: started), window: windowID, pane: pane)
      },
      onWindowClosed: { [weak host] windowID in host?.windowClosed(windowID) },
      onPaneMoved: { [weak host] source, pane, destination in
        host?.paneMoved(from: source, pane: pane, to: destination)
      }
    )
  }

  /// How a tinted menu bar icon is drawn. A debug build lets a UI test pick the route, so one test
  /// can capture both on the real menu bar.
  private var menuBarTintRoute: StatusItemMenuBar.TintRoute {
    #if DEBUG
      if let name = debugEnvironment["UNITERM_TEST_MENU_BAR_TINT"],
        let route = StatusItemMenuBar.TintRoute(rawValue: name)
      {
        return route
      }
    #endif

    return .standard
  }

  /// UI tests set `UNITERM_TEST_APPLETS` to 1 to register the hosted slide, notes, and chart
  /// fixtures, so an exec pane can be driven in the real app. Only debug builds compile the
  /// registration in, so no release applet gains exec support through it.
  private var testAppletsEnabled: Bool {
    #if DEBUG
      return debugEnvironment["UNITERM_TEST_APPLETS"] == "1"
    #else
      return false
    #endif
  }

  /// The applet types this build's windows know: the built-in ones, and the fixtures when a debug
  /// build is asked for them.
  private var appletDeclarations: [AppletTypeDeclaration] {
    #if DEBUG
      if testAppletsEnabled { return BuiltInApplets.declarations + AppletFixtures.declarations }
    #endif

    return BuiltInApplets.declarations
  }

  /// UI tests set `UNITERM_BROWSER_DIR` so the browser's own files stay out of the developer's
  /// Application Support folder. Only debug builds honor it, for the same reason as the layout
  /// folder. Nil means the default folder.
  private func browserDirectory() -> URL? {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_BROWSER_DIR"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif

    return nil
  }

  /// Subscriptions take https addresses only. A debug build also takes plain http on the loopback
  /// address when `UNITERM_BROWSER_SUBSCRIPTION_HTTP` is `loopback`, so a UI test reaches its own
  /// server. The variable does nothing in a release build.
  private func browserLoopbackSubscriptions() -> Bool {
    #if DEBUG
      return debugEnvironment["UNITERM_BROWSER_SUBSCRIPTION_HTTP"] == "loopback"
    #else
      return false
    #endif
  }

  /// UI tests set `UNITERM_BROWSER_STARTER_LIST` to `off`, so the browser starts with no bundled
  /// list and a test that plants its own list does not wait on the starter's compile. Only debug
  /// builds honor it, for the same reason as the other folders. Any other value, and no value, leave
  /// the starter list on.
  private func browserStarterListEnabled() -> Bool {
    #if DEBUG
      if debugEnvironment["UNITERM_BROWSER_STARTER_LIST"] == "off" { return false }
    #endif

    return true
  }

  /// UI tests set `UNITERM_BROWSER_STORE` to `memory`, so the browser keeps its cookies and site data
  /// in memory and never reaches the developer's real store. The app's bundle identifier scopes the
  /// real store, and a UI test runs under the same one. Only debug builds honor it, for the same
  /// reason as the other folders.
  ///
  /// A UUID instead names a throwaway persistent store, so a test can quit and relaunch over data
  /// that outlives the process and still never touch the real store. WebKit keeps that store under
  /// the app's container, and nothing removes it.
  private func makeBrowserWebsiteData(services: BrowserServices) -> BrowserWebsiteData {
    #if DEBUG
      let value = debugEnvironment["UNITERM_BROWSER_STORE"]

      if value == "memory" { return .live(services: services, inMemory: true) }

      if let value, let identifier = UUID(uuidString: value) {
        return .live(services: services, identifier: identifier)
      }
    #endif

    return .live(services: services)
  }

  /// UI tests set `UNITERM_DOWNLOADS_DIR` so a download lands in a scratch folder and never in the
  /// developer's Downloads folder. Only debug builds honor it. Nil means the user's Downloads folder.
  private func browserDownloadsDirectory() -> URL? {
    #if DEBUG
      if let path = debugEnvironment["UNITERM_DOWNLOADS_DIR"] {
        return URL(fileURLWithPath: path, isDirectory: true)
      }
    #endif

    return nil
  }

  /// UI tests set `UNITERM_LAYOUT_DEBOUNCE` to a long delay in seconds, so only the save on quit can
  /// write the layout. Only debug builds honor it.
  private func layoutDebounce() -> TimeInterval {
    #if DEBUG
      if let text = debugEnvironment["UNITERM_LAYOUT_DEBOUNCE"],
        let seconds = TimeInterval(text), seconds > 0
      {
        return seconds
      }
    #endif

    return 1
  }

  /// The `ghostty` folder that the build copies into the bundle's resources. It holds the
  /// shell-integration scripts. The `terminfo` folder sits next to it.
  static func ghosttyResourcesDirectory() -> URL {
    let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
    return resources.appending(path: "ghostty", directoryHint: .isDirectory)
  }

  /// The pane command folder: the bundle's `ghostty-bin`, which holds the `ghostty` helper and the
  /// link to the `uniterm` command. The folder keeps its name, since a shell that outlives an app
  /// update still holds the old `GHOSTTY_BIN_DIR`.
  private static func paneCommandDirectory() -> URL {
    let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
    return resources.appending(path: "ghostty-bin", directoryHint: .isDirectory)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    logger.info("libghostty \(TerminalSurfaceInfo.libraryVersion, privacy: .public)")

    LocalCopyCleanup.start()

    let appearance = AppearanceController(store: settings)
    self.appearance = appearance

    // The guard starts before the first child does, so every terminal and driver is registered.
    let childGuard = ChildGuardClient.bundled()
    self.childGuard = childGuard

    // The command's identity is read at once, and the listener checks the command against it
    // before it admits a call. The same value serves the controller settings, so one read of the
    // command's file is what both keep.
    let command = BundleHelperIdentity.current()

    // The listener binds before the engine is built, so every pane's `UNITERM_SOCKET` is decided
    // before any pane can launch.
    let scripting = ScriptStartup.begin(
      directory: { try scriptDirectory() }, commandIdentity: command)

    let engine: GhosttyTerminalEngine
    do {
      engine = try GhosttyTerminalEngine(
        start: terminalStart, base: terminalStart.environment,
        configStore: TerminalConfigStore(directory: try terminalConfigDirectory()),
        paneCommandDirectory: Self.paneCommandDirectory(), scriptAddress: scripting.paneAddress,
        palette: appearance.palette, pasteboard: terminalPasteboard(), registrar: childGuard)
    } catch {
      logger.error("the terminal engine did not start: \(String(describing: error))")

      if case .success(let listener) = scripting.listener { listener.stop() }

      failLaunch("uniterm could not start its terminal engine", detail: error)
      return
    }

    terminalEngine = engine

    let commands = CommandRegistry(
      app: AppCommandHooks(
        newWindow: { [weak self] in self?.openWindow() },
        showSettings: { [weak self] in self?.presentSettings() },
        showPendingRequests: { [weak self] in self?.presentPendingRequests() },
        showControllers: { [weak self] in self?.presentControllers() },
        showContentBlocking: { [weak self] in self?.presentContentBlocking() },
        showPaneInspector: { [weak self] in self?.togglePaneInspector() },
        suspendAllControllers: { [weak self] in self?.windowSet?.suspendAllControllers() },
        resumeAllControllers: { [weak self] in self?.windowSet?.resumeAllControllers() },
        showSuspendedControllers: { [weak self] in
          self?.windowSet?.presentSuspendedControllersMenu()
        },
        installCommandLineTool: { [weak self] in self?.installCommandLineTool() },
        openFile: { [weak self] anchor in
          Task { await self?.fileOpens?.open(from: anchor) }
        },
        openFileWith: { [weak self] anchor in
          Task { await self?.fileOpens?.openWith(from: anchor) }
        },
        canQuit: { [weak self] in self?.askingToQuit == false },
        warn: { [weak self] text in
          self?.windowSet?.post(level: .warning, text: text)
        }),
      screenshots: ScreenshotService(savePicker: screenshotSavePicker()))
    for set in BuiltInApplets.commandSets {
      commands.register(set)
    }

    commands.launchGate = launchGate
    launchGate.openIfNone = { [weak self] in self?.openWindow(onlyIfNone: true) ?? false }

    self.commands = commands

    let settings = settings

    #if DEBUG
      let places = PlaceServices.apple(debugEnvironment: debugEnvironment)
    #else
      let places = PlaceServices.apple
    #endif

    // Every viewer pane and File > Open ask through this panel. A debug build lets a UI test answer
    // it without showing the system's panel.
    let picker = openPicker()

    // Every browser pane, new or restored, gets these. The engine is read at each search, so a
    // change in Settings applies to the next search in every open pane.
    var browserServices = BrowserServices.live(
      searchEngine: { settings.value(of: .searchEngine) }, directory: browserDirectory(),
      starterList: browserStarterListEnabled(),
      loopbackSubscriptions: browserLoopbackSubscriptions())

    if let downloads = browserDownloadsDirectory() {
      browserServices.downloadsDirectory = { downloads }
    }

    browserServices.directories = directories

    browserServicesForManager = browserServices
    pickerForManager = picker

    // Every browser pane shares this store. It is never WebKit's default store.
    let websiteData = makeBrowserWebsiteData(services: browserServices)
    browserWebsiteData = websiteData

    // The closures read the script host when they run. A REPL restored at launch asks for its
    // channel after the listener has started, and a REPL opened later finds it the same way.
    let replServices = ReplServices(
      helper: { ScriptCommandInstaller.command(in: Bundle.main.bundleURL) },
      openChannel: { [weak self] history in
        self?.scriptHost?.admitRepl(history: history) ?? .refused(.scriptingOff)
      },
      traceSigint: debugEnvironment["UNITERM_REPL_TRACE_SIGINT"] == "1")

    #if DEBUG
      let testApplets = testAppletsEnabled
    #endif

    let declarations = appletDeclarations

    let scrollbackStore = (try? terminalConfigDirectory()).map {
      ScrollbackStore(directory: $0.appending(path: "scrollback", directoryHint: .isDirectory))
    }

    let directories = self.directories
    let folderLister = Self.makeFolderLister(debugEnvironment, looking: lookupPool)
    let canvasExportPicker = canvasSavePicker()

    // Canvases keep their scenes beside the layout file. The layout's persistence turns the store's
    // writes on once this instance holds the layout lock, so a second instance writes none.
    let canvasSidecars = CanvasSidecars(directory: try? layoutDirectory())

    #if DEBUG
      MapViewerApplet.holdWrites = MapWriteHoldTestHook.hold(environment: debugEnvironment)
      MapViewerApplet.noteHeldWrite = MapWriteHoldTestHook.written(environment: debugEnvironment)
    #endif

    let sources = HelperSourceResolver.resolver(over: lookupPool)

    let restorationList: [AppletRestoration] = [
      TerminalApplet.restoration(
        engine: engine, directories: directories, scrollbackStore: scrollbackStore),
      DataViewerApplet.restoration(directories: directories, sources: sources, picker: picker),
      MapViewerApplet.restoration(
        places: places, directories: directories, sources: sources, picker: picker),
      ImageViewerApplet.restoration(directories: directories, sources: sources, picker: picker),
      TextViewerApplet.restoration(directories: directories, sources: sources, picker: picker),
      BrowserApplet.restoration(dataStore: websiteData.store, services: browserServices),
      ReplApplet.restoration(engine: engine, services: replServices, directories: directories),
      QuestionsApplet.restoration(),
      CanvasApplet.restoration(sidecars: canvasSidecars, savePicker: canvasExportPicker),
      FileExplorerApplet.restoration(home: directories.home, lister: folderLister),
    ]

    #if DEBUG
      let restorers = AppletRestorers(
        restorationList + (testApplets ? AppletFixtures.restorations : []))
    #else
      let restorers = AppletRestorers(restorationList)
    #endif

    let makeApplet: AppletFactory = { choice, directory in
      switch choice {
      case .terminalShell:
        return TerminalApplet(
          engine: engine, start: directory, directories: directories,
          scrollbackStore: scrollbackStore)

      case .terminalProgram(let command):
        return try TerminalApplet(
          engine: engine, program: command, start: directory, directories: directories)

      case .dataViewer:
        return DataViewerApplet(
          startDirectory: directory?.path, directories: directories, sources: sources,
          picker: picker)

      case .mapViewer(let region):
        return MapViewerApplet(
          startDirectory: directory?.path, region: region, places: places,
          directories: directories, sources: sources, picker: picker)

      case .browser:
        return BrowserApplet(dataStore: websiteData.store, services: browserServices)

      case .browserPage(let text):
        return BrowserApplet(
          dataStore: websiteData.store, services: browserServices, seed: text)

      case .imageViewer:
        return ImageViewerApplet(
          startDirectory: directory?.path, directories: directories, sources: sources,
          picker: picker)

      case .textViewer:
        return TextViewerApplet(
          startDirectory: directory?.path, directories: directories, sources: sources,
          picker: picker)

      case .repl:
        return ReplApplet(engine: engine, services: replServices, directories: directories)

      case .canvas:
        return CanvasApplet(savePicker: canvasExportPicker, sidecars: canvasSidecars)

      case .fileExplorer:
        return FileExplorerApplet(start: directory, home: directories.home, lister: folderLister)

      case .hosted(let typeID):
        #if DEBUG
          if testApplets, let applet = AppletFixtures.make(typeID: typeID) { return applet }
        #endif

        throw AppletRestoreError.unsupported("uniterm cannot open a \(typeID) pane here")
      }
    }

    let windows = WindowSet(
      makeRestoredController: { identifier, restored in
        MainWindowController(
          appearance: appearance, settings: settings, identifier: identifier,
          commands: commands, appletTypes: declarations, content: .restored(restored),
          restorers: restorers,
          places: places, directories: directories, makeApplet: makeApplet)
      },
      makeRoutedController: { identifier, applet in
        try MainWindowController(
          appearance: appearance, settings: settings, identifier: identifier,
          commands: commands, appletTypes: declarations, startingWith: applet,
          restorers: restorers,
          places: places, directories: directories, makeApplet: makeApplet)
      },
      makePreparedController: { identifier, panes in
        try MainWindowController(
          appearance: appearance, settings: settings, identifier: identifier,
          commands: commands, appletTypes: declarations, opening: panes,
          restorers: restorers,
          places: places, directories: directories, makeApplet: makeApplet)
      },
      makePoppedController: { identifier, pane, applet in
        try MainWindowController(
          appearance: appearance, settings: settings, identifier: identifier,
          commands: commands, appletTypes: declarations, startingWith: applet,
          preservingPane: pane, restorers: restorers,
          places: places, directories: directories, makeApplet: makeApplet)
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: settings, identifier: identifier,
          startingIn: directory, commands: commands, appletTypes: declarations,
          restorers: restorers,
          places: places, directories: directories, makeApplet: makeApplet)
      })
    windowSet = windows
    windows.childRegistrar = childGuard
    windows.scopedOpener = WindowScripting.scopedOpener(over: lookupPool)
    windows.imageFolderLookup = WindowScripting.imageFolderLookup(over: lookupPool)
    windows.folderResolver = LookupFolderResolver.resolving(over: lookupPool)
    windows.linkResolver = LookupFolderResolver.tracing(over: lookupPool)

    // UI tests set `UNITERM_PRESENTER_DISPLAYS` to `one`. The presenter then sees one display, so a
    // test run never moves a window onto a second screen or into full screen on the host.
    #if DEBUG
      if debugEnvironment["UNITERM_PRESENTER_DISPLAYS"] == "one" { windows.presentOnOneDisplay() }
    #endif

    windows.clipboard = clipboard
    windows.programPanes = WindowSet.ProgramPanes(
      declarations: declarations, makeApplet: makeApplet)
    pendingIndicator = PendingRequestsIndicator(
      windows: windows, scriptHost: { [weak self] in self?.scriptHost })
    windows.launchAuthority.onActiveChanged = { [weak self] _ in self?.refreshPendingSlot() }
    adoptionObserver = windows.adoptionRequests.changes.add { [weak self] in
      self?.refreshPendingSlot()
    }

    // Scripting starts before any window, so a REPL that a window restores finds the listener.
    startScripting(windows: windows, scripting: scripting, command: command)

    let sourceFactories: [String: AppletSourceFactory] = [
      TerminalDescription.typeID: { _, startDirectory in
        try makeApplet(.terminalShell, .held(startDirectory))
      },
      DataViewerDescription.typeID: { file, startDirectory in
        try DataViewerApplet.opening(
          file, startDirectory: startDirectory, directories: directories, sources: sources,
          picker: picker)
      },
      MapViewerDescription.typeID: { file, startDirectory in
        MapViewerApplet.opening(
          file, startDirectory: startDirectory, places: places, directories: directories,
          sources: sources,
          picker: picker)
      },
      ImageViewerDescription.typeID: { file, startDirectory in
        try ImageViewerApplet.opening(
          file, startDirectory: startDirectory, directories: directories, sources: sources,
          picker: picker)
      },
      TextViewerDescription.typeID: { file, startDirectory in
        try TextViewerApplet.opening(
          file, startDirectory: startDirectory, directories: directories, sources: sources,
          picker: picker)
      },
      FileExplorerApplet.typeDeclaration.typeID: { folder, _ in
        FileExplorerApplet(showing: folder.url.path, home: directories.home, lister: folderLister)
      },
    ]

    // A tab file is read, and asks past its threshold, before its pane exists.
    let preparations: [String: AppletSourcePreparation] = [
      BrowserApplet.descriptionTypeID: BrowserApplet.tabFileOpening(
        dataStore: websiteData.store, services: browserServices)
    ]

    routedOpener = RoutedOpener(
      windows: windows, declarations: BuiltInApplets.declarations, factories: sourceFactories,
      look: Self.makeFileLooker(debugEnvironment, looking: lookupPool),
      lookShown: HelperFileLooker.shown(over: lookupPool),
      preparations: preparations, tabbedTypes: BuiltInApplets.filesAsTabs,
      pageLoadingTypes: BuiltInApplets.pageLoadingTypes,
      store: SavedChoiceStore(defaults: defaults))

    if let routedOpener {
      windows.routedOpener = routedOpener
      fileOpens = FileOpenCommands(
        opener: routedOpener, directories: directories, picker: picker)

      let coordinator = LaunchOpenCoordinator(
        windows: windows, opener: routedOpener,
        openFallbackWindow: { [weak self] in self?.openWindow() })
      launchOpens = coordinator
      scriptHost?.fileOpener = ScriptFileOpener(windows: windows, coordinator: coordinator)

      launchGate.connectOpens { urls, sender in coordinator.receive(urls, from: sender) }
    }

    let menu = CommandMenu(
      registry: commands, activeController: { [weak self] in self?.windowSet?.activeController })
    commandMenu = menu
    menu.install()

    let finishLaunch: @MainActor () -> Void = { [weak self] in
      guard let self else { return }

      launchOpens?.launchFinished()

      let sync = TerminalPaletteSync(engine: engine) { [weak self] error in
        self?.paletteDidNotApply(error)
      }
      paletteSync = sync
      appearanceToken = appearance.addObserver { palette in
        sync.apply(palette)
      }

      launchGate.finish()

      if let controller = windows.activeController {
        postDebugError(to: controller)
      }

      startQuestionsTestHook(windows: windows)
      startBrowserTestHook(windows: windows)
    }

    let persistence: LayoutPersistence?
    do {
      persistence = LayoutPersistence(
        directory: try layoutDirectory(), windows: windows, restorers: restorers,
        debounce: layoutDebounce(), maintenance: [canvasSidecars], readHold: layoutReadHold())
    } catch {
      logger.error("the layout folder is not available: \(String(describing: error))")
      persistence = nil

      do {
        if launchOpens?.hasPending != true {
          try windows.open()
        }

        windows.post(
          level: .error,
          text: "The layout folder is not available, so this window's layout is not saved: \(error)"
        )
      } catch {
        failLaunch("uniterm could not open its first window", detail: error)
        return
      }
    }

    layoutPersistence = persistence

    guard let persistence else {
      finishLaunch()
      return
    }

    persistence.launch(
      hasPendingOpen: { [weak self] in self?.launchOpens?.hasPending == true },
      completion: { [weak self] end in
        switch end {
        case .finished:
          finishLaunch()

        case .quit:
          break

        case .failed(let error):
          self?.logger.error("the first window did not open: \(String(describing: error))")
          self?.failLaunch("uniterm could not open its first window", detail: error)
        }
      })
  }

  /// The hold a UI test puts on the layout read. Release builds never hold.
  private func layoutReadHold() -> @Sendable () -> Void {
    #if DEBUG
      return LayoutReadHoldTestHook.hold(environment: debugEnvironment)
    #else
      return {}
    #endif
  }

  /// UI tests set `UNITERM_TEST_BROWSER_DIR` to end a browser page's content process from a file,
  /// since the sandboxed test runner cannot signal the app's processes. Only debug builds honor it.
  private func startBrowserTestHook(windows: WindowSet) {
    #if DEBUG
      guard let path = debugEnvironment["UNITERM_TEST_BROWSER_DIR"] else { return }

      let hook = BrowserTestHook(directory: URL(fileURLWithPath: path), windows: windows)

      browserTestHook = hook
      hook.start()

      let log = MenuActionLog(directory: URL(fileURLWithPath: path))

      menuActionLog = log
      log.start()
    #endif
  }

  /// UI tests set `UNITERM_TEST_QUESTIONS_DIR` to open forms in the Questions pane from files, so a
  /// test opens a form without running a script. Only debug builds honor it.
  private func startQuestionsTestHook(windows: WindowSet) {
    #if DEBUG
      guard let path = debugEnvironment["UNITERM_TEST_QUESTIONS_DIR"] else { return }

      let hook = QuestionsTestHook(
        directory: URL(fileURLWithPath: path), windows: windows, directories: directories)

      questionsTestHook = hook
      hook.start()
    #endif
  }

  /// Tells the user what failed at launch, then quits. Without a window there is nowhere else to
  /// say it.
  private func failLaunch(_ message: String, detail: any Error) {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = message
    alert.informativeText =
      "\(detail)\n\nQuit uniterm and open it again. If this keeps happening, check the log."
    alert.runModal()
    NSApp.terminate(nil)
  }

  /// UI tests set `UNITERM_DEBUG_POST_ERROR` to get an error on the status bar without relying on
  /// a feature that may change. Only debug builds honor it.
  private func postDebugError(to controller: MainWindowController) {
    #if DEBUG
      if let text = debugEnvironment["UNITERM_DEBUG_POST_ERROR"] {
        controller.statusCenter.post(level: .error, text: text)
      }
    #endif
  }

  /// Whether a quit already waits for the layout read.
  var isHoldingQuit: Bool { layoutPersistence?.isHoldingQuit == true }

  /// `WindowSet.shouldQuit` decides whether to wait and ask, and what about. It answers at once when
  /// no save is under way, nothing is unsaved, and nothing runs. The answer may come later, so
  /// AppKit waits for it. A second Cmd-Q while the wait or a question is open does not stack another
  /// one.
  ///
  /// A confirmed quit then waits, within a short bound, for WebKit to write the browser's cookies.
  /// WebKit writes them on its own schedule, so a login made just before Cmd-Q is otherwise lost.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // A quit during the layout read has no window to ask about. The launch ends first, and then
    // it answers for the quit.
    //
    // The repeat branch answers `.terminateLater` and stores no second reply. The first reply
    // stays the only one, so the process cannot be told to quit twice.
    switch layoutPersistence?.requestQuit({
      sender.reply(toApplicationShouldTerminate: true)
    }) {
    case .holding?, .alreadyHolding?:
      logger.log("A quit during the layout read waits for the read to end")

      #if DEBUG
        LayoutReadHoldTestHook.noteQuit(environment: debugEnvironment)
      #endif

      return .terminateLater

    case .notReading?, nil:
      break
    }

    guard let windowSet else { return .terminateNow }

    guard !askingToQuit else { return .terminateCancel }

    askingToQuit = true

    Task { @MainActor [weak self] in
      let confirmed = await windowSet.shouldQuit()

      if confirmed, let websiteData = self?.browserWebsiteData {
        let outcome = await websiteData.writeCookies()

        if outcome == .timedOut || outcome == .unsupported {
          self?.logger.warning(
            "quit before the browser's cookies were written: \(String(describing: outcome), privacy: .public)"
          )
        }
      }

      self?.askingToQuit = false
      sender.reply(toApplicationShouldTerminate: confirmed)
    }

    return .terminateLater
  }

  func applicationWillTerminate(_ notification: Notification) {
    logger.log("The app is terminating")

    windowSet?.settleAppletsForQuit()
    windowSet?.endDriversForQuit()
    scriptHost?.stop()
    layoutPersistence?.saveForQuit()
    terminalEngine?.removeConfigFile()
    lookupPool.endAll()

    // Last, so the guard sweeps nothing of an app that ended in order. After a crash it does what an
    // orderly quit does to a terminal: it continues and hangs up the session, then ends the login.
    // Programs that ignore the hangup, such as one run under nohup, outlive both as they always have.
    childGuard?.standDown()
  }

  /// uniterm restores its own layout on every launch, from its own file. AppKit's window
  /// restoration is off, so it never opens a second copy of a restored window, and it never follows
  /// the system setting that closes windows when quitting.
  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    true
  }

  func application(_ app: NSApplication, shouldRestoreSecureApplicationState coder: NSCoder) -> Bool
  {
    false
  }

  /// Closing the last window leaves the app running, as on macOS generally. Cmd-N or a click on
  /// the Dock icon opens a new window, and Cmd-Q quits.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  /// A click on the Dock icon opens a window when none is open. The Settings window does not
  /// count. With a window open, minimized or not, AppKit's own handling brings it back. A click
  /// during the launch waits with the other commands.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    launchGate.shouldHandleReopen()
  }

  /// Files from Finder, the Dock, or another program.
  ///
  /// The sender is read from the event being handled.
  ///
  /// The reply to the sender is the same whatever happens to its files, so a refused sender learns
  /// nothing about them. AppKit sends that reply, since this method returns nothing.
  func application(_ application: NSApplication, open urls: [URL]) {
    let event = NSAppleEventManager.shared().currentAppleEvent
    let tokens = OpenEventSender.tokens(of: event)
    let resolver = SystemSenderResolver()

    // The code-signing lookups run on the main thread. Each is a local check of a signed binary
    // on disk and of a live process's signing state, with no network and no wait on the user, so
    // the wait is short. They must run here. The event is current only inside this callback, and
    // the sender exits quickly, so a later lookup would find it gone.

    let sender = tokens.sender.flatMap { resolver.identity(of: $0) }
    let actual = tokens.actual.flatMap { resolver.identity(of: $0) }

    debugLog(
      "open-event files=\(urls.count) event=\(event != nil) "
        + "sender-token=\(tokens.sender.map { "pid=\($0.pid)" } ?? "none") "
        + "sender={\(sender?.logDescription ?? "unidentified")} "
        + "actual-token=\(tokens.actual.map { "pid=\($0.pid)" } ?? "none") "
        + "actual={\(actual?.logDescription ?? "unidentified")}")

    launchGate.receiveOpen(urls, from: sender)
  }

  /// Writes a line to standard error in debug builds, so a run started from a shell can record
  /// who sent an open. The unified log drops debug lines by default.
  private func debugLog(_ line: String) {
    logger.debug("\(line, privacy: .public)")

    #if DEBUG
      FileHandle.standardError.write(Data("uniterm: \(line)\n".utf8))
    #endif
  }

  private func paletteDidNotApply(_ error: any Error) {
    logger.error("the terminal palette did not update: \(String(describing: error))")
    windowSet?.post(
      level: .error, text: "The terminal colors did not update: \(error)")
  }

  /// Says whether a window opened. With `onlyIfNone`, an open window means nothing opens.
  @discardableResult
  private func openWindow(onlyIfNone: Bool = false) -> Bool {
    guard let windowSet else { return false }

    do {
      if onlyIfNone { return try windowSet.openIfNone() }

      try windowSet.open()
      return true
    } catch {
      logger.error("the window did not open: \(String(describing: error))")

      if let active = windowSet.activeController {
        active.statusCenter.post(
          level: .error, text: "The window did not open: \(error)")
        return false
      }

      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.messageText = "uniterm could not open a window"
      alert.informativeText = "\(error)"
      alert.runModal()
      return false
    }
  }

  /// Asks where to put the `uniterm` command, then links it into this bundle. The panel opens in
  /// `~/.local/bin`, which is made first so the panel has somewhere to start.
  private func installCommandLineTool() {
    let installer = ScriptCommandInstaller(
      command: ScriptCommandInstaller.command(in: Bundle.main.bundleURL),
      shell: ProcessInfo.processInfo.environment["SHELL"])

    installer.prepareDefaultDirectory()

    let panel = NSSavePanel()
    panel.title = CommandTitles.installCommandLineTool
    panel.message = "uniterm links its command here, so a shell can run uniterm by name."
    panel.prompt = "Install"
    panel.directoryURL = installer.defaultDirectory
    panel.nameFieldStringValue = "uniterm"
    panel.canCreateDirectories = true

    guard panel.runModal() == .OK, let url = panel.url else { return }

    let alert = NSAlert()

    do {
      let installed = try installer.install(at: url)

      alert.messageText = "The uniterm command is installed"
      alert.informativeText = installed.message
    } catch {
      alert.alertStyle = .warning
      alert.messageText = "The uniterm command was not installed"
      alert.informativeText = "\(error)"
    }

    alert.runModal()
  }

  private func presentSettings() {
    let controller =
      settingsWindowController
      ?? SettingsWindowController(
        store: settings,
        clearWebsiteData: { [weak self] in
          guard let data = self?.browserWebsiteData else {
            throw BrowserWebsiteData.ClearError.unavailable
          }

          try await data.clear()
        })
    settingsWindowController = controller
    controller.present()
  }

  /// The pending-permissions slot shows while a program waits for a pane, a controller waits for
  /// its review, a driver waits to run, or any program waits for a permission.
  private func refreshPendingSlot() {
    pendingIndicator?.refresh()
  }

  /// Opens Controllers & Permissions. Without scripting there is nothing to list, so it says so.
  private func presentControllers() {
    guard let scriptHost else {
      let alert = NSAlert()

      alert.messageText = "No controllers can run"
      alert.informativeText = "Scripting did not start, so no controller runs or approvals exist."
      alert.addButton(withTitle: "OK")
      alert.runModal()

      return
    }

    let controller =
      controllersWindowController ?? ControllersWindowController(scriptHost: scriptHost)
    controllersWindowController = controller
    controller.present()
  }

  /// Opens the browser's list manager. One window serves every pane, since the lists are the
  /// browser's and not a pane's.
  private func presentContentBlocking() {
    guard let services = browserServicesForManager, let picker = pickerForManager else { return }

    let controller =
      contentBlockingWindowController
      ?? ContentBlockingWindowController(catalog: services.contentBlocking, picker: picker)

    contentBlockingWindowController = controller
    controller.present()
  }

  /// Opens the Pane Inspector, or closes it when it is open. The panel never takes key status.
  private func togglePaneInspector() {
    guard let windows = windowSet else { return }

    let inspector =
      paneInspector ?? PaneInspectorController(windows: windows, pasteboard: inspectorPasteboard())
    paneInspector = inspector
    inspector.toggle()
  }

  /// The clipboard the terminals copy to and paste from. UI tests set
  /// `UNITERM_TEST_TERMINAL_PASTEBOARD` to the name of a private pasteboard, so no test touches the
  /// clipboard the developer is using. Only debug builds honor it.
  private func terminalPasteboard() -> NSPasteboard {
    #if DEBUG
      if let name = debugEnvironment["UNITERM_TEST_TERMINAL_PASTEBOARD"],
        name.hasPrefix("uniterm-test-")
      {
        return NSPasteboard(name: NSPasteboard.Name(name))
      }
    #endif

    return .general
  }

  /// Where the inspector's Copy writes. UI tests set `UNITERM_TEST_INSPECTOR_PASTEBOARD` to the
  /// name of a private pasteboard, so no test touches the clipboard the developer is using. Only
  /// debug builds honor it.
  private func inspectorPasteboard() -> NSPasteboard {
    #if DEBUG
      if let name = debugEnvironment["UNITERM_TEST_INSPECTOR_PASTEBOARD"],
        name.hasPrefix("uniterm-test-")
      {
        return NSPasteboard(name: NSPasteboard.Name(name))
      }
    #endif

    return .general
  }

  private func presentPendingRequests() {
    guard let windows = windowSet else { return }

    let controller =
      pendingRequestsWindowController
      ?? PendingRequestsWindowController(scriptHost: scriptHost, windows: windows)
    pendingRequestsWindowController = controller
    controller.showWindow(nil)
  }
}
