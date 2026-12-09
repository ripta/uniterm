import ControllerTestSupport
import Darwin
import Foundation
import ScriptWire
import SourceAccess
import XCTest

@testable import ControllerPackage

/// A script file's declaration and its signature: what the shared reader refuses, how the two
/// readers of a permission list agree, and what the command and the app each check of a `.sig`.
final class DeclaredFileTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = try ControllerFixtures.temporaryFolder()
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  private func parse(_ permissions: String, header: String? = nil, typos: String? = nil) throws
    -> FileDeclaration
  {
    try FileDeclaration.parse(
      #"{\#(header.map { #""header":\#($0),"# } ?? "")\#(typos.map { #""typos":[\#($0)],"# } ?? "")"permissions":[\#(permissions)]}"#
    )
  }

  private func refusal(
    _ permissions: String, header: String? = nil, typos: String? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    do {
      _ = try parse(permissions, header: header, typos: typos)

      XCTFail("the declaration was read", file: file, line: line)

      return ""
    } catch {
      return "\(error)"
    }
  }

  /// Catches a screen power that a controller package can declare, or that a script file cannot.
  /// Hiding panes, opening a window, and moving the source window belong to a script file alone.
  /// A file declares each one, and a package that declares it is refused by name.
  func testScreenPowersCanBeDeclaredInAFileAndNotInAPackage() throws {
    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#

    for permission in [ControllerPermission.paneZoom, .windowOpen, .windowPlacement, .menuBar] {
      let kind = permission.kindName
      let declaration = try parse(#"{"kind":"\#(kind)"}"#)
      XCTAssertEqual(try declaration.requested(inputFolder: nil), [permission])

      let package =
        #"{"format":0,"id":"dev.uniterm.fixture.screen","name":"Screen","entry":{"kind":"janet","path":"main.janet"},"files":\#(files),"permissions":[{"kind":"\#(kind)"}]}"#

      XCTAssertThrowsError(try ControllerDescriptor.parse(Data(package.utf8))) { error in
        XCTAssertTrue("\(error)".contains("a controller package cannot declare \(kind)"))
      }
    }
  }

  /// Catches a menu bar declaration that needs pane control, or one that a package or a driver may
  /// hold. A script file declares it alone, and the refusal for any other program says that kind of
  /// program cannot use the menu bar yet.
  func testMenuBarNeedsNoPaneControlAndNoPackageOrDriverMayDeclareIt() throws {
    let declaration = try parse(#"{"kind":"menu-bar"}"#)

    XCTAssertEqual(try declaration.requested(inputFolder: nil), [.menuBar])
    XCTAssertEqual(ControllerPermissionPlacement.places(of: "menu-bar"), [.file, .store])

    for place in [PermissionPlace.package, .driver, .driverStore] {
      XCTAssertTrue(
        ControllerPermissionPlacement.refusal(of: "menu-bar", in: place)?
          .contains("cannot use the menu bar yet") == true,
        "\(place)")
    }

    XCTAssertThrowsError(try parse(#"{"kind":"menu-bar","commands":[]}"#))
  }

  /// Catches the menu bar's commands read as the palette's, with keys, or past the bounds. A
  /// declaration lists its clickable commands under the kind, in the palette's entry shape with no
  /// keys. It needs no pane control, and the commands keep their order.
  func testMenuBarCommandsAreReadInTheEntryShapeWithNoKeysAndWithinTheBounds() throws {
    let declaration = try parse(
      #"{"kind":"menu-bar","commands":[{"name":"rerun","title":"Rerun"},{"name":"mode","title":"Watch Mode"}]}"#
    )
    let requested = try declaration.requested(inputFolder: nil)

    XCTAssertEqual(
      requested,
      [
        .menuBar([
          DeclaredCommand(name: "rerun", title: "Rerun"),
          DeclaredCommand(name: "mode", title: "Watch Mode"),
        ])
      ])
    XCTAssertFalse(declaration.declaresCommands, "the palette's check must not see these")
    XCTAssertTrue(
      refusal(#"{"kind":"menu-bar","commands":[{"name":"a","title":"A","keys":["right"]}]}"#)
        .contains("keys"))

    let many = (0...ControllerCommandSet.maxCommands).map { #"{"name":"c\#($0)","title":"C"}"# }
      .joined(separator: ",")

    XCTAssertTrue(
      refusal(#"{"kind":"menu-bar","commands":[\#(many)]}"#).contains("the most it takes is"))
    XCTAssertTrue(
      refusal(
        #"{"kind":"menu-bar","commands":[{"name":"a","title":"A"},{"name":"a","title":"B"}]}"#
      )
      .contains("declared twice"))
  }

  /// Catches a name that one kind refuses across both kinds, or a repeat inside the menu bar that
  /// passes. A name may sit under both kinds with its own title, and a name repeated within one
  /// kind is refused.
  func testANameMayBeDeclaredUnderBothKindsAndNotTwiceWithinOne() throws {
    let declaration = try parse(
      #"{"kind":"pane-control"},{"kind":"controller-commands","commands":[{"name":"next","title":"Next Slide","keys":["right"]}]},{"kind":"menu-bar","commands":[{"name":"next","title":"Next"}]}"#
    )
    let requested = try declaration.requested(inputFolder: nil)

    XCTAssertEqual(requested.count, 3)
    XCTAssertEqual(
      CommandDeclarers.current.declaredCommands(requested, in: .menuBar).map(\.title), ["Next"])
    XCTAssertEqual(
      CommandDeclarers.current.declaredCommands(requested, in: .palette).map(\.title),
      ["Next Slide"])
  }

  // MARK: The input file

  /// Catches the placement rule drifting. A script file declares input-file, a controller package
  /// and the store never do, and the folder kind belongs to the store alone, so no declaration of
  /// either shape may name it.
  func testInputFileIsDeclaredInAFileOnlyAndTheFolderKindInNoDeclaration() throws {
    let declaration = try parse(#"{"kind":"input-file"},{"kind":"pane-control"}"#)

    XCTAssertTrue(declaration.takesInputFile)
    XCTAssertEqual(ControllerPermissionPlacement.places(of: "input-file"), [.file])
    XCTAssertEqual(ControllerPermissionPlacement.places(of: "input-folder"), [.store])
    XCTAssertEqual(ControllerPermissionPlacement.places(of: "pane-control").count, 3)

    XCTAssertTrue(
      refusal(#"{"kind":"input-folder"}"#).contains("not a kind a declaration may name"))
    XCTAssertTrue(refusal(#"{"kind":"input-file","version":0}"#).contains("names a :version"))

    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#

    for kind in ["input-file", "input-folder"] {
      XCTAssertThrowsError(
        try ControllerDescriptor.parse(
          Data(
            #"{"format": 0, "id": "dev.uniterm.fixture.two", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [{"kind": "\#(kind)"}]}"#
              .utf8)), kind
      ) { error in
        let text = "\(error)"

        XCTAssertTrue(
          text.contains("cannot take an input file") || text.contains("not a kind a declaration"),
          text)
      }
    }
  }

  /// Catches a request that carries the declared mark, and a folder that is not a plain path. The
  /// request swaps the mark for the folder kind, so the mark never enters a review key or a store,
  /// and the mark and the folder must arrive together.
  func testTheRequestSwapsTheMarkForTheFolderAndTheTwoMustPair() throws {
    let declaration = try parse(#"{"kind":"input-file"},{"kind":"pane-control"}"#)
    let requested = try declaration.requested(inputFolder: "/Users/synthetic/talks")

    XCTAssertEqual(requested, [.paneControl, .inputFolder("/Users/synthetic/talks")])
    XCTAssertFalse(requested.contains(.inputFile))
    XCTAssertTrue(requested.allSatisfy { $0.kindName != "input-file" })

    XCTAssertThrowsError(try declaration.requested(inputFolder: nil))
    XCTAssertThrowsError(try parse(#"{"kind":"pane-control"}"#).requested(inputFolder: "/a"))

    for folder in [
      "", "a", "/a/", "/a/../b", "/a//b", "/a/./b", "/a\nb",
      "/" + String(repeating: "x", count: 1030),
    ] {
      XCTAssertThrowsError(try declaration.requested(inputFolder: folder), folder)
    }

    XCTAssertNoThrow(try declaration.requested(inputFolder: "/"))
  }

  /// Pins that a run that takes an input file stores the folder kind at edition 0 and never the
  /// input-file kind. A PDF or a folder joining the kind moves no edition, so no approval is asked
  /// again. It catches a request, review key, or stored approval that starts naming `input-file`,
  /// which would make a later edition move re-ask the user.
  func testAnInputFileRunStoresOnlyTheFolderKindAndAsksNobodyAgain() throws {
    XCTAssertEqual(ControllerPermissionEditions.current.edition(of: "input-file"), 0)
    XCTAssertEqual(ControllerPermissionEditions.current.edition(of: "input-folder"), 0)
    XCTAssertEqual(ControllerPermission.inputFile.edition, 0)

    let declaration = try parse(#"{"kind":"input-file"},{"kind":"pane-control"}"#)

    for folder in ["/Users/synthetic/talks", "/"] {
      let requested = try declaration.requested(inputFolder: folder)

      XCTAssertTrue(requested.allSatisfy { $0.kindName != "input-file" })
      XCTAssertEqual(
        requested.map(\.edition), [ControllerPermission.paneControl.edition, 0], folder)
    }
  }

  /// Catches a denial that two spellings of one folder escape. APFS keeps a name's spelling and
  /// compares without regard to normalization, and a case-insensitive volume also without regard to
  /// case. Different folders keep different keys.
  func testTheFolderComparisonKeyFoldsNormalizationAndCase() {
    let folding = PathComparison.alwaysFolding

    XCTAssertEqual(
      InputFolder.comparisonKey("/Users/me/Caf\u{E9}", using: folding),
      InputFolder.comparisonKey("/users/ME/cafe\u{301}", using: folding))
    XCTAssertEqual(
      InputFolder.comparisonKey("/a/\u{212A}", using: folding),
      InputFolder.comparisonKey("/A/k", using: folding))
    XCTAssertNotEqual(InputFolder.comparisonKey("/a/b"), InputFolder.comparisonKey("/a/b/c"))
    XCTAssertNotEqual(InputFolder.comparisonKey("/a/b"), InputFolder.comparisonKey("/a/c"))
  }

  // MARK: Declarations

  /// Catches a declaration read as something other than what it says: the header's ID and name,
  /// and each kind of permission with its scope.
  func testAValidDeclarationReadsEachKindAndTheHeader() throws {
    let declaration = try parse(
      """
      {"kind":"pane-control"},{"kind":"clipboard-read"},
      {"kind":"clipboard-write"},{"kind":"capability","name":"fs-read"},
      {"kind":"host-launch","executable":"/usr/bin/git","directory":"/Users/me/src",
       "environment":["PATH","HOME"]}
      """,
      header: #"{"id":"dev.example.tidy","name":"Tidy"}"#)

    XCTAssertEqual(declaration.id, "dev.example.tidy")
    XCTAssertEqual(declaration.name, "Tidy")
    XCTAssertEqual(declaration.capabilities, ["fs-read"])
    XCTAssertEqual(
      declaration.permissions,
      [
        .paneControl, .clipboardRead, .clipboardWrite, .capability("fs-read"),
        .hostLaunch(
          try HostLaunchScope(
            executable: "/usr/bin/git", directory: "/Users/me/src",
            environmentKeys: ["HOME", "PATH"])),
      ])

    let empty = try parse("")

    XCTAssertNil(empty.id)
    XCTAssertNil(empty.name)
    XCTAssertTrue(empty.permissions.isEmpty)
  }

  /// Catches a package and a file reading one permission list two ways. The same array goes
  /// through the descriptor's entry and the file's, and both return the same set.
  func testThePackageAndTheFileShareOnePermissionReader() throws {
    let text = """
      [{"kind":"pane-control"},{"kind":"capability","name":"fs-read"},
       {"kind":"clipboard-write"}]
      """
    let value = try StrictJSONReader.parse(Data(text.utf8), maxBytes: 4096)

    for subject in [ControllerPermissionReader.Subject.controller, .file] {
      XCTAssertEqual(
        try ControllerPermissionReader.read(
          value, allowsCapabilities: true, subject: subject),
        [.paneControl, .capability("fs-read"), .clipboardWrite])
    }

    for kind in ["ffi", "ffi-define", "ffi-jit", "ffi-use", "modules"] {
      let refused = try StrictJSONReader.parse(
        Data(#"[{"kind":"capability","name":"\#(kind)"}]"#.utf8), maxBytes: 4096)

      for subject in [ControllerPermissionReader.Subject.controller, .file] {
        XCTAssertThrowsError(
          try ControllerPermissionReader.read(
            refused, allowsCapabilities: true, subject: subject), kind
        ) { error in
          XCTAssertTrue("\(error)".contains("cannot declare \(kind)"), "\(error)")
        }
      }
    }
  }

  /// Catches a declaration that grants what a descriptor would refuse: an unknown kind or
  /// version, a kind listed twice, a native capability, and a field a kind does not take.
  func testEachBrokenPermissionIsRefusedWithAMessageNamingIt() {
    XCTAssertTrue(
      refusal(#"{"kind":"everything"}"#).contains(
        ":everything is not a permission kind"))
    XCTAssertTrue(
      refusal(#"{"kind":"pane-control","version":2}"#).contains(
        ":pane-control names a :version"))
    XCTAssertTrue(
      refusal(#"{"kind":"pane-control"},{"kind":"pane-control"}"#)
        .contains("pane-control is listed twice"))
    XCTAssertTrue(
      refusal(
        #"{"kind":"capability","name":"fs-read"},{"kind":"capability","name":"fs-read"}"#
      ).contains("capability is listed twice"))

    for native in ["ffi", "ffi-define", "ffi-jit", "ffi-use", "modules"] {
      XCTAssertTrue(
        refusal(#"{"kind":"capability","name":"\#(native)"}"#).contains(
          "a script file cannot declare \(native)"), native)
    }

    XCTAssertTrue(
      refusal(#"{"kind":"pane-control","name":"x"}"#).contains("takes no name"))
    XCTAssertTrue(
      refusal(#"{"kind":"pane-control","version":0}"#).contains(":pane-control names a :version"))
    XCTAssertTrue(
      refusal(#"{"kind":"pane-control","executable":"/x"}"#).contains(
        "only host-launch takes"))
  }

  /// Catches the same capability at two scopes being read as a repeat, and two host launches of
  /// one executable being read as two permissions. The duplicate key is the kind and its scope.
  func testTheDuplicateKeyIsTheKindAndItsScope() throws {
    let two = try parse(
      """
      {"kind":"capability","name":"fs-read"},
      {"kind":"capability","name":"fs-write"}
      """)

    XCTAssertEqual(two.capabilities, ["fs-read", "fs-write"])

    let launch = { (directory: String) in
      #"{"kind":"host-launch","executable":"/usr/bin/git","directory":"\#(directory)","environment":[]}"#
    }

    XCTAssertTrue(
      refusal("\(launch("/a")),\(launch("/b"))").contains("host-launch is listed twice"))
  }

  /// Catches a permission whose misspelled :kind reads as the header, and one that has no :kind at
  /// all. The message names the likely typo.
  func testAMisspelledKindIsNamedAsTheLikelyTypo() {
    let header = refusal(
      "", header: #"{"kynd":"pane-control","version":1}"#, typos: #"{"struct":1,"key":"kynd"}"#)

    XCTAssertTrue(header.contains("misspelled :kind"), header)
    XCTAssertTrue(header.contains(":kynd"), header)

    let later = refusal(
      #"{"kind":"pane-control"},{"kidn":"clipboard-read","version":1}"#,
      typos: #"{"struct":2,"key":"kidn"}"#)

    XCTAssertTrue(later.contains("permission 2 has no :kind"), later)
    XCTAssertTrue(later.contains(":kidn, which looks like a misspelled :kind"), later)

    let unrelated = refusal("", header: #"{"color":"red"}"#)

    // The hint comes from the command's reader. Without it the message does not guess.
    let unmarked = refusal("", header: #"{"kynd":"x"}"#)

    XCTAssertFalse(unmarked.contains("misspelled"), unmarked)

    XCTAssertTrue(unrelated.contains("takes only :id and :name"), unrelated)
    XCTAssertFalse(unrelated.contains("misspelled"), unrelated)
  }

  /// Catches a header that breaks a controller's ID or name rules, and text that is not a
  /// declaration at all.
  func testTheHeaderFollowsTheControllersIDAndNameRules() {
    XCTAssertTrue(refusal("", header: #"{"id":"Not An ID"}"#).contains("reverse domain name"))
    XCTAssertTrue(refusal("", header: #"{"name":" padded "}"#).contains("no edge spaces"))
    XCTAssertThrowsError(try FileDeclaration.parse("not json"))
    XCTAssertThrowsError(try FileDeclaration.parse(#"{"permissions":[],"extra":1}"#))
    XCTAssertThrowsError(try FileDeclaration.parse(#"{"permissions":[],"permissions":[]}"#))
    XCTAssertThrowsError(try FileDeclaration.parse(#"{"permissions":[3]}"#))
  }

  // MARK: The size cap

  private func write(_ text: String, named name: String = "script.janet") throws -> URL {
    let file = folder.appendingPathComponent(name)

    try Data(text.utf8).write(to: file)

    return file
  }

  /// Catches the cap being a different size from a packaged file's.
  func testTheCapMatchesAPackagedFilesCap() {
    XCTAssertEqual(DeclaredFileBytes.maxBytes, ControllerDescriptor.maxFileBytes)
  }

  /// Catches the begin's signature bound drifting from the signature reader's cap, which would send
  /// a `.sig` the reader refuses or refuse one it reads.
  func testTheBeginsSignatureBoundIsTheSignatureReadersCap() {
    XCTAssertEqual(ScriptProtocol.maxSignatureBytes, ControllerSignature.maxBytes)
  }

  /// Catches signing reading a script that a declared run would refuse: a link, a pipe, a folder,
  /// and a file over the cap. The signature is made over the bytes of the resolved file only.
  func testSigningReadsOnlyARegularFileWithinTheCap() throws {
    let source = try write("(print :one)\n")

    XCTAssertEqual(
      try DeclaredFileBytes.bytesForSigning(at: source.path), Data("(print :one)\n".utf8))

    let link = folder.appendingPathComponent("link.janet")

    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)

    XCTAssertThrowsError(try DeclaredFileBytes.bytesForSigning(at: link.path)) {
      XCTAssertTrue("\($0)".contains("is a link"), "\($0)")
    }

    let fifo = folder.appendingPathComponent("pipe")

    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)

    for path in [fifo.path, folder.path] {
      XCTAssertThrowsError(try DeclaredFileBytes.bytesForSigning(at: path)) {
        XCTAssertTrue("\($0)".contains("is not a regular file"), "\($0)")
      }
    }

    let big = folder.appendingPathComponent("big.janet")

    XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))

    let handle = try FileHandle(forWritingTo: big)

    try handle.truncate(atOffset: UInt64(DeclaredFileBytes.maxBytes) + 1)
    try handle.close()

    XCTAssertThrowsError(try DeclaredFileBytes.bytesForSigning(at: big.path)) {
      XCTAssertTrue("\($0)".contains("is over \(DeclaredFileBytes.maxBytes) bytes"), "\($0)")
    }
  }

  // MARK: Signatures

  private func sign(
    _ source: URL, as subject: ControllerSignature.Subject = .scriptFile,
    with key: InMemorySigningKey? = nil
  ) throws -> ControllerSignature {
    let signature = try ControllerSignature.sign(
      try Data(contentsOf: source), as: subject, with: try key ?? ControllerFixtures.signingKey())

    try signature.encoded().write(to: URL(fileURLWithPath: source.path + ".sig"))

    return signature
  }

  /// Catches a file signature that verifies where a package's does, and the other way round. The
  /// domain lines differ, so the same key over the same bytes gives two signatures that each verify
  /// for their own subject only.
  func testAFileSignatureNeverVerifiesAPackageAndAPackageSignatureNeverVerifiesAFile() throws {
    let bytes = Data("(declare-permissions {:id \"dev.example.a\"})\n".utf8)
    let key = try ControllerFixtures.signingKey()
    let file = try ControllerSignature.sign(bytes, as: .scriptFile, with: key)
    let package = try ControllerSignature.sign(descriptor: bytes, with: key)

    XCTAssertNotEqual(file.signature, package.signature)
    XCTAssertNoThrow(try file.verify(bytes, as: .scriptFile))
    XCTAssertNoThrow(try package.verify(descriptor: bytes))

    XCTAssertThrowsError(try file.verify(descriptor: bytes))
    XCTAssertThrowsError(try package.verify(bytes, as: .scriptFile)) { error in
      XCTAssertTrue("\(error)".contains("the file was changed"), "\(error)")
    }

    XCTAssertEqual(
      ControllerSignature.Subject.scriptFile.domain, Data("uniterm script file 1\n".utf8))
    XCTAssertEqual(
      ControllerSignature.Subject.descriptor.domain,
      Data("uniterm controller descriptor 1\n".utf8))
  }

  /// Catches a signature that is dropped on the way to the app, or read as another file's. The
  /// command sends the bytes of the `.sig` beside the file, and a file with none is unsigned. The
  /// fingerprint is the fixture key's, and the app verifies the signature over the bytes it
  /// received.
  func testTheCommandSendsTheSignatureBesideTheFileAndTheAppVerifiesItOverTheBytes() throws {
    let text = "(declare-permissions {:id \"dev.example.a\"})\n(print :ran)\n"
    let source = try write(text)

    XCTAssertNil(try DeclaredFileBytes.readSignature(besides: source.path))

    let signature = try sign(source)
    let sent = try XCTUnwrap(try DeclaredFileBytes.readSignature(besides: source.path))
    let verified = try DeclaredFileBytes.verify(signature: sent, over: Data(text.utf8))

    XCTAssertEqual(verified, signature)
    XCTAssertEqual(verified.keyFingerprint, ControllerFixtures.Hello.keyFingerprint)
  }

  /// Catches a present `.sig` that falls back to an unsigned file. Each way a signature can be
  /// wrong refuses the file: edited bytes, a package's signature, text that is not a signature, a
  /// signature over the cap, a link, and a folder. The command refuses what it cannot read, and the
  /// app refuses what does not verify over the bytes it received.
  func testASignatureThatDoesNotReadOrVerifyRefusesTheFile() throws {
    let source = try write("(declare-permissions {:id \"dev.example.a\"})\n(print :one)\n")
    let sidecar = URL(fileURLWithPath: source.path + ".sig")
    let edited = Data("(declare-permissions {:id \"dev.example.a\"})\n(print :two)\n".utf8)

    func assertVerifyRefused(saying fragment: String, line: UInt = #line) throws {
      let sent = try XCTUnwrap(try DeclaredFileBytes.readSignature(besides: source.path))

      XCTAssertThrowsError(try DeclaredFileBytes.verify(signature: sent, over: edited), line: line)
      {
        guard case ControllerPackageError.fileSignature = $0 else {
          return XCTFail("not a file-signature error: \($0)", line: line)
        }

        XCTAssertTrue("\($0)".contains(fragment), "\($0)", line: line)
      }
    }

    func assertReadRefused(saying fragment: String, line: UInt = #line) {
      XCTAssertThrowsError(try DeclaredFileBytes.readSignature(besides: source.path), line: line) {
        guard case ControllerPackageError.fileSignature = $0 else {
          return XCTFail("not a file-signature error: \($0)", line: line)
        }

        XCTAssertTrue("\($0)".contains(fragment), "\($0)", line: line)
      }
    }

    _ = try sign(source)
    try assertVerifyRefused(saying: "the file was changed after it was signed")

    _ = try sign(source, as: .descriptor)
    try assertVerifyRefused(saying: "the file was changed after it was signed")

    try Data("not json".utf8).write(to: sidecar)
    try assertVerifyRefused(saying: "the file's .sig")

    try Data().write(to: sidecar)
    try assertVerifyRefused(saying: "the file's .sig")

    try Data(repeating: 0x20, count: ControllerSignature.maxBytes + 1).write(to: sidecar)
    assertReadRefused(saying: "is over \(ControllerSignature.maxBytes) bytes")

    try FileManager.default.removeItem(at: sidecar)

    let elsewhere = try write("{}", named: "elsewhere.sig")

    try FileManager.default.createSymbolicLink(at: sidecar, withDestinationURL: elsewhere)
    assertReadRefused(saying: "is a link")

    try FileManager.default.removeItem(at: elsewhere)
    assertReadRefused(saying: "is a link")

    try FileManager.default.removeItem(at: sidecar)
    try FileManager.default.createDirectory(at: sidecar, withIntermediateDirectories: false)
    assertReadRefused(saying: "is not a regular file")
  }

  /// Catches a signature accepted for bytes it does not cover. The app verifies over the bytes it
  /// received, so a command that sent a signature of one file with the bytes of another is refused,
  /// and a `.sig` of no bytes is refused rather than read as unsigned.
  func testASignatureOverOtherBytesIsRefusedAndAnEmptyOneIsNotUnsigned() throws {
    let signed = Data("(declare-permissions {:id \"dev.example.a\"})\n(print :one)\n".utf8)
    let other = Data("(declare-permissions {:id \"dev.example.a\"})\n(print :two)\n".utf8)
    let signature = try ControllerSignature.sign(
      signed, as: .scriptFile, with: try ControllerFixtures.signingKey())
    let sent = signature.encoded()

    XCTAssertNoThrow(try DeclaredFileBytes.verify(signature: sent, over: signed))
    XCTAssertThrowsError(try DeclaredFileBytes.verify(signature: sent, over: other)) {
      XCTAssertTrue("\($0)".contains("the file was changed"), "\($0)")
    }
    XCTAssertThrowsError(try DeclaredFileBytes.verify(signature: Data(), over: signed))
  }
}
