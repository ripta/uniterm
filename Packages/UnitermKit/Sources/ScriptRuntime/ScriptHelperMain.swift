import CJanet
import ControllerPackage
import Darwin
import Foundation
import ScriptWire

/// The helper's entry point. The shipped command and the test helper both call it from a thin
/// `main`.
///
/// The `run` mode is `run [--allow CAP]... [--socket PATH] file.janet [arguments]`. The script runs
/// in this process, against the app that listens at the address. Its output, input, arguments,
/// working directory, and exit status are this process's own.
///
/// The `repl` mode is `repl --socket PATH`, which only the app starts. See `ScriptReplMain`.
///
/// The `open` mode asks the app to open files in panes. See `ScriptOpenCommand`.
///
/// The `ask` mode shows the user a form and prints the answer. See `ScriptAskCommand`.
public enum ScriptHelperMain {
  /// Exit statuses follow sysexits.h where one fits.
  public enum Exit {
    public static let ok: Int32 = 0
    public static let scriptFailed: Int32 = 1
    public static let usage: Int32 = 64
    public static let dataError: Int32 = 65
    public static let noInput: Int32 = 66
    public static let unavailable: Int32 = 69

    /// `uniterm ask`: the user cancelled the form or closed it.
    public static let cancelled: Int32 = 3

    /// `uniterm ask`: the form ended before the user answered it.
    public static let formEnded: Int32 = 4

    /// `uniterm ask`: uniterm holds as many forms from this program as it may. The caller may try
    /// again once one ends.
    public static let busy: Int32 = 75

    /// `uniterm open` and `uniterm ask`: the program's budget is spent. It refills over time, so
    /// the caller may try again later. No other outcome uses this status, so a script that waits
    /// for a refill never mistakes it for a full pane. Sysexits names nothing for it, and the
    /// number follows the memory limit's.
    public static let rateLimited: Int32 = 80

    /// The app was reached and refused the run: strict mode, a rejected review, a denial, or a
    /// power the file did not declare. A caller that retries on `unavailable` must not retry this.
    public static let refused: Int32 = 77
    public static let protocolMismatch: Int32 = 70
    public static let connectionLost: Int32 = 74
    public static let notBundleCommand: Int32 = 78

    /// A script that took more memory than the cap. Sysexits names nothing for it.
    public static let memoryLimit = Int32(UNITERM_JANET_EXIT_MEMORY_LIMIT)

    /// A run that Ctrl-C stopped, as a shell reports a process that died of SIGINT.
    public static let interrupted = Int32(UNITERM_JANET_EXIT_INTERRUPTED)
  }

  /// Makes the allocator's cap smaller, so a test reaches it with a small script. Debug builds only,
  /// since a cap is not a setting. It takes a number of bytes.
  static let memoryCapFlag = "--memory-cap"

  /// Whether the command insists on being the one inside a uniterm bundle.
  public enum Identity: Sendable {
    /// The shipped command. It refuses to run from anywhere but the bundle's own path.
    case bundle

    /// The package tests' twin, which SwiftPM builds outside any bundle. Only its own `main`
    /// chooses this, so nothing a user sets can turn the check off.
    case unchecked
  }

  /// The environment variable that names the address when no flag does. A test instance has an
  /// address of its own, and this is how a test points the command at it.
  public static let addressVariable = "UNITERM_SOCKET"

  static var usageText: String {
    let grantable = ScriptCapabilities.grantable.joined(separator: ", ")
    let always = ScriptCapabilities.alwaysAllowed.joined(separator: ", ")

    return """
      usage: uniterm run [--allow CAPABILITY]... [--socket PATH] file.janet [argument...]
             uniterm run [--allow CAPABILITY]... [--socket PATH] package [argument...]
             uniterm lint file.janet
             uniterm open [--socket PATH] [--] path...
             uniterm ask --help
             uniterm controller --help

      Runs a Janet script against the running uniterm. Given a controller package's folder, it
      reads the package with your own access and sends the bytes to uniterm. uniterm verifies them,
      and a Janet entry runs from those same bytes. A native entry runs from a verified copy that
      uniterm writes from them. Each --allow must name a capability the package's controller.json
      declares.

      A file whose first form is (declare-permissions ...) declares the powers it needs. uniterm
      shows them for review, then runs its own copy of the file with no import of any other file.
      Each --allow must name a capability the declaration lists.

      A file that declares nothing is refused while uniterm's Scripts and programs setting is
      Strict, which is the default. In Unsafe mode, uniterm asks you about it each time before it
      runs.

        --allow CAPABILITY  let the script use a capability. Repeat it to allow more. The
                            names are Janet's own, and each is denied by default.
        --socket PATH       connect to the uniterm at PATH, which wins over UNITERM_SOCKET.
        -h, --help          show this text.

      Capabilities that --allow can grant:
        \(grantable)

      Capabilities every script has, which --allow refuses because it would grant nothing:
        \(always)

      The script reads its arguments with (dyn :args), its own path first.
      """
  }

  /// The command as a process starts it. Call it from `main`.
  ///
  /// An argument that is not valid UTF-8 is refused. `CommandLine.arguments` would repair it into
  /// text that can name another file.
  public static func main(identity: Identity = .bundle) -> Int32 {
    var arguments: [String] = []

    for (index, bytes) in LoaderScrub.currentArguments().enumerated() {
      guard let argument = String(validating: bytes, as: UTF8.self) else {
        // The first argument is the path the command was run by.
        if index == 0 {
          return fail(ScriptCommandLocation.pathNotUTF8Message, status: Exit.notBundleCommand)
        }

        return fail(
          "argument \(index) is not valid UTF-8, so uniterm cannot name what it means. If it is a "
            + "path, rename the part of the path that is not.",
          status: Exit.usage)
      }

      arguments.append(argument)
    }

    return run(arguments: arguments, identity: identity)
  }

  public static func run(
    arguments: [String], identity: Identity = .bundle,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Int32 {
    if identity == .bundle,
      let refusal = ScriptCommandLocation.refusal(for: ScriptCommandLocation.currentExecutable())
    {
      return fail(refusal, status: Exit.notBundleCommand)
    }

    if arguments.dropFirst().first == "repl" {
      return ScriptReplMain.run(arguments: Array(arguments.dropFirst(2)))
    }

    if arguments.dropFirst().first == "lint" {
      return ScriptLintCommand.run(arguments: Array(arguments.dropFirst(2)))
    }

    if arguments.dropFirst().first == "open" {
      return ScriptOpenCommand.run(
        arguments: Array(arguments.dropFirst(2)), environment: environment)
    }

    if arguments.dropFirst().first == "ask" {
      return ScriptAskCommand.run(
        arguments: Array(arguments.dropFirst(2)), environment: environment)
    }

    if arguments.dropFirst().first == "controller" {
      return ControllerCommands.run(
        arguments: Array(arguments.dropFirst(2)), environment: environment)
    }

    #if DEBUG
      var arguments = arguments

      if let refusal = takeMemoryCap(from: &arguments) {
        return fail(refusal, status: Exit.usage)
      }
    #endif

    let invocation: Invocation

    switch Invocation.parse(Array(arguments.dropFirst())) {
    case .help:
      print(usageText)

      return Exit.ok

    case .usage(let problem):
      return fail("\(problem)\n\(usageText)", status: Exit.usage)

    case .run(let parsed):
      invocation = parsed
    }

    let denied: UInt32

    do {
      denied = try ScriptCapabilities.denied(granting: invocation.allowed)
    } catch {
      return fail("\(error)", status: Exit.usage)
    }

    let address: Address

    do {
      address = try Address.resolve(socket: invocation.socket, environment: environment)
    } catch {
      return fail("\(error)", status: Exit.unavailable)
    }

    if ControllerCommands.isPackage(invocation.script) {
      return ControllerCommands.runJanet(
        package: invocation.script, allowed: invocation.allowed, denied: denied,
        arguments: invocation.arguments, address: address, environment: environment)
    }

    let source: ScriptSource

    do {
      source = try readSource(at: invocation.script)
    } catch {
      return fail(
        "cannot read \(invocation.script): \(error.localizedDescription)", status: Exit.noInput)
    }

    switch DeclaredScript.read(source.bytes) {
    case .declared(let declaration):
      return DeclaredFileCommands.run(
        script: invocation.script, source: source, declaration: declaration,
        allowed: invocation.allowed, denied: denied, arguments: invocation.arguments,
        address: address)

    case .invalid(let text):
      return fail("\(invocation.script): \(text)", status: Exit.dataError)

    case .undeclared:
      break
    }

    let name = URL(fileURLWithPath: invocation.script).lastPathComponent
    let session: ScriptSession

    do {
      session = try ScriptSession.openUndeclared(
        path: address.path, begin: UndeclaredBegin(name: name, capabilities: invocation.allowed))
    } catch {
      return connectionFailure(error, address: address)
    }

    uniterm_janet_block_sigint()

    let watchdog = ScriptWatchdog.start(
      reading: session, onStop: { uniterm_janet_request_interrupt() },
      onHangup: { ScriptSession.endHelper(ScriptSession.appQuitText, flushingOutput: false) })

    defer {
      watchdog.finish()
      session.close()
    }

    let script = [invocation.script] + invocation.arguments

    uniterm_janet_enable_run_sigint()

    guard
      let failure = ScriptVM.run(
        name: name, source: source.bytes, session: session, sandbox: denied, arguments: script)
    else { return Exit.ok }

    return fail(
      failure.description,
      status: failure.kind == .interrupted ? Exit.interrupted : Exit.scriptFailed)
  }

  /// Reads a script until end of file, once. A pipe, such as process substitution names, has no
  /// size to ask for up front, so the read cannot be one whole-file call. It stops past the same
  /// cap a declared file has, on every read.
  ///
  /// The kind of file is asked of the descriptor that was read, never of the path again, so a
  /// path swapped after the read cannot change what was learned. A declared file that turns out
  /// not to be a regular file is refused from this answer.
  static func readSource(at path: String) throws -> ScriptSource {
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))

    defer { try? handle.close() }

    var info = stat()
    let isRegularFile = fstat(handle.fileDescriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    var data = Data()

    while let chunk = try handle.read(upToCount: 1 << 16), !chunk.isEmpty {
      data.append(chunk)

      if data.count > DeclaredFileBytes.maxBytes {
        throw ScriptReadError.tooLarge(DeclaredFileBytes.maxBytes)
      }
    }

    return ScriptSource(bytes: data, isRegularFile: isRegularFile)
  }

  #if DEBUG
    /// Removes `--memory-cap BYTES` when it comes right after `run`, so a script's own arguments
    /// never carry it. Returns a message when the value is not a positive number.
    static func takeMemoryCap(from arguments: inout [String]) -> String? {
      guard arguments.count > 1, arguments[1] == "run", arguments.count > 2,
        arguments[2] == memoryCapFlag
      else { return nil }

      guard arguments.count > 3, let bytes = UInt64(arguments[3]), bytes > 0 else {
        return "\(memoryCapFlag) needs a number of bytes"
      }

      arguments.removeSubrange(2...3)
      uniterm_janet_set_memory_cap(bytes)

      return nil
    }
  #endif

  /// The message and exit status for a connection that did not open, or a run the app refused.
  static func connectionFailure(_ error: any Error, address: Address) -> Int32 {
    switch error {
    case WireError.versionMismatch(let found, let expected):
      return fail(
        ScriptProtocol.versionMismatchText(program: expected, uniterm: found),
        status: Exit.protocolMismatch)

    case WireError.notRecognized(let text):
      return fail(text, status: Exit.protocolMismatch)

    case WireError.io(let code) where Address.meansNobodyListens(code):
      return fail(Address.unreachableText(address), status: Exit.unavailable)

    case WireError.io(let code):
      return fail(
        "cannot reach uniterm at \(address.path): \(String(cString: strerror(code)))",
        status: Exit.unavailable)

    case WireError.closed:
      return fail(
        "uniterm at \(address.path) closed the connection before the script began",
        status: Exit.unavailable)

    case ScriptSessionError.failed(_, let text):
      return fail(text, status: Exit.refused)

    case ScriptSessionError.foreignSocket(let path):
      return fail("the socket at \(path) belongs to another user", status: Exit.unavailable)

    default:
      return fail(
        "cannot talk to uniterm at \(address.path): \(scriptWireText(error))",
        status: Exit.unavailable)
    }
  }

  static func fail(_ message: String, status: Int32) -> Int32 {
    _ = writeAll(Data((message + "\n").utf8), to: STDERR_FILENO)

    return status
  }

  /// Writes every byte to `descriptor` with POSIX `write`, which reports a closed pipe as an error
  /// code. `FileHandle.write` raises an Objective-C exception for it, and that ends the process
  /// with an abort when SIGPIPE is ignored. Returns the error code, or nil when all was written.
  static func writeAll(_ data: Data, to descriptor: Int32) -> Int32? {
    var offset = 0

    while offset < data.count {
      let written = data.withUnsafeBytes { buffer in
        write(descriptor, buffer.baseAddress! + offset, data.count - offset)
      }

      if written < 0 {
        if errno == EINTR { continue }

        return errno
      }

      offset += written
    }

    return nil
  }

  /// Where the command connects.
  struct Address: Equatable {
    let path: String

    /// Which input named the path. The error for an unreachable address says where it came from.
    let source: Source

    enum Source: Equatable {
      case flag
      case variable
      case wellKnown
    }

    /// True for the well-known address, which the command checks before it connects.
    var isWellKnown: Bool { source == .wellKnown }

    struct NotFound: Error, CustomStringConvertible {
      let text: String

      var description: String { text }
    }

    /// The flag wins over the environment, and the environment wins over the well-known address.
    /// An empty value counts as not set. The well-known address comes from the home folder in the
    /// user database, never from `HOME`.
    static func resolve(
      socket flag: String?, environment: [String: String],
      home: String? = ScriptAddress.homeDirectory(),
      variableBytes: [UInt8]? = Address.processVariableBytes()
    ) throws -> Address {
      if let flag, !flag.isEmpty { return Address(path: flag, source: .flag) }

      // `environment` holds the value as text, where one that is not valid UTF-8 has been repaired
      // into another address.
      if let variableBytes, String(validating: variableBytes, as: UTF8.self) == nil {
        throw NotFound(
          text:
            "\(ScriptHelperMain.addressVariable) is not valid UTF-8, so uniterm cannot name the "
            + "socket. Unset it, or use --socket PATH.")
      }

      if let variable = environment[ScriptHelperMain.addressVariable], !variable.isEmpty {
        return Address(path: variable, source: .variable)
      }

      guard let home else {
        throw NotFound(text: "cannot find your home folder, so cannot find uniterm")
      }

      let path = ScriptAddress.wellKnownPath(home: home)

      // A missing file, another user's file, or a link says there is no app. The command never
      // connects to any of them.
      guard ScriptAddress.isOwnSocket(path: path) else {
        throw NotFound(text: unreachableText(Address(path: path, source: .wellKnown)))
      }

      return Address(path: path, source: .wellKnown)
    }

    static func processVariableBytes() -> [UInt8]? {
      getenv(ScriptHelperMain.addressVariable).map { pointer in
        UnsafeRawBufferPointer(start: pointer, count: strlen(pointer)).map { $0 }
      }
    }

    /// True for the errors that mean no process listens at the address.
    static func meansNobodyListens(_ code: Int32) -> Bool {
      code == ENOENT || code == ECONNREFUSED || code == ENOTDIR
    }

    /// An address from `UNITERM_SOCKET` is the one the pane's own uniterm set, so the text says
    /// that uniterm may have quit or run without scripting. It never suggests clearing the
    /// variable, which would send the command to a different uniterm without saying so.
    static func unreachableText(_ address: Address) -> String {
      switch address.source {
      case .variable:
        return
          "no uniterm is reachable at \(address.path), the address in "
          + "\(ScriptHelperMain.addressVariable). "
          + "The uniterm that set it may have quit or be running without scripting. "
          + "Use --socket PATH to reach another uniterm."

      case .flag, .wellKnown:
        return "no uniterm is reachable at \(address.path). Start uniterm and run the script again."
      }
    }
  }

  struct Invocation: Equatable {
    var allowed: [String] = []
    var socket: String?
    var script = ""
    var arguments: [String] = []

    enum Parsed: Equatable {
      case run(Invocation)
      case help
      case usage(String)
    }

    /// Everything after the script's file belongs to the script.
    static func parse(_ arguments: [String]) -> Parsed {
      guard let first = arguments.first else { return .usage("a command is needed") }

      if first == "-h" || first == "--help" { return .help }

      guard first == "run" else { return .usage("unknown command \"\(first)\"") }

      var invocation = Invocation()
      var index = 1

      while index < arguments.count {
        let argument = arguments[index]

        switch argument {
        case "-h", "--help":
          return .help

        case "--allow", "--socket":
          guard index + 1 < arguments.count else { return .usage("\(argument) needs a value") }

          let value = arguments[index + 1]

          if argument == "--allow" {
            invocation.allowed.append(value)
          } else {
            invocation.socket = value
          }

          index += 2

        default:
          guard !argument.hasPrefix("-") else {
            return .usage("unknown option \(argument)")
          }

          invocation.script = argument
          invocation.arguments = Array(arguments[(index + 1)...])

          return .run(invocation)
        }
      }

      return .usage("a script file is needed")
    }
  }
}

/// What one read of a script gave: its bytes, and whether the descriptor they came from is a
/// regular file.
struct ScriptSource {
  let bytes: Data
  let isRegularFile: Bool
}

/// Why a script could not be read.
enum ScriptReadError: LocalizedError {
  case tooLarge(Int)

  var errorDescription: String? {
    switch self {
    case .tooLarge(let limit): return "the script is larger than \(limit) bytes"
    }
  }
}
