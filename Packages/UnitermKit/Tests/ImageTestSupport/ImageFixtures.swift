import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Generates image files in code, so the repo holds no binary fixtures. The fixtures use synthetic
/// content only.
public enum ImageFixtures {
  public typealias Pixel = (r: UInt8, g: UInt8, b: UInt8, a: UInt8)

  public static let red: Pixel = (255, 0, 0, 255)
  public static let green: Pixel = (0, 255, 0, 255)
  public static let blue: Pixel = (0, 0, 255, 255)
  public static let white: Pixel = (255, 255, 255, 255)

  /// A bitmap whose pixel at column `x`, row `y` (row 0 on top) is `fill(x, y)`.
  public static func bitmap(
    width: Int, height: Int, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
    fill: (Int, Int) -> Pixel
  ) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)

    for y in 0..<height {
      for x in 0..<width {
        let pixel = fill(x, y)
        let at = (y * width + x) * 4
        bytes[at] = pixel.r
        bytes[at + 1] = pixel.g
        bytes[at + 2] = pixel.b
        bytes[at + 3] = pixel.a
      }
    }

    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: space,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
      intent: .defaultIntent)!
  }

  /// Red on the top left, green on the top right, blue on the bottom left, white on the bottom
  /// right. The corners tell an orientation apart from any other.
  public static func quadrants(
    width: Int, height: Int, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  ) -> CGImage {
    bitmap(width: width, height: height, space: space) { x, y in
      switch (x < width / 2, y < height / 2) {
      case (true, true): return red
      case (false, true): return green
      case (true, false): return blue
      case (false, false): return white
      }
    }
  }

  /// The same four corners as `quadrants`, drawn as four rectangles. A very large image costs four
  /// fills and not a closure call per pixel.
  public static func solidQuadrants(
    width: Int, height: Int, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  ) -> CGImage {
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

    func fill(_ pixel: Pixel, _ rect: CGRect) {
      context.setFillColor(
        red: CGFloat(pixel.r) / 255, green: CGFloat(pixel.g) / 255, blue: CGFloat(pixel.b) / 255,
        alpha: 1)
      context.fill(rect)
    }

    let halfWidth = CGFloat(width / 2)
    let halfHeight = CGFloat(height / 2)

    fill(red, CGRect(x: 0, y: halfHeight, width: halfWidth, height: CGFloat(height) - halfHeight))
    fill(
      green,
      CGRect(
        x: halfWidth, y: halfHeight, width: CGFloat(width) - halfWidth,
        height: CGFloat(height) - halfHeight))
    fill(blue, CGRect(x: 0, y: 0, width: halfWidth, height: halfHeight))
    fill(white, CGRect(x: halfWidth, y: 0, width: CGFloat(width) - halfWidth, height: halfHeight))

    return context.makeImage()!
  }

  public static func encode(
    _ image: CGImage, as type: UTType, properties: [CFString: Any] = [:]
  ) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!

    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    CGImageDestinationFinalize(destination)

    return data as Data
  }

  public static func png(width: Int = 64, height: Int = 32) -> Data {
    encode(quadrants(width: width, height: height), as: .png)
  }

  /// A PNG with a valid signature and header whose image data is `idat`, wrapped as the one IDAT
  /// chunk. Color type 2 is RGB with no alpha, and 6 is RGBA. The chunk CRCs are valid, so only
  /// the data is wrong when `idat` is garbage.
  public static func pngWithImageData(
    _ idat: Data, width: Int = 64, height: Int = 32, colorType: UInt8 = 6,
    interlaced: Bool = false
  ) -> Data {
    var header = Data()

    for value in [UInt32(width), UInt32(height)] {
      var big = value.bigEndian
      withUnsafeBytes(of: &big) { header.append(contentsOf: $0) }
    }

    header.append(contentsOf: [8, colorType, 0, 0, interlaced ? 1 : 0])

    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
      + makeChunk(type: "IHDR", body: header) + makeChunk(type: "IDAT", body: idat)
      + makeChunk(type: "IEND", body: Data())
  }

  /// A valid PNG of one color. `scanlines` is the filtered, uncompressed data the header calls
  /// for, and it is stored in zlib blocks that are not compressed.
  public static func pngWithScanlines(
    _ scanlines: Data, width: Int, height: Int, colorType: UInt8, interlaced: Bool = false
  ) -> Data {
    var zlib = Data([0x78, 0x01])
    var offset = 0

    repeat {
      let count = min(65535, scanlines.count - offset)
      let last: UInt8 = offset + count == scanlines.count ? 1 : 0
      var length = UInt16(count).littleEndian
      var inverse = (~UInt16(count)).littleEndian

      zlib.append(last)
      withUnsafeBytes(of: &length) { zlib.append(contentsOf: $0) }
      withUnsafeBytes(of: &inverse) { zlib.append(contentsOf: $0) }
      zlib.append(scanlines[offset..<offset + count])
      offset += count
    } while offset < scanlines.count

    var low: UInt32 = 1
    var high: UInt32 = 0

    for byte in scanlines {
      low = (low + UInt32(byte)) % 65521
      high = (high + low) % 65521
    }

    var adler = ((high << 16) | low).bigEndian
    withUnsafeBytes(of: &adler) { zlib.append(contentsOf: $0) }

    return pngWithImageData(
      zlib, width: width, height: height, colorType: colorType, interlaced: interlaced)
  }

  private static func makeChunk(type: String, body: Data) -> Data {
    var out = Data()
    var length = UInt32(body.count).bigEndian

    withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }

    let typed = Data(type.utf8) + body
    var crc = crc32(typed).bigEndian

    out.append(typed)
    withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }

    return out
  }

  private static func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF

    for byte in data {
      crc ^= UInt32(byte)

      for _ in 0..<8 {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
      }
    }

    return ~crc
  }

  /// An animated GIF with one solid frame per color.
  public static func animatedGIF(
    colors: [Pixel], delays: [Double], size: Int = 16
  ) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data, UTType.gif.identifier as CFString, colors.count, nil)!

    CGImageDestinationSetProperties(
      destination,
      [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)

    for (color, delay) in zip(colors, delays) {
      let frame = bitmap(width: size, height: size) { _, _ in color }

      CGImageDestinationAddImage(
        destination, frame,
        [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
    }

    CGImageDestinationFinalize(destination)

    return data as Data
  }

  /// A new empty folder under the temporary directory, removed by `cleanup`.
  public static func makeFolder(_ name: String = "images") throws -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-image-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
      .appendingPathComponent(name, isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    return folder
  }

  @discardableResult
  public static func write(_ data: Data, named name: String, in folder: URL) throws -> URL {
    let file = folder.appendingPathComponent(name)
    try data.write(to: file)

    return file
  }

  /// A file the debug helper turns into a fault when it decodes it. The marker is compiled out of
  /// release builds.
  public static func fault(_ kind: String) -> Data {
    Data("UNITERM-FAULT \(kind)\n".utf8) + Data(repeating: 0, count: 64)
  }

  /// The path of the unsandboxed helper that SwiftPM builds beside the test bundle.
  public static func packageHelper() -> URL {
    let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }
    let products = bundle?.bundleURL.deletingLastPathComponent()

    return (products ?? URL(fileURLWithPath: ".")).appendingPathComponent("ImageDecoderHelper")
  }
}
