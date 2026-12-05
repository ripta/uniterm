import AppKit
import CoreGraphics
import ScriptHost
import ScriptWire

/// The presentation pair comes from display arrangement, regardless of which window has focus.
struct PresenterDisplays {
  enum Outcome: String {
    case fullScreen = "full-screen"
    case sharedSpaces = "shared-spaces"
    case mirroredDisplays = "mirrored-displays"
    case oneDisplay = "one-display"
    case noAudienceDisplay = "no-audience-display"
  }

  let outcome: Outcome
  let primary: NSRect?
  let audience: NSRect?

  init(frames: [NSRect], mirrored: Bool, separateSpaces: Bool) {
    primary = frames.first { $0.origin == .zero }

    if mirrored {
      outcome = .mirroredDisplays
      audience = nil
    } else if frames.count == 1 {
      outcome = .oneDisplay
      audience = nil
    } else if frames.count == 2, let primary,
      let other = frames.first(where: { $0 != primary })
    {
      outcome = separateSpaces ? .fullScreen : .sharedSpaces
      audience = other
    } else {
      outcome = .noAudienceDisplay
      audience = nil
    }
  }

  @MainActor
  static func attached() -> Self {
    let maximum = UInt32(64)
    var count: UInt32 = 0
    var displays = [CGDirectDisplayID](repeating: 0, count: Int(maximum))
    let result = CGGetOnlineDisplayList(maximum, &displays, &count)
    let mirrored =
      result == .success
      && displays.prefix(Int(count)).contains { CGDisplayIsInMirrorSet($0) != 0 }

    return Self(
      frames: NSScreen.screens.map(\.frame), mirrored: mirrored,
      separateSpaces: NSScreen.screensHaveSeparateSpaces)
  }

  var reply: [String: ScriptValue] { ["outcome": .string(outcome.rawValue)] }
}

/// Waits for AppKit's transition to finish before a caller measures the display arrangement again.
@MainActor
enum PresenterFullScreen {
  static func toggle(_ window: NSWindow, entering: Bool) async throws {
    let completion = Wait(window: window, entering: entering)
    try await completion.run()
  }

  @MainActor
  private final class Wait {
    let window: NSWindow
    let entering: Bool
    var tokens: [any NSObjectProtocol] = []
    var answer: CheckedContinuation<Void, any Error>?
    var timer: Task<Void, Never>?

    init(window: NSWindow, entering: Bool) {
      self.window = window
      self.entering = entering
    }

    func run() async throws {
      try await withCheckedThrowingContinuation { continuation in
        answer = continuation
        observe(
          entering
            ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification)
        observe(
          NSWindow.willCloseNotification, failure: "The source window closed during placement.")
        timer = Task { @MainActor in
          do { try await Task.sleep(for: .seconds(10)) } catch { return }
          finish("The source window did not finish changing full screen.")
        }
        window.toggleFullScreen(nil)
      }
    }

    private func observe(_ name: Notification.Name, failure: String? = nil) {
      let token = NotificationCenter.default.addObserver(
        forName: name, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.finish(failure) }
      }
      tokens.append(token)
    }

    private func finish(_ failure: String?) {
      guard let answer else { return }

      self.answer = nil
      timer?.cancel()
      timer = nil
      tokens.forEach(NotificationCenter.default.removeObserver)
      tokens.removeAll()

      if let failure {
        answer.resume(throwing: ScriptCallError.refused(failure))
      } else {
        answer.resume()
      }
    }
  }
}
