import Darwin
import Foundation
import ScriptWire
import XCTest

@testable import ScriptHost

/// The installer's file-system work, against a fake bundle and a fake home in a temporary folder.
/// The save panel that picks the place is UI and is not covered here.
///
/// They prove that the link points into the bundle and is never a copy, that an existing link is
/// replaced, that a file or a folder is refused and left alone, and that a folder off the usual
/// path is reported with the exact line that adds it, for each shell. They cannot prove how the
/// panel passes a place to the installer, or that the line works in a real shell.
final class ScriptCommandInstallerTests: XCTestCase {
  private var root: URL!
  private var home: URL!
  private var command: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ut-\(UUID().uuidString.prefix(8))", isDirectory: true)
    home = root.appendingPathComponent("home", isDirectory: true)
    command = ScriptCommandInstaller.command(in: root.appendingPathComponent("uniterm.app"))

    try FileManager.default.createDirectory(
      at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

    try Data("#!/bin/sh\n".utf8).write(to: command)

    XCTAssertEqual(chmod(command.path, 0o755), 0)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  private func installer() -> ScriptCommandInstaller {
    ScriptCommandInstaller(command: command, home: home)
  }

  private func destination(_ link: URL) throws -> String {
    try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
  }

  /// Catches an install that copies the command, links to the wrong place, or fails when the
  /// folder is missing. The default folder is made, and the link leads to the bundle's command.
  /// It is under the home, so the note says to add it, with the line.
  func testInstallCreatesTheFolderAndALinkIntoTheBundle() throws {
    let tool = installer()
    let link = tool.defaultDirectory.appendingPathComponent("uniterm")

    XCTAssertFalse(FileManager.default.fileExists(atPath: tool.defaultDirectory.path))

    let installed = try tool.install(at: link)

    XCTAssertEqual(try destination(link), command.path)
    XCTAssertFalse(installed.replaced)
    XCTAssertFalse(installed.onPath)
    XCTAssertTrue(installed.message.contains("Installed"), installed.message)
    XCTAssertTrue(installed.message.contains("PATH"), installed.message)
    XCTAssertTrue(
      installed.message.contains("export PATH=\"$HOME/.local/bin:$PATH\""), installed.message)
  }

  /// Catches an install that fails over an older link, or that leaves a moment with no command. A
  /// link to a moved bundle is replaced by one to this bundle.
  func testInstallReplacesAnExistingSymlink() throws {
    let tool = installer()
    let link = tool.defaultDirectory.appendingPathComponent("uniterm")

    try FileManager.default.createDirectory(
      at: tool.defaultDirectory, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: link.path, withDestinationPath: "/old/uniterm.app/Contents/Helpers/uniterm")

    let installed = try tool.install(at: link)

    XCTAssertEqual(try destination(link), command.path)
    XCTAssertTrue(installed.replaced)
    XCTAssertTrue(installed.message.contains("Updated"), installed.message)

    let leftovers = try FileManager.default.contentsOfDirectory(atPath: tool.defaultDirectory.path)

    XCTAssertEqual(leftovers, ["uniterm"], "the install left a temporary link behind")
  }

  /// Catches an install that overwrites a user's own file or folder. Both are refused with a
  /// message that names the place, and neither is touched.
  func testInstallRefusesARegularFileOrAFolderAndLeavesItAlone() throws {
    let tool = installer()
    let bin = tool.defaultDirectory

    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)

    let file = bin.appendingPathComponent("uniterm")

    try Data("mine".utf8).write(to: file)

    XCTAssertThrowsError(try tool.install(at: file)) { error in
      XCTAssertEqual(
        error as? ScriptCommandInstaller.InstallError, .occupied(file.path, kind: "a file"))
      XCTAssertTrue("\(error)".contains(file.path))
    }

    XCTAssertEqual(try Data(contentsOf: file), Data("mine".utf8))

    let folder = bin.appendingPathComponent("folder", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

    XCTAssertThrowsError(try tool.install(at: folder)) { error in
      XCTAssertEqual(
        error as? ScriptCommandInstaller.InstallError, .occupied(folder.path, kind: "a folder"))
    }

    var isDirectory: ObjCBool = false

    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory))
    XCTAssertTrue(isDirectory.boolValue)
  }

  /// Catches an install that links to a command the bundle does not hold, which would leave a
  /// dangling link that the user could not tell from a working one.
  func testInstallRefusesWhenTheBundleHasNoCommand() throws {
    try FileManager.default.removeItem(at: command)

    let link = installer().defaultDirectory.appendingPathComponent("uniterm")

    XCTAssertThrowsError(try installer().install(at: link)) { error in
      XCTAssertEqual(
        error as? ScriptCommandInstaller.InstallError, .commandMissing(command.path))
    }

    XCTAssertFalse(FileManager.default.fileExists(atPath: link.path))
  }

  /// Catches a folder off the usual path going unmentioned. The message says so and names the
  /// folder. A usual folder says nothing.
  func testInstallTellsTheUserWhenTheFolderIsNotOnTheUsualPath() throws {
    let tool = installer()
    let odd = root.appendingPathComponent("elsewhere", isDirectory: true)
    let installed = try tool.install(at: odd.appendingPathComponent("uniterm"))

    XCTAssertFalse(installed.onPath)
    XCTAssertTrue(installed.message.contains("not one of the usual folders"), installed.message)
    XCTAssertTrue(installed.message.contains(odd.path), installed.message)

    let usual = ScriptCommandInstaller.Installed(
      link: URL(fileURLWithPath: "/usr/local/bin/uniterm"), replaced: false, onPath: true,
      pathLines: [])

    XCTAssertFalse(usual.message.contains("PATH"), usual.message)
  }

  /// Catches a home folder that is still treated as usual. The user's `~/bin` gets the note and
  /// the exact line, the same as `~/.local/bin`, and the note says the line is for a folder that
  /// may not be on the path yet.
  func testBothHomeFoldersGetTheNoteWithTheirExactLine() throws {
    let tool = installer()

    for (folder, line) in [
      ("bin", "export PATH=\"$HOME/bin:$PATH\""),
      (".local/bin", "export PATH=\"$HOME/.local/bin:$PATH\""),
    ] {
      let dir = home.appendingPathComponent(folder, isDirectory: true)
      let installed = try tool.install(at: dir.appendingPathComponent("uniterm"))

      XCTAssertFalse(installed.onPath, folder)
      XCTAssertTrue(installed.message.contains(line), installed.message)
      XCTAssertTrue(installed.message.contains("If it is not already on your PATH"), folder)
    }
  }

  /// Catches the usual list keeping a folder under the home, which a fresh account does not have
  /// on its path.
  func testTheUsualFoldersHoldNoHomeFolder() {
    let folders = installer().usualPathFolders

    XCTAssertFalse(folders.isEmpty)
    XCTAssertTrue(folders.allSatisfy { !$0.hasPrefix(home.path) }, "\(folders)")
    XCTAssertTrue(folders.contains("/usr/local/bin"))
  }

  /// Catches a line that names the wrong file for a shell, or gives a fish user no fish line. zsh
  /// and bash always get an export in their own files. fish adds `fish_add_path`.
  func testEachShellGetsItsLineInItsFile() {
    let folder = "/Users/me/.local/bin"
    let export = "export PATH=\"$HOME/.local/bin:$PATH\""

    func lines(_ shell: String?) -> [String] {
      ScriptCommandInstaller.pathLines(folder: folder, home: "/Users/me", shell: shell)
        .map { "\($0.file) \($0.text)" }
    }

    let plain = ["~/.zshrc \(export)", "~/.bash_profile \(export)"]
    let fish = "~/.config/fish/config.fish fish_add_path \"$HOME/.local/bin\""

    XCTAssertEqual(lines(nil), plain)
    XCTAssertEqual(lines("/bin/zsh"), plain)
    XCTAssertEqual(lines("/bin/bash"), plain)
    XCTAssertEqual(lines("/opt/homebrew/bin/fish"), plain + [fish])
    XCTAssertEqual(lines("/usr/bin/fishy"), plain)
  }

  /// Catches the shell reaching the note through the installer, and a folder outside the home
  /// being written as it is.
  func testTheNoteForFishAndForAFolderOutsideTheHome() throws {
    let tool = ScriptCommandInstaller(command: command, home: home, shell: "/usr/local/bin/fish")
    let odd = root.appendingPathComponent("elsewhere", isDirectory: true)
    let installed = try tool.install(at: odd.appendingPathComponent("uniterm"))
    let folder = odd.standardizedFileURL.path

    XCTAssertTrue(
      installed.message.contains("fish_add_path \"\(folder)\""), installed.message)
    XCTAssertTrue(
      installed.message.contains("export PATH=\"\(folder):$PATH\""), installed.message)
  }

  /// Catches a folder name that breaks out of double quotes getting a line that runs it as shell
  /// code. Such a folder gets a note that asks the user to add it, and no line.
  func testAFolderThatDoubleQuotesDoNotKeepLiteralGetsNoLine() throws {
    for name in ["a\"b", "a\\b", "a$b", "a`b", "a\nb", "a:b", "a!b"] {
      let folder = home.appendingPathComponent(name, isDirectory: true).path

      XCTAssertEqual(
        ScriptCommandInstaller.pathLines(folder: folder, home: home.path, shell: "fish"), [], name)
    }

    let odd = home.appendingPathComponent("a$b", isDirectory: true)
    let installed = try installer().install(at: odd.appendingPathComponent("uniterm"))

    XCTAssertFalse(installed.onPath)
    XCTAssertFalse(installed.message.contains("export"), installed.message)
    XCTAssertTrue(installed.message.contains("add it in your shell's startup file"))
  }

  /// Catches the installer and the app disagreeing about where the bundle's command is.
  func testTheCommandLivesInTheHelpersFolderOfTheBundle() {
    XCTAssertEqual(
      ScriptCommandInstaller.command(in: URL(fileURLWithPath: "/Applications/uniterm.app")).path,
      "/Applications/uniterm.app/Contents/Helpers/uniterm")
  }

  /// Catches a file that appears in an empty place after the installer looked. The place is claimed
  /// with an exclusive rename, so the user's file is never replaced, and its bytes survive.
  func testAFileThatAppearsInAnEmptyPlaceIsNeverReplaced() throws {
    var tool = installer()
    let link = tool.defaultDirectory.appendingPathComponent("uniterm")

    try FileManager.default.createDirectory(
      at: tool.defaultDirectory, withIntermediateDirectories: true)

    tool.beforeCommit = { try? Data("mine".utf8).write(to: link) }

    XCTAssertThrowsError(try tool.install(at: link)) { error in
      XCTAssertEqual(
        error as? ScriptCommandInstaller.InstallError, .occupied(link.path, kind: "a file"))
    }

    XCTAssertEqual(try Data(contentsOf: link), Data("mine".utf8))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: tool.defaultDirectory.path), ["uniterm"],
      "the install left its temporary link behind")
  }

  /// Catches a symlink that the user swaps for a file after the installer looked. The swap takes
  /// the file out and the installer puts it back, so the file is intact and the install is refused.
  func testAFileThatReplacesASymlinkAfterTheLookIsPutBack() throws {
    var tool = installer()
    let link = tool.defaultDirectory.appendingPathComponent("uniterm")

    try FileManager.default.createDirectory(
      at: tool.defaultDirectory, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/old")

    tool.beforeCommit = {
      try? FileManager.default.removeItem(at: link)
      try? Data("mine".utf8).write(to: link)
    }

    XCTAssertThrowsError(try tool.install(at: link)) { error in
      XCTAssertEqual(
        error as? ScriptCommandInstaller.InstallError, .occupied(link.path, kind: "a file"))
    }

    XCTAssertEqual(try Data(contentsOf: link), Data("mine".utf8))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: tool.defaultDirectory.path), ["uniterm"])
  }

  /// Catches a link to a translocated or read-only app, which would dangle once the app quits. The
  /// install is refused with a message to move uniterm, and no link is made.
  func testInstallRefusesAnAppThatRunsFromAPlaceThatWillNotLast() throws {
    let moved = root.appendingPathComponent("AppTranslocation/ABC/d/uniterm.app")
    let translocated = ScriptCommandInstaller.command(in: moved)

    try FileManager.default.createDirectory(
      at: translocated.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: command, to: translocated)

    let link = installer().defaultDirectory.appendingPathComponent("uniterm")

    for tool in [
      ScriptCommandInstaller(command: translocated, home: home),
      ScriptCommandInstaller(command: command, home: home, isReadOnly: { _ in true }),
    ] {
      XCTAssertThrowsError(try tool.install(at: link)) { error in
        guard case .unstableLocation = error as? ScriptCommandInstaller.InstallError else {
          return XCTFail("\(error)")
        }

        XCTAssertTrue("\(error)".contains("Applications"), "\(error)")
      }
    }

    XCTAssertFalse(FileManager.default.fileExists(atPath: link.path))
    XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
  }

  /// Catches a folder under the home written in full, since its name starts with a combining mark.
  func testAMarkedFolderUnderTheHomeIsWrittenFromHome() {
    let lines = ScriptCommandInstaller.pathLines(
      folder: "/Users/me/\u{301}bin", home: "/Users/me", shell: nil)

    XCTAssertEqual(lines.first?.text, "export PATH=\"$HOME/\u{301}bin:$PATH\"")
  }

  /// Catches a translocated app read as stable, since the folder below `AppTranslocation` starts
  /// with a combining mark.
  func testATranslocatedFolderWithAMarkedNameIsUnstable() {
    let tool = ScriptCommandInstaller(
      command: URL(fileURLWithPath: "/x/AppTranslocation/\u{301}u/uniterm", isDirectory: false),
      home: home, isReadOnly: { _ in false })

    XCTAssertTrue(tool.runsFromAnUnstableLocation)
  }
}
