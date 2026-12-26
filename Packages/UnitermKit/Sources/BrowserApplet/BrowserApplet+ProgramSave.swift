import AppKit
import AppletKit
import StatusKit

/// A program's save of a pane's tabs, through the user's own Save Tabs As panel.
///
/// The user's pick in the panel authorizes the write, so the command needs pane control alone and
/// saves every tab of the pane, whoever opened it. The reply follows the handle shape: `save-tabs`
/// answers with a handle once the panel shows, `wait-save` reads the outcome, and `discard-save`
/// frees the handle.
///
/// A save ends when its run ends, its grant is revoked, the pane's control moves on, or the pane
/// closes. A panel still up is dismissed and writes nothing. A write already running finishes, and
/// its outcome reaches the user as their own save's does. A waiting `wait-save` fails as ended
/// either way, which never claims the save was undone.
extension BrowserApplet {
  private var saveHandles: TabSaveHandles { services.saveHandles }

  /// Shows the panel for the caller, and answers with the handle once it shows. Every refusal comes
  /// before the panel and spends nothing. The panel spends one questions turn once it shows.
  ///
  /// The folder the panel starts in is looked up first, so the reply waits for it. A save that
  /// could not go ahead then is refused as it would have been at once.
  ///
  /// At most one program's panel is up in a window at a time, and this is where that holds.
  func saveTabs(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    guard let caller = command.caller else {
      throw AppletCommandError(
        .permissionMissing, "the save-tabs command needs a grant to act under")
    }

    try refuseProgramSave(for: caller)

    let budget = command.budget

    guard services.directories != nil else {
      return .immediate(try showProgramPanel(for: caller, in: NSHomeDirectory(), budget: budget))
    }

    let reply = PendingReply()
    let lookup = Task { [weak self, weak reply] in
      guard let start = await self?.tabSaveStart() else { return }

      // A check that was withdrawn has answered its caller already.
      guard !Task.isCancelled, let self, let reply else { return }

      tabSaving.checking = nil

      do throws(AppletCommandError) {
        try refuseProgramSave(for: caller)

        if let notice = start.notice { host?.applet(self, post: .info, text: notice) }

        reply.complete(try showProgramPanel(for: caller, in: start.folder, budget: budget))
      } catch {
        reply.fail(error)
      }
    }

    tabSaving.checking = TabSaveCheck(caller: caller, lookup: lookup, reply: reply)
    reply.onCancel = { [weak self] in
      lookup.cancel()
      self?.tabSaving.checking = nil
    }

    return .pending(reply)
  }

  private func refuseProgramSave(for caller: AppletCaller) throws(AppletCommandError) {
    guard !closed else { throw AppletCommandError(.notFound, "the pane is closed") }

    guard canSaveTabs else {
      throw AppletCommandError(.busy, "a save of this pane's tabs is already running")
    }

    let window = content.window

    if isQuestionUp || window?.attachedSheet != nil || window.map(saveHandles.hasPanel) == true {
      throw AppletCommandError(.busy, "the window is waiting for an answer to a question")
    }

    guard saveHandles.hasRoom(for: caller) else {
      throw AppletCommandError(
        .busy,
        "this program already holds \(TabSaveHandles.perConnection) saves that have not settled. "
          + "Try again after one settles.")
    }
  }

  private func showProgramPanel(
    for caller: AppletCaller, in folder: String, budget: ProgramBudgetSource?
  ) throws(AppletCommandError) -> JSONValue {
    let window = content.window
    let request = Self.tabSaveRequest(folder: folder)
    var shown: TabSaveHandles.Entry?

    let moved = try host?.applet(self, take: .questions, for: budget) {
      let entry = saveHandles.reserve(for: caller, in: self, window: window)
      let handle = entry.handle

      tabSaving.programPanel = handle

      let session = services.savePanel(request, window) { [weak self] choice in
        self?.programPanelAnswered(handle, choice)
      }

      guard let session else {
        saveHandles.remove(handle)

        if tabSaving.programPanel == handle { tabSaving.programPanel = nil }

        return false
      }

      saveHandles.admit(entry, session: session)
      shown = entry

      return true
    }

    guard moved != nil else { throw AppletCommandError(.notFound, "the pane is closed") }

    guard let shown else {
      throw AppletCommandError(
        .failed, "the pane's window is not on screen, so no save panel can show")
    }

    return .object(["handle": .string(shown.handle)])
  }

  /// Answers with the save's outcome once it settles. Reading keeps the outcome.
  func waitSave(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let entry = try saveEntry(of: command)

    if case .settled(let outcome) = entry.phase { return .immediate(outcome.reply) }

    guard entry.waiting == nil else {
      throw AppletCommandError(.busy, "another wait-save already waits on this handle")
    }

    let reply = PendingReply()

    reply.onCancel = { [weak entry] in entry?.waiting = nil }
    entry.waiting = reply

    return .pending(reply)
  }

  /// Frees the handle. A panel still up is dismissed, and nothing is written.
  func discardSave(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    end(try saveEntry(of: command))

    return .immediate(.object([:]))
  }

  /// The handles of the program saves this pane holds now.
  var heldSaveHandles: [String] { saveHandles.entries(of: self, caller: nil).map(\.handle) }

  /// Ends the pane's saves for one caller, or for every caller when `caller` is nil.
  func endSaves(of caller: AppletCaller?) {
    if let checking = tabSaving.checking, caller == nil || checking.caller == caller {
      tabSaving.checking = nil
      checking.lookup.cancel()
      checking.reply.fail(AppletCommandError(.ended, TabSaveHandles.endedText))
    }

    for entry in saveHandles.entries(of: self, caller: caller) { end(entry) }
  }

  public func paneWillClose() {
    endSaves(of: nil)
  }

  private func saveEntry(of command: ValidatedAppletCommand) throws(AppletCommandError)
    -> TabSaveHandles.Entry
  {
    guard case .string(let handle)? = command.arguments["handle"],
      let entry = saveHandles.entry(handle), let caller = command.caller, entry.caller == caller,
      entry.applet === self
    else {
      var named = ""

      if case .string(let handle)? = command.arguments["handle"] { named = handle }

      throw endedRefusal(
        .save, named, on: nil, "no save of this pane's tabs has that handle", ended: "that save")
    }

    return entry
  }

  /// Frees a handle. The entry leaves the table first, so the dismissed panel's answer finds
  /// nothing. A write already running is left to finish.
  private func end(_ entry: TabSaveHandles.Entry) {
    saveHandles.remove(entry.handle)

    if tabSaving.programPanel == entry.handle { tabSaving.programPanel = nil }

    if case .panel(let session) = entry.phase { session?.dismiss() }

    let waiting = entry.waiting

    entry.waiting = nil
    waiting?.fail(AppletCommandError(.ended, TabSaveHandles.endedText))
  }

  /// The panel answered. A cancel settles at once. A choice starts the write, as the user's own
  /// save does, and the write settles the handle.
  private func programPanelAnswered(_ handle: String, _ choice: SavePanelChoice?) {
    if tabSaving.programPanel == handle { tabSaving.programPanel = nil }

    guard let entry = saveHandles.entry(handle), entry.holdsPanel else { return }

    guard let choice, !closed else { return saveHandles.settle(handle, .cancelled) }

    entry.phase = .writing

    let task = Task { [weak self] in
      guard let self else { return }

      let outcome = await writeTabs(to: choice)

      saveHandles.settle(handle, outcome)
    }

    tabSaving.inFlight = task

    Task { [weak self] in
      await task.value

      if self?.tabSaving.inFlight == task { self?.tabSaving.inFlight = nil }
    }
  }
}
