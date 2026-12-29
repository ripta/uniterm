import ControllerPackage
import Foundation
import SourceAccess

/// What a remembered approval names: one exact verified version of a controller, or a signing
/// key together with a controller ID, across every version that key signs. A script file and a
/// driver package have selectors of their own. A selector matches only runs of its own kind, so
/// an approval of one never covers another, whatever ID and key they share.
public enum ControllerSelector: Hashable, Sendable {
  /// The descriptor's SHA-256 as lowercase hex. It covers the packaged code too.
  case version(controllerID: String, version: String)

  /// The SHA-256 of the signing public key as lowercase hex.
  case identity(controllerID: String, keyFingerprint: String)

  /// The SHA-256 of a whole script file as lowercase hex. A file needs no ID to be trusted by its
  /// version.
  case fileVersion(version: String)

  /// The SHA-256 of the signing public key as lowercase hex, with the ID the file declares.
  case fileIdentity(fileID: String, keyFingerprint: String)

  /// The descriptor's SHA-256 of a driver package, as lowercase hex.
  case driverVersion(driverID: String, version: String)

  /// The SHA-256 of a driver package's signing public key as lowercase hex, with its ID.
  case driverIdentity(driverID: String, keyFingerprint: String)

  /// A package's ID, or a signed file's declared ID. An unsigned file has none, so a file version
  /// names the empty string.
  public var controllerID: String {
    switch self {
    case .version(let id, _), .identity(let id, _), .fileIdentity(let id, _),
      .driverVersion(let id, _), .driverIdentity(let id, _):
      return id
    case .fileVersion: return ""
    }
  }

  public var artifact: ControllerArtifact {
    switch self {
    case .version, .identity: return .package
    case .fileVersion, .fileIdentity: return .file
    case .driverVersion, .driverIdentity: return .driver
    }
  }

  /// True when a verified run of `identity` is one this selector names. A selector never matches
  /// on a name, a path, or a digest a peer claims: the identity comes from the app's own reading
  /// of the snapshot.
  public func matches(_ identity: ControllerIdentity) -> Bool {
    guard identity.artifact == artifact else { return false }

    switch self {
    case .version(let id, let version), .driverVersion(let id, let version):
      return identity.controllerID == id && identity.version == version

    case .identity(let id, let fingerprint), .fileIdentity(let id, let fingerprint),
      .driverIdentity(let id, let fingerprint):
      return identity.controllerID == id && identity.keyFingerprint == fingerprint

    case .fileVersion(let version):
      return identity.version == version
    }
  }

  /// The selector's kind as the policy file spells it.
  public var kindName: String {
    switch self {
    case .version, .fileVersion, .driverVersion: return "version"
    case .identity, .fileIdentity, .driverIdentity: return "identity"
    }
  }

  /// The version digest or the key fingerprint.
  public var value: String {
    switch self {
    case .version(_, let version), .fileVersion(let version), .driverVersion(_, let version):
      return version
    case .identity(_, let fingerprint), .fileIdentity(_, let fingerprint),
      .driverIdentity(_, let fingerprint):
      return fingerprint
    }
  }
}

/// One remembered approval: a selector, and the typed permissions approved for runs it names.
///
/// It holds no connection, process, pane, or window, so it can never restore a live binding. A run
/// it covers still needs its own admission, and gets its pane scope from that run alone.
public struct ControllerPolicy: Hashable, Sendable {
  public let selector: ControllerSelector

  /// The display name the controller gave when the user approved it. It proves nothing.
  public let name: String

  /// The approved ceiling. Arguments and environment values are never part of it.
  public let scopes: Set<ControllerPermission>

  /// When the user approved it, as ISO 8601 text.
  public let approved: String

  /// What a version approval is a version of: a package's ID, a script's declared ID, or else the
  /// script's absolute path. It finds the older versions to offer to replace when the user trusts
  /// a new one. It takes no part in whether the approval covers a run. An identity approval has
  /// none.
  public let versionOf: String?

  /// The scopes that also cover a run started outside any uniterm tab. A run of a version this
  /// approval names that starts in a tab is covered by `scopes`. One that starts outside a tab is
  /// covered only by these, so the user's trust of a tab run never widens to an external run
  /// unless a sheet said so. Every one is also in `scopes`. Empty for an approval made on a tab
  /// run's sheet.
  public let externalScopes: Set<ControllerPermission>

  public init(
    selector: ControllerSelector, name: String, scopes: Set<ControllerPermission>,
    approved: String, versionOf: String? = nil, externalScopes: Set<ControllerPermission> = []
  ) {
    // The input-file mark is a declaration's, and never a request or a stored power. Only a
    // driver's approval keeps the command declaration. A command's name and title are data. An
    // approval keeps the keys alone.
    let artifact = selector.artifact
    let scopes = Set(
      scopes.filter { !$0.isDeclarationOnly(in: artifact) }.map(\.approvedForm))
    let externalScopes = Set(
      externalScopes.filter { !$0.isDeclarationOnly(in: artifact) }.map(\.approvedForm))

    self.selector = selector
    self.name = name
    self.scopes = scopes
    self.externalScopes = externalScopes.filter { PermissionContainment.isWithin($0, scopes) }
    self.approved = approved
    self.versionOf = versionOf.flatMap {
      selector.kindName == "version" && Self.isPlainVersionOf($0) ? $0 : nil
    }
  }

  /// Whether text can be stored as what an approval is a version of. The reader refuses any other,
  /// so the constructor drops it, and what is written is always what the reader reads. A path can
  /// hold a control character, and a version entry with no `versionOf` still reads and covers.
  public static func isPlainVersionOf(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.count <= ControllerPolicyFile.maxVersionOfBytes
      && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  /// The permissions of `requested` this policy does not cover for a run started in a tab. Empty
  /// means covered.
  public func uncovered(
    _ requested: Set<ControllerPermission>, protected: ProtectedLocations = .current
  ) -> [ControllerPermission] {
    PermissionContainment.uncovered(requested, by: scopes, protected: protected)
  }

  /// True when some scope covers runs started outside a tab.
  public var coversExternal: Bool { !externalScopes.isEmpty }

  /// The permissions of `requested` this policy does not cover for a run started outside a tab.
  public func uncoveredExternal(
    _ requested: Set<ControllerPermission>, protected: ProtectedLocations = .current
  ) -> [ControllerPermission] {
    PermissionContainment.uncovered(requested, by: externalScopes, protected: protected)
  }

  /// The input folders the policy holds.
  public var inputFolders: [InputFolderScope] {
    scopes.compactMap { permission in
      guard case .inputFolder(let scope) = permission.kind else { return nil }

      return scope
    }
  }
}

/// The semantic comparison of a request with an approval. A request is covered when each of its
/// permissions is the same as, or narrower than, one approved permission at the same edition. A
/// broader scope, another power, or an approval made at another edition is never covered, so a
/// kind whose meaning grew asks the user again.
public enum PermissionContainment {
  public static func uncovered(
    _ requested: Set<ControllerPermission>, by approved: Set<ControllerPermission>,
    protected: ProtectedLocations = .current
  ) -> [ControllerPermission] {
    let reads = readScopes(in: approved)

    return requested.filter { wanted in
      if case .pathRead(let scope) = wanted.kind {
        return !isCovered(scope, edition: wanted.edition, by: reads)
      }

      return !approved.contains { wanted.isCovered(by: $0, protected: protected) }
    }.sorted()
  }

  /// True when `permission`, one of a policy's outside-a-tab scopes, lies within `scopes`. A
  /// folder lies within a scope folder by its names alone. Neither a name the build does not
  /// know nor a location the list gained takes that away, so a policy a build wrote reads back
  /// whole. A run's coverage still applies both.
  public static func isWithin(
    _ permission: ControllerPermission, _ scopes: Set<ControllerPermission>
  ) -> Bool {
    guard case .inputFolder(let inner) = permission.kind else {
      return uncovered([permission], by: scopes).isEmpty
    }

    return scopes.contains { held in
      guard case .inputFolder(let outer) = held.kind else { return false }

      return held.edition == permission.edition && InputFolder.lies(inner, within: outer)
    }
  }

  /// The path-reading scopes of a set, each with the edition it was approved at.
  private static func readScopes(in permissions: Set<ControllerPermission>) -> [(
    scope: ReadScope, edition: Int
  )] {
    permissions.compactMap { permission in
      guard case .pathRead(let scope) = permission.kind else { return nil }

      return (scope, permission.edition)
    }
  }

  /// A read scope is covered by the union of the approved scopes at its edition, so two approvals
  /// that together hold a request cover it.
  private static func isCovered(
    _ scope: ReadScope, edition: Int, by approved: [(scope: ReadScope, edition: Int)]
  ) -> Bool {
    let usable = approved.filter { $0.edition == edition }

    guard let first = usable.first else { return false }

    let union = usable.dropFirst().reduce(first.scope) { $0.union($1.scope) }

    return scope.isCovered(by: union)
  }

  /// The union of an existing approval and a newly approved request, with nothing the new request
  /// already covers listed twice. A folder that covers folders already held replaces them, except
  /// one that records a name this build does not know, which stays as it is.
  ///
  /// What was recorded of how a folder was reached survives the union, and the newer record wins. A
  /// folder that records a link is listed even when another one holds it as written, since only its
  /// own record follows it.
  ///
  /// `unreached` says, by folder, where the lookup behind `added` stopped. What `existing` records at
  /// a part that was never reached is kept.
  public static func merged(
    _ existing: Set<ControllerPermission>, with added: Set<ControllerPermission>,
    protected: ProtectedLocations = .current, unreached: [String: String] = [:]
  ) -> Set<ControllerPermission> {
    var result = existing

    let added = added.sorted().map {
      $0.keepingLinks(in: existing, unreached: unreached, protected: protected)
    }

    for permission in added {
      // A folder's record is taken even when the request adds no scope.
      if case .pathRead(let scope) = permission.kind {
        mergeReads(scope, edition: permission.edition, into: &result, protected: protected)

        continue
      }

      if case .hostLaunch(let scope) = permission.kind {
        mergeLaunch(scope, edition: permission.edition, into: &result, protected: protected)

        continue
      }

      if case .inputFolder(let scope) = permission.kind {
        mergeInputFolder(scope, edition: permission.edition, into: &result, protected: protected)

        continue
      }

      if result.contains(where: { permission.isCovered(by: $0, protected: protected) }) { continue }

      // Two approvals of keys add up to one, as two read scopes do, so the list never holds the
      // kind twice and a policy does not grow with each signed version that adds a key. The sum
      // stops at the bound the reader takes. Past it the newly approved keys replace the held ones,
      // since a stored set the reader refuses would cost the whole entry.
      if case .controllerCommands(let set) = permission.kind {
        var keys = set.keys
        var held: [ControllerPermission] = []

        for existing in result {
          guard case .controllerCommands(let heldSet) = existing.kind,
            existing.edition == permission.edition
          else { continue }

          keys.formUnion(heldSet.keys)
          held.append(existing)
        }

        if keys.count > ControllerCommandSet.maxKeys { keys = set.keys }

        for existing in held { result.remove(existing) }

        result.insert(
          ControllerPermission(
            .controllerCommands(ControllerCommandSet(approvedKeys: keys)),
            edition: permission.edition))

        continue
      }

      result.insert(permission)
    }

    return result
  }

  /// Two read scopes of one edition add up to one, so the list never holds the power twice.
  private static func mergeReads(
    _ scope: ReadScope, edition: Int, into result: inout Set<ControllerPermission>,
    protected: ProtectedLocations
  ) {
    guard
      let held = result.first(where: {
        if case .pathRead = $0.kind { return $0.edition == edition }

        return false
      }), case .pathRead(let heldScope) = held.kind
    else {
      result.insert(ControllerPermission(.pathRead(scope), edition: edition))

      return
    }

    let added = scope.directories.filter { directory in
      if heldScope.directories.contains(directory) { return true }

      guard let one = try? ReadScope(approved: [directory]) else { return true }

      let holders = heldScope.directories.filter { holder in
        (try? ReadScope(approved: [holder])).map { one.isCovered(by: $0, protected: protected) }
          ?? false
      }

      guard !holders.isEmpty else { return true }

      // A folder a recorded one holds needs no line of its own, unless it records a link.
      return scope.approvedLinks[directory]?.isEmpty == false
        || scope.approvedLinks[directory] != nil
          && !holders.contains { heldScope.approvedLinks[$0] != nil }
    }

    guard !added.isEmpty, let adding = try? ReadScope(approved: added) else { return }

    result.remove(held)
    result.insert(
      ControllerPermission(
        .pathRead(heldScope.union(adding.approved(links: scope.approvedLinks))), edition: edition))
  }

  /// A folder approved again takes the newer record. A folder that covers folders already held
  /// replaces them, except one that records a link, since only its own record follows it, and one
  /// that records a name this build does not know.
  private static func mergeInputFolder(
    _ scope: InputFolderScope, edition: Int, into result: inout Set<ControllerPermission>,
    protected: ProtectedLocations
  ) {
    let permission = ControllerPermission(.inputFolder(scope), edition: edition)

    for held in result {
      guard case .inputFolder(let other) = held.kind, held.edition == edition,
        other.isKnown(by: protected)
      else { continue }

      let isSame = other.folder == scope.folder
      let isNarrower =
        other.approvedLinks?.isEmpty != false
        && InputFolder.isCovered(
          other, by: scope, protected: protected, comparison: scope.comparison)

      // A newer approval that recorded nothing takes no record away.
      if isSame, other.approvedLinks != nil, scope.approvedLinks == nil { return }

      if isSame || isNarrower, scope.approvedLinks != nil || other.approvedLinks == nil {
        result.remove(held)
      }
    }

    // A folder with no link needs no line of its own under one that recorded its links.
    let isHeld =
      scope.approvedLinks?.isEmpty != false
      && result.contains { held in
        guard case .inputFolder(let other) = held.kind,
          scope.approvedLinks == nil || other.approvedLinks != nil
        else { return false }

        return permission.isCovered(by: held, protected: protected)
      }

    if !isHeld { result.insert(permission) }
  }

  private static func mergeLaunch(
    _ scope: HostLaunchScope, edition: Int, into result: inout Set<ControllerPermission>,
    protected: ProtectedLocations
  ) {
    // One folder has one record, so every launch held in it takes the newer one.
    if let links = scope.approvedLinks {
      for held in result {
        guard case .hostLaunch(var other) = held.kind, held.edition == edition,
          other.directory == scope.directory
        else { continue }

        other.approvedLinks = links
        result.remove(held)
        result.insert(ControllerPermission(.hostLaunch(other), edition: edition))
      }
    }

    let permission = ControllerPermission(.hostLaunch(scope), edition: edition)
    let isHeld = result.contains { held in
      guard case .hostLaunch(let other) = held.kind,
        permission.isCovered(by: held, protected: protected)
      else { return false }

      guard let links = scope.approvedLinks, other.directory != scope.directory else { return true }

      return links.isEmpty && other.approvedLinks != nil
    }

    if !isHeld { result.insert(permission) }
  }
}

extension ControllerPermission {
  /// The permission as an approval keeps it. A command's name and title are data, so a
  /// controller-commands permission keeps its keys alone, and a menu-bar permission keeps the bare
  /// kind.
  public var approvedForm: ControllerPermission {
    switch kind {
    case .inputFolder(let scope):
      // Where the folder led, and what a run holds it to, belong to the run.
      return ControllerPermission(
        .inputFolder(
          InputFolderScope(
            folder: scope.folder, recorded: scope.recorded, approvedLinks: scope.approvedLinks)),
        edition: edition)

    case .controllerCommands(let set):
      return ControllerPermission(.controllerCommands(set.approvedForm), edition: edition)

    case .menuBar:
      return ControllerPermission(.menuBarApproval, edition: edition)

    default:
      return self
    }
  }

  /// True when this permission asks for no more than `approved` allows.
  ///
  /// The kinds and the editions must match, so an approval made at an older edition never covers
  /// a kind whose meaning has grown. A host launch is narrower when it
  /// names the same executable, a directory inside the approved one, and no environment key
  /// beyond the approved keys. A path-reading scope is narrower when its effective scope, with the
  /// protected locations removed, lies inside the approved one. Every other scope must be the same.
  public func isCovered(
    by approved: ControllerPermission, protected: ProtectedLocations = .current
  ) -> Bool {
    guard kind.name == approved.kind.name, edition == approved.edition else { return false }

    switch (kind, approved.kind) {
    case (.hostLaunch(let wanted), .hostLaunch(let scope)):
      return wanted.executable == scope.executable
        && scope.allows(directory: wanted.directory)
        && Set(wanted.environmentKeys).isSubset(of: Set(scope.environmentKeys))

    case (.pathRead(let wanted), .pathRead(let scope)):
      return wanted.isCovered(by: scope, protected: protected)

    case (.inputFolder(let wanted), .inputFolder(let scope)):
      return InputFolder.isCovered(wanted, by: scope, protected: protected)

    case (.controllerCommands(let wanted), .controllerCommands(let held)):
      return wanted.isCovered(by: held)

    case (.menuBar, .menuBar):
      return true

    default:
      return kind == approved.kind
    }
  }

  /// How a review and the Controllers & Permissions window name the permission.
  public var displayText: String {
    let text: String

    switch kind {
    case .paneControl:
      text = "Control panes it may address"

    case .paneZoom:
      text = "Hide your other panes in the windows it controls"

    case .windowOpen:
      text = "Open one window of its own, holding only panes it opens"

    case .windowPlacement:
      text = "Move your window, which holds your own panes, to another display"

    case .menuBar:
      text = "Show an icon and a drop-down in the menu bar, over every app"

    case .capability(let name):
      text = "Janet capability \(name)"

    case .clipboardRead:
      text = "Read the clipboard"

    case .clipboardWrite:
      text = "Replace the clipboard"

    case .hostLaunch(let scope):
      let keys =
        scope.environmentKeys.isEmpty ? "none" : scope.environmentKeys.joined(separator: ", ")

      text =
        "Start \(scope.executable) as a driver, with any arguments, in \(scope.directory) or a "
        + "folder inside it, with environment keys \(keys) and any values"

    case .browserNavigation:
      text =
        "Open and navigate browser tabs, with network access signed in as you, whatever its "
        + "sandbox allows, and change those tabs' user agent, zoom, and print-media rendering"

    case .browserRead:
      text = "Read the addresses and titles of the browser tabs it opened"

    case .browserScript:
      text =
        "Run JavaScript in the browser tabs it opened, answer their dialogs, and read and change "
        + "anything their pages show, signed in as you. It also sees each dialog's message in the "
        + "page events, and the frames a page embeds, with their origins, in the page events and "
        + "the frame list, even with no browser read"

    case .browserInput:
      text =
        "Send mouse clicks, scrolling, and key presses to the browser tabs it opened, as if you "
        + "made them, which lets a page open pop-ups, write the clipboard, enter fullscreen, and "
        + "play sound. A click counts as yours for downloads and for links to other apps. With "
        + "browser script it can also run script that the page treats as started by your own "
        + "click or key press"

    case .browserCookies:
      text =
        "Read and write the cookies of the sites its browser tabs have loaded, session cookies and "
        + "HttpOnly ones included"

    case .paneCapture:
      text =
        "Take an image of what a pane or tab it controls shows, including the tab it runs in with "
        + "the output of earlier commands, and a file of yours only where it may read that file. "
        + "Also write a browser tab it opened as a PDF, and find text in it"

    case .browserNetworkRead:
      text =
        "Watch every request the pages of the browser tabs it opened make, with each address, "
        + "method, type, result, and the request and response headers, cookies and authorization "
        + "included, and read the body of each response, up to 2 MiB, or 8 MiB for a binary "
        + "response to a fetch. An address, a header, or a "
        + "body may carry a token, and Inspect Element appears in those tabs' menus while it "
        + "watches"

    case .browserEmulation:
      text =
        "Change the device scale of the browser tabs it opened, which changes how their pages draw"

    case .browserConsole:
      text =
        "Read the console messages and uncaught errors of the pages of the browser tabs it opened, "
        + "and of the dedicated workers those pages start. A log line can carry a token or personal "
        + "data"

    case .browserNetworkControl:
      text =
        "Hold, change, answer with a made-up response, or fail the requests of the pages of the "
        + "browser tabs it opened, signed in as you, and turn those pages' cache off"

    case .browserDebug:
      text =
        "Pause the pages of the browser tabs it opened for up to 30 seconds at a time, read their "
        + "call stacks, run code in a paused frame, which needs browser script as well, profile "
        + "them for up to 5 seconds, and read the CSS rules that match an element. Code run in a "
        + "frame and CSS rules can reveal tokens or personal data. What that code started in the "
        + "page is cut when the run ends. Inspect Element appears in those tabs' menus while it "
        + "debugs"

    case .browserInspectorRaw:
      text =
        "Read the DOM, style sheets, and own-origin storage of the browser tabs it opened, and the "
        + "events those pages raise, including console messages and network events with headers. "
        + "With browser script as well, run page code in them as you, which can write storage and "
        + "cookies, send requests, and navigate, and edit their pages. Results can reveal tokens "
        + "or personal data, and Inspect Element appears in those tabs' menus while it runs"

    case .askUser:
      text = "Ask you questions in a Questions pane and read your answers"

    case .inputFile:
      text = "Take one input file, which uniterm reads for you"

    case .inputFolder(let scope):
      text =
        "Let the text viewer show images and PDF pages from \(scope.folder) or a folder inside "
        + "it, in panes it controls"

    case .driverCommands:
      text = "Declare commands you run from the command palette, and read when you run one"

    case .controllerCommands(let set):
      let keys = set.keys.map { ":" + $0.spelling }.sorted()

      text =
        "Declare commands you run from the command palette, and read when you run one. It may "
        + "also take "
        + (keys.isEmpty
          ? "no keys"
          : "these keys while a pane it controls has focus: "
            + keys.joined(separator: ", "))

    case .pathRead(let scope):
      text =
        "Make applets read files and folders inside \(scope.directories.joined(separator: ", "))"
        + ", leaving out the protected locations it contains"
    }

    return text
  }
}
