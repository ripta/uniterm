import XCTest

/// The labels of the command stripes in a window, top to bottom, or nil when the window could not be
/// read.
///
/// All of them come from one snapshot. A query bound by index counts the stripes, then finds each one
/// again to read it. Output that scrolls a stripe away between the two fails the test, though the app
/// did nothing wrong.
@MainActor
func commandStripeLabels(in window: XCUIElement) -> [String]? {
  guard let root = try? window.snapshot() else { return nil }

  var labels: [String] = []
  var pending: [any XCUIElementSnapshot] = [root]

  while let element = pending.popLast() {
    if element.identifier == "terminal-command-stripe" { labels.append(element.label) }

    pending.append(contentsOf: element.children.reversed())
  }

  return labels
}
