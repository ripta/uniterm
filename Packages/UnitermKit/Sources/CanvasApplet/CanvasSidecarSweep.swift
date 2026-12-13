import AppletKit
import AtomicFile
import Darwin
import Foundation

/// Removes the scene files no layout on disk names. It is the only code that deletes one.
///
/// A file stays when any layout file names its ID, whatever the file's version, so a file a newer
/// or an older build wrote for a canvas this build also knows is never touched. The tidy removes
/// nothing at all when the scan of the layout folder is incomplete, or when any canvas description
/// is one this build cannot read, since such a description may name a file in a form this build does
/// not know. It removes only names of the scene file's own form, at a version this build reads, and
/// the temporary files of that form a crash left. It never touches any other name in the folder.
///
/// A file whose ID this process holds a writer for, or wrote this run, also stays, checked again
/// just before each removal. That covers a clock that moved, and a write that renames a new file
/// in between the look and the removal.
///
/// At launch a layout file may not yet name a file a pane of this launch wrote, so the tidy spares
/// every file newer than the launch. Each file's time is read again just before it is removed. At
/// quit the final layout save has reached the disk and every write has finished, so the layout
/// names every file a live pane uses. A closed pane's file goes then, since undo cannot reopen it
/// after the quit. The quit's tidy runs on the main thread, so it looks at no more than
/// `maxQuitEntries` names, and removes nothing from a fuller folder.
///
/// A folder that is not there is left so. The tidy makes nothing.
enum CanvasSidecarSweep {
  /// The most names the quit's tidy looks at in the folder. A fuller folder waits for the next
  /// launch's tidy, which runs off the main thread with no bound.
  static let maxQuitEntries = 4096

  /// Runs `remove` unless this process protects the ID, and returns what it returned, or false.
  typealias Guard = (_ id: UUID, _ remove: () -> Bool) -> Bool

  /// Runs the tidy, and returns the names it removed. `unlessProtected` runs each removal unless
  /// this process holds a writer for the ID or wrote it this run, under the lock that guards that
  /// set, so no writer can claim the ID between the check and the removal.
  @discardableResult
  static func run(
    _ context: AppletMaintenanceContext, folder: URL,
    unlessProtected: Guard = { _, remove in remove() }
  ) -> [String] {
    guard let named = namedIDs(context) else { return [] }

    let startedAt: Date?

    switch context.phase {
    case .launch(let started): startedAt = started
    case .quit: startedAt = nil
    }

    guard let names = listing(folder, cap: startedAt == nil ? maxQuitEntries : nil) else {
      return []
    }

    var removed: [String] = []

    for name in names.sorted() {
      let url = folder.appendingPathComponent(name)

      if let temp = tempFileBase(name) {
        // A temporary file only a crash leaves. This process's own may be a write in flight.
        guard let startedAt, let parsed = CanvasSidecars.parseName(temp.base),
          temp.pid != getpid()
        else { continue }

        if remove(url, id: parsed.id, olderThan: startedAt, context, unlessProtected) {
          removed.append(name)
        }

        continue
      }

      guard let parsed = CanvasSidecars.parseName(name), !named.contains(parsed.id),
        parsed.version <= CanvasSceneFile.version
      else { continue }

      if remove(url, id: parsed.id, olderThan: startedAt, context, unlessProtected) {
        removed.append(name)
      }
    }

    return removed
  }

  /// Every ID a saved canvas description names, or nil when the tidy must remove nothing.
  static func namedIDs(_ context: AppletMaintenanceContext) -> Set<UUID>? {
    guard case .complete(let saved) = context.descriptions(ofType: CanvasSchema.typeID) else {
      return nil
    }

    var named = Set<UUID>()

    for description in saved {
      switch CanvasDescription.sidecar(version: description.version, payload: description.payload)
      {
      case .none: continue
      case .named(let id): named.insert(id)
      case .unknown: return nil
      }
    }

    return named
  }

  /// The folder's names, or nil when it cannot be listed or holds more than `cap`.
  private static func listing(_ folder: URL, cap: Int?) -> [String]? {
    guard let cap else { return try? FileManager.default.contentsOfDirectory(atPath: folder.path) }

    guard let directory = opendir(folder.path) else { return nil }

    defer { closedir(directory) }

    var names: [String] = []

    while let entry = readdir(directory) {
      let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
        String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
      }

      guard name != ".", name != ".." else { continue }

      guard names.count < cap else { return nil }

      names.append(name)
    }

    return names
  }

  /// The scene file name and the process a temporary file of the shared atomic writer belongs to.
  private static func tempFileBase(_ name: String) -> (base: String, pid: pid_t)? {
    guard let marker = name.range(of: AtomicFile.tempMarker, options: .backwards) else {
      return nil
    }

    let digits = name[marker.upperBound...]

    guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
      let pid = pid_t(digits)
    else { return nil }

    return (String(name[..<marker.lowerBound]), pid)
  }

  /// Removes a plain file, never a folder or a link's target, unless the tidy was stopped or this
  /// process protects its ID. With a time, only a file changed before it is removed. The time and
  /// the protection are read just before the removal.
  private static func remove(
    _ url: URL, id: UUID, olderThan limit: Date?, _ context: AppletMaintenanceContext,
    _ unlessProtected: Guard
  ) -> Bool {
    context.stop.removeUnlessStopped {
      unlessProtected(id) {
        var info = stat()

        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }

        if let limit {
          let changed = Date(
            timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
              + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)

          guard changed < limit else { return false }
        }

        return unlink(url.path) == 0
      }
    }
  }
}
