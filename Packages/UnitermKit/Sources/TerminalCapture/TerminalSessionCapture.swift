import AppletKit
import TerminalSurface

extension CaptureFailure {
  /// The refusal that a session's frame failure stands for. A terminal pane and the REPL both
  /// capture through a session, so they share one reading of why it gave no frame.
  public init(_ failure: TerminalFrameFailure) {
    switch failure {
    case .empty: self.init(CaptureReason.noContent)
    case .failed: self.init(CaptureReason.renderFailed)
    case .tooLarge: self.init(CaptureReason.tooLarge)
    case .unsupported: self.init(CaptureReason.unsupportedContent)
    }
  }
}

/// The capture route shared by the applets that show a terminal session.
@MainActor
public enum TerminalSessionCapture {
  /// Draws `session`'s current frame and hands it back as a result in the capture vocabulary. The
  /// frame is dropped for `renderFailed` when `isCurrent` is false on return, which means the pane
  /// went away or moved to another session while the frame was drawn. The completion runs once on
  /// the main actor.
  public static func frame(
    of session: any TerminalSession,
    isCurrent: @escaping @MainActor () -> Bool,
    completion: @escaping @MainActor (Result<TerminalFrame, CaptureFailure>) -> Void
  ) {
    session.captureFrame { result in
      guard isCurrent() else {
        completion(.failure(CaptureFailure(.renderFailed)))
        return
      }

      completion(result.mapError { CaptureFailure($0) })
    }
  }
}
