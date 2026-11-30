import WebKit

/// What a controller changed about how a tab's page renders and identifies itself.
///
/// The settings live on the tab, not on the saved layout, so a relaunch and an undo never bring
/// them back. A tab applies them to every web view it builds while the run lives, and drops them
/// when the run ends, before any rebuild.
struct PageSettings: Equatable, Sendable {
  /// The user agent a page sees, or nil for the browser's own.
  var userAgent: String?

  /// The page zoom, where 1 is the page's own size.
  var zoom = 1.0

  /// Whether the page matches print media queries instead of screen ones.
  var printMedia = false

  static let `default` = PageSettings()

  static let zoomRange = 0.25...5.0
  static let userAgentBytes = 512

  var isDefault: Bool { self == .default }

  /// Whether `text` can be sent as a header value: printable ASCII with no line breaks.
  static func isHeaderText(_ text: String) -> Bool {
    text.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
  }

  @MainActor
  func apply(to view: WKWebView) {
    view.customUserAgent = userAgent
    view.pageZoom = CGFloat(zoom)
    view.mediaType = printMedia ? "print" : nil
  }
}
