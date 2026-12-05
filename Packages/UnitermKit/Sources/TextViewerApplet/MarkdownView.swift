import AppKit
import AppletKit
import Theme
import WebKit

/// A web view that gives file drops to the pane instead of taking them, and keeps the context
/// menu to entries that cannot start a navigation or a download.
final class MarkdownWebView: WKWebView {
  /// Called for a find action sent down the responder chain, so the pane's find bar answers and
  /// WebKit's own find stays unused.
  var onFindAction: ((BuiltInFindAction) -> Void)?

  /// True while the page renders a document nobody can see. It then stays out of the key-view
  /// loop and never holds the keyboard, though it sits in the window and is not hidden.
  var isStandby = false

  override var acceptsFirstResponder: Bool { isStandby ? false : super.acceptsFirstResponder }

  override var canBecomeKeyView: Bool { isStandby ? false : super.canBecomeKeyView }

  /// WebKit takes the keyboard for a click on its own path, which `acceptsFirstResponder` does not
  /// stop. Refusing here does.
  override func becomeFirstResponder() -> Bool {
    isStandby ? false : super.becomeFirstResponder()
  }

  override func performTextFinderAction(_ sender: Any?) {
    guard let action = BuiltInFindAction(sender: sender) else { return }

    onFindAction?(action)
  }

  @objc func performFindPanelAction(_ sender: Any?) {
    performTextFinderAction(sender)
  }

  override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    unregisterDraggedTypes()
  }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)

    let refused = ["Download", "NewWindow", "Reload", "GoBack", "GoForward", "Share"]

    for item in menu.items
    where refused.contains(where: { item.identifier?.rawValue.contains($0) == true }) {
      menu.removeItem(item)
    }
  }
}

/// The compiled rule list that blocks every load that is not the viewer's own scheme. WebKit may let
/// a load that an isolated world starts skip the page's policy, so the rule list is the second
/// guard. A list that fails to compile stops the pane, since a pane without it is not safe to load.
@MainActor
enum MarkdownRules {
  static let source = """
    [
      {"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
      {"trigger": {"url-filter": "^\(MarkdownScheme.name):"}, "action": {"type": "ignore-previous-rules"}}
    ]
    """

  static let shared = RuleListCompiler {
    try? await WKContentRuleListStore.default().compileContentRuleList(
      forIdentifier: "uniterm.markdown.rules", encodedContentRuleList: source)
  }

  static func compiled() async -> WKContentRuleList? {
    await shared.compiled()
  }
}

/// Compiles one rule list and shares the result among the panes that ask. A failed compile is
/// forgotten, so the next pane tries again and one bad moment does not break Markdown until relaunch.
@MainActor
final class RuleListCompiler {
  private let compile: @MainActor () async -> WKContentRuleList?
  private var compiling: Task<WKContentRuleList?, Never>?

  init(compile: @escaping @MainActor () async -> WKContentRuleList?) {
    self.compile = compile
  }

  func compiled() async -> WKContentRuleList? {
    if let compiling { return await compiling.value }

    let compile = compile
    let task = Task { @MainActor () -> WKContentRuleList? in await compile() }

    compiling = task

    let list = await task.value

    if list == nil, compiling == task { compiling = nil }

    return list
  }
}

/// Shows one rendered Markdown document in a web view with no network, no page script, and its own
/// non-persistent website data.
///
/// The parser and the sanitizer run as user scripts in a named content world, and the page's own
/// world runs nothing. The one message handler is registered for that world only. The page, the
/// document's text, and its relative images come from a scheme handler. A rule list blocks every
/// load outside that scheme. Links open only through the pane's link policy.
@MainActor
final class MarkdownView: NSView, WKNavigationDelegate, WKUIDelegate, ControllerKeyBody {
  static let world = WKContentWorld.world(name: "uniterm.markdown")
  static let handlerName = "uniterm"

  /// The page finished rendering. The anchor is where the page settled.
  var onRendered: (() -> Void)?

  /// The page reports the scroll position changed.
  var onAnchor: ((MarkdownAnchor) -> Void)?

  /// The page could not render the document.
  var onFailed: ((String) -> Void)?

  /// WebKit's content process ended.
  var onTerminated: (() -> Void)?

  /// A user-activated link, for the pane's link policy.
  var onLink: ((URL) -> Void)?

  /// A find action that reached the page.
  var onFindAction: ((BuiltInFindAction) -> Void)? {
    get { webView.onFindAction }
    set { webView.onFindAction = newValue }
  }

  /// True while the view renders a document nobody can see yet. It takes no click and no drop, and
  /// leaves the keyboard alone, since the page under it is the one the user is reading.
  var isStandby = false {
    didSet {
      alphaValue = isStandby ? 0 : 1
      webView.isStandby = isStandby
      webView.setAccessibilityElement(!isStandby)
    }
  }

  private(set) var anchor: MarkdownAnchor?
  private(set) var headings: [MarkdownHeading] = []

  /// True when the document held more headings than the page reports.
  private(set) var headingsCut = false
  private(set) var lineCount = 0
  private(set) var isRendered = false

  /// Counts the documents this view has shown. The page echoes it in every message about a
  /// document, and a message that carries another number is dropped.
  private(set) var generation = 0

  let webView: MarkdownWebView
  let scheme: MarkdownSchemeHandler

  private let controller: WKUserContentController
  private let assets: MarkdownAssets
  private var proxy: Proxy?
  private var palette = ThemePalette.latte
  private var pageReady = false
  private var restoreAnchor: MarkdownAnchor?
  private var closed = false

  /// The web view's size the page last heard of from the pane, and whether a refit request is out
  /// or wanted.
  private var refitSize = NSSize.zero
  private var refitRunning = false
  private var refitWanted = false

  /// Builds the view, or nil when the rule list cannot be compiled. A view without it is never
  /// built.
  static func make(
    assets: MarkdownAssets, limits: TextViewerLimits, sanitizerBypass: Bool = false
  ) async -> MarkdownView? {
    guard let rules = await MarkdownRules.compiled() else { return nil }

    return MarkdownView(
      assets: assets, limits: limits, rules: rules, sanitizerBypass: sanitizerBypass)
  }

  private init(
    assets: MarkdownAssets, limits: TextViewerLimits, rules: WKContentRuleList,
    sanitizerBypass: Bool
  ) {
    self.assets = assets

    scheme = MarkdownSchemeHandler(assets: assets, limits: limits)
    controller = WKUserContentController()

    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    configuration.userContentController = controller
    configuration.setURLSchemeHandler(scheme, forURLScheme: MarkdownScheme.name)

    controller.add(rules)

    webView = MarkdownWebView(frame: .zero, configuration: configuration)

    super.init(frame: .zero)

    let proxy = Proxy(owner: self)
    self.proxy = proxy
    controller.add(proxy, contentWorld: Self.world, name: Self.handlerName)

    for source in [assets.parser, assets.sanitizer, assets.viewer] {
      controller.addUserScript(
        WKUserScript(
          source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
    }

    #if DEBUG
      if sanitizerBypass {
        controller.addUserScript(
          WKUserScript(
            source: Self.bypassScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
            in: Self.world))
      }
    #endif

    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = false
    webView.allowsLinkPreview = false
    webView.isInspectable = false
    webView.translatesAutoresizingMaskIntoConstraints = false
    webView.unregisterDraggedTypes()
    webView.setAccessibilityIdentifier("text-viewer-markdown")

    addSubview(webView)

    NSLayoutConstraint.activate([
      webView.leadingAnchor.constraint(equalTo: leadingAnchor),
      webView.trailingAnchor.constraint(equalTo: trailingAnchor),
      webView.topAnchor.constraint(equalTo: topAnchor),
      webView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    apply(palette)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func layout() {
    super.layout()
    askForSlideRefit()
  }

  /// A slide fits the page's size. The page refits on its own resize event, and the pane asks too,
  /// since WebKit can hold that event back on a loaded machine. A size that changes while a request
  /// is out sends one more request when it returns, so the last size always gets a fit.
  private func askForSlideRefit() {
    let size = webView.frame.size

    guard pageReady, scheme.document?.isSlide == true, size != refitSize else { return }

    refitSize = size
    refitWanted = true

    guard !refitRunning else { return }

    refitRunning = true

    Task { [weak self] in
      while let self, self.refitWanted {
        self.refitWanted = false
        _ = await self.run("window.umViewer.refitSlide()")
      }

      self?.refitRunning = false
    }
  }

  #if DEBUG
    /// Replaces the sanitizer with a pass-through that builds executable markup from the parser's
    /// output. A test uses it to prove the page's policy holds alone. It exists in debug builds
    /// only.
    private static let bypassScript = """
      window.umViewer.sanitize = function (html) {
        const range = document.createRange();
        range.selectNodeContents(document.body);
        return range.createContextualFragment(html);
      };
      """
  #endif

  // MARK: Showing

  /// Loads the page for `document`. `anchor` is where the page scrolls to once it has rendered.
  func show(document: MarkdownDocument, anchor: MarkdownAnchor?) {
    scheme.document = document
    generation += 1
    restoreAnchor = anchor
    self.anchor = anchor
    pageReady = false
    isRendered = false
    headings = []
    headingsCut = false
    lineCount = 0

    webView.load(URLRequest(url: MarkdownScheme.pageURL))
  }

  func apply(_ palette: ThemePalette) {
    self.palette = palette

    appearance = NSAppearance(named: palette.flavor.isDark ? .darkAqua : .aqua)
    webView.appearance = appearance
    webView.underPageBackgroundColor = palette[.base].nsColor

    guard pageReady else { return }

    Task { [weak self] in
      _ = await self?.run(
        "window.umViewer.setTheme(theme)", ["theme": MarkdownTheme.payload(for: palette)])
    }
  }

  func focusPage() {
    window?.makeFirstResponder(webView)
  }

  /// The page takes no typed text, since the sanitizer passes no element that does. A page that is
  /// a standby, or that a message or another body hides, delivers no key.
  var controllerKeyContent: NSView? {
    isStandby || isHiddenOrHasHiddenAncestor ? nil : webView
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    isStandby ? nil : super.hitTest(point)
  }

  /// Tears the page down: the handler, the scripts, and any request still waiting.
  func close() {
    closed = true
    webView.stopLoading()
    controller.removeAllUserScripts()
    controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.world)
    scheme.cancelAll()
    scheme.document = nil
    proxy = nil
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
  }

  /// Runs `body` in the parser's world with `arguments`. Tests use it to read the page's state.
  @discardableResult
  func run(_ body: String, _ arguments: [String: Any] = [:]) async -> Any? {
    guard !closed else { return nil }

    return try? await webView.callAsyncJavaScript(
      body, arguments: arguments, in: nil, contentWorld: Self.world)
  }

  // MARK: Messages

  func receive(_ body: Any) {
    guard !closed, let message = MarkdownMessage(body: body) else { return }

    if message != .ready, MarkdownMessage.generation(of: body) != generation { return }

    switch message {
    case .ready:
      pageReady = true
      startRendering()

    case .rendered(let lines, let found, let cut, let settled):
      lineCount = lines
      headings = found
      headingsCut = cut
      isRendered = true

      if let settled { anchor = settled }

      onRendered?()

    case .anchor(let moved):
      guard isRendered else { return }

      anchor = moved
      onAnchor?(moved)

    case .failed(let reason):
      onFailed?(reason)
    }
  }

  // MARK: Find

  /// What a search in the page found. The page folds case and diacritics the way the other engines
  /// do, and marks each match in the document.
  struct FindOutcome: Equatable {
    var count: Int
    var capped: Bool
  }

  /// Searches the rendered page for `query`. The query is a call argument, so quotes, backslashes,
  /// and markup in it match as text. Returns nil when a newer document replaced this one while the
  /// search ran.
  func find(_ query: String) async -> FindOutcome? {
    let shown = generation

    guard isRendered,
      let result = await run("return window.umViewer.find(query)", ["query": query])
        as? [String: Any],
      shown == generation, let count = (result["count"] as? NSNumber)?.intValue
    else { return nil }

    return FindOutcome(count: count, capped: (result["capped"] as? NSNumber)?.boolValue ?? false)
  }

  /// Makes match `index` the current one and scrolls it into view, opening a closed details element
  /// around it.
  func selectMatch(_ index: Int) async {
    let shown = generation

    guard isRendered, shown == generation else { return }

    _ = await run("return window.umViewer.selectMatch(index)", ["index": index])
  }

  func clearFind() async {
    guard isRendered else { return }

    _ = await run("return window.umViewer.clearFind()")
  }

  /// Scrolls to the heading at `index` in `headings`. Returns false when the page has no such
  /// heading.
  @discardableResult
  func scrollToHeading(_ index: Int) async -> Bool {
    guard isRendered else { return false }

    let found = await run("return window.umViewer.scrollToHeading(index)", ["index": index])

    return (found as? NSNumber)?.boolValue ?? false
  }

  /// Scrolls so the block that starts at `target.line` sits at the top, and returns where the page
  /// landed. Returns nil when a newer document replaced this one first.
  func scroll(to target: MarkdownAnchor) async -> MarkdownAnchor? {
    let shown = generation

    guard isRendered else { return nil }

    _ = await run(
      "return window.umViewer.scrollToAnchor(target)",
      ["target": ["line": target.line, "fraction": target.fraction]])

    guard shown == generation else { return nil }

    return await landedAnchor()
  }

  /// Where the page is scrolled now, read from the page and not from its last scroll report.
  func landedAnchor() async -> MarkdownAnchor? {
    let shown = generation

    guard isRendered,
      let fields = await run("return window.umViewer.currentAnchor()") as? [String: Any],
      shown == generation
    else { return nil }

    return MarkdownMessage.anchor(from: fields)
  }

  /// The first match that lies inside the selection last read, or nil when none does.
  func matchInSelection() async -> Int? {
    guard isRendered,
      let index = (await run("return window.umViewer.matchInSelection()") as? NSNumber)?.intValue,
      index >= 0
    else { return nil }

    return index
  }

  /// The text the reader selected in the page, or nil when nothing is selected.
  func selectedText() async -> String? {
    guard isRendered,
      let text = await run("return window.umViewer.selectedText()") as? String, !text.isEmpty
    else { return nil }

    return text
  }

  private func startRendering() {
    var options: [String: Any] = [
      "theme": MarkdownTheme.payload(for: palette), "generation": generation,
    ]

    if let restoreAnchor {
      options["anchor"] = ["line": restoreAnchor.line, "fraction": restoreAnchor.fraction]
    }

    if scheme.document?.isInline == true { options["inline"] = true }
    if scheme.document?.isSlide == true { options["slide"] = true }
    if scheme.document?.slide?.images != nil { options["images"] = true }

    Task { [weak self] in
      _ = await self?.run("return await window.umViewer.start(options)", ["options": options])
    }
  }

  private final class Proxy: NSObject, WKScriptMessageHandler {
    private weak var owner: MarkdownView?

    init(owner: MarkdownView) {
      self.owner = owner
    }

    func userContentController(
      _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      MainActor.assumeIsolated { owner?.receive(message.body) }
    }
  }

  // MARK: Navigation

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
  ) async -> WKNavigationActionPolicy {
    guard !navigationAction.shouldPerformDownload, let url = navigationAction.request.url else {
      return .cancel
    }

    if MarkdownScheme.isPage(url) { return .allow }

    if navigationAction.navigationType == .linkActivated, !MarkdownScheme.isViewerURL(url) {
      onLink?(url)
    }

    return .cancel
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
  ) async -> WKNavigationResponsePolicy {
    guard let url = navigationResponse.response.url, MarkdownScheme.isViewerURL(url),
      navigationResponse.canShowMIMEType
    else { return .cancel }

    return .allow
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard !closed else { return }

    pageReady = false
    isRendered = false
    onTerminated?()
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url,
      !MarkdownScheme.isViewerURL(url)
    {
      onLink?(url)
    }

    return nil
  }
}
