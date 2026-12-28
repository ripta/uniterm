import Foundation
import LookupWire

/// Tells from a path's names whether it is in a Trash: the user's own, a volume's, or iCloud
/// Drive's. It looks at no disk. A Trash by any other name is known to the system, which only the
/// lookup helper asks.
public enum TrashLocation {
  public static func holds(_ path: String) -> Bool {
    TrashNames.holds((path as NSString).pathComponents)
  }
}
