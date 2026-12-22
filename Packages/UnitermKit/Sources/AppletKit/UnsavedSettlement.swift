/// One applet's share of a close or a quit, or the part of it that a close of some tabs acts on.
@MainActor
public struct UnsavedParty {
  public var id: ObjectIdentifier
  public var unsaved: () -> [AppletUnsavedWork]
  public var saving: () -> [AppletUnsavedWork]
  public var untilSavesEnd: () async -> Void
  public var stopSaves: (Set<AppletTabID>) -> Void
  public var save: ([AppletUnsavedWork]) async -> Bool

  public init(
    id: ObjectIdentifier, unsaved: @escaping () -> [AppletUnsavedWork],
    saving: @escaping () -> [AppletUnsavedWork], untilSavesEnd: @escaping () async -> Void,
    stopSaves: @escaping (Set<AppletTabID>) -> Void,
    save: @escaping ([AppletUnsavedWork]) async -> Bool
  ) {
    self.id = id
    self.unsaved = unsaved
    self.saving = saving
    self.untilSavesEnd = untilSavesEnd
    self.stopSaves = stopSaves
    self.save = save
  }

  /// The whole of an applet.
  public init(_ applet: any Applet) {
    self.init(
      id: ObjectIdentifier(applet), unsaved: { applet.unsavedWork },
      saving: { applet.savesUnderWay }, untilSavesEnd: { await applet.untilSavesEnd() },
      stopSaves: { applet.stopSavesUnderWay(of: $0) }, save: { await applet.saveUnsavedWork($0) })
  }
}

/// Settles the saves and the unsaved work a close or a quit would lose. It waits for the saves under
/// way, then asks about what is still unsaved, until nothing is left that the user did not let go.
///
/// The user lets work go by name: with Don't Save, or by stopping its save. A save no wait named is
/// never stopped. An edit made after the user let a tab go is asked about again, as is one on a tab
/// no question named.
@MainActor
public final class UnsavedSettlement {
  private struct Entry: Hashable {
    let party: ObjectIdentifier
    let tab: AppletTabID
    let edit: Int

    init(_ party: UnsavedParty, _ work: AppletUnsavedWork) {
      self.party = party.id
      tab = work.tab
      edit = work.edit
    }
  }

  /// A file a wait names.
  private struct File: Hashable {
    let party: ObjectIdentifier
    let tab: AppletTabID

    init(_ party: UnsavedParty, _ work: AppletUnsavedWork) {
      self.party = party.id
      tab = work.tab
    }
  }

  private typealias Listed = (party: UnsavedParty, work: AppletUnsavedWork)

  /// Saves made while a question's Save answer runs.
  private final class Progress {
    var saved = true
    var done = false

    /// The parties whose save has returned. What they still hold unsaved is not being saved.
    var finished: Set<ObjectIdentifier> = []

    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Returns after the next party's save returns, or at once when all have.
    @MainActor func next() async {
      guard !done else { return }

      await withCheckedContinuation { waiters.append($0) }
    }

    @MainActor func advance() {
      let waiting = waiters

      waiters = []

      for waiter in waiting { waiter.resume() }
    }
  }

  private let parties: () -> [UnsavedParty]
  private let waitDetail: () -> String
  private let stopTitle: String
  private let lifetime: LinkLifetime
  private let awaitSaves: (AppletSaveWait, LinkLifetime) async -> AppletSaveWaitAnswer

  /// Asks about the entries. The second argument names the files whose saves the user stopped.
  private let ask: ([AppletUnsavedWork], [String]) async -> AppletUnsavedAnswer

  private var letGo: Set<Entry> = []
  private var stopped: [String] = []
  private var stops = 0

  /// True when the next wait takes the place of one the user saw.
  private var replacesShownWait = false

  /// `waitDetail` is read for each wait, and again when the user picks Stop Saving, since what a
  /// stop costs can change while the wait is up.
  public init(
    parties: @escaping () -> [UnsavedParty], waitDetail: @escaping () -> String, stopTitle: String,
    lifetime: LinkLifetime,
    awaitSaves: @escaping (AppletSaveWait, LinkLifetime) async -> AppletSaveWaitAnswer,
    ask: @escaping ([AppletUnsavedWork], [String]) async -> AppletUnsavedAnswer
  ) {
    self.parties = parties
    self.waitDetail = waitDetail
    self.stopTitle = stopTitle
    self.lifetime = lifetime
    self.awaitSaves = awaitSaves
    self.ask = ask
  }

  /// True when the close may go ahead. It can run again after another question, and it remembers
  /// what the user let go.
  public func run() async -> Bool {
    while !lifetime.hasEnded {
      if !saving.isEmpty {
        guard await waitForSaves() else { return false }

        continue
      }

      let holding = parties().map { party in
        (party, party.unsaved().filter { !letGo.contains(Entry(party, $0)) })
      }.filter { !$0.1.isEmpty }

      guard !holding.isEmpty else { return true }

      switch await ask(holding.flatMap(\.1), stopped) {
      case .cancel:
        return false

      case .discard:
        for (party, listed) in holding {
          letGo.formUnion(listed.map { Entry(party, $0) })
        }

      case .save:
        guard await save(holding) else { return false }
      }
    }

    return false
  }

  private var saving: [Listed] {
    parties().flatMap { party in party.saving().map { (party, $0) } }
  }

  /// Shows one wait over the files `files` gives, and acts on the user's choice. A stop reaches the
  /// saves of the named files and no other. False when the user cancelled.
  private func wait(
    for files: @escaping () -> [Listed], isOver: @escaping @MainActor () -> Bool,
    untilOver: @escaping @MainActor () async -> Void
  ) async -> Bool {
    let shown = files()
    let named = Set(shown.map { File($0.party, $0.work) })
    let detail = waitDetail()

    var wait = AppletSaveWait(
      labels: shown.map(\.work.label), detail: detail, stopTitle: stopTitle, isOver: isOver,
      untilOver: untilOver)

    wait.isStale = { [self] in
      let current = Set(files().map { File($0.party, $0.work) })

      return (!current.isEmpty && current != named) || waitDetail() != detail
    }
    wait.replacesShownWait = replacesShownWait
    replacesShownWait = false

    switch await awaitSaves(wait, lifetime) {
    case .ended:
      return true

    case .changed(let seen):
      replacesShownWait = seen
      return true

    case .stop:
      replacesShownWait = true

      // What the user read about the stop is no longer true, so they are asked again.
      if waitDetail() == detail { stopSaves(of: named) }

      return true

    case .cancel:
      return false
    }
  }

  private func stopSaves(of named: Set<File>) {
    for party in parties() {
      let running = party.saving().filter { named.contains(File(party, $0)) }

      guard !running.isEmpty else { continue }

      letGo.formUnion(running.map { Entry(party, $0) })
      stopped += running.map(\.label)
      stops += 1
      party.stopSaves(Set(running.map(\.tab)))
    }
  }

  /// Waits for the saves already under way. False when the user cancelled.
  private func waitForSaves() async -> Bool {
    await wait(
      for: { [self] in saving }, isOver: { [self] in saving.isEmpty },
      untilOver: { [self] in
        for party in parties() where !party.saving().isEmpty { await party.untilSavesEnd() }
      })
  }

  /// Saves what a question listed, with the same wait and the same two choices while it runs. False
  /// when the close should not go on: the user cancelled, or a save failed.
  ///
  /// A cancel leaves the save already running alone, and starts no save that has not begun.
  private func save(_ holding: [(UnsavedParty, [AppletUnsavedWork])]) async -> Bool {
    let progress = Progress()
    let stopsBefore = stops

    // A save that needs no time has ended when this returns, so it shows no wait.
    let task = Task.immediate { [self] in
      for (party, listed) in holding {
        if Task.isCancelled { break }

        let saved = await party.save(listed)

        progress.finished.insert(party.id)
        progress.advance()

        if saved { continue }

        progress.saved = false

        // A stopped entry does not keep the later ones from being saved. A failed one does.
        if stops == stopsBefore { break }
      }

      progress.done = true
      progress.advance()
    }

    // The files still being saved: the listed ones whose save has not returned, and any other save
    // under way. A file the user let go or one whose save failed is not among them.
    let files = { [self] () -> [Listed] in
      var files: [Listed] = holding.flatMap { party, listed -> [Listed] in
        guard !progress.finished.contains(party.id) else { return [] }

        let unsaved = Set(party.unsaved().map(\.tab))

        return listed.filter { unsaved.contains($0.tab) && !letGo.contains(Entry(party, $0)) }
          .map { (party, $0) }
      }

      let pending = Set(files.map { File($0.party, $0.work) })

      files += saving.filter { !pending.contains(File($0.party, $0.work)) }

      return files
    }

    while !progress.done {
      guard !files().isEmpty else {
        await progress.next()
        continue
      }

      let going = await wait(
        for: files, isOver: { progress.done }, untilOver: { await progress.next() })

      guard going else {
        task.cancel()
        return false
      }
    }

    if progress.saved { return true }
    if stops == stopsBefore { return false }

    // After a stop, an entry that failed all the same still keeps the close from going on.
    return !holding.contains { party, listed in
      let left = Set(party.unsaved().map { Entry(party, $0) })
      let asked = Set(listed.map { Entry(party, $0) })

      return !asked.isDisjoint(with: left.subtracting(letGo))
    }
  }
}
