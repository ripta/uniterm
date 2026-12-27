import Synchronization
import XCTest

@testable import FileExplorerApplet

/// What the pane says about a folder it cannot list, and which refusals name a System Settings
/// switch. These cannot show that macOS refuses a folder. Only a built app on a real Mac does.
final class FolderProblemTests: XCTestCase {
  private func message(_ failure: Int32, settingApplies: Bool = false) -> String {
    FolderProblem(failure: failure, settingApplies: settingApplies).message(folder: "/s/f")
  }

  /// Catches a refusal that offers a retry or names a setting that was never seen, and an ordinary
  /// permission failure passing for macOS's refusal.
  func testEachFailureSaysWhatItIs() {
    XCTAssertEqual(message(ENOENT), "\u{201C}/s/f\u{201D} cannot be found.")
    XCTAssertEqual(message(EPERM), "macOS has not allowed uniterm to read \u{201C}/s/f\u{201D}.")
    XCTAssertEqual(
      message(EPERM, settingApplies: true),
      "macOS has not allowed uniterm to read \u{201C}/s/f\u{201D}. You can allow it in "
        + "System Settings, Privacy & Security, Files and Folders.")
    XCTAssertEqual(
      message(EACCES, settingApplies: true),
      "\u{201C}/s/f\u{201D} could not be read: Permission denied.")
    XCTAssertEqual(
      message(ENOTDIR), "\u{201C}/s/f\u{201D} could not be read: Not a directory.")
  }

  /// Catches a setting named for a folder that has no switch there, and none named for Desktop,
  /// Documents, Downloads, what they hold, or a network volume, however the path spells them.
  func testOnlyTheFoldersWithASwitchNameOne() throws {
    let home = try makeRealFolder()
    let manager = FileManager.default

    for name in ["Desktop", "Documents/inner", "Downloads", "Library/Mail", "Desktopish"] {
      try manager.createDirectory(atPath: "\(home)/\(name)", withIntermediateDirectories: true)
    }
    try manager.createSymbolicLink(
      atPath: "\(home)/shortcut", withDestinationPath: "\(home)/Documents")

    func holds(_ path: String, local: Bool = true) -> Bool {
      FilesAndFolders.holds(path, home: home, isLocal: { _ in local })
    }

    for name in ["Desktop", "Documents", "Downloads", "Documents/inner", "shortcut/inner"] {
      XCTAssertTrue(holds("\(home)/\(name)"), name)
    }

    for name in ["Library/Mail", "Desktopish", "Library"] {
      XCTAssertFalse(holds("\(home)/\(name)"), name)
    }

    XCTAssertFalse(holds(home))
    XCTAssertFalse(holds("/synthetic/nowhere"))
    XCTAssertTrue(holds("/synthetic/share", local: false))
    XCTAssertTrue(FilesAndFolders.isOnLocalVolume(home))
    XCTAssertTrue(FilesAndFolders.isOnLocalVolume("/synthetic/nowhere"))
  }

  /// Catches the setting named for what is under the user's Library when the home folder is on a
  /// network volume. Such a folder may have no switch there.
  func testNothingUnderTheLibraryNamesTheSetting() throws {
    let home = try makeRealFolder()
    let manager = FileManager.default

    for name in ["Library/Mail", "Libraryish"] {
      try manager.createDirectory(atPath: "\(home)/\(name)", withIntermediateDirectories: true)
    }
    try manager.createSymbolicLink(
      atPath: "\(home)/mail", withDestinationPath: "\(home)/Library/Mail")

    func holds(_ path: String) -> Bool {
      FilesAndFolders.holds(path, home: home, isLocal: { _ in false })
    }

    for name in ["Library", "Library/Mail", "mail"] {
      XCTAssertFalse(holds("\(home)/\(name)"), name)
    }

    XCTAssertTrue(holds("\(home)/Libraryish"))
    XCTAssertTrue(holds(home))
  }

  /// Catches the question asked on the main thread, asked for a failure that is no refusal, or its
  /// answer dropped on the way to the pane.
  func testARefusedListingCarriesWhetherASwitchExists() async {
    for (failure, asked) in [(EPERM, ["/synthetic/f"]), (EACCES, []), (ENOENT, [])] {
      let log = AskedPaths()
      let lister = FolderLister(
        read: { _, _, _ in failure },
        settingApplies: { path in
          log.add(path)
          return true
        })

      var last: FolderSnapshot?
      for await snapshot in lister.list("/synthetic/f").snapshots { last = snapshot }

      XCTAssertEqual(last?.settingApplies, failure == EPERM)
      XCTAssertEqual(log.paths, asked)
      XCTAssertFalse(log.onMainThread)
    }
  }
}

private final class AskedPaths: Sendable {
  private let state = Mutex<(paths: [String], onMain: Bool)>(([], false))

  var paths: [String] { state.withLock { $0.paths } }
  var onMainThread: Bool { state.withLock { $0.onMain } }

  func add(_ path: String) {
    let main = Thread.isMainThread

    state.withLock {
      $0.paths.append(path)
      if main { $0.onMain = true }
    }
  }
}

extension FolderProblemTests {
  /// Catches a setting named from a repaired real path, which is another path.
  func testARealPathThatIsNotUTF8NamesNoSettingByItsRepair() throws {
    let home = try makeRealFolder()

    try FileManager.default.createDirectory(
      atPath: "\(home)/Documents", withIntermediateDirectories: true)

    let real = Array("\(home)/Documents/a".utf8) + [0xFF]

    XCTAssertFalse(
      FilesAndFolders.holds(
        "\(home)/elsewhere", home: home, isLocal: { _ in true }, reading: { _ in real }))
  }
}
