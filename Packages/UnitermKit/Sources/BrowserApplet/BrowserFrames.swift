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
        handler.postMessage({ t: 'doc', token: token, nonce: nonce, again: again });
        if (window.parent !== window) {
          try { window.parent.postMessage({ uniterm: nonce }, '*'); } catch (error) {}
        }
      }
      function link(value) {
        handler.postMessage({ t: 'link', token: token, link: value });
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
        handler.postMessage({ t: 'gone', token: token });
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

  @MainActor
  static func install(in controller: WKUserContentController, handler: any WKScriptMessageHandler) {
    controller.add(handler, contentWorld: ControllerWorld.world, name: handlerName)
    controller.addUserScript(
      WKUserScript(
        source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false,
        in: ControllerWorld.world))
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

  /// Set while the tab belongs to a controller. A table with no owner keeps nothing, so a page the
  /// user browses grows no table.
  var isRecording = false

  /// Told of each frame once its parent is known, or at once for a main frame.
  var onAppeared: ((Frame) -> Void)?

  private(set) var frames: [Frame] = []
  private var serial = 0

  /// The frames of the page on screen, oldest first.
  var live: [Frame] { frames }

  func reset() {
    frames = []
  }

  /// A report from a document's reporter. Anything that is not a well-formed report is dropped.
  func receive(_ body: Any, from info: WKFrameInfo) {
    guard isRecording, let report = body as? [String: Any], let kind = report["t"] as? String,
      let token = report["token"] as? String, Self.isToken(token)
    else { return }

    switch kind {
    case "doc":
      guard let nonce = report["nonce"] as? String, Self.isToken(nonce) else { return }

      add(token: token, nonce: nonce, info: info, restored: report["again"] as? Bool == true)

    case "link":
      guard let link = report["link"] as? String, Self.isToken(link) else { return }

      attach(link: link, toFrameWith: token, reportedBy: info)

    case "gone":
      frames.removeAll { $0.token == token }

    default:
      return
    }
  }

  private static func isToken(_ text: String) -> Bool {
    text.utf8.count == 32
      && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
  }

  private func add(token: String, nonce: String, info: WKFrameInfo, restored: Bool) {
    guard !frames.contains(where: { $0.token == token }) else { return }

    // A restored page reports its frames in no fixed order, so a main frame that is restored
    // never clears the ones that reported before it.
    if info.isMainFrame, !restored { frames.removeAll() }

    serial += 1

    let frame = Frame(
      id: "f\(serial)", token: token, nonce: nonce, origin: Self.origin(of: info), parent: nil,
      isMain: info.isMainFrame, info: info)

    frames.append(frame)

    if frame.isMain {
      onAppeared?(frame)
    } else if frames.filter({ !$0.isMain && $0.parent == nil }).count > Self.waitingCapacity,
      let drop = frames.firstIndex(where: { !$0.isMain && $0.parent == nil })
    {
      frames.remove(at: drop)
    }
  }

  private func attach(link: String, toFrameWith parentToken: String, reportedBy info: WKFrameInfo) {
    guard let parent = frames.first(where: { $0.token == parentToken }),
      let index = frames.firstIndex(where: { $0.nonce == link && $0.parent == nil && !$0.isMain }),
      frames[index].id != parent.id
    else { return }

    frames[index].parent = parent.id
    onAppeared?(frames[index])

    if frames.filter({ !$0.isMain && $0.parent != nil }).count > Self.capacity,
      let drop = frames.firstIndex(where: { !$0.isMain && $0.parent != nil })
    {
      frames.remove(at: drop)
    }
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
