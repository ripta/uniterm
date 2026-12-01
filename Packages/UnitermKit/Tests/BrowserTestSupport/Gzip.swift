import Compression
import Foundation

/// A gzip encoder for fixture servers. The container is the fixed header, the raw deflate stream
/// the system compressor makes, and the CRC and size trailer.
public enum Gzip {
  public static func encode(_ data: Data) -> Data {
    let deflated = try! (data as NSData).compressed(using: .zlib) as Data
    var out = Data([0x1F, 0x8B, 0x08, 0, 0, 0, 0, 0, 0, 0xFF])

    out.append(deflated)
    out.append(contentsOf: little(crc32(data)))
    out.append(contentsOf: little(UInt32(truncatingIfNeeded: data.count)))

    return out
  }

  private static func little(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) }
  }

  private static let table: [UInt32] = (0..<256).map { index in
    var value = UInt32(index)

    for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }

    return value
  }

  static func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF

    for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }

    return crc ^ 0xFFFF_FFFF
  }
}
