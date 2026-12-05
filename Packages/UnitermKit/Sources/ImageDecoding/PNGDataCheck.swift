import Compression
import Foundation

/// Checks that a PNG's compressed pixel data is whole. ImageIO draws a PNG with a valid header
/// and damaged data as black and reports it complete, so the renderer asks here when the result is
/// all one color. The check inflates the IDAT stream and compares its length with what the header
/// implies. It does not verify chunk or zlib checksums, which ImageIO does not enforce either.
enum PNGDataCheck {
  private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  /// Adam7 passes as x start, y start, x step, and y step.
  private static let passes: [(Int, Int, Int, Int)] = [
    (0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2),
    (0, 1, 1, 2),
  ]

  static func isPNG(_ data: Data) -> Bool {
    data.count >= signature.count && data.prefix(signature.count).elementsEqual(signature)
  }

  /// True when the IDAT stream inflates cleanly to the byte count the header calls for.
  static func isWhole(_ data: Data) -> Bool {
    guard isPNG(data) else { return false }

    var header: (width: Int, height: Int, depth: Int, colorType: Int, interlaced: Bool)?
    var stream = Data()
    var sawEnd = false
    var at = signature.count

    while at + 8 <= data.count, !sawEnd {
      let length = data[at..<at + 4].reduce(0) { ($0 << 8) | Int($1) }
      let type = String(decoding: data[at + 4..<at + 8], as: UTF8.self)
      let bodyStart = at + 8

      guard length <= data.count - bodyStart else { return false }

      let body = data[bodyStart..<bodyStart + length]

      switch type {
      case "IHDR":
        guard length == 13 else { return false }

        let fields = Array(body)
        let width = fields[0..<4].reduce(0) { ($0 << 8) | Int($1) }
        let height = fields[4..<8].reduce(0) { ($0 << 8) | Int($1) }

        header = (width, height, Int(fields[8]), Int(fields[9]), fields[12] == 1)

      case "IDAT": stream.append(body)
      case "IEND": sawEnd = true
      default: break
      }

      at = bodyStart + length + 4
    }

    guard sawEnd, let header, let expected = expectedBytes(header) else { return false }

    return inflatedCount(of: stream) == expected
  }

  private static func channels(_ colorType: Int) -> Int? {
    switch colorType {
    case 0, 3: return 1
    case 2: return 3
    case 4: return 2
    case 6: return 4
    default: return nil
    }
  }

  private static func expectedBytes(
    _ header: (width: Int, height: Int, depth: Int, colorType: Int, interlaced: Bool)
  ) -> Int? {
    guard header.width > 0, header.height > 0, [1, 2, 4, 8, 16].contains(header.depth),
      let channels = channels(header.colorType)
    else { return nil }

    let bitsPerPixel = channels * header.depth

    func rows(_ width: Int, _ height: Int) -> Int {
      guard width > 0, height > 0 else { return 0 }

      return height * (1 + (width * bitsPerPixel + 7) / 8)
    }

    guard header.interlaced else { return rows(header.width, header.height) }

    return passes.reduce(0) { total, pass in
      let columns = header.width > pass.0 ? (header.width - pass.0 + pass.2 - 1) / pass.2 : 0
      let lines = header.height > pass.1 ? (header.height - pass.1 + pass.3 - 1) / pass.3 : 0

      return total + rows(columns, lines)
    }
  }

  /// The inflated length of a zlib stream, or nil when the stream is malformed, stops early, or
  /// has bytes left after its last block. The decoder reads the trailing checksum as part of it.
  private static func inflatedCount(of zlib: Data) -> Int? {
    guard zlib.count >= 6, zlib[zlib.startIndex] & 0x0F == 8,
      zlib[zlib.startIndex + 1] & 0x20 == 0,
      (Int(zlib[zlib.startIndex]) << 8 | Int(zlib[zlib.startIndex + 1])) % 31 == 0
    else { return nil }

    let deflate = zlib.dropFirst(2)
    let scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 16)
    defer { scratch.deallocate() }

    let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
    defer { stream.deallocate() }

    guard
      compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        == COMPRESSION_STATUS_OK
    else { return nil }

    defer { compression_stream_destroy(stream) }

    return deflate.withUnsafeBytes { raw -> Int? in
      guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }

      stream.pointee.src_ptr = base
      stream.pointee.src_size = raw.count

      var total = 0

      while true {
        stream.pointee.dst_ptr = scratch
        stream.pointee.dst_size = 1 << 16

        let status = compression_stream_process(
          stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))

        total += (1 << 16) - stream.pointee.dst_size

        switch status {
        case COMPRESSION_STATUS_OK: continue
        case COMPRESSION_STATUS_END: return stream.pointee.src_size == 0 ? total : nil
        default: return nil
        }
      }
    }
  }
}
