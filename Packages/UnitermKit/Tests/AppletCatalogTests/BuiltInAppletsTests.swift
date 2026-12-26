import AppKit
import AppletCatalog
import AppletKit
import BrowserApplet
import CanvasApplet
import DataViewerApplet
import FileExplorerApplet
import FileRouting
import ImageViewerApplet
import MapViewerApplet
import QuestionsApplet
import ReplApplet
import RoutingTestSupport
import TerminalApplet
import TextViewerApplet
import WindowKit
import XCTest

/// Proves the production catalog against the system's real type database. The Info.plist drift
/// check joins it when the app declares document types.
final class BuiltInAppletsTests: XCTestCase {
  /// Catches a declaration that changes without a deliberate edit here. The terminal opens folders
  /// as the owner, the data viewer opens CSV, JSON, and `.xlsx` as the owner, the map viewer
  /// opens GeoJSON as the owner, and the text viewer opens PDF, RTF, and Word as the owner. The
  /// browser opens uniterm's tab sets and URI lists, and `http` and `https` links, as the owner.
  /// The REPL opens nothing, and neither does the Questions pane, which a program opens and takes
  /// no control. The terminal, the REPL, the text viewer, and the browser declare remote control.
  /// The image viewer, the map viewer, and the canvas declare every combination. The canvas opens
  /// nothing, since programs draw on it. The File Explorer declares remote control and claims
  /// folders as an alternate, so the terminal stays their owner.
  func testTheCatalogIsTheTerminalOpeningFoldersAndTheDataViewerOpeningTables() {
    XCTAssertEqual(
      BuiltInApplets.declarations,
      [
        AppletTypeDeclaration(
          typeID: "terminal", displayName: "Terminal", symbolName: "terminal",
          opens: [OpenedType("public.folder", rank: .owner)],
          controlSupport: [.disconnected, .remoteControlled]),
        AppletTypeDeclaration(
          typeID: "data-viewer", displayName: "Data Viewer", symbolName: "tablecells",
          opens: [
            OpenedType("public.comma-separated-values-text", rank: .owner),
            OpenedType("public.json", rank: .owner),
            OpenedType("org.openxmlformats.spreadsheetml.sheet", rank: .owner),
          ]),
        AppletTypeDeclaration(
          typeID: "map-viewer", displayName: "Map Viewer", symbolName: "map",
          opens: [OpenedType("public.geojson", rank: .owner)],
          controlSupport: ControlCombination.all),
        AppletTypeDeclaration(
          typeID: "browser", displayName: "Browser", symbolName: "safari",
          opens: [
            OpenedType("dev.uniterm.tabs", rank: .owner),
            OpenedType("dev.uniterm.uri-list", rank: .owner),
          ],
          schemes: [OpenedScheme("http", rank: .owner), OpenedScheme("https", rank: .owner)],
          controlSupport: [.disconnected, .remoteControlled]),
        AppletTypeDeclaration(
          typeID: "image-viewer", displayName: "Image Viewer", symbolName: "photo",
          opens: [
            OpenedType("public.image", rank: .owner),
            OpenedType("public.folder", rank: .alternate),
          ], controlSupport: ControlCombination.all),
        AppletTypeDeclaration(
          typeID: "text-viewer", displayName: "Text Viewer", symbolName: "doc.text",
          opens: [
            OpenedType("com.adobe.pdf", rank: .owner),
            OpenedType("public.rtf", rank: .owner),
            OpenedType("com.microsoft.word.doc", rank: .owner),
            OpenedType("org.openxmlformats.wordprocessingml.document", rank: .owner),
            OpenedType("net.daringfireball.markdown", rank: .owner),
          ],
          controlSupport: [.disconnected, .remoteControlled]),
        AppletTypeDeclaration(
          typeID: "repl", displayName: "REPL", symbolName: "curlybraces", opens: [],
          controlSupport: [.disconnected, .remoteControlled]),
        AppletTypeDeclaration(
          typeID: "questions", displayName: "Questions", symbolName: "questionmark.bubble",
          opens: []),
        AppletTypeDeclaration(
          typeID: "canvas", displayName: "Canvas", symbolName: "scribble", opens: [],
          controlSupport: ControlCombination.all),
        AppletTypeDeclaration(
          typeID: "file-explorer", displayName: "File Explorer", symbolName: "folder",
          opens: [OpenedType("public.folder", rank: .alternate)],
          controlSupport: [.disconnected, .remoteControlled]),
      ])
  }

  /// Catches a type whose control is known only once a pane is built, a type that declares nothing
  /// but resolves to more than disconnected, and a driver combination no applet supports yet. Each
  /// answer is read from the declarations alone, so no applet starts and no driver launches.
  func testEveryTypesSupportedControlIsReadableFromItsDeclaration() {
    let remote: Set<ControlCombination> = [.disconnected, .remoteControlled]

    let expected: [String: Set<ControlCombination>] = [
      "terminal": remote, "repl": remote, "data-viewer": [.disconnected],
      "map-viewer": ControlCombination.all, "browser": remote,
      "image-viewer": ControlCombination.all, "text-viewer": remote, "questions": [.disconnected],
      "canvas": ControlCombination.all, "file-explorer": remote,
    ]

    XCTAssertEqual(Set(BuiltInApplets.declarations.map(\.typeID)), Set(expected.keys))

    for declaration in BuiltInApplets.declarations {
      XCTAssertEqual(
        AppletTypeDeclaration.supportedControl(
          forType: declaration.typeID, in: BuiltInApplets.declarations),
        expected[declaration.typeID], declaration.typeID)
    }

    XCTAssertEqual(
      AppletTypeDeclaration.supportedControl(
        forType: "launcher", in: BuiltInApplets.declarations),
      [.disconnected])
  }

  /// Catches an applet that takes applet commands before its own proposal designs them. Only the
  /// browser, the text viewer, the map viewer, the image viewer, and the canvas adopt the command
  /// hook. The terminal and the REPL may be remote-controlled, and still refuse every command,
  /// since only an applet that adopts the hook can take one.
  func testOnlyTheViewersAndTheBrowserAdoptTheCommandHook() {
    let types: [(String, any Applet.Type, Bool)] = [
      ("terminal", TerminalApplet.self, false), ("repl", ReplApplet.self, false),
      ("data-viewer", DataViewerApplet.self, false), ("map-viewer", MapViewerApplet.self, true),
      ("browser", BrowserApplet.self, true), ("image-viewer", ImageViewerApplet.self, true),
      ("text-viewer", TextViewerApplet.self, true), ("questions", QuestionsApplet.self, false),
      ("canvas", CanvasApplet.self, true), ("file-explorer", FileExplorerApplet.self, false),
    ]

    for (name, type, adopts) in types {
      XCTAssertEqual(type is any AppletCommandHandling.Type, adopts, name)
    }
  }

  /// Every shipped applet type, with the declaration it carries, so a type and its ID cannot be
  /// paired wrongly here.
  private let appletTypes: [(AppletTypeDeclaration, any Applet.Type)] = [
    (TerminalApplet.typeDeclaration, TerminalApplet.self),
    (ReplApplet.typeDeclaration, ReplApplet.self),
    (DataViewerApplet.typeDeclaration, DataViewerApplet.self),
    (MapViewerApplet.typeDeclaration, MapViewerApplet.self),
    (BrowserApplet.typeDeclaration, BrowserApplet.self),
    (ImageViewerApplet.typeDeclaration, ImageViewerApplet.self),
    (TextViewerApplet.typeDeclaration, TextViewerApplet.self),
    (QuestionsApplet.typeDeclaration, QuestionsApplet.self),
    (CanvasApplet.typeDeclaration, CanvasApplet.self),
    (FileExplorerApplet.typeDeclaration, FileExplorerApplet.self),
  ]

  /// Catches a routed file that replaces what a pane shows, and a batch question that counts the
  /// wrong panes. The walk takes a file in place only in an applet that adds a tab for it, and the
  /// list the router counts new panes from names exactly those applets. The terminal declares
  /// folders and takes none in place, so a folder it opens gets a pane of its own. The explorer
  /// takes a folder as a tab, with no swap of what a pane shows.
  func testAFileIsMatchedInPlaceOnlyInAnAppletThatTakesItAsATab() {
    XCTAssertEqual(
      Set(appletTypes.map(\.0.typeID)), Set(BuiltInApplets.declarations.map(\.typeID)),
      "an applet type is missing here")

    for (declaration, type) in appletTypes {
      let name = declaration.typeID
      let inPlace = OpenCapability.takesFileInPlace(type)

      XCTAssertEqual(inPlace, BuiltInApplets.filesAsTabs.contains(name), name)
    }

    XCTAssertFalse(OpenCapability.takesFileInPlace(TerminalApplet.self))
    XCTAssertFalse(FileExplorerApplet.self is any SourceReplacing.Type)
    XCTAssertEqual(
      BuiltInApplets.filesAsTabs,
      ["data-viewer", "map-viewer", "image-viewer", "text-viewer", "file-explorer"])
  }

  /// Catches an applet whose routed tabs would carry no group mark, with no error to say so. An
  /// applet that marks the tabs its group's owner opens, and also adds a tab for a routed source,
  /// marks that tab too.
  func testAnAppletThatMarksTabsAndAddsRoutedOnesMarksThoseToo() {
    for (declaration, type) in appletTypes
    where type is any GroupMarkedTabOwning.Type && type is any TabAdding.Type {
      XCTAssertTrue(type is any GroupMarkedTabAdding.Type, declaration.typeID)
    }
  }

  /// Catches an applet that declares a URL scheme but cannot open a URL as a new tab, so a link the
  /// walk sends it would be refused. Every applet that declares a scheme opens it as a tab.
  func testEveryAppletThatDeclaresASchemeOpensAURLAsANewTab() {
    let declaring = appletTypes.filter { !$0.0.schemes.isEmpty }

    XCTAssertEqual(declaring.map(\.0.typeID), ["browser"])

    for (declaration, type) in declaring {
      XCTAssertTrue(type is any URLTabOpening.Type, declaration.typeID)
    }
  }

  /// Catches a pane that loads a page and is missing from the list a program's file open reads, so
  /// a program denied the network could load a page by opening a file. Every applet that declares a
  /// web scheme is on the list, and nothing else is. The browser is on it before it declares any
  /// file type, so the gate stands when it does.
  func testThePageLoadingListIsTheAppletsThatDeclareAWebScheme() {
    let web = BuiltInApplets.declarations.filter { declaration in
      declaration.schemes.contains { ["http", "https"].contains($0.scheme) }
    }

    XCTAssertEqual(BuiltInApplets.pageLoadingTypes, Set(web.map(\.typeID)))
    XCTAssertEqual(BuiltInApplets.pageLoadingTypes, ["browser"])
  }

  /// Catches a viewer declaration that lets an exec driver start. The viewer takes remote
  /// commands and never owns a child process, so every exec combination is refused from the
  /// declaration alone, before anything launches.
  func testTheTextViewerRefusesEveryExecCombinationBeforeLaunch() {
    let supported = AppletTypeDeclaration.supportedControl(
      forType: "text-viewer", in: BuiltInApplets.declarations)

    XCTAssertTrue(supported.contains(.remoteControlled))
    XCTAssertFalse(supported.contains(.disconnectedExec))
    XCTAssertFalse(supported.contains(.remoteControlledExec))
  }

  /// Catches an image that routes anywhere but the image viewer, and a folder that stops routing to
  /// the terminal because the image viewer also declares folders. The viewer's folder claim is an
  /// alternate, so the terminal stays the default.
  func testImagesRouteToTheImageViewerAndFoldersStayWithTheTerminal() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let router = FileRouter(declarations: BuiltInApplets.declarations)
    let png = folder.appendingPathComponent("a.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: png)

    guard case .open(_, let imageApplet, _, _) = router.decide(png) else {
      return XCTFail("a PNG did not route")
    }

    XCTAssertEqual(imageApplet, "image-viewer")

    guard case .open(_, let folderApplet, _, _) = router.decide(folder) else {
      return XCTFail("a folder did not route")
    }

    XCTAssertEqual(folderApplet, "terminal")
  }

  /// Catches an Open With on a folder that misses the explorer or lists it before the owner, and a
  /// saved choice of the explorer that folders do not follow.
  @MainActor
  func testOpenWithOffersTheExplorerForAFolderAndASavedChoiceSendsItThere() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let router = FileRouter(declarations: BuiltInApplets.declarations)

    XCTAssertEqual(
      router.candidates(forType: "public.folder").map(\.typeID),
      ["terminal", "image-viewer", "file-explorer"])

    let saved = FileRouter(
      declarations: BuiltInApplets.declarations,
      savedChoices: ["public.folder": "file-explorer"])

    XCTAssertEqual(
      saved.decide(folder),
      .open(
        file: folder, appletTypeID: "file-explorer", startDirectory: folder.path,
        type: "public.folder"))
  }

  /// Catches a misspelled symbol name. The system returns no image for a name it lacks, and the
  /// palette row would then show no icon without any error.
  func testEverySymbolNameResolvesToASystemImage() {
    for declaration in BuiltInApplets.declarations {
      XCTAssertNotNil(
        NSImage(systemSymbolName: declaration.symbolName, accessibilityDescription: nil),
        declaration.typeID)
    }
  }

  /// Catches a table file that routes anywhere but the data viewer, or a router that cannot type a
  /// real `.csv`, `.json`, or `.xlsx` file. The file stays in its own folder.
  func testTableFilesRouteToTheDataViewer() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let router = FileRouter(declarations: BuiltInApplets.declarations)

    for (name, type) in [
      ("a.csv", "public.comma-separated-values-text"), ("a.json", "public.json"),
      ("a.xlsx", "org.openxmlformats.spreadsheetml.sheet"),
    ] {
      let file = folder.appendingPathComponent(name)
      try Data("x,y\n1,2\n".utf8).write(to: file)

      XCTAssertEqual(
        router.decide(file),
        .open(file: file, appletTypeID: "data-viewer", startDirectory: folder.path, type: type),
        name)
    }
  }

  /// Catches a GeoJSON file that routes to the data viewer, or plain JSON that routes to the map.
  /// `public.geojson` conforms to `public.json`, so the map's claim is the more specific one. The
  /// files are real, and the type comes from the system.
  func testGeoJSONRoutesToTheMapAndPlainJSONStaysWithTheDataViewer() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let router = FileRouter(declarations: BuiltInApplets.declarations)

    let geo = folder.appendingPathComponent("places.geojson")
    try Data(#"{"type":"FeatureCollection","features":[]}"#.utf8).write(to: geo)

    XCTAssertEqual(
      router.decide(geo),
      .open(
        file: geo, appletTypeID: "map-viewer", startDirectory: folder.path,
        type: "public.geojson"))

    let json = folder.appendingPathComponent("places.json")
    try Data(#"{"type":"FeatureCollection","features":[]}"#.utf8).write(to: json)

    XCTAssertEqual(
      router.decide(json),
      .open(
        file: json, appletTypeID: "data-viewer", startDirectory: folder.path,
        type: "public.json"))
  }

  /// Catches a PDF, an RTF, or a Markdown file that routes anywhere but the text viewer, or a router
  /// that cannot type one of them from a real file. Markdown is the case to watch: the system may
  /// type `.md` dynamically, and only the extension's registered types reach the text viewer's
  /// claim. The files stay in their own folder.
  func testDocumentFilesRouteToTheTextViewer() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let router = FileRouter(declarations: BuiltInApplets.declarations)

    let documents: [(name: String, bytes: String)] = [
      ("a.pdf", "%PDF-1.4\n%%EOF\n"), ("a.rtf", #"{\rtf1\ansi hello}"#), ("a.md", "# Notes\n"),
    ]

    for document in documents {
      let file = folder.appendingPathComponent(document.name)
      try Data(document.bytes.utf8).write(to: file)

      guard case .open(let routed, let applet, let start, _) = router.decide(file) else {
        XCTFail("\(document.name) did not route: \(router.decide(file))")
        continue
      }

      XCTAssertEqual(routed, file, document.name)
      XCTAssertEqual(applet, "text-viewer", document.name)
      XCTAssertEqual(start, folder.path, document.name)
    }
  }

  /// Catches a tab file that routes anywhere but the browser, a renamed tab set that does not reach
  /// the data viewer as plain JSON, a JSON or HTML file that the browser's claims take, and a
  /// `.uris` file whose preferred type another app declares that misses the browser.
  ///
  /// It also runs the catalog audit with the browser's new types known. The audit catches two
  /// applets that own a type or claim a scheme at the same rank, a type no one declares or one
  /// declared with no conformance, and a `public.directory` claim.
  ///
  /// The table stands in for the system's types, which do not know uniterm's own until the app
  /// registers.
  func testTabFilesRouteToTheBrowserAndJSONAndHTMLRouteAsBefore() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let types = TableTypes()
    let router = FileRouter(declarations: BuiltInApplets.declarations, types: types)
    let withoutTabFiles = FileRouter(
      declarations: BuiltInApplets.declarations.map { declaration in
        declaration.typeID == "browser"
          ? AppletTypeDeclaration(
            typeID: declaration.typeID, displayName: declaration.displayName,
            symbolName: declaration.symbolName, opens: [], schemes: declaration.schemes,
            controlSupport: declaration.controlSupport)
          : declaration
      }, types: types)

    func applet(_ name: String) throws -> String? {
      let file = folder.appendingPathComponent(name)
      try Data("{}".utf8).write(to: file)

      guard case .open(_, let applet, _, _) = router.decide(file) else { return nil }

      return applet
    }

    XCTAssertEqual(try applet("Tabs.uniterm-tabs"), "browser")
    XCTAssertEqual(try applet("Tabs.json"), "data-viewer")
    XCTAssertEqual(try applet("Tabs-again.uniterm-tabs"), "browser")
    XCTAssertEqual(try applet("list.uris"), "browser")
    XCTAssertEqual(try applet("list.uri"), "browser", "a foreign preferred type missed the browser")

    for name in ["plain.json", "page.html"] {
      let file = folder.appendingPathComponent(name)
      try Data("x".utf8).write(to: file)

      XCTAssertEqual(router.decide(file), withoutTabFiles.decide(file), name)
    }

    XCTAssertEqual(
      CatalogAudit.problems(in: BuiltInApplets.declarations, types: types), [],
      "the catalog has two owners, an undeclared type, or a directory claim")
  }

  /// Catches a shipped scheme claim that fails the audit, or a web link that resolves to anything
  /// but the browser. Only the browser declares schemes, and `file` is never one of them.
  func testTheShippedSchemesPassTheAuditAndResolveToTheBrowser() {
    let declared = BuiltInApplets.declarations.flatMap { $0.schemes.map(\.scheme) }

    XCTAssertEqual(Set(declared), ["http", "https"])
    XCTAssertEqual(
      BuiltInApplets.declarations.filter { !$0.schemes.isEmpty }.map(\.typeID), ["browser"])

    for scheme in ["http", "https", "HTTPS"] {
      XCTAssertEqual(
        SchemeRouter.appletTypeID(forScheme: scheme, in: BuiltInApplets.declarations), "browser")
    }

    XCTAssertNil(SchemeRouter.appletTypeID(forScheme: "mailto", in: BuiltInApplets.declarations))
    XCTAssertNil(SchemeRouter.appletTypeID(forScheme: "file", in: BuiltInApplets.declarations))
  }

  /// Catches a folder that routes anywhere but the terminal, started in the folder itself.
  func testAFolderRoutesToTheTerminalAtItself() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let router = FileRouter(declarations: BuiltInApplets.declarations)

    XCTAssertEqual(
      router.decide(folder),
      .open(
        file: folder, appletTypeID: "terminal", startDirectory: folder.path, type: "public.folder")
    )
  }

  /// Catches a package taken for a folder. A bundle conforms to `public.directory` and not to
  /// `public.folder`, so the router refuses it as unsupported.
  func testAPackageIsRefusedAsUnsupported() throws {
    let folder = try makeFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let bundle = folder.appendingPathComponent("Thing.app", isDirectory: true)
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)

    let router = FileRouter(declarations: BuiltInApplets.declarations)

    guard case .refused(_, .unsupported(let type)) = router.decide(bundle) else {
      return XCTFail("expected the package to be refused")
    }

    XCTAssertEqual(type, "com.apple.application-bundle")
  }

  /// The system's types, with uniterm's own tab types added as the app's `Info.plist` declares
  /// them. A `.uri` file stands for one whose preferred type another app declares, conforming to
  /// plain data, while the system also registers uniterm's URI list type for the extension.
  private struct TableTypes: ContentTypeSystem {
    let system = SystemContentTypes()

    let parents: [String: [String]] = [
      "dev.uniterm.tabs": ["public.json"], "dev.uniterm.uri-list": ["public.plain-text"],
      "com.example.other-uri": ["public.data"],
    ]

    let byExtension = [
      "uniterm-tabs": "dev.uniterm.tabs", "uris": "dev.uniterm.uri-list",
      "uri": "com.example.other-uri",
    ]

    let registered = ["uri": ["com.example.other-uri", "dev.uniterm.uri-list"]]

    func identifier(of url: URL) -> String? {
      byExtension[url.pathExtension] ?? system.identifier(of: url)
    }

    func identifiers(forExtension ext: String) -> [String] {
      registered[ext] ?? system.identifiers(forExtension: ext)
    }

    func conforms(_ identifier: String, to other: String) -> Bool {
      if identifier == other { return true }

      guard let up = parents[identifier] else { return system.conforms(identifier, to: other) }

      return up.contains { conforms($0, to: other) }
    }

    func isKnown(_ identifier: String) -> Bool {
      parents[identifier] != nil || system.isKnown(identifier)
    }
  }

  private func makeFolder() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-catalog-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}
