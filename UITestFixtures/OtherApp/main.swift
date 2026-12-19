// The app a UI test brings forward to put uniterm behind another app. It runs outside the App
// Sandbox, as the app does.
//
// Its one window fills x 0 to 96 and y 0 to 64 of the main screen, in AppKit's bottom-left
// coordinates. Every window frame a test plants starts at y >= 80, so it covers nothing they click.

import AppKit

let application = NSApplication.shared

application.setActivationPolicy(.regular)

let frame = NSRect(x: 0, y: 0, width: 96, height: 64)

let window = NSWindow(
  contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)

window.title = "Other"
window.isRestorable = false
window.setFrame(frame, display: true)
window.makeKeyAndOrderFront(nil)

application.activate()
application.run()
