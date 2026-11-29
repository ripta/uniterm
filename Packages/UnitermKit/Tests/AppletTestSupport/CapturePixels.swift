import AppKit
import AppletKit

/// Reads the pixels of a capture back, with row 0 on top, so a test compares colors where the
/// screen shows them. It reads through a context of its own, so it proves nothing about how the
/// capture was drawn.
public struct CapturePixels {
  public let width: Int
  public let height: Int
  private let bytes: [UInt8]

  public init(_ image: CGImage) {
    width = image.width
    height = image.height

    var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)

    buffer.withUnsafeMutableBytes { raw in
      let context = CGContext(
        data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)

      context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    bytes = buffer
  }

  /// The RGBA of the pixel at column `x` and row `y`, counted from the top left.
  public func pixel(_ x: Int, _ y: Int) -> [UInt8] {
    let at = (y * width + x) * 4

    return Array(bytes[at..<at + 4])
  }

  /// True when the pixel is within `tolerance` of `rgb` on each channel, and opaque.
  public func isNear(_ x: Int, _ y: Int, _ rgb: [UInt8], tolerance: Int = 12) -> Bool {
    let value = pixel(x, y)

    return value[3] == 255
      && (0..<3).allSatisfy { abs(Int(value[$0]) - Int(rgb[$0])) <= tolerance }
  }

  /// How many pixels differ from `other`, which must be the same size.
  public func differences(from other: CapturePixels) -> Int {
    guard width == other.width, height == other.height else { return width * height }

    return zip(bytes, other.bytes).filter { $0 != $1 }.count
  }
}

/// Takes a capture and waits for its one completion, which an AppKit applet gives inline.
@MainActor
public func captureNow(_ applet: any PaneCapturing, _ request: CaptureRequest) -> CaptureResult? {
  var result: CaptureResult?

  applet.capture(request) { result = $0 }

  return result
}

extension Result {
  /// The error, or nil for a success.
  public var errorValue: Failure? {
    if case .failure(let failure) = self { return failure }

    return nil
  }
}
