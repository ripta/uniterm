import AppKit
import TerminalSurface

@main
enum UnitermMain {
  @MainActor
  static func main() {
    let debugEnvironment = InheritedEnvironment.scrubProcess().filter {
      $0.key.hasPrefix("UNITERM_")
    }

    #if DEBUG
      RecordingApplication.startIfAsked(by: debugEnvironment)
    #endif

    let application = UnitermApplication.shared
    let delegate = AppDelegate(debugEnvironment: debugEnvironment)
    application.delegate = delegate
    (application as? UnitermApplication)?.holdsQuit = { [weak delegate] in
      delegate?.isHoldingQuit == true
    }
    application.setActivationPolicy(.regular)
    application.run()
  }
}
