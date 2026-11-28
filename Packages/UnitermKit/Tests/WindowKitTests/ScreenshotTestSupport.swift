import AppKit
import AppletKit
import XCTest

@testable import WindowKit

/// An applet that captures, as the real viewers do, with a capture the test can hold open. The
/// image is a solid color, so a test tells which capture reached the clipboard or the file.
@MainActor
final class CapturingApplet: FakeApplet, PaneCapturing {
  enum Mode {
    /// Completes inside the call, as the AppKit viewers do.
    case immediate

    /// Keeps the completion until the test calls `finish`, as a web view's snapshot waits.
    case held
  }

  var mode = Mode.immediate
  var color = NSColor.red
  var size = CGSize(width: 40, height: 30)
  private(set) var requests: [CaptureRequest] = []
  private var held: [(request: CaptureRequest, completion: @MainActor (CaptureResult) -> Void)] = []

  func capture(
    _ request: CaptureRequest, completion: @escaping @MainActor (CaptureResult) -> Void
  ) {
    requests.append(request)

    if let refusal = request.refusal(selectedTab: publishedTabs.selected) {
      completion(.failure(refusal))
      return
    }

    switch mode {
    case .immediate: completion(.success(image(for: request)))
    case .held: held.append((request, completion))
    }
  }

  var heldCount: Int { held.count }

  /// Completes the oldest held capture with the applet's image at the time it was asked.
  func finish(with result: CaptureResult? = nil) {
    guard !held.isEmpty else { return }

    let next = held.removeFirst()

    next.completion(result ?? .success(image(for: next.request)))
  }

  func image(for request: CaptureRequest) -> CapturedImage {
    let width = Int(size.width * request.scale)
    let height = Int(size.height * request.scale)
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    context.setFillColor(color.usingColorSpace(.sRGB)!.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    return CapturedImage(image: context.makeImage()!, scale: request.scale)
  }
}

/// What a PNG says about itself, read from its bytes and not through ImageIO.
struct PNGInfo {
  let width: Int
  let height: Int

  /// The pixel density from the `pHYs` chunk in pixels per meter, or nil with no chunk.
  let pixelsPerMeter: Int?

  init?(_ data: Data) {
    let bytes = [UInt8](data)
    let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    guard bytes.count > 33, Array(bytes.prefix(8)) == signature else { return nil }

    func number(_ at: Int) -> Int {
      (0..<4).reduce(0) { ($0 << 8) | Int(bytes[at + $1]) }
    }

    var width = 0
    var height = 0
    var density: Int?
    var offset = 8

    while offset + 8 <= bytes.count {
      let length = number(offset)
      let type = String(decoding: bytes[offset + 4..<offset + 8], as: UTF8.self)
      let body = offset + 8

      if type == "IHDR" {
        width = number(body)
        height = number(body + 4)
      } else if type == "pHYs", bytes[body + 8] == 1 {
        density = number(body)
      }

      offset = body + length + 4
    }

    self.width = width
    self.height = height
    pixelsPerMeter = density
  }
}

/// The pixel at (x, y) of a PNG, from the top left.
func pngPixel(_ data: Data, _ x: Int, _ y: Int) -> [UInt8]? {
  guard let rep = NSBitmapImageRep(data: data), let image = rep.cgImage else { return nil }

  var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
  let space = CGColorSpace(name: CGColorSpace.sRGB)!

  bytes.withUnsafeMutableBytes { raw in
    let context = CGContext(
      data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)

    context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  }

  let at = (y * image.width + x) * 4

  return Array(bytes[at..<at + 4])
}
