import AppKit
import AppletKit
import TerminalSurface

/// The REPL captures its terminal through the session, as the terminal applet does. It has one
/// tab that is the whole pane, so the tab and the pane are the same image: the terminal, and the
/// strip under it that shows when the helper has ended or is suspended.
///
/// A capture while no helper runs shows what the pane shows, which is the strip's message.
extension ReplApplet: PaneCapturing, TabScoping {
  /// The REPL counts as one tab for every caller. Whether a program may reach the pane at all is the
  /// host's rule, and nothing inside the pane is owned apart from it.
  public func tabScope(of caller: CaptureCaller) -> Set<AppletTabID> {
    [tabID]
  }

  public func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    guard request.target != .fullPage else {
      completion(.failure(CaptureFailure(.unsupportedContent)))
      return
    }

    if let named = request.tab, named != tabID {
      completion(.failure(CaptureFailure(.noContent)))
      return
    }

    if let refusal = request.scopeRefusal(shown: [tabID], scope: tabScope(of: request.caller)) {
      completion(.failure(refusal))
      return
    }

    guard let session else {
      let drawn = ViewCapture.image(of: view, scale: request.scale)

      completion(drawn.map { CapturedImage(image: $0, scale: request.scale) })
      return
    }

    session.captureFrame { [weak self] result in
      guard let self, self.session === session else {
        completion(.failure(CaptureFailure(.renderFailed)))
        return
      }

      switch result {
      case .failure(let failure):
        completion(.failure(Self.failure(for: failure)))

      case .success(let frame):
        let drawn = ViewCapture.image(
          of: self.view, laying: frame.image, over: session.view, scale: request.scale)

        completion(drawn.map { CapturedImage(image: $0, scale: request.scale) })
      }
    }
  }

  private static func failure(for failure: TerminalFrameFailure) -> CaptureFailure {
    switch failure {
    case .empty: return CaptureFailure(.noContent)
    case .failed: return CaptureFailure(.renderFailed)
    case .tooLarge: return CaptureFailure(.tooLarge)
    case .unsupported: return CaptureFailure(.unsupportedContent)
    }
  }
}
