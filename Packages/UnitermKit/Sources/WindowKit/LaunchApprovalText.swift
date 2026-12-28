import AppletKit
import Foundation

/// The text the Pending Requests panel shows for a launch or a launch grant.
///
/// A declaration can come from a program, so its arguments and values are shown escaped. Each
/// argument and each value gets a line of its own. A control character, a bidi override or
/// isolate, a directional mark, or a zero-width scalar shows as its escape, so no input can start
/// a new line, reorder what the user reads, or hide in it before allowing it.
enum LaunchApprovalText {
  static func request(_ launch: ExecLaunch, pane: String, review: DriverPackageReview? = nil)
    -> String
  {
    if let review { return package(launch, pane: pane, review: review) }

    var lines = ["Run:"]

    for (index, argument) in launch.arguments.enumerated() {
      lines.append("  argv[\(index)] \(argument.isEmpty ? "(empty)" : escaped(argument))")
    }

    lines.append("Directory: \(escaped(launch.directory))")

    if launch.environment.isEmpty {
      lines.append("Environment: none")
    } else {
      lines.append("Environment:")

      for (key, value) in launch.environment.sorted(by: { $0.key < $1.key }) {
        lines.append("  \(key)=\(escaped(value))")
      }
    }

    lines.append("Pane: \(escaped(pane))")

    return lines.joined(separator: "\n")
  }

  /// A verified driver package's launch and its declared powers, in one prompt. The first lines say
  /// who uniterm verified and what it verified. The rest are the launch's inputs, each shown whole.
  static func package(_ launch: ExecLaunch, pane: String, review: DriverPackageReview) -> String {
    var lines = ["Run the driver package \(escaped(review.name)) (\(escaped(review.id))):"]

    // The sheet's buttons work without scrolling, so why it asks again and what trusting means
    // for links stay right under the name, above who the package is and whatever its powers put
    // below.
    let notes = review.folderNotes
    let brief = notes?.brief ?? []

    lines += brief
    lines += notes?.trustLines ?? []
    lines += [
      "Version: \(review.version)",
      review.keyFingerprint.map { "Signed by the key \($0)" }
        ?? "Unsigned: nothing but its own files vouches for it",
      "Read from: \(escaped(review.source))",
    ]

    let after = review.interpreter == nil ? "entry" : "script"

    if let interpreter = review.interpreter {
      lines += interpreterLines(interpreter, script: review.entry)
    } else {
      lines += [
        "Runs: a verified copy of \(escaped(review.entry))",
        "Verified: the package's files, and the entry's code signature",
        "Not verified: the system libraries the entry loads",
      ]
    }

    if launch.arguments.isEmpty {
      lines.append("Arguments after the \(after): none")
    } else {
      lines.append("Arguments after the \(after):")

      for (index, argument) in launch.arguments.enumerated() {
        lines.append("  arg[\(index)] \(argument.isEmpty ? "(empty)" : escaped(argument))")
      }
    }

    lines.append("Directory: \(escaped(launch.directory))")

    if launch.environment.isEmpty {
      lines.append("Environment: none")
    } else {
      lines.append("Environment:")

      for (key, value) in launch.environment.sorted(by: { $0.key < $1.key }) {
        lines.append("  \(key)=\(escaped(value))")
      }
    }

    if review.powers.isEmpty {
      lines.append("Declared powers: none")
    } else {
      lines.append(
        "Declared powers. The driver may ask for these. Each use asks you, unless a remembered "
          + "approval holds it. It is refused anything else with no prompt:")

      for power in review.powers {
        lines.append("  \(escaped(power))\(review.held.contains(power) ? " [remembered]" : "")")
      }
    }

    if !review.held.isEmpty {
      lines.append(
        "Remembered: an earlier approval of this package already holds the powers marked "
          + "[remembered], so a use of one asks nothing. Revoke it in Controllers & Permissions.")
    }

    lines += notes?.linkedPartLines ?? []

    if let reasons = notes?.reasons, reasons != brief {
      lines.append("Why uniterm asks again, in full:")
      lines += reasons
    }

    if let notice = review.trustNotice { lines.append("Trust: \(escaped(notice))") }

    if review.offers.contains(.version) {
      var text =
        "Trust This Version remembers the declared powers for these exact verified files."

      if review.offers.contains(.identity) {
        text +=
          " Trust This Identity remembers them for this key and ID, across its signed versions."
      }

      lines.append(text + " Neither remembers the launch: each Run asks.")
    }

    if let folder = review.startFolder {
      lines.append(
        "Read scope: \(escaped(folder)) and every folder inside it, if the driver asks. This "
          + "launch does not grant it, and the driver starts in this same folder")

      if let target = review.startFolderTarget {
        lines.append("  which leads to \(escaped(target))")
      }
    }

    lines.append("Pane: \(escaped(pane))")

    return lines.joined(separator: "\n")
  }

  /// What a script driver runs, what uniterm verified of it, and what it did not. The interpreter
  /// is the user's choice, and nothing of it is verified.
  private static func interpreterLines(_ interpreter: InterpreterReview, script: String)
    -> [String]
  {
    let flags = interpreter.flags.map { " " + escaped($0) }.joined()
    let command = escaped(interpreter.command)
    var lines: [String]

    if let bound = interpreter.bound {
      lines = [
        "Runs: \(escaped(bound))\(flags) a verified copy of \(escaped(script))",
        "Interpreter: \(command) at \(escaped(bound)), your choice. Change it in Controllers & "
          + "Permissions",
      ]
    } else {
      lines = [
        "Runs: the interpreter you choose below\(flags) a verified copy of \(escaped(script))",
        "Interpreter: choose the absolute path of \(command) in the field below. "
          + (interpreter.suggested.map { "The package suggests \(escaped($0)). " } ?? "")
          + (interpreter.keeps
            ? "uniterm remembers your choice for this package, and shows it on every launch."
            : "uniterm cannot save the choice, so it applies to this run only and is not kept."),
      ]
    }

    if let notice = interpreter.notice { lines.append("Interpreter bindings: \(escaped(notice))") }

    lines += [
      "Verified: the package's files, and the command line its descriptor fixes",
      "Not verified: the interpreter and its install, its startup files, the modules the script "
        + "imports from outside the package, and settings such as HOME that change where it looks",
    ]

    return lines
  }

  static func grant(_ grant: ExecLaunchAuthority.Grant, pane: String) -> String {
    let keys = grant.environmentKeys.sorted().joined(separator: ", ")

    return [
      "Program: \(escaped(grant.executable)), with any arguments",
      "Directory: \(escaped(grant.directory))",
      "Environment keys: \(keys.isEmpty ? "none" : keys), with any values",
      "Pane: \(escaped(pane))",
    ].joined(separator: "\n")
  }

  /// The text with each scalar that could fake a line or reorder text written as an escape, and
  /// each backslash doubled, so an escape in the input reads apart from one written here.
  static func escaped(_ text: String) -> String {
    var result = ""

    for scalar in text.unicodeScalars {
      switch scalar {
      case "\\": result += "\\\\"
      case "\n": result += "\\n"
      case "\r": result += "\\r"
      case "\t": result += "\\t"
      default:
        if isUnsafe(scalar) {
          result += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
        } else {
          result.unicodeScalars.append(scalar)
        }
      }
    }

    return result
  }

  /// C0 and C1 controls, DEL, the line and paragraph separators, directional marks, the bidi
  /// embeddings, overrides, and isolates, and every default-ignorable scalar such as a zero-width
  /// space. The user must see each byte, so a joiner in an emoji sequence shows as an escape too.
  private static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
    if scalar.properties.isDefaultIgnorableCodePoint {
      return true
    }

    switch scalar.value {
    case 0x00...0x1F, 0x7F...0x9F, 0x200E, 0x200F, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069,
      0x061C:
      return true
    default:
      return false
    }
  }
}
