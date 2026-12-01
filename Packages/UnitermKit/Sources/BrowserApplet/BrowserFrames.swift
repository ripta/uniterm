import AppletKit
import Foundation
import WebKit

/// The one isolated world every controller's own scripts run in. Page script cannot see or change
/// what lives here. The frame reporter runs in it, and so will a controller's run-script.
@MainActor
enum ControllerWorld {
  static let world = WKContentWorld.world(name: "uniterm.controller")
}

/// The script that reports each document to uniterm, and the table of what it reports.
///
/// WebKit's frame object does not name a frame across calls, and it carries no parent. So each
/// document's reporter makes a random token and a random link nonce in the controller world. It
/// posts both to its message handler, and WebKit attributes the post to the frame it came from.
/// The token never leaves the controller world.
///
/// A second value, the secret, never leaves the reporter's own closure, so no other frame can read
/// it. A report that retires a frame or links a child must carry the secret the frame announced
/// itself with. Controller code in a same-origin frame can read another frame's token. The secret
/// stops it from retiring that frame or speaking for it, and it can announce only a document of its
/// own.
///
/// A controller-world run-script reads the token from the controller world's own `window`, to check
/// inside its call that the frame still holds the document it was aimed at.
///
/// A subframe's reporter also posts its nonce, alone, to its parent window. The parent's reporter
/// accepts a nonce only when the message's source is one of the parent's own direct child windows,
/// and reports it under its own token. uniterm joins the two reports, so the child's parent is the
/// frame whose reporter heard its nonce.
///
/// What holds: a page can read a nonce, since a message is visible to page listeners, but it
/// cannot make another frame take it, because a reporter ignores a message whose source is not its
/// own child. A nonce names a link and never a document's token. A child can send its parent at
/// most `linksPerChild` nonces, so one frame cannot fill the parent's room for the rest. What does
/// not hold: a hostile child can still announce itself under its true parent with a nonce it chose.
/// That names only itself.
///
/// A document restored from the back-forward cache never reruns this script. Its `pagehide` took
/// the frame off the list, so `pageshow` with `persisted` reports it again, with the same token and
/// nonce, and a restored child links again.
///
/// A frame's origin always comes from WebKit's own frame object and never from the script.
enum FrameReporter {
  static let handlerName = "unitermFrame"

  /// The most link nonces one child window may send its parent.
  static let linksPerChild = 8

  static let source = """
    (function () {
      var handler = window.webkit && window.webkit.messageHandlers
        && window.webkit.messageHandlers.unitermFrame;
      if (!handler) { return; }
      function random() {
        var bytes = new Uint8Array(16);
        crypto.getRandomValues(bytes);
        var text = '';
        for (var index = 0; index < bytes.length; index++) {
          text += (bytes[index] < 16 ? '0' : '') + bytes[index].toString(16);
        }
        return text;
      }
      var token = random();
      var nonce = random();
      var secret = random();
      window.unitermFrameToken = token;
      var live = true;
      var waiting = [];
      var counts = [];
      var children = new Map();
      var childCount = -1;
      function childIndex(source) {
        if (childCount !== window.length) {
          children = new Map();
          childCount = window.length;
          for (var index = 0; index < childCount; index++) { children.set(window[index], index); }
        }
        var found = children.get(source);
        return found === undefined ? -1 : found;
      }
      function announce(again) {
        handler.postMessage({ t: 'doc', token: token, secret: secret, nonce: nonce, again: again });
        if (window.parent !== window) {
          try { window.parent.postMessage({ uniterm: nonce }, '*'); } catch (error) {}
        }
      }
      function link(value) {
        handler.postMessage({ t: 'link', token: token, secret: secret, link: value });
      }
      announce(false);
      window.addEventListener('message', function (event) {
        var data = event.data;
        if (!data || typeof data !== 'object') { return; }
        if (typeof data.uniterm !== 'string' || data.uniterm.length !== 32) { return; }
        var index = childIndex(event.source);
        if (index < 0) { return; }
        counts[index] = (counts[index] || 0) + 1;
        if (counts[index] > \(linksPerChild)) { return; }
        if (!live) {
          if (waiting.length < 256) { waiting.push(data.uniterm); }
          return;
        }
        link(data.uniterm);
      }, true);
      window.addEventListener('pagehide', function () {
        live = false;
        handler.postMessage({ t: 'gone', token: token, secret: secret });
      });
      window.addEventListener('pageshow', function (event) {
        if (!event.persisted || live) { return; }
        live = true;
        counts = [];
        announce(true);
        while (waiting.length > 0) { link(waiting.shift()); }
      });
    })();
    """

  /// Adds the reporter's message handler. The script itself is the user-script owner's.
  @MainActor
  static func install(
    in controller: WKUserContentController, handler: any WKScriptMessageHandler,
    scripts: TabUserScripts
  ) {
    controller.add(handler, contentWorld: ControllerWorld.world, name: handlerName)
    scripts.setFrameReporter(true)
  }
}

/// Holds the reporter's handler weakly. WebKit keeps a handler for as long as its controller
/// lives, and a strong reference back to the table would make a cycle through the tab.
@MainActor
final class FrameReportProxy: NSObject, WKScriptMessageHandler {
  private weak var table: BrowserFrameTable?

  init(table: BrowserFrameTable) {
    self.table = table
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    table?.receive(message.body, from: message.frameInfo)
  }
}

/// The documents a tab's reporters have named, each with an ID that uniterm assigns. An ID names
/// one document in one frame. A new document in the same iframe gets a new ID.
@MainActor
final class BrowserFrameTable {
  struct Frame {
    let id: String
    let token: String
    let secret: String
    let nonce: String
    let origin: String
    var parent: String?
    let isMain: Bool

    /// Kept for the milestone that runs a script in a frame, which targets it through this.
    let info: WKFrameInfo
  }

  /// Linked frames kept at once. A page that makes more drops its oldest subframes. Each was
  /// announced when it linked, so a dropped one is only gone from the list.
  static let capacity = 256

  /// Documents kept while they wait for their parent's report. A page that makes more drops the
  /// oldest waiting ones, which are never announced.
  static let waitingCapacity = 1024

  /// Set while the tab belongs to a controller. A table with no owner keeps no frame list, so a
  /// page the user browses grows no table.
  var isRecording = false

  /// The token of the main document on screen, which a reporter announced. It is kept even when no
  /// controller owns the tab, since a scripted page keeps a marker after its run ends, and the
  /// marker follows the document. A same-document navigation never changes it, and a page restored
  /// from the back-forward cache announces the same token again.
  private(set) var mainToken: String?
  private var mainSecret: String?

  /// Told when a main document announces itself, new or restored.
  var onMainDocument: ((String) -> Void)?

  /// Told of each frame once its parent is known, or at once for a main frame.
  var onAppeared: ((Frame) -> Void)?

  /// Every frame the table keeps, by token. Each report finds what it needs here and in the
  /// indexes below, never by walking the list, so a page that makes a thousand frames costs the main
  /// thread the same per report as one that makes two.
  private var byToken: [String: Entry] = [:]

  /// The waiting subframes that announced each link nonce, oldest first. It holds exactly the
  /// subframes whose parent is not known yet.
  private var byNonce: [String: [String]] = [:]

  /// Waiting and linked subframes, each with the oldest at the top, for dropping past a capacity.
  private var waiting = OldestFrames()
  private var linked = OldestFrames()
  private var waitingCount = 0
  private var linkedCount = 0
  private var serial = 0

  private struct Entry {
    var frame: Frame
    let serial: Int

    var isWaiting: Bool { !frame.isMain && frame.parent == nil }
    var isLinked: Bool { !frame.isMain && frame.parent != nil }
  }

  /// The frames of the page on screen, oldest first.
  var live: [Frame] { byToken.values.sorted { $0.serial < $1.serial }.map(\.frame) }

  func reset() {
    clear()
  }

  private func clear() {
    byToken = [:]
    byNonce = [:]
    waiting = OldestFrames()
    linked = OldestFrames()
    waitingCount = 0
    linkedCount = 0
  }

  /// A report from a document's reporter. Anything that is not a well-formed report is dropped.
  func receive(_ body: Any, from info: WKFrameInfo) {
    guard let report = body as? [String: Any], let kind = report["t"] as? String,
      let token = report["token"] as? String, Self.isToken(token)
    else { return }

    guard let secret = report["secret"] as? String, Self.isToken(secret) else { return }

    if info.isMainFrame {
      if kind == "doc", let nonce = report["nonce"] as? String, Self.isToken(nonce) {
        mainToken = token
        mainSecret = secret
        onMainDocument?(token)
      } else if kind == "gone", token == mainToken, secret == mainSecret {
        mainToken = nil
        mainSecret = nil
      }
    }

    guard isRecording else { return }

    switch kind {
    case "doc":
      guard let nonce = report["nonce"] as? String, Self.isToken(nonce) else { return }

      add(
        token: token, secret: secret, nonce: nonce, info: info,
        restored: report["again"] as? Bool == true)

    case "link":
      guard let link = report["link"] as? String, Self.isToken(link) else { return }

      attach(link: link, toFrameWith: token, secret: secret, reportedBy: info)

    case "gone":
      guard byToken[token]?.frame.secret == secret else { return }

      forget(token)

    default:
      return
    }
  }

  private static func isToken(_ text: String) -> Bool {
    text.utf8.count == 32
      && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
  }

  private func add(
    token: String, secret: String, nonce: String, info: WKFrameInfo, restored: Bool
  ) {
    guard byToken[token] == nil else { return }

    // A restored page reports its frames in no fixed order, so a main frame that is restored
    // never clears the ones that reported before it.
    if info.isMainFrame, !restored { clear() }

    serial += 1

    let frame = Frame(
      id: "f\(serial)", token: token, secret: secret, nonce: nonce, origin: Self.origin(of: info),
      parent: nil,
      isMain: info.isMainFrame, info: info)

    byToken[token] = Entry(frame: frame, serial: serial)

    if frame.isMain {
      onAppeared?(frame)
      return
    }

    byNonce[nonce, default: []].append(token)
    waiting.insert(token, serial: serial)
    waitingCount += 1

    if waitingCount > Self.waitingCapacity,
      let drop = waiting.popOldest(where: { self.isCurrent($0, $1, waiting: true) })
    {
      forget(drop)
    }

    waiting.prune(keeping: waitingCount) { self.isCurrent($0, $1, waiting: true) }
  }

  private func attach(
    link: String, toFrameWith parentToken: String, secret: String, reportedBy info: WKFrameInfo
  ) {
    guard let parent = byToken[parentToken]?.frame, parent.secret == secret,
      let child = byNonce[link]?.first, child != parentToken,
      var entry = byToken[child]
    else { return }

    unindexNonce(of: entry.frame)
    entry.frame.parent = parent.id
    byToken[child] = entry
    waitingCount -= 1
    linkedCount += 1
    linked.insert(child, serial: entry.serial)

    onAppeared?(entry.frame)

    if linkedCount > Self.capacity,
      let drop = linked.popOldest(where: { self.isCurrent($0, $1, waiting: false) })
    {
      forget(drop)
    }

    linked.prune(keeping: linkedCount) { self.isCurrent($0, $1, waiting: false) }
  }

  /// Whether a heap entry still names the frame it was made for, in the state its heap orders. A
  /// frame restored from the back-forward cache keeps its token but gets a new serial, so an entry
  /// from before it left is stale.
  private func isCurrent(_ token: String, _ serial: Int, waiting: Bool) -> Bool {
    guard let entry = byToken[token], entry.serial == serial else { return false }

    return waiting ? entry.isWaiting : entry.isLinked
  }

  /// Takes a frame off the list, and out of every index and count that holds it.
  private func forget(_ token: String) {
    guard let entry = byToken.removeValue(forKey: token) else { return }

    if entry.isWaiting {
      unindexNonce(of: entry.frame)
      waitingCount -= 1
    } else if entry.isLinked {
      linkedCount -= 1
    }
  }

  private func unindexNonce(of frame: Frame) {
    byNonce[frame.nonce]?.removeAll { $0 == frame.token }

    if byNonce[frame.nonce]?.isEmpty == true { byNonce[frame.nonce] = nil }
  }

  /// The origin WebKit attributes to a frame, as scheme, host, and port. An opaque origin, which
  /// has no host, reads as `null`.
  static func origin(of info: WKFrameInfo) -> String {
    let origin = info.securityOrigin

    guard !origin.protocol.isEmpty, !origin.host.isEmpty else { return "null" }

    let port = origin.port > 0 ? ":\(origin.port)" : ""

    return BrowserEventFields.cut(
      "\(origin.protocol)://\(origin.host)\(port)", to: BrowserEventLimits.originBytes
    ).text
  }
}

/// Frames ordered by serial, the oldest at the top. A frame that left the list or changed state
/// stays in the heap until it reaches the top or a prune clears it. The caller says which tokens
/// are still current, so a stale entry is skipped, and the heap never holds more than about twice
/// the frames it orders.
private struct OldestFrames {
  private var heap: [(serial: Int, token: String)] = []

  mutating func insert(_ token: String, serial: Int) {
    heap.append((serial, token))
    siftUp(heap.count - 1)
  }

  /// Removes and returns the oldest current token.
  mutating func popOldest(where isCurrent: (String, Int) -> Bool) -> String? {
    while let top = heap.first {
      removeTop()

      if isCurrent(top.token, top.serial) { return top.token }
    }

    return nil
  }

  /// Rebuilds the heap from its current entries once stale ones outnumber them.
  mutating func prune(keeping current: Int, where isCurrent: (String, Int) -> Bool) {
    guard heap.count > 2 * current + 64 else { return }

    let kept = heap.filter { isCurrent($0.token, $0.serial) }

    heap = []

    for item in kept { insert(item.token, serial: item.serial) }
  }

  private mutating func removeTop() {
    heap.swapAt(0, heap.count - 1)
    heap.removeLast()

    var index = 0

    while true {
      let left = 2 * index + 1
      let right = left + 1
      var smallest = index

      if left < heap.count, heap[left].serial < heap[smallest].serial { smallest = left }
      if right < heap.count, heap[right].serial < heap[smallest].serial { smallest = right }
      if smallest == index { return }

      heap.swapAt(index, smallest)
      index = smallest
    }
  }

  private mutating func siftUp(_ start: Int) {
    var index = start

    while index > 0 {
      let parent = (index - 1) / 2

      if heap[parent].serial <= heap[index].serial { return }

      heap.swapAt(parent, index)
      index = parent
    }
  }
}
