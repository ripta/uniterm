import BrowserModel
import CryptoKit
import EasyListConversion
import Foundation

// Converts EasyList filter files to the browser's starter list.
//
//   EasyListTool --options OPTIONS --output FILE --report FILE INPUT...
//
// The inputs are read in the order given and converted as one list. The output is checked the way
// the browser checks an imported list, so the tool fails on a file the browser would refuse.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("error: \(message)\n".utf8))
  exit(1)
}

var optionsText = ConversionOptions().canonical
var outputPath: String?
var reportPath: String?
var inputs: [String] = []

var arguments = CommandLine.arguments.dropFirst()

while let argument = arguments.popFirst() {
  switch argument {
  case "--options":
    guard let value = arguments.popFirst() else { fail("--options needs a value") }

    optionsText = value

  case "--output":
    guard let value = arguments.popFirst() else { fail("--output needs a path") }

    outputPath = value

  case "--report":
    guard let value = arguments.popFirst() else { fail("--report needs a path") }

    reportPath = value

  default:
    inputs.append(argument)
  }
}

guard let options = ConversionOptions(canonical: optionsText) else {
  fail("the options \"\(optionsText)\" are not in canonical form")
}

guard let outputPath, let reportPath, !inputs.isEmpty else {
  fail("usage: EasyListTool --options OPTIONS --output FILE --report FILE INPUT...")
}

var lines: [String] = []

for path in inputs {
  guard let data = FileManager.default.contents(atPath: path),
    let text = String(data: data, encoding: .utf8)
  else { fail("cannot read \(path) as UTF-8") }

  lines += text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(
    String.init)
}

let result = EasyListConverter.convert(lines: lines, options: options)

do {
  try Data(result.report.text.utf8).write(to: URL(fileURLWithPath: reportPath), options: .atomic)
} catch {
  fail("cannot write the report: \(error)")
}

switch result.verdict {
case .accepted:
  break

case .rejectedUnbounded:
  fail("\(result.report.unboundedExceptions) exceptions cannot be bounded. See the report.")

case .rejectedEmpty:
  fail("no filter converts to a rule. See the report.")
}

let output = Data(result.output)

do {
  let checked = try ContentBlockingRules.validate(output)

  guard checked.ruleCount == result.ruleCount else {
    fail("the check counts \(checked.ruleCount) rules, and the converter wrote \(result.ruleCount)")
  }
} catch {
  fail(
    "the output fails the browser's checks: \(error.errorDescription ?? String(describing: error))")
}

do {
  try output.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
} catch {
  fail("cannot write the output: \(error)")
}

let digest = SHA256.hash(data: output).map { String(format: "%02x", $0) }.joined()

print("bytes \(output.count)")
print("rules \(result.ruleCount)")
print("sha256 \(digest)")
print("converter \(EasyListConverter.converterVersion)")
print("options \(options.canonical)")
print(result.report.text, terminator: "")
