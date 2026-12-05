import AppKit
import AppletKit
import ControllerPackage
import ExecDriver
import PaneModel

// MARK: A driver's capture

extension MainWindowController {
  /// The detail a capture's Pending Requests row carries: the pane, what it shows, and what the
  /// power reads. The pane's title is the applet's own text, so it is escaped as the launch prompt
  /// escapes a name.
  static func driverCaptureDetail(
    driver: String, pane: String, of kind: ExecCaptureTarget
  ) -> String {
    let shows: String

    switch kind {
    case .content: shows = "the content of a tab"
    case .pane: shows = "the whole pane"
    case .fullPage: shows = "the full page of a tab"
    }

    return "The driver \(driver) asks to capture \(shows) of the pane "
      + "\u{201C}\(LaunchApprovalText.escaped(pane))\u{201D}. A capture reads whatever the pane "
      + "shows."
  }

  /// Answers a driver's capture, its read of a kept capture, and its discard of one.
  func driverAskedCapture(
    _ request: ExecDriverChannel.HostRequest, attachment: ExecAttachment, run: UInt64,
    pane: NodeID, owner: GroupOwner, drives: @escaping @MainActor () -> Bool,
    reply: @escaping ControlDispatcher.Reply
  ) {
    switch request {
    case .capture(let identity, let kind, let tab):
      driverCaptured(
        identity, of: kind, tab: tab, attachment: attachment, run: run, pane: pane, owner: owner,
        drives: drives, reply: reply)

    case .readResult(let handle, let offset):
      driverReadCapture(handle, offset: offset, owner: owner, reply: reply)

    case .discard(let handle):
      do {
        try programCaptures.discard(handle, by: Self.captureGrant(of: owner), kind: .driver)
        reply(.success(.object([:])))
      } catch {
        reply(.failure(error))
      }

    default:
      reply(.failure(AppletCommandError(.failed, "not a capture request")))
    }
  }

  /// The grant a run's captures and their handles belong to. It is the group owner's, which ends
  /// with a revoke and with the run, and which a browser tab the run opened is marked with.
  static func captureGrant(of owner: GroupOwner) -> AppletCaller {
    AppletCaller(grant: owner.description)
  }

  /// A read needs the handle and nothing else. The run's standing power is not asked, since a
  /// capture the user allowed once is read after the power is gone. A revoke or the run's end frees
  /// every handle, so a read after either finds none.
  private func driverReadCapture(
    _ handle: String, offset: Int, owner: GroupOwner, reply: ControlDispatcher.Reply
  ) {
    do {
      switch try programCaptures.read(
        handle, by: Self.captureGrant(of: owner), kind: .driver, offset: offset)
      {
      case .chunk(let data, let at):
        reply(
          .success(
            .object(["data": .string(data.base64EncodedString()), "offset": .number(Double(at))])))

      case .pending:
        reply(.failure(AppletCommandError(.failed, "the capture has not finished")))

      case .failed(let error):
        var message = "the result was refused"

        if case .object(let fields) = error, case .string(let text)? = fields["message"] {
          message = text
        }

        reply(.failure(AppletCommandError(.failed, message)))
      }
    } catch {
      reply(.failure(error))
    }
  }

  private func driverCaptured(
    _ identity: String, of kind: ExecCaptureTarget, tab tabIdentity: String?,
    attachment: ExecAttachment, run: UInt64, pane: NodeID, owner: GroupOwner,
    drives: @escaping @MainActor () -> Bool, reply: @escaping ControlDispatcher.Reply
  ) {
    if let refusal = attachment.undeclaredRefusal(of: .paneCapture) {
      return reply(.failure(refusal))
    }

    if kind == .pane, tabIdentity != nil {
      return reply(
        .failure(
          AppletCommandError(
            .badArgument, "A pane capture names a pane, and no tab. Leave tab out.")))
    }

    if kind != .pane, tabIdentity == nil {
      return reply(
        .failure(
          AppletCommandError(
            .badArgument,
            "A content or full-page capture names a tab. Find one with a find, and name it in tab."
          )))
    }

    guard !attachment.revoked else {
      return reply(
        .failure(
          Self.captureEnded("You revoked this driver. It needs a new run to capture a pane.")))
    }

    guard case .pane(scriptWindowID, let member)? = placeIdentities.place(of: identity) else {
      return reply(.failure(captureNotAPane(identity)))
    }

    if member == pane {
      guard contains(pane: pane) else {
        return reply(.failure(AppletCommandError(.notFound, ExecDriverChannel.noSuchPlace)))
      }
    } else {
      switch driverMemberRefusal(member, as: owner) {
      case .notMember:
        return reply(.failure(AppletCommandError(.notFound, ExecDriverChannel.noSuchPlace)))

      case .disconnected:
        return reply(
          .failure(
            AppletCommandError(
              .refused, "The pane is disconnected. The user must enable remote control on it.")))

      case nil:
        break
      }
    }

    guard let applet = capturingApplet(in: member) else {
      return reply(
        .failure(
          Self.captureError(
            ProgramCaptureFailure(
              .refused, reason: .unsupportedContent, "this pane's applet cannot be captured."))))
    }

    if kind == .fullPage, !applet.capturesFullPage {
      return reply(
        .failure(Self.captureError(ProgramCaptureFailure(CaptureFailure(.unsupportedContent)))))
    }

    var tab: AppletTabID?

    if let tabIdentity {
      guard case .tab(scriptWindowID, member, let named)? = placeIdentities.place(of: tabIdentity),
        applet.publishedTabs.contains(named)
      else {
        return reply(
          .failure(Self.captureError(ProgramCaptureFailure(CaptureFailure(.unknownTab)))))
      }

      tab = named
    }

    let target: CaptureTarget

    switch kind {
    case .content: target = .tab
    case .pane: target = .pane
    case .fullPage: target = .fullPage
    }

    let start: @MainActor (_ once: Bool) -> Void = {
      [weak self, weak attachment, weak applet] once in
      guard let self, let attachment, let applet else {
        return reply(.failure(Self.captureEnded("the pane closed")))
      }

      startDriverCapture(
        target, tab: tab, member: member, applet: applet, once: once, attachment: attachment,
        run: run, pane: pane, owner: owner, drives: drives, reply: reply)
    }

    if attachment.capturePower {
      return start(false)
    }

    if isRemembered(.paneCapture, attachment: attachment, run: run) {
      attachment.captureRemembered = true

      return start(false)
    }

    askDriver(
      power: .paneCapture,
      detail: Self.driverCaptureDetail(
        driver: attachment.program, pane: applet.title, of: kind),
      attachment: attachment, run: run, pane: pane, drives: drives,
      grant: { [weak self] in
        $0.capturePower = true
        self?.refreshControlMarks()
      },
      proceed: start,
      reasons: AskReasons(denied: ExecCaptureReasons.denied, withdrawn: ExecCaptureReasons.ended),
      reply: reply)
  }

  /// Starts the capture once the power allows it. The completion checks the run's authority again,
  /// since the PNG lands later and the user may have revoked the driver, or the target may have
  /// left the run's groups, meanwhile.
  private func startDriverCapture(
    _ target: CaptureTarget, tab: AppletTabID?, member: NodeID, applet: any PaneCapturing,
    once: Bool, attachment: ExecAttachment, run: UInt64, pane: NodeID, owner: GroupOwner,
    drives: @escaping @MainActor () -> Bool, reply: @escaping ControlDispatcher.Reply
  ) {
    let isAnchor = member == pane
    let generation = control(of: member).generation

    let stillAllowed: @MainActor () -> ProgramCaptureFailure? = {
      [weak self, weak attachment, weak applet] in
      guard let self, let attachment, let applet else {
        return ProgramCaptureFailure(.ended, "uniterm is quitting")
      }

      guard drives(), attachment.owner == owner else {
        return ProgramCaptureFailure(.ended, "the driver no longer drives this pane")
      }

      guard !attachment.revoked else {
        return ProgramCaptureFailure(.ended, "you revoked this driver")
      }

      guard
        once || attachment.capturePower
          || isRemembered(.paneCapture, attachment: attachment, run: run)
      else {
        return ProgramCaptureFailure(.ended, "the capture permission ended")
      }

      guard contains(pane: member), paneArea.applet(for: member) === applet else {
        return ProgramCaptureFailure(.ended, "the pane closed")
      }

      // The anchor counts whatever its mode is. A member must still be one of the run's, and still
      // under the control it had when the capture was sent.
      guard !isAnchor else { return nil }

      guard driverMemberRefusal(member, as: owner) == nil else {
        return ProgramCaptureFailure(
          .ended, "the pane left the driver's groups or is no longer remote-controlled")
      }

      guard control(of: member).generation == generation else {
        return ProgramCaptureFailure(
          .ended, "the pane's control changed after the capture was sent")
      }

      return nil
    }

    let caller = CaptureCaller(
      identity: Self.captureGrant(of: owner), sourceTab: nil, access: attachment.readAccess)

    captureForProgram(
      pane: member, tab: tab, target: target, caller: caller, requester: owner,
      source: .driver { [weak attachment] text in attachment?.channel?.post(warning: text) },
      kind: .driver, stillAllowed: stillAllowed,
      completion: { outcome in
        switch outcome {
        case .failure(let failure):
          reply(.failure(Self.captureError(failure)))

        case .success(let result):
          reply(
            .success(
              .object([
                "handle": .string(result.handle), "size": .number(Double(result.size)),
                "clamped": .bool(result.clamped), "scale": .number(result.scale),
              ])))
        }
      })
  }

  private static func captureEnded(_ text: String) -> AppletCommandError {
    captureError(ProgramCaptureFailure(.ended, text))
  }

  private func captureNotAPane(_ identity: String) -> AppletCommandError {
    switch placeIdentities.place(of: identity) {
    case .window?, .tab?:
      return AppletCommandError(
        .badArgument,
        "The pane key names a window or a tab. Name the pane, and give a tab in tab.")

    default:
      return AppletCommandError(.notFound, ExecDriverChannel.noSuchPlace)
    }
  }

  /// A capture's failure as the exec wire sends it: the code its reason rides on, and the reason.
  /// A failure with no reason of its own rides the code its kind has. One that ended a run's
  /// authority carries the `ended` reason.
  static func captureError(_ failure: ProgramCaptureFailure) -> AppletCommandError {
    if let reason = failure.reason {
      return AppletCommandError(
        ExecCaptureReasons.code(of: reason), failure.text, reason: reason.rawValue)
    }

    switch failure.kind {
    case .refused: return AppletCommandError(.refused, failure.text)
    case .notFound: return AppletCommandError(.notFound, failure.text)
    case .failed: return AppletCommandError(.failed, failure.text)
    case .busy: return AppletCommandError(.busy, failure.text)
    case .ended:
      return AppletCommandError(.refused, failure.text, reason: ExecCaptureReasons.ended)
    }
  }
}
