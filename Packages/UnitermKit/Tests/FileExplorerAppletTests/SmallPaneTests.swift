import AppKit
import AppletKit
import FileWatchingTestSupport
import Synchronization
import XCTest

@testable import FileExplorerApplet

/// The smallest pane there is, where the message and the waiting view do not fit under the path bar.
/// These cannot show how either looks.
@MainActor
final class SmallPaneTests: XCTestCase {
  private let sizes = [NSSize(width: 200, height: 100), NSSize(width: 200, height: 200)]

  /// Holds the pane by a frame set inside another view, as the app does. A window's content view
  /// would let what the pane holds widen the window.
  private func hold(_ pane: ExplorerPane, at size: NSSize) {
    let content = NSView(frame: NSRect(origin: .zero, size: size))
    let frame = NSView(frame: content.bounds)

    content.addSubview(frame)
    pane.window.contentView = content
    frame.addSubview(pane.applet.view)
    pane.applet.view.frame = frame.bounds
    content.layoutSubtreeIfNeeded()
  }

  /// Every way out can be brought into view and pressed, and nothing draws over the path bar.
  private func assertReachable(
    _ buttons: [NSButton], besides views: [NSView], in pane: ExplorerPane, _ size: NSSize
  ) {
    let root = pane.view
    let bar = PathBarView.height

    XCTAssertEqual(root.frame.size, size)

    // A view that does not clip reports more than it draws, so both bounds cut the answer.
    func shown(_ view: NSView) -> NSRect {
      root.convert(view.visibleRect.intersection(view.bounds), from: view).intersection(root.bounds)
    }

    func assertUnderTheBar(_ view: NSView) {
      let rect = shown(view)

      if !rect.isEmpty { XCTAssertGreaterThanOrEqual(rect.minY, bar, "\(view) at \(size)") }
    }

    for view in views + buttons { assertUnderTheBar(view) }

    for button in buttons {
      button.scrollToVisible(button.bounds)

      let rect = shown(button)

      XCTAssertEqual(rect.height, button.frame.height, accuracy: 0.5, "\(button.title) \(size)")
      XCTAssertEqual(rect.width, button.frame.width, accuracy: 0.5, "\(button.title) \(size)")
      XCTAssertTrue(
        root.hitTest(root.convert(NSPoint(x: rect.midX, y: rect.midY), to: root.superview))
          === button, "\(button.title) at \(size)")

      for view in views + buttons { assertUnderTheBar(view) }
    }
  }

  func testEveryWayOutOfTheMessageIsReachable() async {
    for size in sizes {
      let folders = FakeFolders([:])
      folders.fail("/synthetic/a-folder-with-a-long-name/refused", with: EPERM)
      let pane = ExplorerPane(
        "/synthetic/a-folder-with-a-long-name/refused",
        lister: folders.lister(settingApplies: true), width: size.width, height: size.height)
      defer { pane.window.close() }
      hold(pane, at: size)

      await pane.open()
      pane.view.layoutSubtreeIfNeeded()

      assertReachable(
        [pane.view.problemBack, pane.view.problemEnclosing, pane.view.problemHome],
        besides: [pane.view.message], in: pane, size)
      XCTAssertTrue(pane.window.firstResponder === pane.view)
      pane.applet.close()
    }
  }

  /// A folder read again after a failure says so under the message, which then ends above that
  /// line and reaches the bottom again once the line goes.
  func testTheStatusLineUnderTheMessageCoversNoWayOut() async {
    for size in sizes {
      let reads = Mutex(0)
      let parked = ParkedRead()
      defer { parked.release() }

      let lister = FolderLister(
        read: { _, _, _ in
          let number = reads.withLock {
            $0 += 1
            return $0
          }

          if number > 1 { parked.park() }

          return EPERM
        }, settingApplies: { _ in true })
      let scheduler = ManualScheduler()
      let pane = ExplorerPane(
        "/synthetic/a-folder-with-a-long-name/refused", lister: lister, scheduler: scheduler,
        width: size.width, height: size.height)
      defer { pane.window.close() }
      hold(pane, at: size)

      await pane.open()
      pane.applet.focus()
      let isParked = await parked.waitUntilParked()
      XCTAssertTrue(isParked)
      scheduler.advance(by: ExplorerTab.slowRefresh)
      pane.view.layoutSubtreeIfNeeded()

      let status = pane.view.status
      let buttons = [pane.view.problemBack, pane.view.problemEnclosing, pane.view.problemHome]
      XCTAssertFalse(status.isHidden)
      assertReachable(buttons, besides: [pane.view.message], in: pane, size)

      for button in buttons {
        button.scrollToVisible(button.bounds)

        let visible = button.visibleRect.intersection(button.bounds)
        let rect = pane.view.convert(visible, from: button)

        XCTAssertFalse(rect.intersects(status.frame), "\(button.title) at \(size)")
      }

      parked.release()
      await pane.applet.settle()
      pane.view.layoutSubtreeIfNeeded()

      XCTAssertTrue(status.isHidden)
      XCTAssertEqual(pane.view.message.enclosingScrollView?.frame.maxY, size.height)
      pane.applet.close()
    }
  }

  func testEveryWayOutOfTheWaitingViewIsReachable() async {
    for size in sizes {
      let parked = ParkedRead()
      let lister = FolderLister(read: { _, _, _ in
        parked.park()
        return 0
      })
      let pane = ExplorerPane(
        "/synthetic/slow", lister: lister, width: size.width, height: size.height)
      defer { pane.window.close() }
      hold(pane, at: size)

      pane.applet.start(origin: .user)
      pane.applet.focus()
      let isParked = await parked.waitUntilParked()
      XCTAssertTrue(isParked)
      pane.view.layoutSubtreeIfNeeded()

      assertReachable(
        [pane.view.waitingBack, pane.view.waitingEnclosing, pane.view.waitingView.startButton],
        besides: [], in: pane, size)
      XCTAssertTrue(pane.window.firstResponder === pane.view.waitingView)

      pane.applet.close()
      parked.release()
      await pane.applet.settle()
    }
  }
}
