import Foundation

/// A path a pane showed as text, which the user clicked.
public struct ShownPath {
  public let path: String

  /// Ends when what showed the path is gone, and the open with it.
  public let lifetime: LinkLifetime

  /// Asked once the path was checked. False stops the open, and the pane has said why.
  public let admit: @MainActor () -> Bool

  public init(path: String, lifetime: LinkLifetime, admit: @escaping @MainActor () -> Bool) {
    self.path = path
    self.lifetime = lifetime
    self.admit = admit
  }
}
