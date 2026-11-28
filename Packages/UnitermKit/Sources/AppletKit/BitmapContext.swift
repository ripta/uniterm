import CoreGraphics

/// Makes the bitmaps a capture draws into, and holds the one rule for how large one may be.
public enum BitmapContext {
  /// The refusal for a bitmap of `width` by `height` pixels, or nil when it may be made. A bitmap
  /// with no pixels has no content. A bitmap past `maximumPixels` is too large. The area is
  /// compared by division, so a large side cannot overflow it.
  public static func refusal(
    width: Int, height: Int, maximumPixels: Int = ViewCapture.maximumPixels
  ) -> CaptureFailure? {
    guard width > 0, height > 0 else { return CaptureFailure(.noContent) }

    guard width <= maximumPixels / height else { return CaptureFailure(.tooLarge) }

    return nil
  }

  /// An sRGB context of `width` by `height` pixels with premultiplied alpha, refused by `refusal`
  /// first. The system failing to make it is `renderFailed`.
  public static func make(
    width: Int, height: Int, maximumPixels: Int = ViewCapture.maximumPixels
  ) -> Result<CGContext, CaptureFailure> {
    if let refusal = refusal(width: width, height: height, maximumPixels: maximumPixels) {
      return .failure(refusal)
    }

    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return .failure(CaptureFailure(.renderFailed)) }

    return .success(context)
  }
}
