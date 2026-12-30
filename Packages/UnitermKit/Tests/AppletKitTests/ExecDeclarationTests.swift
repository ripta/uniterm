import XCTest

@testable import AppletKit

/// The exec launch context as a declaration states it, and as one launch resolves it.
final class ExecDeclarationTests: XCTestCase {
  /// Catches a declaration that takes a relative program or directory, a shell-only name, or a
  /// key that is not a variable name.
  func testADeclarationRefusesWhatIsNotLiteralAndAbsolute() {
    let bad: [([String], String?, [String], ExecDeclarationError)] = [
      ([], nil, [], .noProgram),
      (["perl", "x"], nil, [], .relativeProgram("perl")),
      (["/usr/bin/perl"], "work", [], .relativeDirectory("work")),
      (["/usr/bin/perl"], nil, ["1BAD"], .badKey("1BAD")),
      (["/usr/bin/perl"], nil, ["A=B"], .badKey("A=B")),
      (["/usr/bin/perl", "a\0b"], nil, [], .nulByte),
    ]

    for (arguments, directory, keys, error) in bad {
      XCTAssertThrowsError(
        try ExecDeclaration(arguments: arguments, directory: directory, environmentKeys: keys)
      ) { XCTAssertEqual($0 as? ExecDeclarationError, error) }
    }
  }

  /// Catches a launch that runs with a declared key unset, takes a value the declaration does not
  /// name, or runs anywhere but the declared directory or home.
  func testALaunchNeedsEveryDeclaredValueAndNoOther() throws {
    let declaration = try ExecDeclaration(
      arguments: ["/usr/bin/true"], directory: nil, environmentKeys: ["TOKEN", "TOKEN"])

    XCTAssertEqual(declaration.environmentKeys, ["TOKEN"])

    XCTAssertThrowsError(try ExecLaunch(declaration: declaration, environment: [:], home: "/h")) {
      XCTAssertEqual($0 as? ExecDeclarationError, .missingValue("TOKEN"))
    }

    XCTAssertThrowsError(
      try ExecLaunch(
        declaration: declaration, environment: ["TOKEN": "x", "MORE": "y"], home: "/h")
    ) { XCTAssertEqual($0 as? ExecDeclarationError, .undeclaredValue("MORE")) }

    XCTAssertEqual(
      try ExecLaunch(declaration: declaration, environment: ["TOKEN": "x"], home: "/h").directory,
      "/h")
  }

  /// Catches a package declaration that reads as a bare executable, one that takes a relative
  /// folder, and a loader key that reaches a spawn. The package folder and the arguments after the
  /// entry are kept apart from the executable.
  func testAPackageDeclarationNamesAFolderAndRefusesLoaderKeysAndRelativePaths() throws {
    let declaration = try ExecDeclaration(
      package: "/work/driver", arguments: ["--flag"], directory: "/work",
      environmentKeys: ["B", "A"])

    XCTAssertEqual(declaration.package, "/work/driver")
    XCTAssertNil(declaration.executable)
    XCTAssertEqual(declaration.arguments, ["--flag"])
    XCTAssertEqual(declaration.environmentKeys, ["A", "B"])
    XCTAssertEqual(declaration.programName, "driver")
    XCTAssertNotEqual(
      declaration,
      try ExecDeclaration(arguments: ["/work/driver"], directory: "/work", environmentKeys: ["A"]))

    XCTAssertEqual(
      try ExecDeclaration(
        package: "/work/driver", arguments: [], directory: nil, environmentKeys: []
      ).arguments, [])

    let bad: [(String, [String], ExecDeclarationError)] = [
      ("", [], .noProgram), ("driver", [], .relativeProgram("driver")),
      ("/work/driver", ["DYLD_INSERT_LIBRARIES"], .loaderKey("DYLD_INSERT_LIBRARIES")),
      ("/work/driver", ["OK", "DYLD_X"], .loaderKey("DYLD_X")),
    ]

    for (package, keys, error) in bad {
      XCTAssertThrowsError(
        try ExecDeclaration(package: package, arguments: [], directory: nil, environmentKeys: keys)
      ) { XCTAssertEqual($0 as? ExecDeclarationError, error) }
    }
  }

  /// Catches a program, a package, or a directory in `/` that starts with a combining mark refused
  /// as relative.
  func testAMarkedNameInTheRootIsAbsolute() {
    XCTAssertNoThrow(
      try ExecDeclaration(
        arguments: ["/\u{301}x"], directory: "/\u{301}d", environmentKeys: []))
    XCTAssertNoThrow(
      try ExecDeclaration(
        package: "/\u{301}p", arguments: [], directory: nil, environmentKeys: []))
  }

  /// Catches a resolution that cuts by characters. An absolute path gets the start folder before
  /// it, and a `.` before a marked name stays.
  func testALaunchResolvesAMarkedNameAtTheSlashByte() throws {
    let launch = try ExecLaunch(
      declaration: ExecDeclaration(
        arguments: ["/usr/bin/true"], directory: "/w", environmentKeys: []),
      environment: [:], home: "/h")

    let resolved = [launch.resolving("/\u{301}x"), launch.resolving("./\u{301}b")]

    XCTAssertEqual(
      resolved.map { Array($0.utf8) }, [Array("/\u{301}x".utf8), Array("/w/\u{301}b".utf8)])
  }
}
