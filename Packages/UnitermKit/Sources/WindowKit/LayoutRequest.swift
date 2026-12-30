import AppletKit
import BrowserModel
import Foundation
import PaneModel
import PathNames
import Preferences
import ScriptHost
import ScriptWire

/// A layout a controller asks for, read from JSON. A script sends it through
/// `uniterm/request-layout`, and an exec driver in a `layout` message.
///
/// A node is one of three objects. `{"split": "row", "children": [...]}` is a split, with two or
/// more children. `{"pane-id": "p:..."}` is a pane already open in the caller's window, named by
/// the identity an earlier answer or a find gave. A node with the keys `"pane"` or `"window"`,
/// which named a pane by number, is refused by name. `{"open": "fixture-notes"}` is a new pane,
/// with `"control"` of `"disconnected"` or `"remote-controlled"`, an absolute `"directory"`, an
/// `"exec"` declaration of `"argv"`, `"directory"`, and `"environment-keys"`, and for a browser a
/// `"url"` as options. An exec declaration may name a `"package"` folder by its absolute path. Its
/// `"argv"` then holds only the arguments after the package's entry, and may be left out.
/// Any node may take a positive `"weight"`, which is relative to its siblings and defaults to 1.
/// A key outside these is refused, so a misspelled option never goes unnoticed.
///
/// Reading checks the shape, the bounds, the kinds, and that each kind supports the control and
/// driver asked of it. It checks no authority and no directory on disk. The window does both.
struct LayoutRequest: Equatable {
  /// A pane the layout opens, as the request asks for it.
  struct NewPane: Equatable {
    let kind: String
    let choice: AppletChoice
    let access: PaneAccessMode
    let directory: String?
    let exec: ExecDeclaration?

    /// True when the pane loads a page, which needs the controller's browser navigation power.
    var seedsBrowserPage: Bool {
      if case .browserPage = choice { return true }

      return false
    }

    var combination: ControlCombination {
      ControlCombination(access: access, driver: exec == nil ? .none : .exec)
    }
  }

  let plan: PaneLayoutPlan
  let panes: [NewPane]

  /// True when a pane the layout opens loads a page.
  var needsBrowserNavigation: Bool { panes.contains(where: \.seedsBrowserPage) }

  /// What a layout that seeds a page says when the controller lacks the power.
  static let navigationRefusal =
    "a layout that gives a browser pane a url needs the browser-navigation permission, which this "
    + "caller does not hold"

  /// The longest address a layout may seed a browser pane with.
  static let maxURLBytes = 8192

  /// The most leaves one layout may hold. It bounds the applets one request can build.
  static let maxLeaves = 16

  /// The most splits one path through a layout may cross.
  static let maxDepth = 6

  @MainActor
  static func parse(
    _ value: JSONValue, window: UInt64, declarations: [AppletTypeDeclaration],
    identities: PlaceIdentities
  ) throws(ScriptCallError) -> LayoutRequest {
    var reader = Reader(window: window, declarations: declarations, identities: identities)
    let plan = try reader.node(value, depth: 0, at: "the layout")

    return LayoutRequest(plan: plan, panes: reader.panes)
  }

  /// Reads JSON text, as a script sends it.
  @MainActor
  static func parse(
    _ text: String, window: UInt64, declarations: [AppletTypeDeclaration],
    identities: PlaceIdentities
  ) throws(ScriptCallError) -> LayoutRequest {
    let value: JSONValue

    do {
      value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    } catch {
      throw .badArgument("the layout is not a JSON object")
    }

    return try parse(value, window: window, declarations: declarations, identities: identities)
  }

  /// The applet choice for a kind a script names: a built-in one, or a type the window declares
  /// beyond them. Nil for a kind the window does not know.
  static func choice(forKind kind: String, in declarations: [AppletTypeDeclaration])
    -> AppletChoice?
  {
    if let builtIn = WindowScripting.kinds.first(where: { $0.name == kind }) {
      return builtIn.choice
    }

    guard declarations.contains(where: { $0.typeID == kind }) else { return nil }

    return .hosted(typeID: kind)
  }

  @MainActor
  private struct Reader {
    let window: UInt64
    let declarations: [AppletTypeDeclaration]
    let identities: PlaceIdentities
    var panes: [NewPane] = []
    var leaves = 0

    init(
      window: UInt64, declarations: [AppletTypeDeclaration], identities: PlaceIdentities
    ) {
      self.window = window
      self.declarations = declarations
      self.identities = identities
    }

    mutating func node(_ value: JSONValue, depth: Int, at path: String) throws(ScriptCallError)
      -> PaneLayoutPlan
    {
      guard case .object(let fields) = value else {
        throw .badArgument("\(path) is not an object")
      }

      if fields["pane"] != nil || fields["window"] != nil {
        throw .badArgument(
          "\(path) names a pane by number with pane or window, which uniterm retired. Name the "
            + "pane with pane-id, the identity an earlier answer or a find gave")
      }

      let forms = ["split", "pane-id", "open"].filter { fields[$0] != nil }

      guard forms.count == 1, let form = forms.first else {
        throw .badArgument("\(path) must hold exactly one of split, pane-id, or open")
      }

      switch form {
      case "split":
        try only(fields, ["split", "children", "weight"], at: path)
        return try split(fields, depth: depth, at: path)

      case "pane-id":
        try only(fields, ["pane-id", "weight"], at: path)
        try countLeaf(at: path)
        return .existing(try existing(fields, at: path))

      default:
        try only(fields, ["open", "control", "directory", "exec", "url", "weight"], at: path)
        try countLeaf(at: path)
        panes.append(try newPane(fields, at: path))
        return .new(slot: panes.count - 1)
      }
    }

    private mutating func split(_ fields: [String: JSONValue], depth: Int, at path: String)
      throws(ScriptCallError) -> PaneLayoutPlan
    {
      guard depth < LayoutRequest.maxDepth else {
        throw .badArgument("the layout nests more than \(LayoutRequest.maxDepth) splits deep")
      }

      let axis: Axis

      switch fields["split"] {
      case .string("row")?: axis = .row
      case .string("column")?: axis = .column
      default: throw .badArgument("\(path)'s split must be row or column")
      }

      guard case .array(let items)? = fields["children"], items.count >= 2 else {
        throw .badArgument("\(path) must have two or more children")
      }

      var children: [PaneLayoutPlan.Child] = []

      for (index, item) in items.enumerated() {
        let at = "child \(index + 1) of \(path)"
        let plan = try node(item, depth: depth + 1, at: at)

        children.append(PaneLayoutPlan.Child(plan: plan, weight: try weight(of: item, at: at)))
      }

      return .split(axis: axis, children: children)
    }

    private func weight(of value: JSONValue, at path: String) throws(ScriptCallError) -> Double {
      guard case .object(let fields) = value, let raw = fields["weight"] else { return 1 }

      guard case .number(let weight) = raw, weight.isFinite, weight > 0, weight <= 1_000 else {
        throw .badArgument("\(path)'s weight must be a number above 0 and at most 1000")
      }

      return weight
    }

    private mutating func countLeaf(at path: String) throws(ScriptCallError) {
      leaves += 1

      guard leaves <= LayoutRequest.maxLeaves else {
        throw .badArgument("the layout holds more than \(LayoutRequest.maxLeaves) panes")
      }
    }

    /// A pane the caller names by identity. A pane of another window is out of reach, and answers as
    /// one that is not open, the same as an identity that names nothing.
    private func existing(_ fields: [String: JSONValue], at path: String) throws(ScriptCallError)
      -> NodeID
    {
      guard case .string(let text)? = fields["pane-id"], text.utf8.count <= 64 else {
        throw .badArgument("\(path)'s pane-id must be a pane identity")
      }

      guard case .pane(let named, let pane)? = identities.place(of: text), named == window else {
        throw WindowScripting.noSuchPlace
      }

      return pane
    }

    private func newPane(_ fields: [String: JSONValue], at path: String) throws(ScriptCallError)
      -> NewPane
    {
      guard case .string(let kind)? = fields["open"], !kind.isEmpty,
        kind.utf8.count <= ScriptProtocol.maxKindBytes
      else { throw .badArgument("\(path)'s open must name an applet kind") }

      guard var choice = LayoutRequest.choice(forKind: kind, in: declarations) else {
        throw .badArgument("\(path) opens \(kind), which this window does not know")
      }

      if let value = fields["url"] {
        guard choice == .browser else {
          throw .badArgument("\(path)'s url is for a browser pane only")
        }

        choice = .browserPage(try seed(value, at: path))
      }

      let access: PaneAccessMode

      switch fields["control"] {
      case nil, .string("disconnected")?: access = .disconnected
      case .string("remote-controlled")?: access = .remoteControlled
      default: throw .badArgument("\(path)'s control must be disconnected or remote-controlled")
      }

      var directory: String?

      if let value = fields["directory"] {
        guard case .string(let text) = value, PathNames.isAbsolute(text), !text.utf8.contains(0),
          text.utf8.count <= ScriptProtocol.maxDirectoryBytes
        else { throw .badArgument("\(path)'s directory must be an absolute path") }

        guard !choice.isBrowser else { throw .badArgument("a browser has no directory") }

        directory = text
      }

      let exec = try fields["exec"].map { value throws(ScriptCallError) in
        try declaration(value, at: path)
      }

      let pane = NewPane(
        kind: kind, choice: choice, access: access, directory: directory, exec: exec)

      guard
        AppletTypeDeclaration.supportedControl(forType: kind, in: declarations).contains(
          pane.combination)
      else {
        throw .refused("a \(kind) pane does not support \(pane.combination) control")
      }

      return pane
    }

    /// A browser pane's first page, as the user's typed address. Search text searches, and an app
    /// address asks. The text rides on as typed, and the pane resolves it. What the typed-address
    /// path would refuse is refused here, before any pane is made.
    private func seed(_ value: JSONValue, at path: String) throws(ScriptCallError) -> String {
      guard case .string(let text) = value, text.utf8.count <= LayoutRequest.maxURLBytes else {
        throw .badArgument(
          "\(path)'s url must be text of at most \(LayoutRequest.maxURLBytes) bytes")
      }

      switch AddressPolicy.resolve(text) {
      case .load, .handoff:
        return text

      case .refused(let refusal):
        throw .badArgument("\(path)'s url: \(refusal.message(for: text))")

      case .empty:
        throw .badArgument("\(path)'s url is empty")

      case .search(let query):
        // The engine is the user's setting at the time the pane starts. The text must search
        // under every engine, so no setting can turn an accepted seed into a refusal.
        guard SearchEngine.allCases.allSatisfy({ $0.searchURL(for: query) != nil }) else {
          throw .badArgument("\(path)'s url: \(SchemeRefusal.notAnAddress.message(for: text))")
        }

        return text
      }
    }

    private func declaration(_ value: JSONValue, at path: String) throws(ScriptCallError)
      -> ExecDeclaration
    {
      guard case .object(let fields) = value else {
        throw .badArgument("\(path)'s exec is not an object")
      }

      if let named = ExecDeclaration.interpreterFieldNames.first(where: { fields[$0] != nil }) {
        throw .badArgument(
          "\(path)'s exec names \(named). A package's interpreter is the user's choice at launch, "
            + "and a layout request never names one")
      }

      try only(fields, ["argv", "directory", "environment-keys", "package"], at: "\(path)'s exec")

      var package: String?

      if let value = fields["package"] {
        guard case .string(let text) = value else {
          throw .badArgument("\(path)'s exec package must be a string")
        }

        package = text
      }

      let argv: [JSONValue]

      switch fields["argv"] {
      case .array(let list)?: argv = list
      case nil where package != nil: argv = []
      default: throw .badArgument("\(path)'s exec has no argv")
      }

      let arguments = argv.compactMap { if case .string(let text) = $0 { text } else { nil } }
      var directory: String?
      var keys: [String] = []

      guard arguments.count == argv.count else {
        throw .badArgument("\(path)'s argv must hold strings")
      }

      if let value = fields["directory"] {
        guard case .string(let text) = value else {
          throw .badArgument("\(path)'s exec directory must be a string")
        }

        directory = text
      }

      if let value = fields["environment-keys"] {
        guard case .array(let names) = value else {
          throw .badArgument("\(path)'s environment-keys must be a list")
        }

        keys = names.compactMap { if case .string(let text) = $0 { text } else { nil } }

        guard keys.count == names.count else {
          throw .badArgument("\(path)'s environment-keys must hold strings")
        }
      }

      do {
        if let package {
          return try ExecDeclaration(
            package: package, arguments: arguments, directory: directory, environmentKeys: keys)
        }

        return try ExecDeclaration(
          arguments: arguments, directory: directory, environmentKeys: keys)
      } catch {
        throw .badArgument("\(path)'s exec cannot run: \(error)")
      }
    }

    private func only(_ fields: [String: JSONValue], _ allowed: Set<String>, at path: String)
      throws(ScriptCallError)
    {
      if let unknown = fields.keys.sorted().first(where: { !allowed.contains($0) }) {
        let names = allowed.sorted().joined(separator: ", ")

        throw .badArgument(
          "\(path) has the unknown key \(unknown.prefix(32)). Its keys are \(names)")
      }
    }
  }
}
