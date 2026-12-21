import Darwin
import Foundation
import ScriptTestSupport
import ScriptWire
import XCTest

@testable import ScriptHost

/// The address every pane of an instance names, decided as the listener starts. It proves who names
/// which address: the owner of the well-known address, an instance that is not the owner, and an
/// instance whose scripting failed, including one whose folder could not be made. It cannot prove
/// that the app starts the listener before its engine, which `ChildEnvironmentTests` covers from
/// the engine's side, since the engine takes the address as it is built.
final class ScriptStartupTests: XCTestCase {
  private var directory: URL!
  private var listeners: [ScriptListener] = []

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
  }

  override func tearDown() async throws {
    for listener in listeners { listener.stop() }

    listeners = []
    try? FileManager.default.removeItem(at: directory)
  }

  private var identity: BundleHelperIdentity {
    BundleHelperIdentity(helperURL: directory.appendingPathComponent("uniterm"))
  }

  private func begin(
    directory folder: @escaping () throws -> URL, home: @escaping () -> String? = { nil }
  ) -> ScriptStartup {
    let started = ScriptStartup.begin(directory: folder, commandIdentity: identity, home: home)

    if case .success(let listener) = started.listener { listeners.append(listener) }

    return started
  }

  /// Catches an owner whose panes name its `<pid>.sock`, which breaks a tmux server started in a
  /// tab across a restart. The owner names the well-known path, which the next owner answers on.
  func testTheOwnerOfTheWellKnownAddressNamesIt() throws {
    let started = begin(directory: { self.directory })
    let listener = try started.listener.get()

    XCTAssertEqual(
      started.paneAddress, directory.appendingPathComponent(ScriptAddress.wellKnownName).path)
    XCTAssertEqual(started.paneAddress, listener.wellKnownPath)
  }

  /// Catches an instance that is not the owner and names the well-known address, which would send a
  /// command in its tab to the owner's app. It names its own `<pid>.sock`.
  func testAnInstanceThatIsNotTheOwnerNamesItsOwnSocket() throws {
    let owner = try ScriptListener.startForTests(directory: directory, instanceName: "owner")

    listeners.append(owner)

    let started = begin(directory: { self.directory })
    let listener = try started.listener.get()

    XCTAssertNil(listener.wellKnownPath)
    XCTAssertEqual(
      started.paneAddress, directory.appendingPathComponent("\(getpid()).sock").path)
    XCTAssertNotEqual(started.paneAddress, owner.wellKnownPath)
  }

  /// Catches an instance whose scripting failed that names no address, or the well-known one. A
  /// bare command in its tab must say that no uniterm is reachable, so the pane names the
  /// `<pid>.sock` path the instance would have used. A regular file stands where the folder
  /// should be.
  func testAFailedStartNamesTheOwnSocketItWouldHaveUsed() throws {
    let blocked = directory.appendingPathComponent("blocked")

    try Data().write(to: blocked)

    let started = begin(directory: { blocked })

    guard case .failure = started.listener else { return XCTFail("the listener started") }

    XCTAssertEqual(started.paneAddress, blocked.appendingPathComponent("\(getpid()).sock").path)
  }

  /// Catches a folder that cannot be made, which leaves the pane with the well-known address or no
  /// address. The pane still names the `<pid>.sock` path in the folder the user's home gives.
  func testAFolderThatCannotBeMadeStillNamesTheOwnSocket() throws {
    struct NoFolder: Error {}

    let started = begin(directory: { throw NoFolder() }, home: { "/Users/someone" })

    guard case .failure = started.listener else { return XCTFail("the listener started") }

    XCTAssertEqual(
      started.paneAddress,
      "/Users/someone/Library/Application Support/uniterm/run/\(getpid()).sock")
    XCTAssertNotEqual(started.paneAddress, ScriptAddress.wellKnownPath(home: "/Users/someone"))
  }

  /// Catches an address invented when the home folder is unknown. No command can find one either.
  func testNoHomeFolderMeansNoAddress() {
    struct NoFolder: Error {}

    XCTAssertNil(begin(directory: { throw NoFolder() }, home: { nil }).paneAddress)
  }
}
