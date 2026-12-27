import AppKit
import AppletCatalog
import AppletKit
import BrowserApplet
import CanvasApplet
import DataViewerApplet
import DirectoryTestSupport
import FileExplorerApplet
import ImageViewerApplet
import LookupPool
import LookupTestSupport
import MapViewerApplet
import QuestionsApplet
import ReplApplet
import SourceTestSupport
import TerminalApplet
import TerminalSurface
import TextViewerApplet
import XCTest

/// The rule every applet's `currentDirectory` follows: it does no file-system work on the main
/// thread, so it returns the path it holds, or nil.
@MainActor
final class CurrentDirectoryContractTests: XCTestCase {
  private static let gone = "/uniterm-no-such-directory/inside/deeper"

  private typealias Build = @MainActor (CurrentDirectoryContractTests) throws -> [any Applet]

  private struct Entry {
    let expected: String?
    let build: Build
  }

  /// Every built-in type, built over a path that does not exist.
  private var table: [String: Entry] {
    let gone = Self.gone

    return [
      "terminal": Entry(expected: gone) { test in
        let engine = CatalogFakeEngine()
        let applet = TerminalApplet(
          engine: engine, start: .resolved(.testing("/tmp")), directories: .testing(home: "/tmp"))
        applet.start(origin: .user)
        engine.sessions[0].onEvent?(.workingDirectoryChanged(gone))

        // A tab that still waits for its directory check reports the directory it was asked for.
        // The resolver answers nothing here, so no timing decides the value.
        let waiting = try TerminalApplet(
          engine: CatalogFakeEngine(),
          restoring: TerminalDescription(
            mode: .shell, tabs: [.init(workingDirectory: gone, startDirectory: "/tmp")]
          )
          .appletDescription(),
          directories: .testing(home: "/tmp", exists: { _ in false }))

        return [applet, waiting]
      },
      "data-viewer": Entry(expected: gone) { _ in
        let empty = DataViewerApplet(
          startDirectory: gone, directories: .testing(), sources: .testing())
        let withFile = try DataViewerApplet(
          restoring: DataViewerDescription(startDirectory: "/", path: gone + "/x.csv")
            .appletDescription(), directories: .testing(), sources: .testing())

        return [empty, withFile]
      },
      "map-viewer": Entry(expected: gone) { _ in
        let empty = MapViewerApplet(
          startDirectory: gone, directories: .testing(), sources: .testing())
        let withFile = try MapViewerApplet(
          restoring: MapViewerDescription(startDirectory: "/", path: gone + "/x.geojson")
            .appletDescription(), directories: .testing(), sources: .testing())

        return [empty, withFile]
      },
      "text-viewer": Entry(expected: gone) { _ in
        [TextViewerApplet(startDirectory: gone, directories: .testing(), sources: .testing())]
      },
      "image-viewer": Entry(expected: gone) { _ in
        let empty = ImageViewerApplet(
          startDirectory: gone, directories: .testing(), sources: .testing())
        let withFile = try ImageViewerApplet(
          restoring: ImageViewerDescription(startDirectory: "/", path: gone + "/x.png")
            .appletDescription(), directories: .testing(), sources: .testing())

        let folder = try ImageViewerApplet(
          restoring: ImageViewerDescription(startDirectory: "/", path: gone, kind: .folder)
            .appletDescription(), directories: .testing(), sources: .testing())

        return [empty, withFile, folder]
      },
      "browser": Entry(expected: nil) { _ in
        let services = BrowserServices.live(
          searchEngine: { .duckDuckGo },
          directory: FileManager.default.temporaryDirectory
            .appending(path: "uniterm-contract-\(UUID().uuidString)", directoryHint: .isDirectory))

        return [BrowserApplet(dataStore: .nonPersistent(), services: services)]
      },
      "repl": Entry(expected: nil) { _ in
        [
          ReplApplet(
            engine: CatalogFakeEngine(),
            services: ReplServices(helper: { nil }, openChannel: { _ in .refused(.scriptingOff) }),
            directories: .testing(home: gone))
        ]
      },
      "questions": Entry(expected: nil) { _ in [QuestionsApplet()] },
      "canvas": Entry(expected: nil) { _ in [CanvasApplet()] },
      "file-explorer": Entry(expected: gone) { test in
        let home = DirectoryResolver.testing().home
        let lister = FolderLister(looking: test.liveLookupPool())
        let findsNothing = FolderLister(
          looking: LookupPool.fake(
            FakeLookups(
              list: { _, _, _ in ENOENT }, info: { _, _ in .failure(.posix(ENOENT)) })))
        let shown = FileExplorerApplet(
          start: .resolved(.testing(gone)), home: home, lister: lister)
        let held = FileExplorerApplet(start: .held(gone), home: home, lister: findsNothing)
        let restored = try AppletRestorers([
          FileExplorerApplet.restoration(home: home, lister: findsNothing)
        ]).prepare(
          AppletDescription(
            type: "file-explorer", version: 1,
            payload: .object([
              "tabs": .array([.object(["folder": .string(gone)])]), "selected": .number(0),
            ]))
        ).build()

        return [shown, held, restored]
      },
    ]
  }

  /// Catches a built-in applet that filters its directory by existence. The check would run on
  /// the main thread, and a mount that stopped answering would freeze every window.
  func testNoBuiltInAppletFiltersItsCurrentDirectoryByExistence() throws {
    for (typeID, entry) in table {
      for applet in try entry.build(self) {
        XCTAssertEqual(applet.currentDirectory, entry.expected, typeID)
        applet.close()
      }
    }
  }

  /// Catches a new applet type that skips the table above. It cannot show that a property never
  /// calls the file system. The doc comment on the contract carries that part.
  func testTheTableCoversEveryBuiltInType() {
    XCTAssertEqual(Set(table.keys), Set(BuiltInApplets.declarations.map(\.typeID)))
  }
}
