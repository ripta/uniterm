import AppKit

/// Where keyboard focus was when the palette opened.
enum PaletteFocus {
  /// True when `responder` sits in the content of an applet, whose view is `content`, and is not a
  /// text field or the editor behind one. A find field, a rename field, and a sheet's field all
  /// are, so a controller's commands never list while the user types into one of them.
  @MainActor
  static func isContent(_ responder: NSResponder?, of content: NSView) -> Bool {
    guard let view = responder as? NSView, view === content || view.isDescendant(of: content)
    else { return false }

    if let text = view as? NSTextView, text.isFieldEditor { return false }

    return !(view is NSTextField)
  }
}
