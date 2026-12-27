import AppletKit
import Foundation
import SourceAccess
import UniformTypeIdentifiers
import WebKit

/// What the Markdown page may load, and under which policy.
enum MarkdownScheme {
  static let name = "uniterm-markdown"
  static let pageURL = URL(string: "uniterm-markdown://app/index.html")!

  /// Images and the document's text come from the viewer's own scheme and nowhere else. The page
  /// runs no script of its own. The user scripts in the parser's world are exempt from this
  /// policy, which is how WebKit treats a content world, so `script-src 'none'` costs the viewer
  /// nothing and denies every script the document might carry.
  static let contentSecurityPolicy = [
    "default-src 'none'",
    "img-src \(name):",
    "style-src \(name):",
    "connect-src \(name):",
    "script-src 'none'",
    "frame-src 'none'",
    "object-src 'none'",
    "media-src 'none'",
    "font-src 'none'",
    "form-action 'none'",
    "base-uri 'none'",
    "frame-ancestors 'none'",
  ].joined(separator: "; ")

  static func isViewerURL(_ url: URL) -> Bool {
    url.scheme?.lowercased() == name
  }

  /// Whether `url` is the page itself, possibly with a fragment.
  static func isPage(_ url: URL) -> Bool {
    guard isViewerURL(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return false }

    parts.fragment = nil

    return parts.url == pageURL
  }
}

/// The document a Markdown pane serves. The text was read in full, off the main thread, and the
/// folder is what relative images resolve against.
struct MarkdownDocument: Sendable {
  let text: Data
  let folder: ConfinedFile.Folder?

  /// True for Markdown a program sent. It has no folder, so the page shows an image's alt text
  /// where a file's page would ask for the image.
  var isInline = false

  /// Set for Markdown a program sent with the slide style. The page sizes its type to the pane.
  var slide: SlideContent?

  var isSlide: Bool { slide != nil }
}

/// What a program sent with the slide style besides the text. The grant of images lives and ends
/// with the content, so a slide that renders again reads its images only while the run's grant
/// stands. Content restored from an undo holds none.
struct SlideContent: Sendable {
  let images: ImageFolderGrant?
}

/// Serves the Markdown page, its stylesheet, the document's text, and the images the document
/// names by relative path. Nothing else loads. An unknown route, a refused image path, and any
/// failure answer 404 with an empty body.
///
/// A reply must never reach a task WebKit has stopped, so the handler tracks the live tasks and
/// drops a reply for any other. Image bytes are read off the main thread.
@MainActor
final class MarkdownSchemeHandler: NSObject, WKURLSchemeHandler {
  var document: MarkdownDocument? {
    didSet {
      imageBudget = ImageBudget()
      cancelDraws()
    }
  }

  /// The document the next load of the page is for. The page carries it, and says it back when it
  /// is ready.
  var load = 0

  /// What the current document's grant-read images have used. A new document starts a new one, and
  /// a read that began under an earlier document finds its budget gone and counts against nothing.
  private final class ImageBudget {
    var reading = 0
    var served = 0
    var waiting: [() -> Void] = []
  }

  private var imageBudget = ImageBudget()

  private let assets: MarkdownAssets
  private let limits: TextViewerLimits

  /// The tasks still waiting, by a serial the handler gives each request. An image read finishes
  /// later, and by then WebKit may have stopped its task and reused the object's address for a new
  /// one. A serial is never reused, so a late reply finds nothing to answer.
  private var live: [Int: any WKURLSchemeTask] = [:]
  private var serials: [ObjectIdentifier: Int] = [:]
  private var nextSerial = 0

  /// The page draws still running, by request. A page draw never counts against the image budget,
  /// since it holds no file bytes the page keeps. Its cost is the helper it starts, which the
  /// drawer's limit bounds.
  private var draws: [Int: Task<Void, Never>] = [:]
  private let pageDrawer: PageDrawer

  init(assets: MarkdownAssets, limits: TextViewerLimits, pageDrawer: PageDrawer? = nil) {
    self.assets = assets
    self.limits = limits

    var settings = DocumentHelperSettings.bundled
    settings.limits = limits

    self.pageDrawer = pageDrawer ?? PageDrawer(settings: settings)
  }

  /// The number of page draws that have not answered, which tests read.
  var pendingDraws: Int { draws.count }

  func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
    nextSerial += 1

    let id = nextSerial
    live[id] = urlSchemeTask
    serials[ObjectIdentifier(urlSchemeTask)] = id

    guard let url = urlSchemeTask.request.url, url.host == "app" else {
      finish(id, status: 404)
      return
    }

    switch url.path {
    case "/index.html":
      serve(
        id, assets.page.replacingOccurrences(of: "data-load=\"0\"", with: "data-load=\"\(load)\""),
        type: "text/html; charset=utf-8")

    case "/viewer.css":
      serve(id, assets.stylesheet, type: "text/css; charset=utf-8")

    case "/document":
      guard let document else {
        finish(id, status: 404)
        return
      }

      serve(id, document.text, type: "text/plain; charset=utf-8")

    case "/image":
      serveImage(id, url: url)

    default:
      finish(id, status: 404)
    }
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
    guard let id = serials.removeValue(forKey: ObjectIdentifier(urlSchemeTask)) else { return }

    live[id] = nil
    draws.removeValue(forKey: id)?.cancel()
  }

  /// Ends every request still waiting, as when the pane closes. A page draw in flight loses its
  /// helper, and nothing answers it. A 404 would make the page drop the image for good.
  func cancelAll() {
    live.removeAll()
    serials.removeAll()
    cancelDraws()
  }

  /// Ends every page draw. A new document, a closing pane, and a web content process that ended
  /// all come here, so no helper outlives the slide it drew for.
  func cancelDraws() {
    let running = draws

    draws.removeAll()

    for task in running.values { task.cancel() }
  }

  /// Forgets request `id` and hands back its task, or nil when WebKit already stopped it.
  private func release(_ id: Int) -> (any WKURLSchemeTask)? {
    guard let task = live.removeValue(forKey: id) else { return nil }

    serials[ObjectIdentifier(task)] = nil

    return task
  }

  private func serveImage(_ id: Int, url: URL) {
    guard let document,
      let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .first(where: { $0.name == "p" })?.value
    else {
      finish(id, status: 404)
      return
    }

    // The page reads the document with U+FFFD in place of each byte that is not text. So in such a
    // document, a name that holds one may be a repair that names another file.
    guard !name.contains("\u{FFFD}") || String(validating: document.text, as: UTF8.self) != nil
    else {
      finish(id, status: 404)
      return
    }

    guard let kind = Self.imageKind(forName: name) else {
      finish(id, status: 404)
      return
    }

    let type: String

    switch kind {
    case .raster(let mime):
      type = mime

    case .pdfPage:
      servePage(id, name: name, url: url, document: document)
      return
    }

    let limit = limits.maxMarkdownImageBytes

    // The grant belongs to the document this request found. A later document never lends its own.
    // The read asks the grant again before it hands the bytes back, and the reply goes out at once
    // with nothing suspended in between, so a grant that ended serves nothing.
    if let images = document.slide?.images {
      let budget = imageBudget

      queueRead(budget) { [weak self] in
        Task { [weak self] in
          guard let self else { return }

          defer { readEnded(budget) }

          guard budget.served < limits.maxSlideImageBytes else {
            finish(id, status: 404)
            return
          }

          let bytes = await images.readImage(named: name, limit: limit)

          guard let data = bytes, budget.served + data.count <= limits.maxSlideImageBytes else {
            finish(id, status: 404)
            return
          }

          budget.served += data.count
          serve(id, data, type: type)
        }
      }

      return
    }

    guard let folder = document.folder else {
      finish(id, status: 404)
      return
    }

    Task { [weak self] in
      let bytes = await Self.readImage(name: name, folder: folder, limit: limit)

      guard let self else { return }

      switch bytes {
      case .some(let data):
        serve(id, data, type: type)

      case .none:
        finish(id, status: 404)
      }
    }
  }

  /// Starts `read` now, or when a running read ends, so a slide that names hundreds of images
  /// never holds more than the limit's reads in memory at once.
  private func queueRead(_ budget: ImageBudget, _ read: @escaping () -> Void) {
    guard budget.reading < limits.maxConcurrentSlideImageReads else {
      budget.waiting.append(read)
      return
    }

    budget.reading += 1
    read()
  }

  private func readEnded(_ budget: ImageBudget) {
    budget.reading -= 1

    guard !budget.waiting.isEmpty else { return }

    let next = budget.waiting.removeFirst()

    budget.reading += 1
    next()
  }

  /// What a name's extension says the file is.
  enum ImageKind: Equatable {
    case raster(mime: String)

    /// A PDF, of which the page draws one page.
    case pdfPage
  }

  /// The kind of image the viewer serves for a name, by its extension in any letter case. A name
  /// with any other extension is not an image, and nothing loads.
  nonisolated static func imageKind(forName name: String) -> ImageKind? {
    let ext = (name as NSString).pathExtension.lowercased()

    if ext == "pdf" { return .pdfPage }

    guard !ext.isEmpty, let type = UTType(filenameExtension: ext), type.conforms(to: .image),
      let mime = type.preferredMIMEType
    else { return nil }

    return .raster(mime: mime)
  }

  /// Draws the page a request names and answers with a bitmap of it.
  ///
  /// The reply never waits on the draw for anything but the image itself, and the page's load
  /// reply is no part of it. A draw that was cancelled gets no answer at all.
  private func servePage(_ id: Int, name: String, url: URL, document: MarkdownDocument) {
    guard let request = PageRequest(url: url, limits: limits) else {
      finish(id, status: 404)
      return
    }

    let limit = limits.maxPDFBytes
    let drawer = pageDrawer

    guard document.slide?.images != nil || document.folder != nil else {
      finish(id, status: 404)
      return
    }

    let grant = document.slide?.images
    let folder = document.folder

    draws[id] = Task { [weak self] in
      let end: PageDrawEnd

      func draw(_ file: OpenedDocumentFile) async -> PageDrawEnd {
        await drawer.draw(
          file: file, page: request.page, width: request.width, height: request.height)
      }

      if let grant {
        end =
          await grant.withFile(named: name, limit: limit) { granted -> PageDrawEnd? in
            guard let file = OpenedDocumentFile.adopting(granted, path: name) else {
              return .failed
            }

            return await draw(file)
          } ?? .failed
      } else if let folder {
        if let file = await Self.openConfined(name: name, folder: folder, limit: limit) {
          end = await draw(file)
        } else {
          end = .failed
        }
      } else {
        end = .failed
      }

      guard !Task.isCancelled, let self else { return }

      switch end {
      case .cancelled:
        return

      case .failed:
        draws[id] = nil
        finish(id, status: 404)

      case .bitmap(let data):
        draws[id] = nil
        serve(id, data, type: BitmapEncoding.mimeType)
      }
    }
  }

  @concurrent
  private static func openConfined(
    name: String, folder: ConfinedFile.Folder, limit: Int
  ) async -> OpenedDocumentFile? {
    switch ConfinedFile.open(name: name, in: folder) {
    case .failure:
      return nil

    case .success(let opened):
      guard opened.info.size <= limit else {
        Darwin.close(opened.descriptor)
        return nil
      }

      return OpenedDocumentFile(adopting: opened.descriptor, path: name, size: opened.info.size)
    }
  }

  @concurrent
  private static func readImage(name: String, folder: ConfinedFile.Folder, limit: Int) async
    -> Data?
  {
    switch ConfinedFile.open(name: name, in: folder) {
    case .failure:
      return nil

    case .success(let opened):
      defer { Darwin.close(opened.descriptor) }

      switch RegularFile.read(
        descriptor: opened.descriptor, path: name, size: opened.info.size, limit: limit)
      {
      case .success(let data): return data
      case .failure: return nil
      }
    }
  }

  private func serve(_ id: Int, _ text: String, type: String) {
    serve(id, Data(text.utf8), type: type)
  }

  private func serve(_ id: Int, _ data: Data, type: String) {
    guard let url = live[id]?.request.url else { return }

    let headers = [
      "Content-Type": type,
      "Content-Length": String(data.count),
      "Cache-Control": "no-store",
      "Content-Security-Policy": MarkdownScheme.contentSecurityPolicy,
      "X-Content-Type-Options": "nosniff",
    ]

    guard
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
    else {
      finish(id, status: 404)
      return
    }

    guard let task = release(id) else { return }

    task.didReceive(response)
    task.didReceive(data)
    task.didFinish()
  }

  private func finish(_ id: Int, status: Int) {
    guard let task = release(id) else { return }

    guard let url = task.request.url,
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Length": "0", "Cache-Control": "no-store"])
    else {
      task.didFailWithError(URLError(.badURL))
      return
    }

    task.didReceive(response)
    task.didFinish()
  }
}
