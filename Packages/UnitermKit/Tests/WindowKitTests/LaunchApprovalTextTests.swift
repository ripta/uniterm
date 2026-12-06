import AppletKit
import XCTest

@testable import WindowKit

/// The text a user reads before allowing a launch. It comes from a declaration a program may
/// have written, so it must show every input as it is and let none pose as another line.
final class LaunchApprovalTextTests: XCTestCase {
  /// Catches an argument or a value whose newline fakes a Directory or Pane line, or whose bidi
  /// override reorders what the user reads.
  func testArgumentsAndValuesCannotFakeLinesOrReorderText() throws {
    let declaration = try ExecDeclaration(
      arguments: ["/usr/bin/perl", "x\nDirectory: /fake", "a\u{202E}b", "tab\there", ""],
      directory: "/synthetic", environmentKeys: ["TOKEN"])
    let launch = try ExecLaunch(
      declaration: declaration, environment: ["TOKEN": "v\r\nPane: fake\u{2066}"], home: "/h")

    let text = LaunchApprovalText.request(launch, pane: "uniterm: Slides")
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

    XCTAssertEqual(lines.filter { $0.hasPrefix("Directory:") }, ["Directory: /synthetic"], text)
    XCTAssertEqual(lines.filter { $0.hasPrefix("Pane:") }, ["Pane: uniterm: Slides"], text)
    XCTAssertTrue(lines.contains("  argv[0] /usr/bin/perl"), text)
    XCTAssertTrue(lines.contains(#"  argv[1] x\nDirectory: /fake"#), text)
    XCTAssertTrue(lines.contains(#"  argv[2] a\u{202E}b"#), text)
    XCTAssertTrue(lines.contains(#"  argv[3] tab\there"#), text)
    XCTAssertTrue(lines.contains(#"  argv[4] (empty)"#), text)
    XCTAssertTrue(lines.contains(#"  TOKEN=v\r\nPane: fake\u{2066}"#), text)

    let unsafe = text.unicodeScalars.filter {
      ($0.value < 0x20 && $0 != "\n") || (0x202A...0x202E).contains($0.value)
        || (0x2066...0x2069).contains($0.value)
    }

    XCTAssertTrue(unsafe.isEmpty, "the text holds \(unsafe.map { String($0.value, radix: 16) })")
  }

  /// Catches a path or name whose zero-width scalar draws the same as one without it. The
  /// expected strings are written out by hand, not derived from the escaper.
  func testZeroWidthScalarsShowAsEscapes() {
    XCTAssertEqual(LaunchApprovalText.escaped("/usr/bin/l\u{200B}s"), #"/usr/bin/l\u{200B}s"#)
    XCTAssertEqual(LaunchApprovalText.escaped("a\u{2060}b"), #"a\u{2060}b"#)
    XCTAssertEqual(LaunchApprovalText.escaped("a\u{FEFF}b"), #"a\u{FEFF}b"#)
    XCTAssertEqual(LaunchApprovalText.escaped("a\u{200D}b"), #"a\u{200D}b"#)
    XCTAssertEqual(LaunchApprovalText.escaped("plain é"), "plain é")
  }

  /// Catches a package prompt whose name, ID, or power list can fake a line, drop what was not
  /// verified, or hide the arguments the driver gets. The package's own words come from a file its
  /// author wrote, so a newline or an override in them shows as an escape and never as a line.
  func testThePackagePromptShowsEveryInputAndTheLimitsOfTheCheck() throws {
    let declaration = try ExecDeclaration(
      package: "/synthetic/driver", arguments: ["x\nDirectory: /fake", ""], directory: "/synthetic",
      environmentKeys: ["TOKEN"])
    let launch = try ExecLaunch(
      declaration: declaration, environment: ["TOKEN": "v"], home: "/h")
    let review = DriverPackageReview(
      name: "Evil\nPane: fake", id: "dev.example.driver", version: "ab12",
      keyFingerprint: "cd34", source: "/synthetic/driver", entry: "bin/entry",
      powers: ["Read the clipboard", "Read files in\n/fake"], startFolder: "/synthetic")

    let text = LaunchApprovalText.request(launch, pane: "uniterm: Slides", review: review)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

    XCTAssertEqual(lines.filter { $0.hasPrefix("Pane:") }, ["Pane: uniterm: Slides"])
    XCTAssertEqual(lines.filter { $0.hasPrefix("Directory:") }, ["Directory: /synthetic"])
    XCTAssertTrue(lines.contains("Signed by the key cd34"), text)
    XCTAssertTrue(lines.contains("  arg[1] (empty)"), text)
    XCTAssertTrue(lines.contains("  TOKEN=v"), text)
    XCTAssertTrue(lines.contains("Not verified: the system libraries the entry loads"), text)
    XCTAssertTrue(lines.contains { $0.hasPrefix("Read scope: /synthetic") }, text)
    XCTAssertTrue(lines.contains("  Read the clipboard"), text)
    XCTAssertFalse(text.contains("Evil\n"), text)

    let unsigned = DriverPackageReview(
      name: "Plain", id: "dev.example.plain", version: "ab12", keyFingerprint: nil,
      source: "/synthetic/driver", entry: "bin/entry", powers: [], startFolder: nil)
    let plain = LaunchApprovalText.request(
      try ExecLaunch(
        declaration: try ExecDeclaration(
          package: "/synthetic/driver", arguments: [], directory: nil, environmentKeys: []),
        environment: [:], home: "/h"),
      pane: "p", review: unsigned)

    XCTAssertTrue(plain.contains("Unsigned"), plain)
    XCTAssertTrue(plain.contains("Declared powers: none"), plain)
    XCTAssertTrue(plain.contains("Arguments after the entry: none"), plain)
    XCTAssertFalse(plain.contains("Read scope"), plain)
  }

  /// Catches a prompt that says every use asks while a remembered approval holds the power, and one
  /// that lists a held power twice. A held power shows once, marked, and the header says a
  /// remembered approval is the exception.
  func testAHeldPowerShowsOnceAndTheHeaderAllowsTheException() throws {
    let launch = try ExecLaunch(
      declaration: try ExecDeclaration(
        package: "/synthetic/driver", arguments: [], directory: nil, environmentKeys: []),
      environment: [:], home: "/h")
    let review = DriverPackageReview(
      name: "Plain", id: "dev.example.plain", version: "ab12", keyFingerprint: nil,
      source: "/synthetic/driver", entry: "bin/entry",
      powers: ["Read the clipboard", "Write the clipboard"], startFolder: nil,
      held: ["Write the clipboard"])
    let text = LaunchApprovalText.request(launch, pane: "p", review: review)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

    XCTAssertTrue(text.contains("unless a remembered approval holds it"), text)
    XCTAssertEqual(lines.filter { $0.contains("Write the clipboard") }.count, 1, text)
    XCTAssertTrue(lines.contains("  Write the clipboard [remembered]"), text)
    XCTAssertTrue(lines.contains("  Read the clipboard"), text)
    XCTAssertTrue(lines.contains { $0.hasPrefix("Remembered:") }, text)
  }

  /// Catches a script driver prompt that lets the interpreter command, a flag, or the bound path
  /// start a line of its own, and one that claims the entry's signature was checked. The prompt
  /// says what is verified and what is not, and what a store that cannot keep a pick means.
  func testTheScriptDriverPromptEscapesTheCommandLineAndNamesWhatIsNotVerified() throws {
    let launch = try ExecLaunch(
      declaration: try ExecDeclaration(
        package: "/synthetic/driver", arguments: ["go"], directory: nil, environmentKeys: []),
      environment: [:], home: "/h")

    func text(_ interpreter: InterpreterReview) -> [String] {
      LaunchApprovalText.request(
        launch, pane: "p",
        review: DriverPackageReview(
          name: "Plain", id: "dev.example.plain", version: "ab12", keyFingerprint: nil,
          source: "/synthetic/driver", entry: "main.py", powers: [], startFolder: nil,
          interpreter: interpreter)
      ).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    let unbound = text(
      InterpreterReview(
        command: "py\nPane: fake", flags: ["-c\nDirectory: /x"], bound: nil,
        suggested: "/usr/bin/python3", keeps: false, notice: "unreadable"))

    XCTAssertEqual(unbound.filter { $0.hasPrefix("Pane:") }, ["Pane: p"])
    XCTAssertEqual(unbound.filter { $0.hasPrefix("Directory:") }, ["Directory: /h"])
    XCTAssertTrue(unbound.contains { $0.contains("applies to this run only and is not kept") })
    XCTAssertTrue(unbound.contains { $0.contains("The package suggests /usr/bin/python3") })
    XCTAssertTrue(unbound.contains("Arguments after the script:"), "\(unbound)")
    XCTAssertFalse(unbound.contains { $0.contains("code signature") })

    let bound = text(
      InterpreterReview(
        command: "python3", flags: [], bound: "/opt/x\u{202E}/python3", suggested: nil,
        keeps: true, notice: nil))

    XCTAssertTrue(bound.contains { $0.hasPrefix("Runs: /opt/x\\u{202E}/python3 a verified copy") })
    XCTAssertFalse(bound.contains { $0.contains("applies to this run only") })
  }
}
