import AtomicFile
import CryptoKit
import Foundation
import KeptFile
import os

/// The HSTS list's file on disk: its format, its reader, and every read and write. All of it runs
/// off the main thread, on the store's queue, except the one bounded read at launch.
///
/// Version 2 is `{"version":2,"list":{"entries":[…]}}`, a list of entries that each name a host.
/// Each entry is read alone. One this build cannot read, such as one with a key it does not know or
/// a fault inside its own bytes, is kept as its exact bytes and written back unchanged. A member
/// this build does not know, at the top or inside `list`, is written back as read.
///
/// Version 1 keyed its entries by host inside `list.entries`, and is read entry by entry too. A
/// version 1 entry this build cannot read comes only from damage, since every version 1 writer
/// wrote the same two fields. The whole version 1 file is then copied aside before version 2 is
/// written over it.
///
/// A file that is not JSON, has an envelope this build cannot read, has no version, or has a version
/// that is not a whole number above zero is moved aside, and a fresh list starts. A newer version
/// is never written over. A clear removes all of it.
///
/// A file past the read bound is judged by the same envelope rules, from its top-level members, on
/// the queue. The queue reads it in windows, so memory stays bounded at any size. Only a newer
/// version keeps it, since this build reads no entries past the bound. See `pastBound` and
/// `judgeWhole`.
///
/// Every build writes `version` as the file's first member. The launch can then tell a newer file
/// past the bound from its start, without the whole read.
struct HSTSFile: Sendable {
  enum Change: Sendable {
    /// Replaces every entry this build reads for `host`, or removes them when `entry` is nil.
    case set(host: String, entry: HSTSList.Entry?)

    /// Empties the file, kept entries and kept-aside copies included.
    case clear

    /// Reads the file again, all of it when it is past the bound, and moves it aside if it must go.
    /// Writes nothing else, and never makes the folder, unless this build still owes the file a
    /// clear or a change.
    case reread
  }

  /// What a change left. `done` is false when the change did not land.
  ///
  /// `list` is the list this build now holds: what the file holds, with the changes still carried
  /// applied. It is nil, and the list in memory stays as it is, when the lock could not be taken,
  /// the file could not be read, the file is at a newer version, or a file that must go aside
  /// could not be moved.
  struct Outcome: Sendable {
    var list: HSTSList?
    var done: Bool
  }

  /// What a read found.
  enum Reading: Sendable {
    case missing
    case readable(Contents)
    case newer(Int)
    case setAside(String)
    case failed(String)

    /// A file past the bound whose start does not show a newer version. Only a read of all of it
    /// can tell, and only the queue makes that read.
    case undecided
  }

  /// The file as one read found it: missing, one file's identity and its bytes by length and
  /// digest, or a file past the bound by its identity alone. Nil stands for a state no read could
  /// pin down, such as a failed read. Nil never matches, not even another nil.
  ///
  /// The identity tells two files with the same bytes apart. Another instance that records a host
  /// and then clears leaves the same empty bytes, in a new file.
  ///
  /// A file past the bound has no digest, since the launch reads only its start. Its identity
  /// still pins it: every write replaces the file or changes its modification time.
  enum FileState: Equatable, Sendable {
    case missing
    case bytes(identity: LockedFile.FileIdentity, count: Int, digest: Data)
    case pastBound(identity: LockedFile.FileIdentity)

    init(_ data: Data, identity: LockedFile.FileIdentity) {
      self = .bytes(
        identity: identity, count: data.count, digest: Data(SHA256.hash(data: data)))
    }
  }

  /// What this build issued that has not landed. Each save decides what to carry under the lock,
  /// after its own read. The store's serial queue is the only one that touches it, apart from the
  /// launch read, which seeds `seen` before any save is queued.
  ///
  /// What a save owes is tied to `seen`, the file as this build last knew it. A later save pays it
  /// only when its own read finds the file still in that state, so no other instance wrote in
  /// between. Otherwise the debt is dropped, and the save applies only its own change.
  ///
  /// A save that failed at its write knows the file as it read it. One that could not take the
  /// lock or read the file learned nothing, so `seen` stays the last state this build saw.
  ///
  /// A clear that failed is owed the same way. The next save that finds the file as the clear saw
  /// it clears it, then applies only the changes issued after the clear.
  struct Pending: Sendable {
    /// The newest change carried for each host. Nil removes the host's readable entries.
    var changes: [String: HSTSList.Entry?] = [:]

    /// A clear's write did not land.
    ///
    /// A clear writes an empty version 2 file, not none, so an older build finds a file it leaves
    /// alone instead of starting again at version 1.
    var clearsFile = false

    /// The kept-aside and staging copies a clear could not remove. A retry removes only these, so
    /// a copy kept aside after the clear survives it.
    var owedCopies: [URL] = []

    /// The file as this build last left it, or as its last read found it.
    var seen: FileState?

    /// Whether a save has anything to land beyond its own change.
    var owes: Bool { clearsFile || !owedCopies.isEmpty || !changes.isEmpty }

    /// Drops every debt, when another writer changed the file since this build last saw it.
    mutating func forgive() {
      changes = [:]
      clearsFile = false
      owedCopies = []
    }

    /// Adds `own` over the carried changes, then bounds them by the list's cap.
    ///
    /// Expired entries go. Past the cap, removals go first, so the store fails toward keeping a
    /// host HTTPS-only. Then the entries that expire soonest go, as the list prunes its own.
    mutating func carry(_ own: [String: HSTSList.Entry?], now: Date) {
      changes.merge(own) { $1 }
      changes = changes.filter { _, entry in entry.map { $0.expires > now } ?? true }

      guard changes.count > HSTSList.capacity else { return }

      let byExpiry = changes.map { (host: $0.key, expires: $0.value?.expires ?? .distantPast) }
        .sorted { ($0.expires, $0.host) < ($1.expires, $1.host) }

      for victim in byExpiry.prefix(changes.count - HSTSList.capacity) {
        changes.removeValue(forKey: victim.host)
      }
    }
  }

  /// A file this build reads, entry by entry.
  struct Contents: Sendable {
    var list = HSTSList()

    /// The bytes of each version 2 entry this build cannot read, in the file's order.
    var kept: [[UInt8]] = []

    /// The members this build does not know, inside `list` and at the top, as key and value bytes.
    var listMembers: [(key: [UInt8], value: [UInt8])] = []
    var topMembers: [(key: [UInt8], value: [UInt8])] = []

    /// A version 1 file that held an entry this build cannot read, to copy aside before it is
    /// written over.
    var damagedVersion1: [UInt8]?
  }

  static let currentVersion = 2

  /// The most bytes a read takes, apart from the queue's scan of a file past it. See `pastBound`
  /// for what happens to such a file. Version 2 holds at most 2,048 readable entries of under 200
  /// bytes, so this leaves room for the entries other builds keep.
  static let maxBytes = 4 << 20

  private static let logger = Logger(subsystem: "dev.uniterm.app", category: "hsts")

  let url: URL
  let now: @Sendable () -> Date

  /// Runs between the bounded read of a file past the bound and the scan of the rest of it. Tests
  /// replace the file there, as an older build writing without the lock could.
  var afterBoundedRead: (@Sendable () -> Void)? = nil

  private var directory: URL { url.deletingLastPathComponent() }
  private var base: String { url.deletingPathExtension().lastPathComponent }
  private var lockURL: URL { directory.appending(path: "\(base).lock") }
  private var staging: URL { URL(fileURLWithPath: url.path + AtomicFile.tempMarker + "aside") }
  private var keptCopies: KeptCopies { KeptCopies(directory: directory, base: base) }

  // MARK: Reading

  /// Reads the file without the lock. A write replaces the file whole, so a read sees one version
  /// of it. Anything that moves the file takes the lock and reads it again first.
  ///
  /// A file past the bound is judged from its start when `whole` is false, as at launch on the main
  /// thread. When `whole` is true, as on the queue, the rest of it is scanned in windows from the
  /// same open file. See `judgeWhole`.
  ///
  /// `identity` names the file the read judged, so a move aside can tell when the path holds
  /// another file since. It is nil when the read found no file or failed.
  func read(whole: Bool) -> (
    reading: Reading, state: FileState?, identity: LockedFile.FileIdentity?
  ) {
    do {
      return try LockedFile.withOpenFile(
        url, fail: { HSTSFileError(message: $0) },
        { identity, readAt in
          let data = try LockedFile.readBounded(readAt, maxBytes: Self.maxBytes)

          guard data.count > Self.maxBytes else {
            return (Self.parse([UInt8](data)), FileState(data, identity: identity), identity)
          }

          let state = FileState.pastBound(identity: identity)

          guard whole else { return (Self.pastBound([UInt8](data)), state, identity) }

          afterBoundedRead?()

          return (try Self.judgeWhole(readAt), state, identity)
        })
    } catch CocoaError.fileReadNoSuchFile {
      return (.missing, .missing, nil)
    } catch {
      return (.failed(String(describing: error)), nil, nil)
    }
  }

  /// What the start of a file past the bound proves, as the launch reads it.
  ///
  /// Every build writes `version` first. So a complete first member `version` that names a newer
  /// whole number shows a newer build's file, which stays untouched.
  ///
  /// Anything else is undecided, since the start alone cannot prove what the file is. Its version
  /// may come later. The queue decides it with `judgeWhole`.
  static func pastBound(_ prefix: [UInt8]) -> Reading {
    guard let first = PolicyFileScanner.leadingMembers(of: prefix).first,
      string(prefix[first.key]) == "version", first.value.upperBound < prefix.count,
      let version = wholeNumber(prefix[first.value]), version > currentVersion
    else { return .undecided }

    return .newer(version)
  }

  /// Judges a file past the bound from its top-level members, read in windows through `readAt`
  /// from the start. A newer version stays untouched. Everything else goes aside, versions 1 and 2
  /// included, since this build reads no entries past the bound. See `HSTSWholeScan` for what the
  /// scan checks.
  ///
  /// A file cut short while the scan runs is judged as the shorter file. A failed read throws, and
  /// the file stays untouched.
  static func judgeWhole(
    window: Int = HSTSWholeScan.window, _ readAt: LockedFile.ReadAt
  ) throws -> Reading {
    var scan = HSTSWholeScan()
    var offset = 0

    while true {
      let chunk = try readAt(offset, window)

      if chunk.isEmpty { break }

      offset += chunk.count

      guard scan.feed(chunk) else { break }
    }

    return scan.finish()
  }

  static func parse(_ bytes: [UInt8]) -> Reading {
    let members: [PolicyFileScanner.Member]

    do {
      members = try PolicyFileScanner.members(of: bytes)
    } catch {
      return .setAside("it is not a JSON object (\(error))")
    }

    var named: [String: PolicyFileScanner.Member] = [:]
    var contents = Contents()

    for member in members {
      guard let key = string(bytes[member.key]) else { return .setAside("a key cannot be read") }

      if key == "version" || key == "list" {
        guard named.updateValue(member, forKey: key) == nil else {
          return .setAside("it names \(key) twice")
        }
      } else {
        contents.topMembers.append((Array(bytes[member.key]), Array(bytes[member.value])))
      }
    }

    guard let versionMember = named["version"] else { return .setAside("it has no version") }

    guard let version = wholeNumber(bytes[versionMember.value]) else {
      return .setAside("its version is not a whole number above 0")
    }

    guard version <= currentVersion else { return .newer(version) }

    guard let listMember = named["list"], bytes[listMember.value.lowerBound] == UInt8(ascii: "{")
    else { return .setAside("its list is missing or is not an object") }

    let listBytes = Array(bytes[listMember.value])

    // The list's bytes already scanned as one value, so a second scan of them alone succeeds.
    guard let listMembers = try? PolicyFileScanner.members(of: listBytes) else {
      return .setAside("its list cannot be read")
    }

    var entriesMember: PolicyFileScanner.Member?

    for member in listMembers {
      guard let key = string(listBytes[member.key]) else {
        return .setAside("a key in its list cannot be read")
      }

      if key == "entries" {
        guard entriesMember == nil else { return .setAside("its list names entries twice") }

        entriesMember = member
      } else {
        contents.listMembers.append(
          (Array(listBytes[member.key]), Array(listBytes[member.value])))
      }
    }

    guard let entriesMember else { return .setAside("its list has no entries") }

    let entriesBytes = Array(listBytes[entriesMember.value])

    if version == 1 {
      guard entriesBytes.first == UInt8(ascii: "{"),
        let byHost = try? PolicyFileScanner.members(of: entriesBytes)
      else { return .setAside("its version 1 entries are not an object") }

      for member in byHost {
        if let host = string(entriesBytes[member.key]),
          let entry = readEntry(Array(entriesBytes[member.value]), host: host)
        {
          contents.list.add(host: entry.host, entry: entry.entry)
        } else {
          contents.damagedVersion1 = bytes
        }
      }

      return .readable(contents)
    }

    guard entriesBytes.first == UInt8(ascii: "["),
      let ranges = try? PolicyFileScanner.elements(
        of: 0..<entriesBytes.count, in: entriesBytes, named: "the entries")
    else { return .setAside("its entries are not an array") }

    for range in ranges {
      let entryBytes = Array(entriesBytes[range])

      if let entry = readEntry(entryBytes, host: nil) {
        contents.list.add(host: entry.host, entry: entry.entry)
      } else {
        contents.kept.append(entryBytes)
      }
    }

    return .readable(contents)
  }

  /// A version as a writer spells one: digits with no sign, fraction, exponent, or leading zero,
  /// above 0. Nil when it is not. A number past `Int` is `Int.max`, which is newer than any build.
  static func wholeNumber(_ digits: ArraySlice<UInt8>) -> Int? {
    guard let first = digits.first, (UInt8(ascii: "1")...UInt8(ascii: "9")).contains(first),
      digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
    else { return nil }

    return Int(String(decoding: digits, as: UTF8.self)) ?? Int.max
  }

  /// One entry, read strictly from its own bytes, or nil when this build cannot read it. An entry
  /// names exactly the fields this build knows, once each, with a string date, a real boolean, and
  /// a host in normal form. A version 1 entry takes its host from its key.
  static func readEntry(_ bytes: [UInt8], host keyHost: String?) -> (
    host: String, entry: HSTSList.Entry
  )? {
    guard bytes.first == UInt8(ascii: "{"),
      let members = try? PolicyFileScanner.members(of: bytes)
    else { return nil }

    var fields: [String: [UInt8]] = [:]

    for member in members {
      guard let key = string(bytes[member.key]),
        fields.updateValue(Array(bytes[member.value]), forKey: key) == nil
      else { return nil }
    }

    let known: Set<String> =
      keyHost == nil
      ? ["host", "expires", "includeSubDomains"] : ["expires", "includeSubDomains"]

    guard Set(fields.keys) == known,
      let host = keyHost ?? fields["host"].flatMap({ string($0[...]) }),
      isHost(host),
      let expiresText = fields["expires"].flatMap({ string($0[...]) }),
      let expires = try? Date(expiresText, strategy: .iso8601)
    else { return nil }

    let includeSubDomains: Bool

    switch fields["includeSubDomains"].map({ String(decoding: $0, as: UTF8.self) }) {
    case "true": includeSubDomains = true
    case "false": includeSubDomains = false
    default: return nil
    }

    return (host, HSTSList.Entry(expires: expires, includeSubDomains: includeSubDomains))
  }

  /// A host as this build writes one, in normal form. A damaged escape that leaves a control
  /// character or a replacement character fails it.
  private static func isHost(_ host: String) -> Bool {
    HSTSList.normalized(host) == host
  }

  /// The text of one JSON string token, or nil when it is not a string the strict reader takes.
  static func string(_ token: ArraySlice<UInt8>) -> String? {
    guard token.first == UInt8(ascii: "\"") else { return nil }

    return (try? JSONSerialization.jsonObject(with: Data(token), options: .fragmentsAllowed))
      as? String
  }

  // MARK: Changes

  /// Applies one change under the lock, with what `pending` still owes. A save reads the file again
  /// first and applies its own change to what the file holds then, so another instance's entries
  /// and its clear survive. See `Pending` for what a save carries.
  func apply(_ change: Change, pending: inout Pending) -> Outcome {
    var own: [String: HSTSList.Entry?] = [:]
    var clears = false

    switch change {
    case .set(let host, let entry):
      own.updateValue(entry, forKey: host)

    case .clear:
      // A clear erases everything issued before it, a clear still owed included.
      clears = true
      pending.forgive()

    case .reread:
      break
    }

    do {
      if clears || !own.isEmpty || pending.owes {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      }

      return try LockedFile.locked(
        at: lockURL, fail: { HSTSFileError(message: $0) },
        { clears ? clear(pending: &pending) : update(own, pending: &pending) })
    } catch {
      Self.logger.error("the HSTS list could not be saved: \(String(describing: error))")

      pending.carry(own, now: now())

      return Outcome(list: nil, done: false)
    }
  }

  /// Removes every kept-aside copy and any staging copy a crash left, then writes an empty file.
  /// Done only when each removal and the write succeeded.
  ///
  /// What failed is owed to the next save, tied to the file as this clear read it. A clear that
  /// could not read the file owes nothing, since no later save could tell that nobody wrote since.
  private func clear(pending: inout Pending) -> Outcome {
    // A clear removes the file whatever it holds, so it needs no scan past the bound.
    let (_, state, _) = read(whole: false)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    let leftovers = names.filter { $0.hasPrefix(url.lastPathComponent + AtomicFile.tempMarker) }

    let kept = removeCopies(keptCopies.files + leftovers.map { directory.appending(path: $0) })
    let data = Self.encode(Contents())
    var wrote = true

    do {
      try AtomicFile.write(data, to: url)

      pending.seen = writtenState(data)
    } catch {
      Self.logger.error("the HSTS list could not be emptied: \(String(describing: error))")

      wrote = false
      pending.seen = state
    }

    pending.clearsFile = !wrote
    pending.owedCopies = kept

    // Forgiving only stops a debt from being carried. This call's result is its own.
    if pending.seen == nil { pending.forgive() }

    return Outcome(list: HSTSList(), done: wrote && kept.isEmpty)
  }

  private func update(_ own: [String: HSTSList.Entry?], pending: inout Pending) -> Outcome {
    var (reading, state, judged) = read(whole: true)

    // An older build writes without the lock. When the path holds another file than the one just
    // judged, that file is read and judged instead, so a move aside never takes a file unread.
    if case .setAside = reading, !isAtPath(judged) {
      (reading, state, judged) = read(whole: true)
    }

    let unread: String?

    switch reading {
    case .failed(let reason): unread = reason

    // A whole read never leaves a file undecided. Should one, nothing is written over it.
    case .undecided: unread = "its version is not known"

    case .missing, .readable, .newer, .setAside: unread = nil
    }

    if let unread {
      Self.logger.error("the HSTS list could not be read: \(unread)")

      pending.carry(own, now: now())

      return Outcome(list: nil, done: false)
    }

    // A debt is paid only on the file this build last saw. Nobody wrote in between.
    if state == nil || state != pending.seen { pending.forgive() }

    if !pending.owedCopies.isEmpty { pending.owedCopies = removeCopies(pending.owedCopies) }

    var contents = Contents()
    var left = state

    // An owed clear erases the file it saw, whatever that file holds.
    if !pending.clearsFile {
      switch reading {
      case .missing, .failed, .undecided:
        break

      case .readable(let read):
        contents = read

      case .newer(let version):
        Self.logger.error("the HSTS list has version \(version), so it stays untouched")

        // Nothing can land beside a newer file, and the list in memory already holds every change.
        pending.changes = [:]
        pending.seen = state

        return Outcome(list: nil, done: false)

      case .setAside(let reason):
        let unchanged = isAtPath(judged)

        if !unchanged {
          Self.logger.error("the HSTS list changed while it was read, so it stays for now")
        }

        guard unchanged, moveAside(because: reason) else {
          pending.carry(own, now: now())
          pending.seen = state

          return Outcome(list: nil, done: false)
        }

        left = .missing
      }
    }

    contents.list.prune(now: now())

    let base = contents.list
    var changes = pending.changes

    changes.merge(own) { $1 }

    for (host, entry) in changes {
      contents.list.set(host: host, to: entry)
    }

    contents.list.prune(now: now())

    guard !changes.isEmpty || pending.clearsFile else {
      pending.seen = left

      return Outcome(list: contents.list, done: true)
    }

    let data = Self.encode(contents)
    var landed = true

    if let damaged = contents.damagedVersion1, !copyAside(damaged) {
      landed = false
    } else if data.count > Self.maxBytes {
      // A save never writes what its own reader would refuse.
      Self.logger.error("the HSTS list would pass \(Self.maxBytes) bytes, so it was not saved")
      landed = false
    } else {
      do {
        try AtomicFile.write(data, to: url)
      } catch {
        Self.logger.error("the HSTS list could not be written: \(String(describing: error))")
        landed = false
      }
    }

    guard landed else {
      pending.changes = [:]
      pending.carry(changes, now: now())
      pending.seen = left

      // The list follows what is still carried, after the cap, never a change that was dropped.
      var list = base

      for (host, entry) in pending.changes {
        list.set(host: host, to: entry)
      }

      list.prune(now: now())

      return Outcome(list: list, done: false)
    }

    pending.changes = [:]
    pending.clearsFile = false
    pending.seen = writtenState(data)

    return Outcome(list: contents.list, done: true)
  }

  /// Whether the path still holds the file a read judged, unchanged since it was opened.
  private func isAtPath(_ judged: LockedFile.FileIdentity?) -> Bool {
    judged != nil && LockedFile.identity(of: url) == judged
  }

  /// The state of the file this save just wrote. An older build writes without the lock, so the
  /// file at the path may already be another. Its digest then differs from `data`, and the state
  /// matches no later read, which only drops what a later save would carry.
  private func writtenState(_ data: Data) -> FileState? {
    guard let identity = LockedFile.identity(of: url) else { return nil }

    return FileState(data, identity: identity)
  }

  /// Removes each copy, and returns the ones still there. A copy already gone counts as removed.
  private func removeCopies(_ copies: [URL]) -> [URL] {
    copies.filter { copy in
      do {
        try FileManager.default.removeItem(at: copy)

        return false
      } catch CocoaError.fileNoSuchFile {
        return false
      } catch {
        Self.logger.error(
          "a kept-aside HSTS copy could not be removed: \(String(describing: error))")

        return true
      }
    }
  }

  /// Moves the file aside as the newest kept copy. The caller holds the lock and has just read the
  /// file again.
  private func moveAside(because reason: String) -> Bool {
    do {
      let kept = try keptCopies.keep(url)

      // The log line is the notice, so it names the copy in the clear.
      //
      // The path is the user's own file. Every reason is fixed text of this build's, never the
      // file's bytes. The log outlives Clear Website Data, and a damaged value can name a host.
      Self.logger.error(
        "the HSTS list was kept aside at \(kept.path, privacy: .public), since \(reason, privacy: .public), and a fresh list starts"
      )

      return true
    } catch {
      Self.logger.error(
        "the HSTS list could not be kept aside (\(String(describing: error))), so it stays")

      return false
    }
  }

  /// Copies a damaged version 1 file aside, unless a kept copy already holds the same bytes. An
  /// older build may write the same file again, and each conversion would otherwise add a copy.
  private func copyAside(_ bytes: [UInt8]) -> Bool {
    let data = Data(bytes)

    // Only a copy of the same size can hold the same bytes, so only those are read, and each read
    // is bounded like the file's own.
    for copy in keptCopies.files {
      let size = (try? FileManager.default.attributesOfItem(atPath: copy.path))?[.size] as? Int

      guard size == data.count else { continue }

      let held = try? LockedFile.readBounded(
        copy, maxBytes: Self.maxBytes, fail: { HSTSFileError(message: $0) })

      if held == data { return true }
    }

    do {
      try AtomicFile.write(data, to: staging)

      let kept = try keptCopies.keep(staging)

      Self.logger.error(
        "the HSTS list held unreadable version 1 entries, so it was copied to \(kept.path, privacy: .public)"
      )

      return true
    } catch {
      Self.logger.error(
        "a damaged HSTS list could not be copied aside (\(String(describing: error))), so it stays")

      return false
    }
  }

  // MARK: Writing

  static func encode(_ contents: Contents) -> Data {
    var entries: [[UInt8]] = []

    for host in contents.list.entries.keys.sorted() {
      for entry in contents.list.entries[host] ?? [] {
        entries.append(Array(encode(host: host, entry: entry).utf8))
      }
    }

    entries.append(contentsOf: contents.kept)

    var out = Array(#"{"version":\#(currentVersion),"list":{"entries":["#.utf8)

    for (index, entry) in entries.enumerated() {
      if index > 0 { out.append(UInt8(ascii: ",")) }

      out.append(contentsOf: entry)
    }

    out.append(UInt8(ascii: "]"))
    append(contents.listMembers, to: &out)
    out.append(UInt8(ascii: "}"))
    append(contents.topMembers, to: &out)
    out.append(UInt8(ascii: "}"))

    return Data(out)
  }

  private static func append(_ members: [(key: [UInt8], value: [UInt8])], to out: inout [UInt8]) {
    for member in members {
      out.append(UInt8(ascii: ","))
      out.append(contentsOf: member.key)
      out.append(UInt8(ascii: ":"))
      out.append(contentsOf: member.value)
    }
  }

  private static func encode(host: String, entry: HSTSList.Entry) -> String {
    let quoted =
      (try? JSONSerialization.data(
        withJSONObject: host, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
      .map { String(decoding: $0, as: UTF8.self) } ?? "\"\""

    return #"{"expires":"\#(entry.expires.formatted(.iso8601))","host":\#(quoted),"#
      + #""includeSubDomains":\#(entry.includeSubDomains)}"#
  }
}

struct HSTSFileError: Error, CustomStringConvertible {
  let message: String

  var description: String { message }
}
