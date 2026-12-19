#!/usr/bin/perl
# A synthetic exec driver for uniterm's tests. Usage:
#
#   driver.pl MODE TYPE SCHEMA [ARGUMENTS...]
#
# TYPE and SCHEMA go into the driver's hello and into every command it sends. SCHEMA is "major.minor". MODE picks how the driver behaves or misbehaves, so
# each test names the one behavior it proves.
use strict;
use warnings;
use JSON::PP;
use MIME::Base64;
use POSIX qw(setsid);

$| = 1;
STDERR->autoflush(1);

# The process that started the driver. Every loop that touches neither pipe checks it, so a host
# that dies with no teardown leaves no driver behind. The app's own end of a driver is its process
# group, and a dead app cannot signal it. Captured here so a child that outlives its parent still
# watches the original host. A host that is already gone reads as pid 1.
my $host_pid = getppid();

sub host_gone {
    return 1 if $host_pid <= 1;
    return 0 if kill(0, $host_pid);
    return $!{ESRCH} ? 1 : 0;
}

# Waits until the condition holds, and ends the process when the host is gone. It never returns
# for a condition that is always false, which is how a driver idles.
sub wait_until {
    my ($condition) = @_;
    until ($condition->()) {
        exit 0 if host_gone();
        select(undef, undef, undef, 0.05);
    }
}

my ($mode, $type, $schema, @rest) = @ARGV;
my $json = JSON::PP->new->canonical->allow_nonref;
my $next_id = 1;

# The exec protocol version this driver speaks.
my $protocol = 0;

sub send_message { print $json->encode($_[0]), "\n"; }

# The identity of the driver's own pane, from the app's hello. A driver names its pane by it in
# every command and every layout. Until the hello is read, a placeholder stands in.
my $own_pane = "p:before-the-hello";

sub hello {
    my ($protocol, $schema_version) = @_;
    my ($major, $minor) = split /\./, $schema_version;
    send_message({type => "hello", protocol => $protocol + 0, applet => $type,
                  schema => [$major + 0, ($minor // 0) + 0]});
}

# A command for the driver's own pane. It names the pane, the applet type, and the schema version,
# as every command does.
sub command {
    my ($name, $arguments) = @_;
    my ($major, $minor) = split /\./, $schema;
    my %viewer = map { $_ => 1 } qw(map-viewer image-viewer text-viewer data-viewer);
    # A viewer's commands name a tab, so the driver finds its pane's first one to name.
    my %tab = $viewer{$type} ? ("tab-id" => first_tab()) : ();
    send_message({type => "command", id => $next_id++, name => $name,
                  "pane-id" => $own_pane, applet => $type, %tab,
                  schema => [$major + 0, ($minor // 0) + 0], arguments => $arguments // {}});
}

# Sends a message a test wrote out whole, such as a layout or a command to another pane. It gets
# the next request ID.
sub request {
    my ($message) = @_;
    send_message({%$message, id => $next_id++});
}

# Reads the app's hello first, the way a real driver checks it before it sends anything.
sub read_app_hello {
    my $line = <STDIN>;
    return undef unless defined $line;
    my $hello = $json->decode($line);
    $own_pane = $hello->{"pane-id"} if defined $hello->{"pane-id"};
    return $hello;
}

# Replaces each "@own" string under a message with the driver's own pane identity.
sub resolve_own {
    my ($node) = @_;
    if (ref $node eq "HASH") {
        for my $key (keys %$node) {
            if (defined $node->{$key} && !ref $node->{$key} && $node->{$key} eq "\@own") {
                $node->{$key} = $own_pane;
            } else {
                resolve_own($node->{$key});
            }
        }
    } elsif (ref $node eq "ARRAY") {
        for my $item (@$node) {
            if (defined $item && !ref $item && $item eq "\@own") {
                $item = $own_pane;
            } else {
                resolve_own($item);
            }
        }
    }
}

# The identity of the first tab of the driver's own pane, found with a find. Replies other than the
# find's are logged as they pass.
my $own_tab;
sub first_tab {
    return $own_tab if defined $own_tab;
    my $id = $next_id;
    request({type => "find", subject => "tabs"});
    while (my $line = <STDIN>) {
        my $answer = $json->decode($line);
        observe($answer);
        next unless defined $answer->{id} && $answer->{id} == $id;
        for my $found (@{$answer->{result}{results} // []}) {
            $own_tab = $found->{"tab-id"} if $found->{"pane-id"} eq $own_pane && !defined $own_tab;
        }
        last;
    }
    return $own_tab;
}

# Messages held for the user's Next, oldest first. Each press sends the next one.
my @on_advance;

# Messages held for a canvas click, oldest first, each with the shape id the click must hit. The
# first click on that shape sends every message held for it, in order, and they are not sent again.
my @on_click;

# Replaces each {"pane-id": "leafN"} under a layout with the pane identity at leaf N of an earlier
# reply, and a "tab-id" of "leafN" with the identity of that leaf's first tab.
sub resolve_leaves {
    my ($node, $panes) = @_;
    if (ref $node eq "HASH") {
        if (defined $node->{"pane-id"} && $node->{"pane-id"} =~ /^leaf(\d+)$/) {
            $node->{"pane-id"} = $panes->[$1]{"pane-id"};
        }
        if (defined $node->{"tab-id"} && $node->{"tab-id"} =~ /^leaf(\d+)$/) {
            $node->{"tab-id"} = $panes->[$1]{"tab-id"};
        }
        # A capture frame names its pane and tab under these keys.
        if (defined $node->{pane} && !ref $node->{pane} && $node->{pane} =~ /^leaf(\d+)$/) {
            $node->{pane} = $panes->[$1]{"pane-id"};
        }
        if (defined $node->{tab} && !ref $node->{tab} && $node->{tab} =~ /^leaf(\d+)$/) {
            $node->{tab} = $panes->[$1]{"tab-id"};
        }
        resolve_leaves($_, $panes) for values %$node;
    } elsif (ref $node eq "ARRAY") {
        resolve_leaves($_, $panes) for @$node;
    }
}

# The partial flag of the last event that carried one, or undef before any did. A viewer's event
# carries it only when the driver's read scope holds what the pane shows.
my $last_partial;

# The file a "record:PATH" argument opened, or undef. observe then writes each message there, and
# logs nothing. The app keeps only so much stderr between two reads of it and drops the rest, so a
# test that must miss no message reads this file.
my $record;

# Logs one line from the app to stderr, and answers an advance request. Each line goes out as one
# string. STDERR is unbuffered, so a list would be one write per piece, and a reader can wake
# between them.
sub observe {
    my ($message) = @_;
    $last_partial = $message->{data}{partial}
        if $message->{type} eq "event" && ref $message->{data} eq "HASH"
        && exists $message->{data}{partial};
    if (defined $record) {
        print $record $json->encode($message) . "\n";
        return;
    }
    print STDERR "got $message->{type}" . (defined $message->{name} ? " $message->{name}" : "")
        . (defined $message->{command} ? " $message->{command}" : "")
        . (defined $message->{error} ? " $message->{error}{code}" : "") . "\n";
    print STDERR "error message: $message->{error}{message}\n" if defined $message->{error};
    print STDERR "event data: " . $json->encode($message->{data}) . "\n"
        if $message->{type} eq "event";
    if ($message->{type} eq "invocation") {
        print STDERR "invocation pane: $message->{pane}\n";
        print STDERR "invocation own pane: " . ($message->{pane} eq $own_pane ? "yes" : "no") . "\n";
        print STDERR "invocation input: " . $json->encode($message->{input}) . "\n";
    }
    if ($message->{type} eq "commands") {
        print STDERR "commands state: $message->{state} $message->{reason}\n";
    }
    if ($message->{type} eq "read") {
        print STDERR "read state: $message->{state} $message->{reason}\n";
    }
    if ($message->{type} eq "reply" && ref $message->{result} eq "HASH"
        && ref $message->{result}{directories} eq "ARRAY") {
        print STDERR "read directories: " . join(",", @{$message->{result}{directories}}) . "\n";
    }
    if ($message->{type} eq "error" && defined $message->{error}{reason}) {
        print STDERR "error reason: $message->{error}{reason}\n";
    }
    if ($message->{type} eq "reply" && ref $message->{result} eq "HASH"
        && exists $message->{result}{handle}) {
        print STDERR "capture result: " . $json->encode($message->{result}) . "\n";
    }
    if ($message->{type} eq "reply" && ref $message->{result} eq "HASH"
        && exists $message->{result}{data}) {
        print STDERR "chunk: offset $message->{result}{offset} length "
            . length(decode_base64($message->{result}{data})) . "\n";
    }
    if ($message->{type} eq "reply" && ref $message->{result} eq "HASH"
        && exists $message->{result}{text}) {
        print STDERR "clipboard text: " . ($message->{result}{text} // "(none)") . "\n";
    }

    if ($message->{type} eq "reply" && ref $message->{result} eq "HASH"
        && exists $message->{result}{results}) {
        print STDERR "found: " . $json->encode($message->{result}{results}) . "\n";
    }

    if ($message->{type} eq "event" && $message->{name} eq "advance-requested") {
        command("show-slide", {index => $message->{data}{from} + 1});
        request(shift @on_advance) if @on_advance;
    }

    if ($message->{type} eq "event" && $message->{name} eq "click") {
        my $shape = $message->{data}{shape} // "";
        my @due = grep { $_->{shape} eq $shape } @on_click;
        @on_click = grep { $_->{shape} ne $shape } @on_click;
        command($_->{message}{name}, $_->{message}{arguments}) for @due;
    }
}

# Answers events and logs every line from the app to stderr, until stdin ends.
sub serve {
    while (my $line = <STDIN>) {
        chomp $line;
        observe($json->decode($line));
    }
}

# Runs as "script" with the messages read from a file, one JSON message per line. A test uses it
# when its messages are long, so the launch's argv, which the approval shows, stays short.
if ($mode eq "script-from-file") {
    open my $file, "<", $rest[0] or die "driver: cannot read $rest[0]: $!\n";
    @rest = grep { /\S/ } map { chomp; $_ } <$file>;
    close $file;
    $mode = "script";
}

# Runs as "script", after writing where the script ran from and what launched it into the file named
# by the first argument. A test uses it to tell the verified copy from the package, and a launcher
# from the interpreter it re-executes.
my $info_file;

if ($mode eq "info-script") {
    $info_file = shift @rest;
    $mode = "script";
}

if ($mode eq "script") {
    read_app_hello();
    hello($protocol, $schema);

    if (defined $info_file) {
        open(my $info, ">", $info_file) or die "cannot write $info_file: $!";
        print $info "script=$0\n";
        print $info "launcher=", $ENV{UNITERM_TEST_INTERPRETER} // "", "\n";
        print $info "home=", $ENV{HOME} // "", "\n";
        print $info "lua-init=", $ENV{LUA_INIT} // "", "\n";
        close($info);
    }

    print STDERR "driver ready\n";
    for my $message (map { $json->decode($_) } @rest) {
        resolve_own($message);
        # A command marked "on-click" waits for a canvas click on the shape it names.
        if (defined $message->{"on-click"}) {
            my $shape = delete $message->{"on-click"};
            push @on_click, {shape => $shape, message => $message};
            next;
        }
        if (defined $message->{type}) {
            request($message);
        } else {
            command($message->{name}, $message->{arguments});
        }
    }
    serve();
} elsif ($mode eq "declare") {
    # Sends each declaration in the arguments, a JSON object with a "commands" list, one at a time.
    # It waits for the answer to one before it sends the next, and logs every line it reads. An
    # argument "wait:PATH" waits until that file exists, so a test decides when the next goes. An
    # argument "record:PATH" writes every later line to that file and logs none of them. An
    # argument "command:JSON" sends a command to the driver's own pane, with the JSON's "name" and
    # "arguments", and does not wait for its answer. An argument "request:JSON" sends that message
    # as a request, such as a read request, and waits for its answer. An argument "settle:JSON"
    # sends a command to the driver's own pane as "command:" does, then waits on the handle its
    # reply names, and logs what the wait answers as "settled: JSON". A refusal has no handle, so
    # it is logged as any error is and the next argument goes at once. An argument "listed" waits
    # until an event since the last "settle:" says the pane's folder listing has ended.
    read_app_hello();
    hello($protocol, $schema);
    print STDERR "driver ready\n";
    my $layout_panes;
    for my $text (@rest) {
        if ($text =~ /^wait:(.*)$/) {
            my $path = $1;
            wait_until(sub { -e $path });
            next;
        }
        if ($text =~ /^record:(.*)$/) {
            open($record, ">", $1) or die "cannot write $1: $!";
            $record->autoflush(1);
            next;
        }
        if ($text =~ /^command:(.*)$/) {
            my $own = $json->decode($1);
            command($own->{name}, $own->{arguments});
            next;
        }
        if ($text eq "listed") {
            until (defined $last_partial && !$last_partial) {
                my $line = <STDIN>;
                last unless defined $line;
                observe($json->decode($line));
            }
            next;
        }
        if ($text =~ /^settle:(.*)$/) {
            my $own = $json->decode($1);
            # The tab is found first, so the find's request ID is spent before the command's.
            first_tab();
            # A listing that ended before this command says nothing about what it shows.
            $last_partial = undef;
            my $id = $next_id;
            command($own->{name}, $own->{arguments});
            my $handle;
            while (my $line = <STDIN>) {
                my $message = $json->decode($line);
                observe($message);
                next unless defined $message->{id} && $message->{id} == $id;
                $handle = $message->{result}{handle} if ref $message->{result} eq "HASH";
                last;
            }
            next unless defined $handle;
            my $wait_id = $next_id;
            command("wait", {handle => $handle, "timeout-ms" => 20000});
            while (my $line = <STDIN>) {
                my $message = $json->decode($line);
                observe($message);
                next unless defined $message->{id} && $message->{id} == $wait_id;
                print STDERR "settled: " . $json->encode($message->{result}) . "\n"
                    if defined $message->{result};
                last;
            }
            next;
        }
        if ($text =~ /^request:(.*)$/) {
            my $message = $json->decode($1);
            resolve_own($message);
            resolve_leaves($message, $layout_panes) if $layout_panes;
            $message->{tab} = first_tab() if defined $message->{tab} && $message->{tab} eq "\@first-tab";
            my $id = $next_id;
            request($message);
            while (my $line = <STDIN>) {
                chomp $line;
                my $message = $json->decode($line);
                observe($message);
                if (defined $message->{id} && $message->{id} == $id) {
                    # A layout's reply names the panes that "leafN" in a later request stands for.
                    $layout_panes = $message->{result}{panes}
                        if ref $message->{result} eq "HASH" && ref $message->{result}{panes} eq "ARRAY";
                    last;
                }
            }
            next;
        }
        my $id = $next_id;
        request({type => "declare-commands", %{$json->decode($text)}});
        while (my $line = <STDIN>) {
            chomp $line;
            my $message = $json->decode($line);
            observe($message);
            last if defined $message->{id} && $message->{id} == $id;
        }
    }
    serve();
} elsif ($mode eq "record-after") {
    # Ignores SIGTERM and reads nothing until the file in the first argument exists. It then reads
    # stdin to its end and writes every line it got to the file in the second argument, which
    # appears whole once stdin has ended. A test uses it to see what the app writes after the app
    # has closed the channel.
    $SIG{TERM} = "IGNORE";
    my ($release, $log) = @rest;
    read_app_hello();
    hello($protocol, $schema);
    print STDERR "driver ready\n";
    wait_until(sub { -e $release });
    open(my $out, ">", "$log.part") or die "cannot write $log.part: $!";
    print $out $_ while <STDIN>;
    close($out);
    rename("$log.part", $log);
} elsif ($mode eq "layout") {
    # Sends the layout in its first argument and waits for the answer. Each later argument is a
    # command for the pane at its "leaf" index in the reply, sent once the layout is published. A
    # message marked "later" waits for the user's Next instead, one per press. A typed message marked
    # "await" waits for its answer before the next one is sent. A later message with
    # a type is sent as it is, such as a second layout, with "leafN" panes resolved.
    my ($layout, @commands) = @rest;
    read_app_hello();
    hello($protocol, $schema);
    my $id = $next_id;
    my $body = $json->decode($layout);
    resolve_own($body);
    request({type => "layout", layout => $body});
    my $panes;
    while (my $line = <STDIN>) {
        my $message = $json->decode($line);
        next unless defined $message->{id} && $message->{id} == $id;
        if ($message->{type} eq "reply") {
            $panes = $message->{result}{panes};
            print STDERR "layout published\n";
        } else {
            print STDERR "layout refused: $message->{error}{message}\n";
        }
        last;
    }
    if ($panes) {
        for my $command (map { $json->decode($_) } @commands) {
            my $leaf = delete $command->{leaf};
            my $later = delete $command->{later};
            my $await = delete $command->{await};
            my $message;
            if (defined $command->{type}) {
                resolve_leaves($command, $panes);
                resolve_own($command);
                $message = $command;
            } else {
                $message = {%$command, type => "command", "pane-id" => $panes->[$leaf]{"pane-id"}};
            }
            if ($later) {
                push @on_advance, $message;
            } elsif ($await) {
                my $id = $next_id;
                request($message);
                while (my $line = <STDIN>) {
                    my $answer = $json->decode($line);
                    observe($answer);
                    last if defined $answer->{id} && $answer->{id} == $id;
                }
            } else {
                request($message);
            }
        }
    }
    serve();
} elsif ($mode eq "capture-read" || $mode eq "layout-capture") {
    # capture-read captures the driver's own pane as the first argument says, with the second
    # argument as its tab when it is not "-". layout-capture sends the layout in its first argument,
    # then captures the first pane the layout opened as a full page, with that pane's first tab.
    # Either then reads the PNG one chunk at a time, advancing by the length of each chunk it gets,
    # and joins them. It reports what it joined and the density the PNG records, frees the handle,
    # and reads once more to report the answer for a freed handle.
    read_app_hello();
    hello($protocol, $schema);
    print STDERR "driver ready\n";

    my $ask = sub {
        my ($message) = @_;
        my $id = $next_id;
        request($message);
        while (my $line = <STDIN>) {
            my $answer = $json->decode($line);
            observe($answer);
            return $answer if defined $answer->{id} && $answer->{id} == $id;
        }
        return undef;
    };

    my $capture;
    if ($mode eq "layout-capture") {
        my $body = $json->decode($rest[0]);
        resolve_own($body);
        my $answer = $ask->({type => "layout", layout => $body});
        my $panes = $answer && $answer->{type} eq "reply" ? $answer->{result}{panes} : undef;
        die "no layout\n" unless $panes;
        $capture = {type => "capture", pane => $panes->[1]{"pane-id"}, of => "full-page",
                    tab => $panes->[1]{"tab-id"}};
    } else {
        my ($of, $tab) = @rest;
        $capture = {type => "capture", pane => $own_pane, of => $of};
        $capture->{tab} = $tab if defined $tab && $tab ne "-";
        $capture->{tab} = first_tab() if defined $capture->{tab} && $capture->{tab} eq "\@first-tab";
    }
    my $answer = $ask->($capture);

    # A page that is still loading has nothing to show yet. The capture is sent again, a bounded
    # number of times, and each retry is logged.
    for my $try (1 .. 60) {
        last unless $answer && $answer->{type} eq "error"
            && ($answer->{error}{reason} // "") eq "no-content";
        print STDERR "capture retry $try: no-content\n";
        select(undef, undef, undef, 0.5);
        $answer = $ask->($capture);
    }

    if ($answer && $answer->{type} eq "reply") {
        my ($handle, $size) = ($answer->{result}{handle}, $answer->{result}{size});
        my ($offset, $joined, @lengths) = (0, "");
        while ($offset < $size) {
            my $chunk = $ask->({type => "read-result", handle => $handle, offset => $offset});
            last unless $chunk && $chunk->{type} eq "reply";
            my $bytes = decode_base64($chunk->{result}{data});
            last if $chunk->{result}{offset} != $offset || length($bytes) == 0;
            push @lengths, length($bytes);
            $joined .= $bytes;
            $offset += length($bytes);
        }
        my $signature = "\x89PNG\r\n\x1a\n";
        my $good = length($joined) == $size && substr($joined, 0, 8) eq $signature;
        print STDERR "joined " . length($joined) . " of $size bytes in " . scalar(@lengths)
            . " chunks " . ($good ? "png ok" : "wrong") . "\n";
        print STDERR "chunk lengths: @lengths\n";
        my ($width, $height) = unpack("NN", substr($joined, 16, 8));
        print STDERR "png size: ${width}x${height}\n";
        # The density is read from the PNG's own pHYs chunk, in pixels per meter.
        my $at = index($joined, "pHYs");
        if ($at >= 0) {
            my ($x, $y, $unit) = unpack("NNC", substr($joined, $at + 4, 9));
            printf STDERR "png density: %.3f\n", $x * 0.0254 / 72 if $unit == 1;
        } else {
            print STDERR "png density: none\n";
        }
        $ask->({type => "discard", handle => $handle});
        $ask->({type => "read-result", handle => $handle, offset => 0});
        print STDERR "after discard done\n";
    }
    serve();
} elsif ($mode eq "canvas-export") {
    # Sends each command in the file the first argument names, one JSON message per line, and waits
    # for each answer. It then exports its canvas as SVG, reads the file one chunk at a time at the
    # offset its bytes so far reach, until a read answers with no bytes, and writes what it joined
    # to the file the second argument names. It logs the size, the chunk count, and each offset.
    my ($messages, $out) = @rest;
    open my $file, "<", $messages or die "driver: cannot read $messages: $!\n";
    my @lines = grep { /\S/ } map { chomp; $_ } <$file>;
    close $file;
    read_app_hello();
    hello($protocol, $schema);
    print STDERR "driver ready\n";

    my $ask = sub {
        my ($name, $arguments) = @_;
        my $id = $next_id;
        command($name, $arguments);
        while (my $line = <STDIN>) {
            my $answer = $json->decode($line);
            observe($answer);
            return $answer if defined $answer->{id} && $answer->{id} == $id;
        }
        return undef;
    };

    $ask->($_->{name}, $_->{arguments}) for map { $json->decode($_) } @lines;

    my $exported = $ask->("export-svg", {});
    my $handle = $exported && $exported->{type} eq "reply" ? $exported->{result}{handle} : undef;
    if (defined $handle) {
        my ($joined, @offsets) = ("");
        while (1) {
            my $chunk = $ask->("read-result", {handle => $handle, offset => length($joined)});
            last unless $chunk && $chunk->{type} eq "reply";
            push @offsets, $chunk->{result}{offset};
            my $bytes = decode_base64($chunk->{result}{data});
            last if length($bytes) == 0;
            $joined .= $bytes;
        }
        open(my $written, ">", "$out.part") or die "cannot write $out.part: $!";
        binmode($written);
        print $written $joined;
        close($written);
        rename("$out.part", $out);
        print STDERR "exported " . length($joined) . " bytes in " . (scalar(@offsets) - 1)
            . " chunks at @offsets\n";
    } else {
        print STDERR "export refused\n";
    }
    serve();
} elsif ($mode eq "pending-order") {
    # Sends a command that waits (ID 1), one that answers at once (ID 2), and one that satisfies the
    # wait (ID 3). Replies match by ID, so the wait's reply comes after the second command's. It
    # reports the order the replies arrived in.
    read_app_hello();
    hello($protocol, $schema);
    command("wait-for-notes", {contains => "go"});
    command("set-notes", {text => "not yet"});
    command("set-notes", {text => "go"});
    my @order;
    while (my $line = <STDIN>) {
        my $message = $json->decode($line);
        next unless $message->{type} eq "reply" || $message->{type} eq "error";
        push @order, $message->{id};
        print STDERR "reply order: @order\n" if @order == 3;
    }
} elsif ($mode eq "report-codes") {
    # Sends each command named in the arguments with no arguments, and reports the code string of
    # every error and the ID of every reply, in the order they arrive.
    read_app_hello();
    hello($protocol, $schema);
    command($_, {}) for @rest;
    my $seen = 0;
    while (my $line = <STDIN>) {
        my $message = $json->decode($line);
        next unless $message->{type} eq "reply" || $message->{type} eq "error";
        $seen++;
        my $what = $message->{type} eq "error" ? $message->{error}{code} : "ok";
        print STDERR "answer $message->{id}: $what\n";
    }
} elsif ($mode eq "clipboard-sizes") {
    # Writes one clipboard text of each size in the arguments, every byte a control character, so
    # the JSON encoder escapes each one to six bytes. A test sizes the text, not the argv.
    read_app_hello();
    hello($protocol, $schema);
    request({type => "clipboard-write", text => "\x01" x $_}) for @rest;
    command("status", {});
    serve();
} elsif ($mode eq "env") {
    my ($file) = @rest;
    read_app_hello();
    hello($protocol, $schema);
    open(my $out, ">", $file) or die "cannot write $file: $!";
    print $out "cwd=", `/bin/pwd`;
    print $out "$_=$ENV{$_}\n" for sort keys %ENV;
    close($out);
    serve();
} elsif ($mode eq "hello-protocol") {
    read_app_hello();
    hello($rest[0], $schema);
    command("set-deck", {titles => ["skew"]});
    serve();
} elsif ($mode eq "hello-schema") {
    read_app_hello();
    hello($protocol, $rest[0]);
    command("set-deck", {titles => ["skew"]});
    serve();
} elsif ($mode eq "command-first") {
    command("set-deck", {titles => ["early"]});
    hello($protocol, $schema);
    serve();
} elsif ($mode eq "refuse") {
    my $app = read_app_hello();
    send_message({type => "error",
                  error => {code => "unsupported-version",
                            message => "this driver needs exec protocol 9, not $app->{protocol}"}});
    command("set-deck", {titles => ["refused"]});
    exit 3;
} elsif ($mode eq "malformed") {
    read_app_hello();
    hello($protocol, $schema);
    print "this is not json\n";
    serve();
} elsif ($mode eq "stale-hello") {
    # A hello from another protocol, with keys and a schema shape the current protocol lacks.
    read_app_hello();
    send_message({type => "hello", protocol => $rest[0] + 0, applet => $type,
                  schema => {major => 1, minor => 0}, extra => "from a later hello"});
    command("set-deck", {titles => ["stale"]});
    serve();
} elsif ($mode eq "unknown-key") {
    # A command with a key this protocol does not have, such as one that a changed meaning renamed.
    read_app_hello();
    hello($protocol, $schema);
    send_message({type => "command", id => $next_id++, name => "set-deck",
                  arguments => {titles => ["misread"]}, tab => 3});
    serve();
} elsif ($mode eq "unknown-type") {
    read_app_hello();
    hello($protocol, $schema);
    send_message({type => "retire-me", id => $next_id++});
    serve();
} elsif ($mode eq "partial") {
    read_app_hello();
    hello($protocol, $schema);
    print '{"type":"command","id":1,"name":"set-de';
    exit 0;
} elsif ($mode eq "long-line") {
    read_app_hello();
    hello($protocol, $schema);
    print "x" x (2 * 1024 * 1024);
    sleep 60;
} elsif ($mode eq "flood") {
    read_app_hello();
    hello($protocol, $schema);
    while (1) { command("status", {}); }
} elsif ($mode eq "stall") {
    read_app_hello();
    hello($protocol, $schema);
    print STDERR "stalling\n";
    wait_until(sub { 0 });
} elsif ($mode eq "partial-stderr") {
    # Writes part of a line with no newline, then goes quiet and stays connected.
    read_app_hello();
    hello($protocol, $schema);
    print STDERR "loading";
    serve();
} elsif ($mode eq "stderr-flood") {
    read_app_hello();
    hello($protocol, $schema);
    print STDERR "flood line $_\n" for 1 .. 100000;
    # The pause lets the app drain the bounded ingress, so the last line is not one of the dropped.
    select(undef, undef, undef, 0.5);
    print STDERR "flood done\n";
    serve();
} elsif ($mode eq "ignore-term") {
    $SIG{TERM} = "IGNORE";
    read_app_hello();
    hello($protocol, $schema);
    wait_until(sub { 0 });
} elsif ($mode eq "wait-reply") {
    # Sends one command that waits, and reports the reply when it arrives. A test stops the driver
    # while the command waits, so the reply can only be read after the driver continues.
    read_app_hello();
    hello($protocol, $schema);
    command("wait-for-notes", {contains => "go"});
    while (my $line = <STDIN>) {
        my $message = $json->decode($line);
        print STDERR "waited reply\n" if $message->{type} eq "reply";
    }
} elsif ($mode eq "grandchild") {
    # A background child in the driver's group that ignores SIGTERM and holds stdout open.
    my ($file) = @rest;
    read_app_hello();
    my $child = fork();
    if ($child == 0) {
        $SIG{TERM} = "IGNORE";
        wait_until(sub { 0 });
        exit 0;
    }
    open(my $out, ">", $file) or die "cannot write $file: $!";
    print $out "$child\n";
    close($out);
    hello($protocol, $schema);
    serve();
} elsif ($mode eq "escaped-child") {
    # Starts a child in a session of its own, so the app's kill of the driver's group cannot reach
    # it, and exits at once. The child holds stdout open until the file in the first argument exists.
    # The transport has not ended while it does, though the driver itself is gone. A second
    # argument names a file that the child writes its own pid to, once it has left the group.
    my ($release, $child_file) = @rest;
    read_app_hello();
    hello($protocol, $schema);
    # The app kills the driver's group once the driver exits, so the driver waits until the child
    # has left the group. A driver that exits sooner can take the child with it on a slow machine.
    pipe(my $left, my $leaving) or die "cannot make a pipe: $!";
    my $child = fork();
    if ($child == 0) {
        close($left);
        setsid();
        if (defined $child_file) {
            open(my $out, ">", "$child_file.part") or die "cannot write $child_file.part: $!";
            print $out "$$\n";
            close($out);
            rename("$child_file.part", $child_file);
        }
        syswrite($leaving, "x");
        close($leaving);
        wait_until(sub { -e $release });
        exit 0;
    }
    close($leaving);
    sysread($left, my $signal, 1);
    exit 0;
} elsif ($mode eq "burst-reads") {
    # Makes a result of the first argument's size, then sends every read of it, a chunk apart by
    # the second argument, before it reads a byte of stdin. It then reads the replies in any order
    # and joins the chunks by offset. The result's byte at position p is p mod 251.
    use MIME::Base64;
    my ($size, $chunk, $pause, $member) = @rest;
    read_app_hello();
    # A fourth argument names another pane, so the commands reach the applet as a member command.
    $own_pane = $member if defined $member;
    hello($protocol, $schema);
    command("make-result", {size => $size + 0});
    my $handle;
    while (my $line = <STDIN>) {
        my $message = $json->decode($line);
        next unless $message->{type} eq "reply" && exists $message->{result}{handle};
        $handle = $message->{result}{handle};
        last;
    }
    my $count = int(($size + $chunk - 1) / $chunk);
    my %offset_of;
    for my $index (0 .. $count - 1) {
        $offset_of{$next_id} = $index * $chunk;
        command("read-result", {handle => $handle, offset => $index * $chunk});
    }
    select(undef, undef, undef, $pause // 1.0);
    my %pieces;
    my $busy = 0;
    while (scalar(keys %pieces) + $busy < $count && (my $line = <STDIN>)) {
        my $message = $json->decode($line);
        if ($message->{type} eq "error") { $busy++; next; }
        next unless $message->{type} eq "reply" && exists $message->{result}{data};
        $pieces{$message->{result}{offset}} = decode_base64($message->{result}{data});
    }
    my $joined = "";
    my $position = 0;
    my $good = 1;
    for my $offset (sort { $a <=> $b } keys %pieces) {
        $good = 0 if $offset != $position;
        $joined .= $pieces{$offset};
        $position = $offset + length($pieces{$offset});
    }
    my $pattern = join("", map { chr($_) } 0 .. 250);
    my $expected = substr($pattern x (int($size / 251) + 1), 0, $size);
    print STDERR "joined " . length($joined) . " bytes " . ($joined eq $expected && $good ? "ok" : "wrong")
        . " busy $busy\n";
    serve();
} elsif ($mode eq "busy-reads") {
    # Makes a result, then sends more reads than the app holds before it reads a byte of stdin. The
    # offsets repeat, so a read the app refuses as busy is one it would answer if sent again. It
    # reads every answer, counts the busy refusals, then sends each refused read again and checks
    # that they all work.
    use MIME::Base64;
    my ($size, $chunk, $total) = @rest;
    read_app_hello();
    hello($protocol, $schema);
    command("make-result", {size => $size + 0});
    my $handle;
    while (my $line = <STDIN>) {
        my $message = $json->decode($line);
        next unless $message->{type} eq "reply" && exists $message->{result}{handle};
        $handle = $message->{result}{handle};
        last;
    }
    my $count = int(($size + $chunk - 1) / $chunk);
    my %offset_of;
    for my $index (0 .. $total - 1) {
        my $offset = ($index % $count) * $chunk;
        $offset_of{$next_id} = $offset;
        command("read-result", {handle => $handle, offset => $offset});
    }
    select(undef, undef, undef, 1.0);
    my ($answered, $busy, $failed, @again) = (0, 0, 0);
    while ($answered < $total && (my $line = <STDIN>)) {
        my $message = $json->decode($line);
        next unless $message->{type} eq "reply" || $message->{type} eq "error";
        $answered++;
        if ($message->{type} eq "error") {
            if ($message->{error}{code} eq "busy") { $busy++; push @again, $offset_of{$message->{id}}; }
            else { $failed++; }
        }
    }
    print STDERR "busy $busy of $total failed $failed\n";
    my %again_id;
    for my $offset (@again) {
        $again_id{$next_id} = 1;
        command("read-result", {handle => $handle, offset => $offset});
    }
    my $ok = 0;
    while ($ok < scalar(@again) && (my $line = <STDIN>)) {
        my $message = $json->decode($line);
        next unless $message->{type} eq "reply" || $message->{type} eq "error";
        $ok++ if $message->{type} eq "reply" && $again_id{$message->{id}};
    }
    print STDERR "again $ok of " . scalar(@again) . "\n";
    serve();
} elsif ($mode eq "mixed-reads") {
    # Sends reads before it reads a byte of stdin: the first count are reads of a capture handle,
    # sent as read-result frames, and the second count are reads of a result the fixture made, sent
    # as commands to the member pane the sixth argument names. They are interleaved. A fifth argument
    # names a file, and the driver reads nothing until it exists. Without one it waits a second and
    # a half. It then logs each answer in the
    # order it arrived, with the error's reason, and the totals.
    my ($size, $chunk, $captures, $commands, $gate, $member) = @rest;
    $gate = undef if defined $gate && $gate eq "";
    read_app_hello();
    $own_pane = $member if defined $member && $member ne "";
    hello($protocol, $schema);
    my $handle;
    if ($commands > 0) {
        command("make-result", {size => $size + 0});
        while (my $line = <STDIN>) {
            my $message = $json->decode($line);
            next unless $message->{type} eq "reply" && exists $message->{result}{handle};
            $handle = $message->{result}{handle};
            last;
        }
    }
    my $count = int(($size + $chunk - 1) / $chunk) || 1;
    my $total = $captures + $commands;
    my ($c, $m) = (0, 0);
    for my $index (0 .. $total - 1) {
        if ((($index % 2 == 0) && $c < $captures) || $m >= $commands) {
            request({type => "read-result", handle => "capture-handle", offset => ($c % $count) * $chunk});
            $c++;
        } else {
            command("read-result", {handle => $handle, offset => ($m % $count) * $chunk});
            $m++;
        }
    }
    print STDERR "reads sent\n";
    if (defined $gate) {
        wait_until(sub { -e $gate });
    } else {
        select(undef, undef, undef, 1.5);
    }
    my ($ok, $bad, $seen) = (0, 0, 0);
    while ($seen < $total && (my $line = <STDIN>)) {
        my $message = $json->decode($line);
        next unless $message->{type} eq "reply" || $message->{type} eq "error";
        $seen++;
        if ($message->{type} eq "error") {
            $bad++;
            print STDERR "answer $message->{id}: error " . ($message->{error}{reason} // "none") . "\n";
        } else {
            $ok++;
            print STDERR "answer $message->{id}: ok\n";
        }
    }
    print STDERR "mixed answered $ok errors $bad\n";
    serve();
} elsif ($mode eq "exit") {
    read_app_hello();
    hello($protocol, $schema);
    exit($rest[0] // 0);
} elsif ($mode eq "drain") {
    # A healthy driver that reads everything and answers nothing, the baseline for the stall.
    read_app_hello();
    hello($protocol, $schema);
    1 while <STDIN>;
} elsif ($mode eq "silent") {
    1 while <STDIN>;
} else {
    die "unknown mode $mode\n";
}
