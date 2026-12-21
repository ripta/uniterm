import AppKit
import AppletKit
import Foundation
import PaneModel
import StatusKit

/// What a program's finished capture tells it: the handle its PNG is read under, and facts about
/// the image. `scale` is pixels per point, which is the density the PNG records. `clamped` says the
/// image holds less than the target's content.
struct ProgramCaptureResult: Equatable {
  var handle: String
  var size: Int
  var clamped: Bool
  var scale: Double
}

/// Why a program's capture gave it no image. `reason` is the capture's published name when the
/// failure is a capture's own, and nil for a refusal of the call itself, such as a full handle slot.
struct ProgramCaptureFailure: Error, Equatable {
  enum Kind: Equatable {
    case refused
    case notFound
    case failed
    case busy
    case ended
  }

  var kind: Kind
  var reason: CaptureReason?
  var text: String

  init(_ kind: Kind, reason: CaptureReason? = nil, _ text: String) {
    self.kind = kind
    self.reason = reason
    self.text = text
  }

  init(_ failure: CaptureFailure) {
    let kind: Kind

    switch failure.reason {
    case .unselectedTab, .paneHidden, .windowMinimized, .unsupportedContent, .outsideTabScope,
      .outsideReadScope:
      kind = .refused

    case .unknownTab:
      kind = .notFound

    case .noContent, .tooLarge, .renderFailed, .timedOut, .cancelled, .pageBlocked,
      .tilesUnavailable:
      kind = .failed
    }

    self.init(kind, reason: failure.reason, failure.message)
  }
}

/// The PNGs a window keeps for the programs that captured, each under a handle. A slot belongs to
/// one grant, and a slot is freed when the program discards it, when its grant ends, and when its
/// pane closes. The caps are the shared result store's, per result and per run, counted in the window's one budget with
/// the results its browser panes keep.
@MainActor
final class ProgramCaptureHandles {
  let store: ResultStore

  init(limits: ResultLimits = .live, budget: ResultBudget = ResultBudget()) {
    store = ResultStore(limits: limits, budget: budget)
  }

  private struct Held {
    let pane: NodeID
    let owner: AppletCaller
    let kind: AppletCallerKind
  }

  private var held: [String: Held] = [:]

  /// Takes a slot for a capture that is about to start. The slot belongs to the tab the image
  /// shows, so the store's per-tab cap bounds what one tab's captures keep.
  func reserve(
    owner: AppletCaller, pane: NodeID, tab: AppletTabID, kind: AppletCallerKind = .script
  ) throws(ProgramCaptureFailure)
    -> String
  {
    do {
      let handle = try store.reserve(owner: owner, tab: tab, kind: kind)

      held[handle] = Held(pane: pane, owner: owner, kind: kind)

      return handle
    } catch {
      throw ProgramCaptureFailure(
        .busy,
        "this tab already holds \(store.limits.handlesPerTab) result handles. Free one with "
          + "discard-capture, and capture again")
    }
  }

  /// Reads a chunk for the grant that holds the handle.
  func read(
    _ handle: String, by owner: AppletCaller, kind: AppletCallerKind = .script, offset: Int
  ) throws(AppletCommandError)
    -> ResultRead
  {
    try store.read(handle, by: owner, kind: kind, offset: offset)
  }

  /// Frees a slot for the grant and the kind of caller that hold it. Another grant's handle answers
  /// as one that is gone. Another kind of caller is refused, as a read by it is, since a result is
  /// kept in the form its caller reads.
  func discard(_ handle: String, by owner: AppletCaller, kind: AppletCallerKind = .script)
    throws(AppletCommandError)
  {
    if let slot = held[handle], slot.owner == owner, slot.kind != kind {
      throw AppletCommandError(
        .refused, "that handle was made by another kind of program, and only it may free it")
    }

    try store.discard(handle, by: owner)
    held[handle] = nil
  }

  /// Frees a slot, whoever holds it.
  func release(_ handle: String) {
    guard let slot = held.removeValue(forKey: handle) else { return }

    try? store.discard(handle, by: slot.owner)
  }

  /// Frees every slot of a pane, as its close does, except the slots `keeping` holds. Those are a
  /// driver's own captures of its anchor, which a change of the anchor's control does not end.
  /// Every other grant's slots on the pane are freed.
  func release(pane: NodeID, keeping: AppletCaller? = nil) {
    for (handle, slot) in held where slot.pane == pane && slot.owner != keeping {
      release(handle)
    }
  }

  /// Frees every slot a grant holds, as a revocation or a run end does.
  func release(owner: AppletCaller) {
    held = held.filter { $0.value.owner != owner }
    store.end(owner: owner)
  }

  func isHeld(_ handle: String) -> Bool { held[handle] != nil }
}

/// Where the notice of a program's failed capture goes. A script's goes under its own status source.
/// A driver's goes through the driver's own producer, which labels it with the driver.
enum ProgramCaptureNotices {
  case script(ScriptSourceRequest)
  case driver(@MainActor (String) -> Void)
}

extension MainWindowController {
  /// Captures a pane or one of its tabs for a program, and keeps the PNG under a handle.
  ///
  /// The capture is the user's capture with a different asker. It uses the same service, so it has
  /// the same pending state, the same cancel, and the same time bound. It is kept apart from the
  /// user's in the service, so a program's pending capture never refuses the user's, and it takes no
  /// place in the clipboard's order. A second program capture of the pane is refused while one runs.
  ///
  /// A refusal decided before anything is drawn goes in the completion alone. A capture that ran and
  /// failed also tells the user, once for each pane and grant until the grant ends. `stillAllowed`
  /// runs before the capture starts and again as it lands, and a failure it returns frees the handle.
  func captureForProgram(
    pane: NodeID, tab: AppletTabID?, target: CaptureTarget, caller: CaptureCaller,
    requester: GroupOwner, source: ProgramCaptureNotices, kind: AppletCallerKind = .script,
    stillAllowed: @escaping @MainActor () -> ProgramCaptureFailure?,
    completion: @escaping @MainActor (Result<ProgramCaptureResult, ProgramCaptureFailure>) -> Void
  ) {
    guard let applet = capturingApplet(in: pane), let grant = caller.identity else {
      completion(
        .failure(
          ProgramCaptureFailure(
            .refused, reason: .unsupportedContent,
            "this pane's applet cannot be captured.")))
      return
    }

    if let refusal = stillAllowed() {
      completion(.failure(refusal))
      return
    }

    let handle: String

    do {
      let slotTab = tab ?? applet.publishedTabs.selected

      handle = try programCaptures.reserve(
        owner: grant, pane: pane, tab: slotTab, kind: kind)
    } catch {
      completion(.failure(error))
      return
    }

    let service = commands.screenshots
    let key = ScreenshotService.Key(window: ObjectIdentifier(self), pane: pane, requester: .program)
    let name = screenshotName(of: applet, target: target)
    let scale = window?.backingScaleFactor ?? 2

    paneArea.paneView(for: pane)?.onCancelCapture = { [weak self] in
      self?.cancelScreenshot(of: pane)
    }

    let request = CaptureRequest(
      target: target, caller: caller, tab: tab, state: screenshotState(of: applet), scale: scale)

    let started = service.begin(
      key, applet: applet, request: request, copies: false, owner: grant,
      pendingChanged: { [weak self] _ in self?.refreshCapturePending(of: pane) },
      finish: { [weak self] outcome, _ in
        guard let self else { return }

        finishProgramCapture(
          outcome, handle: handle, pane: pane, name: name, requester: requester, source: source,
          stillAllowed: stillAllowed, completion: completion)
      })

    if started == .busy {
      programCaptures.release(handle)

      completion(
        .failure(
          ProgramCaptureFailure(
            .busy,
            "a capture of this pane is already running. Capture again once it finishes.")))
    }
  }

  private func finishProgramCapture(
    _ outcome: ScreenshotOutcome, handle: String, pane: NodeID, name: String,
    requester: GroupOwner, source: ProgramCaptureNotices,
    stillAllowed: @MainActor () -> ProgramCaptureFailure?,
    completion: @MainActor (Result<ProgramCaptureResult, ProgramCaptureFailure>) -> Void
  ) {
    switch outcome {
    case .ended:
      programCaptures.release(handle)

      completion(
        .failure(
          ProgramCaptureFailure(
            .ended,
            "the capture ended before it finished, since this program's authority ended or the "
              + "pane closed.")))

    case .failed(let failure):
      programCaptures.release(handle)

      if !failure.reason.isRefusal, failure.reason != .cancelled {
        postProgramCaptureFailure(
          failure, name: name, pane: pane, requester: requester, source: source)
      }

      completion(.failure(ProgramCaptureFailure(failure)))

    case .png(let data, let isClamped, let recorded):
      if let refusal = stillAllowed() {
        programCaptures.release(handle)
        completion(.failure(refusal))
        return
      }

      guard programCaptures.store.complete(handle, with: data) != nil else {
        let message =
          programCaptures.store.failure(of: handle).flatMap { value -> String? in
            guard case .object(let fields) = value, case .string(let text)? = fields["message"]
            else { return nil }

            return text
          } ?? "the image could not be kept"

        programCaptures.release(handle)
        completion(.failure(ProgramCaptureFailure(.failed, message)))

        return
      }

      completion(
        .success(
          ProgramCaptureResult(
            handle: handle, size: data.count, clamped: isClamped, scale: Double(recorded))))
    }
  }

  /// Tells the user a program's capture failed, naming the pane and the program. Once for each pane
  /// and grant, so a program that retries a failing capture does not raise a notice per attempt.
  /// Later failures reach only the program's replies.
  ///
  /// The notice says what the user may read, which can name more than the program's own reply, such
  /// as the tab a page waits on in another pane.
  ///
  /// The notice goes out under the program's own status source, the one its own posts use, so the
  /// bar labels it with the program and its per-source budget counts it. The host's own lines are
  /// never budgeted, so a controller failing captures in many panes would otherwise raise many.
  private func postProgramCaptureFailure(
    _ failure: CaptureFailure, name: String, pane: NodeID, requester: GroupOwner,
    source: ProgramCaptureNotices
  ) {
    guard
      programCaptureNotices.insert(ProgramCaptureNoticeKey(pane: pane, owner: requester)).inserted
    else { return }

    let text =
      "No screenshot of \u{201C}\(name)\u{201D} for \(controllerName(requester)): \(failure.userMessage)"

    switch source {
    case .script(let request):
      programStatusProducer(for: request).post(level: .warning, text: text)

    case .driver(let post):
      post(text)
    }
  }

  /// The producer of the program's status source, in the window that holds the program's own pane
  /// or, with none, this window.
  private func programStatusProducer(for source: ScriptSourceRequest) -> StatusProducer {
    if let window = source.window, window != scriptWindowID, let windowSet,
      case .issued(let producer) = windowSet.requestProducer(for: source)
    {
      return producer
    }

    return statusCenter.scriptSource(key: source.key, name: source.name, pane: source.pane)
  }

  /// Shows the pane's pending state while any capture of it, the user's or a program's, is running.
  func refreshCapturePending(of pane: NodeID) {
    paneArea.paneView(for: pane)?.capturePending = commands.screenshots.isPending(
      window: ObjectIdentifier(self), pane: pane)
  }

  /// A grant ended: its pending captures fail and its kept images are freed, and the notice it was
  /// allowed is spent.
  func programCapturesEnded(owner: GroupOwner) {
    let grant = AppletCaller(grant: owner.description)

    commands.screenshots.end(owner: grant)
    programCaptures.release(owner: grant)
    programCaptureNotices = programCaptureNotices.filter { $0.owner != owner }
  }

  /// A pane closed or changed control: its pending program captures fail and its kept images go.
  /// The captures of `keeping` stay, which is a driver's own capture of the pane it drives.
  func programCapturesEnded(pane: NodeID, keeping: AppletCaller? = nil) {
    commands.screenshots.endPrograms(window: ObjectIdentifier(self), pane: pane, keeping: keeping)
    programCaptures.release(pane: pane, keeping: keeping)
    refreshCapturePending(of: pane)
  }
}

/// Which pane and which grant a capture-failure notice was spent for.
struct ProgramCaptureNoticeKey: Hashable {
  let pane: NodeID
  let owner: GroupOwner
}
