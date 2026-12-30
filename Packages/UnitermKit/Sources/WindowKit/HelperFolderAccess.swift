import Darwin
import Foundation
import LookupPool
import LookupWire
import PathNames
import SourceAccess

/// Lists a viewer's folder and opens what is in it through the lookup helpers, one for each drive. A
/// drive that stopped answering holds its own helper and no thread of the app's.
enum HelperFolderAccess {
  static func over(_ pool: LookupPool) -> FolderAccess {
    FolderAccess(
      open: { path, ask in await open(path, ask, over: pool) },
      openMember: { folder, name, ask in await open(name, in: folder, ask, over: pool) },
      list: { folder, followsLinks, ask in
        list(folder, followsLinks: followsLinks, ask, over: pool)
      },
      target: { path in await target(of: path, over: pool) },
      scoped: { path, scope, protected, folder, ask in
        await ScopedLookupOpen.open(
          path: path, in: scope, over: pool, protected: protected,
          waiting: ScopedLookupOpen.Waiting(
            asker: .pane, priority: priority(of: ask), again: ask.again, folder: folder))
      })
  }

  private static func priority(of ask: SourceAsk) -> LookupPriority {
    ask.isRenewal ? .background : .normal
  }

  private static func open(_ path: String, _ ask: SourceAsk, over pool: LookupPool) async
    -> Result<PathOpening, SourceAccessError>
  {
    guard let asked = LookupPath(path) else { return .failure(.missing(path: path)) }

    let answer = await pool.answer(
      .openHeld(asked), for: .pane, priority: priority(of: ask),
      skippingRestartWait: ask.again)

    return opening(of: answer, at: path)
  }

  private static func open(
    _ name: String, in folder: SourceFolder, _ ask: SourceAsk, over pool: LookupPool
  ) async -> Result<PathOpening, FolderFailure> {
    let path = (folder.path as NSString).appendingPathComponent(name)

    guard !name.isEmpty, !PathNames.holdsSlash(name), let asked = LookupPath(path) else {
      return .failure(.access(.missing(path: path)))
    }

    let answer = await pool.answer(
      .openHeld(asked), for: .pane, priority: priority(of: ask), skippingRestartWait: ask.again,
      folder: LookupFolderID(device: folder.identity.device, inode: folder.identity.inode))

    if case .no(.otherFolder) = answer { return .failure(.replaced) }

    return opening(of: answer, at: path).mapError { .access($0) }
  }

  private static func opening(of answer: LookupAnswer, at path: String)
    -> Result<PathOpening, SourceAccessError>
  {
    switch answer {
    case .yes(.opened(let opened, _)):
      let isFolder = opened.info.kind == .folder

      guard isFolder || opened.file != nil else { return .failure(.permissionDenied(path: path)) }

      // A folder's passed descriptor is let go here, since the folder is named by which it is.
      return .success(
        PathOpening(
          identity: FileIdentity(device: opened.info.device, inode: opened.info.inode),
          isFolder: isFolder, file: isFolder ? nil : opened.file,
          size: Int(clamping: opened.info.size),
          modified: timespec(
            tv_sec: Int(opened.info.modifiedSeconds),
            tv_nsec: Int(opened.info.modifiedNanoseconds)),
          realPath: opened.realPath?.text))

    case .no(.posix(let code)):
      return .failure(.posix(code, path: path))

    case .no(.notRegularFile(let kind)):
      return .failure(.notARegularFile(path: path, kind: described(kind)))

    case .no(.otherFolder):
      return .failure(.missing(path: path))

    case .unchecked(let reason):
      return .failure(.unchecked(path: path, reason: reason.message))

    case .yes:
      return .failure(
        .unchecked(path: path, reason: LookupUnchecked.failed(EPROTO).message))
    }
  }

  private static func described(_ kind: LookupKind) -> String {
    switch kind {
    case .folder: return SourceAccessError.kind(of: S_IFDIR)
    case .fifo: return SourceAccessError.kind(of: S_IFIFO)
    case .characterDevice, .blockDevice: return SourceAccessError.kind(of: S_IFCHR)
    case .socket: return SourceAccessError.kind(of: S_IFSOCK)
    case .regularFile, .link, .unknown: return SourceAccessError.kind(of: 0)
    }
  }

  private static func list(
    _ folder: SourceFolder, followsLinks: Bool, _ ask: SourceAsk, over pool: LookupPool
  ) -> AsyncStream<FolderRead> {
    AsyncStream { continuation in
      guard let path = LookupPath(folder.path) else {
        continuation.yield(.failed(.access(.missing(path: folder.path))))
        continuation.finish()
        return
      }

      let ticket = pool.start(
        .list(path, watch: nil), for: .pane, priority: priority(of: ask),
        links: followsLinks ? .follow : .report, skippingRestartWait: ask.again,
        folder: LookupFolderID(device: folder.identity.device, inode: folder.identity.inode)
      ) { event in
        switch event {
        case .entries(let entries):
          continuation.yield(.entries(entries))

        // A listing that starts over gives names it gave before, which the reader counts once.
        case .opened, .restarted:
          break

        case .finished(let answer):
          continuation.yield(read(answer, of: folder.path))
          continuation.finish()
        }
      }

      continuation.onTermination = { _ in ticket.withdraw() }
    }
  }

  private static func read(_ answer: LookupAnswer, of path: String) -> FolderRead {
    switch answer {
    case .yes(.listed): return .finished

    // A link that was not to be followed stands where the folder was.
    case .yes(.link), .no(.otherFolder): return .failed(.replaced)

    case .no(.posix(let code)): return .failed(.access(.posix(code, path: path)))

    case .unchecked(let reason):
      return .failed(.access(.unchecked(path: path, reason: reason.message)))

    case .yes, .no:
      return .failed(
        .access(.unchecked(path: path, reason: LookupUnchecked.failed(EPROTO).message)))
    }
  }

  private static func target(of bytes: Data, over pool: LookupPool) async -> NameTarget {
    guard let path = LookupPath(bytes: bytes) else { return .other }

    let answer = await pool.answer(
      .info(path, followsLink: true), for: .pane, priority: .background)

    switch answer {
    case .yes(.info(let info, _)) where info.kind == .regularFile:
      return .file(
        FileIdentity(device: info.device, inode: info.inode),
        modified: Double(info.modifiedSeconds) + Double(info.modifiedNanoseconds) / 1_000_000_000)

    case .unchecked:
      return .unchecked

    case .yes, .no:
      return .other
    }
  }
}
