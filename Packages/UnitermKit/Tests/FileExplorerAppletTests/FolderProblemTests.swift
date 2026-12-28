import LookupPool
import LookupTestSupport
import LookupWire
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
  func testOnlyTheFoldersWithASwitchNameOne() async throws {
    let home = try makeRealFolder()
    let manager = FileManager.default

    for name in ["Desktop", "Documents/inner", "Downloads", "Library/Mail", "Desktopish"] {
      try manager.createDirectory(atPath: "\(home)/\(name)", withIntermediateDirectories: true)
    }
    try manager.createSymbolicLink(
      atPath: "\(home)/shortcut", withDestinationPath: "\(home)/Documents")

    for name in ["Desktop", "Documents", "Downloads", "Documents/inner", "shortcut/inner"] {
      let holds = await holds("\(home)/\(name)", home: home)
      XCTAssertTrue(holds, name)
    }

    for path in [
      "\(home)/Library/Mail", "\(home)/Desktopish", "\(home)/Library", home, "/synthetic/nowhere",
    ] {
      let holds = await holds(path, home: home)
      XCTAssertFalse(holds, path)
    }

    let onAShare = await holds("/synthetic/share", home: home, isLocal: false)
    XCTAssertTrue(onAShare)
  }

  /// Catches the setting named for what is under the user's Library when the home folder is on a
  /// network volume. Such a folder may have no switch there.
  func testNothingUnderTheLibraryNamesTheSetting() async throws {
    let home = try makeRealFolder()
    let manager = FileManager.default

    for name in ["Library/Mail", "Libraryish"] {
      try manager.createDirectory(atPath: "\(home)/\(name)", withIntermediateDirectories: true)
    }
    try manager.createSymbolicLink(
      atPath: "\(home)/mail", withDestinationPath: "\(home)/Library/Mail")

    for name in ["Library", "Library/Mail", "mail"] {
      let holds = await holds("\(home)/\(name)", home: home, isLocal: false)
      XCTAssertFalse(holds, name)
    }

    for path in ["\(home)/Libraryish", home] {
      let holds = await holds(path, home: home, isLocal: false)
      XCTAssertTrue(holds, path)
    }
  }

  /// Catches a setting guessed at when a folder could not be checked.
  func testAFolderThatCannotBeCheckedNamesNoSetting() async {
    let looking = LookupPool.fake(
      FakeLookups(list: { _, _, _ in 0 }, info: { _, _ in .failure(.posix(EIO)) }), isLocal: false)

    let holds = await FilesAndFolders.holds(
      LookupPath("/synthetic/share")!, home: "/synthetic/home", looking: looking)

    XCTAssertFalse(holds)
  }

  /// Catches a volume that the mount table does not have taken for a network one, which would name
  /// a setting on a guess.
  func testAVolumeTheMountTableDoesNotHaveCountsAsLocal() async {
    let local = await holds("/synthetic/elsewhere", home: "/synthetic/home", isLocal: nil)
    let remote = await holds("/synthetic/elsewhere", home: "/synthetic/home", isLocal: false)

    XCTAssertFalse(local)
    XCTAssertTrue(remote)
  }

  /// Catches a refusal held back, or shown with a setting, while the drive that the question looks
  /// at does not answer.
  func testAQuestionThatTakesLongerThanASecondNamesNoSetting() async {
    let parked = ParkedRead()
    defer { parked.release() }

    let delays = Mutex<[Duration]>([])
    let bound = Mutex<(@Sendable () -> Void)?>(nil)
    let scheduled = expectation(description: "the question was given a bound")
    let lister = FolderLister(
      read: { _, _, _ in EPERM },
      info: { path, _ in
        parked.park()
        return .success(FakeLookups.folder(path))
      },
      schedule: { delay, body in
        delays.withLock { $0.append(delay) }
        bound.withLock { $0 = body }
        scheduled.fulfill()

        return {}
      })
    let listed = Task {
      var last: FolderSnapshot?

      for await snapshot in lister.list("/synthetic/f").snapshots { last = snapshot }

      return last
    }

    let isParked = await parked.waitUntilParked()
    XCTAssertTrue(isParked)

    await fulfillment(of: [scheduled], timeout: 5)
    bound.withLock { $0 }?()
    let last = await listed.value

    XCTAssertEqual(delays.withLock { $0 }, [.seconds(1)])
    XCTAssertEqual(last?.state, .failed(EPERM))
    XCTAssertEqual(last?.settingApplies, false)
  }

  private func holds(_ path: String, home: String, isLocal: Bool? = true) async -> Bool {
    await FilesAndFolders.holds(
      LookupPath(path)!, home: home, looking: Volume(isLocal: isLocal, pool: liveLookupPool()))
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

/// Real helpers, over a volume that is local or not as the test says.
private struct Volume: FolderLooking {
  /// Nil for a volume that the mount table does not have.
  let isLocal: Bool?
  let pool: LookupPool

  func look(
    up lookup: Lookup, for asker: LookupAsker, priority: LookupPriority,
    deliver: @escaping @Sendable (LookupEvent) -> Void
  ) -> any FolderTicket {
    pool.look(up: lookup, for: asker, priority: priority, deliver: deliver)
  }

  func makeFolderWatch(
    deliver: @escaping @Sendable (LookupWatchEvent) -> Void
  ) -> LookupWatchHandle {
    pool.makeFolderWatch(deliver: deliver)
  }

  func settle() { pool.settle() }

  func volume(of path: LookupPath) -> MountedVolume? {
    isLocal.map {
      MountedVolume(
        mountPoint: Data("/".utf8), source: Data("/dev/fake".utf8), fileSystemType: "apfs",
        identifier: 1, isLocal: $0)
    }
  }
}
