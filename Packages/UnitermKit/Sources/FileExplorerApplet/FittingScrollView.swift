import AppKit

/// Fills itself with `content`, and scrolls it once it is taller than the view, so that a small
/// pane still reaches all of it. `content` is flipped, and its own constraints say how tall it needs
/// to be.
final class FittingScrollView: NSScrollView {
  init(content: NSView) {
    super.init(frame: .zero)

    drawsBackground = false
    hasVerticalScroller = true
    autohidesScrollers = true

    content.translatesAutoresizingMaskIntoConstraints = false
    documentView = content

    // No taller than the view while it needs no more.
    let fitting = content.heightAnchor.constraint(equalTo: contentView.heightAnchor)
    fitting.priority = .defaultLow

    NSLayoutConstraint.activate([
      content.topAnchor.constraint(equalTo: contentView.topAnchor),
      content.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      content.heightAnchor.constraint(greaterThanOrEqualTo: contentView.heightAnchor),
      fitting,
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }
}
