import CryptoKit
import Foundation
import ScriptWire
import SourceAccess

/// Why a controller package, its descriptor, its signature, or its snapshot was refused. Each case
/// carries text for the user, which names the file or field at fault.
public enum ControllerPackageError: Error, Equatable, CustomStringConvertible, Sendable {
  /// The descriptor or signature is not the strict format this version reads.
  case malformed(String)

  /// The package on disk does not match what its descriptor lists.
  case contents(String)

  /// The signature file is present and does not verify.
  case signature(String)

  /// A script file's `.sig` is present and does not read or verify.
  case fileSignature(String)

  /// A native entry or library loads code from outside the package and the system.
  case loadBoundary(String)

  /// The file system refused a read or a write.
  case io(String)

  /// A script file's declaration is not one this version reads.
  case declaration(String)

  public var description: String {
    switch self {
    case .malformed(let text): return "controller.json: \(text)"
    case .declaration(let text): return "the file's declaration: \(text)"
    case .contents(let text): return text
    case .signature(let text): return "controller.sig: \(text)"
    case .fileSignature(let text): return "the file's .sig: \(text)"
    case .loadBoundary(let text): return text
    case .io(let text): return text
    }
  }
}

/// What a package runs: a Janet script run by uniterm's own helper, a native executable, or a
/// script that a shared interpreter runs. Only a driver package has an interpreter entry.
public enum ControllerEntryKind: String, Sendable, Equatable {
  case janet
  case native
  case interpreter
}

/// The command line an interpreter entry fixes. The descriptor names the interpreter by command,
/// never by path. The user binds the path, and a descriptor may only suggest one.
public struct InterpreterEntry: Equatable, Sendable {
  /// One bare name, such as `python3`. It holds no `/`.
  public let command: String

  /// An absolute path the launch prompt pre-fills. It is a suggestion, never a binding.
  public let suggestedPath: String?

  /// The flags that come between the interpreter and the script.
  public let flags: [String]

  public static let maxCommandBytes = 64
  public static let maxFlags = 32
  public static let maxFlagBytes = 4096

  public init(command: String, suggestedPath: String?, flags: [String]) {
    self.command = command
    self.suggestedPath = suggestedPath
    self.flags = flags
  }

  /// True when `command` is one bare name of letters, digits, `.`, `_`, `+`, and `-` that starts
  /// with a letter or a digit.
  public static func isCommand(_ command: String) -> Bool {
    guard let first = command.utf8.first, command.utf8.count <= maxCommandBytes else {
      return false
    }

    let isAlphanumeric = { (byte: UInt8) in
      (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
        || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
        || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    return isAlphanumeric(first)
      && command.utf8.allSatisfy {
        isAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_")
          || $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "-")
      }
  }

  /// True when a bound or suggested interpreter path is plain and absolute.
  public static func isPath(_ path: String) -> Bool {
    HostLaunchScope.isPlainAbsolute(path) && path != "/"
  }
}

/// The one job a package serves. A controller is started by `uniterm run` and talks to uniterm
/// over its socket. A driver is started by a pane and talks to one applet over its pipes. A
/// descriptor with no role reads as a controller.
public enum ControllerRole: String, Sendable, Equatable {
  case controller
  case driver
}

/// What a permission grants, apart from its edition: its kind and, for kinds that take one, its
/// scope.
public enum ControllerPermissionKind: Hashable, Sendable {
  /// The controller acts on the panes its run may address, within the pane rules.
  case paneControl

  /// The controller may zoom its remote-controlled panes.
  case paneZoom
  case windowOpen
  case windowPlacement

  /// The controller puts an icon and a drop-down in the menu bar, outside every window. The kind
  /// is the whole scope, so the commands a version declares and the text it shows never widen an
  /// approval. A declaration holds the clickable commands, with no keys. An approval holds the bare
  /// kind, which is `menuBarApproval`.
  case menuBar(ControllerCommandSet)

  /// A Janet sandbox capability, by the name `uniterm run --allow` takes. Only a Janet entry may
  /// declare one.
  case capability(String)

  /// The controller reads the clipboard through the typed request.
  case clipboardRead

  /// The controller replaces the clipboard through the typed request.
  case clipboardWrite

  /// A pane of a group the controller's run owns may start this program as its exec driver once
  /// the user chooses Run.
  case hostLaunch(HostLaunchScope)

  /// An applet may read a path inside these directories on the controller's behalf. The scope is
  /// its own type, never a host launch's directory, and a protected location it contains but does
  /// not name is left out.
  case pathRead(ReadScope)

  /// The controller opens browser tabs and navigates them. That is network access signed in as
  /// the user, whatever the controller's own sandbox allows.
  case browserNavigation

  /// The controller reads the addresses and titles of the browser tabs it opened. An address may
  /// carry a token.
  case browserRead

  /// The controller runs JavaScript in the browser tabs it opened, injects scripts, and answers
  /// their page dialogs. A script can read and change anything the page shows, signed in as the
  /// user.
  case browserScript

  /// The controller sends mouse, key, and scroll input to the browser tabs it opened.
  case browserInput

  /// The controller reads and writes the cookies of the browser tabs it opened, session cookies
  /// and HttpOnly ones included.
  case browserCookies

  /// The controller captures what a pane shows. One power covers every applet.
  case paneCapture

  /// The controller watches the loads that the pages of the browser tabs it opened make.
  case browserNetworkRead

  /// The controller changes how the pages of the browser tabs it opened see their screen.
  case browserEmulation

  /// The controller reads the console messages and uncaught exceptions of the pages of the browser
  /// tabs it opened.
  case browserConsole

  /// The controller holds, changes, mocks, and fails the requests of the pages of the browser tabs
  /// it opened, and turns their cache off.
  case browserNetworkControl

  /// The controller pauses the pages of the browser tabs it opened, evaluates in their paused
  /// frames, profiles them, and reads their matched CSS rules.
  case browserDebug

  /// The controller sends the admitted raw inspector protocol reads to the browser tabs it opened,
  /// and reads the raw events they raise. A command that runs page code or changes the page needs
  /// browser script as well.
  case browserInspectorRaw

  /// The controller shows the user forms and reads their answers. The power has no scope. It opens
  /// no pane of the controller's own and grants no pane control.
  case askUser

  /// A script file takes one input file, which the command reads with the invoker's own access.
  /// Only a script file's declaration holds it. The app replaces it with `inputFolder` before the
  /// run is reviewed, so it never enters a request, a review, or a store.
  case inputFile

  /// The folder of a run's input file, as a canonical path, with the protected locations its sheet
  /// left out. It lets the text viewer show images and PDF pages from the folder, in panes the run
  /// controls. It grants no path read. Only a store or a run's request holds it, and no
  /// declaration may name it.
  case inputFolder(InputFolderScope)

  /// The controller declares commands the user invokes from the palette, and keys that invoke them.
  /// Only a script file's declaration holds the commands. An approval holds the keys alone, since a
  /// command's name and title never widen what the user approved.
  case controllerCommands(ControllerCommandSet)

  /// A driver may declare palette commands and keys at run time. Only a driver package declares it,
  /// and it carries no scope, since the user reviews each declaration when the driver sends it.
  case driverCommands

  /// The form an approval and a grant request hold: the kind alone, with no commands.
  public static let menuBarApproval = ControllerPermissionKind.menuBar(
    ControllerCommandSet(approvedKeys: []))

  /// The kind as the descriptor and the policy file spell it.
  public var name: String {
    switch self {
    case .paneControl: return "pane-control"
    case .paneZoom: return "pane-zoom"
    case .windowOpen: return "window-open"
    case .windowPlacement: return "window-placement"
    case .menuBar: return "menu-bar"
    case .capability: return "capability"
    case .clipboardRead: return "clipboard-read"
    case .clipboardWrite: return "clipboard-write"
    case .hostLaunch: return "host-launch"
    case .pathRead: return "path-read"
    case .browserNavigation: return "browser-navigation"
    case .browserRead: return "browser-read"
    case .browserScript: return "browser-script"
    case .browserInput: return "browser-input"
    case .browserCookies: return "browser-cookies"
    case .paneCapture: return "pane-capture"
    case .browserNetworkRead: return "browser-network-read"
    case .browserEmulation: return "browser-emulation"
    case .browserConsole: return "browser-console"
    case .browserNetworkControl: return "browser-network-control"
    case .browserDebug: return "browser-debug"
    case .browserInspectorRaw: return "browser-inspector-raw"
    case .askUser: return "ask-user"
    case .inputFile: return "input-file"
    case .inputFolder: return "input-folder"
    case .controllerCommands: return "controller-commands"
    case .driverCommands: return "driver-commands"
    }
  }

  /// What tells two permissions of one kind apart: a capability's name or a host launch's
  /// executable. A descriptor lists each kind at most once for each of these, so it lists
  /// path-read once, with every directory in one scope.
  public var scopeName: String {
    switch self {
    case .paneControl, .paneZoom, .windowOpen, .windowPlacement, .menuBar, .clipboardRead,
      .clipboardWrite, .pathRead, .browserNavigation,
      .browserRead, .browserScript, .browserInput, .browserCookies, .paneCapture,
      .browserNetworkRead,
      .browserEmulation, .browserConsole, .browserNetworkControl, .browserDebug,
      .browserInspectorRaw, .askUser, .inputFile, .controllerCommands, .driverCommands:
      return ""
    case .inputFolder(let scope): return scope.folder
    case .capability(let name): return name
    case .hostLaunch(let scope): return scope.executable
    }
  }
}

/// The edition of each permission kind this build knows. An edition is internal: only uniterm
/// reads it. It moves when a kind's meaning grows, so an approval made at an older edition no
/// longer covers the kind and the user is asked again. A descriptor never names one.
///
/// A kind's edition moves in the milestone that adds a part to its meaning, so a review names only
/// what the build grants and an older approval asks again before it covers the new part. Browser
/// read and browser script are at edition 1, since page events and frames joined the first, and
/// running script, answering dialogs, and the events and frames they unlock joined the second.
/// Browser navigation is at edition 1, since user agent, zoom, and print-media emulation joined it.
/// Pane capture is at edition 2, since the capture calls joined it first, and PDF output and find
/// in page joined it next. Browser cookies is at edition 1, since its commands joined it. Browser
/// input is at edition 2, since script run with a user's activation joined it after its first
/// commands. Every other kind is at edition 0. An input file is never stored, since a run that
/// takes one asks for the folder kind. A PDF or a folder joining it moves no edition.
public struct ControllerPermissionEditions: Hashable, Sendable {
  private let table: [String: Int]

  public init(_ table: [String: Int]) {
    self.table = table
  }

  /// Every kind this build knows, with the edition of its current meaning.
  public static let current = ControllerPermissionEditions([
    "pane-control": 0, "pane-zoom": 0, "window-open": 0, "window-placement": 0, "menu-bar": 0,
    "capability": 0,
    "clipboard-read": 0, "clipboard-write": 0,
    "host-launch": 0, "path-read": 0, "browser-navigation": 1, "browser-read": 1,
    "browser-script": 1, "browser-input": 2, "browser-cookies": 1, "pane-capture": 2,
    "browser-network-read": 1, "browser-emulation": 0, "browser-console": 0,
    "browser-network-control": 0, "browser-debug": 0, "browser-inspector-raw": 0, "ask-user": 0,
    "input-file": 0, "input-folder": 0, "controller-commands": 0, "driver-commands": 0,
  ])

  /// The kinds whose review text says this build grants nothing for them. A permission of one of
  /// these holds no command power, so a sheet that says nothing is granted stays true even where
  /// an applet's own table already names the kind. The set is empty now that every kind grants
  /// commands.
  public static let grantingNothing: Set<String> = []

  /// The kind's edition, or nil when this build does not know the kind.
  public func edition(of kind: String) -> Int? { table[kind] }

  public var kinds: Set<String> { Set(table.keys) }
}

/// Where a permission meaning may appear: a controller package's `controller.json`, a script
/// file's declaration, or the trust store.
public enum PermissionPlace: Sendable {
  case package
  case file
  case store

  /// A driver package's `controller.json`.
  case driver

  /// The trust store, in an entry that names a driver package. It holds the powers a driver
  /// declares, and the command declaration that a controller entry never holds.
  case driverStore
}

/// One rule says where each permission meaning may appear, and every reader of permissions asks it.
/// A kind that no place names is not placed anywhere, so a new kind is refused everywhere until its
/// row says otherwise.
public enum ControllerPermissionPlacement {
  /// The powers a driver package may declare. A kind outside this list is refused in a driver
  /// package, since a driver acts for one pane and holds no pane control or host launch.
  static let driverKinds: Set<String> = [
    "clipboard-read", "clipboard-write", "path-read", "pane-capture", "driver-commands",
    "browser-navigation", "browser-read", "browser-script", "browser-input", "browser-cookies",
    "browser-network-read", "browser-emulation", "browser-console", "browser-network-control",
    "browser-debug", "browser-inspector-raw",
  ]

  /// The places a kind may appear in. A kind with no row of its own may appear in a controller
  /// package, a script file, and the store. Only a kind on `driverKinds` may appear in a driver
  /// package.
  public static func places(of kind: String) -> Set<PermissionPlace> {
    var places: Set<PermissionPlace>

    switch kind {
    case "input-file": return [.file]
    case "input-folder": return [.store]
    case "driver-commands": return [.driver, .driverStore]
    case "controller-commands", "pane-zoom", "window-open", "window-placement", "menu-bar":
      places = [.file, .store]
    default: places = [.package, .file, .store]
    }

    if driverKinds.contains(kind) { places.formUnion([.driver, .driverStore]) }

    return places
  }

  /// Why `kind` may not appear in `place`, or nil when it may.
  public static func refusal(of kind: String, in place: PermissionPlace) -> String? {
    guard !places(of: kind).contains(place) else { return nil }

    switch (kind, place) {
    case ("input-file", .package):
      return "a controller package cannot take an input file. Only a script file declares "
        + "input-file"

    case ("input-file", _):
      return "input-file is declared in a script file and never stored. uniterm replaces it with "
        + "the input folder when it reviews the run"

    case ("pane-zoom", .package), ("window-open", .package), ("window-placement", .package):
      return "a controller package cannot declare \(kind). Only a script file declares it"

    case ("menu-bar", .package):
      return "a controller package cannot declare menu-bar. That kind of program cannot use the "
        + "menu bar yet. Only a script file declares it"

    case ("menu-bar", .driver), ("menu-bar", .driverStore):
      return "a driver cannot declare menu-bar. That kind of program cannot use the menu bar yet"

    case ("driver-commands", .store):
      return "only a driver approval holds driver-commands"

    case ("driver-commands", _):
      return "only a driver package declares driver-commands"

    case ("controller-commands", _):
      return "a controller package cannot declare commands. Only a script file declares "
        + "controller-commands"

    case (_, .driver):
      return "a driver package cannot declare \(kind). A driver acts for its own pane, and "
        + "declares clipboard, browser, capture, read, and command powers only"

    case (_, .driverStore):
      return "a driver approval cannot hold \(kind). A driver acts for its own pane, and holds "
        + "clipboard, browser, capture, read, and command powers only"

    default:
      return "\(kind) is not a kind a declaration may name. uniterm sets it from the input file's "
        + "folder when it reviews the run"
    }
  }
}

/// The folder of a run's input file and the protected locations its sheet left out.
public struct InputFolderScope: Hashable, Sendable {
  /// The folder as it was written, links and all. An approval saves this path.
  public let folder: String

  /// Where the folder led when the command read the input file, which is the folder's real path. It
  /// is nil for a folder read from the store, which only says how the folder was written.
  public let canonical: String?

  /// The parts of the written path that were links when the folder was approved, as the written
  /// paths that end in them. Nil when the approval was saved before uniterm recorded them.
  public var approvedLinks: Set<String>?

  /// What a live run holds the folder to. A run with none follows no link.
  public var followed: FolderHold?

  /// Where the folder leads, as far as this value knows.
  public var realFolder: String { canonical ?? folder }

  /// The names of the protected locations inside the folder that its sheet excluded, sorted. A
  /// build treats a name it does not know as opaque, keeps it as it is, and asks again for the
  /// folder.
  public let recorded: [String]

  /// How the folder's own volume compares names. A run's request carries what the volume said,
  /// asked off the main actor. A folder read from the store carries none, and compares exactly,
  /// so a different spelling can only ask again. The store never holds it, and it plays no part in
  /// equality, so two records of one folder stay equal.
  public let comparison: PathComparison

  public init(
    folder: String, recorded: [String], comparison: PathComparison = .exact,
    canonical: String? = nil, approvedLinks: Set<String>? = nil
  ) {
    self.folder = folder
    self.recorded = recorded
    self.comparison = comparison
    self.canonical = canonical
    self.approvedLinks = approvedLinks
  }

  /// The folder with the names `protected` lists inside it, by how it is written and by where it
  /// leads.
  public init(
    folder: String, protected: ProtectedLocations = .current, comparison: PathComparison = .exact,
    canonical: String? = nil
  ) {
    let names = [folder, canonical].compactMap { $0.flatMap(PathComparison.plainComponents(of:)) }

    self.folder = folder
    self.comparison = comparison
    self.canonical = canonical
    recorded = Set(names.flatMap { protected.names(strictlyInside: $0) }).sorted()
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.folder == rhs.folder && lhs.recorded == rhs.recorded && lhs.realFolder == rhs.realFolder
      && lhs.approvedLinks == rhs.approvedLinks && lhs.followed == rhs.followed
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(folder)
    hasher.combine(recorded)
    hasher.combine(realFolder)
    hasher.combine(approvedLinks)
    hasher.combine(followed)
  }

  /// True when every recorded name is on `protected`'s list. A name the build does not know means
  /// the list changed under the folder, so what it would cover may be more than its sheet showed.
  public func isKnown(by protected: ProtectedLocations) -> Bool {
    recorded.allSatisfy(protected.knownNames.contains)
  }

  /// The recorded names `protected` does not list.
  public func unknown(to protected: ProtectedLocations) -> [String] {
    let known = protected.knownNames

    return recorded.filter { !known.contains($0) }
  }
}

/// The folder of a run's input file, as the command sends it and the app holds it.
public enum InputFolder {
  /// The most folders one remembered approval holds.
  public static let maxRemembered = 32

  /// The most recorded names one folder holds. The reader checks the count and each name's form
  /// only, since a name it does not know stays opaque.
  public static let maxRecorded = 64

  /// The most bytes of one recorded name.
  public static let maxNameBytes = 32

  /// True when `name` has the form of a protected location's name.
  public static func isPlainName(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= maxNameBytes
      && name.utf8.allSatisfy {
        ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D
      }
  }

  /// True when a run asking for `wanted` is covered by the approved folder: it lies in the folder
  /// or is the folder, by the rule of the requested folder's own volume, and lies in no protected
  /// location that the approved folder does not lie in or name. Every name the approval recorded
  /// must be on the current list, or the folder asks again. A location the list gained since is
  /// excluded at once, since the subtraction reads the current list.
  public static func isCovered(
    _ wanted: InputFolderScope, by approved: InputFolderScope,
    protected: ProtectedLocations = .current, comparison: PathComparison? = nil
  ) -> Bool {
    guard approved.isKnown(by: protected),
      let target = PathComparison.plainComponents(of: wanted.folder),
      let holder = PathComparison.plainComponents(of: approved.folder)
    else { return false }

    return (comparison ?? wanted.comparison).isInside(target, holder)
      && protected.place(holding: target, strictlyInside: holder) == nil
  }

  /// True when `inner` lies in `outer` as the names go, with no regard to what either leaves out.
  /// A policy's outside-a-tab scope must lie in one of its scopes, and a location the list gained
  /// or lost must not undo that. The names fold whatever the volume says, since a policy read from
  /// the store knows no volume and the check must accept what any writer made. It decides only
  /// whether a policy is well formed. What a run is covered by is decided by `isCovered`.
  public static func lies(_ inner: InputFolderScope, within outer: InputFolderScope) -> Bool {
    guard let target = PathComparison.plainComponents(of: inner.folder),
      let holder = PathComparison.plainComponents(of: outer.folder)
    else { return false }

    return PathComparison.alwaysFolding.isInside(target, holder)
  }

  /// The most bytes of a folder path. It is a script's directory limit.
  public static let maxBytes = ControllerDescriptor.maxPathBytes

  /// Checks that `path` is a plain absolute path: no empty, `.`, or `..` component and no control
  /// character, within the byte limit. The check is lexical, so it reads no disk. The command
  /// sends a canonical path, and the app trusts nothing beyond what this reads.
  public static func validate(_ path: String) throws {
    guard PathComparison.plainComponents(of: path) != nil else {
      throw ControllerPackageError.declaration(
        "the input folder must be an absolute path of at most \(maxBytes) bytes, with no '.', "
          + "'..', or empty component and no control character")
    }
  }

  /// What two spellings of one folder share on its volume. APFS keeps the spelling a name was
  /// created with and compares names without regard to Unicode normalization. A volume formatted
  /// case-insensitive, the default, also compares without regard to case, and a case-sensitive
  /// volume does not. The key follows `comparison`, so a denial covers exactly the folder the user
  /// denied. A key made with no volume to ask is exact.
  public static func comparisonKey(
    _ path: String, using comparison: PathComparison = .exact
  ) -> String {
    guard let names = PathComparison.plainComponents(of: path) else { return path }

    return "/" + names.map { comparison.key($0) }.joined(separator: "/")
  }
}

/// A power a controller declares: a kind, with its scope, at one edition of its meaning.
///
/// A descriptor names a kind alone, and a permission always means what the running uniterm says.
/// The edition is recorded with each approval. An approval covers only the edition it was made
/// at, so a kind whose meaning grew asks the user again.
public struct ControllerPermission: Hashable, Sendable, Comparable {
  public let kind: ControllerPermissionKind
  public let edition: Int

  public init(_ kind: ControllerPermissionKind, edition: Int) {
    self.kind = kind
    self.edition = edition
  }

  /// A permission at the edition this build knows for `kind`.
  public init(_ kind: ControllerPermissionKind) {
    self.init(kind, edition: ControllerPermissionEditions.current.edition(of: kind.name) ?? 0)
  }

  public static let paneControl = ControllerPermission(.paneControl)
  public static let clipboardRead = ControllerPermission(.clipboardRead)
  public static let clipboardWrite = ControllerPermission(.clipboardWrite)
  public static let browserNavigation = ControllerPermission(.browserNavigation)
  public static let browserRead = ControllerPermission(.browserRead)
  public static let browserScript = ControllerPermission(.browserScript)
  public static let browserInput = ControllerPermission(.browserInput)
  public static let browserCookies = ControllerPermission(.browserCookies)
  public static let paneCapture = ControllerPermission(.paneCapture)
  public static let browserNetworkRead = ControllerPermission(.browserNetworkRead)
  public static let browserEmulation = ControllerPermission(.browserEmulation)
  public static let browserConsole = ControllerPermission(.browserConsole)
  public static let browserNetworkControl = ControllerPermission(.browserNetworkControl)
  public static let browserDebug = ControllerPermission(.browserDebug)
  public static let browserInspectorRaw = ControllerPermission(.browserInspectorRaw)
  public static let askUser = ControllerPermission(.askUser)
  public static let paneZoom = ControllerPermission(.paneZoom)
  public static let windowOpen = ControllerPermission(.windowOpen)
  public static let windowPlacement = ControllerPermission(.windowPlacement)
  /// The bare kind, as an approval stores it and a call's power names it.
  public static let menuBar = ControllerPermission(.menuBarApproval)

  /// The kind with the clickable commands a declaration gives it.
  public static func menuBar(_ commands: [DeclaredCommand]) -> ControllerPermission {
    ControllerPermission(.menuBar(ControllerCommandSet(commands: commands)))
  }
  public static let inputFile = ControllerPermission(.inputFile)

  public static func controllerCommands(_ set: ControllerCommandSet) -> ControllerPermission {
    ControllerPermission(.controllerCommands(set))
  }

  public static func capability(_ name: String) -> ControllerPermission {
    ControllerPermission(.capability(name))
  }

  public static func hostLaunch(_ scope: HostLaunchScope) -> ControllerPermission {
    ControllerPermission(.hostLaunch(scope))
  }

  public static func pathRead(_ scope: ReadScope) -> ControllerPermission {
    ControllerPermission(.pathRead(scope))
  }

  public static func inputFolder(
    _ folder: String, protected: ProtectedLocations = .current,
    comparison: PathComparison = .exact, canonical: String? = nil
  ) -> ControllerPermission {
    ControllerPermission(
      .inputFolder(
        InputFolderScope(
          folder: folder, protected: protected, comparison: comparison, canonical: canonical)))
  }

  public static func inputFolder(_ folder: String, recorded: [String]) -> ControllerPermission {
    ControllerPermission(.inputFolder(InputFolderScope(folder: folder, recorded: recorded)))
  }

  /// The kind's name, as the descriptor spells it.
  public var kindName: String { kind.name }

  /// True for a permission a declaration makes and no request or store holds, in an approval of
  /// `artifact`. The input-file mark is one. A driver's command declaration is the other, for every
  /// approval but a driver's, which remembers it.
  public func isDeclarationOnly(in artifact: ControllerArtifact) -> Bool {
    kind == .inputFile || (kind == .driverCommands && artifact != .driver)
  }

  /// True for the folder of a run's input file.
  public var isInputFolder: Bool {
    if case .inputFolder = kind { return true }

    return false
  }

  /// The commands and keys a controller-commands permission holds.
  public var commandSet: ControllerCommandSet? {
    if case .controllerCommands(let set) = kind { return set }

    return nil
  }

  /// The commands a menu-bar permission declares, or nil for a permission of another kind.
  public var menuBarCommands: ControllerCommandSet? {
    if case .menuBar(let set) = kind { return set }

    return nil
  }

  /// True for a menu-bar permission, whatever commands it holds. Two menu-bar permissions with
  /// different commands are different values, and the grant is the same.
  public var isMenuBar: Bool { menuBarCommands != nil }

  /// The capability's name, when this is a capability.
  public var capabilityName: String? {
    if case .capability(let name) = kind { return name }

    return nil
  }

  public static func < (lhs: ControllerPermission, rhs: ControllerPermission) -> Bool {
    (lhs.sortKey, lhs.edition) < (rhs.sortKey, rhs.edition)
  }

  private var sortKey: String {
    switch kind {
    case .paneControl: return "0"
    case .paneZoom: return "0a"
    case .windowOpen: return "0b"
    case .windowPlacement: return "0c"
    case .menuBar(let set): return "0d" + set.commands.map(\.name).joined(separator: ",")
    case .capability(let name): return "1" + name
    case .clipboardRead: return "2"
    case .clipboardWrite: return "3"
    case .hostLaunch(let scope):
      return "4" + scope.executable + "\u{0}" + scope.directory + "\u{0}"
        + scope.environmentKeys.joined(separator: ",")
    case .pathRead(let scope):
      return "5" + scope.directories.joined(separator: "\u{0}")
    case .browserNavigation: return "6"
    case .browserRead: return "7"
    case .browserScript: return "7a"
    case .browserInput: return "7b"
    case .browserCookies: return "7c"
    case .paneCapture: return "7d"
    case .browserNetworkRead: return "7e"
    case .browserEmulation: return "7f"
    case .browserConsole: return "7g"
    case .browserNetworkControl: return "7h"
    case .browserDebug: return "7i"
    case .browserInspectorRaw: return "7j"
    case .askUser: return "8"
    case .inputFile: return "9"
    case .inputFolder(let scope):
      return "9a" + scope.folder + "\u{0}" + scope.recorded.joined(separator: ",")
    case .controllerCommands(let set):
      return "9b" + set.keys.map(\.spelling).sorted().joined(separator: ",") + "\u{0}"
        + set.commands.map(\.name).joined(separator: ",")
    case .driverCommands: return "9c"
    }
  }
}

/// A program a controller may have uniterm start as an exec driver: its absolute executable, the
/// folder it may run in or any folder inside it, and the environment keys it may be given.
/// Arguments and environment values are runtime inputs, so a scope never names them.
public struct HostLaunchScope: Hashable, Sendable {
  public let executable: String
  public let directory: String

  /// Sorted, with no key twice.
  public let environmentKeys: [String]

  /// The parts of the directory's path that were links when it was approved, or nil when the
  /// approval recorded nothing.
  public var approvedLinks: Set<String>?

  /// What a live run holds the directory to.
  public var followed: FolderHold?

  /// The most environment keys one scope names.
  public static let maxEnvironmentKeys = 64

  /// The longest environment key, in bytes.
  public static let maxKeyBytes = 128

  /// Checks every field. A path must be absolute and plain: no empty, `.`, or `..` component, and
  /// no trailing slash, so one folder has one spelling and no path climbs out of another.
  public init(executable: String, directory: String, environmentKeys: [String]) throws {
    guard Self.isPlainAbsolute(executable), executable != "/" else {
      throw ControllerPackageError.malformed(
        "a host launch's executable must be an absolute path with no '.', '..', or empty "
          + "component")
    }

    guard Self.isPlainAbsolute(directory) else {
      throw ControllerPackageError.malformed(
        "a host launch's directory must be an absolute path with no '.', '..', or empty "
          + "component")
    }

    guard environmentKeys.count <= Self.maxEnvironmentKeys,
      Set(environmentKeys).count == environmentKeys.count,
      environmentKeys.allSatisfy(Self.isEnvironmentKey)
    else {
      throw ControllerPackageError.malformed(
        "a host launch's environment must list at most \(Self.maxEnvironmentKeys) distinct keys "
          + "of letters, digits, and '_' that do not start with a digit")
    }

    self.executable = executable
    self.directory = directory
    self.environmentKeys = environmentKeys.sorted()
  }

  /// True when `path` is `directory` or a folder inside it.
  public func allows(directory path: String) -> Bool {
    guard Self.isPlainAbsolute(path) else { return false }

    if path == directory { return true }

    let prefix = directory == "/" ? "/" : directory + "/"

    return path.hasPrefix(prefix)
  }

  static func isPlainAbsolute(_ path: String) -> Bool {
    guard path.hasPrefix("/"), path.utf8.count <= ControllerDescriptor.maxPathBytes else {
      return false
    }

    if path == "/" { return true }

    let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)

    return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
      && !path.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  static func isEnvironmentKey(_ key: String) -> Bool {
    guard let first = key.utf8.first, key.utf8.count <= maxKeyBytes,
      !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first)
    else { return false }

    return key.utf8.allSatisfy {
      (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0)
        || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0)
        || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || $0 == UInt8(ascii: "_")
    }
  }
}

/// A controller's `controller.json`, read strictly from its exact bytes.
///
/// The app, the signer, and the helper's loader all read a descriptor through `parse`, so they
/// cannot disagree about what a file means. The version digest is SHA-256 over those bytes. The
/// descriptor lists the digest of every packaged file, so the version digest covers the code too.
public struct ControllerDescriptor: Equatable, Sendable {
  /// The descriptor format this version reads. It is an external version, so it stays 0 until
  /// uniterm's maintainers declare it version 1. A descriptor names each permission by kind alone.
  /// Any other format is refused.
  public static let format = 0

  /// Every format this version reads.
  public static let formats = 0...format

  /// The descriptor's name inside a package.
  public static let fileName = "controller.json"

  public static let maxBytes = 64 * 1024
  public static let maxFiles = 512
  public static let maxFileBytes = 32 * 1024 * 1024
  public static let maxPackageBytes = 128 * 1024 * 1024
  public static let maxIDBytes = 128
  public static let maxNameBytes = 64
  public static let maxPathBytes = 1024
  public static let maxPathDepth = 16
  public static let maxComponentBytes = 255

  /// Capabilities a controller may not declare, since each one loads native code that the
  /// package does not hold and the app cannot check.
  public static let refusedCapabilities: Set<String> = [
    "ffi", "ffi-define", "ffi-jit", "ffi-use", "modules",
  ]

  /// The stable controller ID, such as `dev.example.slides`.
  public let id: String

  /// The name shown to the user. It proves nothing about who wrote the controller.
  public let name: String

  public let entryKind: ControllerEntryKind

  /// The entry's path inside the package.
  public let entryPath: String

  /// Each packaged file's path and SHA-256 digest, sorted by path.
  public let files: [String: Data]

  public let permissions: Set<ControllerPermission>

  /// The job the package serves. A descriptor that names none is a controller.
  public let role: ControllerRole

  /// The environment variable names a driver package's declaration may supply, sorted. A
  /// declaration that names any other is refused. A controller package lists none.
  public let environmentKeys: [String]

  /// Folder names the package check, the signer, and the copy skip at any depth, sorted. A tool's
  /// own scratch folder, such as Python's `__pycache__`, is one. The names are the author's, so
  /// uniterm infers none.
  public let skipFolders: [String]

  /// True when a driver package declares its read scope as the folder it starts in. The declared
  /// form never reaches a store. A run resolves the folder, and the scope is that absolute path.
  public let readsStartFolder: Bool

  /// The command line an interpreter entry fixes. Nil for a native or Janet entry.
  public let interpreter: InterpreterEntry?

  /// SHA-256 over the descriptor's exact bytes.
  public let versionDigest: Data

  /// The most environment keys and the most skipped names a descriptor lists.
  public static let maxListed = 64

  /// Environment keys the loader reads from the spawn's environment to load code the package does
  /// not hold. A descriptor never lists one, and a declaration never names one.
  public static func isLoaderKey(_ key: String) -> Bool {
    key.hasPrefix("DYLD_")
  }

  /// Reads a descriptor. Every rule is checked before it returns, and the first broken one throws.
  public static func parse(_ bytes: Data) throws -> ControllerDescriptor {
    let document: StrictJSON

    do {
      document = try StrictJSONReader.parse(bytes, maxBytes: maxBytes)
    } catch let error as StrictJSONError {
      throw ControllerPackageError.malformed(error.description)
    }

    let fields = try document.members(
      of: "the descriptor", required: ["format", "id", "name", "entry", "files", "permissions"],
      optional: ["role", "environment", "skip", "read-start-folder"])

    let format = try fields["format"]!.integer("format")

    guard Self.formats.contains(format) else {
      throw ControllerPackageError.malformed(
        "format \(format) is not one this uniterm reads. It reads format \(Self.format) only, so "
          + "rewrite the descriptor for this uniterm or update uniterm.")
    }

    let id = try fields["id"]!.string("id")

    try checkID(id)

    let name = try fields["name"]!.string("name")

    try checkName(name)

    let entry = try readEntry(fields["entry"]!)
    let kind = entry.kind
    let entryPath = entry.path

    try checkPath(entryPath)

    let role = try readRole(fields["role"])
    let skipFolders = try readSkipFolders(fields["skip"])
    let files = try readFiles(
      fields["files"]!, skipping: Set(skipFolders.map(PathComparison.alwaysFolding.key)))

    guard files[entryPath] != nil else {
      throw ControllerPackageError.malformed("the entry \(entryPath) is not among the files")
    }

    let environmentKeys = try readEnvironmentKeys(fields["environment"], role: role)
    var readsStartFolder = false

    if let value = fields["read-start-folder"] {
      guard role == .driver else {
        throw ControllerPackageError.malformed("only a driver package declares read-start-folder")
      }

      guard try value.boolean("read-start-folder") else {
        throw ControllerPackageError.malformed(
          "read-start-folder is true or left out. Leave it out to declare no start folder scope")
      }

      readsStartFolder = true
    }

    if role == .driver, kind == .janet {
      throw ControllerPackageError.malformed(
        "a driver package's entry must be native or an interpreter. A Janet entry is a "
          + "controller's")
    }

    if role == .controller, kind == .interpreter {
      throw ControllerPackageError.malformed(
        "an interpreter entry is a driver's. Name the role driver, or use a native or Janet entry")
    }

    if kind == .janet {
      guard entryPath.hasSuffix(".janet") else {
        throw ControllerPackageError.malformed("a Janet entry must be a .janet file")
      }
    }

    let permissions = try ControllerPermissionReader.read(
      fields["permissions"]!, allowsCapabilities: kind == .janet,
      subject: role == .driver ? .driver : .controller)

    return ControllerDescriptor(
      id: id, name: name, entryKind: kind, entryPath: entryPath, files: files,
      permissions: permissions, role: role, environmentKeys: environmentKeys,
      skipFolders: skipFolders, readsStartFolder: readsStartFolder, interpreter: entry.interpreter,
      versionDigest: Data(SHA256.hash(data: bytes)))
  }

  /// The entry's kind is read first, so a kind this build does not know is refused by its own name
  /// and not by whichever field comes with it.
  private static func readEntry(_ value: StrictJSON) throws -> (
    kind: ControllerEntryKind, path: String, interpreter: InterpreterEntry?
  ) {
    let members = try value.object("entry")

    guard let kindMember = members.first(where: { $0.key == "kind" }) else {
      throw ControllerPackageError.malformed("entry is missing \"kind\"")
    }

    let kindText = try kindMember.value.string("entry kind")

    guard let kind = ControllerEntryKind(rawValue: kindText) else {
      throw ControllerPackageError.malformed(
        "entry kind \"\(kindText)\" is not janet, native, or interpreter")
    }

    guard kind == .interpreter else {
      let fields = try value.members(of: "entry", required: ["kind", "path"])

      return (kind, try fields["path"]!.string("entry path"), nil)
    }

    let fields = try value.members(
      of: "entry", required: ["kind", "path", "command"], optional: ["suggested-path", "flags"])
    let command = try fields["command"]!.string("the interpreter command")

    guard InterpreterEntry.isCommand(command) else {
      throw ControllerPackageError.malformed(
        "the interpreter command must be one bare name of 1 to \(InterpreterEntry.maxCommandBytes) "
          + "bytes of letters, digits, '.', '_', '+', and '-' that starts with a letter or a digit. "
          + "The user binds its path")
    }

    var suggested: String?

    if let text = fields["suggested-path"] {
      let path = try text.string("suggested-path")

      guard InterpreterEntry.isPath(path) else {
        throw ControllerPackageError.malformed("suggested-path must be a plain absolute path")
      }

      suggested = path
    }

    var flags: [String] = []

    if let list = fields["flags"] {
      flags = try list.array("flags").map { try $0.string("an interpreter flag") }

      guard flags.count <= InterpreterEntry.maxFlags,
        flags.allSatisfy({ isFlag($0) })
      else {
        throw ControllerPackageError.malformed(
          "flags must list at most \(InterpreterEntry.maxFlags) flags of at most "
            + "\(InterpreterEntry.maxFlagBytes) bytes with no control character")
      }
    }

    return (
      kind, try fields["path"]!.string("entry path"),
      InterpreterEntry(command: command, suggestedPath: suggested, flags: flags)
    )
  }

  private static func isFlag(_ flag: String) -> Bool {
    flag.utf8.count <= InterpreterEntry.maxFlagBytes
      && !flag.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  private static func readRole(_ value: StrictJSON?) throws -> ControllerRole {
    guard let value else { return .controller }

    let text = try value.string("role")

    guard let role = ControllerRole(rawValue: text) else {
      throw ControllerPackageError.malformed("role \"\(text)\" is not controller or driver")
    }

    return role
  }

  private static func readEnvironmentKeys(_ value: StrictJSON?, role: ControllerRole) throws
    -> [String]
  {
    guard let value else { return [] }

    guard role == .driver else {
      throw ControllerPackageError.malformed(
        "only a driver package lists environment keys. A controller takes none from a declaration")
    }

    let keys = try value.array("environment").map { try $0.string("an environment key") }

    guard keys.count <= maxListed, Set(keys).count == keys.count,
      keys.allSatisfy(HostLaunchScope.isEnvironmentKey)
    else {
      throw ControllerPackageError.malformed(
        "environment must list at most \(maxListed) distinct keys of letters, digits, and '_' that "
          + "do not start with a digit")
    }

    if let loader = keys.first(where: isLoaderKey) {
      throw ControllerPackageError.malformed(
        "environment lists \(loader), which the loader reads to load code the package does not "
          + "hold. A package never lists a DYLD_ key")
    }

    return keys.sorted()
  }

  private static func readSkipFolders(_ value: StrictJSON?) throws -> [String] {
    guard let value else { return [] }

    let names = try value.array("skip").map { try $0.string("a skipped folder name") }

    let comparison = PathComparison.alwaysFolding

    guard names.count <= maxListed, Set(names.map(comparison.key)).count == names.count,
      names.allSatisfy(isSkipName)
    else {
      throw ControllerPackageError.malformed(
        "skip must list at most \(maxListed) folder names that differ by more than case and "
          + "Unicode form. A name is one path component of "
          + "at most \(maxComponentBytes) bytes with no '/', no control character, and not '.' or "
          + "'..'")
    }

    return names.sorted()
  }

  static func isSkipName(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= maxComponentBytes && name != "." && name != ".."
      && !name.contains("/")
      && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  /// The Janet capabilities the descriptor declares.
  public var capabilities: Set<String> {
    Set(permissions.compactMap(\.capabilityName))
  }

  /// The version digest as lowercase hex.
  public var versionHex: String { versionDigest.hex }

  /// True when `id` is a controller ID a descriptor may name.
  public static func isValidID(_ id: String) -> Bool {
    (try? checkID(id)) != nil
  }

  /// True when `name` is a display name a descriptor may give.
  public static func isValidName(_ name: String) -> Bool {
    (try? checkName(name)) != nil
  }

  /// True when a controller may declare the capability `name`.
  public static func isDeclarableCapability(_ name: String) -> Bool {
    ScriptCapabilityNames.grantable.contains(name) && !refusedCapabilities.contains(name)
  }

  static func checkID(_ id: String) throws {
    let bytes = Array(id.utf8)
    let allowed = { (byte: UInt8) in
      (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
        || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
        || byte == UInt8(ascii: "-")
    }
    let labels = id.split(separator: ".", omittingEmptySubsequences: false)

    guard !bytes.isEmpty, bytes.count <= maxIDBytes, labels.count >= 2,
      labels.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy(allowed) })
    else {
      throw ControllerPackageError.malformed(
        "id must be a reverse domain name of lowercase letters, digits, and hyphens, such as "
          + "dev.example.slides, at most \(maxIDBytes) bytes")
    }
  }

  static func checkName(_ name: String) throws {
    let printable = name.unicodeScalars.allSatisfy { scalar in
      !scalar.properties.generalCategory.isControlOrFormat
    }

    guard !name.isEmpty, name.utf8.count <= maxNameBytes, printable,
      name.trimmingCharacters(in: .whitespaces) == name
    else {
      throw ControllerPackageError.malformed(
        "name must be 1 to \(maxNameBytes) bytes of printable text with no edge spaces")
    }
  }

  /// A packaged path is relative and plain: components of ASCII letters, digits, `.`, `_`, and
  /// `-`, each starting with a letter, a digit, or `_`. A leading `_` is allowed because Python
  /// names its own files `__init__.py` and `_internal.py`. A leading `.` or `-` is not, so no path
  /// is a hidden file or reads as an option. Nothing can climb out, name the descriptor, or spell
  /// one file two ways under Unicode normalization.
  static func checkPath(_ path: String) throws {
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    let plain = components.allSatisfy { component in
      guard let first = component.utf8.first, component.utf8.count <= maxComponentBytes else {
        return false
      }

      let isAlphanumeric = { (byte: UInt8) in
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
          || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
          || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
      }

      return (isAlphanumeric(first) || first == UInt8(ascii: "_"))
        && component.utf8.allSatisfy {
          isAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_")
            || $0 == UInt8(ascii: "-")
        }
    }

    guard plain, path.utf8.count <= maxPathBytes, components.count <= maxPathDepth else {
      throw ControllerPackageError.malformed(
        "the path \"\(path.debugDescription.dropFirst().dropLast())\" is not a plain relative path. "
          + "Use components of letters, digits, '.', '_', and '-' that start with a letter, a "
          + "digit, or '_', joined by '/'.")
    }

    let reserved = [fileName, ControllerSignature.fileName].map { $0.lowercased() }

    guard !reserved.contains(path.lowercased()) else {
      throw ControllerPackageError.malformed("\(path) is reserved and cannot be a packaged file")
    }
  }

  private static func readFiles(_ value: StrictJSON, skipping skip: Set<String>) throws -> [String:
    Data]
  {
    let members = try value.object("files")

    guard !members.isEmpty, members.count <= maxFiles else {
      throw ControllerPackageError.malformed("files must list 1 to \(maxFiles) files")
    }

    var files: [String: Data] = [:]

    // The default macOS file system ignores case, so two paths that differ only by case would be
    // one file there.
    var folded: [String: String] = [:]

    for member in members {
      try checkPath(member.key)

      if let folder = member.key.split(separator: "/").dropLast().first(where: {
        skip.contains(PathComparison.alwaysFolding.key(String($0)))
      }) {
        throw ControllerPackageError.malformed(
          "\(member.key) is listed and lies in \(folder), which the descriptor skips")
      }

      let key = member.key.lowercased()

      if let earlier = folded[key] {
        throw ControllerPackageError.malformed(
          "\(earlier) and \(member.key) name the same file on a case-insensitive disk")
      }

      folded[key] = member.key
      files[member.key] = try readDigest(member.value, for: member.key)
    }

    for path in files.keys {
      var prefix = ""

      for component in path.split(separator: "/").dropLast() {
        prefix += prefix.isEmpty ? String(component) : "/" + component

        if let file = folded[prefix.lowercased()] {
          throw ControllerPackageError.malformed(
            "\(file) is a file, so \(path) cannot be inside it")
        }
      }
    }

    return files
  }

  private static func readDigest(_ value: StrictJSON, for path: String) throws -> Data {
    let text = try value.string("the digest of \(path)")
    let prefix = "sha256:"
    let hex = text.dropFirst(prefix.count)

    guard text.hasPrefix(prefix), hex.count == 64,
      hex.utf8.allSatisfy({
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
          || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
      }),
      let digest = Data(hex: String(hex))
    else {
      throw ControllerPackageError.malformed(
        "the digest of \(path) must be sha256: and 64 lowercase hex digits")
    }

    return digest
  }
}

extension Unicode.GeneralCategory {
  var isControlOrFormat: Bool {
    switch self {
    case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse,
      .unassigned:
      return true
    default:
      return false
    }
  }
}

extension Data {
  /// Lowercase hex.
  public var hex: String { map { String(format: "%02x", $0) }.joined() }

  /// Nil unless `hex` is an even number of hex digits.
  public init?(hex: String) {
    let digits = Array(hex.utf8)

    guard digits.count % 2 == 0 else { return nil }

    var bytes: [UInt8] = []

    for index in stride(from: 0, to: digits.count, by: 2) {
      guard let byte = UInt8(String(decoding: digits[index..<index + 2], as: UTF8.self), radix: 16)
      else { return nil }

      bytes.append(byte)
    }

    self.init(bytes)
  }
}
