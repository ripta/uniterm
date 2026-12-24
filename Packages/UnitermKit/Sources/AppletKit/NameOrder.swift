import Foundation

/// The order uniterm lists file names in.
public enum NameOrder {
  /// Finder's order: localized and numeric-aware, so `file2` comes before `file10`. Names that
  /// compare as the same are told apart by their characters, so the order is total.
  public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
    let order = lhs.localizedStandardCompare(rhs)

    guard order == .orderedSame else { return order }

    return lhs.compare(rhs, options: .literal)
  }
}
