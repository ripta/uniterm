import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Writes RTF and Word files the way other programs write them, byte for byte, so the app reads a
/// real file through the system reader and not a string AppKit wrote and will read back the same
/// way. The repo holds no binary fixtures, so each test makes its files with these.
///
/// AppKit's own writers, and `textutil` with them, drop both pictures and heading levels from RTF
/// and Word files on the macOS these were written on. So the RTF here is written as text, with
/// `\outlinelevel` and a `\pngblip` picture, and the Word file is a stored zip of hand-written
/// Office Open XML parts, with `Heading1` and `Heading2` styles and an inline drawing.
enum TextViewerRealDocuments {
  /// One paragraph of the heading document: its heading level, 0 for body text, or nil for the
  /// picture.
  struct Paragraph {
    var level: Int?
    var text: String
  }

  static let pictureWidth = 160
  static let pictureHeight = 100

  /// The lines between which the picture sits.
  static let abovePicture =
    "The picture below is a yellow rectangle with a red disc and a blue border."
  static let belowPicture = "This line sits directly below the picture."

  /// Two first-level and two second-level headings, the picture, and enough body lines that each
  /// section is taller than a pane, so a contents jump has to scroll.
  static let headingDocument: [Paragraph] = {
    func filler(_ section: String) -> [Paragraph] {
      (1...20).map { Paragraph(level: 0, text: "Filler line \($0) of \(section).") }
    }

    return [
      Paragraph(level: 1, text: "Chapter One: The Harbor"),
      Paragraph(level: 0, text: "This document is a synthetic fixture with four headings."),
      Paragraph(level: 2, text: "Section 1.1: Boats"),
      Paragraph(level: 0, text: abovePicture),
      Paragraph(level: nil, text: ""),
      Paragraph(level: 0, text: belowPicture),
    ]
      + filler("Section 1.1")
      + [
        Paragraph(level: 2, text: "Section 1.2: Weather"),
        Paragraph(level: 0, text: "Fog rolled in over the water."),
      ]
      + filler("Section 1.2")
      + [Paragraph(level: 1, text: "Chapter Two: The Town")]
      + filler("Chapter Two")
      + [Paragraph(level: 0, text: "The last paragraph of the document.")]
  }()

  /// A yellow field with a red disc and a blue border, so a missing, cropped, or stretched picture
  /// is plain to see.
  static func picturePNG() -> Data {
    let width = pictureWidth
    let height = pictureHeight
    var bytes = [UInt8](repeating: 255, count: width * height * 4)

    for y in 0..<height {
      for x in 0..<width {
        let color: (UInt8, UInt8, UInt8)

        if x < 6 || y < 6 || x >= width - 6 || y >= height - 6 {
          color = (30, 60, 200)
        } else if (x - 80) * (x - 80) + (y - 50) * (y - 50) < 32 * 32 {
          color = (210, 30, 30)
        } else {
          color = (250, 220, 60)
        }

        let at = (y * width + x) * 4
        bytes[at] = color.0
        bytes[at + 1] = color.1
        bytes[at + 2] = color.2
      }
    }

    let image = CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent)!

    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)

    return data as Data
  }

  // MARK: RTF

  static func rtfEscape(_ text: String) -> String {
    var escaped = ""

    for scalar in text.unicodeScalars {
      switch scalar {
      case "\\", "{", "}": escaped += "\\\(scalar)"
      case _ where scalar.value < 0x80: escaped.unicodeScalars.append(scalar)
      case _ where scalar.value < 0x100: escaped += String(format: "\\'%02x", scalar.value)
      default: escaped += "\\u\(Int16(truncatingIfNeeded: Int(scalar.value)))?"
      }
    }

    return escaped
  }

  /// The heading document as RTF. A heading carries `\outlinelevel`, which counts from 0, and the
  /// picture is a `\pngblip` whose goal size is 160 by 100 points in twips.
  static func headingRTF() -> Data {
    var parts = ["{\\rtf1\\ansi\\ansicpg1252\\deff0\n{\\fonttbl{\\f0\\fswiss Helvetica;}}\n"]

    for paragraph in headingDocument {
      switch paragraph.level {
      case nil:
        let hex = picturePNG().map { String(format: "%02x", $0) }.joined()
        let lines = stride(from: 0, to: hex.count, by: 128).map { start -> String in
          let from = hex.index(hex.startIndex, offsetBy: start)
          let to = hex.index(from, offsetBy: min(128, hex.count - start))
          return String(hex[from..<to])
        }

        parts.append(
          "{\\pard\\plain\\f0\\fs24 {\\pict\\pngblip\\picw\(pictureWidth)\\pich\(pictureHeight)"
            + "\\picwgoal\(pictureWidth * 20)\\pichgoal\(pictureHeight * 20)\n"
            + lines.joined(separator: "\n") + "\n}\\par}\n")

      case 1?, 2?:
        let level = paragraph.level! - 1
        let size = paragraph.level == 1 ? 48 : 36

        parts.append(
          "{\\pard\\plain\\outlinelevel\(level)\\f0\\fs\(size)\\b \(rtfEscape(paragraph.text))\\par}\n"
        )

      default:
        parts.append("{\\pard\\plain\\f0\\fs24 \(rtfEscape(paragraph.text))\\par}\n")
      }
    }

    parts.append("}\n")

    return Data(parts.joined().utf8)
  }

  /// Plain RTF lines in one font and size, each its own paragraph, with no spacing between them,
  /// so every line is one line height tall.
  static func linesRTF(_ lines: [String], points: Int) -> Data {
    var parts = ["{\\rtf1\\ansi\\ansicpg1252\\deff0\n{\\fonttbl{\\f0\\fswiss Helvetica;}}\n"]

    for line in lines {
      parts.append("{\\pard\\plain\\f0\\fs\(points * 2) \(rtfEscape(line))\\par}\n")
    }

    parts.append("}\n")

    return Data(parts.joined().utf8)
  }

  // MARK: Word

  static func xmlEscape(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
  }

  private static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
      <Default Extension="xml" ContentType="application/xml"/>
      <Default Extension="png" ContentType="image/png"/>
      <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
      <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
    </Types>
    """

  private static let rootRelationships = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
    </Relationships>
    """

  private static let documentRelationships = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
      <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/picture.png"/>
    </Relationships>
    """

  private static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
        <w:name w:val="Normal"/>
        <w:rPr><w:sz w:val="24"/></w:rPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Heading1">
        <w:name w:val="heading 1"/>
        <w:basedOn w:val="Normal"/>
        <w:next w:val="Normal"/>
        <w:qFormat/>
        <w:pPr><w:keepNext/><w:outlineLvl w:val="0"/></w:pPr>
        <w:rPr><w:b/><w:sz w:val="48"/></w:rPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Heading2">
        <w:name w:val="heading 2"/>
        <w:basedOn w:val="Normal"/>
        <w:next w:val="Normal"/>
        <w:qFormat/>
        <w:pPr><w:keepNext/><w:outlineLvl w:val="1"/></w:pPr>
        <w:rPr><w:b/><w:sz w:val="36"/></w:rPr>
      </w:style>
    </w:styles>
    """

  /// The picture as an inline drawing. EMUs run 12700 to the point, so it is 160 by 100 points, the
  /// same size as in the RTF.
  private static var drawing: String {
    let cx = pictureWidth * 12700
    let cy = pictureHeight * 12700

    return """
      <w:p><w:r><w:drawing>
      <wp:inline distT="0" distB="0" distL="0" distR="0">
      <wp:extent cx="\(cx)" cy="\(cy)"/>
      <wp:docPr id="1" name="Picture 1" descr="Yellow rectangle with a red disc"/>
      <wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>
      <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">
      <pic:pic>
      <pic:nvPicPr><pic:cNvPr id="1" name="picture.png"/><pic:cNvPicPr/></pic:nvPicPr>
      <pic:blipFill><a:blip r:embed="rId2"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>
      <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm>
      <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>
      </pic:pic>
      </a:graphicData></a:graphic>
      </wp:inline>
      </w:drawing></w:r></w:p>

      """
  }

  /// The heading document as a Word file, with each heading in Word's own heading style.
  static func headingDOCX() -> Data {
    var body = ""

    for paragraph in headingDocument {
      guard let level = paragraph.level else {
        body += drawing
        continue
      }

      let properties = level > 0 ? #"<w:pPr><w:pStyle w:val="Heading\#(level)"/></w:pPr>"# : ""

      body += "<w:p>\(properties)<w:r><w:t>\(xmlEscape(paragraph.text))</w:t></w:r></w:p>\n"
    }

    let document = """
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
      xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
      xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
      xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
      xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
      <w:body>
      \(body)<w:sectPr><w:pgSz w:w="12240" w:h="15840"/>\
      <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr>
      </w:body>
      </w:document>

      """

    return storedZip([
      ("[Content_Types].xml", Data(contentTypes.utf8)),
      ("_rels/.rels", Data(rootRelationships.utf8)),
      ("word/_rels/document.xml.rels", Data(documentRelationships.utf8)),
      ("word/styles.xml", Data(styles.utf8)),
      ("word/document.xml", Data(document.utf8)),
      ("word/media/picture.png", picturePNG()),
    ])
  }

  // MARK: Zip

  private static let crcTable: [UInt32] = (0..<256).map { index in
    var value = UInt32(index)

    for _ in 0..<8 {
      value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
    }

    return value
  }

  static func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF

    for byte in data {
      crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
    }

    return crc ^ 0xFFFF_FFFF
  }

  /// A zip archive whose entries are stored, not compressed, with a fixed DOS timestamp. A stored
  /// zip needs no compressor, and every Office reader accepts one.
  static func storedZip(_ entries: [(String, Data)]) -> Data {
    var archive = Data()
    var directory = Data()

    func le16(_ value: Int) -> Data { withUnsafeBytes(of: UInt16(value).littleEndian) { Data($0) } }
    func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    // 2026-01-01 00:00:00 in DOS form.
    let time = 0
    let date = ((2026 - 1980) << 9) | (1 << 5) | 1

    for (name, data) in entries {
      let nameBytes = Data(name.utf8)
      let crc = crc32(data)
      let offset = UInt32(archive.count)
      let size = UInt32(data.count)

      archive += le32(0x0403_4b50) + le16(20) + le16(0) + le16(0) + le16(time) + le16(date)
      archive += le32(crc) + le32(size) + le32(size) + le16(nameBytes.count) + le16(0)
      archive += nameBytes + data

      directory += le32(0x0201_4b50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(time)
      directory += le16(date) + le32(crc) + le32(size) + le32(size) + le16(nameBytes.count)
      directory += le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + nameBytes
    }

    let directoryOffset = UInt32(archive.count)

    archive += directory
    archive += le32(0x0605_4b50) + le16(0) + le16(0) + le16(entries.count) + le16(entries.count)
    archive += le32(UInt32(directory.count)) + le32(directoryOffset) + le16(0)

    return archive
  }

  // MARK: What the system reader makes of a file

  /// What the system reader in this process finds in `data`: the paragraphs with a heading level,
  /// in order, and the number of attachments that hold an image. The app reads the same bytes
  /// with the same reader in its sandboxed helper, so the pane must show exactly this. It is
  /// computed here, apart from the app, and depends only on the macOS the test runs on.
  static func systemReading(
    of data: Data, as type: NSAttributedString.DocumentType
  ) throws -> (headings: [(level: Int, title: String)], pictures: Int, text: String) {
    let read = try NSAttributedString(
      data: data, options: [.documentType: type], documentAttributes: nil)
    let whole = NSRange(location: 0, length: read.length)
    var headings: [(level: Int, title: String)] = []
    var pictures = 0

    read.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
      guard let style = value as? NSParagraphStyle, style.headerLevel > 0 else { return }

      (read.string as NSString).substring(with: range).enumerateLines { line, _ in
        let title = line.trimmingCharacters(in: .whitespaces)

        if !title.isEmpty { headings.append((style.headerLevel, title)) }
      }
    }

    read.enumerateAttribute(.attachment, in: whole) { value, range, _ in
      guard let attachment = value as? NSTextAttachment else { return }

      let hasImage =
        attachment.image != nil
        || (attachment.fileWrapper?.regularFileContents ?? attachment.contents)
          .flatMap(NSImage.init(data:)) != nil

      if hasImage { pictures += range.length }
    }

    return (headings, pictures, read.string)
  }
}
