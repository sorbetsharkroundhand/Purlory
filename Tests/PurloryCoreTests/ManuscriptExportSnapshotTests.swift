import PurloryFoundation
@testable import PurloryStorage
import PurloryStorageTestSupport
@testable import PurloryWorkspaceUI
import XCTest

@MainActor final class ManuscriptExportSnapshotTests: XCTestCase {
    func testOrderedWholeSnapshotExcludesPrivateMaterialAndRejectsStalePublication() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ProjectSession(
            store: ProjectStore(root: root),
            defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        )
        let a = WritingDocument(id: .init(), title: "A", body: "앞", kind: .manuscript)
        let b = WritingDocument(id: .init(), title: "B", body: "뒤", kind: .manuscript)
        let trash = WritingDocument(id: .init(), title: "discarded", body: "SECRET", kind: .manuscript)
        let notes = WritingDocument(id: .init(), title: "memo", body: "SECRET", kind: .note)
        let reference = WritingDocument(id: .init(), title: "reference", body: "SECRET", kind: .reference)
        var project = WritingProject(
            id: .init(),
            title: "Book",
            mode: .fiction,
            documents: [a, notes, trash, reference, b],
            trashedDocumentIDs: [trash.id],
            userData: ["draft.json": Data("SECRET".utf8)]
        )
        var navigation = ProjectNavigation()
        let folder = ProjectFolder()
        let nested = ProjectFolder(parentID: folder.id)
        navigation.folders = [folder, nested]
        navigation.documentFolders[b.id] = nested.id
        try navigation.write(to: &project)
        try await session.saveAndActivate(project)
        let snapshot = try ManuscriptExportSnapshot(session: session, documentID: a.id, whole: true, author: "작가")
        XCTAssertEqual(snapshot.documents.map(\.id), [b.id, a.id])
        let result = try snapshot.render()
        XCTAssertEqual(result.document.body, "# B\n\n뒤\n\n# A\n\n앞")
        XCTAssertFalse(result.document.body.contains("SECRET"))
        let active = try ManuscriptExportSnapshot(session: session, documentID: a.id, whole: false, author: "작가")
        XCTAssertEqual(try active.render().document.body, a.body)
        XCTAssertNoThrow(try snapshot.validate(session))
        session.updateSelectedDocumentBody("다시 씀")
        XCTAssertThrowsError(try snapshot.validate(session))
    }

    func testRenderRefusesMissingAssetsAndChangedBinderOrder() async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let preferences = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let session = ProjectSession(store: ProjectStore(root: root), defaults: preferences)
        let first = WritingDocument(id: .init(), title: "B", body: "본문", kind: .manuscript)
        let second = WritingDocument(id: .init(), title: "A", body: "![사진](images/missing.png)", kind: .manuscript)
        try await session.saveAndActivate(WritingProject(
            id: .init(), title: "Book", mode: .fiction, documents: [first, second]
        ))
        let snapshot = try ManuscriptExportSnapshot(session: session, documentID: first.id, whole: true, author: "")
        XCTAssertThrowsError(try snapshot.render())
        let selected = try ManuscriptExportSnapshot(session: session, documentID: first.id, whole: false, author: "")
        XCTAssertEqual(try selected.render().document.body, first.body)
        preferences.set("titleAscending", forKey: "purlory.navigator.sortMode")
        XCTAssertThrowsError(try snapshot.validate(session))
        XCTAssertNoThrow(try selected.validate(session))
    }

    func testEpubPublicationRejectsUnresolvedLocalLinksBeforeReplacingTheDestination() throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("book.epub")
        let original = Data("prior".utf8)
        try original.write(to: destination)
        let catalog = ProjectAssetCatalog(projectID: .init(), verifiedAssets: [:])
        var document = WritingDocument(id: .init(), title: "Book", body: "[외부](../unrelated.md)", kind: .manuscript)
        let expected = try ExportDestination.Identity(destination)
        XCTAssertThrowsError(try EpubExporter.publish(document, assets: catalog, to: destination, author: "",
                                                      expected: expected))
        XCTAssertEqual(try Data(contentsOf: destination), original)
        document.body = "[첫 장](chapter0.xhtml) [웹](https://example.org)"
        try EpubExporter.publish(document, assets: catalog, to: destination, author: "", expected: expected)
        XCTAssertEqual(try epubMember("mimetype", in: destination), Data("application/epub+zip".utf8))
    }

    func testMediaGenerationRollsBackIfDestinationWasChangedAfterConfirmation() throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("book.md")
        try Data("first".utf8).write(to: destination)
        let expected = try ExportDestination.Identity(destination)
        let id = WritingProjectID()
        let catalog = ProjectAssetCatalog(projectID: id, verifiedAssets: ["images/a.png": Data([2, 3])])
        let document = WritingDocument(id: .init(), title: "Book", body: "![이미지](images/a.png)", kind: .manuscript)
        try Data("new".utf8).write(to: destination)
        XCTAssertThrowsError(try MarkdownExporter.publish(
            document,
            assets: catalog,
            to: destination,
            expected: expected
        ))
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "new")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["book.md"])
        let fresh = try ExportDestination.Identity(destination)
        try MarkdownExporter.publish(document, assets: catalog, to: destination, expected: fresh)
        let body = try String(contentsOf: destination, encoding: .utf8)
        let relative = try XCTUnwrap(body.split(separator: "(").last?.dropLast())
        XCTAssertTrue(relative.hasPrefix("media-"))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(String(relative))), Data([2, 3]))
    }
}
