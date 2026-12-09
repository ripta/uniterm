import AppKit
import BrowserModel
import WebKit
import XCTest

@testable import BrowserApplet

/// What compiling and applying a content rule list costs the main thread. WebKit parses the list on
/// the main run loop, so the compile's own wall time is not the cost. The cost is the longest turn of
/// the run loop that stays busy while the compile runs, since that is how long the window stops
/// answering. The rows print milliseconds and bytes. The printed numbers set the byte bounds in
/// `ContentBlockingBounds`, and go in the proposal's As built block.
///
/// The file runs only when `UNITERM_BROWSER_TAB_COST` is set, since the largest list compiles for
/// seconds in a debug build.
@MainActor
final class BrowserBlockingCostTests: XCTestCase, ScaleMeasuring {
  private static let gate = "UNITERM_BROWSER_TAB_COST"

  /// Rules shaped like converted EasyList entries: a third-party host block, a block under a
  /// domain condition, and a hiding selector.
  private func rules(_ count: Int) -> String {
    var entries: [String] = []

    entries.reserveCapacity(count)

    for index in 0..<count {
      switch index % 10 {
      case 0...6:
        entries.append(
          """
          {"trigger":{"url-filter":"^[a-z]+://([^/]+\\\\.)?ad\(index)host\\\\.example\\\\.com[/:]",\
          "resource-type":["image","script"],"load-type":["third-party"]},\
          "action":{"type":"block"}}
          """)

      case 7...8:
        entries.append(
          """
          {"trigger":{"url-filter":"/banner\(index)/","if-domain":["*site\(index).example.org"]},\
          "action":{"type":"block"}}
          """)

      default:
        entries.append(
          """
          {"trigger":{"url-filter":".*"},\
          "action":{"type":"css-display-none","selector":".ad-slot-\(index), #promo-\(index)"}}
          """)
      }
    }

    return "[" + entries.joined(separator: ",") + "]"
  }

  /// The longest stretch the main run loop stays busy between two waits, while `work` runs.
  private final class BusyWatch {
    private var observer: CFRunLoopObserver?
    private var started: ContinuousClock.Instant?
    private(set) var longest = Duration.zero

    func start() {
      let observer = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
        true, 0
      ) { [self] _, activity in
        if activity == .afterWaiting {
          started = .now
        } else if let began = started {
          longest = max(longest, began.duration(to: .now))
          started = nil
        }
      }

      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)

      self.observer = observer
    }

    func stop() {
      if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }
  }

  /// Compiles with the completion-handler form, so the call's own synchronous time is separate from
  /// the wait for WebKit's answer. Returns that time and the longest busy turn that followed.
  private func compile(_ source: String, id: String, in store: WKContentRuleListStore) async throws
    -> (call: Double, busy: Double, wall: Double)
  {
    let watch = BusyWatch()
    let start = ContinuousClock.now

    var call = 0.0

    watch.start()
    defer { watch.stop() }

    _ = try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<WKContentRuleList?, any Error>) in
      let began = ContinuousClock.now

      store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: source) {
        list, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: list)
        }
      }

      call = milliseconds(began.duration(to: .now))
    }

    return (call, milliseconds(watch.longest), milliseconds(start.duration(to: .now)))
  }

  private func lookup(id: String, in store: WKContentRuleListStore) async throws
    -> (call: Double, busy: Double, list: WKContentRuleList)
  {
    let watch = BusyWatch()
    var call = 0.0

    watch.start()
    defer { watch.stop() }

    let list: WKContentRuleList? = try await withCheckedThrowingContinuation { continuation in
      let began = ContinuousClock.now

      store.lookUpContentRuleList(forIdentifier: id) { list, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: list)
        }
      }

      call = milliseconds(began.duration(to: .now))
    }

    return (call, milliseconds(watch.longest), try XCTUnwrap(list))
  }

  private func measure(_ count: Int, in folder: URL) async throws -> String {
    let source = rules(count)
    let store = try XCTUnwrap(WKContentRuleListStore(url: folder))
    let id = "cost-\(count)"

    let compiled = try await compile(source, id: id, in: store)
    let found = try await lookup(id: id, in: store)

    let controller = WKUserContentController()
    let attach = time { controller.add(found.list) }
    let detach = time { controller.removeAllContentRuleLists() }

    let stored = Self.size(of: folder)

    return
      "store \(stored) bytes; rules \(count) bytes \(source.utf8.count) compile call \(format(compiled.call)) ms, wall \(format(compiled.wall)) ms, longest busy turn \(format(compiled.busy)) ms; lookup call \(format(found.call)) ms, longest busy turn \(format(found.busy)) ms; attach \(format(attach)) ms, detach \(format(detach)) ms"
  }

  private static func size(of folder: URL) -> Int {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []

    return names.reduce(0) { total, name in
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: folder.appending(path: name).path)

      return total + ((attributes?[.size] as? Int) ?? 0)
    }
  }

  func testCompileAndLookupCostOnTheMainThread() async throws {
    try requireCostGate(Self.gate)

    let folder = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-blocking-cost-\(UUID().uuidString)", directoryHint: .isDirectory)

    defer { try? FileManager.default.removeItem(at: folder) }

    for count in [1_000, 10_000, 30_000, 50_000, 100_000, 150_000] {
      print("BLOCKING COST \(try await measure(count, in: folder))")
    }
  }

  /// The exact asset the app ships, as the catalog compiles it, with the rule that exempts top
  /// documents added. It prints the same figures as the rows above, so the starter
  /// list is read against the budget the bounds came from: the compile call is the main thread's
  /// cost, and the wall time is what the first protected load can wait for.
  func testTheShippedStarterListCompilesWithinTheBudget() async throws {
    try requireCostGate(Self.gate)

    let data = try StarterListResource.readAsset().get()
    let meta = try StarterListResource.readMeta().get()

    XCTAssertEqual(data.count, meta.bytes)

    let folder = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-blocking-cost-\(UUID().uuidString)", directoryHint: .isDirectory)

    defer { try? FileManager.default.removeItem(at: folder) }

    let store = try XCTUnwrap(WKContentRuleListStore(url: folder))
    let source = try ContentBlockingRules.validate(data).text

    let compiled = try await compile(source, id: "starter", in: store)
    let found = try await lookup(id: "starter", in: store)

    print(
      "STARTER LIST COST rules \(meta.rules) bytes \(data.count) store \(Self.size(of: folder)) bytes; compile call \(format(compiled.call)) ms, wall \(format(compiled.wall)) ms, longest busy turn \(format(compiled.busy)) ms; lookup call \(format(found.call)) ms, longest busy turn \(format(found.busy)) ms"
    )

    XCTAssertLessThan(compiled.call, 100, "the compile call is past the main-thread budget")
    XCTAssertLessThan(compiled.wall, 10_000, "the compile is past the first load's wait")
  }

  /// Rule shapes that differ in what the compile does for each rule. Each takes the rule's number.
  private static let shapes: [(name: String, rule: (Int) -> String)] = [
    (
      "plain",
      { #"{"trigger":{"url-filter":"/ad\#($0)/"},"action":{"type":"block"}}"# }
    ),
    (
      "host",
      {
        #"{"trigger":{"url-filter":"^[a-z]+://([^/]+\\.)?ad\#($0)host\\.example\\.com[/:]","#
          + #""resource-type":["image","script"],"load-type":["third-party"]},"action":{"type":"block"}}"#
      }
    ),
    (
      "wild",
      {
        #"{"trigger":{"url-filter":".*ad\#($0).*banner.*[0-9]+x[0-9]+","#
          + #""resource-type":["image"]},"action":{"type":"block"}}"#
      }
    ),
    (
      "domains",
      {
        #"{"trigger":{"url-filter":"/promo\#($0)/","if-domain":["*a\#($0).example.org","#
          + #""*b\#($0).example.org","*c\#($0).example.org"]},"action":{"type":"block"}}"#
      }
    ),
    (
      "hiding",
      {
        #"{"trigger":{"url-filter":".*"},"action":{"type":"css-display-none","#
          + #""selector":".ad-slot-\#($0), #promo-\#($0), div[data-ad-\#($0)] > a"}}"#
      }
    ),
  ]

  /// The compile call's time on the main thread for each rule shape at several rule counts, five
  /// samples each. A fetched list reaches the compile with no one waiting, so the figure that sets
  /// the bound for a fetched list is the longest call among the shapes at each count. Every sample
  /// compiles in a store of its own, so no sample reuses another's result.
  func testCompileCallForPlainRules() async throws { try await sweepShape("plain") }
  func testCompileCallForHostRules() async throws { try await sweepShape("host") }
  func testCompileCallForWildcardRules() async throws { try await sweepShape("wild") }
  func testCompileCallForDomainRules() async throws { try await sweepShape("domains") }
  func testCompileCallForHidingRules() async throws { try await sweepShape("hiding") }

  private func sweepShape(_ only: String) async throws {
    try requireCostGate(Self.gate)

    let folder = FileManager.default.temporaryDirectory.appending(
      path: "uniterm-blocking-shape-\(UUID().uuidString)", directoryHint: .isDirectory)

    defer { try? FileManager.default.removeItem(at: folder) }

    let store = try XCTUnwrap(WKContentRuleListStore(url: folder))

    for (name, rule) in Self.shapes where name == only {
      for count in [10_000, 25_000, 50_000, 75_000] {
        let source = "[" + (0..<count).map(rule).joined(separator: ",") + "]"
        var samples: [Double] = []

        for sample in 0..<5 {
          let id = "shape-\(name)-\(count)-\(sample)"

          samples.append(try await compile(source, id: id, in: store).call)
          try await store.removeContentRuleList(forIdentifier: id)
        }

        let line = samples.sorted().map { format($0) }.joined(separator: " ")

        print("SHAPE COST \(name) rules \(count) bytes \(source.utf8.count) call ms \(line)")
      }
    }
  }
}
