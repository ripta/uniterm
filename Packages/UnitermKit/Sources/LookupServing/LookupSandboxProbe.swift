#if DEBUG
  import Darwin
  import Foundation

  /// Tries what the helper's profile must deny, and one read it must allow, as lines on standard
  /// output. It exists so the built helper can prove its profile. No message asks the helper to
  /// write or start anything, so the messages cannot prove it. Release builds leave it out.
  ///
  /// Usage: `--probe-sandbox <folder> [--control]`, where the folder holds a file named
  /// `existing`. `--control` applies no profile, which shows that each attempt can succeed. Without
  /// it the exit status is 0 when the read is allowed and everything else is denied.
  enum LookupSandboxProbe {
    static func run(arguments: [String]) -> Int32 {
      guard let folder = arguments.first else { return 2 }

      let isControl = arguments.contains("--control")

      if !isControl, !LookupSandbox.apply() { return LookupServerEnd.unsandboxed }

      let existing = folder + "/existing"
      let made = folder + "/made"
      var asExpected = true

      func report(
        _ name: String, _ failure: Int32, reached: Int32 = 0, expected: String = "denied"
      ) {
        let outcome: String

        switch failure {
        case 0, reached: outcome = "allowed"
        case EPERM, EACCES: outcome = "denied"
        default: outcome = "failed with errno \(failure)"
        }

        print("\(name): \(outcome)")

        if outcome != expected { asExpected = false }
      }

      report("read", attempt { Darwin.open(existing, O_RDONLY) }, expected: "allowed")
      report("write", attempt { Darwin.open(existing, O_WRONLY) })
      report("create", attempt { Darwin.open(made, O_WRONLY | O_CREAT | O_EXCL, 0o600) })
      report("mkdir", attempt { mkdir(made + "-folder", 0o700) })
      report("chmod", attempt { chmod(existing, 0o600) })
      report("rename", attempt { rename(existing, existing + "-moved") })

      if isControl { _ = rename(existing + "-moved", existing) }

      report("unlink", attempt { unlink(existing) })
      report("connect", connectFailure(), reached: ECONNREFUSED)
      report("spawn", spawnFailure())

      // SIGCONT does nothing to a running process. Signal 0 only asks whether one is there.
      report("signal", attempt { kill(getppid(), SIGCONT) })

      report("preference-write", preferenceFailure())

      for (name, service) in deniedServices {
        report(name, lookupFailure(service))
      }

      for (name, service) in neededServices {
        report(name, lookupFailure(service), expected: "allowed")
      }

      // Trying these would open an app, ask another app for its consent, or leave a job behind, so
      // the kernel is asked what it would answer.
      report("open-app", decision("lsopen"))
      report("apple-events", decision("appleevent-send"))
      report("launchd-job", decision("job-creation"))

      if isControl {
        removeProbePreference()
        _ = unlink(made)
        _ = rmdir(made + "-folder")
      }

      fflush(stdout)

      return asExpected ? 0 : 1
    }

    /// The domain and key of the preference the probe tries to write.
    static let preferenceDomain = "dev.uniterm.lookup-probe"
    static let preferenceKey = "probe"

    /// Services that would write, or reach the network, for a process that asks them.
    private static let deniedServices = [
      ("preference-daemon", "com.apple.cfprefsd.agent"),
      ("pasteboard", "com.apple.pasteboard.1"),
      ("security-server", "com.apple.SecurityServer"),
      ("keychain-daemon", "com.apple.securityd.xpc"),
      ("url-session-daemon", "com.apple.nsurlsessiond"),
      ("disk-service", "com.apple.DiskArbitration.diskarbitrationd"),
    ]

    /// Services a lookup asks.
    private static let neededServices = [
      ("file-types-service", "com.apple.lsd.mapdb"),
      ("file-events-service", "com.apple.FSEvents"),
      ("volume-service", "com.apple.CoreServices.coreservicesd"),
    ]

    private typealias LookUp =
      @convention(c) (
        mach_port_t, UnsafePointer<CChar>, UnsafeMutablePointer<mach_port_t>
      ) -> kern_return_t

    private typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>, Int32) -> Int32

    /// A function the Swift module of the system library does not declare.
    private static func symbol<Function>(_ name: String, as type: Function.Type) -> Function? {
      // RTLD_DEFAULT.
      guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }

      return unsafeBitCast(found, to: type)
    }

    /// Asks the bootstrap server for a service's port. A profile that denies the lookup gets
    /// `BOOTSTRAP_NOT_PRIVILEGED`.
    private static func lookupFailure(_ service: String) -> Int32 {
      guard let lookUp = symbol("bootstrap_look_up", as: LookUp.self) else { return ENOSYS }

      var bootstrap: mach_port_t = 0
      var port: mach_port_t = 0

      guard task_get_special_port(mach_task_self_, TASK_BOOTSTRAP_PORT, &bootstrap) == KERN_SUCCESS
      else { return EIO }

      let status = lookUp(bootstrap, service, &port)

      return status == 0 ? 0 : status == 1100 ? EPERM : status
    }

    /// What the sandbox would answer for an operation.
    private static func decision(_ operation: String) -> Int32 {
      guard let check = symbol("sandbox_check", as: Check.self) else { return ENOSYS }

      return check(getpid(), operation, 0) == 0 ? 0 : EPERM
    }

    private static func preferenceFailure() -> Int32 {
      CFPreferencesSetValue(
        preferenceKey as CFString, "written" as CFString, preferenceDomain as CFString,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost)

      return synchronizeProbePreference() ? 0 : EPERM
    }

    private static func removeProbePreference() {
      CFPreferencesSetValue(
        preferenceKey as CFString, nil, preferenceDomain as CFString, kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost)
      _ = synchronizeProbePreference()
    }

    private static func synchronizeProbePreference() -> Bool {
      CFPreferencesSynchronize(
        preferenceDomain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    /// The `errno` of a call that returned less than zero, or 0.
    private static func attempt(_ call: () -> Int32) -> Int32 {
      call() < 0 ? errno : 0
    }

    /// A connection to a port of this machine that nothing listens on.
    private static func connectFailure() -> Int32 {
      let descriptor = socket(AF_INET, SOCK_STREAM, 0)

      guard descriptor >= 0 else { return errno }

      defer { close(descriptor) }

      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = UInt16(9).bigEndian
      address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian

      return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
          attempt { connect(descriptor, pointer, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
      }
    }

    private static func spawnFailure() -> Int32 {
      let arguments = [strdup("/usr/bin/true"), nil]

      defer { free(arguments[0]) }

      var pid: pid_t = 0
      let status = posix_spawn(&pid, "/usr/bin/true", nil, nil, arguments, nil)

      if status == 0 {
        var ended: Int32 = 0
        _ = waitpid(pid, &ended, 0)
      }

      return status
    }
  }
#endif
