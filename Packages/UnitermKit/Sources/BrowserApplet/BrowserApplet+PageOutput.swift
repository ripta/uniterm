import AppKit
import AppletKit
import BrowserModel
import WebKit

/// PDF output and find in page, and the page settings a controller gives a tab.
///
/// A PDF and a find finish in WebKit later, so each replies at once with a handle. The result goes
/// into the same store a script's result does, and a capture-finished event names the handle. Both
/// need the pane capture power, which also reads the result.
///
/// WebKit renders a PDF in its own web content process and hands the finished document over, so the
/// app encodes nothing and holds the bytes as they came.
///
/// A page reports its own content size, so the number is untrusted, and the byte caps apply only
/// after WebKit has written the document. The size is cut to the same pixel limits as a full page
/// image before WebKit is asked. A page past them is cropped to its top left, never scaled and
/// never refused, and the capture-finished event says the PDF was cut.
extension BrowserApplet {
  private static let findTextBytes = 1024

  // MARK: PDF

  func pdf(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply {
    let owned = try ownedTab(of: command)
    let (_, handle) = try reserveOutput(for: command, on: owned)
    let web = owned.webView
    let capture = webCapture
    let limits = (pixels: capture.maximumPixels, side: capture.maximumSide)

    capture.contentSize(web) { [weak self] size in
      guard let self else { return }

      guard let size, size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
        case .success(let geometry) = FullPageGeometry.make(
          content: size, scale: 1, maximumPixels: limits.pixels, maximumSide: limits.side)
      else {
        finishOutput(
          handle, on: owned.id, command: "pdf",
          failure: Self.outputError("failed", "the page has no content to put in a PDF"))
        return
      }

      let rect = CGRect(
        x: 0, y: 0, width: max(geometry.rect.width, min(web.bounds.width, CGFloat(limits.side))),
        height: max(geometry.rect.height, min(web.bounds.height, CGFloat(limits.side))))

      capture.pdf(web, rect) { [weak self] data in
        guard let self else { return }

        guard let data, data.starts(with: Data("%PDF-".utf8)) else {
          finishOutput(
            handle, on: owned.id, command: "pdf",
            failure: Self.outputError("failed", "the page could not be written as a PDF"))
          return
        }

        finishOutput(
          handle, on: owned.id, command: "pdf", data: data, clamped: geometry.isClamped)
      }
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  // MARK: Find

  func find(_ command: ValidatedAppletCommand) throws(AppletCommandError) -> AppletCommandReply {
    let owned = try ownedTab(of: command)

    guard case .string(let text)? = command.arguments["text"], !text.isEmpty else {
      throw AppletCommandError(.badArgument, "the text to find is missing or empty")
    }

    let configuration = WKFindConfiguration()

    if case .bool(let flag)? = command.arguments["case-sensitive"] {
      configuration.caseSensitive = flag
    }

    if case .bool(let flag)? = command.arguments["backwards"] { configuration.backwards = flag }

    configuration.wraps = true

    if case .bool(let flag)? = command.arguments["wraps"] { configuration.wraps = flag }

    let (_, handle) = try reserveOutput(for: command, on: owned)
    let kind = command.callerKind

    owned.webView.find(text, configuration: configuration) { [weak self] result in
      guard let self else { return }

      do {
        let data = try ResultText.write(
          .object(["match-found": .bool(result.matchFound)]), as: kind, maxBytes: 4096)

        finishOutput(handle, on: owned.id, command: "find", data: data)
      } catch {
        finishOutput(
          handle, on: owned.id, command: "find",
          failure: Self.outputError("failed", "the result could not be written"))
      }
    }

    return .immediate(.object(["handle": .string(handle)]))
  }

  // MARK: Handles

  /// Checks that the page can answer, and reserves the handle its answer is read under. A page whose
  /// content process serves a waiting dialog never completes either call until the dialog is
  /// answered, so it is refused here by the rule a capture uses, naming the waiting tab as much as
  /// the caller may be told.
  private func reserveOutput(for command: ValidatedAppletCommand, on tab: BrowserTab)
    throws(AppletCommandError) -> (AppletCaller, String)
  {
    guard let caller = command.caller else {
      throw AppletCommandError(.permissionMissing, "the \(command.name) command needs a grant")
    }

    if let block = pageBlock(of: tab, for: caller) {
      throw AppletCommandError(.failed, Self.outputRefusal(block))
    }

    guard tab.webView.url != nil else {
      throw AppletCommandError(.failed, "the tab has loaded nothing yet")
    }

    let handle = try results.reserve(owner: caller, tab: tab.id, kind: command.callerKind)

    resultPowers[handle] = .paneCapture
    pendingOutputs[handle] = (tab.id, command.name)

    return (caller, handle)
  }

  /// Why a PDF or a find was refused on a page that waits, and where its dialog is answered.
  private static func outputRefusal(_ block: PageBlock) -> String {
    switch block {
    case .ownDialog:
      return
        "the page waits on a dialog of its own, and WebKit does not answer until the dialog is "
        + "answered. Answer it, and retry"

    case .tab, .otherPane:
      return block.reason + ", and WebKit does not answer until that dialog is answered. Answer "
        + "it there, and retry"
    }
  }

  private func finishOutput(
    _ handle: String, on tab: AppletTabID, command: String, data: Data, clamped: Bool = false
  ) {
    pendingOutputs[handle] = nil

    guard !closed, results.holds(handle) else { return }

    let size = results.complete(handle, with: data)

    recordOutput(handle, on: tab, command: command, size: size, clamped: clamped)
  }

  private func finishOutput(
    _ handle: String, on tab: AppletTabID, command: String, failure: JSONValue
  ) {
    pendingOutputs[handle] = nil

    guard !closed, results.holds(handle) else { return }

    results.fail(handle, with: failure)
    recordOutput(handle, on: tab, command: command, size: nil)
  }

  private func recordOutput(
    _ handle: String, on tab: AppletTabID, command: String, size: Int?, clamped: Bool = false
  ) {
    var fields: [String: JSONValue] = [
      "handle": .string(handle), "command": .string(command),
      "size": .number(Double(size ?? 0)), "error": .bool(size == nil),
    ]

    if clamped { fields["clamped"] = .bool(true) }

    eventHub.record(.captureFinished, fields, on: tab)
  }

  /// Fails every PDF and find still waiting on a tab whose page process ended, since WebKit may
  /// never complete them.
  func failPendingOutputs(on tab: AppletTabID) {
    for (handle, pending) in pendingOutputs where pending.tab == tab {
      finishOutput(
        handle, on: tab, command: pending.command,
        failure: Self.outputError("interrupted", "the page ended before the call finished"))
    }
  }

  private nonisolated static func outputError(_ kind: String, _ message: String) -> JSONValue {
    .object(["kind": .string(kind), "message": .string(message)])
  }

  // MARK: Page settings

  func setPageSettings(_ command: ValidatedAppletCommand) throws(AppletCommandError)
    -> AppletCommandReply
  {
    let owned = try ownedTab(of: command)
    var settings = owned.pageSettings
    var changed = false

    if case .string(let agent)? = command.arguments["user-agent"] {
      guard PageSettings.isHeaderText(agent) else {
        throw AppletCommandError(
          .badArgument, "the user agent must be printable ASCII with no line break")
      }

      settings.userAgent = agent.isEmpty ? nil : agent
      changed = true
    }

    if case .number(let zoom)? = command.arguments["zoom"] {
      settings.zoom = zoom
      changed = true
    }

    if case .bool(let flag)? = command.arguments["print-media"] {
      settings.printMedia = flag
      changed = true
    }

    guard changed else {
      throw AppletCommandError(
        .badArgument, "name at least one of user-agent, zoom, and print-media to change")
    }

    owned.setPageSettings(settings)

    return .immediate(
      .object([
        "user-agent": .string(settings.userAgent ?? ""), "zoom": .number(settings.zoom),
        "print-media": .bool(settings.printMedia),
      ]))
  }
}
