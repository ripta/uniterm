import CJanet
import ControllerPackage
import Darwin
import Foundation
import ScriptWire

/// `uniterm run` with a script file whose first form declares its powers.
///
/// The command reads the file once, with the invoker's own access, to route it. It sends those
/// bytes to the app, so the app opens no path the program chose and the routing, the hash, and the
/// run all see one version. The app hashes the bytes it receives and answers once the user's review
/// admits the run. The command then runs exactly the bytes it sent.
///
/// A declaration that marks an input file makes the first argument after the script's file the
/// input file. The command reads it, and the file's `.sig`, before it connects. A missing,
/// oversized, or unreadable file is refused before the app shows anything, and the app's deadline
/// never spans a slow read.
enum DeclaredFileCommands {
  /// Why a declared file cannot be sent, as the command words it.
  struct Failure: Error {
    let text: String
    let status: Int32
  }

  /// Everything the command settles about a declared file before it connects.
  struct Prepared {
    let begin: FileBegin
    let bytes: Data
    let declaration: String
    let input: InputFile?
  }

  static func run(
    script: String, source: ScriptSource, declaration: String, allowed: [String], denied: UInt32,
    arguments: [String], address: ScriptHelperMain.Address
  ) -> Int32 {
    let prepared: Prepared

    switch prepare(
      script: script, source: source, declaration: declaration, allowed: allowed,
      arguments: arguments)
    {
    case .failure(let failure):
      return ScriptHelperMain.fail(failure.text, status: failure.status)

    case .success(let made):
      prepared = made
    }

    let session: ScriptSession

    do {
      session = try ScriptSession.openFile(
        path: address.path, begin: prepared.begin, bytes: prepared.bytes)
    } catch {
      return ScriptHelperMain.connectionFailure(error, address: address)
    }

    do {
      try session.declare(prepared.declaration, inputFolder: prepared.input?.folder)
    } catch {
      session.close()

      return ScriptHelperMain.connectionFailure(error, address: address)
    }

    var input = prepared.input

    if let pdf = input, pdf.kind == .pdf, let descriptor = pdf.descriptor {
      defer { descriptor.close() }

      do {
        input?.pages = try session.passInput(descriptor)
      } catch ScriptSessionError.failed(_, let text) {
        session.close()

        return ScriptHelperMain.fail(
          printable("cannot read the PDF \(arguments.first ?? pdf.name): \(text)"),
          status: ScriptHelperMain.Exit.dataError)
      } catch {
        session.close()

        return ScriptHelperMain.connectionFailure(error, address: address)
      }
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

    let name = URL(fileURLWithPath: script).lastPathComponent

    guard
      let failure = ScriptVM.runDeclared(
        name: name, source: prepared.bytes, session: session, sandbox: denied,
        arguments: [script] + arguments, input: input)
    else { return ScriptHelperMain.Exit.ok }

    return ScriptHelperMain.fail(
      failure.description,
      status: failure.kind == .interrupted
        ? ScriptHelperMain.Exit.interrupted : ScriptHelperMain.Exit.scriptFailed)
  }

  /// Replaces every control character, a line break included, with a space. The text reaches the
  /// user's terminal, and the app's refusal text and the argument are not trusted to hold none.
  static func printable(_ text: String) -> String {
    String(
      String.UnicodeScalarView(
        text.unicodeScalars.map {
          $0.properties.generalCategory == .control || $0 == "\u{2028}" || $0 == "\u{2029}"
            ? " " : $0
        }))
  }

  /// Settles a declared file from the bytes the routing read gave, with no connection. It refuses a
  /// file that is not a regular file or lies under `/dev`, parses the declaration, reads the input
  /// file and the `.sig` beside the file's resolved path, and builds the begin.
  ///
  /// The `.sig` is read beside the resolved path because that is where `uniterm controller sign`
  /// writes it, so a signed file run through a link still verifies.
  static func prepare(
    script: String, source: ScriptSource, declaration: String, allowed: [String],
    arguments: [String]
  ) -> Result<Prepared, Failure> {
    if let text = unreadableKind(of: script, isRegularFile: source.isRegularFile) {
      return .failure(Failure(text: text, status: ScriptHelperMain.Exit.dataError))
    }

    guard let resolved = realpath(script) else {
      return .failure(
        Failure(
          text: "cannot find the file \(script)", status: ScriptHelperMain.Exit.noInput))
    }

    if let text = unreadableKind(of: resolved, isRegularFile: source.isRegularFile) {
      return .failure(Failure(text: text, status: ScriptHelperMain.Exit.dataError))
    }

    let parsed: FileDeclaration

    do {
      parsed = try FileDeclaration.parse(declaration)
    } catch ControllerPackageError.declaration(let text) {
      return .failure(
        Failure(
          text: "\(script): the declaration is not one uniterm reads: \(text)",
          status: ScriptHelperMain.Exit.dataError))
    } catch {
      return .failure(
        Failure(
          text: "\(script): the declaration is not one uniterm reads: \(error)",
          status: ScriptHelperMain.Exit.dataError))
    }

    var input: InputFile?

    if parsed.takesInputFile {
      guard let argument = arguments.first else {
        return .failure(
          Failure(
            text:
              "\(script) takes an input file, and none was named. Name it right after the "
              + "script's file: uniterm run \(script) INPUT-FILE [argument...]",
            status: ScriptHelperMain.Exit.usage))
      }

      do {
        input = try InputFile.read(argument)
      } catch let refusal as InputFile.Refusal {
        return .failure(Failure(text: refusal.text, status: refusal.status))
      } catch {
        return .failure(Failure(text: "\(error)", status: ScriptHelperMain.Exit.noInput))
      }
    }

    let signature: Data?

    do {
      signature = try DeclaredFileBytes.readSignature(besides: resolved)
    } catch {
      return .failure(
        Failure(text: "\(script): \(error)", status: ScriptHelperMain.Exit.dataError))
    }

    let begin = FileBegin(
      path: resolved, name: URL(fileURLWithPath: resolved).lastPathComponent,
      byteCount: source.bytes.count, signature: signature, capabilities: allowed)

    return .success(
      Prepared(begin: begin, bytes: source.bytes, declaration: declaration, input: input))
  }

  /// Why the file the routing read cannot be a declared file, or nil. A declared file is a regular
  /// file, and no path under `/dev` names one: `/dev/fd/N` names a descriptor of whichever process
  /// opens it.
  static func unreadableKind(of path: String, isRegularFile: Bool) -> String? {
    guard path != "/dev", !path.hasPrefix("/dev/") else {
      return "\(path) is under /dev, which names devices and descriptors and not a file uniterm "
        + "can run as a declared file."
    }

    guard isRegularFile else {
      return "\(path) is not a regular file. A pipe or a device cannot be declared."
    }

    return nil
  }

  private static func realpath(_ path: String) -> String? {
    guard let resolved = Darwin.realpath(path, nil) else { return nil }

    defer { free(resolved) }

    return String(cString: resolved)
  }
}
