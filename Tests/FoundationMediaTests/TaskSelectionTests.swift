import FoundationCore
import XCTest

@testable import FoundationMedia

@MainActor
final class TaskSelectionTests: XCTestCase {
  func testTaskLookupScopesListsAndChecksDirectResults() {
    let kind = TaskSelection.Kind.prerequisite(PreviewIDs.task)
    let project = PreviewIDs.project
    let task = JSONValue.object([
      "id": .string(PreviewIDs.task), "project_id": .string(project), "status": .string("todo"),
    ])
    XCTAssertEqual(
      kind.query(project: project, search: "checklist"), ReadQuery(.tasks, project: project))
    XCTAssertEqual(
      kind.query(project: project, search: PreviewIDs.task), ReadQuery(.task, id: PreviewIDs.task))
    XCTAssertFalse(kind.eligible(task, project: project))
    XCTAssertTrue(TaskSelection.Kind.parent.eligible(task, project: project))
    XCTAssertFalse(TaskSelection.Kind.parent.eligible(task, project: "project_foundation"))
    XCTAssertTrue(TaskSelection.Kind.filter.eligible(task, project: ""))
    XCTAssertFalse(TaskSelection.Kind.filter.eligible(task, project: "project_foundation"))
  }

  func testInputLookupExcludesPrivateTransfersAndMutablePublicationIDs() {
    let file = "file_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    let version = "publication_version_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    let publication = "publication_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    let files = TaskSelection.Kind.file
    let versions = TaskSelection.Kind.version
    XCTAssertEqual(files.query(project: "", search: file), ReadQuery(.file, id: file))
    XCTAssertTrue(
      files.eligible(.object(["id": .string(file), "state": .string("ready")]), project: ""))
    XCTAssertFalse(
      files.eligible(.object(["id": .string(file), "state": .string("uploading")]), project: ""))
    XCTAssertFalse(
      files.eligible(
        .object([
          "id": .string(file), "state": .string("ready"), "transfer_to": .string(PreviewIDs.ember),
        ]), project: ""))
    XCTAssertEqual(
      versions.query(project: "", search: version), ReadQuery(.publicationVersion, id: version))
    XCTAssertTrue(versions.eligible(.object(["version_id": .string(version)]), project: ""))
    XCTAssertFalse(versions.eligible(.object(["version_id": .string(publication)]), project: ""))
  }
}
