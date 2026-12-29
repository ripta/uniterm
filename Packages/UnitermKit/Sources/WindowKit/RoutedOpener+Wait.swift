import AppKit
import AppletKit
import FileRouting
import Foundation
import PaneModel
import SourceAccess

/// One file's look, or the read of a file for its applet, which runs from the moment this is made.
@MainActor
final class PendingLook {
  let file: URL
  private(set) var result: FileLook?

  /// What a read came to, set only for one made to read.
  private(set) var read: SourceRead?

  private(set) var task: Task<Void, Never> = Task {}

  init(_ file: URL, reading: @escaping @MainActor () async -> SourceRead?) {
    self.file = file

    task = Task { @MainActor [weak self] in
      let read = await reading()

      if !Task.isCancelled { self?.read = read }
    }
  }

  init(_ file: URL, again: Bool, look: @escaping FileLooker, budget: CheckedFileBudget) {
    self.file = file

    task = Task { @MainActor [weak self] in
      var result = await look(file, again)

      // The file the look opened is kept only while the budget has a place for it.
      if case .found(var facts) = result, let checked = facts.checked {
        facts.checked = budget.keep(checked)
        result = .found(facts)
      }

      if !Task.isCancelled { self?.result = result }
    }
  }

  var isCancelled: Bool { task.isCancelled }

  /// The answer, for the one that makes its source. The look keeps what the file is and lets go of
  /// the file it opened, so the source alone holds it, and another file of the same open that waits
  /// keeps none open.
  func handOver() -> FileLook? {
    let answer = result

    if case .found(var facts) = result {
      facts.checked = nil
      result = .found(facts)
    }

    return answer
  }
}

/// Where the user's keyboard was when an open was asked for.
struct FocusSnapshot {
  weak var controller: MainWindowController?
  let pane: NodeID?

  /// What took the keys, such as a field or a terminal.
  weak var typing: AnyObject?

  /// Set when the open was asked for from the banner, whose button leaves with it.
  let fromBanner: Bool

  let at: TimeInterval
}

/// What an open asked for, kept so a Try Again can ask for it again as it was.
@MainActor
final class OpenRequest {
  /// True when the open was of several files, which places them as a batch.
  var isBatch: Bool

  /// True once the user agreed to a large batch.
  var isApproved = false

  /// The window a batch's new panes went to once one was made for them.
  weak var overflow: MainWindowController?

  init(isBatch: Bool) {
    self.isBatch = isBatch
  }
}

/// What one open carries across the waits for its files.
@MainActor
final class OpenContext {
  let anchor: RouteAnchor?
  let request: OpenRequest

  /// The window whose banner holds the files that wait.
  weak var home: MainWindowController?

  /// Nil once the user moved on, so no file of this open takes the keyboard.
  var focus: FocusSnapshot?

  /// True once a preparation read a file of this open.
  var didRead = false

  /// True once a file of this open has a pane. A later one then leaves the focus where it is.
  var landed = false

  /// Set for a path a pane showed, which is looked at its own way and only while the pane stands.
  var shown: ShownPath?

  /// The applet picked for each type the chooser was asked about.
  var picks: [String: String?] = [:]

  /// Asks again for the files that could not be checked.
  var retry: RetryGroup?

  /// The files that could not be checked and are not yet in the banner.
  var unchecked: [OpenWaits.Unchecked] = []

  /// The failures of files that waited, gathered so that those that arrive together are posted
  /// as one message.
  var lateFailures: [String] = []
  var gathering: Task<Void, Never>?

  /// Lands the files that waited one at a time.
  let turns = Turns()

  /// Every question of the open takes a turn here, so no two are up at once. A file that waited
  /// holds its turn until it has its pane, which a sheet would otherwise send to a new window.
  let asking = Turns()

  /// The reads of this open that still wait, each begun after its file's look had answered.
  var reading: [Task<Void, Never>] = []

  init(anchor: RouteAnchor?, request: OpenRequest) {
    self.anchor = anchor
    self.request = request
  }
}

/// Why a routed file has a source with no file, for a reader that never opens by the path.
struct RefusedSource: LocalizedError, Equatable {
  let file: URL
  let refusal: RouteRefusal

  var errorDescription: String? { refusal.message(for: file) }

  /// A folder is routed to a viewer that lists it, and has no file to read.
  static func folder(_ file: URL) -> SourceAccessError {
    .notARegularFile(path: file.path, kind: SourceAccessError.kind(of: S_IFDIR))
  }
}

/// A file that waits, and its row in a window's banner.
struct HeldLook {
  let look: PendingLook
  let id: UInt64
}

/// The launcher of a window made only to hold the banner, and how the window was made.
struct HoldingWindow {
  let launcher: LauncherApplet
  let model: LauncherModel
  let frame: NSRect
}

/// The banner row of one open that waits, once it has one.
@MainActor
private final class BannerRow {
  var id: UInt64?
}

extension RoutedOpener {
  /// How long a file may take before the window says that it waits.
  public static let halfSecond: OpenPatience = {
    try? await Task.sleep(for: .milliseconds(500))
  }

  /// What the drive of `path` is called in the banner, or nil on the startup disk and where no name
  /// is known.
  private func driveName(_ path: String) -> String? { reads.driveName(of: path) }

  /// The one drive of every one of `paths`, or nil where they differ or one has no name.
  private func driveName(ofAll paths: [String]) -> String? {
    let names = Set(paths.map(driveName))

    return names.count == 1 ? names.first ?? nil : nil
  }

  /// Looks at every file at once.
  func looks(at files: [URL], again: Bool, shown: Bool = false) -> [PendingLook] {
    let look = shown ? lookShown : look

    return files.map { PendingLook($0, again: again, look: look, budget: checkedFiles) }
  }

  /// What a viewer reads a routed file from: the file its look opened. A file the look could not
  /// keep is opened again when the viewer's read starts.
  func source(for file: URL, facts: FileFacts, shown: Bool = false) -> SourceFile {
    guard facts.kind == .regularFile else {
      return SourceFile(file, without: RefusedSource.folder(file))
    }

    if let checked = facts.checked { return SourceFile(file, checked: checked) }

    let look = shown ? lookShown : look

    return SourceFile(file, budget: checkedFiles) { again in
      switch await look(file, again) {
      case .found(let found):
        // A file is found with no open file where the helper was refused the open. A viewer that
        // reads by the path goes on to do so, and every other reader says why.
        if let checked = found.checked { return checked }

        throw SourceNoFile(why: SourceAccessError.permissionDenied(path: file.path))

      case .unchecked(let reason): throw SourceUncheckedError(file: file, reason: reason)
      case .refused(let refusal):
        throw SourceNoFile(why: RefusedSource(file: file, refusal: refusal))
      }
    }
  }

  /// Waits for what a program's open needs from a drive. Past the patience the open waits in the
  /// window's banner under `name`, where Cancel withdraws it. Nil once it was withdrawn, there or
  /// by the program's end.
  func noticed<Value: Sendable>(
    _ name: String, at path: String, in controller: MainWindowController,
    _ work: @escaping @MainActor () async -> Value
  ) async -> Value? {
    var isDone = false
    let banner = BannerRow()
    let steps = OpenSteps { [weak self, weak controller, banner] paths in
      Task { @MainActor in
        guard let self, let row = banner.id else { return }

        controller?.openWaits.name(row, drive: self.driveName(ofAll: paths))
      }
    }
    let task = Task { @MainActor in
      let value = await OpenSteps.$current.withValue(steps) { await work() }
      isDone = true

      return value
    }

    return await withTaskCancellationHandler {
      let gate = SettleGate()
      let patience = patience
      let timer = Task {
        await patience()
        gate.open()
      }
      let done = Task { @MainActor in
        _ = await task.value
        gate.open()
      }

      await gate.wait()
      timer.cancel()
      done.cancel()

      if !isDone, windows.holds(controller) {
        let present = steps.present

        banner.id =
          controller.openWaits.add([
            (
              name: name, drive: driveName(ofAll: present.isEmpty ? [path] : present),
              cancel: { @MainActor in task.cancel() }
            )
          ]).first
      }

      let value = await task.value

      if let row = banner.id { controller.openWaits.finish(row) }

      return task.isCancelled ? nil : value
    } onCancel: {
      task.cancel()
    }
  }

  /// Returns once every look has answered, or once the patience ran out.
  func settle(_ looks: [PendingLook]) async {
    let gate = SettleGate()
    let patience = patience
    let timer = Task {
      await patience()
      gate.open()
    }
    let all = Task { @MainActor in
      for look in looks { await look.task.value }

      gate.open()
    }

    await gate.wait()
    timer.cancel()
    all.cancel()
  }

  // MARK: The keyboard

  private static func typing(in controller: MainWindowController?) -> AnyObject? {
    let responder = controller?.window?.firstResponder

    // Every field of a window types through one shared editor, so the field tells them apart.
    if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate }

    return responder
  }

  func snapshot() -> FocusSnapshot {
    let controller = windows.launchAnchorController
    let typing = Self.typing(in: controller)
    let fromBanner =
      controller.map { controller in
        (typing as? NSView)?.isDescendant(of: controller.contentController.openWaitBanner) ?? false
      } ?? false

    return FocusSnapshot(
      controller: controller, pane: controller?.focusedPane, typing: typing,
      fromBanner: fromBanner, at: now())
  }

  /// What a new open carries. The focus is recorded here, as the open is asked for.
  func context(for anchor: RouteAnchor?, request: OpenRequest) -> OpenContext {
    let context = OpenContext(anchor: anchor, request: request)
    context.focus = snapshot()

    return context
  }

  /// True when the user has neither moved the focus nor pressed a key since the open was asked for.
  func isUntouched(_ context: OpenContext) -> Bool {
    guard let focus = context.focus else { return false }

    let current = windows.launchAnchorController

    return current === focus.controller && current?.focusedPane == focus.pane
      && (focus.fromBanner || Self.typing(in: current) === focus.typing)
      && secondsSinceKey() > now() - focus.at
  }

  /// True when a file that waited may take the keyboard. It may only when nothing of its open has
  /// landed and the user did nothing since asking.
  func mayFocus(_ context: OpenContext) -> Bool {
    !context.landed && isUntouched(context)
  }

  /// Looks at the focus again once the user answered one of uniterm's own questions, so the answer
  /// does not count against them. `wasUntouched` is taken before the question.
  func answered(_ context: OpenContext, wasUntouched: Bool) {
    context.focus = wasUntouched ? snapshot() : nil
  }

  /// Places files of an open once none of its questions is up, since a window with a sheet takes no
  /// new pane. A caller that holds a turn on `asking` calls `placing` itself.
  ///
  /// With no question up, nothing is waited for, so the files are placed in the same step as they
  /// were made.
  func placeInTurn(_ context: OpenContext, _ place: @escaping @MainActor () -> Void) async {
    guard !context.asking.isFree else { return placing(context, place) }

    await context.asking.take { [self] in placing(context, place) }
  }

  /// uniterm moves the focus as it places a file. That is not the user moving on, and the open may
  /// have more to ask.
  ///
  /// `place` cannot suspend, so the focus is looked at again right after it, and a key pressed
  /// while a tab is still being added counts.
  func placing(_ context: OpenContext, _ place: () -> Void) {
    let untouched = isUntouched(context)
    defer { answered(context, wasUntouched: untouched) }

    place()
  }

  /// True unless a preparation read a file of this open and the user moved on since asking. A file
  /// that answers at once and needs no read takes the keyboard. A read has no time limit.
  func mayFocusAtOnce(_ context: OpenContext) -> Bool {
    !context.didRead || isUntouched(context)
  }

  // MARK: Questions held back

  /// Puts a file whose question was held back in the banner. The user's press asks it, and `open`
  /// places the file once they agree.
  func offerQuestion(
    about file: URL, _ source: PreparedSource, typeID: String, for context: OpenContext,
    open: @escaping @MainActor (PreparedSource) async -> Void
  ) {
    guard let controller = home(for: context) else {
      windows.post(
        level: .warning, text: "\u{201C}\(file.lastPathComponent)\u{201D} was not opened.")

      return
    }

    controller.openWaits.offer(file, button: "Open\u{2026}") { [weak self] in
      Task {
        guard let self, let question = source.question else { return }

        await context.asking.take {
          let window = self.window(for: context.anchor) ?? context.home?.window

          if await self.ask(question, about: file, over: window) {
            await open(await self.complete(source, typeID: typeID))
          }
        }

        if let home = context.home, self.windows.holds(home) {
          self.releaseHolding(home)
          self.discardIfUnused(home)
        }
      }
    }
  }

  /// Holds a program's question in the window's banner. True once the user asked for it. False
  /// when they dismissed it or closed the window, and when the program withdrew.
  func waitForPress(about file: URL, in controller: MainWindowController) async -> Bool {
    let (presses, press) = AsyncStream.makeStream(of: Bool.self)

    let id = controller.openWaits.offer(
      file, button: "Open\u{2026}", choose: { press.yield(true) },
      withdraw: { press.yield(false) })
    var answers = presses.makeAsyncIterator()
    let pressed = await answers.next() ?? false

    controller.openWaits.withdraw(id)

    return pressed && !Task.isCancelled
  }

  // MARK: The banner

  /// The window whose banner speaks for this open. It is the window that would take the file, and
  /// with no window one opens to hold the banner.
  func home(for context: OpenContext) -> MainWindowController? {
    if let home = context.home, windows.holds(home) { return home }

    if let origin = OpenWalk.origin(for: context.anchor, in: windows, caller: .user) {
      context.home = origin.controller

      return origin.controller
    }

    let launcher = LauncherApplet(directory: nil)

    guard let controller = try? windows.open(routing: launcher), let window = controller.window
    else {
      launcher.close()

      return nil
    }

    holding[ObjectIdentifier(controller)] = HoldingWindow(
      launcher: launcher, model: launcher.launcher.model, frame: window.frame)
    controller.openWaits.onDismiss = { [weak self, weak controller] in
      if let controller { self?.discardIfUnused(controller) }
    }
    context.home = controller

    // An open asked for with no window has the user's keyboard in the one made for it.
    if let focus = context.focus, focus.controller == nil, focus.pane == nil {
      context.focus = FocusSnapshot(
        controller: controller, pane: controller.focusedPane,
        typing: Self.typing(in: controller), fromBanner: false, at: focus.at)
    }

    return controller
  }

  /// Puts the files that have not answered in the window's banner.
  func hold(_ looks: [PendingLook], for context: OpenContext) -> [HeldLook] {
    guard !looks.isEmpty else { return [] }

    guard let controller = home(for: context) else {
      // With no window to show the wait in, the open is given up, and the user hears of it.
      for look in looks {
        look.task.cancel()
        let on = driveName(look.file.path).map { " on \($0)" } ?? ""

        windows.post(
          level: .warning,
          text:
            "\u{201C}\(look.file.lastPathComponent)\u{201D}\(on) is not answering, and was not opened."
        )
      }

      return []
    }

    let ids = controller.openWaits.add(
      looks.map { look in
        (
          name: look.file.lastPathComponent,
          drive: driveName(look.file.path),
          cancel: { @MainActor [weak self, weak controller] in
            look.task.cancel()

            if let controller { self?.discardIfUnused(controller) }
          }
        )
      })

    return zip(looks, ids).map { HeldLook(look: $0, id: $1) }
  }

  /// Takes files out of the banner and withdraws their looks, as a refused batch question does.
  func drop(_ held: [HeldLook], for context: OpenContext) {
    for item in held {
      item.look.task.cancel()
      context.home?.openWaits.finish(item.id)
    }

    if let home = context.home { discardIfUnused(home) }
  }

  /// Hands each held file to `land` as it answers, one at a time.
  ///
  /// The task ends once every file has landed or was withdrawn, and their failures are posted.
  func follow(
    _ held: [HeldLook], for context: OpenContext,
    land: @escaping @MainActor (PendingLook) async -> Void
  ) -> Task<Void, Never>? {
    guard !held.isEmpty else { return nil }

    let turns = context.turns
    let waits = held.map { item in
      Task { @MainActor in
        await item.look.task.value

        guard !item.look.isCancelled else { return }

        await turns.take {
          guard !item.look.isCancelled else { return }

          context.home?.openWaits.finish(item.id)
          await land(item.look)
        }
      }
    }

    return Task { @MainActor in
      for wait in waits { await wait.value }

      await context.gathering?.value
    }
  }

  /// What ends once every file of an open has opened, failed, or been cancelled: the files that
  /// waited for their looks, and those that wait for their reads. Nil when nothing waits.
  func waiting(for context: OpenContext, after looks: Task<Void, Never>?) -> Task<Void, Never>? {
    guard looks != nil || !context.reading.isEmpty else { return nil }

    return Task { @MainActor in
      await looks?.value

      while !context.reading.isEmpty { await context.reading.removeFirst().value }

      await context.gathering?.value
    }
  }

  /// Where a late file walks from: the pane that asked, or else the focused pane of the window
  /// that held the file. Nil once both are gone.
  func lateAnchor(_ context: OpenContext) -> RouteAnchor? {
    if let anchor = live(context.anchor), anchor.controller.contains(pane: anchor.pane) {
      return anchor
    }

    return context.home.flatMap { home in
      windows.holds(home) ? RouteAnchor(controller: home, pane: home.focusedPane) : nil
    }
  }

  /// Closes the window made for the banner when a file that waited came to nothing and said
  /// nothing, as one whose question was refused does.
  func discardRefused(_ report: RoutedOpenReport, for context: OpenContext) {
    guard report.failures.isEmpty, report.opened.isEmpty, let home = context.home else { return }

    discardIfUnused(home)
  }

  // MARK: Failures

  /// Notes that a file could not be checked, and returns the sentence the status bar keeps.
  /// `showUnchecked` puts what was noted in the banner.
  func couldNotCheck(_ file: URL, reason: String, for context: OpenContext) -> String {
    if let retry = context.retry {
      context.unchecked.append(OpenWaits.Unchecked(file: file, reason: reason, group: retry))
    }

    return "\u{201C}\(file.lastPathComponent)\u{201D} could not be checked. \(reason)"
  }

  /// Shows the files that could not be checked in the banner, as one change, with a way to try
  /// again.
  func showUnchecked(for context: OpenContext) {
    guard !context.unchecked.isEmpty else { return }

    let unchecked = context.unchecked
    context.unchecked = []
    home(for: context)?.openWaits.fail(unchecked)
  }

  /// Posts the failures of a file that waited, together with any that arrive soon after.
  func summarizeLate(
    _ failures: [String], total: Int, anchor: RouteAnchor?, for context: OpenContext
  ) {
    guard !failures.isEmpty else { return }

    context.lateFailures += failures

    guard context.gathering == nil else { return }

    let gather = gather
    context.gathering = Task { @MainActor [weak self] in
      await gather()

      guard let self else { return }

      let gathered = context.lateFailures
      context.lateFailures = []
      context.gathering = nil
      summarize(gathered, total: total, anchor: live(anchor))
    }
  }

  // MARK: The window made for the banner

  /// True while the window is as it was made: nothing typed or chosen in its launcher, and the
  /// window neither moved nor resized.
  private func isAsMade(_ controller: MainWindowController) -> Bool {
    guard let held = holding[ObjectIdentifier(controller)] else { return false }

    return held.launcher.launcher.model == held.model && controller.restingFrame == held.frame
  }

  /// Closes the launcher of a window that was opened only to hold the banner, once a routed pane
  /// stands beside it. A launcher the user has used stays.
  func releaseHolding(_ controller: MainWindowController) {
    guard let held = holding[ObjectIdentifier(controller)], controller.paneIDs.count > 1,
      let pane = controller.paneArea.paneID(for: held.launcher)
    else { return }

    let unused = isAsMade(controller)
    holding[ObjectIdentifier(controller)] = nil

    if unused { controller.closePane(pane, appletEnded: false) }
  }

  /// Closes a window that was opened only to hold the banner, when nothing came of it and the user
  /// did nothing in it.
  func discardIfUnused(_ controller: MainWindowController) {
    // A window that is closing has no pane that stands, and is not closed a second time.
    guard isAsMade(controller), controller.openWaits.isEmpty, controller.paneIDs.count == 1,
      let held = holding[ObjectIdentifier(controller)],
      let pane = controller.paneArea.paneID(for: held.launcher), controller.stands(pane: pane)
    else { return }

    holding[ObjectIdentifier(controller)] = nil
    controller.window?.close()
  }
}

/// Returns after the time a file may take before the window says that it waits.
public typealias OpenPatience = @Sendable () async -> Void

/// Opens once, for whichever of two waits ends first.
@MainActor
private final class SettleGate {
  private var isOpen = false
  private var waiter: CheckedContinuation<Void, Never>?

  nonisolated init() {}

  func open() {
    isOpen = true
    waiter?.resume()
    waiter = nil
  }

  func wait() async {
    if isOpen { return }

    await withCheckedContinuation { waiter = $0 }
  }
}

/// Runs one piece of work at a time, in the order asked.
@MainActor
final class Turns {
  private var last: Task<Void, Never>?
  private var taken = 0

  /// True while no work holds or waits for a turn.
  var isFree: Bool { taken == 0 }

  func take(_ work: @escaping @MainActor () async -> Void) async {
    let previous = last
    taken += 1
    let next = Task { @MainActor in
      await previous?.value
      await work()
      taken -= 1
    }

    last = next
    await next.value
  }
}
