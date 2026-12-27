import CJanet
import ControllerPackage
import CryptoKit
import Darwin
import Foundation
import ScriptWire
import SourceAccess

/// The command's controller modes: running a Janet or a native controller package, and signing
/// one.
///
/// A run reads the package first, once, with the invoker's own access, so the app never opens a path
/// the program chose. The command sends the bytes. The app authenticates this command and checks
/// each file's bytes against the digests the descriptor lists. A Janet entry then runs from the
/// bytes the command read, once the version the app admits is the digest of the descriptor it sent.
/// A native entry runs from a snapshot the app wrote from the same bytes. Nothing of the package
/// runs before the app admits it. The command keeps its own standard streams, signals, working
/// directory, and exit status throughout.
enum ControllerCommands {
  static var usageText: String {
    """
    usage: uniterm controller run [--socket PATH] package [argument...]
           uniterm controller sign --key NAME package|file.janet
           uniterm controller keygen NAME

    run      runs a package's native entry, from uniterm's verified copy of the package. The copy is
             made from the bytes this command reads, so the package is read with your own access.
    sign     signs a package's controller.json with the key NAME in your login Keychain, and
             writes controller.sig. Given a script file instead, it signs the file's exact bytes
             and writes file.janet.sig beside it. The file must declare an :id in its
             (declare-permissions ...) form. A missing key is an error. No other key signs in its
             place.
    keygen   makes a new signing key NAME in your login Keychain. It never replaces a key.

    A package with a Janet entry runs with uniterm run instead: uniterm run [--allow CAPABILITY]...
    package [argument...].
    """
  }

  /// Variables that make dyld load code the package does not hold.
  ///
  /// With System Integrity Protection on, dyld drops them from the bundle's command before it
  /// runs. With it off, or in a command built without the hardened runtime, such as the package
  /// tests' helper, they stay. `LoaderScrub` then removes them by re-exec when the command starts,
  /// so no run reads one. The native entry's environment is filtered here as well.
  ///
  /// `__XPC_DYLD_` variables are not among them. dyld never reads them. launchd turns them into
  /// dyld variables only for an XPC service it starts, and Xcode sets them for an app under test,
  /// whose terminals pass them on.
  static func loaderVariables(in environment: [String: String]) -> [String] {
    environment.keys.filter { $0.hasPrefix("DYLD_") }.sorted()
  }

  /// True when `path` is a folder, which `uniterm run` takes as a package.
  static func isPackage(_ path: String) -> Bool {
    var isFolder: ObjCBool = false

    return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
      && isFolder.boolValue
  }

  /// What the command says when it cannot read a package. The read refuses a link, a special file,
  /// and a file the descriptor does not list, by name, before any byte goes to the app.
  private static func unreadable(_ package: String, _ error: any Error) -> Int32 {
    ScriptHelperMain.fail(
      "cannot read the package \(package): \(error)", status: ScriptHelperMain.Exit.noInput)
  }

  /// A package the app admitted, with the bytes the command read and sent.
  private struct Sent {
    let session: ScriptSession
    let contents: PackageContents
    let snapshot: String?
  }

  /// A run that ended before it started, with the exit status the command returns.
  private struct Stopped: Error {
    let status: Int32
  }

  /// Reads the package, sends it, and returns the admitted session. The admitted version must be
  /// the SHA-256 of the descriptor this command sent, or the run does not start.
  private static func send(
    package: String, entry: ControllerBegin.Entry, capabilities: [String],
    address: ScriptHelperMain.Address, reading: RealPath.Reader = RealPath.system
  ) -> Result<Sent, Stopped> {
    let resolved: String

    switch RealPath.of(package, reading: reading) {
    case .path(let found):
      resolved = found

    case .notUTF8:
      let refusal = InputFile.notUTF8(package)

      return .failure(
        Stopped(status: ScriptHelperMain.fail(refusal.text, status: refusal.status)))

    case .failed:
      return .failure(
        Stopped(
          status: ScriptHelperMain.fail(
            "cannot find the package \(package)", status: ScriptHelperMain.Exit.noInput)))
    }

    let contents: PackageContents

    do {
      contents = try PackageSource.read(at: resolved)
    } catch {
      return .failure(Stopped(status: unreadable(package, error)))
    }

    let opened: (session: ScriptSession, snapshot: String?, version: Data)

    do {
      opened = try ScriptSession.openController(
        path: address.path, begin: contents.begin(entry: entry, capabilities: capabilities),
        segments: contents.segments)
    } catch {
      return .failure(Stopped(status: ScriptHelperMain.connectionFailure(error, address: address)))
    }

    guard opened.version == contents.version else {
      opened.session.close()

      return .failure(
        Stopped(
          status: ScriptHelperMain.fail(
            "uniterm admitted a different version of the controller than this command sent, so "
              + "the run was not started.",
            status: ScriptHelperMain.Exit.unavailable)))
    }

    return .success(Sent(session: opened.session, contents: contents, snapshot: opened.snapshot))
  }

  /// `uniterm run` with a package: the Janet entry runs in this process's VM, once admitted.
  static func runJanet(
    package: String, allowed: [String], denied: UInt32, arguments: [String],
    address: ScriptHelperMain.Address, environment: [String: String],
    reading: RealPath.Reader = RealPath.system
  ) -> Int32 {
    let sent: Sent

    switch send(
      package: package, entry: .janet, capabilities: allowed, address: address, reading: reading)
    {
    case .failure(let stopped): return stopped.status
    case .success(let made): sent = made
    }

    let session = sent.session
    let descriptor = sent.contents.descriptor

    guard descriptor.entryKind == .janet else {
      session.close()

      return ScriptHelperMain.fail(
        "the package's entry is not Janet", status: ScriptHelperMain.Exit.unavailable)
    }

    uniterm_janet_block_sigint()

    let watchdog = ScriptWatchdog.start(
      reading: session, onStop: { uniterm_janet_request_interrupt() },
      onHangup: { ScriptSession.endHelper(ScriptSession.appQuitText, flushingOutput: false) })

    defer {
      watchdog.finish()
      session.close()
    }

    uniterm_janet_enable_run_sigint()

    let entry = descriptor.entryPath

    guard
      let failure = ScriptVM.runPackage(
        name: entry, entry: entry, files: sent.contents.files, session: session, sandbox: denied,
        arguments: [package] + arguments)
    else { return ScriptHelperMain.Exit.ok }

    return ScriptHelperMain.fail(
      failure.description,
      status: failure.kind == .interrupted
        ? ScriptHelperMain.Exit.interrupted : ScriptHelperMain.Exit.scriptFailed)
  }

  /// `uniterm controller ...`.
  static func run(
    arguments: [String], environment: [String: String],
    keys: any ControllerKeyStore = KeychainKeyStore()
  ) -> Int32 {
    switch arguments.first {
    case "run": return runNative(Array(arguments.dropFirst()), environment: environment)
    case "sign": return sign(Array(arguments.dropFirst()), keys: keys)
    case "keygen": return keygen(Array(arguments.dropFirst()), keys: keys)
    case "-h", "--help", nil:
      print(usageText)

      return arguments.isEmpty ? ScriptHelperMain.Exit.usage : ScriptHelperMain.Exit.ok
    default:
      return ScriptHelperMain.fail(
        "unknown controller command \"\(arguments[0])\"\n\(usageText)",
        status: ScriptHelperMain.Exit.usage)
    }
  }

  /// Asks the app to admit the native run, then execs the snapshot's entry in this process. The
  /// entry inherits this process's terminal, so the pane it runs in is the one the command ran in.
  private static func runNative(_ arguments: [String], environment: [String: String]) -> Int32 {
    var socket: String?
    var rest = arguments

    while let first = rest.first, first.hasPrefix("-") {
      guard first == "--socket", rest.count > 1 else {
        return ScriptHelperMain.fail(
          "unknown option \(first)\n\(usageText)", status: ScriptHelperMain.Exit.usage)
      }

      socket = rest[1]
      rest.removeFirst(2)
    }

    guard let package = rest.first else {
      return ScriptHelperMain.fail(
        "a package is needed\n\(usageText)", status: ScriptHelperMain.Exit.usage)
    }

    let address: ScriptHelperMain.Address

    do {
      address = try ScriptHelperMain.Address.resolve(socket: socket, environment: environment)
    } catch {
      return ScriptHelperMain.fail("\(error)", status: ScriptHelperMain.Exit.unavailable)
    }

    let sent: Sent

    switch send(package: package, entry: .native, capabilities: [], address: address) {
    case .failure(let stopped): return stopped.status
    case .success(let made): sent = made
    }

    defer { sent.session.close() }

    guard let snapshot = sent.snapshot else {
      return ScriptHelperMain.fail(
        "uniterm admitted the native controller without a copy to run, so the run was not started.",
        status: ScriptHelperMain.Exit.unavailable)
    }

    let descriptor: ControllerDescriptor

    do {
      descriptor = try ControllerSnapshot.load(at: snapshot, version: sent.contents.version)
        .descriptor
    } catch {
      return ScriptHelperMain.fail(
        "uniterm's copy of the controller did not verify: \(error)",
        status: ScriptHelperMain.Exit.unavailable)
    }

    guard descriptor.entryKind == .native else {
      return ScriptHelperMain.fail(
        "the package's entry is not native", status: ScriptHelperMain.Exit.unavailable)
    }

    sent.session.close()

    let entry = (snapshot as NSString).appendingPathComponent(descriptor.entryPath)
    // The entry gets the environment as this process holds it, byte for byte. `environment` is
    // the same variables as text, where a value that is not valid UTF-8 has been repaired.
    let argv = [entry] + Array(rest.dropFirst())
    let envp = childEntries(from: LoaderScrub.currentEntries(), address: address.path)

    withCStringArray(argv.map { Array($0.utf8) }) { argvPointers in
      withCStringArray(envp) { envpPointers in
        _ = execve(entry, argvPointers, envpPointers)
      }
    }

    return ScriptHelperMain.fail(
      "cannot start the controller's entry: \(String(cString: strerror(errno)))",
      status: ScriptHelperMain.Exit.unavailable)
  }

  static func sign(_ arguments: [String], keys: any ControllerKeyStore) -> Int32 {
    guard arguments.count == 3, arguments[0] == "--key" else {
      return ScriptHelperMain.fail(
        "sign needs --key NAME and a package or a script file\n\(usageText)",
        status: ScriptHelperMain.Exit.usage)
    }

    let package = arguments[2]

    if !isPackage(package) {
      return signFile(package, keyName: arguments[1], keys: keys)
    }

    do {
      let key = try keys.key(named: arguments[1])
      let descriptor = try ControllerSnapshot.descriptorForSigning(at: package)
      let identity = try ControllerDescriptor.parse(descriptor)
      let signature = try ControllerSignature.sign(descriptor: descriptor, with: key)
      let target = URL(fileURLWithPath: package).appendingPathComponent(
        ControllerSignature.fileName)

      try signature.encoded().write(to: target, options: .atomic)
      print("signed \(identity.id), version \(identity.versionHex)")
      print("key \(signature.keyFingerprint)")

      return ScriptHelperMain.Exit.ok
    } catch {
      return ScriptHelperMain.fail(
        "cannot sign \(package): \(error)", status: ScriptHelperMain.Exit.noInput)
    }
  }

  /// Signs a script file's exact bytes and writes the `.sig` beside the file the app will read. The
  /// app reads beside the resolved path, so a link is resolved first. A file that declares nothing
  /// or names no `:id` is refused, since the app would refuse its signature.
  static func signFile(
    _ file: String, keyName: String, keys: any ControllerKeyStore,
    reading: RealPath.Reader = RealPath.system
  ) -> Int32 {
    let resolved: String

    switch RealPath.of(file, reading: reading) {
    case .path(let found):
      resolved = found

    case .notUTF8:
      let refusal = InputFile.notUTF8(file)

      return ScriptHelperMain.fail("cannot sign: \(refusal.text)", status: refusal.status)

    case .failed:
      return ScriptHelperMain.fail(
        "cannot sign \(file): it does not exist", status: ScriptHelperMain.Exit.noInput)
    }

    do {
      let key = try keys.key(named: keyName)
      let bytes = try DeclaredFileBytes.bytesForSigning(at: resolved)
      let declaration: FileDeclaration

      switch DeclaredScript.read(bytes) {
      case .declared(let json):
        declaration = try FileDeclaration.parse(json)

      case .undeclared:
        return ScriptHelperMain.fail(
          "cannot sign \(file): its first form is not (declare-permissions ...), and a signature "
            + "on an undeclared file would grant no identity",
          status: ScriptHelperMain.Exit.dataError)

      case .invalid(let text):
        return ScriptHelperMain.fail(
          "cannot sign \(file): \(text)", status: ScriptHelperMain.Exit.dataError)
      }

      guard let id = declaration.id else {
        return ScriptHelperMain.fail(
          "cannot sign \(file): its (declare-permissions ...) form names no :id, and uniterm "
            + "refuses a signed file without one. Add a header such as {:id \"dev.example.tidy\"} "
            + "first.",
          status: ScriptHelperMain.Exit.dataError)
      }

      let signature = try ControllerSignature.sign(bytes, as: .scriptFile, with: key)
      let target = URL(fileURLWithPath: resolved + ControllerSignature.fileSuffix)

      try signature.encoded().write(to: target, options: .atomic)

      let version = Data(SHA256.hash(data: bytes)).hex

      print("signed \(id), version \(version)")
      print("key \(signature.keyFingerprint)")
      print("wrote \(target.path)")

      return ScriptHelperMain.Exit.ok
    } catch {
      return ScriptHelperMain.fail(
        "cannot sign \(file): \(error)", status: ScriptHelperMain.Exit.noInput)
    }
  }

  static func keygen(_ arguments: [String], keys: any ControllerKeyStore) -> Int32 {
    guard arguments.count == 1 else {
      return ScriptHelperMain.fail(
        "keygen needs one NAME\n\(usageText)", status: ScriptHelperMain.Exit.usage)
    }

    do {
      let key = try keys.create(named: arguments[0])

      print(
        "key \(ControllerSignature(publicKey: key.publicKey, signature: Data()).keyFingerprint)")

      return ScriptHelperMain.Exit.ok
    } catch {
      return ScriptHelperMain.fail("\(error)", status: ScriptHelperMain.Exit.noInput)
    }
  }

  /// The environment a native entry starts with: the command's own entries without any loader
  /// variable, and the address the command reached uniterm at.
  static func childEntries(from entries: [[UInt8]], address: String) -> [[UInt8]] {
    var child: [[UInt8]: [UInt8]] = [:]

    for entry in entries {
      guard let equals = entry.firstIndex(of: UInt8(ascii: "=")) else { continue }

      let key = Array(entry[..<equals])

      if key.starts(with: Array("DYLD_".utf8)) || child[key] != nil { continue }

      child[key] = entry
    }

    let name = ScriptHelperMain.addressVariable

    child[Array(name.utf8)] = Array("\(name)=\(address)".utf8)

    return child.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.value)
  }

  static func withCStringArray(
    _ strings: [[UInt8]], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> Void
  ) {
    let copies: [UnsafeMutablePointer<CChar>?] =
      strings.map { bytes in
        let copy = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count + 1)

        for (index, byte) in bytes.enumerated() { copy[index] = CChar(bitPattern: byte) }

        copy[bytes.count] = 0

        return copy
      } + [nil]

    defer { for copy in copies { copy?.deallocate() } }

    copies.withUnsafeBufferPointer { body($0.baseAddress!) }
  }
}
