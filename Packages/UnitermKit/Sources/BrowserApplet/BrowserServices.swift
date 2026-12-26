import AppKit
import AppletKit
import BrowserInspector
import BrowserModel
import DirectoryResolution
import OSLog
import Preferences

/// Shows a file in Finder. The browser never calls `NSWorkspace` for it, so a test supplies one that
/// opens nothing.
@MainActor
public protocol FileRevealing: AnyObject {
  func reveal(_ url: URL)
}

/// The system's own Finder reveal.
@MainActor
public final class WorkspaceFileRevealer: FileRevealing {
  public init() {}

  public func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}

/// What the host gives each browser pane when it builds one. Every construction site passes the
/// same ones, so a restored pane and a new one cannot differ.
///
/// The search engine is a closure, not a value, so the pane reads the current setting each time it
/// builds a search address and a change applies to the next search in every open pane. The pane
/// never reads UserDefaults, and it never sees the settings store.
@MainActor
public struct BrowserServices {
  public var searchEngine: @MainActor () -> SearchEngine

  /// The list of hosts that asked for HTTPS only, shared by every browser pane.
  public var hsts: HSTSStore

  /// The rule lists every browser pane blocks with. One catalog serves all panes and survives
  /// Clear Website Data, which never touches it. A pane hands its tabs this explicitly.
  public var contentBlocking: ContentBlockingCatalog

  /// How long a load waits for the catalog's lists to be ready before it fails with a message. A
  /// test fires the bound by hand through the wait scheduler.
  var contentBlockingWait: Double = 10

  /// The folder downloads land in. A closure, so a change of folder applies to the next download.
  /// It has no default at construction, so a test cannot reach the user's Downloads folder by
  /// omission.
  public var downloadsDirectory: @MainActor () -> URL?

  /// Looks up the folder Save Tabs As starts in. With none, the panel starts in home, and no
  /// folder is looked at.
  public var directories: DirectoryResolver?

  /// What Save Tabs As waits on while its folder is looked up. A test replaces it.
  var panelWait: PanelWait = DirectoryResolver.twoSeconds

  /// Shows a finished download in Finder.
  public var reveal: any FileRevealing

  /// The file work of a download, run off the main thread.
  public var downloadFiles: DownloadFileOperations

  /// Which folders were swept for leftovers this launch.
  public var downloadSweeper: DownloadSweeper

  /// How long a cancel of a download that has received no byte waits for one before it goes to
  /// WebKit anyway. WebKit's network process restarts on a cancel that beats the first byte.
  public var downloadCancelGrace: Duration

  /// The time a click is judged against. A test supplies its own, so the bound never races.
  public var clock: @Sendable () -> Date

  /// How a tab decides that a reload or navigation got no answer from a hung content process.
  public var hang: HangPolicy

  /// What the browser can do in this build, computed once at startup. It never waits on WebKit or
  /// on a script, so a capabilities command answers at once. A feature that public WebKit API
  /// cannot support in this build is left out of it.
  public var capabilities: AppletCapabilitySet

  /// What the startup probe found for each private capability. Each direct private call checks it
  /// again, so a command a test lists in `capabilities` still refuses when the report says the
  /// call is off.
  public var privateCapabilities: PrivateCapabilityReport

  /// How a next-events call's timeout is scheduled. A test fires it by hand.
  public var waitScheduler: BrowserWaitScheduler

  /// How long a held request waits for its answer, and the clock that measures it. A test fires the
  /// deadline by moving its own clock.
  var interceptTiming = InterceptTiming()

  /// How long a debugger pause lasts before the host resumes the page, and the clock that measures
  /// it. A test fires the deadline by moving its own clock. The deadline has no setting.
  var debugTiming = InterceptTiming()

  /// The bounds on a tab's and a run's page events. A policy value with no setting. A test with a
  /// small bound reaches it without a flood.
  var eventLimits = BrowserEventLimits()

  /// The bounds on a tab's raw events and a run's raw bytes. A policy value with no setting.
  var rawLimits = RawEventLimits()

  /// The bounds on the results a tab keeps under handles. A policy value with no setting. A test
  /// with a small bound reaches it without a large result.
  var resultLimits = ResultLimits.live

  /// Shows the save panel a program's save-tabs raises, as a sheet on the pane's window. The
  /// system's never runs a modal, so a program's save never blocks the main thread. A test supplies
  /// one that shows nothing.
  public var savePanel: SavePanelPresenter

  /// The save handles programs hold, shared by every pane built from these services, so a
  /// connection's cap counts across its panes.
  let saveHandles = TabSaveHandles()

  public init(
    searchEngine: @escaping @MainActor () -> SearchEngine, hsts: HSTSStore,
    contentBlocking: ContentBlockingCatalog = ContentBlockingCatalog(),
    downloadsDirectory: @escaping @MainActor () -> URL?, reveal: any FileRevealing,
    downloadFiles: DownloadFileOperations = .live,
    downloadSweeper: DownloadSweeper = DownloadSweeper(),
    downloadCancelGrace: Duration = .seconds(30),
    clock: @escaping @Sendable () -> Date = Date.init, hang: HangPolicy = .live,
    capabilities: AppletCapabilitySet = BrowserCapabilities.live,
    privateCapabilities: PrivateCapabilityReport = .current,
    waitScheduler: @escaping BrowserWaitScheduler = BrowserServices.realWaitScheduler,
    savePanel: @escaping SavePanelPresenter = SystemSavePanel.begin
  ) {
    self.savePanel = savePanel
    self.searchEngine = searchEngine
    self.hsts = hsts
    self.contentBlocking = contentBlocking
    self.downloadsDirectory = downloadsDirectory
    self.reveal = reveal
    self.downloadFiles = downloadFiles
    self.downloadSweeper = downloadSweeper
    self.downloadCancelGrace = downloadCancelGrace
    self.clock = clock
    self.hang = hang
    self.capabilities = capabilities
    self.privateCapabilities = privateCapabilities
    self.waitScheduler = waitScheduler
  }
}

extension BrowserServices {
  /// The blocking policy of a new tab. Every construction site calls it, so a tab never builds its
  /// own catalog.
  func makeTabBlocking() -> TabBlocking {
    TabBlocking(catalog: contentBlocking, schedule: waitScheduler, timeout: contentBlockingWait)
  }

  /// The services a running app gives its panes. The HSTS list lives in the browser's folder
  /// under `directory`, or under Application Support when `directory` is nil. A folder that cannot
  /// be named leaves the list in memory, which only costs the hint it carries. The app never names
  /// the list's type, so it needs no more than this product.
  ///
  /// The starter list ships in the app and is the catalog's built-in list. The app turns it on
  /// with `starterList: true`. The default is off, so a caller that does not ask never compiles
  /// the large starter list.
  ///
  /// Subscriptions fetch with `URLSession`. They take https addresses only, unless a debug build
  /// asks for the loopback exception with `loopbackSubscriptions`. The catalog checks them once a
  /// day and after a wake.
  public static func live(
    searchEngine: @escaping @MainActor () -> SearchEngine, directory: URL? = nil,
    starterList: Bool = false, loopbackSubscriptions: Bool = false,
    now: @escaping @Sendable () -> Date = { Date() }
  ) -> BrowserServices {
    let store: HSTSStore
    let catalog: ContentBlockingCatalog
    let builtIn = starterList ? StarterList.builtIn() : nil
    let subscriptionURLs: SubscriptionURLPolicy =
      loopbackSubscriptions ? .httpsOrLoopbackHTTP : .httpsOnly
    let fetcher = URLSessionContentFetcher(policy: subscriptionURLs)
    let converter = LiveListConverter()

    let wakeSubscriber: ContentBlockingCatalog.WakeSubscriber = { handler in
      let center = NSWorkspace.shared.notificationCenter

      let token = center.addObserver(
        forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
      ) { _ in MainActor.assumeIsolated { handler() } }

      return { center.removeObserver(token) }
    }

    do {
      let file = try HSTSStore.defaultFile(in: directory)

      store = HSTSStore(file: file)
      catalog = ContentBlockingCatalog(
        directory: file.deletingLastPathComponent()
          .appending(path: "ContentBlocking", directoryHint: .isDirectory),
        builtIn: builtIn, now: now, fetcher: fetcher, converter: converter,
        urlPolicy: subscriptionURLs,
        subscribeToWake: wakeSubscriber)
    } catch {
      Logger(subsystem: "dev.uniterm.app", category: "browser")
        .error("the HSTS list has no folder, so it stays in memory: \(String(describing: error))")

      store = HSTSStore()
      catalog = ContentBlockingCatalog(
        builtIn: builtIn, now: now, fetcher: fetcher, converter: converter,
        urlPolicy: subscriptionURLs,
        subscribeToWake: wakeSubscriber)
    }

    catalog.start()

    return BrowserServices(
      searchEngine: searchEngine, hsts: store, contentBlocking: catalog,
      downloadsDirectory: {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
      },
      reveal: WorkspaceFileRevealer())
  }
}
