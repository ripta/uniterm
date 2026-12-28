import ControllerPackage
import ControllerTrust
import ScriptHost
import SourceAccess

/// The text of a controller's startup review. The descriptor's name and paths come from the
/// package, so each is escaped as a launch's inputs are, and no name can fake a line.
enum ControllerReviewText {
  /// Everything the review shows: who asks, what is new, and every requested power.
  static func summary(_ review: ControllerReview) -> String {
    var lines: [String]

    if review.isQuestions {
      lines = [
        "Questions: \(LaunchApprovalText.escaped(review.name)) runs in no uniterm tab",
        "It only shows you questions and reads your answers. Allow Once and Allow for This Run "
          + "both let its questions through, and neither is remembered.",
      ]
    } else if review.isDirect {
      lines = [
        "Program: \(LaunchApprovalText.escaped(review.name)), which talks to uniterm directly",
        "Executable code: \(review.identity.version)",
        "Nothing verifies which code it runs, so it cannot be trusted. Only this run can be "
          + "allowed.",
      ]
    } else {
      let subject = review.identity.artifact == .file ? "Script file" : "Controller"

      lines = [
        "\(subject): \(LaunchApprovalText.escaped(review.name)) (\(review.identity.controllerID))",
        "Version: \(review.identity.version)",
        review.identity.keyFingerprint.map { "Signed by key: \($0)" }
          ?? "Unsigned: only this exact version can be trusted.",
      ]
    }

    lines += whereLines(for: review)

    if review.revisesTabOnly {
      lines.append(
        "You trusted this for runs started in a tab. This run started outside one, so it asks "
          + "again.")
    }

    // The review's buttons work without scrolling, so why it asks again and what trusting means
    // stay at the top, whatever the program named its folders. Names in full come further down.
    let reasons = askedAgainLines(review.askedAgain)
    let brief = briefReasons(review.askedAgain)

    lines += brief
    lines += trustLines(for: review)

    if review.revises != nil, !review.added.isEmpty {
      lines.append("New since you trusted it:")
      lines += review.added.flatMap {
        permissionLines(for: $0, prefix: "  + ", protected: review.protectedLocations)
      }
    }

    lines.append("Asks for:")
    lines += review.requested.flatMap {
      permissionLines(
        for: $0, prefix: "  ", resolved: review.resolvedReadDirectories,
        protected: review.protectedLocations)
    }

    lines += linkedPartLines(for: review)

    if brief != reasons {
      lines.append("Why uniterm asks again, in full:")
      lines += reasons
    }

    if review.requested.contains(where: { $0.kindName == "path-read" }) {
      lines.append(readsNeedStanding)
    }

    if review.requested.contains(where: { $0.kindName == "browser-navigation" }) {
      lines.append(navigationIsNetworkAccess)
    }

    if review.requested.contains(where: { $0.kindName == "browser-read" }) {
      lines.append(browserReadShowsAddresses)
    }

    if review.requested.contains(where: { $0.kindName == "browser-script" }) {
      lines.append(browserScriptRunsInPages)
    }

    if review.requested.contains(where: { $0.kindName == "browser-input" }) {
      lines.append(browserInputActsAsYou)
    }

    if review.requested.contains(where: { $0.kindName == "browser-cookies" }) {
      lines.append(browserCookiesReturnSessions)
    }

    if review.requested.contains(where: { $0.kindName == "pane-capture" }) {
      lines.append(paneCaptureShowsPanes)
    }

    if review.requested.contains(where: { $0.kindName == "browser-network-read" }) {
      lines.append(browserNetworkReadSeesLoads)
    }

    if review.requested.contains(where: { $0.kindName == "browser-emulation" }) {
      lines.append(browserEmulationChangesPages)
    }

    if review.requested.contains(where: { $0.kindName == "browser-console" }) {
      lines.append(browserConsoleReadsLogs)
    }

    if review.requested.contains(where: { $0.kindName == "browser-network-control" }) {
      lines.append(browserNetworkControlChangesRequests)
    }

    if review.requested.contains(where: { $0.kindName == "browser-debug" }) {
      lines.append(browserDebugPausesPages)
    }

    if review.requested.contains(where: { $0.kindName == "browser-inspector-raw" }) {
      lines.append(browserInspectorRawGrantsAdmittedPowers)
    }

    if offered(for: review).contains(.trustVersionKeepingOlder) {
      lines += replacementLines(for: review)
    }

    if review.external, review.requested.contains(where: { $0.kindName == "pane-control" }) {
      lines.append(newWindowLine)
    } else if review.external, review.isQuestions {
      lines.append(newWindowFormLine)
    }

    if !review.extendsExternal.isEmpty {
      lines.append(extendsExternalLine(review.extendsExternal))
    }

    if review.waiting.count > 1 {
      lines.append(
        "\(review.waiting.count) runs wait. Allow Once and Allow for This Run start the "
          + "oldest alone.")
    }

    if let notice = review.notice { lines.append(notice) }

    if let unchecked = review.uncheckedNotice {
      lines.append(LaunchApprovalText.escaped(unchecked))
    }

    return lines.joined(separator: "\n")
  }

  /// What a program that starts outside a tab may do first, said once on its sheet. The one
  /// approval covers the window.
  static let newWindowLine =
    "It starts with no reach, and reaches only the panes it opens. Its first open may make a new "
    + "window."

  /// What a question-only session that starts outside a tab says. Its first form is its first pane.
  static let newWindowFormLine =
    "Its first form is its first pane, and may open in a new window."

  /// What a trust on a tab run's sheet adds when an approval of the same thing already covers
  /// runs started outside a tab.
  static func extendsExternalLine(_ choices: Set<ControllerReviewChoice>) -> String {
    let names = [
      (ControllerReviewChoice.trustVersion, "Trust This Version"),
      (.trustIdentity, "Trust This Identity"),
    ].filter { choices.contains($0.0) }.map(\.1)

    return "An earlier trust of this also covers runs started outside a tab. "
      + names.joined(separator: " and ") + " adds these powers to it, so they cover such runs too."
  }

  /// The lines that say where the oldest waiting run is from: its path, process, and where it
  /// started. A direct client's arguments are shown as a claim, quoted and bounded, since nothing
  /// verifies them.
  static func whereLines(for review: ControllerReview) -> [String] {
    guard review.external || review.isDirect, let first = review.waiting.first else { return [] }

    var lines: [String] = []
    let claim = review.claims[first.connection]

    if let path = claim?.path { lines.append("Path: \(LaunchApprovalText.escaped(path))") }

    lines.append("Process: \(first.pid)")

    if let origin = claim?.origin, !origin.isEmpty {
      lines.append("Origin: \(LaunchApprovalText.escaped(origin))")
    }

    if let arguments = claim?.arguments {
      let quoted = arguments.map { "\u{201C}\(LaunchApprovalText.escaped($0))\u{201D}" }

      lines.append(
        "Arguments, as the program claims them, never verified: "
          + (quoted.isEmpty ? "none" : quoted.joined(separator: " ")))
    }

    return lines
  }

  /// What Trust This Version replaces. It names every older approval it removes, and says that a
  /// run a replaced approval admitted ends, as Revoke ends it. The user may keep both instead.
  static func replacementLines(for review: ControllerReview) -> [String] {
    let count = review.older.count
    var lines = [
      "Trust This Version replaces \(count == 1 ? "1 older approval" : "\(count) older approvals") "
        + "of \(LaunchApprovalText.escaped(review.versionOf)):"
    ]

    for policy in review.older.sorted(by: { $0.approved < $1.approved }).prefix(5) {
      lines.append(
        "  \(LaunchApprovalText.escaped(policy.name)), version "
          + "\(policy.selector.value.prefix(12)), approved \(policy.approved)")
    }

    if count > 5 { lines.append("  and \(count - 5) more") }

    lines.append(
      "A live run of a replaced version ends, as Revoke ends it. Clear the box below to keep "
        + "them and add this version beside them.")

    return lines
  }

  /// The labels with each one once, in order. Two places can share a label.
  private static func once(_ labels: [String]) -> [String] {
    var seen = Set<String>()

    return labels.filter { seen.insert($0).inserted }
  }

  /// The lines that show one permission. A path-reading power adds a line for every protected
  /// location its scope lies in or names, and one for each it leaves out, so the user sees what
  /// the plain directories do not say. `resolved` holds the directories with their links resolved,
  /// read off the main thread, so a link into a protected place is named too.
  static func permissionLines(
    for permission: ControllerPermission, prefix: String, suffix: String = "",
    resolved: [String: String] = [:], protected: ProtectedLocations = .current
  ) -> [String] {
    var lines = [prefix + LaunchApprovalText.escaped(permission.displayText) + suffix]

    if case .inputFolder(let scope) = permission.kind {
      let indent = String(repeating: " ", count: prefix.count + 2)
      let names = PathComparison.plainComponents(of: scope.folder)
      let inside = Self.once(
        names.map { protected.labels(lyingIn: $0, using: scope.comparison) } ?? [])
      let outside = Self.once(
        names.map { protected.labels(leftOutOf: $0, using: scope.comparison) } ?? [])
      let labels = (lyingIn: inside, leftOut: outside.filter { !inside.contains($0) })

      if !labels.lyingIn.isEmpty {
        lines.append(indent + "Lies in or names: " + labels.lyingIn.joined(separator: ", "))
      }

      if !labels.leftOut.isEmpty {
        lines.append(indent + "Leaves out: " + labels.leftOut.joined(separator: ", "))
      }

      let unknown = scope.unknown(to: protected)

      if !unknown.isEmpty {
        lines.append(
          indent + "Recorded a protected location this uniterm does not know: "
            + unknown.joined(separator: ", ") + ". It asks again for this folder.")
      }

      return lines
    }

    if case .controllerCommands(let set) = permission.kind {
      let indent = String(repeating: " ", count: prefix.count + 2)

      lines += commandLines(set, indent: indent)

      return lines
    }

    if let set = permission.menuBarCommands, !set.commands.isEmpty {
      let indent = String(repeating: " ", count: prefix.count + 2)

      return lines
        + set.commands.map { indent + LaunchApprovalText.escaped($0.title) + " (:\($0.name))" }
    }

    guard case .pathRead(let scope) = permission.kind else { return lines }

    let indent = String(repeating: " ", count: prefix.count + 2)

    return lines + protectedLines(of: scope, resolved: resolved, indent: indent)
  }

  /// Why a folder the approval covers as written is asked about again, one plain sentence each.
  /// The paths are escaped, since the program chose the written one.
  static func askedAgainLines(
    _ reasons: [FolderAskedAgain], naming shown: (String) -> String = LaunchApprovalText.escaped
  ) -> [String] {
    // Two permissions can ask about one link. It was a real part when either says so.
    let real = Set(
      reasons.compactMap { reason -> String? in
        if case .linked(let folder, let link, .real) = reason {
          folder + "\0" + link.path
        } else {
          nil
        }
      })
    var said: Set<String> = []

    return reasons.compactMap { reason -> String? in
      switch reason {
      case .unrecorded:
        return
          "uniterm asks again because your approval was saved before it recorded which folders "
          + "are links."

      case .linked(let folder, let link, _):
        let key = folder + "\0" + link.path

        guard said.insert(key).inserted else { return nil }

        return linkSentence(link, on: folder, isNew: real.contains(key), naming: shown)
          + ", so uniterm asks again."

      case .protectedBelow(let folder, let approved, let target):
        return "The folder \(shown(folder)) now lies in a protected place, at \(shown(target)), "
          + "which your approval of \(shown(approved)) left out, so uniterm asks again."

      case .homeUnchecked(let folder, let approved):
        return "uniterm could not check your home folder, so it cannot tell whether "
          + "\(shown(folder)), below your approved folder \(shown(approved)), is in a protected "
          + "place, and asks again."

      case .unseen(let path, let folder):
        return path == folder
          ? "uniterm could not check \(shown(folder)) when it looked, so it asks again."
          : "uniterm could not see where your approved folder \(shown(path)) leads, so it asks "
            + "again about \(shown(folder))."
      }
    }
  }

  /// The most reasons said above what trusting means, and the most characters of each name there.
  /// The sheet shows about eight lines before it scrolls, and its header takes three.
  private static let briefReasonCount = 1
  private static let briefNameLength = 40

  private static func briefReasons(_ reasons: [FolderAskedAgain]) -> [String] {
    let said = askedAgainLines(reasons) { path in
      let name = LaunchApprovalText.escaped(path)

      guard name.count > briefNameLength else { return name }

      return name.prefix(15) + "…" + name.suffix(briefNameLength - 16)
    }
    let more = said.count - briefReasonCount

    guard more > 0 else { return said }

    return said.prefix(briefReasonCount) + ["And \(more) more, listed in full below."]
  }

  /// Names one link of an asked folder's path and where it leads, with no period.
  private static func linkSentence(
    _ link: LinkPart, on folder: String, isNew: Bool,
    naming shown: (String) -> String = LaunchApprovalText.escaped
  ) -> String {
    let name = shown(link.path)
    let onPath = link.path == folder ? "" : ", on the path of \(shown(folder)),"
    let target = link.target.map(shown) ?? "a folder that cannot be opened"

    return "\(name)\(onPath) is \(isNew ? "now " : "")a link to \(target)"
  }

  /// The links of the asked folders' paths, each with the folder it is on.
  private static func askedLinks(of review: ControllerReview) -> [(folder: String, link: LinkPart)]
  {
    var seen: Set<String> = []
    var links: [(folder: String, link: LinkPart)] = []

    for folder in Set(review.requested.flatMap(\.linkedFolders)).sorted() {
      for link in review.folders[folder]?.links ?? [] where seen.insert(link.path).inserted {
        links.append((folder, link))
      }
    }

    return links
  }

  /// The links that a reason for asking again already names, with where they lead.
  private static func linksNamedByReasons(of review: ControllerReview) -> Set<String> {
    Set(
      review.askedAgain.compactMap { reason -> String? in
        if case .linked(_, let link, _) = reason { link.path } else { nil }
      })
  }

  /// What trusting means for the links. It stands above the lines that list them, so it says where
  /// to look unless the reasons over it named them all.
  private static func trustLines(for review: ControllerReview) -> [String] {
    let links = askedLinks(of: review)

    guard !links.isEmpty, review.canRemember else { return [] }

    let named = linksNamedByReasons(of: review)
    let above = links.filter { named.contains($0.link.path) }.count
    let one = links.count == 1
    let which =
      if above == links.count {
        one ? "that link wherever it leads later." : "those links wherever they lead later."
      } else if above == 0 {
        one
          ? "the link named below, wherever it leads later."
          : "the links named below, wherever they lead later."
      } else {
        "the links this sheet names, wherever they lead later."
      }

    return ["If you trust this, uniterm keeps following " + which]
  }

  /// Which parts of the asked folders' paths are links. A link that a reason already names, with
  /// where it leads, is not named twice.
  private static func linkedPartLines(for review: ControllerReview) -> [String] {
    let named = linksNamedByReasons(of: review)

    return askedLinks(of: review).filter { !named.contains($0.link.path) }.map { folder, link in
      isSystemLink(link)
        ? "The folder \(LaunchApprovalText.escaped(folder)) leads through the system's "
          + "\(link.path) link."
        : linkSentence(link, on: folder, isNew: false) + "."
    }
  }

  /// Whether this is one of macOS's own links, such as `/tmp`.
  private static func isSystemLink(_ link: LinkPart) -> Bool {
    ["/tmp", "/var", "/etc"].contains(link.path) && link.target == "/private" + link.path
  }

  /// Which parts of a permission's folders are links, by what was found, and where each leads.
  static func linkLines(
    of permission: ControllerPermission, found: [String: FolderResolution], indent: String
  ) -> [String] {
    permission.linkedFolders.flatMap { folder in
      (found[folder]?.links ?? []).map { link in
        indent + linkSentence(link, on: folder, isNew: false)
      }
    }
  }

  /// The lines that name the protected locations a read scope lies in or names, and the ones it
  /// leaves out. The sheet and the Pending Requests panel word them alike.
  static func protectedLines(
    of scope: ReadScope, resolved: [String: String] = [:], indent: String
  ) -> [String] {
    // The caller's table may hold other folders' answers too.
    let labels = scope.protectedLabels(
      resolved: resolved.filter { scope.directories.contains($0.key) })
    var lines: [String] = []

    if !labels.lyingIn.isEmpty {
      lines.append(indent + "Lies in or names: " + labels.lyingIn.joined(separator: ", "))
    }

    if !labels.leftOut.isEmpty {
      lines.append(indent + "Leaves out: " + labels.leftOut.joined(separator: ", "))
    }

    return lines
  }

  /// One line for each declared command, with its name and its keys, so the user sees every key the
  /// controller takes before it takes one. The title is the controller's own text and is escaped
  /// as every name on the sheet is. An approval keeps keys alone, so a set with no commands lists
  /// its keys on one line.
  static func commandLines(_ set: ControllerCommandSet, indent: String) -> [String] {
    func keyList(_ keys: [ControllerKey]) -> String {
      keys.isEmpty ? "no key" : keys.map { ":" + $0.spelling }.joined(separator: ", ")
    }

    guard !set.commands.isEmpty else {
      return [indent + "Keys: " + keyList(set.keys.sorted())]
    }

    return set.commands.map { command in
      indent + LaunchApprovalText.escaped(command.title) + " (:\(command.name)): "
        + keyList(command.keys)
    }
  }

  /// What a review that asks for browser navigation says. The browser signs in as the user, and
  /// the controller's own sandbox does not limit what a page it opens can reach.
  static let navigationIsNetworkAccess =
    "Browser navigation is network access signed in as you. It reaches whatever the browser can, "
    + "whatever this controller's own sandbox allows. It can also change a tab's user agent, which "
    + "every site it loads there sees, its zoom, and whether the page renders as print media."

  /// What a review that asks for browser read says. An address can carry a token. The page events
  /// carry the addresses of loads and frames, and the origins of the frames a page embeds.
  static let browserReadShowsAddresses =
    "Browser read returns the addresses of tabs it opened, and follows what those tabs do: loads, "
    + "redirects, failures, a page process that stopped, and the frames a page embeds, with their "
    + "origins. An address may carry a token."

  /// What a review that asks for browser script says. The script runs as the user is signed in. The
  /// kind also covers the events that carry a dialog's message and the frames a page embeds, since
  /// next-events and list-frames take it in place of browser read.
  static let browserScriptRunsInPages =
    "Browser script runs JavaScript in the tabs it opened. It can read and change anything a page "
    + "shows, signed in as you. It answers a page's dialogs. It also sees each dialog's message, "
    + "and the frames a page embeds with their origins, through page events and the frame list, "
    + "even with no browser read. The page sees none of your activation from its scripts. On a "
    + "build whose WebKit uniterm has not checked, running a script also needs browser input, "
    + "since the page then sees your activation, and browser script alone is refused."

  /// What a review that asks for pane capture says. A capture of the pane the program runs in shows
  /// the user's visible terminal output, including what earlier commands printed, which no other
  /// power gives. The text names only what a capture grants.
  static let paneCaptureShowsPanes =
    "Pane capture takes an image of what a pane or tab it controls shows. An image of the tab it "
    + "runs in shows everything visible there, including the output of earlier commands. Any other "
    + "tab must be one it opened. It never shows a file of yours outside the paths it may read. In "
    + "a browser tab it opened it can also write the whole page as a PDF, and search the page for "
    + "text, which selects and scrolls to a match. Searches reveal any text the page holds. Held "
    + "with browser navigation, a capture or a PDF shows any site you are signed in to, since "
    + "navigation can load any site."

  /// What a review that asks for browser network read says. The kind covers each load that a tab it
  /// opened makes, with its headers, and the bodies of its responses. Headers carry cookies and
  /// authorization. A body holds whatever the page was sent. Watching a tab turns on its developer
  /// tools support, which adds Inspect Element to the page's context menu until the run ends.
  static let browserNetworkReadSeesLoads =
    "Browser network read reports each request that the pages of tabs it opened make, such as "
    + "scripts, images, and requests a page sends. It sees the address, method, type, result, and "
    + "the request and response headers, which carry cookies and authorization. It can also read "
    + "the body of a response, up to 2 MiB, or 8 MiB for a binary response to a fetch, which can hold "
    + "anything the page was sent, such as an "
    + "account page or a token. Watching a tab turns on its developer tools support, so the "
    + "page's context menu offers Inspect Element until the run ends."

  /// What a review that asks for browser emulation says. This build covers device scale only.
  static let browserEmulationChangesPages =
    "Browser emulation changes the device scale of the tabs it opened, which changes how their "
    + "pages draw and what they report about the screen. It ends with the run."

  /// What a review that asks for browser console says. A page and its dedicated workers decide
  /// what they log, so a log line can hold anything the page knows. Watching a tab turns on its
  /// developer tools support, which adds Inspect Element to the page's context menu until the run
  /// ends.
  static let browserConsoleReadsLogs =
    "Browser console reads what the pages of tabs it opened write to their console, and the "
    + "errors they do not catch, including those of the dedicated workers a page starts. A page "
    + "may log a token or personal data, and uncaught errors name the page's script addresses. "
    + "Messages from before the watch started are not reported. While a tab is watched, its "
    + "context menu offers Inspect Element."

  /// What a review that asks for browser network control says. A held request carries the user's
  /// signed-in session, so a program that changes one acts as the user toward that site. A mock
  /// shows the page something the site never sent. The program can also turn the page's cache off.
  /// Control turns on the tab's developer tools support, which adds Inspect Element to the page's
  /// context menu until the run ends.
  static let browserNetworkControlChangesRequests =
    "Browser network control can hold, change, answer with a made-up response, or fail what the "
    + "pages of tabs it opened send and receive, signed in as you. It can turn off those pages' "
    + "cache. A request nobody answers continues unchanged after 30 seconds. Everything ends with "
    + "the run. While a tab is controlled, its context menu offers Inspect Element."

  /// What a review that asks for browser debug says. A pause freezes the page. Evaluation in a paused
  /// frame runs the program's code in the page, signed in as the user, so it needs browser script as
  /// well. A profile and matched CSS rules are read from the page. Evaluation with a user gesture
  /// needs browser input as well. The run's end rebuilds the tab, which cuts what the code started.
  static let browserDebugPausesPages =
    "Browser debug can pause the pages of tabs it opened, for up to 30 seconds each time, and read "
    + "their call stacks. With browser script as well, it can run code in a paused frame as the "
    + "page, signed in as you, and read what that code returns. A gesture for that code needs "
    + "browser input as well. The effects of that code in the page are cut when the run ends, "
    + "because the tab is rebuilt. It can profile a page for up to 5 seconds and read the CSS "
    + "rules that match an element. A pause ends at 30 seconds, when you press Resume or Stop in "
    + "the pane, and when the run ends. Heap snapshots are not available. While a tab is debugged, "
    + "its context menu offers Inspect Element."

  /// What a review that asks for browser inspector raw says. Raw reads the DOM, the style sheets,
  /// and the main origin's storage of the tabs the program opened, and the events they raise, which
  /// include console messages and network events with their headers. Running page code and editing
  /// the page need browser script as well, and page code can do more than the table's refused
  /// commands do. Raw never pauses, intercepts, sets a breakpoint, or captures.
  static let browserInspectorRawGrantsAdmittedPowers =
    "Browser inspector raw reads the DOM, the style sheets, and the storage of the site's own "
    + "origin in tabs it opened, and the events those pages raise, which include their console "
    + "messages and their network events with headers. A result can reveal tokens or personal "
    + "data. With browser script as well, it runs page code as you and edits the page. Page code "
    + "can write that site's storage and cookies, send requests signed in as you, and navigate "
    + "the page, and what it wrote or sent stays after the run. Raw does not pause a page, hold "
    + "or change a request, set a breakpoint, or capture the page, and it uses none of the powers "
    + "that browser cookies, input, or capture grant. The session ends with the run. While a tab is "
    + "inspected, its context menu offers Inspect Element."

  /// What a review that asks for browser cookies says. A session cookie works outside uniterm, so a
  /// program that reads one can sign in as the user elsewhere. The origins reached are the ones the
  /// program's own tabs have loaded, and navigation, script, or input widens that to every site.
  static let browserCookiesReturnSessions =
    "Browser cookies returns session cookies, HttpOnly ones included, which work outside uniterm "
    + "and sign in as you. It reaches only the sites that tabs it opened have loaded. Held with "
    + "browser navigation, browser script, or browser input, it reaches every site, since those "
    + "can load any site. It can also write cookies. A cookie it writes goes into the browser's own "
    + "store and stays after the run ends. It also changes what your own tabs on that site send, "
    + "including your sign-in."

  /// What a review that asks for browser input says. Input a program sends reaches a page as the
  /// user's own does, so the page treats it as a real click or key press by the user. That carries
  /// user activation, which unlocks what pages gate on a user's act.
  static let browserInputActsAsYou =
    "Browser input sends mouse clicks, scrolling, and key presses to the browser tabs it opened, as "
    + "if you made them. A click moves keyboard focus to the tab. The page sees real input from "
    + "you, which unlocks what pages allow only after a user's act: opening pop-up windows, "
    + "writing to your clipboard, entering fullscreen, and playing sound. Text it types into a "
    + "form field is entered as if you typed it. Held with browser script, it also runs script "
    + "that the page treats as started by your own click or key press. A click it makes counts "
    + "as yours for the browser's own checks, so a click on a download link saves the file with "
    + "no question, and a click on a link to another app hands the link on as yours would. It "
    + "sends no window or menu key."

  /// What a review that asks to read paths says about the choices. A run allowed once reads
  /// nothing, since each read would need its own question.
  static let readsNeedStanding =
    "Reading paths needs Allow for This Run or a trust choice. A run allowed once is refused "
    + "when it reads."

  /// The choices a review offers, in the order the panel shows them. Trust This Identity is
  /// offered only for a signed controller. Neither trust choice is offered when the policy file
  /// cannot take one.
  static func offered(for review: ControllerReview) -> [ControllerReviewChoice] {
    var offered: [ControllerReviewChoice] = [.allowOnce, .allowForSession]

    if review.canRemember {
      offered.append(.trustVersion)

      if !review.older.isEmpty { offered.append(.trustVersionKeepingOlder) }

      if review.isSigned { offered.append(.trustIdentity) }
    }

    return offered + [.deny]
  }

  /// What each offered choice covers, so the user can tell them apart before choosing. The panel's
  /// help button shows it. A choice the review does not offer is not described.
  static func choices(for review: ControllerReview) -> String {
    var sentences = [
      "Allow Once starts this run, and each later use of a power asks again.",
      "Allow for This Run gives this run these powers until it ends.",
    ]
    let shown = offered(for: review)

    if review.isDirect {
      sentences.append(
        "Nothing verifies the code a program that talks to uniterm directly runs, so no trust "
          + "choice is offered. Each run asks again.")
    }

    if shown.contains(.trustVersion) {
      sentences.append(
        review.external
          ? "Trust This Version remembers them for this exact verified version, and for runs "
            + "started outside a tab too."
          : "Trust This Version remembers them for runs of this exact verified version started "
            + "in a tab. A run started outside a tab still asks.")
    }

    if shown.contains(.trustVersionKeepingOlder) {
      sentences.append(
        "Trust This Version also replaces the older versions listed, and a live run of one ends. "
          + "Clear the box to keep them.")
    }

    if shown.contains(.trustIdentity) {
      let subject = review.identity.artifact == .file ? "file" : "controller"

      sentences.append(
        "Trust This Identity remembers them for every version this key signs under this "
          + "\(subject) ID"
          + (review.external
            ? ", for runs started outside a tab too." : ", for runs started in a tab."))
    }

    if shown.contains(.trustVersion) || shown.contains(.trustIdentity) {
      sentences.append(
        "Nothing remembered overrides a disconnected pane, adopts restored panes, or chooses Run.")
    }

    return sentences.joined(separator: " ")
  }

  /// Everything the review of an undeclared file shows. The name comes from the command, so it is
  /// escaped as a descriptor's is.
  static func summary(_ review: UndeclaredReview) -> String {
    let allowed =
      review.capabilities.isEmpty
      ? "  no --allow capabilities"
      : review.capabilities.map { "  --allow \(LaunchApprovalText.escaped($0))" }
        .joined(separator: "\n")

    if let program = review.program {
      var lines = [
        "Undeclared program: \(LaunchApprovalText.escaped(review.name)), which talks to uniterm "
          + "directly",
        "It declares nothing, so uniterm cannot tell what it will do. A program that declares its "
          + "permissions with the declaration message is reviewable.",
      ]

      if let path = program.path { lines.append("Path: \(LaunchApprovalText.escaped(path))") }

      lines.append("Process: \(review.pid)")

      if !program.origin.isEmpty {
        lines.append("Origin: \(LaunchApprovalText.escaped(program.origin))")
      }

      if let arguments = program.arguments {
        let quoted = arguments.map { "\u{201C}\(LaunchApprovalText.escaped($0))\u{201D}" }

        lines.append(
          "Arguments, as the program claims them, never verified: "
            + (quoted.isEmpty ? "none" : quoted.joined(separator: " ")))
      }

      lines.append(newWindowLine)
      lines.append("Each choice lasts this run only. Its calls wait for your answer.")

      return lines.joined(separator: "\n")
    }

    return [
      "Undeclared script file: \(LaunchApprovalText.escaped(review.name))",
      "It declares nothing, so uniterm cannot tell what it will do. Adding a "
        + "(declare-permissions ...) form makes it reviewable and trustable.",
      "Asks for:",
      allowed,
      "Each choice lasts this run only.",
    ].joined(separator: "\n")
  }

  /// What an undeclared run that the user admitted can do now.
  static func summary(_ run: UndeclaredRun) -> String {
    let power =
      run.choice == .allowEverything
      ? "Allow Everything: it reads and replaces the clipboard without asking. A host launch "
        + "still asks each time."
      : "Allow and Ask Each Use: its clipboard calls ask, and its pane calls follow the pane rules."

    return [
      "Undeclared script file: \(LaunchApprovalText.escaped(run.name)), process \(run.pid)",
      power,
      "Revoke ends its authority. Its next call is refused.",
    ].joined(separator: "\n")
  }

  /// What a denial shows. A startup denied on an input folder names the folder, escaped as the
  /// sheet's own line is, since the program chose the path.
  static func summary(_ denial: PermissionRequests.Denial) -> String {
    let place =
      denial.folder.map { " on the input folder \(LaunchApprovalText.escaped($0))" } ?? ""

    guard denial.canAskAgain else {
      return
        "You denied \(denial.subject): \(denial.title)\(place). It stays denied until this run "
        + "ends, and a new run asks again."
    }

    return
      "You denied \(denial.subject): \(denial.title)\(place). Later requests are refused "
      + "without asking until you choose Ask Again."
  }

  /// What each choice of an undeclared file's review covers.
  static let undeclaredChoices =
    "Reject does not start the script. Allow and Ask Each Use starts it, and each clipboard call "
    + "asks again. Allow Everything starts it and lets it read and replace the clipboard until it "
    + "ends. A host launch always asks. None of the choices is remembered."
}
