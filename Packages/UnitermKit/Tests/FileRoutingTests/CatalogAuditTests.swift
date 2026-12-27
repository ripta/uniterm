import AppletKit
import FileRouting
import XCTest

/// Proves the catalog checks fail on the faults they name. The plist drift check that feeds
/// `imported` from the host's `Info.plist` is a separate test.
final class CatalogAuditTests: XCTestCase {
  func testACleanCatalogHasNoProblems() {
    let catalog = [
      applet("a", [("public.text", .owner)]), applet("b", [("public.text", .alternate)]),
    ]

    XCTAssertEqual(CatalogAudit.problems(in: catalog, types: FixtureTypes.standard()), [])
  }

  /// Catches two applets owning one type, which only a silent tiebreak could settle. An alternate
  /// beside them changes nothing.
  func testTwoOwnersOfATypeFail() {
    let catalog = [
      applet("a", [("public.text", .owner)]), applet("b", [("public.text", .owner)]),
      applet("c", [("public.text", .alternate)]),
    ]

    XCTAssertEqual(
      CatalogAudit.problems(in: catalog, types: FixtureTypes.standard()),
      [.severalOwners(type: "public.text", applets: ["a", "b"])])
  }

  /// Catches an audit that still refuses a second alternate below a type's owner.
  func testAnOwnedTypeTakesAnyNumberOfAlternates() {
    let catalog = [
      applet("a", [("public.text", .alternate)]), applet("b", [("public.text", .owner)]),
      applet("c", [("public.text", .alternate)]),
    ]

    XCTAssertEqual(CatalogAudit.problems(in: catalog, types: FixtureTypes.standard()), [])
  }

  /// Catches two alternates of a type no applet owns, which only a tiebreak could pick between. One
  /// alone leaves nothing to pick.
  func testSeveralAlternatesWithNoOwnerFail() {
    let catalog = [
      applet("b", [("public.text", .alternate)]), applet("a", [("public.text", .alternate)]),
      applet("c", [("public.data", .alternate)]),
    ]

    XCTAssertEqual(
      CatalogAudit.problems(in: catalog, types: FixtureTypes.standard()),
      [.alternatesWithNoOwner(type: "public.text", applets: ["a", "b"])])
  }

  /// Catches a declared type that nothing imports. A file of that type would resolve to a dynamic
  /// type and match no declaration.
  func testADeclaredTypeTheSystemLacksFailsUnlessImportedWithConformance() {
    let catalog = [applet("a", [("com.example.unknown", .owner)])]
    let types = FixtureTypes.standard()

    XCTAssertEqual(
      CatalogAudit.problems(in: catalog, types: types),
      [.unknownType(type: "com.example.unknown", applet: "a")])

    XCTAssertEqual(
      CatalogAudit.problems(
        in: catalog, types: types, imported: ["com.example.unknown": ["public.json"]]), [])

    XCTAssertEqual(
      CatalogAudit.problems(in: catalog, types: types, imported: ["com.example.unknown": []]),
      [.importedWithoutConformance(type: "com.example.unknown", applet: "a")])
  }

  /// Catches a declared type the host exports with no conformance. A type the host exports with one
  /// passes, as an import does.
  func testADeclaredTypeTheHostExportsNeedsAConformance() {
    let catalog = [applet("a", [("com.example.mine", .owner)])]
    let types = FixtureTypes.standard()

    XCTAssertEqual(
      CatalogAudit.problems(
        in: catalog, types: types, exported: ["com.example.mine": ["public.json"]]), [])

    XCTAssertEqual(
      CatalogAudit.problems(in: catalog, types: types, exported: ["com.example.mine": []]),
      [.exportedWithoutConformance(type: "com.example.mine", applet: "a")])
  }

  /// Catches a declaration of `public.directory`, which would take a package for a folder.
  func testDeclaringDirectoryFails() {
    let catalog = [applet("a", [("public.directory", .owner)])]

    XCTAssertEqual(
      CatalogAudit.problems(in: catalog, types: FixtureTypes.standard()),
      [.declaresDirectory(applet: "a")])
  }

  private func scheme(_ id: String, _ schemes: [(String, OpenRank)]) -> AppletTypeDeclaration {
    AppletTypeDeclaration(
      typeID: id, displayName: id.capitalized, symbolName: "app", opens: [],
      schemes: schemes.map { OpenedScheme($0.0, rank: $0.1) })
  }

  /// Catches two applets claiming one URL scheme at one rank, as two claiming one type fails.
  func testTwoAppletsClaimingASchemeAtTheSameRankFail() {
    let catalog = [scheme("a", [("https", .owner)]), scheme("b", [("https", .owner)])]

    XCTAssertEqual(
      CatalogAudit.problems(in: catalog, types: FixtureTypes.standard()),
      [.sameRankSchemeClaim(scheme: "https", rank: .owner, applets: ["a", "b"])])
  }

  /// Catches a scheme claim that could never be read. A `file:` URL becomes a file target first,
  /// and a scheme is lowercase with no colon.
  func testMalformedSchemesFail() {
    let catalog = [scheme("a", [("file", .owner), ("HTTPS", .owner), ("web:", .alternate)])]

    XCTAssertEqual(
      CatalogAudit.problems(in: catalog, types: FixtureTypes.standard()),
      [
        .malformedScheme(scheme: "file", applet: "a"),
        .malformedScheme(scheme: "HTTPS", applet: "a"),
        .malformedScheme(scheme: "web:", applet: "a"),
      ])
  }

  /// Catches a scheme resolved by anything but rank. An owner beats an alternate, a scheme no applet
  /// declares has no applet, and the scheme's case never matters.
  func testASchemeResolvesByRankAlone() {
    let catalog = [scheme("a", [("https", .alternate)]), scheme("b", [("https", .owner)])]

    XCTAssertEqual(SchemeRouter.appletTypeID(forScheme: "https", in: catalog), "b")
    XCTAssertEqual(SchemeRouter.appletTypeID(forScheme: "HTTPS", in: catalog), "b")
    XCTAssertNil(SchemeRouter.appletTypeID(forScheme: "ftp", in: catalog))
    XCTAssertNil(SchemeRouter.appletTypeID(forScheme: "file", in: catalog))
  }
}
