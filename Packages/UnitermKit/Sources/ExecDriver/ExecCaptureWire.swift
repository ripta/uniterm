import AppletKit

/// What a capture frame shows of its pane, as the wire spells it.
public enum ExecCaptureTarget: String, Sendable, Equatable {
  /// The selected tab's content alone.
  case content

  /// The whole applet view, with the applet's own chrome.
  case pane

  /// The whole document of a page, past what the viewport shows.
  case fullPage = "full-page"
}

/// The reasons a capture's error carries beside its code, and the one code each rides on.
///
/// A reason names why. A driver that does not know one acts on the code, which says whether
/// anything could be tried again. The capture's own reasons are UTERM's published capture reasons,
/// which only grow. The rest belong to the exec wire.
public enum ExecCaptureReasons {
  /// The run's authority ended while the capture or its read waited: the user revoked the driver,
  /// the run or the pane ended, or the target lost the control the capture needed. Nothing more
  /// comes from the handle.
  public static let ended = "ended"

  /// The user answered the capture's question with Deny.
  public static let denied = "denied"

  /// The code a capture reason rides on. The switch has no default, so a new reason cannot ship
  /// without a code.
  public static func code(of reason: CaptureReason) -> AppletCommandError.Code {
    switch reason {
    case .unselectedTab, .paneHidden, .windowMinimized, .unsupportedContent, .outsideTabScope,
      .outsideReadScope:
      return .refused

    case .unknownTab:
      return .notFound

    case .noContent, .tooLarge, .renderFailed, .timedOut, .cancelled, .pageBlocked,
      .tilesUnavailable:
      return .failed
    }
  }

  /// Every pair of reason and code the wire sends, for the documentation and its test.
  public static var pairs: [(reason: String, code: AppletCommandError.Code)] {
    CaptureReason.allCases.map { ($0.rawValue, code(of: $0)) } + [
      (ended, .refused), (denied, .refused),
    ]
  }
}
