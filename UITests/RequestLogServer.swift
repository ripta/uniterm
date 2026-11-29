/// A loopback web server that answers every request with a page titled by its path, and appends
/// each path to a log. It writes its port to a file once it listens. A test starts it in the
/// background of a terminal pane's shell with `/usr/bin/perl SERVER PORTFILE LOG &`.
///
/// The server exits on its own once the shell that started it is gone. A quit of the app ends that
/// shell, and the server is then handed to launchd, so its parent becomes pid 1. Nothing else
/// would stop it: it never reads the terminal, so the closed pty does not reach it. It also exits
/// after 600 seconds, in case some parent outlives the test.
enum RequestLogServer {
  static let script = #"""
    use strict;
    use warnings;
    use IO::Socket::INET;
    use IO::Select;

    $SIG{PIPE} = 'IGNORE';

    my ($portfile, $log) = @ARGV;
    my $listener = IO::Socket::INET->new(
      Listen => 16, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp', ReuseAddr => 1
    ) or die "no listener: $!";

    open my $out, '>', "$portfile.tmp" or die;
    print $out $listener->sockport;
    close $out;
    rename "$portfile.tmp", $portfile;

    my $deadline = time + 600;
    my $select = IO::Select->new($listener);

    while (time < $deadline && getppid() != 1) {
      next unless $select->can_read(0.5);
      my $client = $listener->accept or next;
      my $line = <$client>;
      while (my $header = <$client>) { last if $header =~ /^\r?\n$/; }
      if (defined $line && $line =~ m{^\S+\s+(\S+)}) {
        my $path = $1;
        open my $fh, '>>', $log or die;
        print $fh "$path\n";
        close $fh;
        my $title = ucfirst(substr($path, 1));
        my $body = "<title>$title</title><body>$title</body>";
        print $client "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\n"
          . "Content-Length: " . length($body) . "\r\nConnection: close\r\n\r\n$body";
      }
      close $client;
    }
    """#
}
