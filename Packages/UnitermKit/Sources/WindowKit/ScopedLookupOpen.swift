import Darwin
import Foundation
import LookupPool
import LookupWire
import PathNames
import SourceAccess

/// Opens a path a program named, inside the folders it may read, through the lookup helpers. No
/// thread of the app waits on a drive, and cancelling the task withdraws the lookup under way.
///
/// The rule is the one `ScopedOpen` holds. The approval stays here: each name's path is checked
/// against the scope, and only then is a helper asked about that one name, with no link followed.
/// A link's target is checked before anything looks at it, so no target is ever sent whole.
///
/// The scope's own folders and the home folder, which the protected places hang from, are asked of
/// the helpers too, with their links followed, since that is what says what they cover. Only the
/// folders that a path needs are asked about, so one on a drive that stopped answering holds back
/// no path under another.
///
/// The real path of what was opened is checked against the scope at the end, so a rename that raced
/// the walk cannot widen it.
///
/// A lookup that could not be completed is neither a yes nor a no. It is only ever one for a name
/// inside the scope or for one of the scope's own folders, so it says nothing about any other place.
struct ScopedLookupOpen {
  let pool: LookupPool
  let scope: ReadScope
  let protected: ProtectedLocations
  var waiting = Waiting()

  /// Who waits for the open, and the folder it must be in.
  struct Waiting: Sendable {
    /// A script's read is refused while an ended helper remains for its drive. A pane waits.
    var asker = LookupAsker.noPane
    var priority = LookupPriority.normal
    var again = false

    /// The folder that must still hold the name asked for, or nil for any.
    var folder: FileIdentity?

    /// The comparison an approval of these folders used, when it is not the volume's own.
    var comparison: PathComparison?

    /// True for a pane's folder that could not be checked when the user allowed it. Like a read
    /// scope's folder with no hold, it is followed wherever it leads.
    var unheld = false
  }

  static func open(
    path: String, in scope: ReadScope, over pool: LookupPool,
    protected: ProtectedLocations = .current, waiting: Waiting = Waiting()
  ) async -> Result<OpenedPath, ScopedOpenError> {
    guard PathNames.isAbsolute(path), !path.utf8.contains(0),
      path.utf8.count <= ReadScope.maxPathBytes
    else { return .failure(.unavailable) }

    return await ScopedLookupOpen(
      pool: pool, scope: scope, protected: protected, waiting: waiting
    )
    .open(ScopedOpen.names(of: path))
  }

  /// What asking where one of the scope's folders leads came to.
  private enum Resolved: Sendable {
    case root(ScopedOpen.Root)
    case gone
    case unchecked(String)
  }

  private func open(_ target: [String]) async -> Result<OpenedPath, ScopedOpenError> {
    // The folders are first matched as they are written, which asks nothing about any of them.
    let written = scope.directories.compactMap { directory in
      PathComparison.plainComponents(of: directory).map { (directory, $0) }
    }
    let holding = written.filter { _, names in
      !target.prefix(names.count).contains("..")
        && PathComparison.alwaysFolding.isInside(target, names)
    }
    let longest = holding.map(\.1.count).max()
    var asked = holding.filter { $0.1.count == longest }.map(\.0)

    if asked.isEmpty { asked = scope.directories }

    var roots: [ScopedOpen.Root] = []
    var unchecked: String?

    func resolve(_ directories: [String]) async {
      for resolved in await self.resolve(directories) {
        switch resolved {
        case .root(let root): roots.append(root)
        case .gone: break
        case .unchecked(let reason): unchecked = reason
        }
      }
    }

    await resolve(asked)

    var result = await walk(target, roots: roots)

    // The path may lead into a folder that was not asked about, by a link or by a spelling that only
    // that folder's real path has.
    let rest = scope.directories.filter { !asked.contains($0) }

    if case .failure(.unavailable) = result, !rest.isEmpty {
      await resolve(rest)
      result = await walk(target, roots: roots)
    }

    // A folder that did not answer may be the one that holds the path, so "not in the scope" is not
    // known.
    if case .failure(.unavailable) = result, let unchecked {
      return .failure(.unchecked(unchecked))
    }

    return result
  }

  private func resolve(_ directories: [String]) async -> [Resolved] {
    await withTaskGroup(of: (Int, Resolved).self) { group in
      for (index, directory) in directories.enumerated() {
        group.addTask { (index, await resolve(directory)) }
      }

      var found: [(Int, Resolved)] = []

      for await result in group { found.append(result) }

      return found.sorted { $0.0 < $1.0 }.map(\.1)
    }
  }

  private func resolve(_ directory: String) async -> Resolved {
    guard let written = PathComparison.plainComponents(of: directory) else { return .gone }

    // A folder that may not be searched is named by the walk to it, which says where it leads.
    // Its links matter only when a run holds it to some, and finding them takes more lookups.
    let found = await leads(directory, tracing: scope.followed[directory] != nil)

    switch found {
    case .real(let real, let comparison, isFolder: true, _):
      // A pane's folder that follows no link must still be its own real path. A look for links
      // alone would miss one that leads to a name differing only in case.
      guard let resolved = PathComparison.plainComponents(of: real),
        waiting.comparison == nil || waiting.unheld
          || scope.followed[directory]?.links.isEmpty == false
          || PathComparison.exact.isSamePath(resolved, written)
      else { return .gone }

      if let refusal = await unheld(directory, found: found) { return refusal }

      return .root(
        ScopedOpen.Root(
          written: written, resolved: resolved, resolvedPath: real,
          comparison: waiting.comparison ?? comparison))

    case .unchecked(let reason), .unfollowed(let reason, _):
      return .unchecked(reason)

    case .real, .gone, .missing, .notUTF8:
      return .gone
    }
  }

  /// Why the run may not read in `directory` as it is now, or nil when it may. A folder the user
  /// allowed as a real one is no longer read once a link stands on its path.
  private func unheld(_ directory: String, found: FolderResolution) async -> Resolved? {
    guard let hold = scope.followed[directory] else { return nil }

    var answers = [directory: found]
    var places: ProtectedLocations?

    if let below = hold.below {
      let above = await leads(below)

      switch above {
      case .unchecked(let reason), .unfollowed(let reason, _): return .unchecked(reason)
      default: break
      }

      switch await resolvedProtected() {
      case .success(let resolved): places = resolved
      case .failure(.unchecked(let reason)): return .unchecked(reason)
      case .failure: return .gone
      }

      answers[below] = above
    }

    return FolderHold.holds(directory, to: hold, found: answers, leavingOut: places) ? nil : .gone
  }

  /// Where a folder leads, asked as whoever waits for the open.
  private func leads(_ folder: String, tracing: Bool = false) async -> FolderResolution {
    await OpenSteps.step(folder) {
      await LookupFolderResolver.resolve(
        folder, over: pool, for: waiting.asker, priority: waiting.priority, again: waiting.again,
        tracing: tracing)
    }
  }

  /// The protected places with the home folder's links resolved. A failure says that they could not
  /// be asked about, since a place under the real home folder would then go unnoticed.
  private func resolvedProtected() async -> Result<ProtectedLocations, ScopedOpenError> {
    switch await leads(protected.home) {
    case .real(let real, _, _, _): .success(protected.adding(resolvedHome: real))
    case .gone, .missing, .notUTF8: .success(protected)
    case .unchecked(let reason), .unfollowed(let reason, _): .failure(.unchecked(reason))
    }
  }

  private func walk(_ target: [String], roots: [ScopedOpen.Root]) async -> Result<
    OpenedPath, ScopedOpenError
  > {
    guard let start = ScopedOpen.start(of: target, roots: roots) else {
      return .failure(.unavailable)
    }

    let protected: ProtectedLocations

    switch await resolvedProtected() {
    case .success(let found): protected = found
    case .failure(let error): return .failure(error)
    }

    func allowed(_ names: [String]) -> Bool {
      ScopedOpen.allows(names, roots: roots, protected: protected)
    }

    var tracked = start.root.resolved
    var queue = start.rest
    var links = 0
    var folder = waiting.folder.map { LookupFolderID(device: $0.device, inode: $0.inode) }

    while true {
      while queue.first == ".." {
        let parent = Array(tracked.dropLast())

        guard !tracked.isEmpty, allowed(parent) else { return .failure(.unavailable) }

        tracked = parent
        queue.removeFirst()
      }

      let candidate = queue.isEmpty ? tracked : tracked + [queue.removeFirst()]

      guard allowed(candidate), let path = LookupPath("/" + candidate.joined(separator: "/")) else {
        return .failure(.unavailable)
      }

      let isLast = queue.isEmpty
      let answer = await OpenSteps.step("/" + candidate.joined(separator: "/")) {
        await pool.answer(
          isLast ? .openHeld(path) : .info(path, followsLink: false), for: waiting.asker,
          priority: waiting.priority, links: .report, skippingRestartWait: waiting.again,
          folder: isLast ? folder : nil)
      }
      let link: (at: Int, target: Data)

      switch answer {
      case .yes(.opened(let opened, _)):
        return finish(
          opened, at: candidate, roots: roots, protected: protected)

      case .yes(.info(let info, _)):
        switch info.kind {
        case .folder:
          tracked = candidate
          continue

        case .link:
          guard let target = info.linkTarget else { return .failure(.unsupported) }

          link = (candidate.count, target)

        default:
          return .failure(.missing)
        }

      case .yes(.link(let at, let target)):
        // The link may stand above the name asked about, when a folder was swapped for one.
        link = (MountPaths.components(at.bytes).count, target)

      case .no(.posix(let code)):
        return .failure(ScopedOpen.failure(code))

      case .no(.notRegularFile):
        return .failure(.unsupported)

      case .no(.otherFolder):
        return .failure(.otherFolder)

      case .unchecked(let reason):
        return .failure(.unchecked(reason.message))

      case .yes:
        return .failure(.unavailable)
      }

      // The scope's folders are canonical, so a link at one or above it was swapped in since.
      guard link.at <= candidate.count,
        roots.contains(where: {
          link.at > $0.resolved.count && $0.comparison.isInside(candidate, $0.resolved)
        })
      else { return .failure(.unavailable) }

      // A member that is a link leads elsewhere, where the folder it was listed in says nothing.
      if link.at == candidate.count, queue.isEmpty { folder = nil }

      links += 1

      guard links <= ScopedOpen.maxLinks else { return .failure(.tooManyLinks) }

      guard let text = String(validating: link.target, as: UTF8.self) else {
        return .failure(.unavailable)
      }

      let after = Array(candidate[link.at...]) + queue
      let spliced = ScopedOpen.names(of: text)

      if PathNames.isAbsolute(text) {
        guard let again = ScopedOpen.start(of: spliced, roots: roots) else {
          return .failure(.unavailable)
        }

        tracked = again.root.resolved
        queue = again.rest + after
      } else {
        tracked = Array(candidate[..<(link.at - 1)])
        queue = spliced + after
      }
    }
  }

  /// Judges what the helper opened. It must be a regular file or a folder, under the very path that
  /// was approved, so a name that moved between the check and the open opens nothing.
  private func finish(
    _ opened: LookupOpened, at approved: [String], roots: [ScopedOpen.Root],
    protected: ProtectedLocations
  ) -> Result<OpenedPath, ScopedOpenError> {
    let kind: OpenedPath.Kind

    switch opened.info.kind {
    case .regularFile:
      kind = .file(
        RegularFile.Info(
          size: Int(clamping: opened.info.size),
          modified: timespec(
            tv_sec: Int(opened.info.modifiedSeconds),
            tv_nsec: Int(opened.info.modifiedNanoseconds))))

    case .folder:
      kind = .folder

    default:
      return .failure(.unsupported)
    }

    guard let file = opened.file else { return .failure(.denied) }

    guard let real = opened.realPath?.text, let names = PathComparison.plainComponents(of: real),
      PathComparison(isCaseSensitive: opened.isCaseSensitive).isSamePath(names, approved),
      ScopedOpen.allows(names, roots: roots, protected: protected)
    else { return .failure(.unavailable) }

    return .success(
      OpenedPath(
        passed: file, kind: kind, contentType: opened.info.contentType,
        identity: FileIdentity(device: opened.info.device, inode: opened.info.inode),
        realPath: real, scope: scope, protected: protected, roots: roots))
  }
}
