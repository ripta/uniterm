import BrowserModel
import Foundation
import ListWire
import WebKit

/// Subscriptions: lists the catalog fetches from a web address and refreshes on a schedule.
///
/// A refresh never touches a tab. It publishes a new set, and a tab reads it when it next loads. A
/// fetch runs off the main thread, the file work runs in the storage actor, and the main thread
/// does only what WebKit requires of it, as for an import.
///
/// The accepted version, its validators, its compiled name, and its attempt record live in one
/// catalog entry, so one atomic write publishes a replacement. The sequence for an update is:
/// record the attempt, fetch, validate, compile under a new name, then write the catalog with the
/// new entry. A crash before the write leaves the accepted version and a compiled copy nothing
/// names. A crash after it leaves the new version and the old files. The next launch removes what
/// the catalog does not name.
extension ContentBlockingCatalog {
  // MARK: Adding

  /// Fetches the list at `text` and keeps it as a subscription. The list is validated and compiled
  /// before anything is saved, so a fetch or a compile that fails adds no row and no file.
  @discardableResult
  public func subscribe(_ text: String) async throws(ContentBlockingError) -> ContentBlockingSource
  {
    await awaitSettled()

    guard !isReadOnly else { throw .storedByNewerBuild }

    guard let fetcher else { throw .subscriptionsUnavailable }

    let url = try urlPolicy.admit(text)

    guard !document.sources.contains(where: { $0.subscription?.url == url.absoluteString }) else {
      throw .duplicateSubscription
    }

    try document.checkRoom(adding: 0, reserve: reserve)

    let request = SubscriptionRequest(
      url: url, etag: nil, modified: nil, maxBytes: ContentBlockingBounds.maxListBytes)

    let response: SubscriptionResponse

    switch await fetch(request, with: fetcher) {
    case .success(let found): response = found
    case .failure(let failure): throw .fetchFailed(failure.message)
    }

    let data: Data
    let validators: SubscriptionValidators

    switch SubscriptionOutcome.classify(response, to: request, now: now()) {
    case .content(let body, let named):
      data = body
      validators = named

    case .unchanged:
      throw .fetchFailed("The server answered not modified to a first request.")

    case .failed(let message, _):
      throw .fetchFailed(message)
    }

    try document.checkRoom(adding: data.count, reserve: reserve)

    let moment = now()
    let seconds = Int(moment.timeIntervalSince1970)
    let admitted = try await admit(data, forSubscription: true, attempt: seconds)
    let validated = admitted.validated

    let source = ContentBlockingSource(
      id: UUID(), name: Self.name(for: url), hash: validated.hash, byteCount: validated.byteCount,
      ruleCount: validated.ruleCount, added: seconds,
      subscription: ContentBlockingSubscription(
        url: url.absoluteString, etag: validators.etag, modified: validators.modified,
        updated: seconds, checked: seconds, failures: 0,
        retry: Int(SubscriptionBackoff.nextDaily(now: moment).timeIntervalSince1970)),
      conversion: admitted.conversion)

    let list = try await compile(validated, as: source.compiledIdentifier)

    var applied = ContentBlockingStorage.Applied.applied

    do {
      if let storage {
        applied = try await storage.apply(
          .subscribe(
            source, data: admitted.json, companions: admitted.companions(for: source),
            reserve: reserve))
      } else {
        try document.checkRoom(adding: admitted.totalBytes, reserve: reserve)
      }
    } catch {
      await discardCompiled(source)
      throw ContentBlockingError(error)
    }

    guard applied != .duplicate else {
      await discardCompiled(source)
      throw .duplicateSubscription
    }

    document.items.append(.source(source))
    lists[source.id] = list
    statuses[source.id] = .ready
    remember(admitted, for: source)

    publish()
    scheduleChecks()

    return source
  }

  /// A name for a subscription from its address: the host and the path.
  static func name(for url: URL) -> String {
    let path = url.path == "/" ? "" : url.path

    return String(((url.host ?? "list") + path).prefix(ContentBlockingBounds.maxNameLength))
  }

  // MARK: Fetching

  struct FetchFailure: Error {
    let message: String
  }

  /// Runs the fetch off the main thread, under the total deadline from the injected scheduler. A
  /// removal cancels it through `operations`. The response is untrusted bytes, and the caller
  /// decides what it means.
  func fetch(
    _ request: SubscriptionRequest, with fetcher: any ContentBlockingFetching
  ) async -> Result<SubscriptionResponse, FetchFailure> {
    let task = Task { () -> Result<SubscriptionResponse, SubscriptionFetchError> in
      do throws(SubscriptionFetchError) {
        return .success(try await fetcher.fetch(request))
      } catch {
        return .failure(error)
      }
    }

    final class Flag { var timedOut = false }

    let flag = Flag()

    let stop = scheduler(fetchDeadline) {
      flag.timedOut = true
      task.cancel()
    }

    let result = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }

    stop()

    switch result {
    case .success(let response):
      return .success(response)

    case .failure(let error):
      switch error {
      case .cancelled:
        return .failure(
          FetchFailure(
            message: flag.timedOut
              ? "The server did not finish in time." : "The check was cancelled."))

      case .refused(let reason):
        return .failure(FetchFailure(message: reason))

      case .tooLarge:
        let limit = ContentBlockingBounds.maxListBytes / (1024 * 1024)

        return .failure(FetchFailure(message: "The list is larger than \(limit) MiB."))

      case .failed(let reason):
        return .failure(FetchFailure(message: reason))
      }
    }
  }

  // MARK: Checking

  func subscriptionSource(_ id: UUID) -> ContentBlockingSource? {
    document.sources.first { $0.id == id && $0.subscription != nil }
  }

  /// A source whose record the catalog keeps current: a subscription, or one made from filter text.
  func trackedSource(_ id: UUID) -> ContentBlockingSource? {
    document.sources.first { $0.id == id && ($0.subscription != nil || $0.conversion != nil) }
  }

  func replaceInMemory(_ source: ContentBlockingSource) {
    guard
      let index = document.items.firstIndex(where: {
        if case .source(let held) = $0 { return held.id == source.id }

        return false
      })
    else { return }

    document.items[index] = .source(source)
  }

  enum Recorded {
    case written
    case gone
    case notSaved(String)
  }

  /// Writes an attempt's record to disk and to the catalog in memory. A removed subscription
  /// answers `gone`. A disk failure answers its message, and the memory still takes the record so
  /// the backoff holds in this run.
  @discardableResult
  func record(
    _ id: UUID, expecting hash: String, _ note: ContentBlockingStorage.Note
  ) async -> Recorded {
    var problem: String?

    if let storage {
      do {
        guard try await storage.apply(.note(id, expecting: hash, note)) != .gone else {
          return .gone
        }
      } catch {
        problem = ContentBlockingError(error).errorDescription
      }
    }

    guard var source = trackedSource(id) else { return .gone }

    if let subscription = source.subscription {
      source.subscription = note.applied(to: subscription, matches: source.hash == hash)
    }

    source.conversion = note.applied(to: source.conversion, matches: source.hash == hash)

    replaceInMemory(source)
    rebuildRows()

    return problem.map { .notSaved($0) } ?? .written
  }

  func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

  /// Runs `work` as the one operation of a source, so a removal can cancel all of it. The caller's
  /// own cancellation reaches it too. A source holds one operation at a time. With `waiting` false
  /// a second one is refused before it touches the handle, and with it true it waits its turn.
  func tracked(
    _ id: UUID, waiting: Bool = false, _ work: @escaping @MainActor () async -> Void
  ) async {
    while let running = operations[id] {
      guard waiting else { return }

      await running.value
    }

    // The task clears its own entry, so a waiter that wakes on its end finds the entry gone.
    let task = Task { @MainActor in
      await work()
      operations[id] = nil
    }

    operations[id] = task

    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// Checks one subscription. Nothing here waits on a tab, and the rules in force stay in force
  /// until a replacement is published.
  func check(_ id: UUID) async {
    await tracked(id) { [self] in await performCheck(id) }
  }

  private func performCheck(_ id: UUID) async {
    guard let fetcher, !isReadOnly, !checking.contains(id), let start = subscriptionSource(id),
      let subscription = start.subscription
    else { return }

    checking.insert(id)
    rebuildRows()

    defer {
      checking.remove(id)
      rebuildRows()
    }

    let moment = now()
    let failures = min(subscription.failures + 1, ContentBlockingBounds.maxFailures)

    let started = ContentBlockingStorage.Note(
      checked: seconds(moment), failures: failures,
      retry: seconds(
        SubscriptionBackoff.notBefore(now: moment, failures: failures, retryAfter: nil)))

    switch await record(id, expecting: start.hash, started) {
    case .written:
      break

    case .gone:
      return

    case .notSaved(let problem):
      await record(
        id, expecting: start.hash,
        ContentBlockingStorage.Note(
          checked: seconds(moment), failures: failures, retry: started.retry,
          error: .set(Self.bounded("The check was not recorded, so it did not run. \(problem)"))))

      return
    }

    let url: URL

    do {
      url = try urlPolicy.admit(subscription.url)
    } catch {
      await fail(id, hash: start.hash, message: ContentBlockingError(error).errorDescription ?? "")

      return
    }

    let request = SubscriptionRequest(
      url: url, etag: subscription.etag, modified: subscription.modified,
      maxBytes: ContentBlockingBounds.maxListBytes)

    let result = await fetch(request, with: fetcher)

    guard let current = subscriptionSource(id), current.hash == start.hash else { return }

    switch result {
    case .failure(let failure):
      await fail(id, hash: current.hash, message: failure.message)

    case .success(let response):
      switch SubscriptionOutcome.classify(response, to: request, now: now()) {
      case .failed(let message, let retryAfter):
        await fail(id, hash: current.hash, message: message, retryAfter: retryAfter)

      case .unchanged:
        await succeed(id, hash: current.hash, validators: nil)

      case .content(let data, let validators):
        await accept(id, current: current, data: data, validators: validators)
      }
    }
  }

  static func bounded(_ message: String) -> String {
    String(message.prefix(ContentBlockingBounds.maxErrorLength))
  }

  /// Ends an attempt that gave nothing to keep. The accepted version and its validators stay. A
  /// source with no subscription keeps only the conversion problem.
  func fail(
    _ id: UUID, hash: String, message: String, retryAfter: TimeInterval? = nil,
    conversionProblem: Bool = false
  ) async {
    guard let source = trackedSource(id) else { return }

    let moment = now()

    var note: ContentBlockingStorage.Note

    if let subscription = source.subscription {
      note = ContentBlockingStorage.Note(
        checked: subscription.checked, failures: subscription.failures,
        retry: seconds(
          SubscriptionBackoff.notBefore(
            now: moment, failures: subscription.failures, retryAfter: retryAfter)),
        error: .set(Self.bounded(message)))
    } else {
      note = ContentBlockingStorage.Note(checked: nil, failures: 0, retry: nil)
    }

    if conversionProblem {
      note.conversion = .problem(Self.bounded(message), attempted: seconds(moment))
    }

    await record(id, expecting: hash, note)

    Self.logger.error("list \(source.name, privacy: .public) was not updated: \(message)")
  }

  /// Ends an attempt that confirmed the accepted version. A 304 never changes the validators. A
  /// 200 with the accepted bytes takes the validators the server named for them. A confirmation
  /// does not touch the conversion record of rules an older converter made. Their problem and
  /// attempt time stay, so the row keeps saying it and the next launch tries again on schedule.
  func succeed(_ id: UUID, hash: String, validators: SubscriptionValidators?) async {
    let moment = now()

    let converted = subscriptionSource(id)?.conversion.map {
      $0.converter >= Int(ListProtocol.converterVersion)
    }

    let note = ContentBlockingStorage.Note(
      checked: subscriptionSource(id)?.subscription?.checked, failures: 0,
      retry: seconds(SubscriptionBackoff.nextDaily(now: moment)), error: .clear,
      updated: seconds(moment), validators: validators,
      conversion: converted == false ? .keep : .clear(attempted: seconds(moment)))

    await record(id, expecting: hash, note)
  }

  /// Takes a body: checks it, converts it when it is filter text, compiles it under a new name, and
  /// publishes it in one catalog write. Any step that fails ends the attempt with the validators of
  /// the accepted version untouched. For a source made from filter text, the failure is kept in
  /// its record, so the manager says why the update did not take.
  func accept(
    _ id: UUID, current: ContentBlockingSource, data: Data, validators: SubscriptionValidators
  ) async {
    guard let subscription = current.subscription else { return }

    let mentions = current.conversion != nil

    func refuse(_ error: any Error) async {
      let message = ContentBlockingError(error).errorDescription ?? ""

      await fail(id, hash: current.hash, message: message, conversionProblem: mentions)
    }

    let textHash: String?

    if let accepted = current.conversion {
      let hash = await Self.hashed(data)

      if hash == accepted.textHash, accepted.converter >= Int(ListProtocol.converterVersion) {
        await succeed(id, hash: current.hash, validators: validators)

        return
      }

      textHash = hash
    } else {
      textHash = nil
    }

    let admitted: Admitted

    do {
      try document.checkRoom(adding: data.count, reserve: reserve, replacing: true)

      admitted = try await admit(
        data, forSubscription: true, attempt: seconds(now()), textHash: textHash)

      guard (admitted.conversion != nil) == mentions else {
        throw ContentBlockingError.notAFilterList(
          "The address now serves another kind of list than the one subscribed to.")
      }
    } catch {
      await refuse(error)

      return
    }

    let validated = admitted.validated

    if validated.hash == current.hash, admitted.conversion == nil {
      await succeed(id, hash: current.hash, validators: validators)

      return
    }

    let moment = now()

    var next = subscription

    next.etag = validators.etag
    next.modified = validators.modified
    next.updated = seconds(moment)
    next.checked = seconds(moment)
    next.failures = 0
    next.retry = seconds(SubscriptionBackoff.nextDaily(now: moment))
    next.error = nil

    let replacement = current.accepting(
      validated, subscription: next, conversion: admitted.conversion)

    guard await publishReplacement(replacement, replacing: current, admitted: admitted) else {
      return
    }

    await cleanUp()
  }

  /// Compiles and publishes `replacement` for `current`. A replacement with the same rules as the
  /// accepted version compiles nothing and keeps its list. It returns false when the replacement
  /// did not take, after it has recorded why.
  func publishReplacement(
    _ replacement: ContentBlockingSource, replacing current: ContentBlockingSource,
    admitted: Admitted
  ) async -> Bool {
    let id = current.id
    let mentions = current.conversion != nil

    func refuse(_ error: any Error) async {
      let message = ContentBlockingError(error).errorDescription ?? ""

      await fail(id, hash: current.hash, message: message, conversionProblem: mentions)
    }

    let sameRules = replacement.hash == current.hash
    var list: WKContentRuleList?

    if !sameRules {
      do {
        list = try await compile(admitted.validated, as: replacement.compiledIdentifier)
      } catch {
        await refuse(error)

        return false
      }
    }

    do {
      if let storage {
        let applied = try await storage.apply(
          .replace(
            replacement, data: admitted.json, companions: admitted.companions(for: replacement),
            expecting: current.hash, expectingText: current.conversion?.textHash,
            reserve: reserve))

        guard applied == .applied else {
          if !sameRules { await discardCompiled(replacement) }

          return false
        }
      }
    } catch {
      if !sameRules { await discardCompiled(replacement) }

      await refuse(error)

      return false
    }

    guard let held = trackedSource(id), held.hash == current.hash,
      held.conversion?.textHash == current.conversion?.textHash
    else {
      if !sameRules { await discardCompiled(replacement) }

      return false
    }

    if let list {
      retire(lists[id], identifier: held.compiledIdentifier)
      lists[id] = list
      statuses[id] = .ready
    }

    replaceInMemory(replacement)
    remember(admitted, for: replacement)

    if list != nil { publish() } else { rebuildRows() }

    return true
  }

  // MARK: Cleaning up

  func retire(_ list: WKContentRuleList?, identifier: String) {
    guard let list else { return }

    retired.append(Retired(identifier: identifier, list: list))
  }

  /// Removes what the catalog no longer names. A source file nothing names goes. A compiled copy
  /// of a replaced version goes once no page holds its list, so a page that loaded under it keeps
  /// the rules it started with. Anything still held waits for the next pass.
  func cleanUp() async {
    if let storage {
      let names = Set(document.sources.flatMap(\.fileNames))

      _ = try? await storage.sweep(keeping: names)
    }

    var waiting: [Retired] = []

    for entry in retired {
      if entry.list == nil {
        try? await store.removeContentRuleList(forIdentifier: entry.identifier)
      } else {
        waiting.append(entry)
      }
    }

    retired = waiting
  }

  /// What a launch does after it prepared every list: remove the files and compiled copies of
  /// versions the catalog does not name, so a crash between compile and publication, or between
  /// publication and cleanup, leaves nothing behind. A catalog from a newer build is left alone.
  func recoverSubscriptions() async {
    guard !isReadOnly, !loadFailed else { return }

    if let storage {
      let names = Set(document.sources.flatMap(\.fileNames))

      _ = try? await storage.sweep(keeping: names)
    }

    let available = await store.availableIdentifiers() ?? []

    for identifier in document.staleCompiled(among: available, builtIn: builtIn?.source.id) {
      try? await store.removeContentRuleList(forIdentifier: identifier)
    }
  }

  /// Holds a persisted retry time to the longest delay the browser ever writes.
  func clampRetries() {
    let moment = now()
    var changed = false

    for index in document.items.indices {
      guard case .source(var source) = document.items[index], var subscription = source.subscription
      else { continue }

      let clamped = SubscriptionBackoff.clamp(persisted: subscription.retry, now: moment)

      guard clamped != subscription.retry else { continue }

      subscription.retry = clamped
      source.subscription = subscription
      document.items[index] = .source(source)
      changed = true
    }

    if changed { rebuildRows() }
  }

  // MARK: Schedule

  /// Decides what runs next. Every read of a retry time clamps it to the longest delay the browser
  /// writes, so a clock that was wrong when a time was saved cannot park a subscription once the
  /// clock is right. A subscription whose time has come is checked, one at a time. When
  /// none is due, one timer waits for the earliest. It runs from launch with no pane open, and
  /// only while a subscription exists. It never visits a tab.
  func scheduleChecks() {
    cancelTimer?()
    cancelTimer = nil

    guard fetcher != nil, settled, !isReadOnly else { return }

    clampRetries()

    if cancelWake == nil, let subscribeToWake {
      cancelWake = subscribeToWake { [weak self] in self?.scheduleChecks() }
    }

    let held = document.sources.compactMap { $0.subscription }

    guard !held.isEmpty else { return }

    let moment = seconds(now())

    if held.contains(where: { ($0.retry ?? 0) <= moment }) {
      runDueChecks()

      return
    }

    guard let next = held.compactMap(\.retry).min() else { return }

    cancelTimer = scheduler(Double(next - moment)) { [weak self] in
      self?.cancelTimer = nil
      self?.scheduleChecks()
    }
  }

  private func runDueChecks() {
    guard !runningChecks else { return }

    runningChecks = true

    Task { @MainActor [weak self] in
      var tried: Set<UUID> = []

      while let self {
        let moment = seconds(now())

        guard
          let next = document.sources.first(where: {
            guard let subscription = $0.subscription else { return false }

            return !tried.contains($0.id) && (subscription.retry ?? 0) <= moment
          })
        else { break }

        tried.insert(next.id)

        await check(next.id)
      }

      guard let self else { return }

      runningChecks = false

      let waiters = idleWaiters

      idleWaiters = []

      for waiter in waiters { waiter.resume() }

      scheduleChecks()
    }
  }

  /// Returns once no check runs. A test uses it to wait for the loop with no timer.
  func whenChecksIdle() async {
    guard runningChecks else { return }

    await withCheckedContinuation { idleWaiters.append($0) }
  }
}
