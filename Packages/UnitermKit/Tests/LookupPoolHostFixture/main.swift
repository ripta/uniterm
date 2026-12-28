import Darwin
import Foundation
import HelperHost
import LookupPool
import LookupWire

// A stand-in for the app. It takes one command a line on its standard input:
//
//   ask <tag> terminal|pane|nopane info|list <path>
//   withdraw <tag>
//   watch <tag> <path>
//   relist <tag> <path>
//   stop <tag>
//   helpers
//   quit
//
// It prints one line for each event and for each thing that happens to a helper, with the seconds
// since it started. The helper it runs is its first argument.

let begun = ContinuousClock.now
let output = NSLock()

@Sendable func say(_ text: String) {
  let (seconds, attoseconds) = (ContinuousClock.now - begun).components
  let elapsed = Double(seconds) + Double(attoseconds) / 1e18

  output.lock()
  defer { output.unlock() }

  print(String(format: "%.3f ", elapsed) + text)
  fflush(stdout)
}

/// The real helper, with each thing that happens to it said.
struct SpokenStarter: LookupHelperStarting {
  let real: LookupHelperStarter

  func start(
    events: @escaping @Sendable (HelperRead<LookupIncoming>) -> Void
  ) throws -> any LookupHelperLink {
    let started = StartedPID()
    let link = try real.start { event in
      let pid = started.pid

      switch event {
      case .message: break
      case .violation(let text): say("violation \(pid) \(text)")
      case .closed: say("closed \(pid)")
      case .exitDelayed: say("exit-delayed \(pid)")
      case .exited(let status): say("exited \(pid) \(HelperProcess.describe(status: status))")
      }

      events(event)
    }

    started.set(link.processID)
    say("started \(link.processID)")

    return SpokenLink(real: link)
  }
}

final class StartedPID: @unchecked Sendable {
  private let lock = NSLock()
  private var value: pid_t = 0

  var pid: pid_t {
    lock.lock()
    defer { lock.unlock() }

    return value
  }

  func set(_ pid: pid_t) {
    lock.lock()
    defer { lock.unlock() }

    value = pid
  }
}

struct SpokenLink: LookupHelperLink {
  let real: any LookupHelperLink

  var processID: pid_t { real.processID }

  func send(_ message: LookupAppMessage) throws {
    try real.send(message)
  }

  func kill() {
    say("kill \(processID)")
    real.kill()
  }
}

func describe(_ event: LookupEvent) -> String {
  switch event {
  case .opened(_, let isWatched): return isWatched ? "opened watched" : "opened"
  case .entries(let entries): return "entries \(entries.count)"
  case .restarted: return "restarted"
  case .watching: return "watching"
  case .changed: return "changed"
  case .watchLost(let loss): return "watch-lost \(loss)"
  case .finished(.yes(.listed)): return "yes listed"
  case .finished(.yes(.info(let info, _))): return "yes \(info.kind)"
  case .finished(.yes): return "yes"
  case .finished(.no(let failure)): return "no \(failure)"
  case .finished(.unchecked(let reason)): return "unchecked \(reason.message)"
  }
}

guard CommandLine.arguments.count == 2 else { exit(64) }

let pool = LookupPool(
  starter: SpokenStarter(
    real: LookupHelperStarter(
      location: HelperLocation(url: URL(fileURLWithPath: CommandLine.arguments[1])))))
var tickets: [String: LookupTicket] = [:]
var watches: [String: LookupWatchHandle] = [:]

/// Lists a folder under the tag's watch, which the listing starts.
@MainActor
func list(_ tag: String, _ path: LookupPath) {
  say("asked \(tag)")
  tickets[tag] = pool.start(.list(path, watch: watches[tag]), for: .pane) {
    say("event \(tag) \(describe($0))")
  }
}

say("ready \(getpid())")

while let line = readLine() {
  let words = line.split(separator: " ", maxSplits: 4).map(String.init)

  switch words.first {
  case "ask" where words.count == 5:
    let tag = words[1]
    let askers: [String: LookupAsker] = [
      "terminal": .terminalCheck, "pane": .pane, "nopane": .noPane,
    ]

    guard let asker = askers[words[2]], let path = LookupPath(words[4]) else {
      say("bad \(line)")
      continue
    }

    let lookup: Lookup =
      words[3] == "list" ? .list(path, watch: nil) : .info(path, followsLink: true)

    say("asked \(tag)")
    tickets[tag] = pool.start(lookup, for: asker) { say("event \(tag) \(describe($0))") }

  case "watch" where words.count >= 3, "relist" where words.count >= 3:
    let tag = words[1]
    let text = line.split(separator: " ", maxSplits: 2).map(String.init)[2]

    guard let path = LookupPath(text) else {
      say("bad \(line)")
      continue
    }

    if words[0] == "watch" {
      watches[tag] = pool.makeFolderWatch { say("watch \(tag) \($0)") }
    }

    list(tag, path)

  case "stop" where words.count == 2:
    say("stop \(words[1])")
    watches[words[1]]?.stop()

  case "withdraw" where words.count == 2:
    say("withdraw \(words[1])")
    tickets[words[1]]?.withdraw()

  case "helpers":
    say("helpers " + pool.helperProcessIDs.map(String.init).joined(separator: " "))

  case "quit":
    pool.endAll()
    say("quit")
    exit(0)

  default:
    say("bad \(line)")
  }
}
