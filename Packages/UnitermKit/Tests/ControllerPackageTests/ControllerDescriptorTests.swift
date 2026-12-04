import ControllerTestSupport
import CryptoKit
import Foundation
import SourceAccess
import XCTest

@testable import ControllerPackage

/// The descriptor and signature formats as the shared reader holds them. The app's admission and
/// the helper's signer and loader read through the same code, and their own suites hold the same
/// fixtures, so a reader that drifts fails in every place it is used.
final class ControllerDescriptorTests: XCTestCase {
  /// Catches a reader that misreads a field of the shared fixture, or computes a version digest
  /// over anything but the exact bytes.
  func testTheSharedFixtureReadsAsShasumAndTheSignerComputed() throws {
    let package = ControllerFixtures.package("janet-hello")
    let bytes = try Data(contentsOf: package.appendingPathComponent("controller.json"))
    let descriptor = try ControllerDescriptor.parse(bytes)

    XCTAssertEqual(descriptor.id, ControllerFixtures.Hello.id)
    XCTAssertEqual(descriptor.name, ControllerFixtures.Hello.name)
    XCTAssertEqual(descriptor.entryKind, .janet)
    XCTAssertEqual(descriptor.entryPath, ControllerFixtures.Hello.entry)
    XCTAssertEqual(descriptor.files.mapValues(\.hex), ControllerFixtures.Hello.files)
    XCTAssertEqual(descriptor.permissions, ControllerFixtures.Hello.permissions)
    XCTAssertEqual(descriptor.versionHex, ControllerFixtures.Hello.version)

    let signature = try Data(contentsOf: package.appendingPathComponent("controller.sig"))
    let verified = try VerifiedController(descriptorBytes: bytes, signatureBytes: signature)

    XCTAssertEqual(
      verified.identity,
      ControllerIdentity(
        controllerID: ControllerFixtures.Hello.id, version: ControllerFixtures.Hello.version,
        keyFingerprint: ControllerFixtures.Hello.keyFingerprint))
  }

  /// Catches a reader that accepts any of the shared bad descriptors, or refuses one for a reason
  /// other than its fault.
  func testEverySharedBadDescriptorIsRefusedForItsOwnFault() throws {
    for (name, reason) in ControllerFixtures.rejected {
      let bytes = try ControllerFixtures.descriptor(name)

      XCTAssertThrowsError(try ControllerDescriptor.parse(bytes), name) { error in
        XCTAssertTrue(
          "\(error)".contains(reason), "\(name): \(error) does not say \"\(reason)\"")
      }
    }
  }

  /// Catches a signature check that passes a descriptor changed after signing, one signed by
  /// another key, or a signature file whose fields were swapped.
  func testABadSignatureOrAnotherKeyNeverVerifies() throws {
    let package = ControllerFixtures.package("janet-hello")
    let bytes = try Data(contentsOf: package.appendingPathComponent("controller.json"))
    let signatureBytes = try Data(contentsOf: package.appendingPathComponent("controller.sig"))
    let signature = try ControllerSignature.parse(signatureBytes)

    XCTAssertNoThrow(try signature.verify(descriptor: bytes))

    var changed = bytes

    changed[changed.index(changed.startIndex, offsetBy: 40)] ^= 0x01

    XCTAssertThrowsError(try signature.verify(descriptor: changed))

    let other = InMemorySigningKey()
    let otherSignature = try ControllerSignature.sign(descriptor: bytes, with: other)

    XCTAssertNoThrow(try otherSignature.verify(descriptor: bytes))
    XCTAssertNotEqual(otherSignature.keyFingerprint, ControllerFixtures.Hello.keyFingerprint)

    let swapped = ControllerSignature(publicKey: other.publicKey, signature: signature.signature)

    XCTAssertThrowsError(try swapped.verify(descriptor: bytes))
  }

  /// Catches a package whose signature fails and that is read as unsigned instead, which would let
  /// anyone strip a broken signature's meaning and keep the files.
  func testAPresentSignatureThatFailsNeverFallsBackToUnsigned() throws {
    let bytes = try Data(
      contentsOf: ControllerFixtures.package("janet-hello").appendingPathComponent(
        "controller.json"))
    let other = try ControllerSignature.sign(
      descriptor: Data("{}".utf8), with: try ControllerFixtures.signingKey())

    XCTAssertThrowsError(
      try VerifiedController(descriptorBytes: bytes, signatureBytes: other.encoded()))
    XCTAssertThrowsError(
      try VerifiedController(descriptorBytes: bytes, signatureBytes: Data("not json".utf8)))
    XCTAssertNil(try VerifiedController(descriptorBytes: bytes, signatureBytes: nil).signature)
  }

  /// Catches a signer whose output the reader cannot read back, or reads with another key.
  func testTheSignersFileReadsBackWithTheFixtureKey() throws {
    let key = try ControllerFixtures.signingKey()
    let bytes = Data("synthetic descriptor bytes".utf8)
    let signature = try ControllerSignature.sign(descriptor: bytes, with: key)
    let read = try ControllerSignature.parse(signature.encoded())

    XCTAssertEqual(read, signature)
    XCTAssertEqual(read.publicKey.base64EncodedString(), ControllerFixtures.Hello.publicKeyBase64)
    XCTAssertEqual(read.keyFingerprint, ControllerFixtures.Hello.keyFingerprint)
    XCTAssertNoThrow(try read.verify(descriptor: bytes))
  }

  /// Catches base64 with two spellings, such as one with its padding dropped, which would give
  /// one signature two file forms.
  func testASignatureFileMustUseCanonicalBase64() throws {
    let text = """
      {"format": 1, "algorithm": "ed25519", "public-key": "\
      GjTE9SBNzwk+HDRp0PxFl+e6xqDoT2wvZfyLtkicUoQ", "signature": "AA=="}
      """

    XCTAssertThrowsError(try ControllerSignature.parse(Data(text.utf8))) { error in
      XCTAssertTrue("\(error)".contains("canonical base64"), "\(error)")
    }
  }

  /// Catches strict JSON that lets an escape, a surrogate, or a number spell a value two ways.
  func testStrictJSONRefusesAmbiguousSpellings() {
    let refused = [
      #"{"a": "\ud800"}"#, #"{"a": "\u0000"}"#, #"{"a": 01}"#, #"{"a": -01}"#, #"{"a": 1.}"#,
      #"{"a": 1e}"#, #"{"a": -}"#, #"{"a": tru}"#, #"{"a": nul}"#, #"{"a": "x"} x"#,
      #"[[[[[[[[[1]]]]]]]]]"#, "{\"a\": \"\u{01}\"}",
    ]

    for text in refused {
      XCTAssertThrowsError(try StrictJSONReader.parse(Data(text.utf8), maxBytes: 1024), text)
    }

    XCTAssertEqual(
      try StrictJSONReader.parse(Data(#"{"a": "😀", "b": [1, 23]}"#.utf8), maxBytes: 64),
      .object([("a", .string("\u{1F600}")), ("b", .array([.integer(1), .integer(23)]))]))
  }

  /// Catches a widened reader that reads a boolean, null, negative, fraction, or exponent as the
  /// integer case, or an integer outside the controller domain as one. A reader that matches
  /// `integer` must never see them.
  func testStrictJSONGivesEachNewValueKindItsOwnCase() throws {
    func value(_ text: String) throws -> StrictJSON {
      try StrictJSONReader.parse(Data(text.utf8), maxBytes: 1024)
    }

    XCTAssertEqual(try value("true"), .boolean(true))
    XCTAssertEqual(try value("false"), .boolean(false))
    XCTAssertEqual(try value("null"), .null)
    XCTAssertEqual(try value("999999999"), .integer(999_999_999))
    XCTAssertEqual(try value("0"), .integer(0))

    for text in ["-1", "-0", "1.0", "0.5", "1e2", "1E+2", "2.5e-3", "1000000000"] {
      XCTAssertEqual(try value(text), .number(text), text)
    }
  }

  /// Catches a widened reader that lets a descriptor, a signature, or a format 1 policy file
  /// accept a value kind it refused before. Each holds the new kinds where an integer, a string,
  /// or an unknown field would sit.
  func testControllerFormatsStillRefuseTheNewValueKinds() {
    let hash = String(repeating: "a", count: 64)

    for extra in ["true", "null", "-1", "0.5", "1e2"] {
      let descriptors = [
        #"{"format": \#(extra), "id": "dev.uniterm.fixture.x", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": {"main.janet": "sha256:\#(hash)"}, "permissions": []}"#,
        #"{"format": 0, "id": "dev.uniterm.fixture.x", "name": \#(extra), "entry": {"kind": "janet", "path": "main.janet"}, "files": {"main.janet": "sha256:\#(hash)"}, "permissions": []}"#,
        #"{"format": 0, "id": "dev.uniterm.fixture.x", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": {"main.janet": "sha256:\#(hash)"}, "permissions": [], "flag": \#(extra)}"#,
        #"{"format": 0, "id": "dev.uniterm.fixture.x", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": {"main.janet": \#(extra)}, "permissions": []}"#,
      ]

      for text in descriptors {
        XCTAssertThrowsError(try ControllerDescriptor.parse(Data(text.utf8)), text)
      }

      let signature =
        #"{"format": \#(extra), "algorithm": "ed25519", "public-key": "AA==", "signature": "AA=="}"#

      XCTAssertThrowsError(try ControllerSignature.parse(Data(signature.utf8)), signature)
    }
  }

  /// Catches a reader that needs a permission's version, drops a kind, or reads a kind at an
  /// edition other than this build's. A descriptor names each kind alone, and every kind reads at
  /// edition 0.
  func testEveryPermissionKindReadsFromItsKindAloneAtEditionZero() throws {
    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#
    let descriptor = try ControllerDescriptor.parse(
      Data(
        #"{"format": 0, "id": "dev.uniterm.fixture.two", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [{"kind": "pane-control"}, {"kind": "capability", "name": "fs-read"}, {"kind": "clipboard-read"}, {"kind": "clipboard-write"}, {"kind": "host-launch", "executable": "/usr/bin/true", "directory": "/tmp", "environment": ["TOKEN", "A_KEY"]}]}"#
          .utf8))

    XCTAssertTrue(descriptor.permissions.allSatisfy { $0.edition == 0 })
    XCTAssertEqual(
      descriptor.permissions,
      [
        .paneControl, .capability("fs-read"), .clipboardRead, .clipboardWrite,
        .hostLaunch(
          try HostLaunchScope(
            executable: "/usr/bin/true", directory: "/tmp", environmentKeys: ["A_KEY", "TOKEN"])),
      ])
  }

  /// Catches a reader that takes a permission's version after the reset, whatever the number. A
  /// permission always means what the running uniterm says, so a version in a descriptor is an
  /// author's mistake that the reader names.
  func testAPermissionThatNamesAVersionIsRefusedByName() {
    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#

    for version in ["0", "1", "2"] {
      XCTAssertThrowsError(
        try ControllerDescriptor.parse(
          Data(
            #"{"format": 0, "id": "dev.uniterm.fixture.two", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [{"kind": "ask-user", "version": \#(version)}]}"#
              .utf8)), version
      ) { error in
        XCTAssertTrue("\(error)".contains("ask-user permission names a version"), "\(error)")
      }
    }
  }

  /// Catches a path-read permission read without its scope, with a scope that is not plain, listed
  /// twice, or given fields of another kind. The scope is its own type, so a host launch's
  /// directory field is not accepted in its place.
  func testPathReadTakesAPlainListOfDirectoriesAndNothingElse() throws {
    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#

    func parse(_ permission: String) throws -> ControllerDescriptor {
      try ControllerDescriptor.parse(
        Data(
          #"{"format": 0, "id": "dev.uniterm.fixture.read", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [\#(permission)]}"#
            .utf8))
    }

    let good = try parse(
      #"{"kind": "path-read", "directories": ["/work/b", "/work/a"]}"#)

    XCTAssertEqual(
      good.permissions, [.pathRead(try ReadScope(directories: ["/work/a", "/work/b"]))])

    for (bad, expected) in [
      (#"{"kind": "path-read"}"#, "needs a list of directories"),
      (#"{"kind": "path-read", "directories": []}"#, "1 to"),
      (#"{"kind": "path-read", "directories": ["rel"]}"#, "absolute paths"),
      (#"{"kind": "path-read", "directories": ["/a/../b"]}"#, "absolute paths"),
      (#"{"kind": "path-read", "directories": ["/a", "/a"]}"#, "twice"),
      (#"{"kind": "path-read", "directories": [3]}"#, "string"),
      (#"{"kind": "path-read", "directory": "/a"}"#, "only host-launch"),
      (#"{"kind": "path-read", "version": 2, "directories": ["/a"]}"#, "names a version"),
      (#"{"kind": "pane-control", "directories": ["/a"]}"#, "only path-read"),
      (
        #"{"kind": "path-read", "directories": ["/a"]}, {"kind": "path-read", "directories": ["/b"]}"#,
        "listed twice"
      ),
    ] {
      XCTAssertThrowsError(try parse(bad), bad) { error in
        XCTAssertTrue("\(error)".contains(expected), "\(error) does not say \(expected)")
      }
    }
  }

  /// Catches an older descriptor format that still reads. Format 1 and format 2 descriptors are
  /// refused by their format, whatever they hold.
  func testAnOlderDescriptorFormatIsRefusedByItsFormat() {
    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#

    for format in [1, 2] {
      XCTAssertThrowsError(
        try ControllerDescriptor.parse(
          Data(
            #"{"format": \#(format), "id": "dev.uniterm.fixture.read", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [{"kind": "path-read", "directories": ["/a"]}]}"#
              .utf8)), "\(format)"
      ) { error in
        XCTAssertTrue(
          "\(error)".contains("format \(format) is not one this uniterm reads"), "\(error)")
      }
    }
  }

  /// Catches an edition table that drops a kind or moves a kind it should not. Browser read,
  /// browser script, and browser navigation are at edition 1, since page events joined the first,
  /// running script joined the second, and page settings joined the third. Pane capture is at
  /// edition 2, since the capture calls joined it and PDF output and find in page joined it next.
  /// Browser cookies is at edition 1, since its commands joined it. Browser input is at edition 2,
  /// since script run with a user's activation joined it. Browser network read and browser
  /// emulation are at edition 0, since each starts with one command. Every
  /// other kind is at edition 0, since none has gained a part yet, and a kind the table lacks reads as unknown.
  func testEveryKindIsAtItsEditionAndAnUnknownKindIsRefused() throws {
    XCTAssertEqual(ControllerDescriptor.format, 0)
    XCTAssertEqual(
      ControllerPermissionEditions.current.kinds,
      [
        "pane-control", "capability", "clipboard-read", "clipboard-write", "host-launch",
        "path-read", "browser-navigation", "browser-read", "browser-script", "browser-input",
        "browser-cookies", "pane-capture", "browser-network-read", "browser-emulation",
        "browser-console", "browser-network-control", "browser-debug", "browser-inspector-raw",
        "ask-user", "input-file", "input-folder", "controller-commands", "pane-zoom", "window-open",
        "window-placement", "driver-commands",
      ])

    for kind in ControllerPermissionEditions.current.kinds {
      XCTAssertEqual(
        ControllerPermissionEditions.current.edition(of: kind),
        [
          "browser-read": 1, "browser-script": 1, "browser-navigation": 1, "browser-cookies": 1,
          "browser-input": 2, "pane-capture": 2, "browser-network-read": 1,
        ][kind] ?? 0, kind)
    }

    XCTAssertNil(ControllerPermissionEditions.current.edition(of: "path-reading"))
    XCTAssertEqual(ControllerPermission.askUser.edition, 0)
    XCTAssertEqual(ControllerPermission.askUser.kindName, "ask-user")

    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#

    XCTAssertThrowsError(
      try ControllerDescriptor.parse(
        Data(
          #"{"format": 0, "id": "dev.uniterm.fixture.read", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [{"kind": "path-reading", "directories": ["/a"]}]}"#
            .utf8))
    ) { error in
      XCTAssertTrue("\(error)".contains("is not one this uniterm knows"), "\(error)")
    }
  }

  /// Catches a reader that grows a kind's edition without the descriptor changing. A reader given
  /// a grown table reads the same descriptor at the new edition.
  func testAnInjectedEditionTableMovesTheEditionOfWhatTheReaderReturns() throws {
    let grown = ControllerPermissionEditions(["pane-control": 1, "ask-user": 0])
    let value = try StrictJSONReader.parse(
      Data(#"[{"kind": "pane-control"}, {"kind": "ask-user"}]"#.utf8), maxBytes: 1024)
    let read = try ControllerPermissionReader.read(
      value, allowsCapabilities: false, editions: grown)

    XCTAssertEqual(
      read,
      [ControllerPermission(.paneControl, edition: 1), ControllerPermission(.askUser, edition: 0)])
  }

  /// Catches the browser kinds failing to read from their kind alone.
  func testBrowserKindsReadFromTheirKindAlone() throws {
    let descriptor = try ControllerDescriptor.parse(
      try ControllerFixtures.descriptor(ControllerFixtures.formatZeroBrowser))

    XCTAssertEqual(descriptor.permissions, [.paneControl, .browserNavigation, .browserRead])
  }

  /// Catches a new kind that does not read from its name alone, one that takes a field or a
  /// version, or a kind listed twice. A permission that names a version refuses the whole
  /// descriptor, as UTERM-063 sets for every kind.
  func testTheBrowserScriptInputCookiesAndCaptureKindsReadFromTheirNameAlone() throws {
    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#

    func descriptor(_ permissions: String) -> Data {
      Data(
        #"{"format": 0, "id": "dev.uniterm.fixture.web", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [\#(permissions)]}"#
          .utf8)
    }

    let names = [
      "browser-script", "browser-input", "browser-cookies", "pane-capture", "browser-network-read",
      "browser-emulation", "browser-console", "browser-network-control", "browser-debug",
      "browser-inspector-raw",
    ]
    let all = names.map { #"{"kind": "\#($0)"}"# }.joined(separator: ",")

    XCTAssertEqual(
      try ControllerDescriptor.parse(descriptor(all)).permissions,
      [
        .browserScript, .browserInput, .browserCookies, .paneCapture, .browserNetworkRead,
        .browserEmulation, .browserConsole, .browserNetworkControl, .browserDebug,
        .browserInspectorRaw,
      ])

    for name in names {
      for extra in [#", "version": 0"#, #", "name": "x""#, #", "directories": ["/a"]"#] {
        XCTAssertThrowsError(
          try ControllerDescriptor.parse(descriptor(#"{"kind": "\#(name)"\#(extra)}"#)),
          "\(name)\(extra)"
        )
      }

      XCTAssertThrowsError(
        try ControllerDescriptor.parse(descriptor(#"{"kind": "\#(name)"},{"kind": "\#(name)"}"#)),
        "\(name) twice"
      ) { error in
        XCTAssertTrue("\(error)".contains("is listed twice"), "\(error)")
      }

      XCTAssertThrowsError(
        try ControllerDescriptor.parse(descriptor(#"{"kind": "\#(name)", "version": 0}"#))
      ) { error in
        XCTAssertTrue("\(error)".contains("names a version"), "\(error)")
      }
    }

    XCTAssertEqual(ControllerPermission.paneCapture.kindName, "pane-capture")
    XCTAssertEqual(ControllerPermission.browserNetworkRead.kindName, "browser-network-read")
    XCTAssertEqual(ControllerPermission.browserEmulation.kindName, "browser-emulation")
    XCTAssertEqual(ControllerPermission.browserConsole.kindName, "browser-console")
    XCTAssertEqual(ControllerPermission.browserConsole.edition, 0)
    XCTAssertEqual(ControllerPermission.browserConsole.kind.scopeName, "")
    XCTAssertEqual(
      ControllerPermission.browserNetworkControl.kindName, "browser-network-control")
    XCTAssertEqual(ControllerPermission.browserNetworkControl.edition, 0)
    XCTAssertEqual(ControllerPermission.browserNetworkControl.kind.scopeName, "")
    XCTAssertEqual(ControllerPermission.browserScript.edition, 1)
    XCTAssertEqual(ControllerPermission.browserInput.edition, 2)
    XCTAssertEqual(ControllerPermission.browserNetworkRead.edition, 1)
    XCTAssertEqual(ControllerPermission.browserEmulation.edition, 0)
  }

  /// Catches the ask power reading a scope or a name that it silently accepts. It has no scope
  /// field, so a field on it is a mistake the reader names.
  func testAskUserTakesNoScope() throws {
    let files = #"{"main.janet": "sha256:\#(String(repeating: "a", count: 64))"}"#

    func descriptor(permission: String) -> Data {
      Data(
        #"{"format": 0, "id": "dev.uniterm.fixture.ask", "name": "X", "entry": {"kind": "janet", "path": "main.janet"}, "files": \#(files), "permissions": [{"kind": "ask-user"\#(permission)}]}"#
          .utf8)
    }

    XCTAssertEqual(
      try ControllerDescriptor.parse(descriptor(permission: "")).permissions, [.askUser])

    for extra in [#", "name": "x""#, #", "directories": ["/a"]"#, #", "executable": "/bin/ls""#] {
      XCTAssertThrowsError(try ControllerDescriptor.parse(descriptor(permission: extra)), extra)
    }
  }

  /// Catches the shared valid descriptors failing to load.
  func testTheSharedValidDescriptorsLoad() throws {
    let all = try ControllerDescriptor.parse(
      try ControllerFixtures.descriptor(ControllerFixtures.formatZero))
    let browser = try ControllerDescriptor.parse(
      try ControllerFixtures.descriptor(ControllerFixtures.formatZeroBrowser))

    XCTAssertEqual(all.permissions.count, 5)
    XCTAssertEqual(browser.permissions, [.paneControl, .browserNavigation, .browserRead])
  }

  // MARK: Driver packages

  private static let digest = String(repeating: "a", count: 64)

  /// A native descriptor with the extra fields, files, and permissions the test names.
  private func driverDescriptor(
    extra: String = #", "role": "driver""#, permissions: String = "",
    files: String = #""bin/entry": "sha256:\#(digest)""#, entry: String = "bin/entry",
    kind: String = "native"
  ) -> Data {
    Data(
      #"{"format": 0, "id": "dev.uniterm.fixture.driver", "name": "Driver", "entry": {"kind": "\#(kind)", "path": "\#(entry)"}, "files": {\#(files)}, "permissions": [\#(permissions)]\#(extra)}"#
        .utf8)
  }

  /// Catches a descriptor with no role that stops reading as a controller, and a driver role that
  /// reads as one. Every other field of a driver reads as the author wrote it.
  func testARoleDefaultsToControllerAndADriverCarriesItsFields() throws {
    XCTAssertEqual(try ControllerDescriptor.parse(driverDescriptor(extra: "")).role, .controller)

    let driver = try ControllerDescriptor.parse(
      driverDescriptor(
        extra:
          #", "role": "driver", "environment": ["B_KEY", "A_KEY"], "skip": ["node_modules", ".git"], "read-start-folder": true"#,
        permissions: #"{"kind": "clipboard-write"}, {"kind": "driver-commands"}"#))

    XCTAssertEqual(driver.role, .driver)
    XCTAssertEqual(driver.environmentKeys, ["A_KEY", "B_KEY"])
    XCTAssertEqual(driver.skipFolders, [".git", "node_modules"])
    XCTAssertTrue(driver.readsStartFolder)
    XCTAssertEqual(driver.permissions, [.clipboardWrite, ControllerPermission(.driverCommands)])

    XCTAssertThrowsError(try ControllerDescriptor.parse(driverDescriptor(extra: #", "role": "x""#)))
  }

  /// Catches a driver that declares a power only a controller holds, and a controller that declares
  /// a driver's. A driver acts for one pane, so pane control and host launch are refused by name.
  func testADriverDeclaresDriverPowersAndAControllerDoesNot() throws {
    for refused in [
      #"{"kind": "pane-control"}"#, #"{"kind": "host-launch"}"#, #"{"kind": "window-open"}"#,
    ] {
      XCTAssertThrowsError(
        try ControllerDescriptor.parse(driverDescriptor(permissions: refused)), refused
      ) { error in
        XCTAssertTrue("\(error)".contains("a driver package cannot declare"), "\(error)")
      }
    }

    for allowed in [
      #"{"kind": "clipboard-read"}"#, #"{"kind": "pane-capture"}"#, #"{"kind": "browser-read"}"#,
      #"{"kind": "path-read", "directories": ["/work"]}"#,
    ] {
      XCTAssertNoThrow(
        try ControllerDescriptor.parse(driverDescriptor(permissions: allowed)), allowed)
    }

    XCTAssertThrowsError(
      try ControllerDescriptor.parse(
        driverDescriptor(extra: "", permissions: #"{"kind": "driver-commands"}"#)))
  }

  /// Catches a driver entry that is not native, and fields that only a driver may carry showing up
  /// on a controller.
  func testDriverOnlyFieldsAndANativeEntryAreEnforced() throws {
    XCTAssertThrowsError(
      try ControllerDescriptor.parse(
        driverDescriptor(
          files: #""main.janet": "sha256:\#(Self.digest)""#, entry: "main.janet", kind: "janet"))
    ) { error in
      XCTAssertTrue("\(error)".contains("must be native"), "\(error)")
    }

    for extra in [
      #", "environment": ["A"]"#, #", "read-start-folder": true"#,
    ] {
      XCTAssertThrowsError(try ControllerDescriptor.parse(driverDescriptor(extra: extra)), extra)
    }

    XCTAssertThrowsError(
      try ControllerDescriptor.parse(
        driverDescriptor(extra: #", "role": "driver", "read-start-folder": false"#)))
  }

  /// Catches an environment list that names a loader key, repeats a key, or holds a malformed one.
  /// A DYLD_ key would load code the package never listed.
  func testTheEnvironmentListRefusesLoaderKeysAndMalformedOnes() throws {
    for keys in [
      #"["DYLD_INSERT_LIBRARIES"]"#, #"["A", "A"]"#, #"["1A"]"#, #"["A-B"]"#, #"[""]"#,
    ] {
      XCTAssertThrowsError(
        try ControllerDescriptor.parse(
          driverDescriptor(extra: #", "role": "driver", "environment": \#(keys)"#)), keys)
    }
  }

  /// Catches a skip list that is not folder names, and a listed file that lies in a skipped folder,
  /// which would be a file the signer and the copy both leave out.
  func testSkipNamesArePlainAndNoListedFileLiesInASkippedFolder() throws {
    for names in [#"["a/b"]"#, #"["."]"#, #"[".."]"#, #"[""]"#, #"["x", "x"]"#] {
      XCTAssertThrowsError(
        try ControllerDescriptor.parse(
          driverDescriptor(extra: #", "role": "driver", "skip": \#(names)"#)), names)
    }

    XCTAssertThrowsError(
      try ControllerDescriptor.parse(
        driverDescriptor(
          extra: #", "role": "driver", "skip": ["vendor"]"#,
          files: #""bin/entry": "sha256:\#(Self.digest)", "vendor/x": "sha256:\#(Self.digest)""#))
    ) { error in
      XCTAssertTrue("\(error)".contains("which the descriptor skips"), "\(error)")
    }
  }

  /// Catches a path check that refuses a leading underscore, which package managers write, and one
  /// that lets a leading dot or hyphen through.
  func testAPathMayStartWithAnUnderscoreButNotADotOrHyphen() throws {
    for path in ["_vendor/a", "a/_b", "_main"] {
      XCTAssertNoThrow(try ControllerDescriptor.checkPath(path), path)
    }

    for path in [".hidden", "a/.b", "-a", "a/-b", "", "a//b", "../a"] {
      XCTAssertThrowsError(try ControllerDescriptor.checkPath(path), path)
    }
  }
}
