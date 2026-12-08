import AppKit
import Foundation
import PDFKit
import TableTestSupport

/// Reads one pixel of the wire's raw format: four bytes each, red, green, blue, and alpha.
public struct PixelProbe {
  public let width: Int
  public let height: Int
  public let pixels: Data

  public init(width: Int, height: Int, pixels: Data) {
    self.width = width
    self.height = height
    self.pixels = pixels
  }

  public func color(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    let at = pixels.startIndex + (y * width + x) * 4

    return (pixels[at], pixels[at + 1], pixels[at + 2], pixels[at + 3])
  }

  /// Whether the pixel is mostly `channel` (0 red, 1 green, 2 blue) and little of the others.
  public func isMostly(_ channel: Int, x: Int, y: Int) -> Bool {
    let value = color(x: x, y: y)
    let channels = [value.r, value.g, value.b]

    return channels[channel] > 200
      && channels.enumerated().allSatisfy { $0.offset == channel || $0.element < 60 }
  }

  /// How many pixels are dark, which a drawn glyph makes on a white page.
  public var darkCount: Int {
    stride(from: 0, to: pixels.count, by: 4).filter {
      Int(pixels[pixels.startIndex + $0]) + Int(pixels[pixels.startIndex + $0 + 1])
        + Int(pixels[pixels.startIndex + $0 + 2]) < 200
    }.count
  }

  /// How many pixels are mostly `channel`.
  public func count(mostly channel: Int) -> Int {
    var total = 0

    for y in 0..<height {
      for x in 0..<width where isMostly(channel, x: x, y: y) { total += 1 }
    }

    return total
  }
}

/// Generates document files in code, so the repo holds no binary fixtures. The fixtures use
/// synthetic content only.
public enum DocumentFixtures {
  public static func makeFolder() throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-doc-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    return root
  }

  @discardableResult
  public static func write(_ data: Data, named name: String, in folder: URL) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try data.write(to: url)

    return url
  }

  /// The path of the unsandboxed helper that SwiftPM builds beside the test bundle.
  public static func packageHelper() -> URL {
    let bundle = Bundle.allBundles.first { $0.bundlePath.hasSuffix(".xctest") }
    let products = bundle?.bundleURL.deletingLastPathComponent()

    return (products ?? URL(fileURLWithPath: ".")).appendingPathComponent("DocumentDecoderHelper")
  }

  /// A file the debug helper reads as a request to misbehave: `crash`, `stop`, `spin`,
  /// `slow:<ms>`, or `balloon:<megabytes>`.
  public static func fault(_ kind: String) -> Data {
    Data("UNITERM-FAULT \(kind)\nrest of a file".utf8)
  }

  /// The pixels of a solid red image: `width` by `height`, premultiplied RGBA in sRGB.
  public static func redPixels(width: Int, height: Int) -> CGImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)

    for index in stride(from: 0, to: bytes.count, by: 4) {
      bytes[index] = 255
      bytes[index + 3] = 255
    }

    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
      intent: .defaultIntent)!
  }

  /// An image with exactly `width` by `height` pixels, all red, whatever the screen's scale.
  public static func redImage(width: Int, height: Int) -> NSImage {
    NSImage(
      cgImage: redPixels(width: width, height: height),
      size: NSSize(width: width, height: height))
  }

  /// A paragraph of body text, and optionally a heading above it.
  public static func attributed(
    heading: String? = nil, body: String, headerLevel: Int = 1
  ) -> NSAttributedString {
    let result = NSMutableAttributedString()

    if let heading {
      let style = NSMutableParagraphStyle()
      style.headerLevel = headerLevel

      result.append(
        NSAttributedString(
          string: heading + "\n",
          attributes: [
            .font: NSFont.boldSystemFont(ofSize: 24), .paragraphStyle: style,
          ]))
    }

    result.append(
      NSAttributedString(
        string: body, attributes: [.font: NSFont.systemFont(ofSize: 13)]))

    return result
  }

  public static func data(
    _ text: NSAttributedString, type: NSAttributedString.DocumentType
  ) throws -> Data {
    try text.data(
      from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type])
  }

  public static func rtf(body: String = "Hello, document.", heading: String? = nil) throws -> Data {
    try data(attributed(heading: heading, body: body), type: .rtf)
  }

  public static func docx(body: String = "Hello, document.", heading: String? = nil) throws -> Data
  {
    try data(attributed(heading: heading, body: body), type: .officeOpenXML)
  }

  public static func doc(body: String = "Hello, document.", heading: String? = nil) throws -> Data {
    try data(attributed(heading: heading, body: body), type: .docFormat)
  }

  /// An RTF document with a link.
  public static func rtfWithLink(_ link: String, text: String = "a link") throws -> Data {
    let string = NSMutableAttributedString(string: "See ")
    string.append(NSAttributedString(string: text, attributes: [.link: URL(string: link)!]))

    return try data(string, type: .rtf)
  }

  /// A `.docx` with a red picture between two runs of text, built by hand since the system writer
  /// does not keep pictures. The picture is a PNG in `word/media`.
  public static func docxWithImage(width: Int = 40, height: Int = 20) -> Data {
    let rep = NSBitmapImageRep(cgImage: redPixels(width: width, height: height))
    let png = rep.representation(using: .png, properties: [:]) ?? Data()
    let emu = width * 9525
    let tall = height * 9525

    let parts = [
      ZipPart(
        "[Content_Types].xml",
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Default Extension="png" ContentType="image/png"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """),
      ZipPart(
        "_rels/.rels",
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """),
      ZipPart(
        "word/_rels/document.xml.rels",
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"/>
        </Relationships>
        """),
      ZipPart(
        "word/document.xml",
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
        <w:body><w:p><w:r><w:t xml:space="preserve">Before </w:t></w:r><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(emu)" cy="\(tall)"/><wp:docPr id="1" name="Picture 1"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="image1.png"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(emu)" cy="\(tall)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r><w:r><w:t xml:space="preserve"> after.</w:t></w:r></w:p></w:body>
        </w:document>
        """),
      ZipPart("word/media/image1.png", bytes: Array(png)),
    ]

    return Data(ZipFixture.archive(parts))
  }

  /// An RTF document that holds `rows` by `columns` table cells.
  public static func rtfWithTable(rows: Int, columns: Int) -> Data {
    var text = "{\\rtf1\\ansi\n"

    for row in 0..<rows {
      text += "\\trowd"

      for column in 1...columns { text += "\\cellx\(column * 1000)" }

      for column in 0..<columns { text += "r\(row)c\(column)\\intbl\\cell " }

      text += "\\row\n"
    }

    text += "}"

    return Data(text.utf8)
  }

  /// A blank PDF with one page of each given size, in points, so a test can tell the pages apart
  /// by their shape. The cross-reference table is left out, so a reader rebuilds it.
  public static func pdfWithPageSizes(_ sizes: [(width: Int, height: Int)]) -> Data {
    var text = "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n"
    let kids = sizes.indices.map { "\(3 + $0) 0 R" }.joined(separator: " ")

    text += "2 0 obj<</Type/Pages/Kids[\(kids)]/Count \(sizes.count)>>endobj\n"

    for (index, size) in sizes.enumerated() {
      text +=
        "\(3 + index) 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 \(size.width) \(size.height)]>>endobj\n"
    }

    text += "trailer<</Root 1 0 R/Size \(3 + sizes.count)>>\nstartxref\n0\n%%EOF\n"

    return Data(text.utf8)
  }

  /// A drawable PDF that the debug helper holds for `milliseconds` before it draws, so a test can
  /// end a grant while a draw is in flight. The marker line sits before the header, which the PDF
  /// reader skips.
  public static func slowPDF(milliseconds: Int) -> Data {
    Data("UNITERM-FAULT slow:\(milliseconds)\n".utf8) + pdfWithRedCorner()
  }

  /// A one-page PDF with a red square in the top-left corner of what shows, on a blue page. The
  /// page turns clockwise by `rotation` degrees. A crop box, when given, is the part that shows,
  /// and the rest of the media box is green.
  public static func pdfWithRedCorner(
    width: Int = 400, height: Int = 200, rotation: Int = 0, cropBox: CGRect? = nil
  ) -> Data {
    let shown = cropBox ?? CGRect(x: 0, y: 0, width: width, height: height)
    let crop =
      cropBox.map {
        "/CropBox[\(Int($0.minX)) \(Int($0.minY)) \(Int($0.maxX)) \(Int($0.maxY))]"
      } ?? ""

    let content = """
      0 1 0 rg 0 0 \(width) \(height) re f
      0 0 1 rg \(Int(shown.minX)) \(Int(shown.minY)) \(Int(shown.width)) \(Int(shown.height)) re f
      1 0 0 rg \(Int(shown.minX)) \(Int(shown.maxY) - 20) 20 20 re f
      """

    let text = """
      %PDF-1.4
      1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
      2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
      3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 \(width) \(height)]\(crop)/Rotate \(rotation)/Contents 4 0 R/Resources<<>>>>endobj
      4 0 obj<</Length \(content.utf8.count)>>stream
      \(content)
      endstream endobj
      trailer<</Root 1 0 R/Size 5>>
      startxref
      0
      %%EOF
      """

    return Data(text.utf8)
  }

  /// A one-page PDF that asks for a password before it shows anything.
  public static func lockedPDF() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 200, height: 100)
    let info: [CFString: Any] = [
      kCGPDFContextUserPassword: "open sesame", kCGPDFContextOwnerPassword: "owner sesame",
    ]

    guard let consumer = CGDataConsumer(data: data as CFMutableData),
      let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary)
    else { return Data() }

    context.beginPDFPage(nil)
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(box)
    context.endPDFPage()
    context.closePDF()

    return data as Data
  }

  /// A hand-written PDF with text in Helvetica, which the file does not embed, and a 2 by 2 image
  /// of four colors. The reader must find the font on its own and draw the image, which is what a
  /// sandbox could stop. The cross-reference table is left out, so a reader rebuilds it.
  public static func pdfWithPlainTextAndImage() -> Data {
    let content = "BT /F1 40 Tf 10 50 Td (Hello) Tj ET q 60 0 0 60 130 20 cm /Im1 Do Q"
    let image = "FF0000 00FF00 0000FF FFFF00>"

    let text = """
      %PDF-1.4
      1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
      2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
      3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 100]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>/XObject<</Im1 6 0 R>>>>>>endobj
      4 0 obj<</Length \(content.utf8.count)>>stream
      \(content)
      endstream endobj
      5 0 obj<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>endobj
      6 0 obj<</Type/XObject/Subtype/Image/Width 2/Height 2/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/ASCIIHexDecode/Length \(image.utf8.count)>>stream
      \(image)
      endstream endobj
      trailer<</Root 1 0 R/Size 7>>
      startxref
      0
      %%EOF
      """

    return Data(text.utf8)
  }

  /// A PDF of `pages` pages, each with a full-width picture of noise, so the file is large and
  /// does not compress. Each page also says its number.
  public static func largePDF(pages: Int, noiseSide: Int = 450) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)

    guard let consumer = CGDataConsumer(data: data as CFMutableData),
      let context = CGContext(consumer: consumer, mediaBox: &box, nil),
      let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return Data() }

    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    var bytes = [UInt8](repeating: 0, count: noiseSide * noiseSide * 4)

    for number in 1...pages {
      for index in stride(from: 0, to: bytes.count, by: 4) {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17

        bytes[index] = UInt8(truncatingIfNeeded: state)
        bytes[index + 1] = UInt8(truncatingIfNeeded: state >> 8)
        bytes[index + 2] = UInt8(truncatingIfNeeded: state >> 16)
        bytes[index + 3] = 255
      }

      let noise = CGImage(
        width: noiseSide, height: noiseSide, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: noiseSide * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)

      context.beginPDFPage(nil)

      if let noise { context.draw(noise, in: CGRect(x: 36, y: 200, width: 540, height: 540)) }

      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: "Page \(number)", attributes: [.font: NSFont.systemFont(ofSize: 24)]))

      context.textPosition = CGPoint(x: 72, y: 100)
      CTLineDraw(line, context)
      context.endPDFPage()
    }

    context.closePDF()

    return data as Data
  }

  /// A PDF with one page of text for each entry.
  public static func pdf(pages: [String] = ["Hello, PDF."]) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)

    guard let consumer = CGDataConsumer(data: data as CFMutableData),
      let context = CGContext(consumer: consumer, mediaBox: &box, nil)
    else { return Data() }

    for page in pages {
      context.beginPDFPage(nil)

      let text = NSAttributedString(
        string: page, attributes: [.font: NSFont.systemFont(ofSize: 24)])
      let line = CTLineCreateWithAttributedString(text)

      context.textPosition = CGPoint(x: 72, y: 700)
      CTLineDraw(line, context)
      context.endPDFPage()
    }

    context.closePDF()

    return data as Data
  }
}
