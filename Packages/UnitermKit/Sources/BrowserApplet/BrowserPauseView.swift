import AppKit
import BrowserInspector
import BrowserModel
import Theme

/// Covers the page while a controller has it paused, and says so inside the pane. Resume resumes the
/// page and ends the controller's debugging. Stop ends every inspector feature of the tab. The same
/// card also explains a tab whose debugger could not confirm a resume, and offers an explicit
/// Reload. Nothing reloads on its own.
@MainActor
final class BrowserPauseView: NSView {
  enum Mode: Equatable {
    case hidden
    case paused(DebugPause)
    case stopped
  }

  let titleLabel = NSTextField(wrappingLabelWithString: "")
  let summaryLabel = NSTextField(wrappingLabelWithString: "")
  let controllerLabel = NSTextField(wrappingLabelWithString: "")
  let resumeButton = NSButton(title: "Resume", target: nil, action: nil)
  let stopButton = NSButton(title: "Stop", target: nil, action: nil)
  let reloadButton = NSButton(title: "Reload", target: nil, action: nil)

  private(set) var mode = Mode.hidden

  static let controllerNote =
    "A controller paused this page. It resumes by itself after 30 seconds."
  static let stoppedTitle = "The debugger stopped"
  static let stoppedNote =
    "The page may still be paused, since the debugger could not confirm that it resumed. Reload "
    + "loads the page again."

  var onResume: () -> Void = {}
  var onStop: () -> Void = {}
  var onReload: () -> Void = {}

  private let card = NSView()
  private var palette = ThemePalette.latte

  override init(frame: NSRect) {
    super.init(frame: frame)

    wantsLayer = true
    isHidden = true

    titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    titleLabel.setAccessibilityIdentifier("browser-paused-title")

    summaryLabel.font = .systemFont(ofSize: 13)
    summaryLabel.isSelectable = true
    summaryLabel.setAccessibilityIdentifier("browser-paused-summary")

    controllerLabel.font = .systemFont(ofSize: 12)
    controllerLabel.setAccessibilityIdentifier("browser-paused-controller")

    for (button, name, action) in [
      (resumeButton, "browser-paused-resume", #selector(resume)),
      (stopButton, "browser-paused-stop", #selector(stop)),
      (reloadButton, "browser-paused-reload", #selector(reload)),
    ] {
      button.bezelStyle = .rounded
      button.target = self
      button.action = action
      button.setAccessibilityIdentifier(name)
    }

    resumeButton.keyEquivalent = "\r"
    stopButton.setAccessibilityHelp(
      "Ends every inspector feature a controller holds on this tab and resumes the page.")
    resumeButton.setAccessibilityHelp(
      "Resumes the page and ends the controller's debugging of this tab.")

    let buttons = NSStackView(views: [stopButton, resumeButton, reloadButton])
    buttons.orientation = .horizontal
    buttons.spacing = 8

    let stack = NSStackView(views: [titleLabel, controllerLabel, summaryLabel, buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false

    card.wantsLayer = true
    card.layer?.cornerRadius = 10
    card.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(stack)

    addSubview(card)

    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
      stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
      stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      summaryLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
      card.centerXAnchor.constraint(equalTo: centerXAnchor),
      card.centerYAnchor.constraint(equalTo: centerYAnchor),
      card.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
      card.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
      card.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
    ])

    setAccessibilityIdentifier("browser-paused")
    setAccessibilityElement(true)
    setAccessibilityRole(.group)

    apply(palette)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not used")
  }

  func show(_ pause: DebugPause) {
    mode = .paused(pause)

    titleLabel.stringValue = "This page is paused"
    controllerLabel.stringValue = Self.controllerNote
    controllerLabel.isHidden = false
    summaryLabel.stringValue = Self.summary(of: pause)
    resumeButton.isHidden = false
    stopButton.isHidden = false
    reloadButton.isHidden = true

    setAccessibilityLabel(
      "\(titleLabel.stringValue). \(Self.controllerNote) \(summaryLabel.stringValue)")
    isHidden = false
  }

  func showStopped() {
    mode = .stopped

    titleLabel.stringValue = Self.stoppedTitle
    controllerLabel.isHidden = true
    summaryLabel.stringValue = Self.stoppedNote
    resumeButton.isHidden = true
    stopButton.isHidden = true
    reloadButton.isHidden = false

    setAccessibilityLabel("\(Self.stoppedTitle). \(Self.stoppedNote)")
    isHidden = false
  }

  func hide() {
    mode = .hidden
    isHidden = true
  }

  /// The top frame in a line the pane can show. A name or an address a page chose is cut.
  static func summary(of pause: DebugPause) -> String {
    guard let top = pause.frames.first else { return "Stopped: \(pause.reason)." }

    let name = top.function.isEmpty ? "an anonymous function" : AddressDisplay.bounded(top.function)
    let place = top.url.isEmpty ? "" : " in \(AddressDisplay.bounded(top.url))"

    return "Stopped at \(name)\(place), line \(top.line + 1). Reason: \(pause.reason)."
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette

    layer?.backgroundColor = palette[.base].nsColor.withAlphaComponent(0.7).cgColor
    card.layer?.backgroundColor = palette[.mantle].cgColor
    titleLabel.textColor = palette[.text].nsColor
    controllerLabel.textColor = palette[.peach].nsColor
    summaryLabel.textColor = palette[.subtext1].nsColor
  }

  @objc func resume() { onResume() }
  @objc func stop() { onStop() }
  @objc func reload() { onReload() }
}
