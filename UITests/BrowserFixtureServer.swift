import XCTest

/// A small web server on the loopback interface for the browser UI tests, so no page leaves the
/// machine. It serves the pages a test writes, a login cookie, and slow downloads the test releases
/// step by step.
///
/// The server runs from the terminal's shell, not from the test, as in `BrowserRemoteUITests`. The
/// UI test runner is sandboxed with the network client entitlement alone, so a listener in the
/// runner accepts no connection from the app. The server leaves the shell's session at start, so a
/// quit of the app neither asks about it nor ends it, and a relaunch finds it on the same port. It
/// exits when `stop` asks or when its lifetime runs out, so a failed test leaves nothing running.
///
/// Every request is logged as `METHOD TARGET cookie=VALUE`, one per line. A test reads the log
/// for evidence of what the page asked, which is surer than reading page text through
/// accessibility.
///
/// The routes:
///
/// - `/NAME` serves a file the test wrote with `write(page:_:)`. A `.txt` file is plain text.
/// - `/login?token=T` sets the cookie `uhc_login=T` for 15 minutes, and `/logout` removes it.
/// - `/account` reads `Signed in as T` or `Not signed in` from the cookie the request carried.
/// - `/slow/NAME` sends a 2 MB attachment named NAME. It sends a quarter at once, then a quarter
///   more each time the test calls `release(NAME)`, so the percent a test reads is fixed.
/// - `/stall` sends its headers and no body for two minutes, so the page that asked goes on running.
/// - `/report?...` answers with no content, for a page to log what it saw.
struct BrowserFixtureServer {
  let root: String
  let portFile: String
  let log: String

  /// The size of a slow download, in bytes.
  static let slowSize = 2 * 1024 * 1024

  init(scratch: String) {
    root = scratch + "-fixture"
    portFile = root + "/port"
    log = root + "/requests.log"
  }

  private static let script = #"""
    use strict;
    use warnings;
    use IO::Socket::INET;
    use IO::Select;
    use POSIX qw(setsid);

    $SIG{PIPE} = 'IGNORE';

    my ($root, $portfile, $log, $lifetime) = @ARGV;

    defined(my $pid = fork) or die "no fork: $!";
    exit 0 if $pid;
    setsid();
    open STDIN, '<', '/dev/null';
    open STDOUT, '>', '/dev/null';
    open STDERR, '>>', "$log.err";
    $SIG{CHLD} = 'IGNORE';

    my $listener = IO::Socket::INET->new(
      Listen => 16, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1
    ) or die "no listener: $!";

    open my $out, '>', "$portfile.tmp" or die;
    print $out $listener->sockport, "\n";
    close $out;
    rename "$portfile.tmp", $portfile;

    my $deadline = time + $lifetime;
    my $select = IO::Select->new($listener);

    while (time < $deadline && -e $portfile) {
      next unless $select->can_read(0.5);
      my $client = $listener->accept or next;
      my $child = fork;
      if (!defined $child || $child) { close $client; next; }
      close $listener;
      serve($client);
      exit 0;
    }

    exit 0;

    sub logline {
      open my $fh, '>>', $log or return;
      print $fh "$_[0]\n";
      close $fh;
    }

    sub respond {
      my ($client, $status, $headers, $body) = @_;
      print $client "HTTP/1.1 $status\r\n";
      print $client "$_\r\n" for @$headers;
      print $client "Cache-Control: no-store\r\nContent-Length: " . length($body)
        . "\r\nConnection: close\r\n\r\n$body";
      close $client;
    }

    sub page {
      my ($title, $body) = @_;
      return "<!doctype html><title>$title</title><body>$body</body>";
    }

    sub wait_for {
      my $file = shift;
      my $end = time + 120;
      until (-e $file || time > $end || !-d $root) { select undef, undef, undef, 0.1; }
      unlink $file;
    }

    sub slow {
      my ($client, $name) = @_;
      my $size = 2 * 1024 * 1024;
      my $quarter = 'U' x ($size / 4);
      $client->autoflush(1);
      print $client "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
        . "Content-Disposition: attachment; filename=\"$name\"\r\nContent-Length: $size\r\n"
        . "Cache-Control: no-store\r\nConnection: close\r\n\r\n";
      print $client $quarter;
      for my $step (1 .. 3) {
        wait_for("$root/release-$name");
        print $client $quarter;
      }
      close $client;
    }

    sub serve {
      my $client = shift;
      my $line = <$client>;
      return unless defined $line;
      my %headers;
      while (my $header = <$client>) {
        last if $header =~ /^\r?\n$/;
        $headers{lc $1} = $2 if $header =~ /^([^:]+):\s*(.*?)\r?\n$/;
      }
      my ($method, $target) = $line =~ m{^(\S+)\s+(\S+)} or return;
      my ($path, $query) = split /\?/, $target, 2;
      $query //= '';
      my $cookie = $headers{cookie} // '';
      logline("$method $target cookie=$cookie");

      my $html = 'Content-Type: text/html; charset=utf-8';

      if ($path eq '/login') {
        my ($token) = $query =~ /token=([A-Za-z0-9-]+)/;
        $token //= '';
        return respond($client, '200 OK',
          [$html, "Set-Cookie: uhc_login=$token; Max-Age=900; Path=/"],
          page('Signed in', '<p>Signed in</p>'));
      }

      if ($path eq '/logout') {
        return respond($client, '200 OK', [$html, 'Set-Cookie: uhc_login=; Max-Age=0; Path=/'],
          page('Signed out', '<p>Signed out</p>'));
      }

      if ($path eq '/account') {
        my ($who) = $cookie =~ /uhc_login=([A-Za-z0-9-]+)/;
        my $text = defined $who ? "Signed in as $who" : 'Not signed in';
        return respond($client, '200 OK', [$html], page('Account', "<p>$text</p>"));
      }

      if ($path =~ m{^/slow/([A-Za-z0-9._-]+)$}) { return slow($client, $1); }

      if ($path eq '/stall') {
        $client->autoflush(1);
        print $client "HTTP/1.1 200 OK\r\n$html\r\nContent-Length: 100\r\n"
          . "Cache-Control: no-store\r\nConnection: close\r\n\r\n";
        wait_for("$root/release-stall");
        close $client;
        return;
      }

      if ($path eq '/report') { return respond($client, '204 No Content', [], ''); }

      my $name = substr($path, 1);
      if ($name =~ m{^[A-Za-z0-9][A-Za-z0-9._-]*$} && -f "$root/pages/$name") {
        open my $fh, '<', "$root/pages/$name" or return respond($client, '500 Error', [], '');
        local $/;
        my $body = <$fh>;
        close $fh;
        my $type = $name =~ /\.txt$/ ? 'Content-Type: text/plain; charset=utf-8'
          : $name =~ /\.svg$/ ? 'Content-Type: image/svg+xml'
          : $html;
        return respond($client, '200 OK', [$type], $body);
      }

      respond($client, '404 Not Found', [$html], page('Not found', '<p>Not found</p>'));
    }
    """#

  /// Writes a page the server serves at `/NAME`. Call it before or after `start`.
  func write(page name: String, _ text: String) throws {
    try FileManager.default.createDirectory(
      atPath: root + "/pages", withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: root + "/pages/" + name))
  }

  /// Starts the server from the terminal of `app`, which must show a prompt, and returns its port.
  /// The server lives at most `lifetime` seconds.
  @MainActor
  func start(
    in test: UnitermUITestCase, app: XCUIApplication, lifetime: Int = 600,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> String {
    try FileManager.default.createDirectory(
      atPath: root + "/pages", withIntermediateDirectories: true)
    try test.write(Self.script, to: root + "/server.pl")
    try test.write(
      """
      /usr/bin/perl "\(root)/server.pl" "\(root)" "\(portFile)" "\(log)" \(lifetime)
      printf '\\033[H\\033[2J\\033[3J'
      """, to: root + "/start.sh")

    test.runInTerminal(root + "/start.sh", in: app)

    let port = try XCTUnwrap(
      test.waitForFile(portFile, timeout: 30),
      "the fixture server never listened. \(startReport(app: app, test: test))", file: file,
      line: line)

    return port.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// What a start that never produced a port left behind: the server's own error output, the files
  /// the start wrote, and the end of the terminal's text, so a failure names which step stopped.
  @MainActor
  private func startReport(app: XCUIApplication, test: UnitermUITestCase) -> String {
    func read(_ path: String) -> String {
      (try? String(contentsOfFile: path, encoding: .utf8)) ?? "none"
    }

    let files = (try? FileManager.default.contentsOfDirectory(atPath: root))?.sorted() ?? []
    let terminal = app.textViews["terminal"]
    let text = terminal.exists ? (terminal.value as? String ?? "no text") : "no terminal"

    return "The folder holds \(files). The server's error output: \(read(log + ".err")) "
      + "The terminal ends: \(String(text.suffix(600))) \(test.focusReport(app))"
  }

  /// The logged requests, oldest first.
  var requests: [String] {
    ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }

  /// The logged requests whose target starts with `prefix`, such as `GET /account`.
  func requests(_ prefix: String) -> [String] {
    requests.filter { $0.hasPrefix(prefix) }
  }

  /// Waits until at least `count` logged requests start with `prefix`.
  @MainActor
  func waitForRequest(_ prefix: String, count: Int = 1, timeout: TimeInterval = 20) -> Bool {
    pollUntil(timeout: timeout) { requests(prefix).count >= count }
  }

  /// Waits until a page sent `target` with a beacon, which is a post.
  @MainActor
  func waitForPost(_ target: String, timeout: TimeInterval = 20) -> Bool {
    waitForRequest("POST " + target, timeout: timeout)
  }

  /// Lets the slow download named `name` send its next quarter, and waits until the server takes
  /// the gate. The server takes one gate for each quarter, so a second call made before it took
  /// the first would be lost. Returns false when the server never took it.
  @discardableResult
  func release(_ name: String, timeout: TimeInterval = 15) -> Bool {
    let gate = root + "/release-" + name
    let deadline = Date().addingTimeInterval(timeout)

    FileManager.default.createFile(atPath: gate, contents: Data())

    while FileManager.default.fileExists(atPath: gate) {
      guard Date() < deadline else { return false }

      Thread.sleep(forTimeInterval: 0.1)
    }

    return true
  }

  /// Tells the server to exit and removes its folder, without waiting for the exit. The server runs
  /// only while its port file exists, and it checks twice a second.
  ///
  /// The port file goes first, so a folder that cannot be removed whole still ends the server. A
  /// file that is gone stays gone, so a server slow to check cannot miss it.
  func stop() {
    try? FileManager.default.removeItem(atPath: portFile)
    try? FileManager.default.removeItem(atPath: root)
  }
}
