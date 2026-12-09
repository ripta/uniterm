/// The options of one conversion. The canonical string is what the starter list's pin records, so
/// the same options always read back the same way and a changed option shows in the pin.
public struct ConversionOptions: Equatable, Sendable {
  /// How much element hiding the output holds. A list that does not fit the browser's bounds drops
  /// hiding in these steps, and never raises a bound.
  public enum Hiding: String, Sendable {
    case all
    case generic
    case none
  }

  public var hiding: Hiding

  /// The most selectors that one hiding rule joins. WebKit parses a rule's selector as one list.
  public var selectorsPerRule: Int

  public init(hiding: Hiding = .all, selectorsPerRule: Int = 250) {
    self.hiding = hiding
    self.selectorsPerRule = selectorsPerRule
  }

  /// `hiding=all;selectors-per-rule=250`. Keys come in a fixed order.
  public var canonical: String {
    "hiding=\(hiding.rawValue);selectors-per-rule=\(selectorsPerRule)"
  }

  /// Reads the canonical form. Anything else is nil, so a typo in a pin fails loudly.
  public init?(canonical text: String) {
    let parts = text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)

    guard parts.count == 2, parts[0].hasPrefix("hiding="),
      let hiding = Hiding(rawValue: String(parts[0].dropFirst("hiding=".count))),
      parts[1].hasPrefix("selectors-per-rule="),
      let count = Int(parts[1].dropFirst("selectors-per-rule=".count)), count >= 1, count <= 5000
    else { return nil }

    self.init(hiding: hiding, selectorsPerRule: count)

    guard canonical == text else { return nil }
  }
}
