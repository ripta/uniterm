import Darwin
import Dispatch
import Foundation
import LookupWire

/// What the watch of a name tells.
public enum LookupNameEvent: Equatable, Sendable {
  /// The name appeared, went, or changed.
  case changed

  /// The watch is gone: its folder can no longer be held, or no descriptor was left to open what is
  /// now at the name.
  case lost
}

/// The watch of one name in its folder.
public struct LookupNameWatch: Sendable {
  /// Starts it, and returns nil once every change from then on is told. It is called once. It can
  /// block for as long as the folder's mount takes to answer.
  public let arm: @Sendable () -> LookupFailure?

  /// Ends it for good. It returns at once.
  public let stop: @Sendable () -> Void

  public init(
    arm: @escaping @Sendable () -> LookupFailure?, stop: @escaping @Sendable () -> Void
  ) {
    self.arm = arm
    self.stop = stop
  }
}

/// Holds a folder and what stands at one name in it, each through a descriptor, and says when the
/// name appears, goes, or changes. What happens to the folder's other names is not told, and a link
/// at the name is watched as itself.
///
/// The folder sees a name come, go, or be replaced. The name's own descriptor sees a write in place
/// and a change of its mode or owner, which the folder does not.
///
/// A name that is there and cannot be held, such as a file without read permission, is looked at
/// again after a wait. Nothing else says that its mode changed. The wait doubles up to
/// `longestLookStep`, and starts over when what is at the name changes. A look reads the mount table,
/// calls `fstatat`, and for a file, a folder, or a link tries `openat` again. The looks go on for as
/// long as the watch does, since that is cheap and the wait is capped.
///
/// A rename of a folder above the watched one is not seen, since the descriptors follow what they
/// hold.
///
/// All state belongs to a queue of the watch's own, so a look at a drive that stopped answering
/// holds up no other watch. `stop` waits for nothing, and every descriptor is closed where
/// `retire` says, so a close that hangs holds up no watch either.
final class NameWatcher: @unchecked Sendable {
  /// One descriptor and its events. The events of a descriptor that was let go of are dropped.
  private struct Held {
    var source: any DispatchSourceFileSystemObject
    var device: dev_t
    var inode: ino_t
  }

  /// What the name holds, as far as a change to it goes.
  private enum State: Equatable {
    case missing
    case unreadable(Int32)

    /// Something is mounted on the name. Even a look would ask the mounted server.
    case mountPoint

    case present(Signature)
  }

  private struct Signature: Equatable {
    var device: dev_t
    var inode: ino_t
    var mode: mode_t
    var owner: uid_t
    var group: gid_t
    var flags: UInt32

    /// A folder's size and date change with its contents, which were not asked about. They are 0.
    var size: off_t
    var seconds: Int
    var nanoseconds: Int

    var isHeldOpen: Bool {
      let kind = mode & S_IFMT

      return kind == S_IFREG || kind == S_IFDIR || kind == S_IFLNK
    }
  }

  static let firstLookStep = Duration.milliseconds(500)
  static let longestLookStep = Duration.seconds(5)

  private static var folderEvents: DispatchSource.FileSystemEvent {
    [.write, .attrib, .link, .rename, .delete, .revoke]
  }

  private static var replaced: DispatchSource.FileSystemEvent { [.delete, .rename, .revoke] }

  private let calls: SystemLookups
  private let folderPath: LookupPath?
  private let name: [CChar]
  private let nameBytes: Data
  private let retire: @Sendable (@escaping @Sendable () -> Void) -> Void
  private let report: @Sendable (LookupNameEvent) -> Void
  private let queue = DispatchQueue(label: "uniterm.lookup.name-watch", qos: .userInitiated)

  // Everything below belongs to `queue`.
  private var folder: Held?
  private var named: Held?
  private var last = State.missing
  private var isReady = false
  private var isOver = false
  private var lookStep = NameWatcher.firstLookStep
  private var isWaitingToLook = false

  /// The events that came while the watch was being set up.
  private var earlyFolder: DispatchSource.FileSystemEvent = []
  private var earlyNamed: DispatchSource.FileSystemEvent = []

  init(
    _ path: LookupPath, calls: SystemLookups,
    retire: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
    report: @escaping @Sendable (LookupNameEvent) -> Void
  ) {
    var names = MountPaths.components(path.bytes)
    let last = names.popLast()

    nameBytes = last ?? Data()
    name = nameBytes.map { CChar(bitPattern: $0) } + [0]

    // A `..` names a folder by what is beside it, which is no name to watch.
    folderPath =
      last == nil || last == Data("..".utf8)
      ? nil
      : LookupPath(bytes: Data("/".utf8) + Data(names.joined(separator: Data("/".utf8))))

    self.calls = calls
    self.retire = retire
    self.report = report
  }

  func arm() -> LookupFailure? {
    guard let folderPath else { return .posix(EINVAL) }

    let descriptor: Int32

    switch open(folderPath) {
    case .success(let opened): descriptor = opened
    case .failure(let failure): return failure
    }

    // A source is registered on the queue after the call that asks for it, so each step waits for
    // that. A change that comes later is then told.
    let folderRegistered = DispatchSemaphore(value: 0)
    let isWanted = queue.sync { () -> Bool in
      guard !isOver else { return false }

      folder = hold(descriptor, of: .folder, waiter: folderRegistered)

      return folder != nil
    }

    guard isWanted else {
      close(descriptor)

      return .posix(ECANCELED)
    }

    folderRegistered.wait()

    let namedRegistered = DispatchSemaphore(value: 0)
    let held = queue.sync { () -> Result<Bool, LookupFailure> in
      guard !isOver else { return .failure(.posix(ECANCELED)) }

      return holdName(look(), waiter: namedRegistered)
    }

    switch held {
    case .success(let isHeld):
      if isHeld { namedRegistered.wait() }

    case .failure(let failure):
      stop()

      return failure
    }

    calls.beforeReady()

    return queue.sync {
      guard !isOver else { return .posix(ECANCELED) }

      last = look()
      isReady = true

      if !earlyFolder.isEmpty { folderChanged(earlyFolder) }
      if !earlyNamed.isEmpty { namedChanged(earlyNamed) }
      lookLaterIfNotHeld()

      return nil
    }
  }

  /// Returns once the events that have reached the watch are handled. Tests use it.
  func settle() {
    queue.sync {}
  }

  /// Returns at once. A look that hangs on the queue keeps the descriptors until it returns.
  func stop() {
    queue.async { [self] in end() }
  }

  private func end() {
    isOver = true
    release(&named)
    release(&folder)
  }

  private func lose() {
    end()
    report(.lost)
  }

  // MARK: Holding

  private enum Role {
    case folder
    case name
  }

  /// A folder that may be searched and not listed is opened for search. It can still be watched,
  /// and each name in it looked at and opened.
  private func open(_ path: LookupPath) -> Result<Int32, LookupFailure> {
    let flags = O_EVTONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC
    var descriptor = path.withCString { Darwin.open($0, flags) }

    if descriptor < 0, errno == EACCES {
      descriptor = path.withCString { Darwin.open($0, flags | O_EXEC) }
    }

    return descriptor >= 0 ? .success(descriptor) : .failure(.posix(errno))
  }

  private func close(_ descriptor: Int32) {
    let close = calls.closeWatched

    retire { close(descriptor) }
  }

  /// Watches a descriptor, which it takes over. Nil, with the descriptor left to the caller, when
  /// what it is cannot be read.
  ///
  /// A `waiter` is signalled once the source is registered, or cancelled before it was. With none,
  /// the watch looks again once it is registered, for what came between.
  private func hold(
    _ descriptor: Int32, of role: Role, isFolder: Bool = false, waiter: DispatchSemaphore?
  ) -> Held? {
    var found = stat()

    guard fstat(descriptor, &found) == 0 else { return nil }

    // A folder at the name is not asked about its contents.
    let events: DispatchSource.FileSystemEvent
    switch role {
    case .folder: events = Self.folderEvents
    case .name where isFolder: events = [.attrib, .rename, .delete, .revoke]
    case .name: events = [.write, .extend, .attrib, .link, .rename, .delete, .revoke]
    }

    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor, eventMask: events, queue: queue)
    let device = found.st_dev
    let inode = found.st_ino

    source.setEventHandler { [weak self, weak source] in
      guard let self, let source else { return }

      let current = role == .folder ? folder : named

      guard current?.source === source else { return }

      switch role {
      case .folder: folderChanged(source.data)
      case .name: namedChanged(source.data)
      }
    }

    source.setRegistrationHandler { [weak self] in
      if let waiter {
        waiter.signal()
      } else {
        self?.compare()
      }
    }

    let close = calls.closeWatched
    let retire = retire

    source.setCancelHandler {
      waiter?.signal()
      retire { close(descriptor) }
    }
    source.activate()

    return Held(source: source, device: device, inode: inode)
  }

  private func release(_ held: inout Held?) {
    held?.source.cancel()
    held = nil
  }

  /// Holds what stands at the name in `state`, in place of what was held. True when it holds it
  /// anew. A name that may not be opened is left to the folder's events, and only a shortage of
  /// descriptors fails, since the watch would then miss changes without saying so.
  private func holdName(_ state: State, waiter: DispatchSemaphore?) -> Result<Bool, LookupFailure> {
    guard case .present(let signature) = state, signature.isHeldOpen, let folder else {
      release(&named)

      return .success(false)
    }

    if let named, named.device == signature.device, named.inode == signature.inode {
      return .success(false)
    }

    release(&named)

    let descriptor = name.withUnsafeBufferPointer {
      calls.openWatched(
        Int32(folder.source.handle), $0.baseAddress!,
        O_EVTONLY | O_SYMLINK | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    }

    guard descriptor >= 0 else {
      let code = errno

      return code == EMFILE || code == ENFILE ? .failure(.posix(code)) : .success(false)
    }

    let isFolder = signature.mode & S_IFMT == S_IFDIR

    named = hold(descriptor, of: .name, isFolder: isFolder, waiter: waiter)

    guard named != nil else {
      close(descriptor)

      return .success(false)
    }

    return .success(true)
  }

  private func look() -> State {
    guard let folder, let folderPath else { return .missing }

    let mounted = MountPaths.names(mountedIn: folderPath.bytes, volumes: calls.mounts() ?? [])

    if mounted.contains(where: { MountPaths.sameName($0, nameBytes) }) { return .mountPoint }

    var found = stat()
    let failed = name.withUnsafeBufferPointer {
      calls.status(Int32(folder.source.handle), $0.baseAddress!, &found, AT_SYMLINK_NOFOLLOW)
    }

    guard failed == 0 else { return errno == ENOENT ? .missing : .unreadable(errno) }

    let isFolder = found.st_mode & S_IFMT == S_IFDIR

    return .present(
      Signature(
        device: found.st_dev, inode: found.st_ino, mode: found.st_mode, owner: found.st_uid,
        group: found.st_gid, flags: found.st_flags, size: isFolder ? 0 : found.st_size,
        seconds: isFolder ? 0 : found.st_mtimespec.tv_sec,
        nanoseconds: isFolder ? 0 : found.st_mtimespec.tv_nsec))
  }

  // MARK: Events

  private func folderChanged(_ events: DispatchSource.FileSystemEvent) {
    guard !isOver else { return }

    guard isReady else {
      earlyFolder.formUnion(events)
      return
    }

    if !events.isDisjoint(with: Self.replaced), !holdFolderAgain() { return lose() }

    compare()
  }

  private func namedChanged(_ events: DispatchSource.FileSystemEvent) {
    guard !isOver else { return }

    guard isReady else {
      earlyNamed.formUnion(events)
      return
    }

    // A write is told even when it left the size and the date as they were. An attribute that is
    // not part of the signature, such as an extended one, is not.
    let isTold = !events.isDisjoint(with: Self.replaced.union([.write, .extend]))

    if !events.isDisjoint(with: Self.replaced) { release(&named) }

    compare(isTold: isTold)
  }

  private func compare(isTold: Bool = false) {
    guard !isOver else { return }

    let state = look()
    let wasHeld = named != nil
    let isHeldAnew: Bool

    switch holdName(state, waiter: nil) {
    case .success(let anew): isHeldAnew = anew
    case .failure: return lose()
    }

    // A file that may be opened now is told of, also when nothing else about it changed.
    let isOpenedNow = isHeldAnew && !wasHeld && state == last

    let isNews = isTold || isOpenedNow || state != last

    if state != last { lookStep = Self.firstLookStep }

    last = state
    lookLaterIfNotHeld()

    if isNews { report(.changed) }
  }

  private func lookLaterIfNotHeld() {
    guard case .present = last, named == nil, !isWaitingToLook, !isOver else { return }

    isWaitingToLook = true

    calls.later(lookStep, queue) { [weak self] in
      guard let self else { return }

      isWaitingToLook = false
      lookStep = min(lookStep * 2, Self.longestLookStep)
      compare()
    }
  }

  /// The folder was removed or renamed, so what is at its path now is held instead.
  private func holdFolderAgain() -> Bool {
    release(&named)
    release(&folder)

    guard let folderPath, case .success(let descriptor) = open(folderPath) else { return false }

    folder = hold(descriptor, of: .folder, waiter: nil)

    guard folder != nil else {
      close(descriptor)

      return false
    }

    return true
  }
}
