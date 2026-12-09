import DocumentWire
import Foundation
import TextViewerModel

/// Holds a PDF page draw back until fewer than the limit run, in the order the draws asked.
///
/// A pane owns one, and the page it shows and the page that renders beside it share it, so the
/// stated number of helpers holds across both. A waiting draw that is cancelled leaves the line at
/// once and never takes a turn.
@MainActor
final class PageDrawLimiter {
  let limit: Int

  private(set) var running = 0

  /// The most draws that ran at one moment, which tests read.
  private(set) var peak = 0

  private var waiters: [(id: Int, continuation: CheckedContinuation<Bool, Never>)] = []
  private var nextID = 0

  init(limit: Int) {
    self.limit = max(1, limit)
  }

  var waiting: Int { waiters.count }

  /// Waits for a turn. Returns false when the wait was cancelled, and then the caller holds no
  /// turn and must not release one.
  func acquire() async -> Bool {
    if Task.isCancelled { return false }

    if running < limit, waiters.isEmpty {
      take()
      return true
    }

    nextID += 1

    let id = nextID

    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(returning: false)
          return
        }

        waiters.append((id, continuation))
      }
    } onCancel: {
      Task { @MainActor in self.drop(id) }
    }
  }

  func release() {
    running -= 1

    guard !waiters.isEmpty else { return }

    let next = waiters.removeFirst()

    take()
    next.continuation.resume(returning: true)
  }

  private func take() {
    running += 1
    peak = max(peak, running)
  }

  private func drop(_ id: Int) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }

    waiters.remove(at: index).continuation.resume(returning: false)
  }
}

/// What a request for a PDF page asks, read from the page's own URL. The URL comes from a page
/// that renders untrusted Markdown, so every value is checked here and none is trusted.
///
/// The page counts from 1. A missing page means page 1, and a page that is not plain digits, is
/// zero, or is past the protocol's bound refuses the request. The box is clamped to the draw's side
/// bound and to the pixel cap, keeping its shape, so a huge number asks for no more than the helper
/// draws.
struct PageRequest: Equatable {
  let page: Int
  let width: Int
  let height: Int

  init?(url: URL, limits: TextViewerLimits) {
    guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
      return nil
    }

    func value(_ name: String) -> String? {
      items.first(where: { $0.name == name })?.value
    }

    func digits(_ text: String?) -> Int? {
      guard let text, !text.isEmpty, text.count <= 9, text.allSatisfy({ $0.isASCII && $0.isNumber })
      else { return nil }

      return Int(text)
    }

    var page = 1

    if let given = value("page") {
      guard let parsed = digits(given) else { return nil }

      page = parsed
    }

    guard page >= 1, page <= DocumentProtocol.maxPage, let asked = digits(value("w")),
      let high = digits(value("h")), asked >= 1, high >= 1
    else { return nil }

    var width = min(asked, limits.maxPageSide)
    var height = min(high, limits.maxPageSide)

    if width * height > limits.maxImagePixels {
      let shrink = (Double(limits.maxImagePixels) / Double(width * height)).squareRoot()

      width = max(1, Int(Double(width) * shrink))
      height = max(1, Int(Double(height) * shrink))
    }

    self.page = page
    self.width = width
    self.height = height
  }
}

/// How one page draw ended.
enum PageDrawEnd: Sendable {
  /// The page as a bitmap file, ready to serve.
  case bitmap(Data)

  /// The page cannot be shown: the helper declined, stopped, or sent what the app refused.
  case failed

  /// A newer slide, a stopped request, or a closing pane ended the draw. It has no answer.
  case cancelled
}

/// Draws PDF pages, each in a helper of its own, under the pane's limit.
///
/// The helper keeps no document between draws. Cancelling the task that awaits a draw kills its
/// helper, or takes it out of the line when it never started.
///
/// A turn lasts through the encode, so no more than the limit of raw pages and bitmaps are alive
/// at once. At the 16 million pixel cap that is 2 turns of 64 MB raw plus 64 MB encoded, 256 MB
/// for the pane, before the served body is handed to WebKit.
@MainActor
final class PageDrawer {
  let settings: DocumentHelperSettings
  let limiter: PageDrawLimiter

  /// How many helper processes this drawer has started, which tests read.
  private(set) var helperStarts = 0

  private var active: [ObjectIdentifier: DocumentHelperJob] = [:]

  init(settings: DocumentHelperSettings) {
    self.settings = settings
    limiter = PageDrawLimiter(limit: settings.limits.maxConcurrentPageDraws)
  }

  /// The helpers drawing now.
  var activeProcessIDs: [pid_t] { active.values.compactMap(\.processID) }

  func draw(file: OpenedDocumentFile, page: Int, width: Int, height: Int) async -> PageDrawEnd {
    guard await limiter.acquire() else { return .cancelled }

    defer { limiter.release() }

    guard !Task.isCancelled else { return .cancelled }

    let job = DocumentHelperJob(settings: settings)
    let key = ObjectIdentifier(job)

    active[key] = job
    helperStarts += 1

    defer { active[key] = nil }

    let outcome = await withTaskCancellationHandler {
      await job.drawPage(file: file, page: page, width: width, height: height)
    } onCancel: {
      Task { @MainActor in job.cancel() }
    }

    switch outcome {
    case .success(let image):
      guard !Task.isCancelled else { return .cancelled }

      guard let data = await BitmapEncoding.encode(image) else { return .failed }

      return Task.isCancelled ? .cancelled : .bitmap(data)

    case .failure(.cancelled): return .cancelled
    case .failure: return Task.isCancelled ? .cancelled : .failed
    }
  }
}

/// Wraps raw pixels as a Windows bitmap, which WebKit decodes with its own reader and the app
/// needs no codec to write.
///
/// The bitmap is uncompressed, 32 bits a pixel, top-down. The pixels come from a page drawn on
/// white, so every alpha byte is opaque and the premultiplied form equals the plain one.
enum BitmapEncoding {
  static let mimeType = "image/bmp"

  @concurrent
  static func encode(_ image: RawImage) async -> Data? {
    encodeBlocking(image)
  }

  static func encodeBlocking(_ image: RawImage) -> Data? {
    let width = image.width
    let height = image.height

    guard width > 0, height > 0, width <= Int(Int32.max), height <= Int(Int32.max) else {
      return nil
    }

    let (area, areaOverflow) = width.multipliedReportingOverflow(by: height)
    let (bytes, bytesOverflow) = area.multipliedReportingOverflow(by: 4)

    guard !areaOverflow, !bytesOverflow, image.pixels.count == bytes else { return nil }

    let headerSize = 14 + 40
    let (total, totalOverflow) = headerSize.addingReportingOverflow(bytes)

    guard !totalOverflow, total <= Int(UInt32.max) else { return nil }

    var header: [UInt8] = [0x42, 0x4D]

    header += le32(UInt32(total))
    header += le32(0)
    header += le32(UInt32(headerSize))
    header += le32(40)
    header += le32(UInt32(width))
    header += le32(UInt32(bitPattern: Int32(-height)))
    header += le16(1)
    header += le16(32)
    header += le32(0)
    header += le32(UInt32(bytes))
    header += le32(2835)
    header += le32(2835)
    header += le32(0)
    header += le32(0)

    var out = Data(count: total)

    out.withUnsafeMutableBytes { target in
      let destination = target.bindMemory(to: UInt8.self)

      for (offset, byte) in header.enumerated() { destination[offset] = byte }

      image.pixels.withUnsafeBytes { source in
        let pixels = source.bindMemory(to: UInt8.self)

        for offset in stride(from: 0, to: pixels.count, by: 4) {
          destination[headerSize + offset] = pixels[offset + 2]
          destination[headerSize + offset + 1] = pixels[offset + 1]
          destination[headerSize + offset + 2] = pixels[offset]
          destination[headerSize + offset + 3] = pixels[offset + 3]
        }
      }
    }

    return out
  }

  private static func le16(_ value: UInt16) -> [UInt8] {
    [UInt8(value & 0xFF), UInt8(value >> 8)]
  }

  private static func le32(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) }
  }
}
