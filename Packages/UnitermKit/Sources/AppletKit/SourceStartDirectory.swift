import DirectoryResolution
import Foundation

/// What is known of where a source starts.
public enum SourceStart: Sendable, Equatable {
  case directory(String)

  /// The path could not be checked, with why. Nothing is guessed about it.
  case unchecked(String)
}

/// Learns where a source starts, without holding up the caller's thread. A cancelled caller
/// withdraws the lookup.
public typealias SourceStartLookup = @Sendable (URL) async -> SourceStart

/// The folder an applet opened from a file or folder starts in. The router and the pane-local Open
/// both use this one rule, so a source starts in the same place however it arrived.
///
/// A folder starts in itself, and a file in its own folder. The path stays as the request named it,
/// so a symlink to a folder starts at the link. Only the kind comes from the target.
public enum SourceStartDirectory {
  public static func of(_ url: URL, isFolder: Bool) -> String {
    isFolder ? url.path : url.deletingLastPathComponent().path
  }

  /// The start directory for a path whose kind is not known yet, which the resolver looks up.
  public static func lookup(in resolver: DirectoryResolver) -> SourceStartLookup {
    { url in
      switch await resolver.check(url.path) {
      case .folder: .directory(of(url, isFolder: true))
      case .notFolder: .directory(of(url, isFolder: false))
      case .unchecked(let reason): .unchecked(reason)
      }
    }
  }
}

/// A chosen file whose start directory could not be learned.
struct UncheckedSourceStart: LocalizedError {
  let reason: String

  var errorDescription: String? { "The file could not be checked. \(reason)" }
}
