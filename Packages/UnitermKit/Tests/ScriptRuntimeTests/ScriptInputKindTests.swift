import CJanet
import Darwin
import Foundation
import XCTest

@testable import ScriptRuntime
@testable import TextViewerApplet

/// The kind of an input file and a folder input's listing, against real files, links, FIFOs, and
/// folders in a private folder. The Janet functions run in the real shim.
final class ScriptInputKindTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    let made = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-kind-\(UUID().uuidString.prefix(8))", isDirectory: true)

    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)

    guard let pointer = realpath(made.path, nil) else { throw CocoaError(.fileNoSuchFile) }

    defer { free(pointer) }

    root = URL(fileURLWithPath: String(cString: pointer))
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func file(_ name: String, in folder: URL? = nil, bytes: String = "x") throws -> URL {
    let url = (folder ?? root).appendingPathComponent(name)

    try Data(bytes.utf8).write(to: url)

    return url
  }

  private func folder(_ name: String, in parent: URL? = nil) throws -> URL {
    let url = (parent ?? root).appendingPathComponent(name, isDirectory: true)

    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

    return url
  }

  // MARK: Kind

  /// Catches a kind chosen from the argument's spelling instead of the canonical name, in either
  /// direction of a link, and from a case-sensitive or prefix test.
  func testTheKindFollowsTheCanonicalName() throws {
    let pdf = try file("deck.pdf")
    let upper = try file("SLIDES.PDF")
    let text = try file("notes.txt")
    let double = try file("x.pdf.txt")
    let toText = root.appendingPathComponent("looks.pdf")
    let toPDF = root.appendingPathComponent("plain.txt")

    XCTAssertEqual(symlink(text.path, toText.path), 0)
    XCTAssertEqual(symlink(pdf.path, toPDF.path), 0)

    XCTAssertEqual(try InputFile.read(pdf.path).kind, .pdf)
    XCTAssertEqual(try InputFile.read(upper.path).kind, .pdf)
    XCTAssertEqual(try InputFile.read(double.path).kind, .text)
    XCTAssertEqual(try InputFile.read(toText.path).kind, .text)

    let viaLink = try InputFile.read(toPDF.path)

    XCTAssertEqual(viaLink.kind, .pdf)
    XCTAssertEqual(viaLink.name, "deck.pdf")
  }

  /// Catches a folder named like a PDF being treated as one, which would hand a directory to the
  /// helper.
  func testADirectoryNamedLikeAPDFIsAFolder() throws {
    let directory = try folder("x.pdf")
    let input = try InputFile.read(directory.path)

    XCTAssertEqual(input.kind, .folder)
    XCTAssertEqual(input.name, "x.pdf")
    XCTAssertEqual(input.folder, directory.path)
  }

  /// Catches a PDF input that reads the file. The command keeps the descriptor at offset 0 and
  /// holds no text, whatever the file holds, so no byte of it is read and no size cap applies.
  func testAPDFInputIsNotReadAndItsDescriptorOutlivesTheRead() throws {
    let big = try file("big.pdf", bytes: "not a pdf at all")
    let input = try InputFile.read(big.path, limit: 4)
    let descriptor = try XCTUnwrap(input.descriptor)

    XCTAssertTrue(input.text.isEmpty)
    XCTAssertEqual(lseek(descriptor.raw, 0, SEEK_CUR), 0)

    var info = stat()

    XCTAssertEqual(fstat(descriptor.raw, &info), 0)
    XCTAssertEqual(Int(info.st_size), 16)

    descriptor.close()

    XCTAssertEqual(fcntl(descriptor.raw, F_GETFD), -1)
  }

  // MARK: Listing

  /// Catches a listing that includes what a deck cannot show or that a script could not open: a
  /// dot name, a folder, a FIFO, a dangling link, a link out of the folder, a link to a folder, a
  /// PDF, and a non-image. Links inside the folder stay.
  func testTheListingKeepsOnlyImageFilesInsideTheFolder() throws {
    let deck = try folder("deck")
    let outside = try file("outside.png")
    let inner = try folder("inner", in: deck)

    _ = try file("a.png", in: deck)
    _ = try file("B.JPG", in: deck)
    _ = try file(".hidden.png", in: deck)
    _ = try file("notes.txt", in: deck)
    _ = try file("page.pdf", in: deck)
    _ = try folder("dir.png", in: deck)

    XCTAssertEqual(mkfifo(deck.appendingPathComponent("pipe.png").path, 0o600), 0)
    XCTAssertEqual(
      symlink("a.png", deck.appendingPathComponent("inside.png").path), 0)
    XCTAssertEqual(
      symlink(outside.path, deck.appendingPathComponent("out.png").path), 0)
    XCTAssertEqual(
      symlink("missing.png", deck.appendingPathComponent("dangling.png").path), 0)
    XCTAssertEqual(
      symlink(inner.path, deck.appendingPathComponent("folder-link.png").path), 0)

    let input = try InputFile.read(deck.path)

    XCTAssertEqual(input.images, ["a.png", "B.JPG", "inside.png"])
  }

  /// Catches a locale-dependent or plain byte order. Digit runs compare by value, and case does
  /// not decide.
  func testTheListingIsInNaturalOrder() throws {
    let deck = try folder("deck")

    for name in ["img10.png", "img2.png", "IMG1.png", "img02.png", "z.png", "a.png"] {
      _ = try file(name, in: deck)
    }

    XCTAssertEqual(
      try InputFile.read(deck.path).images,
      ["a.png", "IMG1.png", "img02.png", "img2.png", "img10.png", "z.png"])
  }

  /// Catches a name the script could not trust: a control character in it.
  func testANameWithAControlCharacterIsLeftOut() throws {
    let deck = try folder("deck")

    _ = try file("ok.png", in: deck)
    _ = try file("bad\u{1}.png", in: deck)
    _ = try file("bad\n.png", in: deck)

    XCTAssertEqual(try InputFile.read(deck.path).images, ["ok.png"])
  }

  /// Catches a deck that drops an image whose name is not valid UTF-8 without saying so, or that
  /// lists the file its repaired name names.
  func testAnImageWhoseNameIsNotUTF8IsLeftOutAndSaidSo() throws {
    let deck = try folder("deck")
    _ = try file("a\u{FFFD}.png", in: deck)

    let name = Array("a".utf8) + [0xFF] + Array(".png".utf8)
    let fake = UnsafeMutablePointer<dirent>.allocate(capacity: 1)
    defer { fake.deallocate() }

    fake.initialize(to: dirent())
    fake.pointee.d_namlen = UInt16(name.count)
    withUnsafeMutableBytes(of: &fake.pointee.d_name) { $0.copyBytes(from: name) }

    var listed = false
    let input = try InputFile.read(
      deck.path,
      nextEntry: { _ in
        defer { listed = true }
        return listed ? nil : fake
      })

    XCTAssertEqual(input.images, [])
    XCTAssertTrue(input.warning?.contains("not valid UTF-8") == true, "\(input.warning ?? "none")")
  }

  /// Catches an off-by-one at each listing limit, with the limits as parameters so the test needs
  /// no thousands of files.
  func testEachListingLimitHoldsAtItsEdgeAndRefusesPastIt() throws {
    let deck = try folder("deck")

    for index in 0..<4 { _ = try file("i\(index).png", in: deck) }

    let descriptor = open(deck.path, O_RDONLY | O_DIRECTORY)

    defer { close(descriptor) }

    XCTAssertEqual(
      try InputFile.listImages(
        in: descriptor, folder: deck.path, argument: "deck", entryLimit: 4, imageLimit: 4
      ).count, 4)

    XCTAssertThrowsError(
      try InputFile.listImages(
        in: descriptor, folder: deck.path, argument: "deck", entryLimit: 3, imageLimit: 4)
    ) { error in
      XCTAssertTrue(((error as? InputFile.Refusal)?.text ?? "").contains("more than 3 entries"))
    }

    XCTAssertThrowsError(
      try InputFile.listImages(
        in: descriptor, folder: deck.path, argument: "deck", entryLimit: 4, imageLimit: 3)
    ) { error in
      XCTAssertTrue(((error as? InputFile.Refusal)?.text ?? "").contains("more than 3 images"))
    }
  }

  /// Catches a table that lists an extension the viewer would not draw as a raster image, or lists
  /// a PDF, which a folder deck leaves out.
  @MainActor
  func testEveryListedExtensionIsARasterImageToTheViewer() {
    for ext in InputFile.imageExtensions {
      guard case .raster? = MarkdownSchemeHandler.imageKind(forName: "x.\(ext)") else {
        XCTFail("\(ext) is not a raster image to the viewer")

        continue
      }
    }

    XCTAssertFalse(InputFile.imageExtensions.contains("pdf"))
  }

  // MARK: The functions

  private func run(_ source: String, _ shim: uniterm_input?) -> (uniterm_script_status, String) {
    var failure = uniterm_script_failure()
    var host = uniterm_host(userdata: nil, post_status: nil, call: nil)
    let bytes = Array(("(import uniterm)\n" + source).utf8)

    let status = bytes.withUnsafeBufferPointer { code in
      func call(_ input: UnsafePointer<uniterm_input>?) -> uniterm_script_status {
        uniterm_janet_run_declared(
          &host, "kind-test", code.baseAddress, code.count, uniterm_janet_default_sandbox, nil, 0,
          input, &failure)
      }

      guard let shim else { return call(nil) }

      return withUnsafePointer(to: shim) { call($0) }
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return (status, text)
  }

  /// Catches a function answering for the wrong kind, a wrong shape, or a Janet panic that
  /// escapes. Each kind answers its own functions and raises, by name, for the others.
  func testTheFunctionsAnswerOnlyTheirOwnKind() {
    var pdf = uniterm_input()
    var folder = uniterm_input()
    var text = uniterm_input()

    let result = "Intro".withCString { intro in
      "Body".withCString { body in
        "a b.png".withCString { image in
          "deck.pdf".withCString { name in
            "/synthetic".withCString { path in
              var pages: [UInt32] = [1, 3]
              var titles: [UnsafePointer<CChar>?] = [intro, body]
              var images: [UnsafePointer<CChar>?] = [image]

              pdf.kind = Int32(UNITERM_INPUT_PDF)
              pdf.name = name
              pdf.folder = path
              pdf.page_count = 4
              pdf.title_count = 2

              folder.kind = Int32(UNITERM_INPUT_FOLDER)
              folder.name = name
              folder.folder = path
              folder.image_count = 1

              text.kind = Int32(UNITERM_INPUT_TEXT)
              text.name = name
              text.folder = path

              return pages.withUnsafeMutableBufferPointer { pageBuffer in
                titles.withUnsafeMutableBufferPointer { titleBuffer in
                  images.withUnsafeMutableBufferPointer { imageBuffer in
                    pdf.title_pages = UnsafePointer(pageBuffer.baseAddress)
                    pdf.titles = UnsafePointer(
                      UnsafeRawPointer(titleBuffer.baseAddress)?.assumingMemoryBound(
                        to: UnsafePointer<CChar>?.self))
                    folder.images = UnsafePointer(
                      UnsafeRawPointer(imageBuffer.baseAddress)?.assumingMemoryBound(
                        to: UnsafePointer<CChar>?.self))

                    return [
                      self.run(
                        """
                        (assert (= (uniterm/input-kind) :pdf))
                        (assert (= (uniterm/input-name) "deck.pdf"))
                        (def pages (uniterm/input-pages))
                        (assert (= (pages :count) 4))
                        (assert (= ((pages :titles) 1) "Intro"))
                        (assert (= ((pages :titles) 3) "Body"))
                        (assert (nil? ((pages :titles) 2)))
                        """, pdf),
                      self.run(
                        """
                        (assert (= (uniterm/input-kind) :folder))
                        (assert (= (uniterm/input-images) ["a b.png"]))
                        """, folder),
                      self.run("(assert (= (uniterm/input-kind) :text))", text),
                      self.run("(uniterm/input-text)", pdf),
                      self.run("(uniterm/input-text)", folder),
                      self.run("(uniterm/input-pages)", folder),
                      self.run("(uniterm/input-pages)", text),
                      self.run("(uniterm/input-images)", pdf),
                      self.run("(uniterm/input-kind)", nil),
                      self.run("(uniterm/input-name)", nil),
                      self.run("(uniterm/input-pages)", nil),
                      self.run("(uniterm/input-images)", nil),
                    ]
                  }
                }
              }
            }
          }
        }
      }
    }

    XCTAssertEqual(result[0].0, UNITERM_SCRIPT_OK, result[0].1)
    XCTAssertEqual(result[1].0, UNITERM_SCRIPT_OK, result[1].1)
    XCTAssertEqual(result[2].0, UNITERM_SCRIPT_OK, result[2].1)

    XCTAssertTrue(result[3].1.contains("is a pdf input"), result[3].1)
    XCTAssertTrue(result[4].1.contains("folder input"), result[4].1)
    XCTAssertTrue(result[5].1.contains("needs a pdf input"), result[5].1)
    XCTAssertTrue(result[6].1.contains("text input"), result[6].1)
    XCTAssertTrue(result[7].1.contains("needs a folder input"), result[7].1)

    for index in 3...7 {
      XCTAssertEqual(result[index].0, UNITERM_SCRIPT_RUNTIME_ERROR)
    }

    for index in 8...11 {
      XCTAssertEqual(result[index].0, UNITERM_SCRIPT_RUNTIME_ERROR)
      XCTAssertTrue(result[index].1.contains("needs the input-file permission"), result[index].1)
    }
  }
}
