import ChildGuard
import ChildGuardWire
import Darwin
import Foundation
import HelperHost

// A stand-in for the app. It starts the guard the way the app does, registers the children the test
// names, and says "ready" once the guard holds every one. The test then kills it, as a crash or a
// force quit would.
//
// Arguments: the guard executable, the guard's grace in milliseconds, then one child per word as
// `kind:pid:startedMicroseconds` with an optional fourth part. `skip` leaves the child out, which is
// how a run with no guard looks. `unregister` registers the child and drops it again. A flag
// `--stand-down` quits in order after the ready line, as the app does.

setvbuf(stdout, nil, _IOLBF, 0)

let arguments = CommandLine.arguments

guard arguments.count >= 3, let grace = Int64(arguments[2]) else {
  FileHandle.standardError.write(Data("usage: fixture <guard> <grace-ms> [child...]\n".utf8))
  exit(64)
}

let standDown = arguments.contains("--stand-down")
let client = ChildGuardClient(
  location: HelperLocation(url: URL(fileURLWithPath: arguments[1])), grace: .milliseconds(grace))

var held: [UInt32] = []

for word in arguments.dropFirst(3) where !word.hasPrefix("--") {
  let parts = word.split(separator: ":").map(String.init)

  guard parts.count >= 3, let pid = pid_t(parts[1]), let started = Int(parts[2]) else {
    print("bad child \(word)")
    exit(65)
  }

  let kind: ChildKind = parts[0] == "exec" ? .exec : .terminal
  let action = parts.count > 3 ? parts[3] : ""

  if action == "skip" { continue }

  guard let id = client.register(leader: pid, startedMicroseconds: started, kind: kind) else {
    print("refused \(word)")
    exit(66)
  }

  if action == "unregister" {
    guard client.waitUntilRegistered(id, timeout: 20) else {
      print("unacknowledged \(word)")
      exit(67)
    }

    client.unregister(id)
  } else {
    held.append(id)
  }
}

for id in held {
  guard client.waitUntilRegistered(id, timeout: 20) else {
    print("unacknowledged \(id)")
    exit(67)
  }
}

// The client starts its helper in the background, so the first one may not be there yet.
var helper = client.helperPID
let helperDeadline = Date().addingTimeInterval(20)

while helper == nil, Date() < helperDeadline {
  usleep(10_000)
  helper = client.helperPID
}

guard let first = helper else {
  print("no guard started")
  exit(68)
}

print("ready \(first)")

if standDown {
  client.standDown()

  // The guard exits on its own. The fixture goes once the stand-down has left.
  exit(0)
}

while true {
  if let current = client.helperPID, current != first,
    held.allSatisfy({ client.waitUntilRegistered($0, timeout: 0) })
  {
    print("respawned \(current)")

    while true { sleep(60) }
  }

  usleep(10_000)
}
