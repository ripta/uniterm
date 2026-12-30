/// One applet's share of a close or a quit, or the part of it that a close of some tabs acts on.
@MainActor
public struct UnsavedParty {
  public var id: ObjectIdentifier
  public var unsaved: () -> [AppletUnsavedWork]
  public var saving: () -> [AppletUnsavedWork]
  public var untilSavesEnd: () async -> Void
  public var stopSaves: (Set<AppletTabID>) -> Void
  public var save: ([AppletUnsavedWork]) async -> Bool

  /// Told true before the settlement's first question, and false once the settlement ends. It
  /// covers everything the party acts on. See `Applet.setSettlingUnsavedWork`.
  public var settling: (Bool) -> Void

  public init(
    id: ObjectIdentifier, unsaved: @escaping () -> [AppletUnsavedWork],
    saving: @escaping () -> [AppletUnsavedWork], untilSavesEnd: @escaping () async -> Void,
    stopSaves: @escaping (Set<AppletTabID>) -> Void,
    save: @escaping ([AppletUnsavedWork]) async -> Bool,
    settling: @escaping (Bool) -> Void = { _ in }
  ) {
    self.id = id
    self.unsaved = unsaved
    self.saving = saving
    self.untilSavesEnd = untilSavesEnd
    self.stopSaves = stopSaves
    self.save = save
    self.settling = settling
  }

  /// The whole of an applet.
  public init(_ applet: any Applet) {
    self.init(
      id: ObjectIdentifier(applet), unsaved: { applet.unsavedWork },
      saving: { applet.savesUnderWay }, untilSavesEnd: { await applet.untilSavesEnd() },
      stopSaves: { applet.stopSavesUnderWay(of: $0) }, save: { await applet.saveUnsavedWork($0) },
      settling: { applet.setSettlingUnsavedWork($0) })
  }
}

/// Settles the saves and the unsaved work a close or a quit would lose. It waits for the saves under
/// way, then asks about what is still unsaved, until nothing is left that the user did not let go.
///
/// The user lets work go by name: with Don't Save, or by stopping its save. A named file whose save
/// has not begun is then never started. A save no wait named is never stopped. An edit made after
/// the user let a tab go is asked about again, as is one on a tab no question named.
///
/// Every party is settling from the first question until the run ends, and is told so, whether or
/// not it holds unsaved work yet. A program's edits to what a party acts on are refused meanwhile,
/// so a program cannot bring the question back by editing, in a listed tab or in a clean one. A
/// party that appears during the run is told at the next question.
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

    /// The listed files whose save has started.
    var begun: Set<File> = []

    /// The listed files whose save has returned. One still unsaved is not being saved.
    var finished: Set<File> = []

    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Returns after the next file's save returns, or at once when all have.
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

  /// The task a Save answer's saves last ran in, which a test waits out.
  private(set) var saveTask: Task<Void, Never>?

  private var letGo: Set<Entry> = []

  /// The parties told they are settling, which the end of the run takes back.
  private var settling: [UnsavedParty] = []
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
    defer { endSettling() }

    while !lifetime.hasEnded {
      if !saving.isEmpty {
        guard await waitForSaves() else { return false }

        continue
      }

      let holding = parties().map { party in
        (party, party.unsaved().filter { !letGo.contains(Entry(party, $0)) })
      }.filter { !$0.1.isEmpty }

      guard !holding.isEmpty else { return true }

      beginSettling()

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

  /// Tells every party not yet told that it is settling.
  private func beginSettling() {
    let told = Set(settling.map(\.id))

    for party in parties() where !told.contains(party.id) {
      party.settling(true)
      settling.append(party)
    }
  }

  private func endSettling() {
    for party in settling { party.settling(false) }

    settling = []
  }

  /// Shows one wait over the files `files` gives, and acts on the user's choice. A stop reaches the
  /// named files and no other. False when the user cancelled.
  ///
  /// `waiting` gives the entries a Save answer has not started to save.
  private func wait(
    for files: @escaping () -> [Listed], waiting: @escaping () -> [Listed] = { [] },
    isOver: @escaping @MainActor () -> Bool, untilOver: @escaping @MainActor () async -> Void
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
      if waitDetail() == detail { stopSaves(of: named, waiting: waiting()) }

      return true

    case .cancel:
      return false
    }
  }

  /// Stops the named files: a save under way is stopped, and one that has not begun is never
  /// started. Both are let go, and named where the lost edits are.
  private func stopSaves(of named: Set<File>, waiting: [Listed]) {
    for party in parties() {
      let running = party.saving().filter { named.contains(File(party, $0)) }
      let runningTabs = Set(running.map(\.tab))
      let unbegun = waiting.filter {
        $0.party.id == party.id && named.contains(File($0.party, $0.work))
          && !runningTabs.contains($0.work.tab)
      }.map(\.work)
      let dropped = running + unbegun

      guard !dropped.isEmpty else { continue }

      letGo.formUnion(dropped.map { Entry(party, $0) })
      stopped += dropped.map(\.label)
      stops += 1

      if !running.isEmpty { party.stopSaves(runningTabs) }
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
  /// Each entry is saved on its own, so a choice made at the wait reaches the ones not yet begun. A
  /// cancel leaves the save already running alone, and starts no save that has not begun.
  private func save(_ holding: [(UnsavedParty, [AppletUnsavedWork])]) async -> Bool {
    let progress = Progress()
    let listed: [Listed] = holding.flatMap { party, works in works.map { (party, $0) } }
    let stopsBefore = stops

    // A save that needs no time has ended when this returns, so it shows no wait.
    let task = Task.immediate { [self] in
      for (party, work) in listed {
        if Task.isCancelled { break }

        // A stop at an earlier wait let this one go before it began.
        if letGo.contains(Entry(party, work)) { continue }

        let file = File(party, work)
        let stopsAtStart = stops

        progress.begun.insert(file)

        let saved = await party.save([work])

        progress.finished.insert(file)
        progress.advance()

        if saved { continue }

        progress.saved = false

        // A stopped entry does not keep the later ones from being saved. A failed one does.
        if stops == stopsAtStart { break }
      }

      progress.done = true
      progress.advance()
    }

    saveTask = task

    // The files still to be saved: the listed ones whose save has not returned, and any other save
    // under way. A file the user let go or one whose save failed is not among them.
    let files = { [self] () -> [Listed] in
      var files = listed.filter { party, work in
        !progress.finished.contains(File(party, work)) && !letGo.contains(Entry(party, work))
          && party.unsaved().contains { $0.tab == work.tab }
      }

      let pending = Set(files.map { File($0.party, $0.work) })

      files += saving.filter { !pending.contains(File($0.party, $0.work)) }

      return files
    }

    let waiting = { () -> [Listed] in
      listed.filter { !progress.begun.contains(File($0.party, $0.work)) }
    }

    while !progress.done {
      guard !files().isEmpty else {
        await progress.next()
        continue
      }

      let going = await wait(
        for: files, waiting: waiting, isOver: { progress.done },
        untilOver: { await progress.next() })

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
