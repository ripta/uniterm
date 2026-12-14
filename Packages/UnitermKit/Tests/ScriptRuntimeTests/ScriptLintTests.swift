import CJanet
import Foundation
import ScriptWire
import XCTest

@testable import ScriptRuntime

/// The lint's reading of a file, with Janet's own parser and no app. Each case is source text and
/// the findings the lint makes of it. The lint evaluates nothing, so none of these files runs.
///
/// These cases prove what the lint reports for a literal call, an alias, a prefix, a macro, a
/// shadowing binding, and each way to reach a call without its name. They cannot prove that a
/// file the lint calls clean is accepted at run time. The call boundary decides that.
final class ScriptLintTests: XCTestCase {
  private func declaration(_ kinds: [String]) -> String {
    let permissions = kinds.map { "{:kind :\($0)}" }.joined(separator: "\n  ")

    return "(declare-permissions\n  \(permissions))\n"
  }

  private func findings(
    _ source: String, file: StaticString = #filePath, line: UInt = #line
  ) -> [ScriptLint.Finding] {
    let outcome = ScriptLint.lint(Data(source.utf8))

    guard case .report(let found, _) = outcome else {
      XCTFail("the lint could not read the source: \(outcome)", file: file, line: line)

      return []
    }

    return found
  }

  private func summary(_ found: [ScriptLint.Finding]) -> [String] {
    found.map { "\($0.line):\($0.column) \($0.kind) \($0.message)" }
  }

  private struct Case {
    let name: String
    let source: String
    let kinds: [ScriptLint.Finding.Kind]
    let fragments: [String]
  }

  // MARK: Powers

  /// Catches a declared direct-method power reported unused while its helper is called. A helper is
  /// a sent command, so each kind counts as used by it, and a file that sends none still reports
  /// the kind.
  func testTheDirectMethodKindsAreUsedByTheirHelpers() {
    let helpers = [
      ("browser-network-read", "(browser/watch-resource-loads t)"),
      ("browser-network-read", "(browser/watch-network t)"),
      ("browser-network-read", "(browser/get-response-body t \"r1\")"),
      ("browser-emulation", "(browser/set-device-scale t 2)"),
      ("browser-console", "(browser/watch-console t)"),
      ("browser-network-control", "(browser/add-interception t \"http://x.test/\")"),
      ("browser-network-control", "(browser/continue-request t \"i1\")"),
      ("browser-network-control", "(browser/mock-response t \"i1\" 200)"),
      ("browser-network-control", "(browser/fail-request t \"i1\")"),
      ("browser-network-control", "(browser/set-cache-disabled t true)"),
      ("browser-network-control", "(browser/set-network-throttle t)"),
      ("browser-debug", "(browser/watch-debugger t)"),
      ("browser-debug", "(browser/set-breakpoint t 3 :url \"http://x.test/a.js\")"),
      ("browser-debug", "(browser/evaluate-on-frame t 0 \"1\")"),
      ("browser-debug", "(browser/start-profile t 100)"),
      ("browser-inspector-raw", "(browser/watch-raw t)"),
      ("browser-inspector-raw", "(browser/send-raw t \"Runtime.evaluate\")"),
      ("browser-inspector-raw", "(browser/next-raw-events t)"),
      ("browser-input", "(browser/run-gesture-script t \"return 1\")"),
    ]

    for (kind, call) in helpers {
      let source =
        "(declare-permissions {:kind :pane-control} {:kind :\(kind)})\n"
        + "(import uniterm/browser)\n\(call)\n"

      XCTAssertFalse(
        findings(source).contains { $0.kind == .unusedPower },
        "\(kind): \(summary(findings(source)))"
      )

      let idle =
        "(declare-permissions {:kind :pane-control} {:kind :\(kind)})\n(import uniterm)\n"
        + "(uniterm/list-windows)\n"

      XCTAssertTrue(findings(idle).contains { $0.kind == .unusedPower }, kind)
    }
  }

  /// Catches a call reported against the wrong power, a declared power reported unused while a
  /// call uses it, and a power the file never uses going unreported.
  func testLiteralCallsAreComparedWithTheDeclaration() {
    let cases = [
      Case(
        name: "all declared and used",
        source: declaration(["pane-control", "clipboard-read"])
          + "(import uniterm)\n(uniterm/list-windows)\n(uniterm/read-clipboard)\n",
        kinds: [], fragments: []),
      Case(
        name: "an undeclared clipboard read",
        source: declaration(["pane-control"])
          + "(import uniterm)\n(uniterm/list-windows)\n(uniterm/read-clipboard)\n",
        kinds: [.undeclaredPower],
        fragments: ["uniterm/read-clipboard needs clipboard-read"]),
      Case(
        name: "an undeclared write",
        source: declaration(["clipboard-read"])
          + "(import uniterm)\n(uniterm/write-clipboard \"x\")\n(uniterm/read-clipboard)\n",
        kinds: [.undeclaredPower], fragments: ["needs clipboard-write"]),
      Case(
        name: "a declared power that is never used",
        source: declaration(["pane-control", "clipboard-write"])
          + "(import uniterm)\n(uniterm/send {:pane 1} \"a.csv\" \"x\")\n",
        kinds: [.unusedPower], fragments: ["declares clipboard-write but never uses it"]),
      Case(
        name: "an undeclared ask helper",
        source: declaration(["pane-control"])
          + "(import uniterm)\n(uniterm/list-windows)\n(uniterm/ask-text \"Name?\")\n",
        kinds: [.undeclaredPower], fragments: ["uniterm/ask-text needs ask-user"]),
      Case(
        name: "a declared ask used through ask and a helper",
        source: declaration(["ask-user"])
          + "(import uniterm)\n(uniterm/ask {:items []})\n(uniterm/ask-confirm \"Sure?\")\n",
        kinds: [], fragments: []),
      Case(
        name: "a capture is pane control, and a declared pane capture is used by it",
        source: declaration(["pane-control", "pane-capture"])
          + "(import uniterm)\n(def shot (uniterm/capture :own-tab))\n"
          + "(uniterm/read-capture (shot :handle))\n(uniterm/discard-capture (shot :handle))\n",
        kinds: [], fragments: []),
      Case(
        name: "a capture with no pane control declared",
        source: declaration(["pane-capture"]) + "(import uniterm)\n(uniterm/capture :own-tab)\n",
        kinds: [.undeclaredPower], fragments: ["uniterm/capture needs pane-control"]),
      Case(
        name: "posting status needs no power",
        source: declaration([]) + "(import uniterm)\n(uniterm/post-status :info \"hi\")\n",
        kinds: [], fragments: []),
      Case(
        name: "api-version needs no power",
        source: declaration([]) + "(import uniterm)\n(print (uniterm/api-version))\n",
        kinds: [], fragments: []),
      Case(
        name: "post-status does not use pane control",
        source: declaration(["pane-control"])
          + "(import uniterm)\n(uniterm/post-status :info \"hi\")\n",
        kinds: [.unusedPower], fragments: ["declares pane-control but never uses it"]),
      Case(
        name: "a name uniterm does not offer",
        source: declaration([]) + "(import uniterm)\n(uniterm/nope)\n",
        kinds: [.unknownFunction], fragments: ["uniterm/nope is not a function uniterm offers"]),
      Case(
        name: "calls inside a nested structure",
        source: declaration([])
          + "(import uniterm)\n(def table @{:r [uniterm/read-clipboard] :w {:f uniterm/write-clipboard}})\n",
        kinds: [.undeclaredPower, .undeclaredPower], fragments: []),
      Case(
        name: "quoted calls and text are data",
        source: declaration([])
          + "(import uniterm)\n(def a '(uniterm/read-clipboard))\n(def b \"uniterm/send\")\n"
          + "# uniterm/write-clipboard\n",
        kinds: [], fragments: []),
    ]

    for item in cases {
      let found = findings(item.source)

      XCTAssertEqual(found.map(\.kind), item.kinds, "\(item.name): \(summary(found))")

      for fragment in item.fragments {
        XCTAssertTrue(
          found.contains { $0.message.contains(fragment) }, "\(item.name): \(summary(found))")
      }
    }
  }

  /// Catches a finding that points at the wrong place. A call is reported at the form that holds
  /// it, and an unused power at the declaration.
  func testFindingsCarryTheirLineAndColumn() {
    let found = findings(
      declaration(["clipboard-write"]) + "(import uniterm)\n\n  (uniterm/read-clipboard)\n")

    XCTAssertEqual(found.map(\.line), [1, 5])
    XCTAssertEqual(found.map(\.column), [1, 3])
  }

  /// Catches a capability reported as unused. Its uses are Janet's own functions, which the lint
  /// does not see.
  func testADeclaredCapabilityIsNeverReportedUnused() {
    let source =
      "(declare-permissions {:kind :capability :name :fs-read})\n(print \"hi\")\n"

    XCTAssertEqual(summary(findings(source)), [])
  }

  // MARK: Names

  /// Catches a name form the lint misses: a prefix, an alias, a bare use, and a file that imports
  /// the module twice.
  func testEveryWayToNameTheModuleIsResolved() {
    let cases = [
      Case(
        name: "import with a prefix alias",
        source: "(import uniterm :as u)\n(u/read-clipboard)\n",
        kinds: [.undeclaredPower], fragments: ["u/read-clipboard needs clipboard-read"]),
      Case(
        name: "import with a prefix string",
        source: "(import uniterm :prefix \"ut-\")\n(ut-read-clipboard)\n",
        kinds: [.undeclaredPower], fragments: ["ut-read-clipboard needs"]),
      Case(
        name: "use",
        source: "(use uniterm)\n(read-clipboard)\n",
        kinds: [.undeclaredPower], fragments: ["read-clipboard needs clipboard-read"]),
      Case(
        name: "a string module name",
        source: "(import \"uniterm\" :as u)\n(u/write-clipboard \"x\")\n",
        kinds: [.undeclaredPower], fragments: ["u/write-clipboard needs clipboard-write"]),
      Case(
        name: "an import that follows its use",
        source: "(defn f [] (u/read-clipboard))\n(import uniterm :as u)\n",
        kinds: [.undeclaredPower], fragments: []),
      Case(
        name: "an alias of a function",
        source: "(import uniterm)\n(def f uniterm/read-clipboard)\n(f)\n(f)\n",
        kinds: [.undeclaredPower], fragments: ["uniterm/read-clipboard needs"]),
      Case(
        name: "the function passed as a value",
        source: "(import uniterm :as u)\n(map u/write-clipboard [\"a\"])\n",
        kinds: [.undeclaredPower], fragments: ["u/write-clipboard needs"]),
      Case(
        name: "another module is not uniterm",
        source: "(import json)\n(json/send 1)\n(def u/send 1)\n",
        kinds: [], fragments: []),
      Case(
        name: "the other prefix is not bound",
        source: "(import uniterm :as u)\n(uniterm/read-clipboard)\n",
        kinds: [], fragments: []),
    ]

    for item in cases {
      let found = findings(item.source)

      XCTAssertEqual(found.map(\.kind), item.kinds, "\(item.name): \(summary(found))")

      for fragment in item.fragments {
        XCTAssertTrue(
          found.contains { $0.message.contains(fragment) }, "\(item.name): \(summary(found))")
      }
    }
  }

  /// Catches a local binding that shares a module function's name being reported as a call.
  func testALocalBindingThatShadowsAModuleFunctionIsNotACall() {
    let cases = [
      "(use uniterm)\n(defn f [send] (send 1))\n",
      "(use uniterm)\n(let [send print] (send 1))\n",
      "(use uniterm)\n(each send [print] (send 1))\n",
      "(use uniterm)\n(def {:a send} {:a print})\n(send 1)\n",
      "(use uniterm)\n(defn send [x] x)\n(send 1)\n",
      "(import uniterm :as u)\n(def u/read-clipboard 1)\n(print u/read-clipboard)\n",
      "(use uniterm)\n(loop [send :in [print]] (send 1))\n",
      "(use uniterm)\n(try (error 1) ([send] (send 1)))\n",
      "(use uniterm)\n(fn [send] (send 1))\n",
    ]

    for source in cases {
      XCTAssertEqual(summary(findings(source)), [], source)
    }

    XCTAssertEqual(
      findings("(use uniterm)\n(defn f [send] (send 1))\n(send 2)\n").map(\.kind),
      [.undeclaredPower], "a binding ends with its scope")
  }

  // MARK: Dynamic calls

  /// Catches a way to reach a module function without its name that the lint reports as nothing.
  /// Each also stops the lint from claiming a declared power is unused.
  func testAnythingThatReachesACallWithoutItsNameCouldMakeAnyCall() {
    let dynamic = [
      "(eval '(+ 1 2))",
      "(eval-string \"(uniterm/read-clipboard)\")",
      "(compile '(+ 1 2))",
      "(def s (symbol \"uniterm/\" \"read-clipboard\"))",
      "(def k (keyword \"read-clipboard\"))",
      "(dyn :current-env)",
      "(dyn k)",
      "(get (curenv) 'uniterm/send)",
      "(require \"uniterm\")",
      "(import* name)",
      "(import ,name)",
      "(module/cache \"uniterm\")",
      "(dofile \"x.janet\")",
      "(resolve 'x)",
      "(map eval [1])",
      "(fiber/getenv (fiber/current))",
      "(unmarshal b)",
      "(use ,m)",
    ]

    for line in dynamic {
      let source =
        declaration(["clipboard-read"]) + "(import uniterm)\n(def name 1)(def k 1)\n" + line + "\n"
      let found = findings(source)

      XCTAssertTrue(found.contains { $0.kind == .dynamicCall }, "\(line): \(summary(found))")
      XCTAssertFalse(found.contains { $0.kind == .unusedPower }, "\(line): \(summary(found))")
      XCTAssertTrue(
        found.contains { $0.message.contains("could make any call") }, "\(line): \(summary(found))")
    }
  }

  /// Catches a harmless use of dyn, and of names that only look dynamic, being reported.
  func testOrdinaryUsesOfDynAndNearbyNamesAreNotDynamic() {
    let source = """
      (import uniterm)
      (def args (dyn :args))
      (def s (string "a" "b"))
      (print (keyword? :a) (symbol? 'a))
      (apply print [1 2])
      """

    XCTAssertEqual(summary(findings(source)), [])
  }

  // MARK: Macros

  /// Catches a macro whose expansion reaches a call going unseen. A literal mention resolves, and a
  /// name built in the macro is a dynamic call.
  func testAMacroThatMentionsACallIsResolvedAndOneThatBuildsANameIsDynamic() {
    let literal = findings(
      "(import uniterm)\n(defmacro paste [] ~(uniterm/write-clipboard \"x\"))\n(paste)\n")

    XCTAssertEqual(literal.map(\.kind), [.undeclaredPower])
    XCTAssertTrue(literal[0].message.contains("clipboard-write"))

    let quoted = findings("(import uniterm)\n(defmacro paste [] '(uniterm/read-clipboard))\n")

    XCTAssertEqual(quoted.map(\.kind), [.undeclaredPower])

    let built = findings(
      "(import uniterm)\n(defmacro call [n] ~(,(symbol \"uniterm/\" n)))\n(call \"read-clipboard\")\n"
    )

    XCTAssertTrue(built.contains { $0.kind == .dynamicCall }, "\(summary(built))")

    let passed = findings(
      "(import uniterm)\n(defmacro twice [f] ~(do (,f) (,f)))\n(twice uniterm/read-clipboard)\n")

    XCTAssertEqual(passed.map(\.kind), [.undeclaredPower])
  }

  /// Catches template text outside a macro being reported as a call. It is data until a macro
  /// returns it, and a macro is checked above.
  func testTemplateTextOutsideAMacroIsData() {
    let found = findings(
      "(import uniterm)\n(def t ~(uniterm/read-clipboard ,(uniterm/write-clipboard \"x\")))\n")

    XCTAssertEqual(found.count, 1, "\(summary(found))")
    XCTAssertTrue(found[0].message.contains("write-clipboard"))
  }

  // MARK: Path reading

  /// Catches a declared path-read power reported unused in a file that sends a command, and one
  /// that sends none going unreported. A command is the only call whose argument can name a path.
  func testPathReadIsUsedByASentCommandAndUnusedOtherwise() {
    let declared =
      "(declare-permissions {:kind :pane-control}\n"
      + "  {:kind :path-read :directories [\"/tmp\"]})\n"
    let sends =
      "(import uniterm)\n(uniterm/send-command p \"fixture-paths\" [0 0] \"read-file\" {})\n"

    XCTAssertEqual(summary(findings(declared + sends)), [])

    let idle = findings(declared + "(import uniterm)\n(uniterm/list-windows)\n")

    XCTAssertEqual(idle.map(\.kind), [.unusedPower])
    XCTAssertTrue(idle[0].message.contains("path-read"))
  }

  /// Catches a file open that the lint does not tie to path-read, or that leaves the powers it may
  /// use reported unused. An open in a file that does not declare path-read needs it. A file that
  /// opens files and declares pane-control and browser-navigation uses both, since an open may make
  /// a pane, and a pane that loads a page. The suggestion for a file that declares nothing names
  /// path-read with its directories, since a declaration without them is refused.
  func testAFileOpenNeedsPathReadAndUsesThePowersItsPaneMayNeed() {
    let open = "(import uniterm)\n(uniterm/open-file \"/tmp/a.txt\")\n"

    let undeclared = findings(declaration(["pane-control"]) + open)

    XCTAssertEqual(undeclared.map(\.kind), [.undeclaredPower], "\(summary(undeclared))")
    XCTAssertTrue(
      undeclared[0].message.contains("open-file needs path-read"), undeclared[0].message)

    let declared =
      "(declare-permissions {:kind :pane-control} {:kind :browser-navigation}\n"
      + "  {:kind :path-read :directories [\"/tmp\"]})\n"

    XCTAssertEqual(summary(findings(declared + open)), [])

    let idle = findings(
      "(declare-permissions {:kind :pane-control} {:kind :browser-navigation})\n"
        + "(import uniterm)\n(uniterm/post-status :info \"x\")\n")

    XCTAssertEqual(idle.map(\.kind), [.unusedPower, .unusedPower], "\(summary(idle))")

    if case .report(_, let suggestion) = ScriptLint.lint(Data(open.utf8)) {
      let form = "(declare-permissions {:kind :path-read :directories [\"/path/to/folder\"]})"

      XCTAssertEqual(suggestion, "add \(form) as the file's first form")
      XCTAssertEqual(summary(findings(form + "\n" + open)), [], "the suggested form is refused")
    } else {
      XCTFail("the lint could not read the source")
    }
  }

  // MARK: The browser module

  /// Catches a call of the `uniterm/browser` module that the lint does not count as a sent command.
  /// Its `capabilities` helper sends a command to a pane, so a file that declares pane control and
  /// only calls it uses the power, and a file that calls it without declaring pane control needs
  /// it. Each way to name the module resolves, and a module of another name or an import of
  /// `uniterm` alone binds no `browser/` prefix.
  func testTheBrowserModulesHelperCountsAsASentCommand() {
    let declared = declaration(["pane-control"])
    let cases = [
      Case(
        name: "declared and used",
        source: declared + "(import uniterm/browser)\n(browser/capabilities p)\n",
        kinds: [], fragments: []),
      Case(
        name: "undeclared",
        source: "(declare-permissions)\n(import uniterm/browser)\n(browser/capabilities p)\n",
        kinds: [.undeclaredPower], fragments: ["browser/capabilities needs pane-control"]),
      Case(
        name: "an alias",
        source: declared + "(import uniterm/browser :as b)\n(b/capabilities p)\n",
        kinds: [], fragments: []),
      Case(
        name: "a prefix string",
        source: declared + "(import uniterm/browser :prefix \"web-\")\n(web-capabilities p)\n",
        kinds: [], fragments: []),
      Case(
        name: "use",
        source: declared + "(use uniterm/browser)\n(capabilities p)\n",
        kinds: [], fragments: []),
      Case(
        name: "a string module name",
        source: declared + "(import \"uniterm/browser\" :as b)\n(b/capabilities p)\n",
        kinds: [], fragments: []),
      Case(
        name: "the event helpers",
        source: declared
          + "(import uniterm/browser)\n(def r (browser/events p t))\n"
          + "(browser/wait-for r \"navigation-finished\" 1000)\n"
          + "(browser/each-event r (fn [e] :stop))\n",
        kinds: [], fragments: []),
      Case(
        name: "the result and page helpers",
        source: declared
          + "(import uniterm/browser)\n(def h (browser/pdf t))\n"
          + "(browser/await-bytes r h 1000)\n(browser/find-text t \"x\")\n"
          + "(browser/await-find r h 1000)\n"
          + "(browser/page-settings t :zoom 2)\n",
        kinds: [], fragments: []),
      Case(
        name: "the cookie helpers",
        source: declared
          + "(import uniterm/browser)\n(def h (browser/get-cookies t \"https://a.test\"))\n"
          + "(browser/set-cookie t \"https://a.test\" \"n\" \"v\" :http-only true)\n"
          + "(browser/await-cookies r h 1000)\n",
        kinds: [], fragments: []),
      Case(
        name: "the input helpers",
        source: declared
          + "(import uniterm/browser)\n(browser/click t 1 2)\n(browser/scroll t 1 2 :delta-y 3)\n"
          + "(browser/press-key t :enter)\n(browser/type-text t \"x\")\n",
        kinds: [], fragments: []),
      Case(
        name: "the direct method helpers",
        source: declared
          + "(import uniterm/browser)\n(browser/watch-resource-loads t)\n"
          + "(browser/run-gesture-script t \"return 1\" :world :page)\n"
          + "(browser/set-device-scale t 2)\n(browser/set-timezone t \"Asia/Tokyo\")\n",
        kinds: [], fragments: []),
      Case(
        name: "a page helper, undeclared",
        source: "(declare-permissions)\n(import uniterm/browser)\n(browser/pdf t)\n",
        kinds: [.undeclaredPower], fragments: ["browser/pdf needs pane-control"]),
      Case(
        name: "the event helpers, undeclared",
        source: "(declare-permissions)\n(import uniterm/browser)\n(browser/wait-for r \"x\" 1)\n",
        kinds: [.undeclaredPower], fragments: ["browser/wait-for needs pane-control"]),
      Case(
        name: "declared and never called",
        source: declared + "(import uniterm/browser)\n",
        kinds: [.unusedPower], fragments: ["pane-control but never uses it"]),
      Case(
        name: "importing uniterm alone binds no browser prefix",
        source: "(declare-permissions)\n(import uniterm)\n(browser/capabilities p)\n",
        kinds: [], fragments: []),
      Case(
        name: "another module's browser prefix",
        source: "(declare-permissions)\n(import json :as browser)\n(browser/capabilities p)\n",
        kinds: [], fragments: []),
    ]

    for item in cases {
      let found = findings(item.source)

      XCTAssertEqual(found.map(\.kind), item.kinds, "\(item.name): \(summary(found))")

      for fragment in item.fragments {
        XCTAssertTrue(
          found.contains { $0.message.contains(fragment) }, "\(item.name): \(summary(found))")
      }
    }
  }

  // MARK: The canvas module

  /// Catches a call of the `uniterm/canvas` module that the lint does not count as a sent command,
  /// and a misspelled helper it would let pass. Each helper sends canvas commands, so it uses pane
  /// control, and each way to name the module resolves. A name the module does not export is
  /// unknown.
  func testTheCanvasModulesHelpersCountAsSentCommands() {
    let declared = declaration(["pane-control"])
    let cases = [
      Case(
        name: "declared and used",
        source: declared
          + "(import uniterm/canvas)\n(def d (canvas/diagram p))\n(canvas/node d \"a\")\n",
        kinds: [], fragments: []),
      Case(
        name: "undeclared",
        source: "(declare-permissions)\n(import uniterm/canvas)\n(canvas/node d \"a\")\n",
        kinds: [.undeclaredPower], fragments: ["canvas/node needs pane-control"]),
      Case(
        name: "an alias",
        source: declared + "(import uniterm/canvas :as c)\n(c/connect d a b)\n",
        kinds: [], fragments: []),
      Case(
        name: "a prefix string",
        source: declared + "(import uniterm/canvas :prefix \"draw-\")\n(draw-move-node d a 1 2)\n",
        kinds: [], fragments: []),
      Case(
        name: "use",
        source: declared + "(use uniterm/canvas)\n(remove-node d a)\n",
        kinds: [], fragments: []),
      Case(
        name: "import*",
        source: declared + "(import* \"uniterm/canvas\" :as \"c\")\n(c/graph d [] [])\n",
        kinds: [], fragments: []),
      Case(
        name: "a string module name",
        source: declared + "(import \"uniterm/canvas\" :as c)\n(c/batch d f)\n",
        kinds: [], fragments: []),
      Case(
        name: "the other helpers",
        source: declared
          + "(import uniterm/canvas)\n(canvas/update-node d a :label \"b\")\n"
          + "(canvas/disconnect d e)\n(canvas/box d a)\n(canvas/revision d)\n"
          + "(canvas/layout d :direction :lr)\n",
        kinds: [], fragments: []),
      Case(
        name: "a misspelled helper",
        source: declared + "(import uniterm/canvas)\n(canvas/node d \"a\")\n(canvas/typo d)\n",
        kinds: [.unknownFunction], fragments: ["canvas/typo"]),
      Case(
        name: "the browser and canvas modules under one prefix",
        source: declared
          + "(import uniterm/browser :prefix \"ui-\")\n(import uniterm/canvas :prefix \"ui-\")\n"
          + "(ui-capabilities p)\n(ui-node d \"a\")\n",
        kinds: [], fragments: []),
      Case(
        name: "a misspelled helper under a shared prefix",
        source: declared
          + "(import uniterm/browser :prefix \"ui-\")\n(import uniterm/canvas :prefix \"ui-\")\n"
          + "(ui-node d \"a\")\n(ui-typo d)\n",
        kinds: [.unknownFunction], fragments: ["ui-typo"]),
      Case(
        name: "importing uniterm alone binds no canvas prefix",
        source: "(declare-permissions)\n(import uniterm)\n(canvas/node d \"a\")\n",
        kinds: [], fragments: []),
    ]

    for item in cases {
      let found = findings(item.source)

      XCTAssertEqual(found.map(\.kind), item.kinds, "\(item.name): \(summary(found))")

      for fragment in item.fragments {
        XCTAssertTrue(
          found.contains { $0.message.contains(fragment) }, "\(item.name): \(summary(found))")
      }
    }
  }

  /// Catches the lint's list of canvas helpers drifting from the module. The module's exports, as
  /// a script that imports it sees them, are exactly the list, and each is a function.
  func testTheLintsCanvasHelpersAreTheModulesExports() {
    let expected = ScriptLint.Walker.canvasHelpers.sorted().map { "\"canvas/\($0)\"" }
    let source = Array(
      """
      (import uniterm/canvas)
      (def names
        (sorted (seq [name :in (all-bindings (curenv) true)
                      :when (string/has-prefix? "canvas/" name)]
                  (string name))))
      (assert (deep= names @[\(expected.joined(separator: " "))]) (string/join names " "))
      (each name names
        (assert (function? (get-in (curenv) [(symbol name) :value])) name))
      """.utf8)
    var failure = uniterm_script_failure()
    var shim = uniterm_host(userdata: nil, post_status: nil, call: nil)

    let status = source.withUnsafeBufferPointer {
      uniterm_janet_run(
        &shim, "canvas-exports", $0.baseAddress, $0.count, uniterm_janet_default_sandbox, nil, 0,
        &failure)
    }

    let text = withUnsafeBytes(of: failure.message) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }

    XCTAssertEqual(status, UNITERM_SCRIPT_OK, text)
  }

  // MARK: Asking

  /// Catches a form call that needs no declaration, a declared ask power reported unused in a file
  /// that opens a form, and one that never asks going unreported. Each form call needs ask-user,
  /// and holding it gives no pane control, so a file that only asks declares nothing else.
  func testAskUserIsUsedByTheFormCallsAndNeededByThem() {
    let declared = "(declare-permissions {:kind :ask-user})\n"

    for call in [
      "(uniterm/open-form \"{}\")", "(uniterm/wait-form 1)", "(uniterm/discard-form 1)",
    ] {
      XCTAssertEqual(summary(findings(declared + "(import uniterm)\n" + call)), [], call)

      let undeclared = findings("(declare-permissions)\n(import uniterm)\n" + call)

      XCTAssertEqual(undeclared.map(\.kind), [.undeclaredPower], call)
      XCTAssertTrue(undeclared[0].message.contains("ask-user"), undeclared[0].message)
    }

    let idle = findings(declared + "(import uniterm)\n(uniterm/post-status :info \"x\")\n")

    XCTAssertEqual(idle.map(\.kind), [.unusedPower])
    XCTAssertTrue(idle[0].message.contains("ask-user"))
  }

  // MARK: Commands

  /// Catches a command helper that counts as no use. Each helper and the raw read need
  /// controller-commands. A file that calls one without declaring it is reported, and a declared
  /// controller-commands that no call uses is reported unused.
  func testTheCommandFunctionsCountAsUsingControllerCommands() {
    let declared =
      "(declare-permissions {:kind :pane-control} {:kind :controller-commands :commands "
      + "[{:name :next :title \"Next\"}]})\n(import uniterm)\n"

    for call in [
      "(uniterm/command-events)", "(uniterm/next-command nil)", "(uniterm/each-command nil {})",
      "(uniterm/read-command-events nil 0)",
    ] {
      let found = findings(declared + "(uniterm/open-pane :terminal :own-window)\n" + call)

      XCTAssertEqual(summary(found), [], call)

      let undeclared = findings(
        "(declare-permissions {:kind :pane-control})\n(import uniterm)\n" + call)

      XCTAssertTrue(
        undeclared.contains {
          $0.kind == .undeclaredPower && $0.message.contains("controller-commands")
        },
        "\(call): \(summary(undeclared))")
    }

    let idle = findings(declared + "(uniterm/open-pane :terminal :own-window)\n")

    XCTAssertTrue(
      idle.contains { $0.kind == .unusedPower && $0.message.contains("controller-commands") })
  }

  /// Catches a menu-only file that the lint blames for reading its events. A file that declares the
  /// menu bar and no palette kind counts the command functions as a use of the menu bar, so it has
  /// no false finding, and a file that declares neither is still reported by the palette's name.
  func testAMenuBarOnlyFileUsesItsKindWhenItReadsCommandEvents() {
    let declared =
      "(declare-permissions {:kind :menu-bar :commands [{:name :rerun :title \"Rerun\"}]})\n"
      + "(import uniterm)\n(uniterm/set-menu-bar-icon {:symbol \"hammer\"})\n"

    for call in [
      "(uniterm/command-events)", "(uniterm/next-command nil)", "(uniterm/each-command nil {})",
      "(uniterm/set-menu-bar-menu [])",
    ] {
      XCTAssertEqual(summary(findings(declared + call)), [], call)
    }

    let neither = findings(
      "(declare-permissions {:kind :pane-control})\n(import uniterm)\n(uniterm/command-events)")

    XCTAssertTrue(
      neither.contains { $0.kind == .undeclaredPower && $0.message.contains("controller-commands") }
    )
  }

  /// Catches the committed menu bar example drifting from what the lint accepts. The example is the
  /// file the user is told to run, so it declares what it uses and leaves nothing unused.
  func testTheCommittedMenuBarExampleLintsClean() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let example = root.appendingPathComponent("examples/menu-bar/menu-bar-icon.janet")

    XCTAssertEqual(summary(findings(try String(contentsOf: example, encoding: .utf8))), [])
  }

  // MARK: The input file

  /// Catches an input function that counts as no use. A call to either counts as a use of
  /// input-file, a call in a file that does not declare it is reported, and a declared input-file
  /// that no call reads is reported unused.
  func testTheInputFunctionsCountAsUsingInputFile() {
    let declared = declaration(["input-file"]) + "(import uniterm)\n"

    for call in [
      "(uniterm/input-text)", "(uniterm/input-folder)", "(uniterm/input-kind)",
      "(uniterm/input-name)", "(uniterm/input-pages)", "(uniterm/input-images)",
    ] {
      XCTAssertEqual(summary(findings(declared + call)), [], call)

      let undeclared = findings("(declare-permissions)\n(import uniterm)\n" + call)

      XCTAssertEqual(undeclared.map(\.kind), [.undeclaredPower], call)
      XCTAssertTrue(undeclared[0].message.contains("needs input-file"), undeclared[0].message)

      let bare = findings("(import uniterm)\n" + call)

      XCTAssertEqual(bare.map(\.kind), [.undeclaredPower], call)
      XCTAssertTrue(bare[0].message.contains("declares nothing"), bare[0].message)
    }

    let idle = findings(declared + "(uniterm/post-status :info \"x\")\n")

    XCTAssertEqual(idle.map(\.kind), [.unusedPower])
    XCTAssertTrue(idle[0].message.contains("input-file"))
  }

  // MARK: Browser powers

  /// Catches a declared browser power reported unused in a file that uses it, and one that uses
  /// neither going unreported. Navigation is used by a command or a layout, and read by a command.
  func testBrowserPowersAreUsedByCommandsAndLayoutsAndUnusedOtherwise() {
    let declared =
      "(declare-permissions {:kind :pane-control}\n"
      + "  {:kind :browser-navigation} {:kind :browser-read})\n"
    let sends =
      "(import uniterm)\n(uniterm/send-command p \"browser\" [0 0] \"open\" {})\n"
    let lays = "(import uniterm)\n(uniterm/request-layout p {:open :browser})\n"

    XCTAssertEqual(summary(findings(declared + sends)), [])

    let layoutOnly = findings(declared + lays)

    XCTAssertEqual(layoutOnly.map(\.kind), [.unusedPower], "read is not used by a layout")
    XCTAssertTrue(layoutOnly[0].message.contains("browser-read"))

    let idle = findings(declared + "(import uniterm)\n(uniterm/list-windows)\n")

    XCTAssertEqual(idle.count, 2)
    XCTAssertEqual(Set(idle.map(\.kind)), [.unusedPower])
  }

  // MARK: Layout

  /// Catches a layout that launches a program without declaring it, and a declared host launch
  /// reported unused while a layout call exists.
  func testALayoutWithAnExecNeedsAHostLaunch() {
    let layout =
      "(import uniterm)\n(uniterm/request-layout p {:open :x :exec {:argv [\"ls\"]}})\n"

    XCTAssertEqual(
      findings(declaration(["pane-control"]) + layout).map(\.kind), [.undeclaredPower])
    XCTAssertTrue(
      findings(declaration(["pane-control"]) + layout)[0].message.contains("host-launch"))

    let declared =
      "(declare-permissions {:kind :pane-control}\n"
      + "  {:kind :host-launch :executable \"/bin/ls\" :directory \"/tmp\" :environment []})\n"

    XCTAssertEqual(summary(findings(declared + layout)), [])

    XCTAssertEqual(
      findings(declared + "(import uniterm)\n(uniterm/list-windows)\n").map(\.kind),
      [.unusedPower])
  }

  /// Catches a launch the lint misses because the layout spells `exec` as a string key, and a
  /// value that is only the word `:exec` being taken for a launch.
  func testExecIsFoundAsAStructKeyInEitherSpellingAndNotAsAValue() {
    let call = { (layout: String) in
      "(declare-permissions {:kind :pane-control})\n(import uniterm)\n"
        + "(uniterm/request-layout p \(layout))\n"
    }

    for layout in [
      "{:open :x :exec {:argv [\"ls\"]}}", "{:open :x \"exec\" {:argv [\"ls\"]}}",
      "{:children [{:open :x :exec {:argv [\"ls\"]}}]}",
    ] {
      let found = findings(call(layout))

      XCTAssertEqual(found.map(\.kind), [.undeclaredPower], "\(layout): \(summary(found))")
      XCTAssertTrue(found[0].message.contains("host-launch"), layout)
    }

    for layout in ["{:open :x :title :exec}", "{:open :x :title \"exec\"}", "{:open :x}"] {
      XCTAssertEqual(summary(findings(call(layout))), [], layout)
    }
  }

  /// Catches parse and the parser functions, which turn text into code, passing as ordinary names.
  func testParsingTextIntoCodeCouldMakeAnyCall() {
    let sources = [
      "(import uniterm)\n(defmacro m [] (parse \"(uniterm/send p 1 2)\"))\n(m)\n",
      "(def forms (parse-all \"(1)\"))\n",
      "(def p (parser/new))\n",
      "(map parser/produce [])\n",
    ]

    for source in sources {
      let found = findings(source)

      XCTAssertTrue(found.contains { $0.kind == .dynamicCall }, "\(source): \(summary(found))")
    }
  }

  /// Catches a call inside a comment form being counted. The form expands to nothing, unless the
  /// file binds its own comment.
  func testACommentFormIsDataUnlessTheFileShadowsIt() {
    XCTAssertEqual(
      summary(
        findings(
          "(import uniterm)\n(comment (uniterm/read-clipboard) (eval 1) (use ,x))\n")), [])

    XCTAssertEqual(
      findings("(import uniterm)\n(defn comment [& x] x)\n(comment (uniterm/read-clipboard))\n")
        .map(\.kind), [.undeclaredPower])
  }

  // MARK: Undeclared files

  /// Catches an undeclared file passing as clean, and the suggestion missing the powers its
  /// calls need.
  func testAFileWithNoDeclarationReportsEveryPowerAndSuggestsTheForm() throws {
    let source =
      "(import uniterm)\n(uniterm/list-windows)\n(uniterm/read-clipboard)\n(uniterm/send {} \"a\" \"b\")\n"

    guard case .report(let found, let suggestion) = ScriptLint.lint(Data(source.utf8)) else {
      return XCTFail("the lint could not read the source")
    }

    XCTAssertEqual(found.count, 3)
    XCTAssertTrue(found.allSatisfy { $0.message.contains("declares nothing") })
    XCTAssertEqual(
      suggestion,
      "add (declare-permissions {:kind :clipboard-read} "
        + "{:kind :pane-control}) as the file's first form")

    guard case .report(let none, let noSuggestion) = ScriptLint.lint(Data("(print 1)\n".utf8))
    else { return XCTFail() }

    XCTAssertEqual(none, [])
    XCTAssertNil(noSuggestion)
  }

  // MARK: Unreadable files

  /// Catches a file that does not parse, or whose declaration fails to read, passing as clean.
  func testAFileThatDoesNotParseOrDeclareOnlyReportsWhy() {
    let cases: [(String, String)] = [
      ("(print 1", "line"),
      (
        "(declare-permissions {:kind :pane-control :kind :pane-control})",
        "repeats a key"
      ),
      ("(declare-permissions {:kind :nope})", "not a permission kind"),
      ("(print 1)\n(declare-permissions)\n", "must be the first form"),
      ("(declare-permissions {:kind :capability :name :ffi})", "ffi"),
    ]

    for (source, fragment) in cases {
      guard case .unreadable(let text) = ScriptLint.lint(Data(source.utf8)) else {
        XCTFail("the lint read \(source)")

        continue
      }

      XCTAssertTrue(text.contains(fragment), "\(source): \(text)")
    }
  }

  /// Catches a parser that merges a file's nesting into a crash. The lint refuses it by name.
  func testAFileNestedTooDeeplyIsRefused() {
    let source = String(repeating: "(", count: 600) + String(repeating: ")", count: 600)

    guard case .unreadable(let text) = ScriptLint.lint(Data(source.utf8)) else {
      return XCTFail("the lint read a file nested 600 deep")
    }

    XCTAssertTrue(text.contains("levels deep"), text)
  }

  // MARK: The shared table

  /// Catches the module and the shared table drifting apart. A function the module offers without
  /// a row would lint as a name with no power, and a row without a function would never match. The
  /// form helpers are the functions with no call of their own, and each has a power in the helper
  /// table.
  func testTheModulesFunctionsAreTheSharedTablesCallsPlusApiVersionAndTheHelpers() {
    let module = Set(ScriptLint.moduleFunctions())
    let table = Set(ScriptCallKind.allCases.map(\.janetName))

    XCTAssertEqual(
      module.subtracting(table),
      Set(["api-version"] + ScriptHelperFunctions.powers.keys + ScriptInputFunctions.names))
    XCTAssertEqual(table.subtracting(module), [])
    XCTAssertEqual(ScriptLint.moduleFunctions().count, module.count, "a name is listed twice")
  }
}
