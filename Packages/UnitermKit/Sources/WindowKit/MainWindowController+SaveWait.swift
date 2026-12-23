import AppKit
import AppletKit

/// The wait for saves under way, which a close and a quit show before they ask about unsaved work.
extension MainWindowController {
  public func applet(_ applet: any Applet, awaitSaves wait: AppletSaveWait, lifetime: LinkLifetime)
    async -> AppletSaveWaitAnswer
  {
    await awaitSaves(wait, lifetime: lifetime)
  }

  /// Steps the waits on this window down while a save asks here, and brings them back after.
  ///
  /// Stepping down ends a wait's sheet first, so the window never holds the two at once.
  public func applet(_ applet: any Applet, savePrompting: Bool) {
    if savePrompting {
      savePrompts += 1

      for shown in saveWaitSheets { shown.sheet.end() }
    } else {
      savePrompts -= 1
      signalSaveWaits()
    }
  }

  /// Shows the wait on this window while its saves run.
  ///
  /// A save that ends within the grace shows nothing, so a quick one never flashes a sheet. A window
  /// that is already asking shows the wait once it is done.
  ///
  /// A wait that goes stale comes down before the user can choose under it. A button the user
  /// clicked counts even when the sheet's end overtakes it.
  func awaitSaves(_ wait: AppletSaveWait, lifetime: LinkLifetime) async -> AppletSaveWaitAnswer {
    if saveWaitDelay > .zero, !wait.replacesShownWait, !wait.isOver() {
      let signal = OneShotSignal()
      let watcher = Task {
        await wait.untilOver()
        signal.fire()
      }
      let timer = Task { [saveWaitDelay, saveWaitSleep] in
        try? await saveWaitSleep(saveWaitDelay)
        signal.fire()
      }
      let handler = lifetime.onEnd { signal.fire() }

      await signal.wait()

      lifetime.removeHandler(handler)
      timer.cancel()
      watcher.cancel()
    }

    var seen = wait.replacesShownWait

    while true {
      if lifetime.hasEnded { return .cancel }
      if wait.isOver() { return .ended }
      if wait.isStale() { return .changed(shown: seen) }

      if savePrompts > 0 || window?.attachedSheet != nil {
        onSaveWaitHeld?()
        await saveWaitChange(wait, lifetime: lifetime)
        continue
      }

      let sheet = LinkLifetime()
      let handler = lifetime.onEnd { sheet.end() }
      let watcher = Task {
        while !wait.isOver(), !wait.isStale(), !sheet.hasEnded { await wait.untilOver() }

        sheet.end()
      }

      saveWaitSheets.append((sheet, wait))
      seen = true

      let response = await saveWaitConfirmer(
        CloseConfirmation(
          title: wait.title, detail: wait.detail, labels: wait.labels,
          confirmTitle: wait.stopTitle, cancelTitle: "Cancel"), window, sheet)

      saveWaitSheets.removeAll { $0.sheet === sheet }
      lifetime.removeHandler(handler)
      watcher.cancel()

      switch response {
      case .stop: return .stop
      case .cancel: return .cancel
      case .ended: continue
      }
    }
  }

  /// Returns when something the wait depends on may have changed.
  private func saveWaitChange(_ wait: AppletSaveWait, lifetime: LinkLifetime) async {
    let signal = OneShotSignal()

    saveWaitSignals.append(signal)

    let watcher = Task {
      await wait.untilOver()
      signal.fire()
    }
    let handler = lifetime.onEnd { signal.fire() }
    let observer = NotificationCenter.default.addObserver(
      forName: NSWindow.didEndSheetNotification, object: window, queue: .main
    ) { _ in
      // The sheet is still attached while the notification runs.
      Task { @MainActor in signal.fire() }
    }

    await signal.wait()

    NotificationCenter.default.removeObserver(observer)
    lifetime.removeHandler(handler)
    watcher.cancel()
    saveWaitSignals.removeAll { $0 === signal }
  }

  /// Tells the waits on this window that the saves under way, or what a stop would cost, may have
  /// changed. A sheet that no longer says what is true comes down.
  func signalSaveWaits() {
    for shown in saveWaitSheets where shown.wait.isOver() || shown.wait.isStale() {
      shown.sheet.end()
    }

    for signal in saveWaitSignals { signal.fire() }
  }
}

/// A signal that any of several sources fires once, and one caller waits for.
@MainActor
final class OneShotSignal {
  private var fired = false
  private var waiter: CheckedContinuation<Void, Never>?

  func fire() {
    fired = true
    waiter?.resume()
    waiter = nil
  }

  func wait() async {
    guard !fired else { return }

    await withCheckedContinuation { waiter = $0 }
  }
}
