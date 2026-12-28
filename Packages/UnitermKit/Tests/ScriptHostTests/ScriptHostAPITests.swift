import Foundation
import PaneModel
import ScriptTestSupport
import ScriptWire
import StatusKit
import XCTest

@testable import ScriptHost

/// Runs each host function's fixtures through a real helper process, the wire, and the real host,
/// with a stand-in for the window layer. A script is the only caller the API has, so the fixtures
/// are the contract: each one asserts what the script sees, and a bad argument must fail before
/// the app hears of the call.
///
/// They prove the helper's argument checks, the encoding both sides share, the replies that become
/// Janet values, and that an app failure reaches the script as an error. They cannot prove what a
/// call does to a window. `WindowScriptingTests` proves that against real windows.
@MainActor
final class ScriptHostAPITests: XCTestCase {
  private var directory: URL!
  private var host: ScriptHost!
  private var windows: FakeWindowAPI!
  private var sentRoot: URL!
  private var sentContent: ScriptSentContent!

  private let pane = ScriptTarget.place("p:1")

  override func setUp() async throws {
    directory = try ScriptFixtures.makeSocketDirectory()
    sentRoot = directory.appendingPathComponent("sent", isDirectory: true)
    windows = FakeWindowAPI()
    sentContent = try ScriptSentContent(root: sentRoot)

    let center = StatusCenter()
    let listener = try ScriptListener.startWithoutCommandIdentityForTests(directory: directory)

    host = ScriptHost(
      listener: listener, issueProducer: { center.requestProducer(for: $0) },
      windows: windows, sentContent: sentContent)
    host.start()

    recordTestProcessAsSessionRoot(host)
  }

  override func tearDown() async throws {
    host.stop()
    try? FileManager.default.removeItem(at: directory)
  }

  private func run(_ fixture: String, file: StaticString = #filePath, line: UInt = #line)
    async throws
  {
    let run = try await ScriptFixtures.run(
      socket: host.instanceAddress, script: ScriptFixtures.script(fixture))

    XCTAssertEqual(run.status, 0, "\(fixture): \(run.standardError)", file: file, line: line)
  }

  /// Catches an ID that loses precision on its way out, a reply value that the shim builds wrongly,
  /// or a reference that a script cannot pass back as the shape it received.
  func testScriptsListWindowsAndPanes() async throws {
    try await run("list-windows")
    try await run("list-panes")

    XCTAssertEqual(
      windows.calls,
      [
        .listWindows,
        .listPanes(window: "w:7"), .listPanes(window: "w:7"), .listPanes(window: "w:8"),
      ])
  }

  /// Catches a find that loses its subject, applet, owner, title, or order on the way, and a result
  /// that does not reach the script as identities.
  func testFindCarriesItsQueryToTheAppAndReturnsIdentities() async throws {
    try await run("find")

    XCTAssertEqual(
      windows.finds,
      [
        ScriptFindQuery(subject: .tabs, applet: "browser", owner: .caller, order: .nearest),
        ScriptFindQuery(subject: .panes, title: "Page", order: .last),
        ScriptFindQuery(subject: .tabs), ScriptFindQuery(subject: .tabs),
        ScriptFindQuery(subject: .tabs, owner: .otherProgram),
        ScriptFindQuery(subject: .panes, owner: .user),
      ])
  }

  /// Catches an open-pane that drops the kind, the axis, the directory, the control, or the tab of
  /// a reference, that turns a directory the script left out into one it did not name, or that
  /// loses a nearest target's kind.
  func testOpenPaneCarriesItsArgumentsToTheApp() async throws {
    try await run("open-pane")

    XCTAssertEqual(
      windows.calls,
      [
        .openPane(
          kind: "terminal", beside: pane, axis: nil, directory: nil, access: .disconnected),
        .openPane(
          kind: "data-viewer", beside: pane, axis: .column, directory: "/synthetic/work",
          access: .disconnected),
        .openPane(
          kind: "browser", beside: pane, axis: .row, directory: nil, access: .disconnected),
        .openPane(
          kind: "map-viewer", beside: .place("p:2"), axis: nil, directory: nil,
          access: .remoteControlled),
        .openPane(
          kind: "text-viewer", beside: pane, axis: nil, directory: nil, access: .disconnected),
      ])
  }

  /// Catches an own-window target that never reaches the host's check, which would leave a Janet
  /// script no way to name its window. A script in a tab names a pane, so the host refuses the form
  /// by name, and no call reaches the window layer.
  func testTheOwnWindowTargetReachesTheHostAndIsRefusedForATabSource() async throws {
    try await run("own-window")

    XCTAssertEqual(windows.calls, [])
  }

  /// Catches an open-tab that loses its directory or returns a tab without its pane.
  func testOpenTabCarriesItsArgumentsToTheApp() async throws {
    try await run("open-tab")

    XCTAssertEqual(
      windows.calls,
      [
        .openTab(pane: pane, directory: nil),
        .openTab(pane: pane, directory: "/synthetic/tab"),
      ])
  }

  /// Catches an open-file that loses its path or its pane on the way, or whose outcome record does
  /// not reach the script. The host passes the run's read scope and powers to the window layer,
  /// which a script with no run holds none of.
  func testOpenFileCarriesItsPathAndPaneToTheApp() async throws {
    try await run("open-file")

    XCTAssertEqual(
      windows.calls,
      [
        .openFile(path: "/synthetic/project", pane: nil),
        .openFile(path: "/synthetic/notes.txt", pane: pane),
      ])
    XCTAssertEqual(windows.fileOpenAccess.map(\.scope), [nil, nil])
    XCTAssertEqual(windows.heldPowers, [[], []])
  }

  private func wait(
    _ what: String, until done: @MainActor () -> Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    for _ in 0..<500 where !done() {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertTrue(done(), what, file: file, line: line)
  }

  /// Catches an open or a command that goes on waiting on a drive, with its banner row, once the
  /// program that asked for it is gone or has lost its authority.
  func testACallThatWaitsIsWithdrawnWithItsProgramAndItsAuthority() async throws {
    windows.holdsCalls = true

    for fixture in [
      "open-file", "held-command", "held-open-pane", "held-open-tab", "held-layout",
    ] {
      for isRevoked in [false, true] {
        let before = (held: windows.held, withdrawn: windows.withdrawn)
        let script = try ScriptFixtures.start(
          socket: host.instanceAddress, script: ScriptFixtures.script(fixture))

        try await wait("the call waits, \(fixture)") { self.windows.held == before.held + 1 }

        if isRevoked {
          let runs = host.controllers(actingIn: 1)
          XCTAssertFalse(runs.isEmpty)
          host.revokeControllers(runs)
        } else {
          _ = script.signal(SIGKILL)
        }

        try await wait("the call is withdrawn, \(fixture), revoked: \(isRevoked)") {
          self.windows.withdrawn == before.withdrawn + 1
        }

        _ = script.signal(SIGKILL)
        _ = try await ScriptFixtures.finish(script)
      }
    }
  }

  /// Catches a send that reaches the viewer with the wrong bytes or name, or in a file or folder
  /// that another user could read. The script sends bytes and a name, and the app writes the file.
  func testSendWritesAPrivateFileTheViewerReads() async throws {
    try await run("send")

    XCTAssertEqual(
      windows.sent.map(\.name), ["report.csv", "notes.txt", "empty.txt"])
    XCTAssertEqual(
      windows.sent.map(\.content),
      [Data("a,b\n1,2\n".utf8), Data("buffer content".utf8), Data()])

    for sent in windows.sent {
      XCTAssertEqual(sent.fileMode, 0o600, sent.name)
      XCTAssertEqual(sent.folderMode, 0o700, sent.name)
    }
  }

  /// Catches a spool whose budget never frees. A pane keeps only its last file, so 300 sends of
  /// 1 MiB to one viewer all succeed under a budget of 256 MiB, and one file remains.
  func testRepeatedSendsToOnePaneKeepOnlyTheLastFile() async throws {
    windows.keepsContent = false

    try await run("send-many")

    XCTAssertEqual(windows.sent.count, 300)
    XCTAssertEqual(windows.sent.last?.name, "part-299.bin")

    XCTAssertEqual(try sentFiles(), ["part-299.bin"])
  }

  /// Catches a file kept for a pane that closed. The pane takes its file, closes, and the next
  /// call from any script removes the file, while the open pane keeps its own.
  func testTheFileOfAClosedPaneIsRemoved() async throws {
    try await run("send-closing")

    XCTAssertEqual(windows.sent.map(\.name), ["gone.txt", "kept.txt"])
    XCTAssertEqual(try sentFiles(), ["kept.txt"])
  }

  /// Catches a file removed for a pane that moved to another window. The pane keeps its ID and its
  /// content, so the file stays. The host follows the pane to its new window, and the next call from
  /// any script finds it open there. The file goes when the pane closes in its new window.
  func testTheFileOfAPaneThatMovedToAnotherWindowStaysUntilThePaneCloses() async throws {
    try await run("send-moving")

    XCTAssertEqual(try sentFiles(), ["moved.txt"])

    windows.movePane(8, to: 9)
    host.paneMoved(from: 7, pane: NodeID(rawValue: 8), to: 9)

    try await run("list-windows")

    XCTAssertEqual(try sentFiles(), ["moved.txt"], "the pane moved and its file was removed")
    XCTAssertEqual(try sentBytes(), 5)

    windows.closePane(8)

    try await run("list-windows")

    XCTAssertEqual(try sentFiles(), [], "the file outlived the pane that closed in its new window")
    XCTAssertEqual(try sentBytes(), 0)
  }

  /// Catches a pane's earlier sent file removed while the pane can still go back to it, a file
  /// kept after its pane stopped showing it, and a file removed twice. Three sends go to one pane
  /// and each load settles on its own. The first commits and stays. The second is superseded by
  /// the third and goes. The third commits, and the first goes then.
  func testASentFileStaysUntilALaterOneCommitsOverIt() async throws {
    var loads: [String: HeldSentLoad] = [:]

    windows.sendLoad = { file in
      let load = HeldSentLoad()
      loads[file.lastPathComponent] = load

      return load.task
    }

    try await run("send-aside")

    XCTAssertEqual(
      try sentFiles(), ["a.txt", "b.txt", "c.txt"], "a file left before its load ended")

    loads["a.txt"]?.commit()
    await settled()
    XCTAssertEqual(try sentFiles(), ["a.txt", "b.txt", "c.txt"])

    loads["b.txt"]?.fail(CancellationError())
    await settled()
    XCTAssertEqual(try sentFiles(), ["a.txt", "c.txt"], "a superseded file stayed")

    loads["c.txt"]?.commit()
    await settled()
    XCTAssertEqual(try sentFiles(), ["c.txt"], "the file the pane no longer shows stayed")
    XCTAssertEqual(try sentBytes(), 5)
  }

  /// Catches a second send into one tab that deletes a file another open tab of the pane reads, and
  /// a file kept for a tab that closed. Tab 1 keeps its file when tab 2 is sent two files. The
  /// file of a tab that closed goes at the next call, and the pane's other tab keeps its own.
  func testSentFilesAreKeptPerTabAndGoWhenTheirTabCloses() async throws {
    try await run("send-tabs")

    XCTAssertEqual(
      try sentFiles(), ["a.txt", "c.txt"],
      "tab 1's file was deleted, or tab 2's earlier file stayed")

    windows.closedTabs.insert("t:1@7")

    try await run("list-windows")

    XCTAssertEqual(try sentFiles(), ["c.txt"], "a closed tab's file stayed")
  }

  /// Catches a failed send that removes the file the pane still shows, or one that keeps its own
  /// file. The failed file goes, and the earlier file stays.
  func testAFailedSendRemovesItsOwnFileAndKeepsTheShownOne() async throws {
    var loads: [String: HeldSentLoad] = [:]

    windows.sendLoad = { file in
      let load = HeldSentLoad()
      loads[file.lastPathComponent] = load

      return load.task
    }

    try await run("send-aside")

    loads["a.txt"]?.commit()
    loads["b.txt"]?.fail(NSError(domain: "synthetic", code: 1))
    loads["c.txt"]?.fail(NSError(domain: "synthetic", code: 2))
    await settled()

    XCTAssertEqual(try sentFiles(), ["a.txt"])
    XCTAssertEqual(try sentBytes(), 5)
  }

  /// Catches a closed pane's files kept, and a load that settles for a file the host already gave
  /// back freeing it a second time. The pane closes with a file loading. The next call removes it,
  /// and the late settle changes nothing.
  func testAClosedPaneRemovesEveryFileItHeldAndALateSettleChangesNothing() async throws {
    var loads: [String: HeldSentLoad] = [:]

    windows.sendLoad = { file in
      let load = HeldSentLoad()
      loads[file.lastPathComponent] = load

      return load.task
    }

    try await run("send-closing")

    XCTAssertEqual(try sentFiles(), ["kept.txt"])

    loads["gone.txt"]?.commit()
    loads["kept.txt"]?.commit()
    await settled()

    XCTAssertEqual(try sentFiles(), ["kept.txt"])
    XCTAssertEqual(try sentBytes(), 6, "the budget was given back twice")
  }

  /// Lets the host's tasks that wait on loads run. Loads settle on the main actor, so a bounded run
  /// of turns reaches every task a test just released.
  private func settled() async {
    for _ in 0..<100 { await Task.yield() }
  }

  private func sentBytes() throws -> Int {
    sentContent.heldBytes
  }

  /// The names of every file the instance holds now, in any folder.
  private func sentFiles() throws -> [String] {
    let instance = sentRoot.appendingPathComponent(ProcessIdentity.current.folderName)
    let folders = try FileManager.default.contentsOfDirectory(atPath: instance.path)

    return try folders.flatMap {
      try FileManager.default.contentsOfDirectory(atPath: instance.appendingPathComponent($0).path)
    }.sorted()
  }

  /// Catches a limit in the shim that is larger than the wire's, which would drop the connection
  /// instead of delivering the largest allowed send.
  func testTheLargestSendIsDelivered() async throws {
    try await run("send-largest")

    XCTAssertEqual(windows.sent.first?.content.count, ScriptProtocol.maxSendBytes)
  }

  /// Catches a form call whose spec, handle, or failure kind is lost on the way. The script opens
  /// a form, sees a second one refused as busy, a bad spec refused as a bad argument, a handle
  /// that is not open as not found, and a discard that frees the handle.
  func testFormCallsCarryTheSpecAndTheHandleAndRaiseStructuredErrors() async throws {
    try await run("forms")

    XCTAssertEqual(windows.askedForms.count, 2)
    XCTAssertEqual(windows.askedForms.first?.spec.title, "T")
    XCTAssertEqual(windows.discardedForms.count, 2, "the script's discard, then the run's end")
  }

  /// Catches a send-command that loses its target, applet type, schema version, or command, that
  /// writes arguments the app reads as other JSON, or a refusal that reaches the script as plain
  /// text in place of a struct naming its kind.
  func testSendCommandCarriesItsCallAndRaisesStructuredErrors() async throws {
    try await run("send-command")

    let sent = windows.calls.compactMap {
      call -> (ScriptTarget, String, ScriptSchemaVersion, String, String)? in
      guard case .sendCommand(let pane, let type, let version, let command, let arguments) = call
      else { return nil }

      return (pane, type, version, command, arguments)
    }

    XCTAssertEqual(sent.count, 11)
    XCTAssertEqual(
      windows.inputFolders.count, 11, "every command is asked for the run's input folder")
    XCTAssertTrue(
      windows.inputFolders.allSatisfy { $0 == nil }, "a run with no input file held a folder")
    let budgets = windows.budgets

    XCTAssertEqual(budgets.count, 11, "every command carries its budget source")
    XCTAssertEqual(
      Set(budgets.map(\.key)).count, 1, "every command of one terminal session spends one budget")
    XCTAssertTrue(try XCTUnwrap(budgets.first).key.hasPrefix("session:"), budgets[0].key)
    XCTAssertEqual(sent.map(\.0).first, pane)
    XCTAssertEqual(
      sent.map(\.1),
      [
        "fixture-slides", "fixture-slides", "fixture-slides", "fixture-slides", "fixture-slides",
        "fixture-chart", "fixture-slides", "fixture-slides", "fixture-slides", "fixture-slides",
        "fixture-slides",
      ])
    XCTAssertEqual(
      sent.map(\.2),
      [
        ScriptSchemaVersion(major: 0), ScriptSchemaVersion(major: 0), ScriptSchemaVersion(major: 0),
        ScriptSchemaVersion(major: 0), ScriptSchemaVersion(major: 0), ScriptSchemaVersion(major: 0),
        ScriptSchemaVersion(major: 2), ScriptSchemaVersion(major: 0, minor: 1),
        ScriptSchemaVersion(major: 0), ScriptSchemaVersion(major: 0), ScriptSchemaVersion(major: 0),
      ])
    XCTAssertEqual(sent[1].0, .ownTab)
    XCTAssertEqual(sent[1].3, "status")
    XCTAssertEqual(sent[1].4, "{}")
    XCTAssertEqual(sent[2].4, "{}")

    let arguments = try JSONSerialization.jsonObject(with: Data(sent[0].4.utf8)) as? NSDictionary
    let expected: NSDictionary = [
      "index": 2, "label": "two\n\"quoted\"", "ratio": 0.5, "below": -3,
      "flags": [true, false, NSNull()], "nested": ["inner": [1, 2]], "mode": "row",
    ]

    XCTAssertEqual(arguments, expected)
  }

  /// Catches a request-layout that loses its anchor or a nearest anchor's kind, that writes a
  /// layout the app reads as other JSON, or a refusal that reaches the script as plain text.
  func testRequestLayoutCarriesItsLayoutAndRaisesStructuredErrors() async throws {
    try await run("request-layout")

    let sent = windows.calls.compactMap { call -> (ScriptTarget, String)? in
      guard case .requestLayout(let pane, let layout) = call else { return nil }

      return (pane, layout)
    }

    XCTAssertEqual(
      sent.map(\.0),
      [
        pane, .place("p:2"), pane, pane, .place("p:404"),
      ])
    XCTAssertEqual(sent[1].1, #"{"pane-id":"p:2"}"#)

    let layout = try JSONSerialization.jsonObject(with: Data(sent[0].1.utf8)) as? NSDictionary
    let expected: NSDictionary = [
      "split": "row",
      "children": [
        ["pane-id": "p:1", "weight": 2],
        [
          "split": "column",
          "children": [
            ["open": "fixture-notes", "control": "remote-controlled"],
            [
              "open": "fixture-chart", "directory": "/synthetic/charts",
              "exec": ["argv": ["/usr/bin/perl", "chart.pl"], "environment-keys": ["TOKEN"]],
            ],
          ],
        ],
      ],
    ]

    XCTAssertEqual(layout, expected)
  }

  /// Catches a function that passes a bad argument on to the app. Each fixture holds the error
  /// cases of one function, and no call may reach the app.
  func testEveryFunctionRejectsBadArgumentsBeforeTheAppHearsOfThem() async throws {
    for fixture in [
      "bad-list-panes", "bad-open-pane", "bad-open-tab", "bad-open-file", "bad-send",
      "bad-send-command", "bad-request-layout", "bad-find",
    ] {
      try await run(fixture)
    }

    XCTAssertEqual(windows.calls, [])
    XCTAssertEqual(windows.sent, [])
  }

  /// Catches a refusal for a spent budget that the script cannot tell from a plain failure. The app
  /// answers `rate-limited`. `send-command`, `open-pane`, `open-tab`, `request-layout`, and `ask`
  /// each raise it as the keyword `:rate-limited`, so a script matches the kind and waits for the
  /// budget to refill.
  func testARateLimitedAnswerReachesTheScriptAsItsKind() async throws {
    windows.formRefusal = ScriptCallError(.rateLimited, ProgramBudgetKind.questions.refusalText)

    try await run("rate-limited")
  }

  /// Catches an app failure that the script never sees, or one that stops the script from going
  /// on. A refused send must leave no file behind.
  func testAppFailuresReachTheScriptAsErrors() async throws {
    try await run("app-errors")

    XCTAssertEqual(windows.sent, [])

    let instance = sentRoot.appendingPathComponent(ProcessIdentity.current.folderName)
    let left = try FileManager.default.contentsOfDirectory(atPath: instance.path)

    XCTAssertEqual(left, [], "a refused send left a file")
  }

  /// Catches an answer that does not fit the frame being sent anyway, which would end the
  /// connection and the script with it.
  func testAnAnswerTooLargeForOneReplyIsAFailureTheScriptSees() async throws {
    windows.windowCount = 3000

    try await run("big-reply")
  }

  /// Catches a host built without a window layer that crashes, or answers a call it cannot serve.
  func testAHostWithoutWindowsRefusesTheCalls() async throws {
    let center = StatusCenter()
    let other = try ScriptListener.startForTests(
      directory: directory.appendingPathComponent("bare", isDirectory: true))
    let bare = ScriptHost(
      listener: other, issueProducer: { center.requestProducer(for: $0) })

    bare.start()
    recordTestProcessAsSessionRoot(bare)
    defer { bare.stop() }

    let run = try await ScriptFixtures.run(
      socket: bare.instanceAddress, script: ScriptFixtures.script("list-windows"))

    XCTAssertEqual(run.status, 1)
    XCTAssertTrue(run.standardError.contains("no windows to script"), run.standardError)
  }
}
