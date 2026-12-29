import AppKit
import AppletKit
import AtomicFile
import DirectoryResolution
import PaneModel

/// What a save panel is asked to show: the suggested file name and the folder it opens in.
public struct ScreenshotSaveRequest: Sendable, Equatable {
  public var name: String
  public var directory: URL

  public init(name: String, directory: URL) {
    self.name = name
    self.directory = directory
  }
}

/// A save asked for, before its folder is looked up.
struct ScreenshotPlannedSave: Sendable, Equatable {
  var name: String

  /// The screenshot folder to look up, or nil for none.
  var folder: String?
}

/// Shows a save panel and returns the file the user chose, or nil when the user cancelled. The
/// window is the one the panel hangs from as a sheet, and nil runs it as a modal. The panel is
/// injected so a UI test answers it without the system's panel.
public typealias ScreenshotSavePicker =
  @MainActor (_ request: ScreenshotSaveRequest, _ window: NSWindow?) async -> URL?

/// The system's save panel for a PNG.
public enum SystemScreenshotPanel {
  @MainActor
  public static func pick(_ request: ScreenshotSaveRequest, over window: NSWindow?) async -> URL? {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = request.name
    panel.allowedContentTypes = [.png]
    panel.canCreateDirectories = true
    panel.directoryURL = request.directory

    let response: NSApplication.ModalResponse

    if let window, window.isVisible {
      response = await panel.beginSheetModal(for: window)
    } else {
      response = panel.runModal()
    }

    return response == .OK ? panel.url : nil
  }
}

/// How a capture ended, after the PNG is encoded.
enum ScreenshotOutcome {
  case png(Data, isClamped: Bool, scale: CGFloat)
  case failed(CaptureFailure)

  /// The program that asked lost its authority, or the pane closed, before the capture finished. The
  /// user never sees this outcome, since only a program's capture can end this way.
  case ended
}

/// A Copy's place in the clipboard's order, and the clipboard as that Copy last found it.
struct ScreenshotCopyTurn: Sendable {
  let sequence: Int

  /// The pasteboard's change count when the capture began. A count that has moved since means
  /// something else was copied, and the screenshot must not replace it.
  var changeCount: Int
}

/// The host's side of a screenshot: the one capture of a pane at a time, its time bound and cancel,
/// the PNG encode off the main thread, the clipboard, and the file save.
///
/// A capture starts on the main thread and returns. The applet draws on the main thread, as AppKit
/// requires, and the PNG encodes on another. Every capture holds a sequence number. A result that
/// arrives after the time bound or a cancel finds its number retired, and nothing reaches the
/// pasteboard, a file, or a later capture.
///
/// One service serves every window, so the clipboard's order is the app's, and a Copy in one
/// window never lands over a later Copy in another.
@MainActor
public final class ScreenshotService {
  public typealias Schedule =
    @MainActor (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) ->
    @MainActor ()
    -> Void

  /// Who asked. A program's capture and the user's of one pane are pending side by side, so a
  /// program's never refuses the user's.
  enum Requester: Hashable {
    case user
    case program
  }

  /// A pane of one window, for one kind of requester. A program's key is one for the pane, so a
  /// second program capture of it is refused while one is pending.
  struct Key: Hashable {
    let window: ObjectIdentifier
    let pane: NodeID
    var requester: Requester = .user
  }

  enum Start {
    case started
    case busy
  }

  /// How long a capture has, from its start to the encoded PNG. Internal, and no setting.
  public static let defaultTimeBound: TimeInterval = 10

  static let defaultSchedule: Schedule = { delay, action in
    let task = Task { @MainActor in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }

      action()
    }

    return { task.cancel() }
  }

  let pasteboard: NSPasteboard
  let savePicker: ScreenshotSavePicker
  let timeBound: TimeInterval
  var now: @MainActor () -> Date = { Date() }
  var schedule: Schedule = ScreenshotService.defaultSchedule
  var location: @Sendable () -> String? = ScreenshotNaming.systemLocation

  /// What a save waits on while its folder is looked up. A test replaces it.
  var folderWait: PanelWait = DirectoryResolver.twoSeconds
  var desktop =
    FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    ?? FileManager.default.homeDirectoryForCurrentUser
  var timeZone = TimeZone.current
  var encode: @Sendable (CapturedImage) -> Data? = PNGEncoding.encode
  var writeFile: @Sendable (Data, URL, FileReplacement.Expected) async -> Result<Void, any Error> =
    {
      await FileReplacement.write($0, to: $1, over: $2)
    }

  /// Tells the user a save failed, naming the file. A test replaces it, and the default raises an
  /// alert, since the user chose the file.
  var alertWriteFailure: @MainActor (_ message: String, _ detail: String, NSWindow?) -> Void =
    ScreenshotService.runAlert

  /// Puts the PNG on a cleared pasteboard. A test replaces it.
  var writePNG: @MainActor (Data, NSPasteboard) -> Bool = { $1.setData($0, forType: .png) }

  private struct Pending {
    var turn: ScreenshotCopyTurn
    let owner: AppletCaller?
    let cancelTimer: @MainActor () -> Void
    let pendingChanged: @MainActor (Bool) -> Void
    let finish: @MainActor (ScreenshotOutcome, ScreenshotCopyTurn) -> Void
  }

  private var pending: [Key: Pending] = [:]
  private var counter = 0

  /// The sequence numbers of the Copy commands that are running, and so may still write.
  private var copying: Set<Int> = []

  /// The sequence of the Copy that last wrote the clipboard.
  private var lastWritten = 0

  /// A finished Copy that waits for a later Copy to end. A Copy that finishes while a later one is
  /// pending must not land over it. If the later one writes, this is dropped. If the later one ends
  /// without writing, this writes, so a failed Copy never erases an earlier success.
  private struct HeldCopy {
    let png: Data
    var turn: ScreenshotCopyTurn
    let skipped: @MainActor () -> Void
    let written: @MainActor () -> Void
  }

  private var held: HeldCopy?

  public init(
    pasteboard: NSPasteboard = .general,
    savePicker: @escaping ScreenshotSavePicker = SystemScreenshotPanel.pick,
    timeBound: TimeInterval = ScreenshotService.defaultTimeBound
  ) {
    self.pasteboard = pasteboard
    self.savePicker = savePicker
    self.timeBound = timeBound
  }

  func isPending(_ key: Key) -> Bool { pending[key] != nil }

  // MARK: Capture

  /// Starts a capture of `applet`, unless one of the same pane is pending. `finish` runs once with
  /// the PNG or the failure, and the capture's turn. A cancel or the time bound ends the capture
  /// with a failure of its own, and its late result is dropped.
  ///
  /// A capture that `copies` takes a place in the clipboard's order, so the Copy the user ran last
  /// owns the clipboard. A refused capture takes none.
  func begin(
    _ key: Key, applet: any PaneCapturing, request: CaptureRequest, copies: Bool = false,
    owner: AppletCaller? = nil, pendingChanged: @escaping @MainActor (Bool) -> Void,
    finish: @escaping @MainActor (ScreenshotOutcome, ScreenshotCopyTurn) -> Void
  ) -> Start {
    guard pending[key] == nil else { return .busy }

    counter += 1

    let sequence = counter
    let cancelTimer = schedule(timeBound) { [weak self] in
      self?.end(key, sequence: sequence, with: .failed(CaptureFailure(.timedOut)))
    }

    // Read before the applet captures, since a capture may finish before it returns.
    let turn = ScreenshotCopyTurn(sequence: sequence, changeCount: pasteboard.changeCount)

    pending[key] = Pending(
      turn: turn, owner: owner, cancelTimer: cancelTimer, pendingChanged: pendingChanged,
      finish: finish)
    if copies { copying.insert(sequence) }

    applet.capture(request) { [weak self] result in
      self?.captured(key, sequence: sequence, result: result)
    }

    // A refusal comes back before anything is drawn, and the capture is over by now. The pane
    // shows a pending state only for a capture that is still running.
    if pending[key]?.turn.sequence == sequence { pendingChanged(true) }

    return .started
  }

  /// Cancels the pending capture of a pane. A result that comes later is dropped.
  @discardableResult
  func cancel(_ key: Key) -> Bool {
    guard let entry = pending[key] else { return false }

    end(key, sequence: entry.turn.sequence, with: .failed(CaptureFailure(.cancelled)))
    return true
  }

  /// True while any capture of the pane is pending, the user's or a program's.
  func isPending(window: ObjectIdentifier, pane: NodeID) -> Bool {
    pending.keys.contains { $0.window == window && $0.pane == pane }
  }

  /// Cancels every pending capture of a pane, the user's and a program's alike. A program's gets
  /// the cancelled reason, as the user's cancel always does.
  @discardableResult
  func cancelAll(window: ObjectIdentifier, pane: NodeID) -> Bool {
    var any = false

    for key in pending.keys where key.window == window && key.pane == pane {
      any = cancel(key) || any
    }

    return any
  }

  /// Ends every pending capture a grant asked for, as its revocation or run end does.
  func end(owner: AppletCaller) {
    for (key, entry) in pending where entry.owner == owner {
      end(key, sequence: entry.turn.sequence, with: .ended)
    }
  }

  /// Ends every pending capture of a pane that a program asked for, as the pane's close does. The
  /// captures `keeping` asked for stay pending.
  func endPrograms(window: ObjectIdentifier, pane: NodeID, keeping: AppletCaller? = nil) {
    for (key, entry) in pending
    where key.window == window && key.pane == pane && key.requester == .program
      && (keeping == nil || entry.owner != keeping)
    {
      end(key, sequence: entry.turn.sequence, with: .ended)
    }
  }

  private func captured(_ key: Key, sequence: Int, result: CaptureResult) {
    guard pending[key]?.turn.sequence == sequence else { return }

    switch result {
    case .failure(let failure):
      end(key, sequence: sequence, with: .failed(failure))

    case .success(let capture):
      let encode = encode

      Task { [weak self] in
        let data = await Task.detached(priority: .userInitiated) { encode(capture) }.value

        self?.end(
          key, sequence: sequence,
          with: data.map { .png($0, isClamped: capture.isClamped, scale: capture.scale) }
            ?? .failed(CaptureFailure(.renderFailed)))
      }
    }
  }

  private func end(_ key: Key, sequence: Int, with outcome: ScreenshotOutcome) {
    guard let entry = pending[key], entry.turn.sequence == sequence else { return }

    pending[key] = nil
    copying.remove(sequence)
    entry.cancelTimer()
    entry.pendingChanged(false)
    entry.finish(outcome, entry.turn)
    releaseHeldCopy()
  }

  // MARK: Copy

  /// Offers a finished Copy's PNG to the clipboard. It writes at once unless a later Copy is still
  /// running, which holds it, or a later Copy already wrote, which drops it. `written` runs when
  /// the PNG reaches the pasteboard, now or after the hold. `skipped` runs instead when the
  /// clipboard changed after the capture began, so the PNG must not replace what is there.
  func deliverCopy(
    _ png: Data, turn: ScreenshotCopyTurn, skipped: @escaping @MainActor () -> Void,
    written: @escaping @MainActor () -> Void
  ) {
    guard turn.sequence > lastWritten else { return }

    let copy = HeldCopy(png: png, turn: turn, skipped: skipped, written: written)

    guard !copying.contains(where: { $0 > turn.sequence }) else {
      if held.map({ $0.turn.sequence < turn.sequence }) ?? true { held = copy }

      return
    }

    write(copy)
  }

  private func write(_ copy: HeldCopy) {
    let found = pasteboard.changeCount

    guard found == copy.turn.changeCount else {
      copy.skipped()
      return
    }

    pasteboard.clearContents()

    guard writePNG(copy.png, pasteboard) else {
      moveTurns(from: found, to: pasteboard.changeCount)
      return
    }

    lastWritten = copy.turn.sequence

    if let held, held.turn.sequence < copy.turn.sequence { self.held = nil }

    copy.written()
  }

  /// A failed write has cleared the pasteboard, which moves its change count. That is no copy of
  /// anyone's, so the held and pending turns that were still current stay current.
  private func moveTurns(from old: Int, to new: Int) {
    if held?.turn.changeCount == old { held?.turn.changeCount = new }

    for (key, entry) in pending where entry.turn.changeCount == old {
      pending[key]?.turn.changeCount = new
    }
  }

  private func releaseHeldCopy() {
    guard let waiting = held, !copying.contains(where: { $0 > waiting.turn.sequence }) else {
      return
    }

    held = nil

    if waiting.turn.sequence > lastWritten { write(waiting) }
  }

  // MARK: Save

  /// What a save keeps from the moment it was asked for: the file's name, which holds that time,
  /// and the screenshot folder as the preference names it.
  func plannedSave(title: String, fallback: String) -> ScreenshotPlannedSave {
    ScreenshotPlannedSave(
      name: ScreenshotNaming.fileName(
        title: title, fallback: fallback, date: now(), timeZone: timeZone),
      folder: ScreenshotNaming.candidate(location: location()))
  }

  /// The panel's request, once the screenshot folder is looked up. The panel starts on the Desktop
  /// when the folder is missing, could not be checked, or does not answer within a panel's bound.
  /// `notice` is what to say of the last two.
  func saveRequest(
    for planned: ScreenshotPlannedSave, in directories: DirectoryResolver
  ) async -> (request: ScreenshotSaveRequest, notice: String?) {
    switch await directories.panelStart(for: planned.folder, wait: folderWait) {
    case .folder(let found):
      let folder = URL(fileURLWithPath: found.path, isDirectory: true)

      return (ScreenshotSaveRequest(name: planned.name, directory: folder), nil)

    case .home(_, let why):
      return (
        ScreenshotSaveRequest(name: planned.name, directory: desktop),
        OpenPanelRequest.notice(for: why, openedIn: "the Desktop folder")
      )
    }
  }

  /// Asks where to save, then writes the PNG off the main thread. A failed write raises an alert
  /// that names the file, and the earlier file stays. So does a write that finds a file the panel
  /// did not ask about. Returns the saved file, or nil when the user cancelled or the write failed.
  @discardableResult
  func save(
    _ png: Data, request: ScreenshotSaveRequest, over window: NSWindow?
  ) async -> URL? {
    guard let url = await savePicker(request, window) else { return nil }

    let expected = await FileReplacement.seen(at: url)

    switch await writeFile(png, url, expected) {
    case .success:
      return url

    case .failure(let error) where error is FileReplacement.TargetChanged:
      alertWriteFailure(
        "\u{201C}\(url.lastPathComponent)\u{201D} was not saved.",
        "\(error.localizedDescription) Save again.", window)

      return nil

    case .failure(let error):
      alertWriteFailure(
        "\u{201C}\(url.lastPathComponent)\u{201D} could not be saved.",
        "\(error.localizedDescription) Any earlier file of that name is unchanged.", window)

      return nil
    }
  }

  private static let runAlert: @MainActor (String, String, NSWindow?) -> Void = {
    message, detail, window in
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = message
    alert.informativeText = detail
    alert.addButton(withTitle: "OK")

    if let window, window.isVisible {
      alert.beginSheetModal(for: window)
    } else {
      alert.runModal()
    }
  }
}
