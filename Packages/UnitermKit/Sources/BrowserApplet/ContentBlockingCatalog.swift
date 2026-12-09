import BrowserModel
import Foundation
import ListWire
import OSLog
import WebKit

/// The browser's rule lists: the sources the user imported, how each is doing, and the set of
/// compiled lists a tab reads when it next loads a page.
///
/// One catalog serves every pane. It is the single owner of the compiled lists, and a tab never
/// compiles one. A change here publishes a new immutable set and tells the observers. It never
/// reaches into a tab, so the work of a change does not grow with the number of open tabs, and a tab
/// that is not loading does nothing about it.
///
/// Every file read and parse runs off the main thread. The main thread does what WebKit requires of
/// it: the compile call, whose time grows with the list's size, and the lookup of a list compiled
/// earlier. `ContentBlockingBounds` caps the size of what reaches the compile call. It does not
/// bound the call's time.
@MainActor
public final class ContentBlockingCatalog {
  public enum Status: Equatable, Sendable {
    case compiling
    case ready
    case failed(String)
  }

  public struct Row: Equatable, Identifiable, Sendable {
    public let source: ContentBlockingSource
    public let status: Status

    /// True for the list that ships in the app. The user cannot remove it.
    public let isBuiltIn: Bool

    /// True while a check of a subscription runs. The rules in force do not change meanwhile.
    public let isChecking: Bool

    public var id: UUID { source.id }

    /// Why the last text for a source made from filter text did not take, when it did not. The
    /// rules it had before stay in force.
    public var conversionProblem: String? { source.conversion?.problem }
  }

  /// A list that ships in the app. The catalog treats it like any other source, except that its
  /// record lives in the app, its bytes come from `read`, and it is not written to the catalog
  /// file. It comes first in the rows and in the published set, counts toward the bounds, and
  /// cannot be removed.
  ///
  /// `read` runs off the main thread. It runs only when no compiled copy of this exact content
  /// exists, so a relaunch reads nothing.
  public struct BuiltIn: Sendable {
    public let source: ContentBlockingSource
    public let read: @Sendable () throws -> Data

    public init(source: ContentBlockingSource, read: @escaping @Sendable () throws -> Data) {
      self.source = source
      self.read = read
    }
  }

  /// Subscribes to the system's wake notification. The handler runs on each wake, and the returned
  /// closure stops it. A test calls the handler by hand.
  public typealias WakeSubscriber =
    @MainActor (_ handler: @escaping @MainActor () -> Void) -> @MainActor () -> Void

  /// Whether the catalog has read its files and prepared every list it holds. A tab waits on it
  /// before it loads the first protected page.
  public enum Readiness: Equatable, Sendable {
    case ready
    case failed(String)
  }

  /// The compiled lists, as of one moment. It never changes after it is made, so a tab holding
  /// one holds a consistent set. `generation` moves with every change to the set.
  public struct Published {
    public let generation: Int
    public let lists: [WKContentRuleList]
  }

  /// A handle on a wait for readiness. Cancelling it ends the wait with no call to its callback.
  @MainActor
  public final class Wait {
    fileprivate var cancelAction: (@MainActor () -> Void)?

    public func cancel() {
      cancelAction?()
      cancelAction = nil
    }
  }

  static let logger = Logger(subsystem: "dev.uniterm.app", category: "content-blocking")

  public private(set) var rows: [Row] = []
  public private(set) var published = Published(generation: 0, lists: [])

  /// A line for the manager when the catalog file did not load as written: it came from a newer
  /// build, or it could not be read and was set aside.
  public private(set) var notice: String?

  /// How many entries this build cannot read. They stay in the file unchanged.
  public private(set) var unreadableCount = 0

  /// True while the catalog file came from a newer build. The catalog changes nothing then, so the
  /// newer build finds its data as it left it.
  public private(set) var isReadOnly = false

  /// Set when the catalog file exists and could not be read at all. A load then fails readiness,
  /// since the user's lists are configured and none of them is active.
  var loadFailed = false

  var document = ContentBlockingCatalogDocument()
  var lists: [UUID: WKContentRuleList] = [:]
  var statuses: [UUID: Status] = [:]
  var settled: Bool
  private var started = false

  let storage: ContentBlockingStorage?
  let builtIn: BuiltIn?
  let store: WKContentRuleListStore
  private let ownedFolder: URL?
  let now: @Sendable () -> Date

  /// How filter text becomes rules. Nil in a catalog that cannot take filter text.
  let converter: (any ContentBlockingConverting)?

  /// What each conversion left out, by the name of its report file.
  var reports: [String: ConversionSummary] = [:]

  /// The pass that converts saved lists again after a converter revision.
  var reconversion: Task<Void, Never>?

  /// How a subscription is fetched. Nil in a catalog that cannot subscribe.
  let fetcher: (any ContentBlockingFetching)?
  let urlPolicy: SubscriptionURLPolicy
  let scheduler: BrowserWaitScheduler
  let subscribeToWake: WakeSubscriber?
  let fetchDeadline: Double

  /// The subscriptions whose check runs now.
  var checking: Set<UUID> = []

  /// The check or conversion that runs for each source, from its fetch to its publication. A
  /// removal cancels it, so the converter and the fetch stop with it.
  var operations: [UUID: Task<Void, Never>] = [:]

  /// The one armed timer, and whether the loop that runs due checks is going.
  var cancelTimer: (@MainActor () -> Void)?
  var runningChecks = false
  var idleWaiters: [CheckedContinuation<Void, Never>] = []
  var cancelWake: (@MainActor () -> Void)?

  /// Compiled lists a replacement left behind. Each is removed once nothing holds the list.
  var retired: [Retired] = []

  struct Retired {
    let identifier: String
    weak var list: WKContentRuleList?
  }

  private var observers: [UUID: @MainActor () -> Void] = [:]
  private var waiters: [UUID: @MainActor (Readiness) -> Void] = [:]

  /// A catalog that keeps nothing on disk beyond a scratch folder for WebKit's compiled lists,
  /// which goes away with the catalog. With no built-in list it starts settled and empty. With one
  /// it is not settled until `start` has prepared the list.
  public init(
    builtIn: BuiltIn? = nil, now: @escaping @Sendable () -> Date = { Date() },
    fetcher: (any ContentBlockingFetching)? = nil,
    converter: (any ContentBlockingConverting)? = nil,
    urlPolicy: SubscriptionURLPolicy = .httpsOnly,
    scheduler: @escaping BrowserWaitScheduler = BrowserServices.realWaitScheduler,
    subscribeToWake: WakeSubscriber? = nil,
    fetchDeadline: Double = ContentBlockingBounds.fetchSeconds
  ) {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-rules-\(UUID().uuidString)", directoryHint: .isDirectory)

    self.storage = nil
    self.builtIn = builtIn
    self.store = Self.makeStore(at: folder)
    self.ownedFolder = folder
    self.settled = builtIn == nil
    self.now = now
    self.fetcher = fetcher
    self.converter = converter
    self.urlPolicy = urlPolicy
    self.scheduler = scheduler
    self.subscribeToWake = subscribeToWake
    self.fetchDeadline = fetchDeadline

    startWithBuiltIn()
  }

  /// A catalog kept in `directory`. It reads the folder when `start` runs, and it is not settled
  /// until the read and every list's preparation end.
  public init(
    directory: URL, builtIn: BuiltIn? = nil, now: @escaping @Sendable () -> Date = { Date() },
    fetcher: (any ContentBlockingFetching)? = nil,
    converter: (any ContentBlockingConverting)? = nil,
    urlPolicy: SubscriptionURLPolicy = .httpsOnly,
    scheduler: @escaping BrowserWaitScheduler = BrowserServices.realWaitScheduler,
    subscribeToWake: WakeSubscriber? = nil,
    fetchDeadline: Double = ContentBlockingBounds.fetchSeconds
  ) {
    let storage = ContentBlockingStorage(directory: directory)

    self.storage = storage
    self.builtIn = builtIn
    self.store = Self.makeStore(at: storage.compiledFolder)
    self.ownedFolder = nil
    self.settled = false
    self.now = now
    self.fetcher = fetcher
    self.converter = converter
    self.urlPolicy = urlPolicy
    self.scheduler = scheduler
    self.subscribeToWake = subscribeToWake
    self.fetchDeadline = fetchDeadline

    startWithBuiltIn()
  }

  private func startWithBuiltIn() {
    guard let builtIn else { return }

    statuses[builtIn.source.id] = .compiling
    rebuildRows()
  }

  /// The built-in list and the user's, in the order a tab reads them.
  var allSources: [ContentBlockingSource] {
    (builtIn.map { [$0.source] } ?? []) + document.sources
  }

  /// What the built-in list takes from the bounds.
  var reserve: ContentBlockingCatalogDocument.Reserve {
    guard let builtIn else { return .none }

    return .init(items: 1, bytes: builtIn.source.byteCount)
  }

  deinit {
    if let ownedFolder { try? FileManager.default.removeItem(at: ownedFolder) }
  }

  private static func makeStore(at folder: URL) -> WKContentRuleListStore {
    try? FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

    // The initializer returns nil for a URL WebKit refuses. A folder under the temporary directory
    // or the app's own support folder is not one, so a nil here is a broken machine.
    return WKContentRuleListStore(url: folder) ?? .default()
  }

  // MARK: Reading

  /// Reads the catalog folder and prepares every list in it. Calling it again does nothing. A
  /// catalog with no folder and no built-in list has nothing to do.
  public func start() {
    guard storage != nil || builtIn != nil, !started else { return }

    started = true

    Task { @MainActor in await load() }
  }

  private func load() async {
    defer { finishPreparing() }

    if let builtIn { await prepare(builtIn.source) }

    guard let storage else { return }

    let data: Data?

    do {
      data = try await storage.readCatalog()
    } catch {
      notice =
        "The saved list catalog could not be read, so no list is active: "
        + (ContentBlockingError(error).errorDescription ?? "unknown error")
      isReadOnly = true
      loadFailed = true

      return
    }

    if let data {
      let outcome = await Task.detached(priority: .userInitiated) {
        ContentBlockingCatalogDocument.parse(data)
      }.value

      switch outcome {
      case .document(let found):
        document = found

      case .newer(let version):
        isReadOnly = true
        notice =
          "The saved lists were written by a newer uniterm, with catalog version \(version). "
          + "This version shows none of them and leaves them as they are."

      case .unreadable:
        await storage.setCatalogAside(at: Int(now().timeIntervalSince1970))
        notice =
          "The saved list catalog could not be read, so it was set aside and the catalog starts empty."
      }
    }

    clampRetries()

    unreadableCount = document.unreadableCount

    for source in document.sources { statuses[source.id] = .compiling }

    rebuildRows()

    for source in document.sources { await prepare(source) }

    await dropStaleBuiltInLists()
    await recoverSubscriptions()
  }

  /// Removes the compiled copies of the built-in list that carry an older hash. A shipped list
  /// that changes leaves its earlier compiled copy behind, and nothing else would ever remove
  /// it. A catalog that a newer build wrote leaves them, since that build may still use one.
  private func dropStaleBuiltInLists() async {
    guard let builtIn, !isReadOnly, statuses[builtIn.source.id] == .ready else { return }

    let prefix = builtIn.source.id.uuidString.lowercased() + "-"
    let current = builtIn.source.compiledIdentifier

    for identifier in await store.availableIdentifiers() ?? []
    where identifier.hasPrefix(prefix) && identifier != current {
      try? await store.removeContentRuleList(forIdentifier: identifier)
    }
  }

  /// Brings one list to a compiled state. It finds the list compiled earlier, or compiles the
  /// saved source again.
  func prepare(_ source: ContentBlockingSource) async {
    statuses[source.id] = .compiling
    rebuildRows()

    if let found = try? await store.contentRuleList(forIdentifier: source.compiledIdentifier) {
      lists[source.id] = found
      statuses[source.id] = .ready
      publish()

      return
    }

    do {
      let data: Data

      if let builtIn, builtIn.source.id == source.id {
        data = try await Self.read(builtIn)
      } else {
        guard let storage else { throw ContentBlockingError.storeUnavailable }

        data = try await storage.readSource(source)
      }

      let validated = try await Self.validated(data)

      guard validated.hash == source.hash else {
        throw ContentBlockingError.unreadable("the saved copy of \(source.name) changed on disk")
      }

      lists[source.id] = try await compile(validated, as: source.compiledIdentifier)
      statuses[source.id] = .ready
    } catch {
      Self.logger.error(
        "list \(source.name, privacy: .public) is not active: \(String(describing: error))")

      lists[source.id] = nil
      statuses[source.id] = .failed(Self.message(for: error))
    }

    publish()
  }

  private func finishPreparing() {
    settled = true
    rebuildRows()
    resolveWaiters()
    scheduleChecks()
    startReconversion()
  }

  // MARK: Readiness

  /// Whether every list is prepared, and how that went. Nil while the catalog still reads or
  /// compiles.
  public var readiness: Readiness? {
    guard settled else { return nil }

    if loadFailed { return .failed("The saved list catalog could not be read.") }

    let failed = rows.compactMap { row -> String? in
      if case .failed = row.status { return row.source.name }

      return nil
    }

    switch failed.count {
    case 0:
      return .ready

    case 1:
      return .failed("The list \"\(failed[0])\" could not be prepared.")

    default:
      let names = failed.prefix(3).joined(separator: ", ")
      let more = failed.count > 3 ? ", and \(failed.count - 3) more" : ""

      return .failed("These lists could not be prepared: \(names)\(more).")
    }
  }

  /// Calls `resolve` once, when the catalog is settled. It calls it at once when it already is.
  /// Cancelling the returned wait ends it with no call. A tab that closes, or starts another
  /// load, cancels its wait, so a stale answer never starts a request.
  @discardableResult
  public func whenSettled(_ resolve: @escaping @MainActor (Readiness) -> Void) -> Wait {
    let wait = Wait()

    if let readiness {
      resolve(readiness)
      return wait
    }

    let id = UUID()

    waiters[id] = resolve
    wait.cancelAction = { [weak self] in self?.waiters[id] = nil }

    return wait
  }

  private func resolveWaiters() {
    guard let readiness else { return }

    let pending = waiters

    waiters = [:]

    for resolve in pending.values { resolve(readiness) }
  }

  /// Tries again what failed. A tab calls it when a load meets a failure, so the user's retry of the
  /// page is the retry of the catalog. A catalog file that could not be read is read again. Lists
  /// that failed to prepare are prepared again.
  public func retryFailed() {
    guard settled else { return }

    if loadFailed {
      loadFailed = false
      isReadOnly = false
      notice = nil
      settled = false

      Task { @MainActor in await load() }

      return
    }

    let failed = allSources.filter {
      if case .failed = statuses[$0.id] { return true }

      return false
    }

    guard !failed.isEmpty else { return }

    settled = false
    rebuildRows()

    Task { @MainActor in
      for source in failed { await prepare(source) }

      await dropStaleBuiltInLists()
      finishPreparing()
    }
  }

  /// Returns once the catalog has read its files and prepared its lists. A catalog nothing has
  /// started starts here, so a change never waits for a read that no one began. A change made
  /// before this point could be dropped when the read replaces the catalog in memory.
  func awaitSettled() async {
    start()

    guard !settled else { return }

    await withCheckedContinuation { continuation in
      whenSettled { _ in continuation.resume() }
    }
  }

  // MARK: Changing

  /// Admits a list the user chose, in WebKit's JSON or as filter text. It validates the bytes off
  /// the main thread, converts filter text in the list converter, compiles the list, and only then
  /// saves it and publishes the new set. A list that fails at any step changes nothing.
  @discardableResult
  public func importList(
    _ data: Data, name: String
  ) async throws(ContentBlockingError) -> ContentBlockingSource {
    await awaitSettled()

    guard !isReadOnly else { throw .storedByNewerBuild }

    try document.checkRoom(adding: data.count, reserve: reserve)

    let seconds = Int(now().timeIntervalSince1970)
    let admitted = try await admit(data, forSubscription: false, attempt: seconds)
    let validated = admitted.validated

    let source = ContentBlockingSource(
      id: UUID(), name: name, hash: validated.hash, byteCount: validated.byteCount,
      ruleCount: validated.ruleCount, added: seconds, conversion: admitted.conversion)

    let list = try await compile(validated, as: source.compiledIdentifier)

    do {
      if let storage {
        try await storage.apply(
          .add(
            source, data: admitted.json, companions: admitted.companions(for: source),
            reserve: reserve))
      } else {
        try document.checkRoom(adding: admitted.totalBytes, reserve: reserve)
      }
    } catch {
      await discardCompiled(source)
      throw ContentBlockingError(error)
    }

    document.items.append(.source(source))
    lists[source.id] = list
    statuses[source.id] = .ready
    remember(admitted, for: source)

    publish()

    return source
  }

  /// Removes a source, its saved copy, and its compiled list. A list in use by a page that already
  /// loaded keeps working there. Every page that loads afterward leaves it out.
  public func remove(_ id: UUID) async throws(ContentBlockingError) {
    guard id != builtIn?.source.id else { throw .builtInList }

    await awaitSettled()

    guard !isReadOnly else { throw .storedByNewerBuild }

    guard let source = document.sources.first(where: { $0.id == id }) else { return }

    operations[id]?.cancel()

    try await storage?.apply(.remove(id))

    document.items.removeAll {
      if case .source(let held) = $0 { return held.id == id }

      return false
    }

    lists[id] = nil
    statuses[id] = nil

    publish()
    scheduleChecks()

    await storage?.removeFiles(of: source)
    await discardCompiled(source)
    await cleanUp()
  }

  func discardCompiled(_ source: ContentBlockingSource) async {
    try? await store.removeContentRuleList(forIdentifier: source.compiledIdentifier)
  }

  // MARK: Compiling

  nonisolated private static func read(
    _ builtIn: BuiltIn
  ) async throws(ContentBlockingError) -> Data {
    let result = await Task.detached(priority: .userInitiated) {
      () -> Result<Data, ContentBlockingError> in
      do { return .success(try builtIn.read()) } catch {
        return .failure(ContentBlockingError(error))
      }
    }.value

    return try result.get()
  }

  nonisolated static func validated(
    _ data: Data
  ) async throws(ContentBlockingError) -> ValidatedRuleList {
    let result = await Task.detached(priority: .userInitiated) {
      () -> Result<ValidatedRuleList, ContentBlockingError> in
      do { return .success(try ContentBlockingRules.validate(data)) } catch {
        return .failure(ContentBlockingError(error))
      }
    }.value

    return try result.get()
  }

  func compile(
    _ validated: ValidatedRuleList, as identifier: String
  ) async throws(ContentBlockingError) -> WKContentRuleList {
    do {
      guard
        let list = try await store.compileContentRuleList(
          forIdentifier: identifier, encodedContentRuleList: validated.text)
      else { throw ContentBlockingError.compileFailed("WebKit returned no list") }

      return list
    } catch let error as ContentBlockingError {
      throw error
    } catch {
      throw .compileFailed(Self.reason(of: error))
    }
  }

  static func reason(of error: any Error) -> String {
    let nsError = error as NSError

    return (nsError.userInfo[NSLocalizedFailureReasonErrorKey] as? String)
      ?? (nsError.userInfo[NSDebugDescriptionErrorKey] as? String)
      ?? nsError.localizedDescription
  }

  static func message(for error: any Error) -> String {
    (error as? ContentBlockingError)?.errorDescription ?? String(describing: error)
  }

  // MARK: Publishing

  func publish() {
    published = Published(
      generation: published.generation + 1,
      lists: allSources.compactMap { lists[$0.id] })

    rebuildRows()
  }

  func rebuildRows() {
    unreadableCount = document.unreadableCount

    rows = allSources.map {
      Row(
        source: $0, status: statuses[$0.id] ?? .compiling,
        isBuiltIn: $0.id == builtIn?.source.id, isChecking: checking.contains($0.id))
    }

    for handler in observers.values { handler() }
  }

  /// Calls `handler` after every change to the rows or the published set. The returned token's
  /// `cancel` stops it.
  public func observe(_ handler: @escaping @MainActor () -> Void) -> Wait {
    let id = UUID()
    let token = Wait()

    observers[id] = handler
    token.cancelAction = { [weak self] in self?.observers[id] = nil }

    return token
  }
}
