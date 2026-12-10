import AppKit
import AppletKit
import Theme

#if DEBUG
  /// A pane that publishes the run-end marker, so a UI test can capture the slashed gears. The
  /// browser publishes that kind only on a tab a finished run left spared, which takes a real
  /// controller run to reach. The fixture holds one tab, which carries the marker and shows it at
  /// the pane level, or two tabs under a tab bar, the second of which carries it.
  ///
  /// The first tab starts selected. A click on a tab selects it, so a UI test can capture the
  /// marker on a selected tab too.
  ///
  /// "Rebuild Tab" on the marked tab drops its marker, so a UI test sees the action run. Nothing is
  /// rebuilt.
  ///
  /// The payload's `tabs` is 1 or 2. It takes no commands, so no controller can mark it. It takes
  /// the keyboard itself, so a stray key never lands on the bar's close button and closes a tab.
  @MainActor
  public final class MarkedFixture: Applet {
    public nonisolated static let typeID = "fixture-marked"

    public var typeID: String { Self.typeID }
    public let view: NSView
    public let segments: [AppletSegment] = []
    public let isRunningSomething = false
    public weak var host: (any AppletHost)?
    public private(set) var publishedTabs: AppletTabList
    public let title = "Marked fixture"

    private let bar = AppletTabBar()
    private let tabCount: Int
    private let container = MarkedFixtureView()

    public init(tabs: Int = 1) {
      tabCount = tabs >= 2 ? 2 : 1

      let marker = AppletMarker(kind: .runEnded, actions: [.rebuildTab])
      let marked = AppletTab(id: .make(), title: "Spared run", markers: AppletMarkerSet([marker]))

      if tabCount == 2 {
        publishedTabs = AppletTabList(
          first: AppletTab(id: .make(), title: "Shell"), rest: [marked])
      } else {
        publishedTabs = AppletTabList(first: marked)
      }

      view = container
      container.bar = bar
      bar.update(list: publishedTabs, canOpenTab: false)
      container.addSubview(bar)

      bar.onSelect = { [weak self] id in
        guard let self, let index = self.publishedTabs.position(of: id) else { return }

        self.select(index)
      }

      bar.onMenu = { [weak self] id in
        guard let self else { return nil }

        return self.host?.applet(self, menuForTab: id)
      }
    }

    private var selectedIndex: Int {
      publishedTabs.all.firstIndex { $0.id == publishedTabs.selected } ?? 0
    }

    private func select(_ index: Int) {
      let tabs = publishedTabs.all

      guard tabs.indices.contains(index), index != selectedIndex else { return }

      publishedTabs = AppletTabList(
        first: tabs[0], rest: Array(tabs.dropFirst()), selected: tabs[index].id)
      bar.update(list: publishedTabs, canOpenTab: false)
      host?.appletTabsDidChange(self, change: .selection)
    }

    nonisolated static func restoreValue(_ description: AppletDescription) throws -> Int {
      guard description.type == Self.typeID else {
        throw AppletRestoreError.wrongType(expected: Self.typeID, found: description.type)
      }

      if case .object(let fields) = description.payload, case .number(let count)? = fields["tabs"] {
        return Int(count)
      }

      return 1
    }

    public convenience init(restoring description: AppletDescription) throws {
      self.init(tabs: try Self.restoreValue(description))
    }

    public func start(origin: StartOrigin) {}

    public func close() {}

    public func focus() {
      container.window?.makeFirstResponder(container)
    }

    public func describe() -> AppletDescription {
      AppletDescription(
        type: Self.typeID, version: 1, payload: .object(["tabs": .number(Double(tabCount))]))
    }

    public func performMarkerAction(
      _ action: AppletMarkerAction, kind: AppletMarkerKind, on tab: AppletTabID
    ) -> Bool {
      guard action == .rebuildTab, kind == .runEnded,
        let marked = publishedTabs.all.first(where: { $0.id == tab }),
        marked.markers[.runEnded]?.actions.contains(action) == true
      else { return false }

      var tabs = publishedTabs.all

      for index in tabs.indices where tabs[index].id == tab {
        tabs[index].markers.remove(.runEnded)
      }

      publishedTabs = AppletTabList(
        first: tabs[0], rest: Array(tabs.dropFirst()), selected: publishedTabs.selected)
      bar.update(list: publishedTabs, canOpenTab: false)
      host?.appletTabsDidChange(self, change: .changed(tab))
      return true
    }

    public func apply(_ palette: ThemePalette) {
      bar.apply(palette)
      view.wantsLayer = true
      view.layer?.backgroundColor = palette[.base].cgColor
    }
  }

  /// Puts the fixture's bar along the top, while it shows.
  @MainActor
  private final class MarkedFixtureView: NSView {
    var bar: AppletTabBar?

    override func layout() {
      super.layout()

      bar?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: AppletTabBar.height)
    }

    override var isFlipped: Bool { true }

    override var acceptsFirstResponder: Bool { true }
  }
#endif
