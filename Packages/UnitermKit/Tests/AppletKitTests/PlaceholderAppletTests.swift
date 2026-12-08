import AppKit
import AppletTestSupport
import XCTest

@testable import AppletKit

@MainActor
final class PlaceholderAppletTests: XCTestCase {
  /// The width a placeholder gets in a pane at the window's 200 point minimum.
  private static let narrow: CGFloat = 196

  private func applet(type: String = "synthetic-future-applet") -> PlaceholderApplet {
    PlaceholderApplet(
      keeping: AppletDescription(type: type, version: 1, payload: .null),
      reason: "This version of uniterm does not know how to open it. It is kept as it was.")
  }

  private func descendants<View: NSView>(of view: NSView, as kind: View.Type) -> [View] {
    view.subviews.flatMap { sub -> [View] in
      ((sub as? View).map { [$0] } ?? []) + descendants(of: sub, as: kind)
    }
  }

  /// Puts the view in a window at the narrow width, as a pane holds it, and lays it out. The
  /// caller keeps the window for as long as it reads the view.
  private func placeNarrow(_ view: NSView) -> NSWindow {
    let frame = NSRect(x: 0, y: 0, width: Self.narrow, height: 500)
    let container = NSView(frame: frame)
    let window = NSWindow(
      contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)

    window.contentView = container
    view.frame = frame
    container.addSubview(view)
    container.layoutSubtreeIfNeeded()

    return window
  }

  /// Catches a line that is cut off in a narrow pane. A review screenshot showed the heading end at
  /// "This pane could not be res" and a long "Saved as" line end mid-word.
  ///
  /// Each label's text is laid out again here at the label's own width, and must need no more room
  /// than the label has. It cannot prove how the text looks, which the screenshot review judges.
  func testEveryLineShowsWholeInAPaneAtTheMinimumWidth() throws {
    // The second type has no hyphen or space to break at, so it must break inside the word.
    for type in ["synthetic-future-applet", "syntheticfutureappletwithaverylongname"] {
      try assertEveryLineShowsWhole(type: type)
    }
  }

  private func assertEveryLineShowsWhole(type: String) throws {
    let applet = applet(type: type)
    let view = applet.view
    let window = placeNarrow(view)

    defer { window.contentView = nil }

    XCTAssertEqual(view.frame.width, Self.narrow)

    let labels = descendants(of: view, as: NSTextField.self)

    XCTAssertEqual(labels.count, 3)

    for label in labels {
      let font = try XCTUnwrap(label.font)
      let needed = (label.stringValue as NSString).boundingRect(
        with: NSSize(width: label.frame.width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      let oneLine = (label.stringValue as NSString).size(withAttributes: [.font: font])

      XCTAssertLessThanOrEqual(
        label.convert(label.bounds, to: view).maxX, view.bounds.maxX,
        "'\(label.stringValue)' runs past the pane's edge")
      XCTAssertLessThanOrEqual(
        ceil(needed.height), label.frame.height + 1,
        "'\(label.stringValue)' needs \(needed.height) points of height and has \(label.frame.height)"
      )

      if oneLine.width > label.frame.width {
        XCTAssertNotEqual(
          label.maximumNumberOfLines, 1, "'\(label.stringValue)' is wider than its one line")
        XCTAssertTrue(
          label.cell?.wraps == true,
          "'\(label.stringValue)' is wider than its label and cannot wrap")
      }
    }
  }

  /// Catches a type name from the layout file that grows the placeholder without bound. The name is
  /// whatever the file held, so a very long one is cut after a few lines and stays inside the pane.
  func testAVeryLongSavedTypeStaysInsideThePane() {
    let applet = applet(type: String(repeating: "long-type-", count: 400))
    let view = applet.view
    let window = placeNarrow(view)

    defer { window.contentView = nil }

    XCTAssertEqual(view.frame.width, Self.narrow)

    for sub in descendants(of: view, as: NSView.self) where sub is NSControl {
      let frame = sub.convert(sub.bounds, to: view)

      XCTAssertTrue(view.bounds.contains(frame), "\(sub) at \(frame) leaves the pane")
    }
  }

  /// Catches a Close Pane button that does nothing, or one that closes by a route of its own. The
  /// button tells the host the pane is done, and the host closes it like any other pane.
  func testTheCloseButtonTellsTheHostThePaneIsDone() throws {
    let applet = applet()
    let host = RecordingHost()

    applet.host = host

    let button = try XCTUnwrap(descendants(of: applet.view, as: NSButton.self).first)

    XCTAssertEqual(button.title, "Close Pane")
    XCTAssertFalse(host.exited)

    button.performClick(nil)

    XCTAssertTrue(host.exited)
  }

  /// Catches a placeholder that tells the panel nothing of why it exists. The reason is the one
  /// value shown nowhere else, and the kept type and size come with it. A tab ID answers nothing,
  /// and two reads are equal, so an unchanged poll draws nothing.
  func testItPublishesWhyItWasNotRestored() {
    let kept = AppletDescription(
      type: "synthetic-future-applet", version: 7, payload: .null, verbatim: Data([1, 2, 3]))
    let placeholder = PlaceholderApplet(keeping: kept, reason: "Too new.")
    let sections = placeholder.inspectionSections()

    XCTAssertEqual(sections.map(\.id), ["placeholder"])
    XCTAssertEqual(
      sections[0].fields.map(\.id), ["reason", "kept-type", "kept-version", "kept-bytes"])
    XCTAssertEqual(
      sections[0].fields.map(\.value),
      [.text("Too new."), .text("synthetic-future-applet"), .text("7"), .text("3")])
    XCTAssertEqual(placeholder.inspectionSections(), sections)
    XCTAssertEqual(placeholder.inspectionSections(of: AppletTabID(epoch: 0, serial: 0)), [])
    XCTAssertEqual(placeholder.inspectionSections(of: placeholder.publishedTabs.selected), [])
  }
}
