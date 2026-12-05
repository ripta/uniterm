import ControllerPackage
import ControllerTrust
import Foundation
import SourceAccess
import XCTest

@testable import ScriptHost
@testable import WindowKit

/// What the sheet of an external program or a direct client says. These are plain strings, so the
/// tests build a review and read its text. The panel that shows it is proved by
/// `PendingRequestsUITests`.
final class ControllerReviewTextTests: XCTestCase {
  private static let identity = ControllerIdentity(
    controllerID: "dev.example.sheet", version: String(repeating: "1", count: 64),
    keyFingerprint: nil)

  private static func review(
    external: Bool = true, isDirect: Bool = false,
    requested: [ControllerPermission] = [.paneControl],
    claim: ReviewClaim? = ReviewClaim(
      path: "/opt/bin/tool", arguments: nil, origin: "Not traced to a uniterm tab"),
    extendsExternal: Set<ControllerReviewChoice> = [], revisesTabOnly: Bool = false,
    canRemember: Bool = true, isQuestions: Bool = false
  ) -> ControllerReview {
    ControllerReview(
      id: 1, name: "Sheet", identity: identity, requested: requested, added: requested,
      revises: nil, canRemember: canRemember, notice: nil, waiting: [(7, 4242), (8, 4343)],
      external: external, isDirect: isDirect, revisesTabOnly: revisesTabOnly,
      extendsExternal: extendsExternal, claims: claim.map { [7: $0] } ?? [:],
      isQuestions: isQuestions)
  }

  /// Catches a sheet that hides a command or a key. Each declared command shows with its name, its
  /// title as the controller wrote it but escaped, and every key it takes, and a command with no key
  /// says so. The keys that are new since a trust show alone, as the keys the approval lacks.
  func testTheSheetListsEachCommandWithItsKeysAndEscapesTheTitle() throws {
    let set = ControllerCommandSet(commands: [
      DeclaredCommand(
        name: "next-slide", title: "Next Slide",
        keys: [try ControllerKey(spelling: "right"), try ControllerKey(spelling: "shift-cmd-g")]),
      DeclaredCommand(name: "spoof", title: "Quit\u{202E}\nnow"),
    ])
    let review = Self.review(
      external: false, requested: [.paneControl, .controllerCommands(set)], claim: nil)
    let text = ControllerReviewText.summary(review)

    XCTAssertTrue(text.contains("Next Slide (:next-slide): :right, :cmd-shift-g"), text)
    XCTAssertTrue(text.contains("(:spoof): no key"), text)
    XCTAssertFalse(text.contains("\u{202E}"), "a direction override reached the sheet")
    XCTAssertFalse(text.contains("Quit\nnow"), "a newline in a title made a second line")

    let new = ControllerReviewText.permissionLines(
      for: .controllerCommands(
        ControllerCommandSet(approvedKeys: [try ControllerKey(spelling: "up")])),
      prefix: "  + ")

    XCTAssertTrue(new.joined(separator: "\n").contains("Keys: :up"), "\(new)")
  }

  /// Catches a review that hides the menu bar's commands, or says the kind grants nothing. The
  /// sheet names the kind as an icon and a drop-down, lists each declared command with its title
  /// escaped, and shows the kind alone when the file declares no command.
  func testTheSheetListsTheMenuBarKindAndEachOfItsCommands() {
    let commands = [
      DeclaredCommand(name: "rerun", title: "Rerun"),
      DeclaredCommand(name: "spoof", title: "Quit\u{202E}\nnow"),
    ]
    let text = ControllerReviewText.summary(
      Self.review(external: false, requested: [.menuBar(commands)], claim: nil))

    XCTAssertTrue(text.contains("Show an icon and a drop-down in the menu bar"), text)
    XCTAssertTrue(text.contains("Rerun (:rerun)"), text)
    XCTAssertTrue(text.contains("(:spoof)"), text)
    XCTAssertFalse(text.contains("\u{202E}"), "a direction override reached the sheet")

    let bare = ControllerReviewText.summary(
      Self.review(external: false, requested: [.menuBar], claim: nil))

    XCTAssertTrue(bare.contains("Show an icon and a drop-down in the menu bar"), bare)
    XCTAssertFalse(bare.contains("(:"), bare)
  }

  /// Catches a sheet that leaves out what the user needs to know the program: its path, the oldest
  /// waiting connection's process, where it started, and that its first open may make a window.
  func testAnExternalSheetNamesTheProgramItsOriginAndTheNewWindow() {
    let text = ControllerReviewText.summary(Self.review())

    XCTAssertTrue(text.contains("Path: /opt/bin/tool"), text)
    XCTAssertTrue(text.contains("Process: 4242"), text)
    XCTAssertFalse(text.contains("Process: 4343"), text)
    XCTAssertTrue(text.contains("Origin: Not traced to a uniterm tab"), text)
    XCTAssertTrue(text.contains("first open may make a new window"), text)
  }

  /// Catches a sheet that does not say what the folder grant lets the viewer do, or that prints a
  /// path the program chose as it stands. The line names the folder in the one wording the
  /// proposal gives, escapes a path that holds a newline or a direction override, and names a
  /// protected location the folder lies in. A folder outside every protected place names none.
  func testTheFolderLineIsFixedWordingEscapesThePathAndNamesProtectedPlaces() {
    let plain = ControllerReviewText.summary(
      Self.review(requested: [.inputFolder("/Users/synthetic/talks")], canRemember: false))

    XCTAssertTrue(
      plain.contains(
        "Let the text viewer show images and PDF pages from /Users/synthetic/talks or a folder "
          + "inside it, in panes it controls"),
      plain)
    XCTAssertFalse(plain.contains("Lies in or names"), plain)

    let hostile = ControllerReviewText.summary(
      Self.review(requested: [.inputFolder("/tmp/a\nAsks for:\u{202E}/x")], canRemember: false))

    XCTAssertFalse(hostile.contains("/tmp/a\n"), hostile)
    XCTAssertTrue(hostile.contains("/tmp/a\\nAsks for:\\u{202E}/x"), hostile)

    let inside = ControllerReviewText.summary(
      Self.review(
        requested: [.inputFolder(NSHomeDirectory() + "/Documents/talks")], canRemember: false))

    XCTAssertTrue(inside.contains("Lies in or names:"), inside)
  }

  /// Catches a folder line that hides what the folder leaves out or lies in. A home folder leaves
  /// out the places under it. A folder in Documents lies in it. A record of a place this build does
  /// not list is said plainly.
  func testAFolderNamesWhatItLeavesOutLiesInAndRecordsThatAreUnknown() {
    let list = ProtectedLocations(home: "/Users/pat")

    func lines(_ permission: ControllerPermission) -> String {
      ControllerReviewText.permissionLines(for: permission, prefix: "  ", protected: list)
        .joined(separator: "\n")
    }

    let home = lines(.inputFolder("/Users/pat", protected: list))

    XCTAssertTrue(
      home.contains(
        "Leaves out: Documents, Desktop, Downloads, iCloud Drive, other apps' containers, the "
          + "Photos library"), home)
    XCTAssertFalse(home.contains("Lies in or names"), home)

    let documents = lines(.inputFolder("/Users/pat/Documents/talks", protected: list))

    XCTAssertTrue(documents.contains("Lies in or names: Documents"), documents)

    let future = lines(.inputFolder("/Users/pat/talks", recorded: ["desktop", "future-thing"]))

    XCTAssertTrue(
      future.contains("does not know: future-thing. It asks again for this folder."), future)
  }

  /// Catches a sheet that names fewer protected places than the grant subtracts when the home
  /// folder is reached through a link. The resolved list holds the places under the link's
  /// target, and the review carries it into the sheet's lines.
  func testTheSheetNamesPlacesUnderAResolvedHome() {
    let resolved = ProtectedLocations(home: "/Volumes/Data/me")
    let folder = ControllerPermission.inputFolder(
      "/Volumes/Data/me/Documents/talks", protected: resolved)
    var review = Self.review(requested: [folder], canRemember: false)

    XCTAssertFalse(
      ControllerReviewText.summary(review).contains("Lies in or names: Documents"),
      "the plain list named a place under another home")

    review.protectedLocations = resolved

    XCTAssertTrue(
      ControllerReviewText.summary(review).contains("Lies in or names: Documents"),
      ControllerReviewText.summary(review))
  }

  /// Catches labels that follow another rule than the volume's. A case-sensitive folder named
  /// `documents` is not the place `Documents`, and a case-insensitive one is.
  func testTheLabelsFollowTheFoldersVolumeRule() {
    let list = ProtectedLocations(home: "/Users/pat")

    func text(_ comparison: PathComparison) -> String {
      ControllerReviewText.permissionLines(
        for: .inputFolder("/Users/pat/documents/talks", protected: list, comparison: comparison),
        prefix: "  ", protected: list
      ).joined(separator: "\n")
    }

    XCTAssertFalse(text(.exact).contains("Lies in or names"), text(.exact))
    XCTAssertTrue(
      text(PathComparison(isCaseSensitive: false)).contains("Lies in or names: Documents"))
  }

  /// Catches an Ask Again row that names no folder, or one that prints the folder unescaped. A
  /// denial on an input folder names it, escaped as the sheet's line is. A denial with no folder
  /// reads as it did.
  @MainActor
  func testTheDenialNamesItsFolderEscaped() {
    let key = PermissionRequests.Key(requester: .connection(1), power: "startup")
    let requests = PermissionRequests()

    requests.recordDenial(
      key, subject: "Sheet (dev.example.sheet)", title: "Start this version", folder: "/tmp/a\nb")

    let denial = requests.denials[0]
    let text = ControllerReviewText.summary(denial)

    XCTAssertTrue(
      text.contains("Start this version on the input folder /tmp/a\\nb."), text)

    let none = PermissionRequests.Denial(
      id: 2, key: key, subject: "S", title: "T", folder: nil, canAskAgain: true)

    XCTAssertEqual(
      ControllerReviewText.summary(none),
      "You denied S: T. Later requests are refused without asking until you choose Ask Again.")

    let forTheRun = PermissionRequests.Denial(
      id: 3, key: key, subject: "S", title: "T", folder: nil, canAskAgain: false)

    XCTAssertEqual(
      ControllerReviewText.summary(forTheRun),
      "You denied S: T. It stays denied until this run ends, and a new run asks again.")
  }

  /// Catches a question-only session whose sheet leaves out that its first form is its first pane and
  /// may open a new window, since it asks for no pane control.
  func testAQuestionSessionsSheetSaysItsFirstFormMayOpenAWindow() {
    let asking = ControllerReviewText.summary(
      Self.review(isDirect: true, requested: [.askUser], canRemember: false, isQuestions: true))

    XCTAssertTrue(asking.contains("first form is its first pane"), asking)
    XCTAssertTrue(asking.contains("new window"), asking)
    XCTAssertFalse(
      ControllerReviewText.summary(Self.review(requested: [.askUser])).contains("new window"))
  }

  /// Catches a sheet for one power that names another's. Pane control's sheet says nothing of pane
  /// capture, and browser read's says nothing of browser script.
  func testTheNewPowersEachAddAnExplanatoryLine() {
    func text(_ power: ControllerPermission) -> String {
      ControllerReviewText.summary(Self.review(requested: [power]))
    }

    XCTAssertFalse(text(.paneControl).contains("Pane capture"))
    XCTAssertFalse(text(.browserRead).contains("Browser script"))
  }

  /// Catches an input sheet that hides what the kind sends or what user activation unlocks. It names
  /// mouse clicks, scrolling, and key presses, and that the page sees them as the user's. It names
  /// pop-ups, clipboard writes, fullscreen, and sound. It says a click counts as the user's for
  /// downloads and links to other apps. It says no window or menu key goes out, and
  /// it never says the kind grants nothing. The kind is at edition 2 and grants commands, so an
  /// approval made at edition 0 or 1 asks again.
  func testTheBrowserInputSheetNamesTheInputAndWhatUserActivationUnlocks() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserInput]))

    for word in [
      "mouse clicks, scrolling, and key presses", "as if you made them", "pop-up windows",
      "writing to your clipboard", "entering fullscreen", "playing sound", "no window or menu key",
      "saves the file with no question", "hands the link on as yours would",
    ] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.browserInput.edition, 2)
    XCTAssertTrue(ControllerPermissionEditions.grantingNothing.isEmpty)

    for older in [0, 1] {
      XCTAssertNotEqual(
        ControllerPermission(.browserInput, edition: older), ControllerPermission.browserInput,
        "an approval at edition \(older) is another permission")
    }
  }

  /// Catches a capture sheet that hides what a capture of the source pane reveals, or what the
  /// browser's PDF output and find in page add. It says the image shows the output of earlier
  /// commands in the tab the program runs in. It says a PDF writes the whole page and a find
  /// searches it, selecting and scrolling to a match, and that searches reveal any text the page
  /// holds, and that held with browser navigation it shows any site the user is signed in to. The
  /// kind is at edition 2, so an approval made at edition 0 or 1 asks again, and it
  /// holds power.
  func testThePaneCaptureSheetNamesWhatACaptureOfTheSourcePaneReveals() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.paneCapture]))

    for word in ["image", "earlier commands", "Any other tab must be one it opened", "may read"] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    for word in [
      "PDF", "whole page", "search the page", "selects and scrolls", "any text the page",
      "Held with browser navigation, a capture or a PDF shows any site you are signed in to",
    ] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.paneCapture.edition, 2)
    XCTAssertFalse(ControllerPermissionEditions.grantingNothing.contains("pane-capture"))
    for older in [0, 1] {
      XCTAssertNotEqual(
        ControllerPermission(.paneCapture, edition: older), ControllerPermission.paneCapture,
        "an approval at edition \(older) is another permission")
    }
  }

  /// Catches a network read sheet that hides what headers and bodies hold. It names the headers,
  /// cookies, and authorization a request carries, the bodies it can read and their limits, and the
  /// context menu change. The edition moved when headers and bodies joined, so an older approval
  /// asks again.
  func testTheBrowserNetworkReadSheetNamesHeadersCookiesBodiesAndTheirLimits() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserNetworkRead]))

    for word in [
      "each request", "address, method, type, result", "request and response headers",
      "cookies and authorization", "body of a response", "2 MiB, or 8 MiB for a binary",
      "Inspect Element",
    ] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("no headers"), sheet)
    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.browserNetworkRead.edition, 1)
    XCTAssertNotEqual(
      ControllerPermission(.browserNetworkRead, edition: 0),
      ControllerPermission.browserNetworkRead,
      "an approval at edition 0 is another permission")
  }

  /// Catches a console sheet that hides what a log can hold or the context menu change. A page
  /// chooses its own log lines, so the sheet says they may hold a token or personal data, names the
  /// workers it covers, says earlier messages are not reported, and says Inspect Element appears
  /// while a tab is watched.
  func testTheBrowserConsoleSheetNamesWhatALogCanHoldAndTheContextMenu() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserConsole]))

    for word in [
      "write to their console", "errors they do not catch", "dedicated workers",
      "token or personal data", "before the watch started", "Inspect Element",
    ] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.browserConsole.edition, 0)
  }

  /// Catches a network control sheet that hides what the power does. A held request carries the
  /// user's signed-in session, so the sheet says a program can hold, change, answer with a made-up
  /// response, or fail what the pages send, that it can turn the cache off, that an unanswered
  /// request continues after 30 seconds, and that Inspect Element appears while a tab is controlled.
  func testTheBrowserNetworkControlSheetNamesWhatAHeldRequestCanDo() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserNetworkControl]))

    for word in [
      "hold, change, answer with a made-up response, or fail", "signed in as you", "cache",
      "30 seconds", "Inspect Element",
    ] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.browserNetworkControl.edition, 0)
  }

  /// Catches a debug sheet that hides what the power does. A pause freezes the page, code run in a
  /// paused frame acts as the page signed in as the user, and the sheet says when a pause ends and
  /// that heap snapshots are not available.
  func testTheBrowserDebugSheetNamesWhatAPauseAndAFrameEvaluationCanDo() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserDebug]))

    for word in [
      "pause", "30 seconds", "Resume or Stop", "run code in a paused frame", "signed in as you",
      "5 seconds", "Heap snapshots are not available", "Inspect Element",
    ] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.browserDebug.edition, 0)
  }

  /// Catches a raw sheet that promises more than raw delivers, or hides what page code does. Raw
  /// reads, page code needs browser script as well, the sheet names what page code can write and
  /// send and that it stays after the run, and it names what raw never does.
  func testTheBrowserInspectorRawSheetSaysWhatRawReadsWhatPageCodeDoesAndWhatStaysOut() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserInspectorRaw]))

    for sentence in [
      "reads the DOM, the style sheets, and the storage of the site's own origin in tabs it opened",
      "console messages and their network events with headers",
      "With browser script as well, it runs page code as you and edits the page.",
      "Page code can write that site's storage and cookies, send requests signed in as you, and "
        + "navigate the page, and what it wrote or sent stays after the run.",
      "Raw does not pause a page, hold or change a request, set a breakpoint, or capture the page",
      "The session ends with the run.", "Inspect Element",
    ] {
      XCTAssertTrue(sheet.contains(sentence), "\(sentence): \(sheet)")
    }

    for claim in ["includes the other inspector powers", "take back", "Everything ends"] {
      XCTAssertFalse(sheet.contains(claim), "\(claim): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.browserInspectorRaw.edition, 0)
  }

  /// Catches an emulation sheet that names a power the build lacks. Timezone is off in this
  /// build, so the sheet names the device scale and the end with the run, and not a zone.
  func testTheBrowserEmulationSheetNamesOnlyDeviceScale() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserEmulation]))

    XCTAssertTrue(sheet.contains("device scale"), sheet)
    XCTAssertTrue(sheet.contains("ends with the run"), sheet)
    XCTAssertFalse(sheet.lowercased().contains("timezone"), sheet)
    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
  }

  /// Catches an input sheet that leaves out the script run with the user's activation, which grew
  /// the kind to edition 2, so an approval from edition 1 asks again.
  func testTheBrowserInputSheetNamesScriptRunWithActivationAndTheKindIsAtEditionTwo() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserInput]))

    XCTAssertTrue(sheet.contains("Held with browser script, it also runs script"), sheet)
    XCTAssertTrue(sheet.contains("your own click or key press"), sheet)
    XCTAssertEqual(ControllerPermission.browserInput.edition, 2)
    XCTAssertNotEqual(
      ControllerPermission(.browserInput, edition: 1), ControllerPermission.browserInput)
  }

  /// Catches a cookies sheet that hides what the kind returns or how far it reaches. It says the
  /// kind returns session cookies, HttpOnly ones included, which work outside uniterm. It says the
  /// kind reaches every site when held with browser navigation, browser script, or browser input,
  /// and that a write stays in the browser's store. The kind is at edition 1 and grants a command,
  /// so an approval made at edition 0 asks again.
  func testTheBrowserCookiesSheetSaysItReturnsSessionCookiesAndReachesEverySiteWithNavigation() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserCookies]))

    for word in [
      "session cookies, HttpOnly ones included", "work outside uniterm", "every site",
      "browser navigation, browser script, or browser input", "stays after the run ends",
      "changes what your own tabs on that site send, including your sign-in",
    ] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.browserCookies.edition, 1)
    XCTAssertFalse(ControllerPermissionEditions.grantingNothing.contains("browser-cookies"))
    XCTAssertNotEqual(
      ControllerPermission(.browserCookies, edition: 0), ControllerPermission.browserCookies,
      "an approval at edition 0 is another permission")
  }

  /// Catches a navigation sheet that hides the page settings it now grants. It names the user
  /// agent, which every site the tab loads sees, the zoom, and print media. The kind is at edition
  /// 1, so an approval made at edition 0 asks again.
  func testTheBrowserNavigationSheetNamesThePageSettingsItNowCovers() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserNavigation]))

    for word in ["network access signed in as you", "user agent", "zoom", "print media"] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertEqual(ControllerPermission.browserNavigation.edition, 1)
    XCTAssertNotEqual(
      ControllerPermission(.browserNavigation, edition: 0), ControllerPermission.browserNavigation,
      "an approval at edition 0 is another permission")
  }

  /// Catches a browser script sheet that hides what the kind unlocks. It names running JavaScript
  /// as the signed-in user, answering dialogs, and the dialog and frame events and the frame list
  /// that next-events and list-frames give it in place of browser read. It no longer says it grants
  /// nothing, and the kind is at edition 1, so an approval made at edition 0 asks again.
  func testTheBrowserScriptSheetNamesTheScriptDialogAndFrameCoverageItUnlocks() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserScript]))

    for word in [
      "JavaScript", "signed in as you", "dialogs", "dialog's message", "frames",
      "origins", "page events", "frame list", "no browser read",
    ] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertFalse(sheet.contains("grants nothing"), sheet)
    XCTAssertEqual(ControllerPermission.browserScript.edition, 1)
    XCTAssertFalse(ControllerPermissionEditions.grantingNothing.contains("browser-script"))
  }

  /// Catches a browser read sheet that names only addresses, so an approval of it looks to cover no
  /// more than it did before page events and frames joined it. The sheet at edition 1 names what the
  /// events carry.
  func testTheBrowserReadSheetNamesTheEventsAndFramesItNowCovers() {
    let sheet = ControllerReviewText.summary(Self.review(requested: [.browserRead]))

    for word in ["loads", "redirects", "failures", "frames", "origins", "token"] {
      XCTAssertTrue(sheet.contains(word), "\(word): \(sheet)")
    }

    XCTAssertEqual(ControllerPermission.browserRead.edition, 1)
  }

  /// Catches a sheet that says nothing is granted for a kind whose power the window still hands out,
  /// and a kind with a power that the sheet leaves unexplained. The set the window drops and the
  /// sheets that say so agree.
  func testTheKindsTheWindowGivesNoPowerAreExactlyTheOnesTheirSheetsSayGrantNothing() {
    let all = ControllerPermissionEditions.current.kinds
    let named: [(String, ControllerPermission)] = [
      ("browser-script", .browserScript), ("browser-input", .browserInput),
      ("browser-cookies", .browserCookies), ("pane-capture", .paneCapture),
      ("browser-navigation", .browserNavigation), ("browser-read", .browserRead),
      ("browser-network-read", .browserNetworkRead), ("browser-emulation", .browserEmulation),
      ("browser-console", .browserConsole), ("browser-network-control", .browserNetworkControl),
      ("browser-debug", .browserDebug),
    ]

    for (kind, permission) in named {
      XCTAssertTrue(all.contains(kind), kind)

      let says = ControllerReviewText.summary(Self.review(requested: [permission]))
        .contains("grants nothing")

      XCTAssertEqual(
        says, ControllerPermissionEditions.grantingNothing.contains(kind), kind)
    }
  }

  /// Catches a sheet that promises a window to a program that asks for no pane control, which can
  /// open nothing.
  func testTheNewWindowLineAppearsOnlyForPaneControl() {
    let text = ControllerReviewText.summary(Self.review(requested: [.clipboardRead]))

    XCTAssertFalse(text.contains("new window"), text)
  }

  /// Catches claimed arguments shown as if verified, shown unquoted, or with a control character
  /// that fakes a line. A direct client's sheet marks them as claimed and quotes each.
  func testADirectClientsArgumentsAreQuotedAndMarkedAsClaimed() {
    let claim = ReviewClaim(
      path: "/usr/bin/python3", arguments: ["python3", "good.py\nPath: /fake"],
      origin: "Not traced to a uniterm tab")
    let text = ControllerReviewText.summary(
      Self.review(isDirect: true, claim: claim, canRemember: false))

    XCTAssertTrue(text.contains("Arguments, as the program claims them, never verified"), text)
    XCTAssertTrue(text.contains("\u{201C}python3\u{201D}"), text)
    XCTAssertFalse(text.contains("\nPath: /fake"), text)
    XCTAssertTrue(text.contains("cannot be trusted"), text)
  }

  /// Catches a trust choice offered for a direct client. Only Allow Once, Allow for This Run, and
  /// Deny are, and the help says why.
  func testADirectClientIsOfferedNoTrust() {
    let review = Self.review(isDirect: true, canRemember: false)

    XCTAssertEqual(
      ControllerReviewText.offered(for: review), [.allowOnce, .allowForSession, .deny])
    XCTAssertTrue(ControllerReviewText.choices(for: review).contains("no trust choice is offered"))
  }

  /// Catches a tab sheet that merges scopes into trust that covers external runs without saying so,
  /// and an external sheet that does not say the trust it adds covers runs outside a tab.
  func testTrustChoicesSayWhichRunsTheyCover() {
    let tab = ControllerReviewText.summary(
      Self.review(external: false, claim: nil, extendsExternal: [.trustVersion]))

    XCTAssertTrue(tab.contains("also covers runs started outside a tab"), tab)
    XCTAssertTrue(tab.contains("Trust This Version adds these powers"), tab)

    let external = Self.review(revisesTabOnly: true)

    XCTAssertTrue(
      ControllerReviewText.summary(external).contains("trusted this for runs started in a tab"))
    XCTAssertTrue(
      ControllerReviewText.choices(for: external).contains("started outside a tab too"))
    XCTAssertTrue(
      ControllerReviewText.choices(for: Self.review(external: false, claim: nil))
        .contains("still asks"))
  }

  /// Catches an undeclared program's sheet that reads as a script file's, or leaves out its path
  /// and the claim marker on its arguments.
  func testAnUndeclaredProgramsSheetNamesTheProgram() {
    let review = UndeclaredReview(
      id: 2, name: "scratch", capabilities: [], connection: 9, pid: 99,
      program: ReviewClaim(
        path: "/usr/bin/nc", arguments: ["nc", "-U", "sock"],
        origin: "Not traced to a uniterm tab"))
    let text = ControllerReviewText.summary(review)

    XCTAssertTrue(text.hasPrefix("Undeclared program: scratch"), text)
    XCTAssertTrue(text.contains("Path: /usr/bin/nc"), text)
    XCTAssertTrue(text.contains("never verified"), text)
    XCTAssertTrue(text.contains("Its calls wait for your answer"), text)
  }
}
