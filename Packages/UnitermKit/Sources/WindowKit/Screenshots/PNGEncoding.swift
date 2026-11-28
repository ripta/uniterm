import AppletKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Encodes a capture as a PNG. It runs off the main thread, since a large image takes time uniterm
/// does not bound.
enum PNGEncoding {
  /// The PNG records `72 * scale` dots per inch, so a 2x image pastes at its on-screen size. Nil
  /// when ImageIO cannot write it.
  static func encode(_ capture: CapturedImage) -> Data? {
    let data = NSMutableData()

    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.png.identifier as CFString, 1, nil)
    else { return nil }

    let dpi = 72 * Double(capture.scale)

    CGImageDestinationAddImage(
      destination, capture.image,
      [
        kCGImagePropertyDPIWidth: dpi,
        kCGImagePropertyDPIHeight: dpi,
      ] as CFDictionary)

    guard CGImageDestinationFinalize(destination) else { return nil }

    return data as Data
  }
}
