import ControllerPackage
import ScriptWire
import SourceAccess

/// Who waits on a lookup the script host makes.
enum LookOwner: Hashable {
  case connection(UInt64)
  case review(UInt64)
}

/// The home folder and a run's input folder, as the protected places are judged by them.
struct InputFolderLook: Sendable {
  /// The protected places with the home folder's links resolved, or nil when home could not be
  /// checked.
  var home: ProtectedLocations?

  /// How the input folder's volume compares names. A volume that cannot be asked compares exactly.
  var comparison = PathComparison.exact

  /// Why the input folder could not be checked, or nil when it was, or there is none.
  var unchecked: String?

  /// What was found of the folder as written, with the links on its path, by that writing. The
  /// remembered approvals are judged by this answer, and a review shows and records it.
  var found: [String: FolderResolution] = [:]

  /// True when the folder as written no longer leads where the command read the input file.
  var changed = false

  /// The real folder of the input file, once this look has confirmed it. Nil when it could not, and
  /// then nothing but the written folder may be named, granted, or read. A sheet shows the written
  /// folder, so a real one taken on a program's word could be any folder at all.
  var canonical: String?

  /// True when the folder could not be followed past a link, which an approval of that link may
  /// still cover.
  var stoppedAtLink = false

  /// Looks at the folder `written`. `claimed` is where the command or an earlier look says it
  /// leads, or nil when nothing does.
  static func of(
    written: String?, claimed: String?, using resolve: @escaping FolderResolving,
    trace: @escaping FolderResolving
  ) async -> InputFolderLook {
    guard let written else { return InputFolderLook(home: .current) }

    async let places = ProtectedLocations.current.looked(using: resolve)
    let found = await trace(written)
    var look = InputFolderLook(home: await places)

    look.found = [written: found]

    switch found {
    case .real(let path, let rule, _, _):
      look.comparison = rule
      look.changed =
        claimed.map {
          !rule.isSamePath(
            PathComparison.plainComponents(of: path) ?? [],
            PathComparison.plainComponents(of: $0) ?? [])
        } ?? false

      if !look.changed { look.canonical = claimed ?? path }

    case .unchecked(let reason):
      look.unchecked = reason

    case .unfollowed(let reason, _):
      look.unchecked = reason
      look.stoppedAtLink = true

    case .notUTF8:
      look.unchecked = FolderResolution.notUTF8Reason

    case .gone, .missing:
      look.changed = claimed.map { $0 != written } ?? false
    }

    return look
  }

  /// The places a request records its input folder against.
  var protected: ProtectedLocations { home ?? .current }

  /// The places a remembered approval is judged by, or nil when none may cover the input folder.
  var judged: ProtectedLocations? { unchecked == nil || stoppedAtLink ? home : nil }
}

extension ScriptHost {
  /// Makes a lookup that is withdrawn when its owner ends, so a drive that does not answer is left
  /// with no one waiting on it.
  func looked<Answer: Sendable>(
    for owner: LookOwner, _ look: @escaping @Sendable () async -> Answer
  ) async -> Answer {
    lastLookID += 1

    let id = lastLookID
    let task = Task.detached { await look() }

    looks[owner, default: [:]][id] = { task.cancel() }

    defer {
      looks[owner]?[id] = nil

      if looks[owner]?.isEmpty == true { looks[owner] = nil }
    }

    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  func withdrawLooks(of owner: LookOwner) {
    for cancel in (looks.removeValue(forKey: owner) ?? [:]).values { cancel() }
  }
}
