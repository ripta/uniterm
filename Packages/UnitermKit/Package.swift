// swift-tools-version: 6.2

import Foundation
import PackageDescription

// The terminal surface module is the only target that may depend on GhosttyKit. The path is fixed.
// scripts/build-ghostty.sh points it at the current keyed artifact.
let ghosttyKitPath = "Frameworks/GhosttyKit.xcframework"
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

if !FileManager.default.fileExists(atPath: packageRoot.appending(path: ghosttyKitPath).path) {
  fatalError(
    "GhosttyKit.xcframework is missing at Packages/UnitermKit/\(ghosttyKitPath). Run `make build`.")
}

let package = Package(
  name: "UnitermKit",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "ProcessInspection", targets: ["ProcessInspection"]),
    .library(name: "ThemeCore", targets: ["ThemeCore"]),
    .library(name: "Theme", targets: ["Theme"]),
    .library(name: "Preferences", targets: ["Preferences"]),
    .library(name: "PaneModel", targets: ["PaneModel"]),
    .library(name: "LayoutKit", targets: ["LayoutKit"]),
    .library(name: "WindowKit", targets: ["WindowKit"]),
    .library(name: "SettingsKit", targets: ["SettingsKit"]),
    .library(name: "TerminalSurface", targets: ["TerminalSurface"]),
    .library(name: "StatusKit", targets: ["StatusKit"]),
    .library(name: "AppletKit", targets: ["AppletKit"]),
    .library(name: "TerminalApplet", targets: ["TerminalApplet"]),
    .library(name: "FileExplorerApplet", targets: ["FileExplorerApplet"]),
    .library(name: "FileRouting", targets: ["FileRouting"]),
    .library(name: "AppletCatalog", targets: ["AppletCatalog"]),
    .library(name: "PathNames", targets: ["PathNames"]),
    .library(name: "SourceAccess", targets: ["SourceAccess"]),
    .library(name: "FileWatching", targets: ["FileWatching"]),
    .library(name: "TableData", targets: ["TableData"]),
    .library(name: "DataViewerApplet", targets: ["DataViewerApplet"]),
    .library(name: "GeoData", targets: ["GeoData"]),
    .library(name: "MapViewerApplet", targets: ["MapViewerApplet"]),
    .library(name: "CanvasModel", targets: ["CanvasModel"]),
    .library(name: "CanvasApplet", targets: ["CanvasApplet"]),
    .library(name: "PlaceSearch", targets: ["PlaceSearch"]),
    .library(name: "BrowserModel", targets: ["BrowserModel"]),
    .library(name: "BrowserInspector", targets: ["BrowserInspector"]),
    .library(name: "BrowserApplet", targets: ["BrowserApplet"]),
    .library(name: "ListWire", targets: ["ListWire"]),
    .library(name: "ListConverting", targets: ["ListConverting"]),
    .library(name: "DirectoryResolution", targets: ["DirectoryResolution"]),
    .library(name: "HelperWire", targets: ["HelperWire"]),
    .library(name: "HelperHost", targets: ["HelperHost"]),
    .library(name: "LookupWire", targets: ["LookupWire"]),
    .library(name: "LookupServing", targets: ["LookupServing"]),
    .library(name: "LookupPool", targets: ["LookupPool"]),
    .library(name: "ChildGuardWire", targets: ["ChildGuardWire"]),
    .library(name: "ChildGuardRuntime", targets: ["ChildGuardRuntime"]),
    .library(name: "ChildGuard", targets: ["ChildGuard"]),
    .library(name: "DocumentWire", targets: ["DocumentWire"]),
    .library(name: "DocumentDecoding", targets: ["DocumentDecoding"]),
    .library(name: "TextViewerModel", targets: ["TextViewerModel"]),
    .library(name: "TextViewerApplet", targets: ["TextViewerApplet"]),
    .library(name: "ImageDecoding", targets: ["ImageDecoding"]),
    .library(name: "ImageViewerApplet", targets: ["ImageViewerApplet"]),
    .library(name: "ScriptWire", targets: ["ScriptWire"]),
    .library(name: "ScriptRuntime", targets: ["ScriptRuntime"]),
    .library(name: "ScriptHost", targets: ["ScriptHost"]),
    .library(name: "ReplApplet", targets: ["ReplApplet"]),
    .library(name: "QuestionsApplet", targets: ["QuestionsApplet"]),
    .library(name: "ExecDriver", targets: ["ExecDriver"]),
    // Only a debug build of the app registers the fixtures, behind UNITERM_TEST_APPLETS.
    .library(name: "AppletFixtures", targets: ["AppletFixtures"]),
  ],
  dependencies: [
    // The first third-party Swift package. Only TableData uses it. The version is exact, and
    // Package.resolved is committed beside this file and in the Xcode workspace.
    .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20")
  ],
  targets: [
    // Process info helpers with no dependencies. It reads process identity and ancestry through
    // sysctl, which works on setuid root processes, and signals a process only while it is the one
    // a caller recorded. TerminalSurface, TerminalApplet, ScriptHost, and BrowserApplet use it, and
    // so do the ProcessTestSupport, ScriptTestSupport, ScriptHostTests, BrowserAppletTests,
    // ExecDriverTests, and TerminalSurfaceTests test targets.
    .target(name: "ProcessInspection"),
    // Splits a string read as a file path on the slash byte, the way the kernel reads it. It has no
    // dependencies, so every target can call it.
    .target(name: "PathNames"),
    .testTarget(name: "PathNamesTests", dependencies: ["PathNames"]),
    // Writes a file so a crash leaves the old one or the new one. The layout store and the
    // controller policy store write private files. The map's Save As and the screenshot save replace
    // a file a person chose. It also numbers the copies a store keeps of a file it set aside, which
    // the layout, trust, and HSTS stores share. It depends only on PathNames.
    .target(name: "AtomicFile", dependencies: ["PathNames"]),
    // The scanner that finds where each entry of a JSON store file begins and ends, and the bounded
    // read, the reader of one open file at any offset, and the lock the stores share. The trust
    // stores and the browser's HSTS file use it, so a fault inside one entry costs only that entry
    // in each. It has no dependencies.
    .target(name: "KeptFile"),
    // The palette's tokens, flavors, color values, and color math, with no AppKit. GeoData reads the
    // accent set from it. Theme adds the AppKit colors and re-exports it, so `import Theme` still
    // sees every name.
    .target(name: "ThemeCore"),
    .target(name: "Theme", dependencies: ["ThemeCore"]),
    .target(name: "Preferences"),
    .target(name: "StatusKit"),
    // The one resolver of directories: it checks a path off the main thread, and the type it hands
    // back is the only one a terminal launch accepts. It depends only on PathNames.
    .target(name: "DirectoryResolution", dependencies: ["PathNames"]),
    // What tests share to hand a resolver a check that blocks on a semaphore. It re-exports the
    // resolver's module, so a test target names one dependency.
    .target(
      name: "DirectoryTestSupport", dependencies: ["DirectoryResolution"],
      path: "Tests/DirectoryTestSupport"),
    // Rewrites the test bundle's file-system call stubs and records the calls that name a watched
    // path, with the thread each ran on. SurfaceCreationFileCallTests uses it to show libghostty's
    // surface creation touches the start directory on no main thread. It is a test helper, and no
    // product depends on it.
    .target(name: "FileCallProbe", path: "Tests/FileCallProbe"),
    .testTarget(
      name: "DirectoryResolutionTests",
      dependencies: ["DirectoryResolution", "DirectoryTestSupport"]),
    .target(
      name: "AppletKit",
      dependencies: [
        "DirectoryResolution", "LookupWire", "ProcessInspection", "SourceAccess", "StatusKit",
        "Theme", "PathNames",
      ]),
    .target(name: "PaneModel"),
    .target(name: "LayoutKit", dependencies: ["AppletKit", "AtomicFile", "PaneModel"]),
    .target(name: "FileRouting", dependencies: ["AppletKit", "SourceAccess"]),
    // An applet's exec driver: the JSON-lines wire, the bounded pipes, and the child process. It
    // reads and writes on threads of its own and hops to the main thread with bounded batches. A
    // driver's declared commands are read with ControllerPackage's rules, so a driver and a Janet
    // controller are held to the same bounds and the same key spellings. A driver's read request
    // takes SourceAccess's read scope bounds the same way.
    .target(
      name: "ExecDriver",
      dependencies: [
        "AppletKit", "ChildGuardWire", "ControllerPackage", "ProcessInspection", "SourceAccess",
        "StatusKit",
      ]),
    .target(
      name: "WindowKit",
      dependencies: [
        "DirectoryResolution",
        "Theme", "Preferences", "AppletKit", "StatusKit", "PaneModel", "LayoutKit", "FileRouting",
        "GeoData", "PlaceSearch", "ScriptHost", "ScriptWire", "ExecDriver", "ControllerPackage",
        "ControllerTrust", "SourceAccess", "BrowserModel", "QuestionForm", "QuestionsApplet",
        "ProcessInspection", "ChildGuardWire", "LookupPool", "LookupWire", "PathNames",
      ]),
    .target(name: "SettingsKit", dependencies: ["Preferences"]),
    .binaryTarget(name: "GhosttyKit", path: ghosttyKitPath),
    .target(
      name: "TerminalSurface",
      dependencies: [
        "ChildGuardWire", "DirectoryResolution", "GhosttyKit", "ProcessInspection", "Theme",
      ],
      // ghostty.h is an umbrella header that leaves out the headers beside it in the xcframework.
      // The artifact stays as Ghostty built it, so the warning is silenced here.
      swiftSettings: [.unsafeFlags(["-Xcc", "-Wno-incomplete-umbrella"])],
      // The static library needs the C++ runtime and the system frameworks that Ghostty's own
      // app links. A binary target carries no link settings.
      linkerSettings: [
        .linkedLibrary("c++"),
        .linkedFramework("Carbon"),
        .linkedFramework("Metal"),
        .linkedFramework("QuartzCore"),
        .linkedFramework("CoreText"),
        .linkedFramework("CoreGraphics"),
        .linkedFramework("IOSurface"),
        .linkedFramework("AppKit"),
      ]),
    .target(
      name: "TerminalApplet",
      dependencies: [
        "DirectoryResolution",
        "AppletKit", "BrowserModel", "ProcessInspection", "SourceAccess", "StatusKit",
        "TerminalCapture", "TerminalSurface", "Theme", "PathNames",
      ]),
    // The capture route that a terminal pane and the REPL share. It maps a session's frame failure
    // into the capture vocabulary. It sits above TerminalSurface and AppletKit, which know nothing
    // of each other, and it names no GhosttyKit type.
    .target(name: "TerminalCapture", dependencies: ["AppletKit", "TerminalSurface"]),
    // Reaching a file for a viewer: the stored path and bookmark, the file a lookup helper checked
    // and opened, and the errors for a missing, protected, or irregular file. It has no AppKit, so
    // the table and map targets share it.
    .target(name: "SourceAccess", dependencies: ["FileWatching", "LookupWire", "PathNames"]),
    // Watching for change on disk, with bursts merged on an injected clock. One file is watched name
    // by name through an injected looking, which the app answers from the lookup helpers, for the map
    // and text viewers. A folder is watched through FSEvents, for the File Explorer.
    .target(name: "FileWatching", dependencies: ["PathNames"]),
    // The hand-advanced clocks and the fed folder streams that watcher tests share.
    .target(
      name: "FileWatchingTestSupport",
      dependencies: ["FileWatching", "LookupServing", "LookupWire"],
      path: "Tests/FileWatchingTestSupport"),
    .target(
      name: "TableData",
      dependencies: ["SourceAccess", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
    .target(
      name: "DataViewerApplet",
      dependencies: [
        "DirectoryResolution", "AppletKit", "SourceAccess", "StatusKit", "TableData", "Theme",
        "PathNames",
      ]),
    // The map's pure model. It has no AppKit and no MapKit, so the region and style rules test
    // without a map view.
    .target(name: "GeoData", dependencies: ["ThemeCore"]),
    // Finding and naming places through Apple Maps, and the search field the launcher and the map
    // share. Every service sits behind a protocol, so tests never reach the network.
    .target(name: "PlaceSearch", dependencies: ["GeoData", "Theme"]),
    .target(
      name: "MapViewerApplet",
      dependencies: [
        "DirectoryResolution",
        "AppletKit", "AtomicFile", "FileWatching", "GeoData", "PlaceSearch", "SourceAccess",
        "StatusKit", "Theme", "PathNames",
      ]),
    // The canvas's pure model: the scene of shapes in layers, who owns it, what each program staged,
    // the bounds, and the geometry. It has no AppKit, so the rules test without a view, and a later
    // export or save can run off the main thread.
    .target(name: "CanvasModel", dependencies: ["ThemeCore"]),
    // The canvas applet. It reads the exec wire's frame size, since a driver's canvas command has a
    // bound of its own derived from it. Its SVG export writes through AtomicFile's file replacement.
    // Its scene files beside the layout save on the layout saver's timing, from LayoutKit, and write
    // through AtomicFile's private writer.
    .target(
      name: "CanvasApplet",
      dependencies: [
        "AppletKit", "AtomicFile", "CanvasModel", "ExecDriver", "LayoutKit", "StatusKit", "Theme",
      ]),
    // The browser's pure rules: which URL schemes load from which source, where a scheme-less
    // address goes, and the description payload. It has no AppKit and no WebKit, so the policy
    // tests without a web view.
    .target(name: "BrowserModel", dependencies: ["AtomicFile", "KeptFile", "ListWire"]),
    // The list converter's wire: the protocol version and bounds, the messages, and the report that
    // says what a conversion left out. The app and the helper share it, and the app converts
    // nothing, so it links this and never the converter. It has no AppKit and no WebKit.
    .target(name: "ListWire", dependencies: ["HelperWire"]),
    // Converts EasyList-style filters to a WebKit content rule list. It reads text and writes
    // bytes. The sandboxed list converter links it, and so does the maintainer tool that makes the
    // starter list. The app does not link it, since the text it reads is untrusted.
    .target(name: "EasyListConversion", dependencies: ["ListWire"]),
    // The helper side of EasyList conversion: it reads the filter text from the app's socket and
    // runs the converter. The shipped helper is the Xcode target ListConverter, and
    // ListConverterHelper is the unsandboxed build that the package's tests start.
    .target(name: "ListConverting", dependencies: ["EasyListConversion", "ListWire"]),
    .executableTarget(name: "ListConverterHelper", dependencies: ["ListConverting"]),
    // The maintainer tool that runs the converter and checks its output the way the browser
    // checks an imported list. It is not a product, and nothing the app links depends on it.
    .executableTarget(
      name: "EasyListTool", dependencies: ["EasyListConversion", "BrowserModel"]),
    // The one module that reaches private WebKit API: the hidden Web Inspector frontend that
    // carries protocol commands for a controller's tab, the direct private methods, the startup
    // probe, and the compatibility record. Every private call here checks its class, selector, and
    // type encoding first, and nothing links a private symbol. scripts/check-private-webkit.sh fails
    // the build when another module names a private selector. The record ships as a resource and
    // is rewritten only by `make test-webkit-smoke`. A digest of this module's sources ships beside
    // it, and `make update-adapter-digest` rewrites it. It has no dependencies.
    .target(
      name: "BrowserInspector",
      resources: [
        .copy("Resources/webkit-compatibility.json"), .copy("Resources/adapter-source-digest.txt"),
      ]),
    .target(
      name: "BrowserApplet",
      dependencies: [
        "AtomicFile", "DirectoryResolution", "AppletKit", "BrowserInspector", "BrowserModel",
        "HelperHost", "ListWire", "Preferences", "ProcessInspection", "SourceAccess",
        "StatusKit", "Theme",
      ],
      // The starter list and the sidecar that names it. Both come from starter-list.pin, through
      // scripts/fetch-starter-list.sh.
      resources: [
        .copy("Resources/starter-list.json"), .copy("Resources/starter-list-meta.json"),
      ]),
    // What every helper's wire shares: frame headers, the framed socket with descriptor passing,
    // big-endian field coding, and zero-filled page buffers. It has no AppKit.
    .target(name: "HelperWire"),
    // What the app shares in supervising any helper: where the executable is, spawning and reaping
    // it, reading its footprint, and the rules that tell a hung helper from a slow one.
    .target(name: "HelperHost", dependencies: ["HelperWire"]),
    // The messages between uniterm and its lookup helper, uniterm's end of the connection, and the
    // mount table both sides read without asking a server. It has no AppKit.
    .target(name: "LookupWire", dependencies: ["HelperWire", "PathNames"]),
    // The one call Swift's Darwin module leaves out: applying a sandbox profile.
    .target(name: "CLookupSandbox"),
    // The helper side of a lookup: the server, the file-system calls, and the read-only profile.
    // The shipped helper is the Xcode target LookupHelper, and the executable target of the same
    // name is the build that the package's tests start. Both run under the profile.
    .target(
      name: "LookupServing", dependencies: ["CLookupSandbox", "FileWatching", "LookupWire"]),
    .executableTarget(name: "LookupHelper", dependencies: ["LookupServing"]),
    // uniterm's side of the lookups: one helper for each drive, when each is started and ended, and
    // what waits for one. It has no AppKit.
    .target(name: "LookupPool", dependencies: ["HelperHost", "LookupWire"]),
    // A stand-in for the app in the pool's tests and checks. It asks what it is told to, says which
    // helpers run, and waits to quit or to be killed.
    .executableTarget(
      name: "LookupPoolHostFixture", dependencies: ["HelperHost", "LookupPool", "LookupWire"],
      path: "Tests/LookupPoolHostFixture"),
    // What a test of routing reads from its own disk, in place of a lookup helper.
    .target(
      name: "RoutingTestSupport", dependencies: ["AppletKit", "FileRouting"],
      path: "Tests/RoutingTestSupport"),
    // Lookup pools for the tests of what asks them.
    .target(
      name: "LookupTestSupport",
      dependencies: ["FileWatching", "HelperHost", "LookupPool", "LookupWire"],
      path: "Tests/LookupTestSupport"),
    .testTarget(
      name: "LookupPoolTests",
      dependencies: [
        "HelperHost", "LookupHelper", "LookupPool", "LookupPoolHostFixture", "LookupTestSupport",
        "LookupWire",
      ]),
    .testTarget(name: "LookupWireTests", dependencies: ["LookupWire", "TableTestSupport"]),
    .testTarget(
      name: "LookupServingTests",
      dependencies: ["HelperHost", "LookupHelper", "LookupServing", "LookupWire"]),
    // What the spawn sites share to have the app's children ended when the app dies: the kinds of
    // child, the registrar protocol a site is handed, and the wire between the app and the guard.
    // It has no AppKit and starts no process.
    .target(name: "ChildGuardWire", dependencies: ["HelperWire"]),
    // The guard helper's logic: the registry, the sweep, and the watch on the app. The shipped
    // helper is the Xcode target ChildGuard, and ChildGuardHelper is the unsigned build that the
    // package's tests start.
    .target(
      name: "ChildGuardRuntime",
      dependencies: ["ChildGuardWire", "HelperWire", "ProcessInspection"]),
    .executableTarget(name: "ChildGuardHelper", dependencies: ["ChildGuardRuntime"]),
    // The app's side of the guard: starts the helper in a session of its own, and keeps it told of
    // every child. Only the app and its tests use it. A spawn site sees only ChildGuardWire.
    .target(
      name: "ChildGuard",
      dependencies: ["ChildGuardWire", "HelperHost", "HelperWire", "ProcessInspection"]),
    // The image helper's decode-only wire format: the protocol version, the named output color
    // spaces, the messages, and the checks on sizes. It has no AppKit and no ImageIO, so the app
    // and the helper share one codec and the fuzzers can reach it alone.
    .target(name: "ImageWire", dependencies: ["HelperWire"]),
    // The helper side of image viewing. It is the only code that calls ImageIO.
    .target(name: "ImageDecoding", dependencies: ["ImageWire"]),
    // A thin main over ImageDecoding, so the supervisor's tests can run a helper without the App
    // Sandbox. The shipped helper is the Xcode target of the same name.
    .executableTarget(name: "ImageDecoderHelper", dependencies: ["ImageDecoding"]),
    // The image viewer's pure rules: folder listing and order, the request scheduler, the
    // budgets, and fit math. It has no AppKit and no ImageIO.
    .target(
      name: "ImageViewerModel",
      dependencies: ["AppletKit", "ImageWire", "SourceAccess", "PathNames"]),
    .target(
      name: "ImageViewerApplet",
      dependencies: [
        "DirectoryResolution",
        "AppletKit", "HelperHost", "ImageViewerModel", "ImageWire", "SourceAccess", "StatusKit",
        "Theme", "PathNames",
      ]),
    // The document helper's decode-only wire format: the protocol version, the messages, the
    // reader kinds, and the checks on a reply. It has no AppKit, so the app and the helper share
    // one codec and the fuzzers can reach it alone.
    .target(name: "DocumentWire", dependencies: ["HelperWire"]),
    // The helper side of RTF and Word. It is the only code that calls the system document readers.
    .target(name: "DocumentDecoding", dependencies: ["DocumentWire"]),
    // A thin main over DocumentDecoding, so the supervisor's tests can run a helper without the
    // App Sandbox. The shipped helper is the Xcode target of the same name.
    .executableTarget(name: "DocumentDecoderHelper", dependencies: ["DocumentDecoding"]),
    // The text viewer's pure rules: the description, the format rule, and the caps.
    .target(name: "TextViewerModel", dependencies: ["AppletKit", "DocumentWire", "PathNames"]),
    .target(
      name: "TextViewerApplet",
      dependencies: [
        "DirectoryResolution",
        "AppletKit", "BrowserApplet", "DocumentWire", "FileWatching", "HelperHost", "LookupWire",
        "SourceAccess", "StatusKit", "TextViewerModel", "Theme",
      ],
      resources: [.copy("Resources/web")]),
    // Embedded Janet, vendored from the release janet.pin names, and the small C shim that is the
    // only code that calls it. Only the script helper targets may depend on it, so Janet never
    // links into the app. scripts/check-janet-isolation.sh enforces that.
    //
    // The vendored source is not edited, so its own deprecation warning is silenced here instead.
    // Unbuilt holds Janet's line editor, vendored from the same release. Its own file is not
    // compiled. uniterm_janet_line.c includes it with `main` renamed away, so the REPL reaches the
    // editor's history without any edit to the vendored source.
    .target(
      name: "CJanet", exclude: ["Unbuilt"],
      cSettings: [.headerSearchPath("."), .unsafeFlags(["-Wno-deprecated-declarations"])]),
    // The wire between the app and a script helper: the protocol version, the host calls a script
    // makes, and their replies. It has no AppKit and no Janet, so the app and the helper share one
    // codec and the fuzzers can reach it alone.
    .target(name: "ScriptWire", dependencies: ["HelperWire", "PathNames"]),
    // A controller package's descriptor, signature, snapshot, and native load check. The app,
    // the signer, and the helper's loader all read packages through it, so they read one meaning
    // from the same bytes. It has no AppKit and no Janet.
    .target(name: "ControllerPackage", dependencies: ["PathNames", "ScriptWire", "SourceAccess"]),
    // Remembered controller approvals: the selectors, the typed scopes and how one covers another,
    // and the private policy file. It has no AppKit, so the app's admission and the fuzzers share
    // one reading of the file.
    .target(
      name: "ControllerTrust",
      dependencies: ["AtomicFile", "ControllerPackage", "KeptFile", "SourceAccess"]),
    // The Questions applet's form: the spec a script sends, its strict reader and caps, the
    // validation of answers, the `pattern` dialect, and the result shapes. It has no AppKit and
    // no Janet, so the app, the helper, and the fuzzers read one meaning from the same bytes.
    .target(name: "QuestionForm", dependencies: ["ControllerPackage", "ScriptWire"]),
    // The helper side of scripting. It owns the one Janet VM of its process, on its main thread.
    .target(
      name: "ScriptRuntime",
      dependencies: ["CJanet", "ControllerPackage", "PathNames", "ScriptWire", "SourceAccess"]),
    // A thin main over ScriptRuntime, so tests can run a helper without the hardened runtime. The
    // shipped command is the Xcode target UnitermCLI.
    .executableTarget(name: "ScriptHelper", dependencies: ["ScriptRuntime"]),
    // The app side of scripting: the listener, the peers, and the dispatch of their calls. It
    // never imports Janet.
    .target(
      name: "ScriptHost",
      dependencies: [
        "ControllerPackage", "ControllerTrust", "FileRouting", "HelperHost", "PaneModel",
        "LookupWire", "Preferences", "ProcessInspection", "QuestionForm", "ScriptWire",
        "SourceAccess",
        "StatusKit", "PathNames",
      ]),
    // The REPL applet. It hosts a terminal session whose child is the REPL helper, and binds the
    // helper's control channel to its pane through the script host. It never imports Janet.
    .target(
      name: "ReplApplet",
      dependencies: [
        "DirectoryResolution",
        "AppletKit", "ProcessInspection", "ScriptHost", "ScriptWire", "StatusKit",
        "TerminalCapture", "TerminalSurface",
        "Theme",
      ]),
    // The Questions applet: the pane that shows the forms programs ask, a tab for each requester.
    // It draws the requester's header itself and holds no script, wire, or Janet code. A host
    // opens a form through its in-process API and hears the outcome through a callback.
    .target(
      name: "QuestionsApplet",
      dependencies: ["AppletKit", "QuestionForm", "StatusKit", "Theme"]),
    // The File Explorer applet: a pane that lists a folder. It reads the folder's real path through
    // SourceAccess, so a program's read scope is checked against it.
    .target(
      name: "FileExplorerApplet",
      dependencies: [
        "AppletKit", "DirectoryResolution", "FileWatching", "LookupPool", "LookupWire",
        "SourceAccess", "StatusKit", "Theme", "PathNames",
      ]),
    .testTarget(
      name: "FileExplorerAppletTests",
      dependencies: [
        "DirectoryTestSupport", "FileExplorerApplet", "AppletKit", "AppletTestSupport",
        "FileWatching", "FileWatchingTestSupport", "LookupHelper", "LookupPool",
        "LookupTestSupport", "LookupWire", "SourceAccess",
      ]),
    .target(
      name: "AppletCatalog",
      dependencies: [
        "AppletKit", "BrowserApplet", "CanvasApplet", "DataViewerApplet", "FileExplorerApplet",
        "ImageViewerApplet", "MapViewerApplet", "QuestionsApplet", "ReplApplet", "TerminalApplet",
        "TextViewerApplet",
      ]),
    .testTarget(name: "StatusKitTests", dependencies: ["StatusKit"]),
    .testTarget(
      name: "FileRoutingTests",
      dependencies: [
        "FileRouting", "AppletKit", "DefaultsTestSupport", "RoutingTestSupport", "SourceAccess",
      ]),
    .testTarget(
      name: "AppletCatalogTests",
      dependencies: [
        "SourceTestSupport",
        "DirectoryTestSupport", "LookupHelper", "LookupPool", "LookupTestSupport", "LookupWire",
        "AppletCatalog", "FileRouting", "AppletKit", "WindowKit", "BrowserApplet", "BrowserModel",
        "Preferences", "BrowserTestSupport", "TerminalApplet", "ReplApplet", "DataViewerApplet",
        "MapViewerApplet", "CanvasApplet", "FileExplorerApplet",
        "ImageViewerApplet", "TextViewerApplet", "QuestionsApplet", "DefaultsTestSupport",
        "TerminalSurface", "Theme", "RoutingTestSupport",
        "SourceAccess", "ControllerPackage", "RepoFiles",
      ]),
    // How a package test reaches a file of the repo. CI reads the paths passed to it, to choose the
    // tests a change to one of those files runs.
    .target(name: "RepoFiles", path: "Tests/RepoFiles"),
    // Ends a test process whose `swift test` is gone, so a hung test cannot outlive a cancelled
    // run. Every test target links into one bundle, so one test target's dependency guards all.
    .target(name: "TestProcessGuard", path: "Tests/TestProcessGuard"),
    // Turns window animations off in the test process, since one that never ends keeps a dispatch
    // thread. It reaches every test target the same way the guard does.
    .target(
      name: "TestWindowAnimations", path: "Tests/TestWindowAnimations",
      linkerSettings: [.linkedFramework("Foundation")]),
    // A defaults suite per test that deletes its preference file too, so test runs stop piling up
    // files in ~/Library/Preferences.
    .target(name: "DefaultsTestSupport", path: "Tests/DefaultsTestSupport"),
    .testTarget(name: "DefaultsTestSupportTests", dependencies: ["DefaultsTestSupport"]),
    // Test support. It builds ZIP archives for the tests of both targets that read workbooks, and
    // holds the seeded generator the table and map fuzzers share.
    .target(name: "TableTestSupport", path: "Tests/TableTestSupport"),
    // The recording host the applet tests share, so each applet's tests read one set of deliveries.
    .target(
      name: "AppletTestSupport",
      dependencies: ["AppletKit", "SourceAccess", "SourceTestSupport", "StatusKit", "WindowKit"],
      path: "Tests/AppletTestSupport"),
    // What tests share to find a viewer's file on this Mac's disk, without a lookup helper process.
    //
    // `SourceLookups.testing` takes a `SystemLookups` by default, and its caller builds that value.
    // So a test target that calls it names LookupServing as well. Without the name, an incremental
    // build kept the caller's old object when `SystemLookups` gained a property, and the tests
    // crashed with signal 11.
    .target(
      name: "SourceTestSupport",
      dependencies: [
        "FileWatching", "FileWatchingTestSupport", "HelperHost", "HelperWire", "LookupPool",
        "LookupServing", "LookupWire", "SourceAccess", "WindowKit",
      ],
      path: "Tests/SourceTestSupport"),
    // Hosted slide, notes, and chart applets with real command and event schemas. The exec wire
    // and shared dispatch are tested against them, and a debug app can register them.
    .target(
      name: "AppletFixtures",
      dependencies: ["AppletKit", "DirectoryResolution", "SourceAccess", "StatusKit", "Theme"],
      path: "Tests/AppletFixtures"),
    // The perl driver the exec tests run, with a mode for each way a driver behaves or misbehaves.
    .target(
      name: "ExecTestSupport", path: "Tests/ExecTestSupport", resources: [.copy("Fixtures")]),
    // The one place tests record the test process as a terminal session root, for the script
    // host's tests and the REPL applet's.
    .target(
      name: "ScriptTestSupport",
      dependencies: [
        "PaneModel", "ProcessInspection", "ScriptHost", "SourceAccess", "SourceTestSupport",
        "WindowKit",
      ],
      path: "Tests/ScriptTestSupport"),
    // The one way a package test signals a process that something other than the test reaps. It
    // signals only the process whose pid and start time the test recorded.
    .target(
      name: "ProcessTestSupport", dependencies: ["HelperHost", "ProcessInspection"],
      path: "Tests/ProcessTestSupport"),
    // The one way a package test starts libghostty and builds a terminal engine, and a reader of
    // the environment a terminal's child saw.
    .target(
      name: "TerminalTestSupport",
      dependencies: [
        "ChildGuardWire", "DirectoryTestSupport", "TerminalSurface", "Theme", "RepoFiles",
      ],
      path: "Tests/TerminalTestSupport"),
    // Reads this test process's own entries back from the unified log. Only the `*LogStoreTests`
    // classes use it, and `make test-package` runs them in a test process of their own.
    .target(name: "LogTestSupport", path: "Tests/LogTestSupport"),
    // A local HTTP server for the browser's tests, so a web view loads real pages from a real
    // socket and no test reaches the network.
    .target(name: "BrowserTestSupport", path: "Tests/BrowserTestSupport"),
    // The controller packages, keys, and descriptors that the app's, the signer's, and the
    // loader's tests share, so all three are held to one reading of the same bytes.
    .target(
      name: "ControllerTestSupport", dependencies: ["ControllerPackage", "ScriptWire"],
      path: "Tests/ControllerTestSupport", resources: [.copy("Fixtures")]),
    // A native controller for the tests: it connects to the app and makes one call. It speaks the
    // wire through ScriptWire, so it links no Janet.
    .executableTarget(
      name: "ControllerNativeFixture", dependencies: ["ScriptWire"],
      path: "Tests/ControllerNativeFixture"),
    // A native entry for the exec driver tests. It runs the program its first argument names, with
    // the rest as that program's arguments, so a verified package's entry can start a scripted
    // driver. It links nothing beyond the system library, which the load check admits.
    .executableTarget(name: "ExecNativeFixture", path: "Tests/ExecNativeFixture"),
    // An interpreter for the script driver tests that re-launches itself into perl, as a Homebrew
    // framework Python does. A test copies it to make a locally built interpreter.
    .executableTarget(name: "ExecInterpreterFixture", path: "Tests/ExecInterpreterFixture"),
    // A stand-in for the app in the child guard's tests. It registers the children a test names
    // through the real client, says when the guard holds them, and waits to be killed.
    .executableTarget(
      name: "ChildGuardHostFixture", dependencies: ["ChildGuard", "ChildGuardWire", "HelperHost"],
      path: "Tests/ChildGuardHostFixture"),
    .testTarget(
      name: "ChildGuardTests",
      dependencies: [
        "ChildGuard", "ChildGuardHelper", "ChildGuardHostFixture", "ChildGuardRuntime",
        "ChildGuardWire", "HelperHost", "HelperWire", "ProcessInspection",
      ]),
    .testTarget(
      name: "ControllerPackageTests",
      dependencies: [
        "ControllerNativeFixture", "ControllerPackage", "ControllerTestSupport", "ScriptWire",
        "SourceAccess", "TableTestSupport",
      ]),
    .testTarget(
      name: "ControllerTrustTests",
      dependencies: [
        "AtomicFile", "ControllerPackage", "ControllerTrust", "ControllerTestSupport", "KeptFile",
        "SourceAccess", "TableTestSupport",
      ]),
    // JavaScriptCore is linked here only. It is the reference the pattern translator is
    // compared against, and the app never loads it.
    .testTarget(
      name: "QuestionFormTests",
      dependencies: [
        "ControllerPackage", "QuestionForm", "ScriptWire", "TableTestSupport", "SourceAccess",
      ],
      linkerSettings: [.linkedFramework("JavaScriptCore")]),
    .testTarget(
      name: "QuestionsAppletTests",
      dependencies: [
        "QuestionsApplet", "QuestionForm", "AppletKit", "StatusKit", "Theme", "AppletTestSupport",
        "SourceAccess", "ControllerPackage",
      ]),
    .testTarget(
      name: "TableDataTests",
      dependencies: [
        "TableData", "TableTestSupport", "BrowserTestSupport", "SourceAccess", "LookupWire",
        "SourceTestSupport", "LookupServing",
      ]),
    .testTarget(
      name: "DataViewerAppletTests",
      dependencies: [
        "SourceTestSupport", "LookupServing",
        "DirectoryTestSupport",
        "DataViewerApplet", "TableData", "AppletKit", "StatusKit", "Theme", "TableTestSupport",
        "AppletTestSupport", "SourceAccess", "LookupWire",
      ]),
    .testTarget(name: "AtomicFileTests", dependencies: ["AtomicFile"]),
    .testTarget(
      name: "SourceAccessTests",
      dependencies: [
        "SourceTestSupport", "LookupServing", "LookupPool", "SourceAccess", "LookupWire",
      ]),
    .testTarget(
      name: "FileWatchingTests", dependencies: ["FileWatching", "FileWatchingTestSupport"]),
    .testTarget(name: "GeoDataTests", dependencies: ["GeoData", "ThemeCore"]),
    .testTarget(name: "PlaceSearchTests", dependencies: ["PlaceSearch", "GeoData", "Theme"]),
    .testTarget(
      name: "MapViewerAppletTests",
      dependencies: [
        "SourceTestSupport", "LookupServing",
        "DirectoryTestSupport", "FileWatchingTestSupport",
        "MapViewerApplet", "AtomicFile", "FileWatching", "GeoData", "AppletKit", "PlaceSearch",
        "SourceAccess", "StatusKit",
        "Theme", "TableTestSupport", "AppletTestSupport", "ExecDriver", "ScriptWire",
        "BrowserTestSupport", "LookupWire",
        "ControllerPackage",
      ]),
    .testTarget(
      name: "CanvasAppletTests",
      dependencies: [
        "CanvasApplet", "CanvasModel", "AppletKit", "AppletTestSupport", "ExecDriver",
        "LayoutKit", "StatusKit", "Theme",
        "SourceAccess", "ControllerPackage",
      ]),
    .testTarget(name: "BrowserModelTests", dependencies: ["BrowserModel", "LogTestSupport"]),
    .testTarget(
      name: "EasyListConversionTests",
      dependencies: ["EasyListConversion", "BrowserModel", "ListWire", "RepoFiles"]),
    .testTarget(name: "ListWireTests", dependencies: ["ListWire", "TableTestSupport"]),
    .testTarget(
      name: "ListConvertingTests",
      dependencies: ["ListConverting", "ListWire", "EasyListConversion"]),
    // Generates image files in code for the image tests, and finds the unsandboxed helper that
    // SwiftPM builds beside the test bundle.
    .target(name: "ImageTestSupport", path: "Tests/ImageTestSupport"),
    .testTarget(name: "ImageWireTests", dependencies: ["ImageWire", "TableTestSupport"]),
    .testTarget(
      name: "ImageDecodingTests",
      dependencies: ["ImageDecoding", "ImageWire", "ImageTestSupport"]),
    .testTarget(
      name: "ImageViewerModelTests",
      dependencies: [
        "SourceTestSupport", "LookupServing",
        "ImageViewerModel", "ImageWire", "SourceAccess", "ImageTestSupport", "AppletKit",
        "LookupWire",
      ]),
    .testTarget(
      name: "ImageViewerAppletTests",
      dependencies: [
        "SourceTestSupport", "LookupServing",
        "DirectoryTestSupport",
        "ImageViewerApplet", "ImageViewerModel", "ImageWire", "ImageDecoding", "ImageDecoderHelper",
        "HelperHost", "AppletKit",
        "StatusKit", "Theme", "SourceAccess", "AppletTestSupport", "ImageTestSupport",
        "ProcessTestSupport",
      ],
      resources: [.copy("Fixtures")]),
    .testTarget(
      name: "BrowserAppletTests",
      dependencies: [
        "BrowserApplet", "BrowserInspector", "BrowserModel", "AppletKit", "AppletFixtures",
        "DirectoryTestSupport", "Preferences", "ProcessInspection", "ProcessTestSupport",
        "StatusKit", "Theme", "HelperHost", "ListWire", "ListConverterHelper", "EasyListConversion",
        "BrowserTestSupport", "AppletTestSupport", "LogTestSupport", "LookupWire", "SourceAccess",
        "RepoFiles",
      ]),
    .testTarget(
      name: "BrowserInspectorTests",
      dependencies: ["BrowserInspector", "BrowserModel", "BrowserTestSupport", "RepoFiles"]),
    // The behavioral drivers that record a passing build in the compatibility record. They run real
    // web views against the private module, so `make test-package` skips them and
    // `make test-webkit-smoke` runs them. Only that run writes the record.
    .testTarget(
      name: "BrowserInspectorSmokeTests", dependencies: ["BrowserInspector", "BrowserTestSupport"]),
    // Generates document files in code for the text viewer's tests, and finds the unsandboxed
    // helper that SwiftPM builds beside the test bundle.
    .target(
      name: "DocumentTestSupport", dependencies: ["TableTestSupport"],
      path: "Tests/DocumentTestSupport"),
    .testTarget(name: "HelperHostTests", dependencies: ["HelperHost", "ProcessTestSupport"]),
    .testTarget(
      name: "DocumentDecodingTests",
      dependencies: ["DocumentDecoding", "DocumentWire", "DocumentTestSupport"]),
    .testTarget(name: "DocumentWireTests", dependencies: ["DocumentWire", "TableTestSupport"]),
    .testTarget(
      name: "TextViewerModelTests", dependencies: ["TextViewerModel", "AppletKit", "SourceAccess"]),
    .testTarget(
      name: "TextViewerAppletTests",
      dependencies: [
        "SourceTestSupport", "LookupServing",
        "DirectoryTestSupport",
        "TextViewerApplet", "TextViewerModel", "DocumentWire", "DocumentDecoderHelper",
        "HelperHost", "SourceAccess", "FileWatching", "FileWatchingTestSupport",
        "BrowserApplet", "AppletKit", "StatusKit", "Theme", "AppletTestSupport",
        "DocumentTestSupport", "TableTestSupport", "BrowserTestSupport", "ProcessTestSupport",
        "LookupWire", "RepoFiles",
      ]),
    .testTarget(name: "ScriptWireTests", dependencies: ["ScriptWire", "TableTestSupport"]),
    // Holds the shim's reply reader against crafted bytes, so it reaches the Janet C target. The
    // canvas targets let a test hold the canvas module's bounds to the canvas's own.
    .testTarget(
      name: "ScriptRuntimeTests",
      dependencies: [
        "ScriptRuntime", "ScriptWire", "CJanet", "ControllerPackage", "ControllerTestSupport",
        "SourceAccess", "AppletKit", "TextViewerModel", "TextViewerApplet", "CanvasApplet",
        "CanvasModel", "RepoFiles",
      ]),
    .testTarget(
      name: "ScriptHostTests",
      dependencies: [
        "ControllerNativeFixture", "ControllerPackage", "ControllerTrust", "ControllerTestSupport",
        "FileRouting", "Preferences", "ProcessInspection", "ProcessTestSupport", "ScriptHost",
        "ScriptWire", "ScriptHelper", "ScriptTestSupport", "SourceAccess", "StatusKit",
        "DefaultsTestSupport", "LogTestSupport", "DocumentWire", "SourceTestSupport", "LookupWire",
        "RepoFiles",
      ],
      resources: [.copy("Fixtures")]),
    .testTarget(
      name: "ReplAppletTests",
      dependencies: [
        "DirectoryTestSupport",
        "ReplApplet", "AppletKit", "ScriptHost", "ScriptWire", "StatusKit", "TerminalSurface",
        "WindowKit", "Preferences", "AppletTestSupport", "ScriptTestSupport", "DefaultsTestSupport",
        "ProcessInspection", "ScriptHelper", "TerminalTestSupport",
        "SourceAccess", "ControllerPackage",
      ]),
    .testTarget(name: "PaneModelTests", dependencies: ["PaneModel"]),
    .testTarget(name: "ProcessInspectionTests", dependencies: ["ProcessInspection"]),
    .testTarget(
      name: "ProcessTestSupportTests",
      dependencies: ["ProcessTestSupport", "ProcessInspection"]),
    .testTarget(
      name: "AppletKitTests",
      dependencies: [
        "DirectoryTestSupport", "AppletKit", "AppletTestSupport", "AppletFixtures", "SourceAccess",
        "SourceTestSupport", "RepoFiles",
      ]),
    .testTarget(
      name: "ExecDriverTests",
      dependencies: [
        "ExecDriver", "AppletKit", "AppletFixtures", "ChildGuardWire", "ControllerPackage",
        "SourceAccess", "StatusKit", "TableTestSupport", "ExecTestSupport", "ProcessInspection",
        "ProcessTestSupport", "SourceTestSupport", "RepoFiles",
      ]),
    .testTarget(
      name: "LayoutKitTests", dependencies: ["LayoutKit", "AppletKit", "PaneModel", "SourceAccess"]),
    .testTarget(
      name: "TerminalAppletTests",
      dependencies: [
        "DirectoryTestSupport",
        "TerminalApplet", "AppletKit", "StatusKit", "TerminalSurface", "Theme", "WindowKit",
        "Preferences", "AppletTestSupport", "ScriptHost", "ScriptWire", "DefaultsTestSupport",
        "SourceAccess",
        "ControllerPackage",
      ]),
    .testTarget(
      name: "SettingsKitTests", dependencies: ["SettingsKit", "Preferences", "DefaultsTestSupport"]),
    .testTarget(name: "ThemeTests", dependencies: ["Theme"]),
    .testTarget(name: "PreferencesTests", dependencies: ["Preferences", "DefaultsTestSupport"]),
    .testTarget(
      name: "TerminalSurfaceTests",
      dependencies: [
        "ChildGuardWire", "DirectoryTestSupport", "FileCallProbe", "TerminalSurface", "Theme",
        "ProcessInspection", "ProcessTestSupport", "TerminalTestSupport", "RepoFiles",
      ]),
    .testTarget(
      name: "WindowKitTests",
      dependencies: [
        "SourceTestSupport", "ImageViewerModel", "HelperHost", "FileWatching", "LookupServing",
        "FileWatchingTestSupport",
        "RoutingTestSupport", "DirectoryTestSupport", "LookupHelper", "LookupPool",
        "LookupTestSupport", "LookupWire",
        "WindowKit", "Theme", "Preferences", "StatusKit", "AppletKit", "PaneModel", "LayoutKit",
        "FileRouting", "GeoData", "PlaceSearch", "ScriptHost", "ScriptWire", "ScriptTestSupport",
        "AppletFixtures", "ExecDriver", "ExecTestSupport", "ScriptHelper", "ControllerPackage",
        "ControllerTrust", "TestProcessGuard", "TestWindowAnimations", "TextViewerApplet",
        "SourceAccess", "AtomicFile",
        "MapViewerApplet", "ImageViewerApplet", "BrowserApplet", "BrowserModel",
        "BrowserTestSupport", "DataViewerApplet",
        // An exec driver's image pane decodes through the unsandboxed helper built beside the tests.
        "ImageTestSupport", "ImageDecoderHelper",
        "QuestionForm",
        "QuestionsApplet", "DefaultsTestSupport", "ProcessTestSupport", "ProcessInspection",
        "AppletTestSupport", "ControllerTestSupport", "ExecNativeFixture", "ExecInterpreterFixture",
        "CanvasApplet", "FileExplorerApplet", "RepoFiles",
      ]),
  ],
  swiftLanguageModes: [.v6],
  cLanguageStandard: .c99
)

// The Swift 6.3.3 optimizer aborts in its CopyPropagation pass on some functions, such as
// StatusQueue.present and HistoryPanelView.tableView(_:viewFor:row:). Which functions trip it is not
// predictable, so the pass is off for every Swift target in an optimized build. Remove this once
// the toolchain no longer crashes. `swift build -c release` is the check.
for target in package.targets where target.type != .binary {
  target.swiftSettings =
    (target.swiftSettings ?? [])
    + [
      .unsafeFlags(
        ["-Xllvm", "-sil-disable-pass=copy-propagation"], .when(configuration: .release))
    ]
}
