import AppKit
import Theme

/// The pane of a viewer with tabs: the shared tab bar, and the view of the selected tab below it.
///
/// The bar takes no room while the pane has one tab. Only the selected tab's view is in the
/// hierarchy, so a viewer's element identifiers name one element, and a hidden tab's view keeps its
/// scroll and selection without drawing.
@MainActor
public final class ViewerTabContainerView: NSView {
  public let tabBar = AppletTabBar()

  private var tabBarHeight: NSLayoutConstraint?
  private var body: NSView?

  // AppKit reads this off the main thread while it converts the frames of dragged rows.
  public override nonisolated var isFlipped: Bool { true }

  public override init(frame: NSRect) {
    super.init(frame: frame)

    tabBar.translatesAutoresizingMaskIntoConstraints = false
    tabBar.isHidden = true

    addSubview(tabBar)

    let height = tabBar.heightAnchor.constraint(equalToConstant: 0)
    tabBarHeight = height

    NSLayoutConstraint.activate([
      tabBar.topAnchor.constraint(equalTo: topAnchor),
      tabBar.leadingAnchor.constraint(equalTo: leadingAnchor),
      tabBar.trailingAnchor.constraint(equalTo: trailingAnchor),
      height,
    ])
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// The view below the bar now.
  public var shown: NSView? { body }

  /// The size the view below the bar takes, which a view that is not shown is given too, so it can
  /// work out how large it would draw.
  public var bodySize: CGSize {
    CGSize(width: bounds.width, height: max(0, bounds.height - (tabBarHeight?.constant ?? 0)))
  }

  /// Called after the container lays out, as when its size or the bar's height changes.
  public var onLayout: (() -> Void)?

  public override func layout() {
    super.layout()
    onLayout?()
  }

  /// Puts `view` below the bar in place of the one shown before.
  public func show(_ view: NSView) {
    guard view !== body else { return }

    body?.removeFromSuperview()
    body = view

    view.translatesAutoresizingMaskIntoConstraints = false
    addSubview(view)

    NSLayoutConstraint.activate([
      view.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
      view.leadingAnchor.constraint(equalTo: leadingAnchor),
      view.trailingAnchor.constraint(equalTo: trailingAnchor),
      view.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  /// Shows one item for each tab. The bar takes no room while the shared rule hides it.
  public func show(tabs: AppletTabList) {
    tabBar.update(list: tabs, canOpenTab: true)
    tabBarHeight?.constant =
      AppletTabList.barShows(forTabCount: tabs.count) ? AppletTabBar.height : 0
  }

  public func apply(_ palette: ThemePalette) {
    tabBar.apply(palette)
  }
}
