import AppKit

/// A button that offers a way out in place of a pane's content. It refuses first responder and has
/// no key equivalent, so a key typed at the pane never presses it.
public final class PaneActionButton: NSButton {
  private var onPress: (() -> Void)?

  public convenience init(title: String, identifier: String, action: @escaping () -> Void) {
    self.init(frame: .zero)

    self.title = title
    bezelStyle = .rounded
    refusesFirstResponder = true
    onPress = action
    target = self
    self.action = #selector(pressed(_:))
    setAccessibilityIdentifier(identifier)
  }

  @objc private func pressed(_ sender: Any?) {
    onPress?()
  }
}
