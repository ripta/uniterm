import Foundation
import SourceAccess

/// What the router needs to know of a path, learned without waiting for it on the caller's threads.
public struct FileFacts: Sendable, Equatable {
  public var kind: FileKind

  /// The content type of the file at the end of any links, or nil when the system gives none.
  public var type: String?

  /// The extension of the file at the end of any links. A link takes its target's, as its type does.
  public var targetExtension: String

  /// The file the look opened, when one is held for its viewer to read.
  public var checked: CheckedFile?

  public init(kind: FileKind, type: String?, targetExtension: String, checked: CheckedFile? = nil) {
    self.kind = kind
    self.type = type
    self.targetExtension = targetExtension
    self.checked = checked
  }

  /// The open file is not a fact about the path, so two looks that see the same are equal.
  public static func == (lhs: FileFacts, rhs: FileFacts) -> Bool {
    lhs.kind == rhs.kind && lhs.type == rhs.type && lhs.targetExtension == rhs.targetExtension
  }
}

/// How a look at a path ended.
public enum FileLook: Sendable, Equatable {
  case found(FileFacts)
  case refused(RouteRefusal)

  /// The path could not be checked, so nothing is known of it. The text says why.
  case unchecked(String)
}

/// Looks at one path. A drive that stopped answering holds no thread of the caller's, and the look
/// ends when the task is cancelled. `again` is true when the user asked to try once more.
public typealias FileLooker = @Sendable (_ file: URL, _ again: Bool) async -> FileLook
