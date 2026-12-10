import BrowserModel
import Foundation
import WebKit

/// What one tab knows about content blocking: whether the user turned it off here, which rule lists
/// its web view's controller holds, and the load that waits for the lists.
///
/// The tab never holds the lists. It holds what its controller holds, so a toggle or a change to
/// the catalog changes nothing on the page. A list set changes on the controller at three points
/// only, and each is a point where the page on screen is being replaced.
///
/// 1. The main-frame response is allowed. The new document's own requests come after this, so its
///    first subresource is already under the new set. The outgoing page keeps the old set until
///    here, even while a slow load is in flight.
/// 2. The new document commits. A page restored from WebKit's page cache sends no request and
///    gets no response decision, so this is where it takes the chosen set.
/// 3. A load fails before it commits. The set the committed page had goes back, in case the
///    response step had already changed it.
///
/// A response that becomes a download, a canceled load, and a navigation inside one document change
/// nothing, since no new document replaces the page.
@MainActor
final class TabBlocking {
  struct Installed {
    var generation = 0
    var lists: [WKContentRuleList] = []
  }

  enum Outcome {
    case proceed
    case failed(String)

    /// A newer load, a close, or a lost web view took the place of the one that waited.
    case superseded
  }

  @MainActor
  private final class Waiting {
    var resolve: ((Outcome) -> Void)?
    var wait: ContentBlockingCatalog.Wait?
    var cancelTimer: (@MainActor () -> Void)?

    init(_ resolve: @escaping (Outcome) -> Void) {
      self.resolve = resolve
    }

    func finish(_ outcome: Outcome) {
      guard let resolve else { return }

      self.resolve = nil

      wait?.cancel()
      cancelTimer?()
      resolve(outcome)
    }
  }

  let catalog: ContentBlockingCatalog
  private let schedule: BrowserWaitScheduler
  private let timeout: Double

  /// Whether the user turned blocking off in this tab. It lives for the life of the tab, so a web
  /// view rebuilt for the tab keeps it, and a tab restored after a relaunch starts without it.
  private(set) var bypassed = false

  private var installed = Installed()
  private var committed = Installed()
  private var pendingBypass: Bool?
  private var waiting: Waiting?

  init(catalog: ContentBlockingCatalog, schedule: @escaping BrowserWaitScheduler, timeout: Double) {
    self.catalog = catalog
    self.schedule = schedule
    self.timeout = timeout
  }

  /// Whether a load waits for the lists. The tests read it, since a wait has no other sign.
  var isWaiting: Bool { waiting != nil }

  /// Whether the web view's controller holds any rule list now. It is what the page on screen is
  /// under, which a toggle alone never changes.
  var holdsLists: Bool { !installed.lists.isEmpty }

  func toggle() {
    bypassed.toggle()
  }

  private func desired(bypassed: Bool) -> Installed {
    guard !bypassed else { return Installed() }

    let published = catalog.published

    return Installed(generation: published.generation, lists: published.lists)
  }

  private func apply(_ target: Installed, to controller: WKUserContentController) {
    guard target.generation != installed.generation else { return }

    controller.removeAllContentRuleLists()

    for list in target.lists { controller.add(list) }

    installed = target
  }

  // MARK: The three points

  /// A new web view's controller takes the tab's policy before the view loads anything, so a
  /// pop-up, a restored tab, and a view rebuilt after its process ended all start under it.
  func attach(to controller: WKUserContentController) {
    installed = Installed()
    pendingBypass = nil

    apply(desired(bypassed: bypassed), to: controller)

    committed = installed
  }

  /// A main-frame load is allowed. The choice in force now is the one this load takes, so a toggle
  /// made while it waits for its response applies to the load after.
  func noteNavigation() {
    pendingBypass = bypassed
  }

  func beforeResponse(on controller: WKUserContentController) {
    apply(desired(bypassed: pendingBypass ?? bypassed), to: controller)
  }

  func didCommit(on controller: WKUserContentController) {
    if let pendingBypass { apply(desired(bypassed: pendingBypass), to: controller) }

    pendingBypass = nil
    committed = installed
  }

  func didFailProvisional(on controller: WKUserContentController) {
    pendingBypass = nil

    apply(committed, to: controller)
  }

  // MARK: The wait

  /// Holds a main-frame load until the catalog's lists are prepared, then calls `resolve` once. A
  /// tab with blocking off never waits. A load the user asks for after a failure tries the failed
  /// lists again. A newer call, `cancelWait`, and the timeout each end an earlier wait once.
  func gate(resolve: @escaping (Outcome) -> Void) {
    finish(.superseded)

    guard !bypassed else {
      resolve(.proceed)
      return
    }

    switch catalog.readiness {
    case .ready:
      resolve(.proceed)
      return

    case .failed:
      catalog.retryFailed()

    case nil:
      break
    }

    let waiting = Waiting(resolve)

    self.waiting = waiting

    waiting.wait = catalog.whenSettled { [weak self, weak waiting] readiness in
      guard let waiting else { return }

      if self?.waiting === waiting { self?.waiting = nil }

      switch readiness {
      case .ready:
        waiting.finish(.proceed)

      case .failed(let reason):
        waiting.finish(.failed(reason))
      }
    }

    guard waiting.resolve != nil else { return }

    let seconds = timeout

    waiting.cancelTimer = schedule(seconds) { [weak self, weak waiting] in
      guard let waiting else { return }

      if self?.waiting === waiting { self?.waiting = nil }

      waiting.finish(
        .failed("The content blocking lists were not ready after \(Int(seconds)) seconds."))
    }
  }

  func cancelWait() {
    finish(.superseded)
  }

  private func finish(_ outcome: Outcome) {
    guard let waiting else { return }

    self.waiting = nil

    waiting.finish(outcome)
  }

  /// The web view this state described is gone.
  func reset() {
    finish(.superseded)

    installed = Installed()
    committed = Installed()
    pendingBypass = nil
  }
}
