import AppKit
import AppletKit
import PaneModel

/// What a pick click found: a pane, and the tab under the click when the click landed on a tab in
/// that pane's own tab bar.
struct PanePick: Equatable {
  let window: UInt64
  let pane: NodeID
  let tab: AppletTabID?
}

extension MainWindowController {
  /// The pane under a point in this window, and the tab under it. The pane resolves first, from the
  /// whole pane frame, so a click on the pane's badge or marker cluster picks the pane. The tab
  /// comes from a walk inside that pane's applet view, and only when the applet still publishes it.
  /// A point on a divider, the status bar, or the title bar is in no pane.
  func pick(atWindowPoint point: NSPoint) -> PanePick? {
    guard let content = window?.contentView else { return nil }

    let root = content.superview ?? content

    guard let hit = root.hitTest(point), let pane = paneArea.pane(framing: hit) else { return nil }

    var tab: AppletTabID?

    if let applet = paneArea.applet(for: pane), hit.isDescendant(of: applet.view),
      let found = AppletTabBar.tabID(under: hit, within: applet.view),
      applet.publishedTabs.all.contains(where: { $0.id == found })
    {
      tab = found
    }

    return PanePick(window: scriptWindowID, pane: pane, tab: tab)
  }
}

/// The one place the app's event queue is filtered before any view or monitor sees an event.
///
/// The app's `NSApplication` subclass hands every event to `apply` ahead of `super.sendEvent`. Local
/// event monitors run inside `sendEvent`, in the order they were added, so a monitor an applet added
/// earlier would act on a pick click before a monitor added when pick mode began. Filtering here
/// puts the pick mode first for every applet at once, so no applet can forget to yield.
///
/// A program's key goes no further than this. uniterm hands one to a web view and never posts it to the
/// application, but WebKit does: it sends back each key the page left unhandled. The application would
/// offer it to the window's keys and the app menu, where a plain "d" is Start Dictation. It is dropped
/// ahead of the filter, since a program's Esc must not end the user's pick mode.
@MainActor
public enum PickEventGate {
  static var filter: ((NSEvent) -> NSEvent?)?

  /// The event to dispatch, or nil to drop it.
  public static func apply(_ event: NSEvent) -> NSEvent? {
    if event.type == .keyDown || event.type == .keyUp, SynthesizedEvents.contains(event) {
      return nil
    }

    guard let filter else { return event }

    return filter(event)
  }
}

/// Pick mode: the eyedropper that chooses a pane or a tab with one click.
///
/// While armed, every mouse event in a uniterm window except the panel's own is dropped. The
/// pane under a pick click gets no press, no drag, no release, no motion, and no scroll, and no
/// window comes forward or takes key status. The press that picks is drained: its drags and its
/// release are dropped after pick mode has ended, so a terminal that reports the mouse never gets a
/// release with no press. Esc leaves pick mode. Its repeats and its release are dropped, so the
/// focused applet receives no key.
@MainActor
final class PanePicker {
  struct Environment {
    var isAppActive: @MainActor () -> Bool
    var panelWindowNumber: @MainActor () -> Int?
    var windows: @MainActor () -> [NSWindow]
    var resolve: @MainActor (NSWindow, NSPoint) -> PanePick?
    var pointerWindowNumber: @MainActor () -> Int?
    var setCursor: @MainActor () -> Void
    var restoreCursor: @MainActor () -> Void
    var install: @MainActor (@escaping (NSEvent) -> NSEvent?) -> Void
    var remove: @MainActor () -> Void

    /// An environment that touches nothing outside the picker, for a test to fill in.
    static var inert: Environment {
      Environment(
        isAppActive: { true }, panelWindowNumber: { nil }, windows: { [] },
        resolve: { _, _ in nil },
        pointerWindowNumber: { nil }, setCursor: {}, restoreCursor: {}, install: { _ in },
        remove: {})
    }

    static func live(windows set: WindowSet) -> Environment {
      Environment(
        isAppActive: { NSApp?.isActive ?? false },
        panelWindowNumber: { nil },
        windows: { set.controllers.compactMap(\.window) },
        resolve: { window, point in
          set.controllers.first { $0.window === window }?.pick(atWindowPoint: point)
        },
        pointerWindowNumber: {
          let number = NSWindow.windowNumber(
            at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)

          return number > 0 ? number : nil
        },
        setCursor: { NSCursor.crosshair.set() },
        restoreCursor: { NSCursor.arrow.set() },
        install: { PickEventGate.filter = $0 },
        remove: { PickEventGate.filter = nil })
    }
  }

  private enum Button {
    case primary, secondary, other
  }

  private static let escapeKeyCode: UInt16 = 53

  var environment: Environment

  /// Runs with the pick, once pick mode has ended.
  var onPick: ((PanePick) -> Void)?

  /// Runs each time pick mode ends, a pick included.
  var onEnd: (() -> Void)?

  private(set) var isArmed = false

  /// Buttons whose press was dropped and whose release has not come yet.
  private var draining: Set<Button> = []
  private var escapeHeld = false
  private var isInstalled = false
  private var closeObserver: NSObjectProtocol?
  private var savedMouseMoved: [Int: Bool] = [:]
  private var overlays: [PickOverlayWindow] = []

  init(environment: Environment) {
    self.environment = environment
  }

  /// Whether the picker still holds the app's events, for a pick mode that ended with a press or a
  /// key still down. A test reads it.
  var isFiltering: Bool { isInstalled }

  /// Enters pick mode. Pick mode runs only while the app is active, since the panel hides when it
  /// is not.
  func start() {
    guard !isArmed, environment.isAppActive() else { return }

    isArmed = true
    install()
    beginPointer()

    closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: nil, queue: .main
    ) { [weak self] note in
      let closing = note.object as? NSWindow

      MainActor.assumeIsolated {
        guard let self, let closing,
          self.overlays.contains(where: { $0.owner === closing }),
          closing.windowNumber == self.windowNumberUnderPointer()
        else { return }

        self.end()
      }
    }
  }

  /// Leaves pick mode from outside, such as the panel closing or the window under the pointer
  /// closing. A press dropped earlier stays drained, so its release never reaches a pane that did not
  /// see the press. When the app deactivates, the release may never come, so the caller says to
  /// forget presses and the filter leaves.
  func end(forgettingPresses: Bool = false) {
    if forgettingPresses {
      draining = []
      escapeHeld = false
    }

    disarm()
    releaseIfIdle()
  }

  /// Leaves pick mode and keeps the drain, so the rest of the press or the key that ended it is
  /// still dropped.
  private func disarm() {
    guard isArmed else { return }

    isArmed = false

    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }

    closeObserver = nil

    endPointer()
    onEnd?()
  }

  private func install() {
    guard !isInstalled else { return }

    isInstalled = true
    environment.install { [weak self] event in
      guard let self else { return event }

      return self.handle(event)
    }
  }

  private func releaseIfIdle() {
    guard isInstalled, !isArmed, draining.isEmpty, !escapeHeld else { return }

    isInstalled = false
    environment.remove()
  }

  /// The number of the main window under the pointer. An overlay over a window stands for it.
  private func windowNumberUnderPointer() -> Int? {
    guard let number = environment.pointerWindowNumber() else { return nil }

    return overlays.first { $0.windowNumber == number }?.owner?.windowNumber ?? number
  }

  // MARK: Pointer

  /// Pick mode shows a cross pointer. A window's cursor rects would replace it as the pointer
  /// crosses a terminal or a web view, so they are off for the duration, and each window reports
  /// motion so a dropped move can put the pointer back.
  private func beginPointer() {
    for window in environment.windows() {
      savedMouseMoved[window.windowNumber] = window.acceptsMouseMovedEvents
      window.acceptsMouseMovedEvents = true
      window.disableCursorRects()
      overlays.append(PickOverlayWindow(covering: window))
    }

    environment.setCursor()
  }

  private func endPointer() {
    for overlay in overlays { overlay.detach() }

    overlays = []

    for window in environment.windows() {
      window.enableCursorRects()

      if let saved = savedMouseMoved[window.windowNumber] {
        window.acceptsMouseMovedEvents = saved
      }

      if let content = window.contentView { window.invalidateCursorRects(for: content) }
    }

    savedMouseMoved = [:]
    environment.restoreCursor()
  }

  // MARK: Events

  private func isPanel(_ event: NSEvent) -> Bool {
    guard let panel = environment.panelWindowNumber() else { return false }

    return event.window?.windowNumber == panel
  }

  private static func button(of type: NSEvent.EventType) -> Button? {
    switch type {
    case .leftMouseDown, .leftMouseDragged, .leftMouseUp: return .primary
    case .rightMouseDown, .rightMouseDragged, .rightMouseUp: return .secondary
    case .otherMouseDown, .otherMouseDragged, .otherMouseUp: return .other
    default: return nil
    }
  }

  /// The filter. It returns the event to dispatch, or nil to drop it.
  func handle(_ event: NSEvent) -> NSEvent? {
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      guard isArmed, !isPanel(event), let window = event.window,
        let button = Self.button(of: event.type)
      else { return event }

      draining.insert(button)

      let covered = (window as? PickOverlayWindow)?.owner ?? window

      if button == .primary, let pick = environment.resolve(covered, event.locationInWindow) {
        disarm()
        onPick?(pick)
      }

      return nil

    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      guard let button = Self.button(of: event.type), draining.contains(button) else {
        return event
      }

      return nil

    case .leftMouseUp, .rightMouseUp, .otherMouseUp:
      guard let button = Self.button(of: event.type), draining.contains(button) else {
        return event
      }

      draining.remove(button)
      releaseIfIdle()

      return nil

    case .mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate, .scrollWheel:
      guard isArmed, !isPanel(event) else { return event }

      environment.setCursor()

      return nil

    case .keyDown:
      guard event.keyCode == Self.escapeKeyCode else { return event }

      if isArmed, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
        escapeHeld = true
        disarm()

        return nil
      }

      return escapeHeld ? nil : event

    case .keyUp:
      guard escapeHeld, event.keyCode == Self.escapeKeyCode else { return event }

      escapeHeld = false
      releaseIfIdle()

      return nil

    default:
      return event
    }
  }
}
