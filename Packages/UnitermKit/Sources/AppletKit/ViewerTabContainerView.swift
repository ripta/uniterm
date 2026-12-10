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

  public override var isFlipped: Bool { true }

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
