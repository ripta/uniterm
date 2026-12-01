import AppKit
import AppletKit

/// What a controller's input commands may ask for, and the events they turn into.
///
/// Input reaches a page as AppKit events handed straight to the tab's web view, so WebKit sees the
/// same trusted input a click or a key press of the user makes, with user activation. Nothing here
/// posts an event to the application. A key press never travels the window's key route, so it
/// cannot reach a window key or the app menu.
///
/// Every call is bounded. A click, a scroll, and a key press are a handful of events, and a run of
/// typed text is at most `maximumText` characters, two events each.
enum TrustedInput {
  /// The most characters one type-text call sends.
  static let maximumText = 512

  /// The largest scroll distance on one axis, in points.
  static let maximumScroll = 10_000.0

  /// The most clicks in one click call. Three is a triple click.
  static let maximumClicks = 3

  /// The modifiers a key press may carry. Command is named so a refusal can say why. A command key
  /// is a window or menu key, which no program's input reaches.
  static let modifierNames = ["shift", "alt", "control", "command"]

  /// The key codes that stand for no key on a US keyboard, used for a character with no key.
  static let unmappedKeyCode: UInt16 = 0xFFFF

  struct Refusal: Error {
    let message: String
  }

  /// One key's press and release, as the event fields describe it.
  struct Stroke: Equatable {
    let characters: String
    let unmodified: String
    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags
  }

  // MARK: Modifiers

  static func modifiers(named names: [String]) throws -> NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []

    for name in names {
      switch name {
      case "shift": flags.insert(.shift)
      case "alt": flags.insert(.option)
      case "control": flags.insert(.control)

      case "command":
        throw Refusal(
          message:
            "a command key is a window or menu key, and no program's input reaches one. Leave "
            + "command out")

      default:
        throw Refusal(message: "\(name) is not a modifier. Use shift, alt, or control")
      }
    }

    return flags
  }

  // MARK: Keys

  /// The named keys, with the character a key event carries for each.
  private static let namedKeys: [String: (code: UInt16, character: UInt32)] = [
    "enter": (36, 0x0D), "tab": (48, 0x09), "escape": (53, 0x1B), "backspace": (51, 0x7F),
    "delete": (117, 0xF728), "left": (123, 0xF702), "right": (124, 0xF703), "down": (125, 0xF701),
    "up": (126, 0xF700), "home": (115, 0xF729), "end": (119, 0xF72B), "page-up": (116, 0xF72C),
    "page-down": (121, 0xF72D), "space": (49, 0x20),
  ]

  /// The names a key argument accepts besides a single character.
  static var keyNames: [String] { namedKeys.keys.sorted() }

  /// The US layout's keys, as unshifted and shifted characters with the key's code.
  private static let layout: [(plain: Character, shifted: Character, code: UInt16)] = [
    ("a", "A", 0), ("s", "S", 1), ("d", "D", 2), ("f", "F", 3), ("h", "H", 4), ("g", "G", 5),
    ("z", "Z", 6), ("x", "X", 7), ("c", "C", 8), ("v", "V", 9), ("b", "B", 11), ("q", "Q", 12),
    ("w", "W", 13), ("e", "E", 14), ("r", "R", 15), ("y", "Y", 16), ("t", "T", 17),
    ("1", "!", 18), ("2", "@", 19), ("3", "#", 20), ("4", "$", 21), ("6", "^", 22),
    ("5", "%", 23), ("=", "+", 24), ("9", "(", 25), ("7", "&", 26), ("-", "_", 27),
    ("8", "*", 28), ("0", ")", 29), ("]", "}", 30), ("o", "O", 31), ("u", "U", 32),
    ("[", "{", 33), ("i", "I", 34), ("p", "P", 35), ("l", "L", 37), ("j", "J", 38),
    ("'", "\"", 39), ("k", "K", 40), (";", ":", 41), ("\\", "|", 42), (",", "<", 43),
    ("/", "?", 44), ("n", "N", 45), ("m", "M", 46), (".", ">", 47), ("`", "~", 50),
  ]

  private static let plainKeys: [Character: UInt16] = Dictionary(
    uniqueKeysWithValues: layout.map { ($0.plain, $0.code) })
  private static let shiftedKeys: [Character: (plain: Character, code: UInt16)] =
    Dictionary(uniqueKeysWithValues: layout.map { ($0.shifted, ($0.plain, $0.code)) })

  private static let shiftedCharacter: [Character: String] = Dictionary(
    uniqueKeysWithValues: layout.map { ($0.plain, String($0.shifted)) })

  /// The stroke for a key press: a named key, or one character.
  static func stroke(key: String, modifiers: NSEvent.ModifierFlags) throws -> Stroke {
    if let named = namedKeys[key] {
      let character = String(Character(UnicodeScalar(named.character)!))

      return Stroke(
        characters: character, unmodified: character, keyCode: named.code, modifiers: modifiers)
    }

    guard key.count == 1, let character = key.first else {
      throw Refusal(
        message:
          "the key must be one character or one of \(keyNames.joined(separator: ", ")), not "
          + "\(key.isEmpty ? "an empty key" : "\"\(key)\"")")
    }

    return try stroke(character: character, modifiers: modifiers)
  }

  /// The stroke that types one character, with shift added for a shifted one.
  static func stroke(character: Character, modifiers: NSEvent.ModifierFlags) throws -> Stroke {
    if let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1,
      scalar.value < 0x20 || scalar.value == 0x7F
    {
      throw Refusal(message: "a control character is not text. Name the key instead")
    }

    if let code = plainKeys[character] {
      let text = String(character)

      // A key pressed with shift carries the shifted character, as a keyboard's does.
      let typed = modifiers.contains(.shift) ? (shiftedCharacter[character] ?? text) : text

      return Stroke(characters: typed, unmodified: text, keyCode: code, modifiers: modifiers)
    }

    if let shifted = shiftedKeys[character] {
      return Stroke(
        characters: String(character), unmodified: String(shifted.plain), keyCode: shifted.code,
        modifiers: modifiers.union(.shift))
    }

    let text = String(character)

    return Stroke(
      characters: text, unmodified: text, keyCode: unmappedKeyCode, modifiers: modifiers)
  }

  /// The strokes that type a text. A newline is the Return key and a tab is the Tab key.
  static func strokes(typing text: String) throws -> [Stroke] {
    guard !text.isEmpty else { throw Refusal(message: "the text is empty") }

    guard text.count <= maximumText else {
      throw Refusal(message: "the text is longer than \(maximumText) characters")
    }

    var strokes: [Stroke] = []

    for character in text {
      switch character {
      case "\n", "\r\n": strokes.append(try stroke(key: "enter", modifiers: []))
      case "\t": strokes.append(try stroke(key: "tab", modifiers: []))
      default: strokes.append(try stroke(character: character, modifiers: []))
      }
    }

    return strokes
  }

  // MARK: Events

  /// The events of one key press.
  @MainActor
  static func events(for stroke: Stroke, windowNumber: Int) -> [NSEvent] {
    var built: [NSEvent] = []

    for type in [NSEvent.EventType.keyDown, .keyUp] {
      if let event = NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: stroke.modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
        characters: stroke.characters, charactersIgnoringModifiers: stroke.unmodified,
        isARepeat: false, keyCode: stroke.keyCode)
      {
        built.append(event)
      }
    }

    return built
  }

  /// The events of a click: the pointer moving onto the point, then each press and release with a
  /// rising click count, as the system sends them.
  @MainActor
  static func clickEvents(at location: NSPoint, count: Int, windowNumber: Int) -> [NSEvent] {
    var built: [NSEvent] = []

    func add(_ type: NSEvent.EventType, _ number: Int, _ pressure: Float) {
      if let event = NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
        eventNumber: number, clickCount: type == .mouseMoved ? 0 : number, pressure: pressure)
      {
        built.append(event)
      }
    }

    add(.mouseMoved, 0, 0)

    for number in 1...count {
      add(.leftMouseDown, number, 1)
      add(.leftMouseUp, number, 0)
    }

    return built
  }

  /// The CoreGraphics field that holds a scroll event's phase, which the headers leave unnamed.
  private static let scrollPhaseField = CGEventField(rawValue: 99)!

  /// The events of one scroll: a continuous change of pixel deltas, and the end of the gesture. A
  /// web view drops a pixel scroll that carries no phase, and a gesture left open would hold the
  /// next one.
  ///
  /// AppKit has no initializer for a wheel event, so these come from CoreGraphics. An event built
  /// that way belongs to no window, so AppKit reads its location as a screen point and flips it
  /// against the main screen. The caller passes the point of the view's window that the wheel is
  /// over, and this places the event so that AppKit hands the web view that same point. Positive
  /// deltas scroll down and right, the other way from the system's wheel, so the event carries
  /// them negated.
  @MainActor
  static func scrollEvents(atWindowPoint point: NSPoint, dx: Double, dy: Double) -> [NSEvent]? {
    guard let screen = NSScreen.screens.first else { return nil }

    func event(phase: Int64, dx: Int32, dy: Int32) -> NSEvent? {
      guard
        let cgEvent = CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx,
          wheel3: 0)
      else { return nil }

      cgEvent.location = NSPoint(x: point.x, y: screen.frame.height - point.y)
      cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      cgEvent.setIntegerValueField(scrollPhaseField, value: phase)

      return NSEvent(cgEvent: cgEvent)
    }

    guard let change = event(phase: 2, dx: Int32(-dx.rounded()), dy: Int32(-dy.rounded())),
      let end = event(phase: 4, dx: 0, dy: 0)
    else { return nil }

    return [change, end]
  }
}
