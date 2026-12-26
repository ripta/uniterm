import AppletKit
import FileRouting
import Foundation
import LookupWire
import RoutingTestSupport
import SourceAccess

@testable import WindowKit

/// A looker for a test of routing and placement. It looks with the system's own calls, so a test
/// says what it sees through `pathKind` and `types`. The helper's own look has tests of its own.
func testLook(
  types: any ContentTypeSystem = SystemContentTypes(),
  pathKind: @escaping PathKindReader = DiskLook.kind
) -> FileLooker {
  { file, _ in await look(at: file, types: types, pathKind: pathKind) }
}

@concurrent
private func look(at file: URL, types: any ContentTypeSystem, pathKind: PathKindReader) async
  -> FileLook
{
  switch DiskLook.look(at: file, types: types, kind: pathKind) {
  case .failure(let refusal): return .refused(refusal)
  case .success(var facts):
    if facts.kind == .regularFile { facts.checked = opened(file) }

    return .found(facts)
  }
}

/// The file as a lookup helper passes it, which a preparation reads in place of the path. Nil for a
/// file this user may not read.
private func opened(_ file: URL) -> CheckedFile? {
  let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)

  guard descriptor >= 0 else { return nil }

  var found = stat()

  guard fstat(descriptor, &found) == 0, let identity = FileIdentity.at(path: file.path) else {
    close(descriptor)

    return nil
  }

  return CheckedFile(
    file: LookupFile(descriptor: descriptor, device: identity.device), identity: identity)
}

/// A patience that does not run out in a test's lifetime, so a slow machine never turns a healthy
/// file into one that waits.
let patient: OpenPatience = {
  try? await Task.sleep(for: .seconds(3600))
}
