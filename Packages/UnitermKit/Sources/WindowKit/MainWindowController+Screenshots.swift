import AppKit
import AppletKit
import PaneModel

/// What a screenshot command does with the capture.
enum ScreenshotAction {
  case copy
  case save
}

extension MainWindowController {
  /// The applet of a pane when it can capture. Nil for an applet that has no screenshot.
  func capturingApplet(in pane: NodeID) -> (any PaneCapturing)? {
    paneArea.applet(for: pane) as? any PaneCapturing
  }

  /// Captures the pane or its selected tab, and copies the PNG or saves it. A second capture of the
  /// same pane while one is pending is refused with a notice. Nothing here moves the keyboard
  /// focus.
  func takeScreenshot(of pane: NodeID, target: CaptureTarget, action: ScreenshotAction) {
    guard let applet = capturingApplet(in: pane) else {
      postCommandUnavailable(for: "Screenshot")
      return
    }

    let service = commands.screenshots
    let key = ScreenshotService.Key(window: ObjectIdentifier(self), pane: pane)
    let name = screenshotName(of: applet, target: target)
    let fallback = appletTypes.first { $0.typeID == applet.typeID }?.displayName ?? applet.typeID
    let planned = action == .save ? service.plannedSave(title: name, fallback: fallback) : nil
    let frame = paneArea.paneView(for: pane)

    frame?.onCancelCapture = { [weak self] in self?.cancelScreenshot(of: pane) }

    let request = CaptureRequest(
      target: target, state: screenshotState(of: applet),
      scale: window?.backingScaleFactor ?? 2)

    let started = service.begin(
      key, applet: applet, request: request, copies: action == .copy,
      pendingChanged: { [weak self] _ in self?.refreshCapturePending(of: pane) },
      finish: { [weak self] outcome, turn in
        self?.finishScreenshot(
          outcome, turn: turn, name: name, action: action, planned: planned)
      })

    if started == .busy {
      statusCenter.post(
        level: .info,
        text: "A screenshot of \u{201C}\(name)\u{201D} is already being taken. Cancel it first.")
    }
  }

  func cancelScreenshot(of pane: NodeID) {
    commands.screenshots.cancelAll(window: ObjectIdentifier(self), pane: pane)
  }

  private func finishScreenshot(
    _ outcome: ScreenshotOutcome, turn: ScreenshotCopyTurn, name: String, action: ScreenshotAction,
    planned: ScreenshotPlannedSave?
  ) {
    let service = commands.screenshots

    switch outcome {
    case .ended:
      return

    case .failed(let failure):
      guard failure.reason != .cancelled else { return }

      statusCenter.post(
        level: .warning, text: "No screenshot of \u{201C}\(name)\u{201D}: \(failure.message)")

    case .png(let data, let isClamped, _):
      switch action {
      case .copy:
        service.deliverCopy(
          data, turn: turn,
          skipped: { [weak self] in
            self?.statusCenter.post(
              level: .warning,
              text: "Nothing was copied. The clipboard changed while the screenshot of "
                + "\u{201C}\(name)\u{201D} was being taken.")
          },
          written: { [weak self] in
            self?.postScreenshotDone(
              "Copied a screenshot of \u{201C}\(name)\u{201D}.", isClamped: isClamped)
          })

      case .save:
        guard let planned else { return }

        let id = UUID()

        screenshotLookups[id] = Task { [weak self] in
          guard let self else { return }

          let (request, notice) = await service.saveRequest(for: planned, in: directories)

          screenshotLookups[id] = nil

          // A window that closed while its folder was looked up gets no panel.
          guard !panesClosed, !Task.isCancelled else { return }

          if let notice { statusCenter.post(level: .info, text: notice) }

          if let url = await service.save(data, request: request, over: window) {
            postScreenshotDone(
              "Saved a screenshot as \u{201C}\(url.lastPathComponent)\u{201D}.",
              isClamped: isClamped)
          }
        }
      }
    }
  }

  /// Says a screenshot is done. An image that was cut to fit the size limit says so, as a warning,
  /// so a cut page never reads as a plain success.
  private func postScreenshotDone(_ text: String, isClamped: Bool) {
    guard isClamped else {
      statusCenter.post(level: .info, text: text)
      return
    }

    let cut =
      "The page was too large to capture whole, so the image stops where the limit was reached."

    statusCenter.post(level: .warning, text: "\(text) \(cut)")
  }

  /// The title a capture is named by: the selected tab's for a tab or full page capture, and the
  /// pane's for a pane capture.
  func screenshotName(of applet: any Applet, target: CaptureTarget) -> String {
    guard target != .pane else { return applet.title }

    let tabs = applet.publishedTabs

    return tabs.all.first { $0.id == tabs.selected }?.title ?? applet.title
  }

  func screenshotState(of applet: any Applet) -> CaptureViewState {
    let view = applet.view

    if window?.isMiniaturized == true { return .minimized }

    if view.window == nil || view.isHiddenOrHasHiddenAncestor { return .hidden }

    return .showing
  }
}
