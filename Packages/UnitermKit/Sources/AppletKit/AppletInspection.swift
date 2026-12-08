import Foundation

/// One labeled run of values an applet publishes about itself, for the Pane Inspector.
///
/// Sections are plain values. They are `Sendable`, so Copy can encode them off the main thread, and
/// `Equatable`, so a poll that reads an equal section draws nothing.
///
/// The heading and every label are `StaticString`. The panel draws them in cells no program text
/// reaches, and the type keeps a title, a path, or any other program-set text out of them. Program
/// text goes in a value.
///
/// Publish scalars, counts, and bounded values. Never publish a collection whose size uniterm does
/// not bound, such as a folder listing or every pin of a map. Publish raw stored values, such as a
/// start time as the integer the applet holds, and not a value derived from the clock, so an
/// unchanged applet reads equal on the next poll. Sort anything that comes from a set or a
/// dictionary.
public struct AppletInspectionSection: Sendable, Equatable {
  /// Stable across reads and unique among the applet's sections of one level.
  public let id: String

  public let heading: String
  public let fields: [AppletInspectionField]

  public init(id: StaticString, heading: StaticString, fields: [AppletInspectionField]) {
    self.id = "\(id)"
    self.heading = "\(heading)"
    self.fields = fields
  }
}

/// One value in a section.
public struct AppletInspectionField: Sendable, Equatable {
  public enum Value: Sendable, Equatable {
    /// Text a program may have set. The panel escapes it when it draws.
    case text(String)

    /// A JSON value, such as a list or a record. The panel escapes each key and string once.
    case json(JSONValue)

    /// A yes or no the applet holds.
    case flag(Bool)

    /// A value the applet does not hold now.
    case none
  }

  /// Stable across reads and unique within its section.
  public let id: String

  public let label: String
  public let value: Value

  public init(_ id: StaticString, _ label: StaticString, _ value: Value) {
    self.id = "\(id)"
    self.label = "\(label)"
    self.value = value
  }

  /// A text field. Nil says the applet holds no value.
  public static func text(_ id: StaticString, _ label: StaticString, _ value: String?) -> Self {
    Self(id, label, value.map(Value.text) ?? .none)
  }

  /// A whole number field, shown as digits. Nil says the applet holds no value.
  public static func number<Number: BinaryInteger>(
    _ id: StaticString, _ label: StaticString, _ value: Number?
  ) -> Self {
    Self(id, label, value.map { .text(String($0)) } ?? .none)
  }

  public static func flag(_ id: StaticString, _ label: StaticString, _ value: Bool) -> Self {
    Self(id, label, .flag(value))
  }

  /// A field that holds any `Encodable` value as JSON. Nil, or a value that does not encode, says
  /// the applet holds no value.
  public static func encoded(
    _ id: StaticString, _ label: StaticString, _ value: (some Encodable)?
  ) -> Self {
    guard let value, let json = try? JSONValue(encoding: value) else {
      return Self(id, label, .none)
    }

    return Self(id, label, .json(json))
  }

  /// A list of strings, as JSON.
  public static func list(_ id: StaticString, _ label: StaticString, _ values: [String]) -> Self {
    Self(id, label, .json(.array(values.map(JSONValue.string))))
  }
}
