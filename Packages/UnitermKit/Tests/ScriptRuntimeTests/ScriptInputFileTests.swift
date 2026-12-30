import CJanet
import Darwin
import Foundation
import SourceAccess
import XCTest

@testable import ScriptRuntime

/// The command's read of an input file, and the two `uniterm` functions that hand its text to a
/// script. The read runs against real files, FIFOs, and links in a private folder, with no app.
/// The functions run in the real shim. They cannot prove how the app treats the folder, which
/// `DeclaredFileProtocolTests` and `DeclaredFileRunTests` prove.
final class ScriptInputFileTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    let made = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-input-\(UUID().uuidString.prefix(8))", isDirectory: true)

    try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)

    root = URL(fileURLWithPath: try XCTUnwrap(realpathText(made.path)))
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func realpathText(_ path: String) -> String? {
    guard let pointer = realpath(path, nil) else { return nil }

    defer { free(pointer) }

    return String(cString: pointer)
  }

  private func write(_ bytes: Data, named name: String, in folder: URL? = nil) throws -> URL {
    let file = (folder ?? root).appendingPathComponent(name)

    try Data(bytes).write(to: file)

    return file
  }

  /// Catches a link on the named folder lost before the app sees it, a `..` taken by its spelling,
  /// and a folder named for a file that is itself a link to another one.
  func testTheWrittenFolderKeepsTheNamedLinks() throws {
    let manager = FileManager.default
    let talks = root.appendingPathComponent("disk/talks")
    let other = root.appendingPathComponent("other")

    for folder in [talks, other] {
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    let shown = root.path + "/shown"

    try manager.createSymbolicLink(atPath: shown, withDestinationPath: talks.path)

    let file = try write(Data("# Deck\n".utf8), named: "deck.md", in: talks)

    let through = try InputFile.read(shown + "/deck.md")

    XCTAssertEqual(through.written, shown)
    XCTAssertEqual(through.folder, talks.path)

    let folder = try InputFile.read(shown + "/")

    XCTAssertEqual(folder.written, shown)
    XCTAssertEqual(folder.folder, talks.path)

    // The kernel reads `shown/..` as the folder above where `shown` leads, which is `disk`.
    let above = try InputFile.read(shown + "/../talks/./deck.md")

    XCTAssertEqual(above.written, talks.path)

    let pointer = other.path + "/pointer.md"

    try manager.createSymbolicLink(atPath: pointer, withDestinationPath: file.path)

    let linked = try InputFile.read(pointer)

    XCTAssertEqual(linked.written, talks.path)
    XCTAssertEqual(linked.folder, talks.path)
  }

  /// Catches a written folder spelled as the argument typed it on a volume that ignores case. An
  /// approval records its links by their spelling, so another spelling would ask again.
  func testTheWrittenFolderIsSpelledAsTheVolumeHoldsIt() throws {
    try XCTSkipIf(
      PathComparison.ofVolume(at: root.path).isCaseSensitive, "this volume tells case apart")

    let manager = FileManager.default
    let talks = root.appendingPathComponent("disk/Talks")
    let deck = talks.appendingPathComponent("Deck")

    try manager.createDirectory(at: deck, withIntermediateDirectories: true)
    try manager.createSymbolicLink(
      atPath: root.path + "/Shown", withDestinationPath: talks.path)
    _ = try write(Data("# Deck\n".utf8), named: "deck.md", in: deck)

    let input = try InputFile.read(root.path + "/shown/deck/deck.md")

    XCTAssertEqual(input.written, root.path + "/Shown/Deck")

    let folder = try InputFile.read(root.path + "/SHOWN/DECK")

    XCTAssertEqual(folder.written, root.path + "/Shown/Deck")
  }

  /// Catches a written folder respelled into a path that no longer exists, as when a mount point's
  /// name is answered with its volume's on a parent that tells case apart. The volume is a small
  /// disk image, and the test skips where `hdiutil` cannot attach one. The answer is given by the
  /// test, since a mount point here answers with its own name.
  func testARespellingThatLeadsElsewhereKeepsTheTypedName() throws {
    func hdiutil(_ arguments: [String]) throws {
      let process = Process()

      process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
      process.arguments = arguments
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()

      guard process.terminationStatus == 0 else {
        throw XCTSkip("hdiutil \(arguments[0]) failed with \(process.terminationStatus)")
      }
    }

    let image = root.appendingPathComponent("case.dmg").path
    let mount = root.path + "/parent"

    try hdiutil(["create", "-size", "8m", "-fs", "Case-sensitive APFS", "-volname", "ucase", image])
    try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: false)
    try hdiutil(["attach", "-nobrowse", "-mountpoint", mount, image])
    addTeardownBlock { try? hdiutil(["detach", "-force", mount]) }

    let folder = mount + "/src"

    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)

    let written = InputFile.writtenFolder(of: folder, canonical: folder, isFolder: true) { path in
      path.hasSuffix("/src") ? "Src" : nil
    }

    XCTAssertEqual(written, folder)
  }

  private func refusal(
    _ argument: String, limit: Int = InputFile.maxBytes, line: UInt = #line
  ) -> InputFile.Refusal? {
    do {
      _ = try InputFile.read(argument, limit: limit)

      XCTFail("\(argument) was read", line: line)

      return nil
    } catch let refusal as InputFile.Refusal {
      return refusal
    } catch {
      XCTFail("\(error)", line: line)

      return nil
    }
  }

  // MARK: The read

  /// Catches a real path that is repaired into the path of another file, which would then be read
  /// and its folder granted, and a refusal that does not say what is wrong.
  func testAnInputWhoseRealPathIsNotUTF8IsRefused() throws {
    let other = try write(Data("another".utf8), named: "a\u{FFFD}")
    let bytes = Array("\(root.path)/a".utf8) + [0xFF]

    XCTAssertThrowsError(try InputFile.read("deck", reading: { _ in bytes })) { error in
      XCTAssertEqual(
        (error as? InputFile.Refusal)?.text,
        "deck leads to a path that is not valid UTF-8, so uniterm cannot name the file. Rename the "
          + "part of the path that is not.", "\(other.lastPathComponent) was taken for it")
    }
  }

  /// Catches a read that returns another text or folder than the file holds. The text is the file's
  /// bytes, and the folder is the parent of its canonical path.
  func testAPlainFileGivesItsTextAndItsFolder() throws {
    let file = try write(Data("# Deck\n\nCaf\u{E9}\n".utf8), named: "deck.md")
    let input = try InputFile.read(file.path)

    XCTAssertEqual(String(decoding: input.text, as: UTF8.self), "# Deck\n\nCaf\u{E9}\n")
    XCTAssertEqual(input.folder, root.path)
    XCTAssertEqual(input.path, file.path)
  }

  /// Catches a path that goes through a system link being granted by its unresolved folder.
  func testAPathThroughASystemLinkGrantsTheResolvedFolder() throws {
    let input = try InputFile.read("/etc/hosts")

    XCTAssertEqual(input.folder, "/private/etc")
  }

  /// Catches a link that grants the folder the link sits in. A symlink and a hard link each reach
  /// the file the path names, and the folder is the one the canonical path lies in. For a symlink
  /// that is the target's folder, and for a hard link it is the folder of the name used.
  func testALinkedDeckGrantsTheFolderOfItsCanonicalPath() throws {
    let target = root.appendingPathComponent("real", isDirectory: true)
    let other = root.appendingPathComponent("elsewhere", isDirectory: true)

    for folder in [target, other] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    let file = try write(Data("text".utf8), named: "deck.md", in: target)
    let soft = other.appendingPathComponent("soft.md")
    let hard = other.appendingPathComponent("hard.md")

    XCTAssertEqual(symlink(file.path, soft.path), 0)
    XCTAssertEqual(link(file.path, hard.path), 0)

    let viaSymlink = try InputFile.read(soft.path)
    let viaHardLink = try InputFile.read(hard.path)

    XCTAssertEqual(viaSymlink.folder, target.path)
    XCTAssertEqual(viaSymlink.path, file.path)
    XCTAssertEqual(viaHardLink.folder, other.path)
    XCTAssertEqual(String(decoding: viaHardLink.text, as: UTF8.self), "text")
  }

  /// Catches a relative argument resolved against anything but the command's own folder.
  func testARelativeArgumentResolvesAgainstTheWorkingDirectory() throws {
    _ = try write(Data("text".utf8), named: "rel.md")

    let before = FileManager.default.currentDirectoryPath

    XCTAssertTrue(FileManager.default.changeCurrentDirectoryPath(root.path))

    defer { _ = FileManager.default.changeCurrentDirectoryPath(before) }

    XCTAssertEqual(try InputFile.read("rel.md").folder, root.path)
    XCTAssertEqual(try InputFile.read("./rel.md").folder, root.path)
  }

  /// Catches a read that blocks on, or reads, what is not a file. A missing file, a folder, a FIFO
  /// with no writer, and a path under /dev are each refused before anything blocks. A descriptor of
  /// a regular file reached through /dev/fd would pass the type check, so the path is refused. A
  /// folder is a folder input and is not refused.
  func testWhatIsNotARegularFileIsRefusedBeforeAnythingBlocks() throws {
    XCTAssertTrue(
      try XCTUnwrap(refusal(root.appendingPathComponent("none.md").path)).text.contains(
        "cannot find the input file"))
    XCTAssertEqual(try InputFile.read(root.path).kind, .folder)

    let fifo = root.appendingPathComponent("p.fifo")

    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    XCTAssertTrue(try XCTUnwrap(refusal(fifo.path)).text.contains("is a FIFO"))

    let file = try write(Data("text".utf8), named: "deck.md")
    let descriptor = open(file.path, O_RDONLY)

    defer { close(descriptor) }

    XCTAssertGreaterThan(descriptor, 2)

    for path in ["/dev/fd/\(descriptor)", "/dev/null", "/dev/tty", "/dev", "/dev/../dev/null"] {
      XCTAssertTrue(try XCTUnwrap(refusal(path)).text.contains("under /dev"), path)
    }

    let toDevice = root.appendingPathComponent("tty-link")

    XCTAssertEqual(symlink("/dev/null", toDevice.path), 0)
    XCTAssertTrue(try XCTUnwrap(refusal(toDevice.path)).text.contains("under /dev"))
  }

  /// Catches the open flags losing the rule that no input file ever becomes the command's
  /// controlling terminal, or that a device or FIFO never blocks the open. A test cannot make a
  /// terminal node outside /dev, and the path check refuses /dev first, so this pins the flags the
  /// one open carries and not the bug.
  func testTheOneOpenNeverBlocksNeverFollowsAndNeverTakesATerminal() {
    for flag in [O_NONBLOCK, O_NOCTTY, O_NOFOLLOW, O_CLOEXEC] {
      XCTAssertEqual(InputFile.openFlags & flag, flag)
    }
  }

  /// Catches a descriptor accepted that is not the resolved path's file. A file swapped in between
  /// the resolve and the open has another inode, a path that is gone has none, and a descriptor
  /// the kernel names another way is another file. Only the same file under the same name, up to
  /// case and normalization, matches. A test cannot swap a file at the right instant, so this
  /// pins the comparison and not the race.
  func testADescriptorThatIsNotTheResolvedFileIsNotAMatch() {
    let opened = InputFile.FileIdentity(1, 10)
    let path = "/Users/me/talks/Deck.md"

    func matches(
      named: String = path, current: InputFile.FileIdentity? = opened
    ) -> Bool {
      InputFile.descriptorMatches(named: named, expected: path, opened: opened, current: current)
    }

    XCTAssertTrue(matches())
    XCTAssertTrue(matches(named: "/users/me/talks/deck.md"))
    XCTAssertFalse(matches(current: InputFile.FileIdentity(1, 11)), "another inode")
    XCTAssertFalse(matches(current: InputFile.FileIdentity(2, 10)), "another device")
    XCTAssertFalse(matches(current: nil), "the path is gone")
    XCTAssertFalse(matches(named: "/Users/me/other/Deck.md"), "another path")
  }

  /// Catches an argument that starts with `-` being read as a file, and a message that does not
  /// say the input file comes first.
  func testAnArgumentThatStartsWithADashIsRefusedAsAnOption() throws {
    let text = try XCTUnwrap(refusal("--start")).text

    XCTAssertTrue(text.contains("input file, which comes first"), text)
    XCTAssertEqual(try XCTUnwrap(refusal("-")).status, ScriptHelperMain.Exit.usage)
  }

  /// Catches a size cap that is not enforced, or a message that does not state it. A file over the
  /// cap is refused, and one exactly at the cap is read.
  func testAFileOverTheCapIsRefusedWithTheCapInTheMessage() throws {
    let file = try write(Data(repeating: 0x61, count: 11), named: "big.md")
    let text = try XCTUnwrap(refusal(file.path, limit: 10)).text

    XCTAssertTrue(text.contains("10 byte limit"), text)
    XCTAssertEqual(try InputFile.read(file.path, limit: 11).text.count, 11)
    XCTAssertEqual(InputFile.maxBytes, 8 * 1024 * 1024)
  }

  /// Catches text that is not UTF-8 reaching the script. An invalid byte, and a file cut inside a
  /// character, are refused with a message.
  func testTextThatIsNotUTF8IsRefused() throws {
    for bytes in [Data([0x61, 0xFF, 0x62]), Data([0xE2, 0x82])] {
      let file = try write(bytes, named: "bad-\(bytes.count).md")

      XCTAssertTrue(try XCTUnwrap(refusal(file.path)).text.contains("not UTF-8"))
    }

    XCTAssertEqual(try InputFile.read(try write(Data(), named: "empty.md").path).text.count, 0)
  }

  /// Catches a folder the app could not show faithfully. A folder with a control character in its
  /// name is refused by the command, since the app refuses such a path.
  func testAFolderWithAControlCharacterIsRefused() throws {
    let folder = root.appendingPathComponent("a\nb", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let file = try write(Data("text".utf8), named: "deck.md", in: folder)

    XCTAssertTrue(try XCTUnwrap(refusal(file.path)).text.contains("cannot be granted"))
  }

  // MARK: The functions

  private enum Kind {
    case declared(input: (text: String, folder: String)?)
    case package
    case plain
  }

  /// Runs `script` as a run of `kind` in the real shim. The status and the failure's message come
  /// back, and the script's own value is the text it prints through an error.
  private func run(_ script: String, as kind: Kind) -> (status: uniterm_script_status, text: String)
  {
    var failure = uniterm_script_failure()
    var host = uniterm_host(userdata: nil, post_status: nil, call: nil)
    let source = Array(("(import uniterm)\n" + script).utf8)

    let status: uniterm_script_status = source.withUnsafeBufferPointer { buffer in
      switch kind {
      case .plain:
        return uniterm_janet_run(
          &host, "input-test", buffer.baseAddress, buffer.count, uniterm_janet_default_sandbox,
          nil, 0, &failure)

      case .package:
        return "main.janet".withCString { name in
          var names: [UnsafePointer<CChar>?] = [name]
          var sources: [UnsafePointer<UInt8>?] = [buffer.baseAddress]
          var lengths = [buffer.count]

          return names.withUnsafeMutableBufferPointer { namePointers in
            sources.withUnsafeMutableBufferPointer { sourcePointers in
              lengths.withUnsafeMutableBufferPointer { lengthPointers in
                var package = uniterm_package(
                  names: namePointers.baseAddress, sources: sourcePointers.baseAddress,
                  lengths: lengthPointers.baseAddress, count: 1)

                return uniterm_janet_run_package(
                  &host, "main.janet", &package, uniterm_janet_default_sandbox, nil, 0, &failure)
              }
            }
          }
        }

      case .declared(let input):
        guard let input else {
          return uniterm_janet_run_declared(
            &host, "input-test", buffer.baseAddress, buffer.count,
            uniterm_janet_default_sandbox, nil, 0, nil, &failure)
        }

        let bytes = Array(input.text.utf8)

        return bytes.withUnsafeBufferPointer { text in
          input.folder.withCString { folder in
            var shim = uniterm_input()

            shim.kind = Int32(UNITERM_INPUT_TEXT)
            shim.text = text.baseAddress
            shim.text_length = text.count
            shim.folder = folder

            return uniterm_janet_run_declared(
              &host, "input-test", buffer.baseAddress, buffer.count,
              uniterm_janet_default_sandbox, nil, 0, &shim, &failure)
          }
        }
      }
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    return (status, text)
  }

  /// Catches the text or the folder reaching the script changed or swapped. A declared run with an
  /// input gets exactly the text and folder the command read, an empty text included.
  func testADeclaredRunWithAnInputGetsItsTextAndItsFolder() {
    let input = (text: "# Deck\nCaf\u{E9}\n", folder: "/Users/synthetic/talks")
    let script = """
      (assert (= (uniterm/input-text) "# Deck\\nCaf\u{E9}\\n"))
      (assert (= (uniterm/input-folder) "/Users/synthetic/talks"))
      """

    XCTAssertEqual(run(script, as: .declared(input: input)).status, UNITERM_SCRIPT_OK)

    let empty = run(
      "(assert (= (uniterm/input-text) \"\"))", as: .declared(input: (text: "", folder: "/a")))

    XCTAssertEqual(empty.status, UNITERM_SCRIPT_OK, empty.text)
  }

  /// Catches a run with no input file reading as one with an empty deck. Each kind of run raises
  /// an error that says what to do next, for both functions.
  func testEveryKindOfRunWithNoInputFileRaisesAnErrorThatSaysWhatToDo() {
    let cases: [(Kind, [String])] = [
      (.declared(input: nil), ["needs the input-file permission", "{:kind :input-file}"]),
      (.package, ["not available to a controller package", "cannot take an input file"]),
      (.plain, ["only to a declared script file", "(declare-permissions {:kind :input-file})"]),
    ]

    for (kind, fragments) in cases {
      for function in ["input-text", "input-folder"] {
        let outcome = run("(uniterm/\(function))", as: kind)

        XCTAssertEqual(outcome.status, UNITERM_SCRIPT_RUNTIME_ERROR, "\(function) in \(kind)")

        for fragment in fragments {
          XCTAssertTrue(outcome.text.contains(fragment), "\(function): \(outcome.text)")
        }

        XCTAssertTrue(outcome.text.contains("uniterm/\(function)"), outcome.text)
      }
    }
  }

  /// Catches input left over from one run being read by the next on the same thread.
  func testAnInputDoesNotOutliveItsRun() {
    XCTAssertEqual(
      run("(uniterm/input-text)", as: .declared(input: (text: "x", folder: "/a"))).status,
      UNITERM_SCRIPT_OK)
    XCTAssertEqual(run("(uniterm/input-text)", as: .plain).status, UNITERM_SCRIPT_RUNTIME_ERROR)
    XCTAssertEqual(
      run("(uniterm/input-text)", as: .declared(input: nil)).status, UNITERM_SCRIPT_RUNTIME_ERROR)
  }

  /// Catches an input file with a marked name asking for a folder above its own, since the cut at
  /// the last slash passed over the slash before the name.
  func testAMarkedNameAsksForItsOwnParentFolder() throws {
    let manager = FileManager.default
    let notes = root.path + "/disk/\u{301}notes"
    let shown = root.path + "/shown"

    try manager.createDirectory(atPath: notes, withIntermediateDirectories: true)
    try manager.createSymbolicLink(atPath: shown, withDestinationPath: notes)
    try Data("# Deck\n".utf8).write(to: URL(fileURLWithPath: notes + "/\u{301}deck.md"))

    for (argument, written) in [
      (shown + "/\u{301}deck.md", shown),
      (shown + "/../\u{301}notes/\u{301}deck.md", notes),
    ] {
      let input = try InputFile.read(argument)

      XCTAssertEqual(Data(input.folder.utf8), Data(notes.utf8), argument)
      XCTAssertEqual(Data(input.written.utf8), Data(written.utf8), argument)
      XCTAssertEqual(Data(input.name.utf8), Data("\u{301}deck.md".utf8), argument)
    }
  }

  /// Catches a marked name directly under `/dev` judged as a file outside it.
  func testAMarkedNameUnderDevIsUnderDev() throws {
    XCTAssertTrue(try XCTUnwrap(refusal("/dev/\u{301}x")).text.contains("under /dev"))
    XCTAssertNotNil(
      DeclaredFileCommands.unreadableKind(of: "/dev/\u{301}x", isRegularFile: true))
  }
}
