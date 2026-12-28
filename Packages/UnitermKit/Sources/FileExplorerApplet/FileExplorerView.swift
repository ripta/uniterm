import AppKit
import AppletKit
import StatusKit
import Theme

/// The explorer's pane: the path bar, then the listing over a status line. The waiting view stands in
/// for both until the folder answers, and a message when it cannot be found or read. The path bar
/// shows above all of them, so there is a way out of a listing that stalls after its first rows.
///
/// Its accessibility value is the folder's path, so VoiceOver can say which folder the pane holds.
@MainActor
final class FileExplorerView: NSView {
  static let waitingLabels = DirectoryWaitingView.Labels(
    buttonTitle: "Go to Home Folder", viewIdentifier: "file-explorer-waiting-view",
    folderIdentifier: "file-explorer-waiting-folder",
    buttonIdentifier: "file-explorer-waiting-home-button")

  private static let statusHeight: CGFloat = 22

  let pathBar = PathBarView()
  let waitingView = DirectoryWaitingView(labels: FileExplorerView.waitingLabels)
  private(set) var waitingBack = NSButton()
  private(set) var waitingEnclosing = NSButton()
  private(set) var problemBack = NSButton()
  private(set) var problemEnclosing = NSButton()
  private(set) var problemHome = NSButton()
  private(set) var problemRetry = NSButton()

  /// The message and its ways out.
  private let problemStack = NSStackView()
  private let problemBody = ProblemBody()

  /// What scrolls the message and the waiting view in a pane too small for them.
  private let problemScroll: FittingScrollView
  private let waitingScroll: FittingScrollView

  /// Ends the message's scroll area above the status line while that line shows under it.
  private lazy var problemBottom = problemScroll.bottomAnchor.constraint(equalTo: bottomAnchor)
  let message = NSTextField(wrappingLabelWithString: "")
  let listing: FolderTableView
  let status = NSTextField(labelWithString: "")

  // AppKit reads this off the main thread while it converts the frames of dragged rows.
  override nonisolated var isFlipped: Bool { true }

  /// The pane takes the keyboard only while neither the listing nor the waiting view shows. A click
  /// below the listing's last row would otherwise hand it to this view, where no key of the listing
  /// works.
  override var acceptsFirstResponder: Bool { listing.isHidden && waitingView.isHidden }

  /// Runs each time the pane gains focus: the user or the applet puts the keyboard here, or the
  /// window becomes key while the keyboard is here.
  var onTakeFocus: (() -> Void)?

  /// Runs when the pane may have lost focus: the keyboard moved, the window stopped being key, or
  /// the view left it. The keyboard may only have moved inside the pane.
  var onLoseFocus: (() -> Void)?

  private var responderWatch: NSKeyValueObservation?

  /// The ways out the path bar, the waiting view, and the message offer.
  var onBack: (() -> Void)?
  var onEnclosing: (() -> Void)?
  var onHome: (() -> Void)?

  /// Runs when the user asks for a folder that could not be checked to be listed again.
  var onReload: (() -> Void)?

  /// Asks VoiceOver to read a failure as it appears. A test reads what would be said.
  var postAnnouncement: (String) -> Void = { text in
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }

  private var announced: String?
  private var shownFailure: String?
  private var announcedNotice: ExplorerNotice?

  /// True while the pane moves the keyboard it holds from one of its views to another.
  private var isMovingKeyboard = false

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }

    tookKeyboard()
    announceFailure()

    return true
  }

  private func tookKeyboard() {
    if !isMovingKeyboard { onTakeFocus?() }
  }

  /// Watches its own window, so a pane whose tab is hidden, and has no window, listens for none.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
    center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    responderWatch = nil

    if let window {
      center.addObserver(
        self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification,
        object: window)
      center.addObserver(
        self, selector: #selector(windowResignedKey), name: NSWindow.didResignKeyNotification,
        object: window)
      responderWatch = window.observe(\.firstResponder) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.onLoseFocus?() }
      }
    } else {
      onLoseFocus?()
    }
  }

  @objc private func windowResignedKey() {
    onLoseFocus?()
  }

  @objc private func windowBecameKey() {
    guard let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self)
    else { return }

    onTakeFocus?()
  }

  init(times: ExplorerTimes, subscribe: TimeChangeObserver.Subscribe) {
    listing = FolderTableView(times: times, subscribe: subscribe)
    problemScroll = FittingScrollView(content: problemBody)
    waitingScroll = FittingScrollView(content: waitingView)

    super.init(frame: .zero)

    wantsLayer = true

    listing.isHidden = true
    listing.tableView.onTakeKeyboard = { [weak self] in self?.tookKeyboard() }
    listing.translatesAutoresizingMaskIntoConstraints = false
    addSubview(listing)

    status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    status.lineBreakMode = .byTruncatingMiddle
    status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    status.isHidden = true
    status.translatesAutoresizingMaskIntoConstraints = false
    status.setAccessibilityIdentifier("file-explorer-status")
    addSubview(status)

    pathBar.translatesAutoresizingMaskIntoConstraints = false
    pathBar.onBack = { [weak self] in self?.onBack?() }
    addSubview(pathBar)

    waitingBack = waitingView.addAction(
      title: "Back", identifier: "file-explorer-waiting-back-button"
    ) { [weak self] in self?.onBack?() }
    waitingEnclosing = waitingView.addAction(
      title: "Enclosing Folder", identifier: "file-explorer-waiting-enclosing-button"
    ) { [weak self] in self?.onEnclosing?() }
    waitingView.isHidden = true
    waitingScroll.isHidden = true
    waitingScroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(waitingScroll)

    message.font = .preferredFont(forTextStyle: .callout)
    message.alignment = .center
    message.isHidden = true
    message.translatesAutoresizingMaskIntoConstraints = false
    message.setAccessibilityIdentifier("file-explorer-message")
    message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    problemBack = PaneActionButton(
      title: "Back", identifier: "file-explorer-message-back-button"
    ) { [weak self] in self?.onBack?() }
    problemEnclosing = PaneActionButton(
      title: "Enclosing Folder", identifier: "file-explorer-message-enclosing-button"
    ) { [weak self] in self?.onEnclosing?() }
    problemHome = PaneActionButton(
      title: "Go to Home Folder", identifier: "file-explorer-message-home-button"
    ) { [weak self] in self?.onHome?() }

    // macOS asks once about a folder it protects, so only a folder that could not be checked offers
    // another try.
    //
    // The button refuses focus under the first case of "Keyboard Focus" in the interface guidelines.
    // The pane beside it keeps the keyboard, and Reload Folder in the View menu does what it does.
    problemRetry = PaneActionButton(
      title: "Try Again", identifier: "file-explorer-message-retry-button"
    ) { [weak self] in self?.onReload?() }

    problemStack.orientation = .vertical
    problemStack.alignment = .centerX
    problemStack.spacing = 10
    problemStack.translatesAutoresizingMaskIntoConstraints = false

    for view in [message, problemRetry, problemBack, problemEnclosing, problemHome] {
      problemStack.addArrangedSubview(view)
    }

    problemStack.isHidden = true
    problemBody.addSubview(problemStack)

    problemScroll.isHidden = true
    problemScroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(problemScroll)

    // The margins and the fixed heights yield when the view is smaller than them, as it is before
    // its first layout.
    let yielding = [
      message.widthAnchor.constraint(equalTo: problemBody.widthAnchor, constant: -32),
      problemStack.leadingAnchor.constraint(equalTo: problemBody.leadingAnchor, constant: 16),
      problemStack.trailingAnchor.constraint(equalTo: problemBody.trailingAnchor, constant: -16),
      problemStack.topAnchor.constraint(greaterThanOrEqualTo: problemBody.topAnchor, constant: 8),
      problemStack.bottomAnchor.constraint(
        lessThanOrEqualTo: problemBody.bottomAnchor, constant: -8),
      status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      listing.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.statusHeight),
      pathBar.heightAnchor.constraint(equalToConstant: PathBarView.height),
      waitingScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
      problemBottom,
    ]

    for constraint in yielding { constraint.priority = .init(999) }

    NSLayoutConstraint.activate(
      yielding + [
        pathBar.topAnchor.constraint(equalTo: topAnchor),
        pathBar.leadingAnchor.constraint(equalTo: leadingAnchor),
        pathBar.trailingAnchor.constraint(equalTo: trailingAnchor),
        problemScroll.topAnchor.constraint(equalTo: pathBar.bottomAnchor),
        problemScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        problemScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        problemStack.centerYAnchor.constraint(equalTo: problemBody.centerYAnchor),
        waitingScroll.topAnchor.constraint(equalTo: pathBar.bottomAnchor),
        waitingScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        waitingScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        listing.topAnchor.constraint(equalTo: pathBar.bottomAnchor),
        listing.leadingAnchor.constraint(equalTo: leadingAnchor),
        listing.trailingAnchor.constraint(equalTo: trailingAnchor),
        status.centerYAnchor.constraint(
          equalTo: bottomAnchor, constant: -Self.statusHeight / 2),
      ])

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("File Explorer")
    setAccessibilityIdentifier("file-explorer-view")
    apply(.latte)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Draws the tab. The keyboard follows what shows, since AppKit leaves a hidden first responder
  /// in place.
  ///
  /// `takingKeyboard` is for a tab just selected in a pane that holds the keyboard. The pane takes
  /// the keyboard, and a failure the tab shows is read again.
  func show(_ tab: ExplorerTab, takingKeyboard: Bool = false) {
    let held = takingKeyboard || holdsKeyboard

    if takingKeyboard { announced = nil }

    let folder = tab.folder
    let path = StatusText.bounded(
      folder.path, maximumBytes: DirectoryWaitingView.maximumFolderBytes)

    let problem: FolderProblem? =
      switch (folder.state, tab.listing?.state) {
      case (.shown, .failed(let code)):
        FolderProblem(failure: code, settingApplies: tab.listing?.settingApplies ?? false)
      case (.shown, .unchecked(let reason)): .unchecked(reason)
      default: nil
      }
    let failure = problem?.message(folder: path)
    shownFailure = failure

    let waiting = tab.isWaiting
    let listed = folder.state == .shown && !waiting && failure == nil ? tab.listing : nil

    let crumbs =
      tab.standing?.crumbs ?? [FolderPath.Crumb(name: folder.title, path: folder.path)]
    pathBar.show(crumbs, canGoBack: tab.canGoBack)

    for button in [waitingBack, problemBack] { button.isEnabled = tab.canGoBack }

    for button in [waitingEnclosing, problemEnclosing] {
      button.isEnabled = tab.enclosingPath != nil
    }

    // What appears starts at its top, however far the last one was scrolled.
    if waiting, waitingScroll.isHidden { waitingView.scroll(.zero) }
    if failure != nil, problemScroll.isHidden { problemBody.scroll(.zero) }

    waitingView.folder = folder.path
    waitingView.isHidden = !waiting
    waitingScroll.isHidden = !waiting

    message.stringValue = failure ?? ""
    message.isHidden = failure == nil
    problemStack.isHidden = failure == nil

    if case .unchecked = problem {
      problemRetry.isHidden = false
    } else {
      problemRetry.isHidden = true
    }

    problemScroll.isHidden = failure == nil

    listing.show(listed?.entries ?? [], picked: tab.picked, visit: tab.visit)
    listing.isHidden = listed == nil
    listing.tableView.setAccessibilityLabel(
      "Contents of \(StatusText.bounded(folder.title, maximumBytes: DirectoryWaitingView.maximumFolderBytes))"
    )

    let line =
      tab.notice?.text
      ?? Self.statusLine(listed, in: folder.title, isReadingAgain: tab.isReadingAgain)

    status.stringValue = line ?? ""
    status.isHidden = line == nil
    problemBottom.constant = status.isHidden ? 0 : -Self.statusHeight

    setAccessibilityValue(path)

    if held, window?.firstResponder !== keyboardTarget {
      isMovingKeyboard = true
      takeKeyboard()
      isMovingKeyboard = false
    }

    // A failure in a pane the user is not in waits to be read there.
    if failure != announced { announced = nil }

    if held { announceFailure() }

    if let notice = tab.notice, notice != announcedNotice { postAnnouncement(notice.text) }

    announcedNotice = tab.notice
  }

  /// What the status line reads, or nil when it has nothing to say. A folder read again after a
  /// failure has no rows to count.
  private static func statusLine(
    _ listed: FolderSnapshot?, in folder: String, isReadingAgain: Bool
  ) -> String? {
    let name = StatusText.bounded(folder, maximumBytes: DirectoryWaitingView.maximumFolderBytes)

    guard let listed else { return isReadingAgain ? "Reading \(name) again" : nil }

    let line = count(listed, in: name)

    return isReadingAgain ? "\(line), reading again" : line
  }

  private static func count(_ snapshot: FolderSnapshot, in name: String) -> String {
    let noun = snapshot.entries.count == 1 ? "item" : "items"
    let line = "\(snapshot.entries.count.formatted()) \(noun) in \(name)"

    return snapshot.state == .reading ? "\(line) so far" : line
  }

  /// Reads the failure to a user who is in the pane, once. It is taken for read only then.
  private func announceFailure() {
    guard let shownFailure, shownFailure != announced else { return }

    postAnnouncement(shownFailure)
    announced = shownFailure
  }

  private var holdsKeyboard: Bool {
    let responder = window?.firstResponder

    return responder === self || responder === waitingView || responder === listing.tableView
  }

  private var keyboardTarget: NSView {
    if !waitingView.isHidden { return waitingView }

    return listing.isHidden ? self : listing.tableView
  }

  /// Takes the keyboard. The waiting view holds it while it shows, and the table while it does.
  func takeKeyboard() {
    window?.makeFirstResponder(keyboardTarget)
  }

  func apply(_ palette: ThemePalette) {
    appearance = NSAppearance(named: palette.flavor.isDark ? .darkAqua : .aqua)
    layer?.backgroundColor = palette[.base].cgColor
    message.textColor = palette[.subtext1].nsColor
    pathBar.apply(palette)
    status.textColor = palette[.subtext1].nsColor
    waitingView.apply(palette)
    listing.apply(palette)
  }
}

/// What the message's scroll view scrolls.
private final class ProblemBody: NSView {
  override var isFlipped: Bool { true }
}
