// Prints the text macOS can read in each image, as `<path><tab><text>`, one line per piece of text.
//
//   read-text <image>...
//
// collect-reviews.py builds and runs this to find private names in screenshots. An image that cannot
// be read ends the run with an error, so it never passes as one with no text.

import Foundation
import Vision

let paths = Array(CommandLine.arguments.dropFirst())
let slots = DispatchSemaphore(value: 3)
let group = DispatchGroup()
let lock = NSLock()
var failed = false

for path in paths {
  slots.wait()
  group.enter()

  DispatchQueue.global().async {
    defer {
      slots.signal()
      group.leave()
    }

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false

    do {
      try VNImageRequestHandler(url: URL(fileURLWithPath: path)).perform([request])
    } catch {
      lock.withLock {
        FileHandle.standardError.write(Data("read-text: \(path): \(error)\n".utf8))
        failed = true
      }
      return
    }

    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    lock.withLock {
      for line in lines { print("\(path)\t\(line)") }
    }
  }
}

group.wait()
exit(failed ? 1 : 0)
