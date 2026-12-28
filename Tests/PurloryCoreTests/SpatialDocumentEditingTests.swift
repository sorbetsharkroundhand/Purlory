import AppKit
@testable import PurloryCore
@testable import PurloryIntelligence
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import XCTest

@MainActor final class SpatialDocumentEditingTests: XCTestCase {
    func testInactiveDocumentBindingEditsItsCapturedKeyAndPersistsBothDocuments() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let a = fixture.project.documents[0], b = fixture.project.documents[1]
        let key = ProjectDocumentKey(projectID: fixture.project.id, documentID: a.id)
        fixture.session.selectDocument(b.id)
        fixture.session.updateDocumentBody("A edited", for: key)
        XCTAssertEqual(fixture.session.selectedDocumentID, b.id)
        XCTAssertEqual(fixture.session.selectedDocument?.body, b.body)
        XCTAssertEqual(fixture.session.document(a.id)?.body, "A edited")
        try await fixture.session.flush()
        let loaded = try await fixture.store.load(id: fixture.project.id)
        XCTAssertEqual(loaded.documents.map(\.body), ["A edited", b.body])
    }

    func testMultiDocumentTransactionIsAtomicAndRejectsStaleOrTrashedBodies() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let a = f.project.documents[0], b = f.project.documents[1]
        func edit(_ document: WritingDocument, expected: String, body: String) -> ProjectDocumentEdit {
            .init(key: .init(projectID: f.project.id, documentID: document.id), expectedBody: expected, body: body)
        }
        XCTAssertThrowsError(try f.session.applyDocumentEdits([
            edit(a, expected: a.body, body: ""), edit(b, expected: "stale", body: "bad")
        ]))
        XCTAssertEqual(f.session.activeProject?.documents.map(\.body), [a.body, b.body])
        try f.session.applyDocumentEdits([
            edit(a, expected: a.body, body: ""),
            edit(b, expected: b.body, body: b.body + a.body)
        ])
        XCTAssertEqual(f.session.activeProject?.documents.map(\.body), ["", b.body + a.body])
        let wrong = ProjectDocumentKey(projectID: WritingProjectID(), documentID: a.id)
        f.session.updateDocumentBody("wrong project", for: wrong)
        XCTAssertEqual(f.session.document(a.id)?.body, "")
        f.session.trashSelectedDocument()
        XCTAssertThrowsError(try f.session.applyDocumentEdits([edit(a, expected: "", body: "revived")]))
        XCTAssertTrue(try XCTUnwrap(f.session.activeProject?.trashedDocumentIDs.contains(a.id)))
    }

    func testReorderKeepsSelectionAndRejectsMissingOrDuplicateDocuments() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let ids = f.project.documents.map(\.id)
        f.session.reorderDocuments(ids.reversed(), projectID: f.project.id)
        XCTAssertEqual(f.session.activeProject?.documents.map(\.id), Array(ids.reversed()))
        XCTAssertEqual(f.session.selectedDocumentID, ids[0])
        f.session.reorderDocuments([ids[0], ids[0]], projectID: f.project.id)
        XCTAssertEqual(f.session.activeProject?.documents.map(\.id), Array(ids.reversed()))
    }

    func testOpeningOrSelectingDocumentDoesNotReorderProjectDocuments() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let originalOrder = f.project.documents.map(\.id)
        let b = originalOrder[1]

        // Selecting document B must NOT move document B to the front of project.documents
        f.session.selectDocument(b)
        XCTAssertEqual(f.session.activeProject?.documents.map(\.id), originalOrder)

        let controller = SpatialWorkspaceController(defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        controller.configure(project: f.project, selected: originalOrder[0])
        controller.open(b)
        XCTAssertEqual(f.session.activeProject?.documents.map(\.id), originalOrder)
    }

    func testFindStreamsCurrentDocumentBeforeOtherManuscripts() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let key = try XCTUnwrap(f.session.runtimeIdentity?.key)
        let requests = ProjectEditorRequests()
        let editor = BlockTextView(frame: .zero)
        editor.string = "B 한글"
        requests.register(editor, for: key)
        let search = WorkspaceSearchModel()
        search.scope = .document
        search.query = "B"
        search.update(session: f.session, requests: requests, spatial: SpatialWorkspaceController())
        for _ in 0 ..< 250 where search.searching {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(search.results.first?.id.hasPrefix("native.") == true)
        XCTAssertTrue(search.results.contains {
            if case .command(.source(let reference)) = $0.action {
                return reference.key.documentID == f.project.documents[1].id
            }
            return false
        })
    }

    func testMemoReanchorsOnEditAndPersistsOutsideMarkdown() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let doc = f.project.documents[0]
        let key = try XCTUnwrap(f.session.runtimeIdentity?.key)
        let name = "annotations-\(doc.id.rawValue.uuidString).json"
        let original = doc.body
        let record: [String: Any] = [
            "version": 1, "document": doc.id.rawValue.uuidString,
            "notes": [[
                "id": UUID().uuidString,
                "quote": "한글",
                "body": "메모",
                "location": 2,
                "length": 2,
                "line": 1,
                "detached": false
            ]]
        ]
        let initial = try JSONSerialization.data(withJSONObject: record)
        try f.session.updateProjectUserData([name: initial], projectID: key.projectID)
        f.session.updateDocumentBody("🙂\n" + original, for: key)
        try await f.session.flush()
        let loaded = try await f.store.load(id: f.project.id)
        let data = try XCTUnwrap(loaded.userData[name])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let notes = try XCTUnwrap(json["notes"] as? [[String: Any]])
        XCTAssertEqual(notes.first?["location"] as? Int, 5)
        XCTAssertEqual(notes.first?["line"] as? Int, 2)
        XCTAssertEqual(loaded.documents.first?.body, "🙂\n" + original)
    }

    func testAmbiguousMemoAndFutureMetadataRemainSafe() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let session = f.session
        session.updateSelectedDocumentBody("기억\n기억\n")
        let identity = try XCTUnwrap(session.runtimeIdentity)
        let id = identity.key.documentID
        let name = AnnotationStore.key(id)
        let note = WriterAnnotation(
            id: UUID(),
            quote: "기억",
            body: "첫 줄",
            location: 0,
            length: 2,
            line: 1,
            detached: false
        )
        try session.saveAnnotation(note, replacing: nil, identity: identity)
        session.updateSelectedDocumentBody("기억\n")
        let file = try AnnotationStore.read(session.activeProject?.userData[name], for: id)
        XCTAssertTrue(try XCTUnwrap(file.notes.first).detached)
        let data = try XCTUnwrap(session.activeProject?.userData[name])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["futureField"] = "preserve me"
        let future = try JSONSerialization.data(withJSONObject: json)
        try session.updateProjectUserData([name: future], projectID: identity.key.projectID)
        session.updateSelectedDocumentBody("이전\n기억\n")
        XCTAssertEqual(session.activeProject?.userData[name], future)
    }

    func testCorruptImportedLineDetachesBeforeAnyPositionArithmetic() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let identity = try XCTUnwrap(f.session.runtimeIdentity)
        let key = identity.key
        let name = AnnotationStore.key(key.documentID)
        let record = WriterAnnotation(id: UUID(), quote: "한글", body: "보존",
                                      location: 2, length: 2, line: Int.max, detached: false)
        let invalid = AnnotationStore(version: 1, document: key.documentID.rawValue, notes: [record])
        try f.session.updateProjectUserData([name: JSONEncoder().encode(invalid)], projectID: key.projectID)
        let source = try XCTUnwrap(f.session.document(key.documentID)?.source)
        let next = try source.replacing(NSRange(location: 0, length: 0), with: "a")
        f.session.updateDocumentSource(next, for: key, activationEpoch: f.session.activationEpoch)
        let data = f.session.activeProject?.userData[name]
        let saved = try XCTUnwrap(AnnotationStore.read(data, for: key.documentID).notes.first)
        XCTAssertTrue(saved.detached)
        XCTAssertEqual(saved.body, record.body)
        XCTAssertEqual(f.session.document(key.documentID)?.body, "a" + source.string)
    }

    func testAnnotatedSourceDoesNotMaterializeEntireDocumentOnTyping() async throws {
        let f = try await fixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let session = f.session
        let identity = try XCTUnwrap(session.runtimeIdentity)
        let key = identity.key
        let note = WriterAnnotation(
            id: UUID(),
            quote: "한글",
            body: "메모",
            location: 2,
            length: 2,
            line: 1,
            detached: false
        )
        try session.saveAnnotation(note, replacing: nil, identity: identity)
        let source = try XCTUnwrap(session.document(key.documentID)?.source)
        let updated = try source.replacing(NSRange(location: 0, length: 0), with: "앞\n")
        session.updateDocumentSource(updated, for: key, activationEpoch: session.activationEpoch)
        XCTAssertEqual(updated.materializationCount, 0)
        let data = session.activeProject?.userData[AnnotationStore.key(key.documentID)]
        let record = try XCTUnwrap(AnnotationStore.read(data, for: key.documentID).notes.first)
        XCTAssertEqual(record.line, 2)
        XCTAssertEqual(record.location, 4)
        var external = try XCTUnwrap(session.document(key.documentID))
        external.body = "외부 " + external.body
        session.adoptExternalDocument(external, projectID: key.projectID)
        let externalData = session.activeProject?.userData[AnnotationStore.key(key.documentID)]
        let revised = try XCTUnwrap(AnnotationStore.read(externalData, for: key.documentID).notes.first)
        XCTAssertEqual(revised.location, 7)
    }

    private func fixture() async throws
        -> (root: URL, store: ProjectStore, session: ProjectSession, project: WritingProject) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("purlory-spatial-\(UUID())")
        let store = ProjectStore(root: root)
        let session = ProjectSession(store: store, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let project = WritingProject(id: WritingProjectID(), title: "Spatial transaction fixture", mode: .general,
                                     documents: [
                                         WritingDocument(
                                             id: WritingDocumentID(),
                                             title: "A",
                                             body: "**한글** $x$\n\n![](images/a.png)",
                                             kind: .manuscript
                                         ),
                                         WritingDocument(
                                             id: WritingDocumentID(),
                                             title: "B",
                                             body: "> B\n",
                                             kind: .manuscript
                                         )
                                     ])
        try await session.saveAndActivate(project)
        return (root, store, session, project)
    }
}
