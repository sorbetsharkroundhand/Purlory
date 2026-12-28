import AppKit
@testable import PurloryFoundation
@testable import PurloryStorage
@testable import PurloryWorkspaceUI
import SwiftUI
import XCTest

final class VaultConflictComparisonTests: XCTestCase {
    private func external(_ text: String, local: String = "초고", deleted: Bool = false) -> VaultV2Conflict {
        VaultV2Conflict(projectID: WritingProjectID(), generation: 1, documentID: WritingDocumentID(),
                        relativePath: "test.md", localUnsavedBody: local, externalDiskBody: text,
                        baseContentHash: "base", externalContentHash: "external", isExternalDeletion: deleted)
    }

    func testExternalPreviewPreservesDifferencesAfterTheFirstFourHundredCharacters() {
        let original = String(repeating: "같은 문단\n", count: 201)
        let conflict = external(original + "새로운 결말", local: original + "기존 결말")
        let comparison = VaultConflictComparison(external: conflict)
        XCTAssertEqual(comparison.columns.map(\.text), [original + "기존 결말", original + "새로운 결말"])
        XCTAssertEqual(comparison.firstChange, original.utf16.count)
    }

    @MainActor
    func testLongConflictViewScrollsBothReadOnlyPanesToTheFirstChange() {
        _ = NSApplication.shared
        let prefix = String(repeating: "일치하는 문단\n", count: 100)
        let conflict = external(prefix + "외부", local: prefix + "로컬")
        let view = NSHostingView(rootView: VaultConflictComparisonView(
            comparison: .init(external: conflict),
            theme: .light
        ))
        view.frame = NSRect(x: 0, y: 0, width: 620, height: 210)
        view.layoutSubtreeIfNeeded()
        func readers(_ node: NSView) -> [NSTextView] {
            if let reader = node as? NSTextView { return [reader] }
            return node.subviews.flatMap { readers($0) }
        }
        let panes = readers(view)
        XCTAssertEqual(panes.count, 2)
        for pane in panes {
            XCTAssertFalse(pane.isEditable)
            XCTAssertTrue(pane.isSelectable)
            XCTAssertGreaterThan(pane.visibleRect.minY, 0)
        }
    }

    func testDeletionIsNotAnEmptyFile() {
        let empty = VaultConflictComparison(external: external(""))
        let deleted = VaultConflictComparison(external: external("", deleted: true))
        XCTAssertNotEqual(empty.columns.last?.text, deleted.columns.last?.text)
        XCTAssertTrue(deleted.columns.last?.text.contains("삭제") == true)
        XCTAssertTrue(empty.columns.last?.text.contains("비어") == true)
    }

    func testCloudAndRebaselineRespectBinaryAndMissingSides() {
        let record = VaultCloudKitRecordID(zoneName: "zone", recordName: "test", recordType: .asset)
        let conflict = VaultCloudKitConflict(recordID: record, relativePath: "image", title: "asset",
                                             localData: Data([0xFF]), remoteData: Data(), localContentHash: "local",
                                             remoteContentHash: "remote", remoteDeviceID: "device",
                                             isRemoteDeletion: true)
        let cloud = VaultConflictComparison(cloud: conflict)
        XCTAssertTrue(cloud.columns.first?.text.contains("바이너리") == true)
        XCTAssertTrue(cloud.columns.last?.text.contains("삭제") == true)
        let preview = VaultCloudKitRebaselinePreview(conflictID: conflict.id, localDraftText: "local",
                                                     currentDiskText: "", currentDiskHash: nil,
                                                     remoteText: "", isRemoteDeletion: true, diskExists: false)
        let rebase = VaultConflictComparison(rebaseline: preview)
        XCTAssertEqual(rebase.columns.count, 3)
        XCTAssertEqual(rebase.columns[0].text, "local")
        XCTAssertTrue(rebase.columns[1].text.contains("없") == true)
        XCTAssertTrue(rebase.columns[2].text.contains("삭제") == true)
    }
}
