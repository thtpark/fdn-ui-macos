import FoundationCore
import XCTest

@testable import FoundationUI

final class ReleaseAssessmentTests: XCTestCase {
  private let policy = """
    {"id":"books","requirements":[{"role":"reviewer","text":"Check catalog"}],
    "client_compatibility":{"clients":["reader","scanner"],"directory":"reviews"}}
    """
  private let candidate = """
    {"product":"books","version":"1.0","automated_checks":"passed","review_required":true,
    "history":{"version":"1.0","status":"prepared","summary":"New index"},
    "requirements":[{"role":"reviewer","text":"Check catalog"}],
    "client_compatibility":{"product":"books","version":"1.0","changes":[
      {"id":"indexes","summary":"New index","clients":[
        {"client":"reader","status":"gap","evidence":"Missing index","next_step":"Update reader"},
        {"client":"scanner","status":"excluded","evidence":"Only writes events"}]}]}}
    """

  private func decode(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
  }

  func testCoverageTiedToSelectedPolicy() throws {
    let product = try decode(policy)
    let result = try decode(candidate)
    try OperationsRead.assessment(URL(fileURLWithPath: "/books"), "books").validate(result)
    let reviewed = try ReleaseAssessment(product: product, report: result)
    XCTAssertEqual(reviewed.gaps, 1)
    XCTAssertEqual(reviewed.changes.count, 1)
    for (key, replacement) in [
      ("scanner", "reader"), ("scanner", "unknown"), ("excluded", "gap"),
      ("Update reader", " "), ("Missing index", ""), ("Check catalog", "Changed"),
      ("client_compatibility", "other"), ("gap", "maybe"), ("true", "false"),
      ("prepared", "unreleased"), ("passed", "failed"),
    ] {
      let edited = try decode(candidate.replacingOccurrences(of: key, with: replacement))
      XCTAssertThrowsError(try ReleaseAssessment(product: product, report: edited))
    }
  }

  func testOlderPolicyDoesNotInventCoverage() throws {
    let product = try decode(#"{"id":"books","requirements":[{"role":"author","text":"Explain"}]}"#)
    let report = try decode(
      """
      {"product":"books","version":"1.0","automated_checks":"passed","review_required":false,
      "history":{"version":"1.0","status":"prepared","summary":"New index"},
      "requirements":[{"role":"author","text":"Explain"}]}
      """)
    try OperationsRead.assessment(URL(fileURLWithPath: "/books"), "books").validate(report)
    XCTAssertTrue(try ReleaseAssessment(product: product, report: report).changes.isEmpty)
  }
}
