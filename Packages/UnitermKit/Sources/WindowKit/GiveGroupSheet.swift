import AppKit

/// What Give Group asks before it gives a list of tabs too long for its menu item.
struct GiveGroupQuestion: Equatable {
  /// The controller's name, as the badge's menu writes it.
  let controller: String

  let offer: AdoptionRequestText.TabOffer
}

/// Shows the question and returns true when the user chose to give the group. Tests replace it.
typealias GiveGroupConfirmer =
  @MainActor (_ question: GiveGroupQuestion, _ window: NSWindow?) async -> Bool

/// The sheet that names every tab Give Group hands over. The tabs scroll above the buttons, so each
/// one can be read and the buttons stay in view however many there are.
@MainActor
enum GiveGroupSheet {
  static let present: GiveGroupConfirmer = { question, window in
    guard let window, window.isVisible else { return false }

    let alert = alert(for: question)

    return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
  }

  /// The alert the question shows. Cancel comes first, and takes Return and Escape, so a stray
  /// Return gives no tab the user has not scrolled to.
  static func alert(for question: GiveGroupQuestion) -> NSAlert {
    let alert = NSAlert()
    let size = NSSize(width: 420, height: 200)
    let scroll = NSScrollView(frame: NSRect(origin: .zero, size: size))
    let text = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))

    text.string = question.offer.listing
    text.isEditable = false
    text.isSelectable = true
    text.font = .preferredFont(forTextStyle: .body)
    text.textContainerInset = NSSize(width: 4, height: 4)
    text.isVerticallyResizable = true
    text.autoresizingMask = [.width]
    text.setAccessibilityIdentifier("give-group-tabs")
    text.setAccessibilityLabel("Tabs and panes this gives")

    scroll.documentView = text
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder

    alert.messageText = "Give the group to \(question.controller)?"
    alert.informativeText = "\(question.offer.count) Each is named below."
    alert.accessoryView = scroll
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Give Group")
    alert.buttons[0].keyEquivalent = "\r"
    alert.buttons[1].keyEquivalent = ""
    alert.window.setAccessibilityIdentifier("give-group-confirmation")

    // A button has one key, and Return is Cancel's, so a view of its own answers Escape for it.
    alert.layout()
    alert.window.contentView?.addSubview(EscapePresses(alert.buttons[0]))

    return alert
  }
}
