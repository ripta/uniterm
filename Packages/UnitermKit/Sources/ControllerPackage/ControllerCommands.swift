import Foundation

/// One command a controller declares: its name, the title the palette shows, and the keys bound to
/// it. The name and the keys are data the controller reads back. The title is the controller's own
/// text, which uniterm neutralizes and bounds wherever it shows it.
public struct DeclaredCommand: Hashable, Sendable {
  public let name: String
  public let title: String
  public let keys: [ControllerKey]

  public init(name: String, title: String, keys: [ControllerKey] = []) {
    self.name = name
    self.title = title
    self.keys = keys
  }
}

/// The commands a controller declares, or the keys an approval covers.
///
/// A declaration holds commands. An approval holds only the keys, since a command and its title are
/// data that never widen what the user approved. The approval's set has no commands.
public struct ControllerCommandSet: Hashable, Sendable {
  public let commands: [DeclaredCommand]

  /// Every key the commands bind, or every key an approval covers.
  public let keys: Set<ControllerKey>

  /// A declaration's commands. The reader checks them, and this takes them as they are.
  public init(commands: [DeclaredCommand]) {
    self.commands = commands
    keys = Set(commands.flatMap(\.keys))
  }

  /// What an approval stores: the keys alone.
  public init(approvedKeys: Set<ControllerKey>) {
    commands = []
    keys = approvedKeys
  }

  /// The set an approval of this declaration stores.
  public var approvedForm: ControllerCommandSet { ControllerCommandSet(approvedKeys: keys) }

  /// True when `self` asks for no key that `approved` does not hold.
  public func isCovered(by approved: ControllerCommandSet) -> Bool {
    keys.isSubset(of: approved.keys)
  }

  // MARK: Bounds

  /// The most commands one declaration holds.
  public static let maxCommands = 32

  /// The most keys one command binds. A command that takes the digit row binds ten.
  public static let maxKeysPerCommand = 10

  /// The most keys one declaration binds in all, which is also the most an approval holds.
  public static let maxKeys = 64

  /// The most bytes of a command's name and of its title.
  public static let maxNameBytes = 64
  public static let maxTitleBytes = 80

  /// True for a plain command name: a lowercase letter or digit first, then lowercase letters,
  /// digits, hyphens, and underscores.
  static func isPlainName(_ name: String) -> Bool {
    guard !name.isEmpty, name.utf8.count <= maxNameBytes else { return false }

    return name.utf8.enumerated().allSatisfy { index, byte in
      let lower = byte >= 0x61 && byte <= 0x7A
      let digit = byte >= 0x30 && byte <= 0x39

      return lower || digit || (index > 0 && (byte == 0x2D || byte == 0x5F))
    }
  }

  /// True for a title the palette may show: not empty after trimming, within the byte bound, and
  /// holding no control character. Wider cleaning happens where the title shows.
  static func isPlainTitle(_ title: String) -> Bool {
    guard title.utf8.count <= maxTitleBytes,
      !title.trimmingCharacters(in: .whitespaces).isEmpty
    else { return false }

    return !title.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  /// How a refusal words a name and a key. A Janet declaration spells them as keywords, with a
  /// colon. An exec driver writes them as plain strings.
  public struct Wording: Sendable {
    let subject: String
    let nameKind: String
    public let sigil: String

    public static let janet = Wording(
      subject: "controller-commands", nameKind: "a keyword", sigil: ":")

    public static let exec = Wording(subject: "a declaration", nameKind: "a string", sigil: "")

    /// The commands under `:menu-bar`, spelled as a Janet declaration spells them.
    public static let menuBar = Wording(subject: "menu-bar", nameKind: "a keyword", sigil: ":")
  }

  /// Checks a declaration's commands as a whole. The first broken rule throws `malformed`.
  public static func check(_ commands: [DeclaredCommand], wording: Wording = .janet) throws {
    let sigil = wording.sigil

    guard !commands.isEmpty else {
      throw ControllerPackageError.malformed("\(wording.subject) needs at least one command")
    }

    guard commands.count <= maxCommands else {
      throw ControllerPackageError.malformed(
        "\(wording.subject) declares \(commands.count) commands, and the most it takes is "
          + "\(maxCommands)")
    }

    var names = Set<String>()
    var keys = Set<ControllerKey>()

    for command in commands {
      guard isPlainName(command.name) else {
        throw ControllerPackageError.malformed(
          "a command's name is \(wording.nameKind) of at most \(maxNameBytes) bytes: lowercase "
            + "letters, digits, hyphens, and underscores, starting with a letter or a digit. It is "
            + "\(shown(command.name))")
      }

      guard names.insert(command.name).inserted else {
        throw ControllerPackageError.malformed(
          "the command \(sigil)\(command.name) is declared twice")
      }

      guard isPlainTitle(command.title) else {
        throw ControllerPackageError.malformed(
          "the title of \(sigil)\(command.name) is a string of at most \(maxTitleBytes) bytes "
            + "with no control character, and it is not empty")
      }

      guard command.keys.count <= maxKeysPerCommand else {
        throw ControllerPackageError.malformed(
          "the command \(sigil)\(command.name) binds \(command.keys.count) keys, and the most one "
            + "command takes is \(maxKeysPerCommand)")
      }

      for key in command.keys {
        guard keys.insert(key).inserted else {
          throw ControllerPackageError.malformed(
            "the key \(sigil)\(key.spelling) is bound twice. Two spellings of one key are one key")
        }
      }
    }

    guard keys.count <= maxKeys else {
      throw ControllerPackageError.malformed(
        "\(wording.subject) binds \(keys.count) keys, and the most it takes is \(maxKeys)")
    }
  }

  private static func shown(_ text: String) -> String {
    "\u{201C}" + String(text.prefix(40)) + "\u{201D}"
  }

  // MARK: Reading

  /// Reads the `commands` field of a declaration: a list of structs with a name, a title, and
  /// optionally keys.
  ///
  /// `allowsKeys` is false for the menu bar, whose commands the user picks from a drop-down and no
  /// key invokes.
  static func read(
    _ value: StrictJSON, allowsKeys: Bool = true, wording: Wording = .janet
  ) throws -> ControllerCommandSet {
    var commands: [DeclaredCommand] = []

    for element in try value.array("the commands") {
      let fields = try element.members(
        of: "a command", required: ["name", "title"], optional: allowsKeys ? ["keys"] : [])
      let name = try fields["name"]!.string("a command's name")
      let title = try fields["title"]!.string("a command's title")
      var keys: [ControllerKey] = []

      if let listed = fields["keys"] {
        for spelled in try listed.array("a command's keys") {
          let spelling = try spelled.string("a key")

          do {
            keys.append(try ControllerKey(spelling: spelling))
          } catch {
            throw ControllerPackageError.malformed("\(error)")
          }
        }
      }

      commands.append(DeclaredCommand(name: name, title: title, keys: keys))
    }

    try check(commands, wording: wording)

    return ControllerCommandSet(commands: commands)
  }

  /// Reads the stored form of an approval: the canonical spellings of its keys.
  public static func readApproved(_ spellings: [String]) throws -> ControllerCommandSet {
    var keys = Set<ControllerKey>()

    for spelling in spellings {
      let key: ControllerKey

      do {
        key = try ControllerKey(spelling: spelling)
      } catch {
        throw ControllerPackageError.malformed("\(error)")
      }

      guard key.spelling == spelling, keys.insert(key).inserted else {
        throw ControllerPackageError.malformed(
          "an approved key is stored once, in its canonical spelling")
      }
    }

    guard keys.count <= maxKeys else {
      throw ControllerPackageError.malformed("an approval holds at most \(maxKeys) keys")
    }

    return ControllerCommandSet(approvedKeys: keys)
  }
}

/// The permission kinds that let a controller declare commands, and what each one declares.
///
/// The power to read the command events and the set of names `each-command` accepts both come from
/// here, so a second kind that declares commands joins both by joining this list. Each kind also
/// names the place its commands show. Only the palette's commands reach the palette and the keys.
public struct CommandDeclarers: Sendable {
  /// Where a kind's commands show.
  public enum Place: Sendable {
    /// The command palette, and the keys that invoke commands.
    case palette

    /// The drop-down of the controller's menu bar icon.
    case menuBar
  }

  /// What one kind declares, or nil for a permission of another kind.
  public typealias Declaration = @Sendable (ControllerPermission) -> [DeclaredCommand]?

  private let declarations: [(place: Place, declare: Declaration)]

  public init(_ declarations: [Declaration]) {
    self.declarations = declarations.map { (.palette, $0) }
  }

  private init(places declarations: [(place: Place, declare: Declaration)]) {
    self.declarations = declarations
  }

  /// The same list with one more kind that declares commands. This is the seam a new declaring kind
  /// joins through.
  public func adding(
    place: Place = .palette, _ declaration: @escaping Declaration
  ) -> CommandDeclarers {
    CommandDeclarers(places: declarations + [(place, declaration)])
  }

  /// The kinds this build knows: the main kind, whose commands show in the palette, and the menu
  /// bar's, whose commands show in the drop-down.
  public static let current = CommandDeclarers(places: [
    (
      .palette,
      { permission in
        guard case .controllerCommands(let set) = permission.kind else { return nil }

        return set.commands
      }
    ),
    (
      .menuBar,
      { permission in permission.menuBarCommands?.commands }
    ),
  ])

  /// True when any permission declares commands.
  public func holdsPower<S: Sequence>(_ permissions: S) -> Bool
  where S.Element == ControllerPermission {
    permissions.contains { permission in declarations.contains { $0.declare(permission) != nil } }
  }

  /// The commands the permissions declare for one place, in a stable order.
  public func declaredCommands<S: Sequence>(_ permissions: S, in place: Place) -> [DeclaredCommand]
  where S.Element == ControllerPermission {
    var commands: [DeclaredCommand] = []

    for permission in permissions.sorted() {
      for declaration in declarations where declaration.place == place {
        if let declared = declaration.declare(permission) { commands += declared }
      }
    }

    return commands
  }

  /// The commands the permissions declare for every place, in a stable order.
  public func declaredCommands<S: Sequence>(_ permissions: S) -> [DeclaredCommand]
  where S.Element == ControllerPermission {
    var commands: [DeclaredCommand] = []

    for permission in permissions.sorted() {
      for declaration in declarations {
        if let declared = declaration.declare(permission) { commands += declared }
      }
    }

    return commands
  }
}

extension Sequence where Element == ControllerPermission {
  /// True when the sequence holds `power`. A menu-bar power is held whatever commands the held
  /// permission carries, since the grant is the kind alone.
  public func holdsGrant(_ power: ControllerPermission) -> Bool {
    contains { $0 == power || ($0.isMenuBar && power.isMenuBar && $0.edition == power.edition) }
  }
}
