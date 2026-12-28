import ControllerPackage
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

  static func of(_ folder: String?, using resolve: @escaping FolderResolving) async
    -> InputFolderLook
  {
    guard let folder else { return InputFolderLook(home: .current) }

    async let places = ProtectedLocations.current.looked(using: resolve)
    let found = await resolve(folder)
    var look = InputFolderLook(home: await places)

    switch found {
    case .real(_, let rule, _, _): look.comparison = rule
    case .unchecked(let reason), .unfollowed(let reason, _): look.unchecked = reason
    case .notUTF8: look.unchecked = FolderResolution.notUTF8Reason
    case .gone, .missing: break
    }

    return look
  }

  /// The places a request records its input folder against.
  var protected: ProtectedLocations { home ?? .current }

  /// The places a remembered approval is judged by, or nil when none may cover the input folder.
  var judged: ProtectedLocations? { unchecked == nil ? home : nil }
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
