import AppKit
import AppletKit

/// Stands in for a page that cannot answer while no dialog card covers it, as when a pop-up's opener
/// waits in an alert in another tab. See `PageWaits`.
///
/// It draws nothing, so a sighted user still sees the page. It names the tab whose dialog waits and
/// says to select that tab, for VoiceOver and for a UI test. It takes the keyboard in the page's place
/// and edits nothing, so a key typed there reaches no page and no address bar.
///
/// Both of its questions are asked of the pane at each call, so it never holds state that can go
/// stale. It takes no click, since a click on the page area belongs to the page.
@MainActor
final class PageWaitNote: NSView {
  /// What keeps the page from answering, or nil while it answers.
  var block: () -> PageBlock? = { nil }

  /// Whether the note stands in for the page now: the page cannot answer and no card covers it.
  var standsIn: () -> Bool = { false }

  override init(frame: NSRect) {
    super.init(frame: frame)

    focusRingType = .none
    setAccessibilityIdentifier("browser-page-waits")
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not used")
  }

  /// What the note says about `block`. The note stands in only where no card covers the page, so
  /// a page under its own dialog has the card to say it.
  static func text(for block: PageBlock) -> String {
    switch block {
    case .ownDialog:
      return "This page waits on its own dialog."

    case .tab(let title):
      return
        "This page waits on a dialog in the tab \u{201C}\(title)\u{201D}. Select that tab to answer it."

    case .otherPane:
      return "This page waits on a dialog in a tab in another pane. Answer it there."
    }
  }

  override var acceptsFirstResponder: Bool { standsIn() }

  override func becomeFirstResponder() -> Bool { standsIn() }

  override var focusRingMaskBounds: NSRect { .zero }

  override func drawFocusRingMask() {}

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func isAccessibilityElement() -> Bool { true }

  override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

  override func accessibilityValue() -> Any? {
    block().map(Self.text(for:))
  }
}
