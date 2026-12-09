import AppKit
import AppletKit
import Theme

/// The pane of a data viewer: the shared tab bar, and the view of the selected tab below it.
///
/// The bar takes no room while the pane has one tab. Only the selected tab's view is in the
/// hierarchy, so the `data-viewer-*` identifiers name one element, and a hidden tab's view keeps its
/// scroll, widths, and selection without drawing.
@MainActor
final class DataViewerContainerView: NSView {
  let tabBar = AppletTabBar()

  private var tabBarHeight: NSLayoutConstraint?
  private var body: NSView?

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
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
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Puts `view` below the bar in place of the one shown before.
  func show(_ view: NSView) {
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
  func show(tabs: AppletTabList) {
    tabBar.update(list: tabs, canOpenTab: true)
    tabBarHeight?.constant =
      AppletTabList.barShows(forTabCount: tabs.count) ? AppletTabBar.height : 0
  }

  func apply(_ palette: ThemePalette) {
    tabBar.apply(palette)
  }
}
