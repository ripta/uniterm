import XCTest

/// The request-log server the browser controller tests share must not outlive its test. Those
/// tests start it in the background of a pane's shell and never stop it. Nothing else does either,
/// so a server that missed its parent's end stayed running for days, one per test run.
///
/// The server only runs from a terminal's shell, so the test drives one. The UI test runner can
/// start no process of its own.
@MainActor
final class RequestLogServerUITests: UnitermUITestCase {
  /// Catches a server that keeps serving once launchd adopts it. A shell starts the server in the
  /// background and exits at once, as a pane's shell does when the app quits. The server must exit
  /// within 5 seconds. A server still running then is killed, so a failure leaves nothing behind.
  /// It cannot prove the 600-second cap, which a test that waits that long would.
  func testTheServerExitsOnceItsShellIsGone() throws {
    let app = launchApp()

    _ = waitForTerminal(in: app)

    let server = scratch + "-orphan.server.pl"
    let portFile = scratch + "-orphan.port"
    let pidFile = scratch + "-orphan.pid"
    let log = scratch + "-orphan.requests"
    let result = scratch + "-orphan.result"
    let shell = scratch + "-orphan.sh"

    try write(RequestLogServer.script, to: server)
    try write(
      """
      sh -c '/usr/bin/perl "\(server)" "\(portFile)" "\(log)" > /dev/null 2>&1 & echo $! > "\(pidFile)"'
      pid=$(cat "\(pidFile)")
      waited=0
      while [ ! -s "\(portFile)" ] && [ $waited -lt 100 ]; do
        waited=$((waited + 1))
        sleep 0.1
      done
      [ -s "\(portFile)" ] && listened=yes || listened=no
      waited=0
      while kill -0 $pid 2>/dev/null && [ $waited -lt 50 ]; do
        waited=$((waited + 1))
        sleep 0.1
      done
      if kill -0 $pid 2>/dev/null; then
        kill $pid
        echo "listened=$listened server=running" > "\(result)"
      else
        echo "listened=$listened server=exited" > "\(result)"
      fi
      """, to: shell)

    addTeardownBlock {
      for path in [server, portFile, pidFile, log, result, shell] {
        try? FileManager.default.removeItem(atPath: path)
      }
    }

    runInTerminal(shell, in: app)

    let outcome = try XCTUnwrap(waitForFile(result, timeout: 30), "the shell never reported")

    XCTAssertEqual(outcome, "listened=yes server=exited\n")
  }
}
