import CLookupSandbox

/// The read-only profile the lookup helper runs under.
///
/// Reading is allowed. Writing, preferences, the network, and every way to start a program or to
/// act on another process are denied. A network share is still read, since the kernel does its
/// traffic.
///
/// A system service would write, or reach the network, for any process that asks it, so no service
/// can be looked up but the three that lookups need: the file events daemon for a folder watch,
/// Launch Services' type database for a file type, and Core Services' daemon to follow a bookmark
/// to a volume other than the data volume.
///
/// The profile allows every other operation. One that denied by default would have to name each
/// thing a lookup does, and those differ between macOS releases.
public enum LookupSandbox {
  public static let profile = """
    (version 1)
    (allow default)
    (deny file-write*)
    (deny user-preference-write)
    (deny network*)
    (deny process-exec*)
    (deny process-fork)
    (deny lsopen)
    (deny appleevent-send)
    (deny job-creation)
    (deny signal)
    (allow signal (target self))
    (deny mach-lookup)
    (allow mach-lookup
      (global-name "com.apple.CoreServices.coreservicesd")
      (global-name "com.apple.FSEvents")
      (global-name "com.apple.lsd.mapdb"))
    """

  /// Returns false when the profile could not be applied. The process must then serve nothing.
  public static func apply() -> Bool {
    uniterm_sandbox_apply(profile) == 0
  }
}
