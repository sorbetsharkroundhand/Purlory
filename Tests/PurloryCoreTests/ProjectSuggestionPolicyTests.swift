import Foundation
@testable import PurloryCore
@testable import PurloryInference
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class ProjectSuggestionPolicyTests: XCTestCase {
    private func snapshot(_ project: WritingProjectID, generation: UInt64) -> ProjectDocumentSnapshot {
        let key = ProjectDocumentKey(projectID: project, documentID: WritingDocumentID())
        return ProjectDocumentSnapshot(
            identity: ProjectRuntimeIdentity(key: key, generation: generation),
            title: "Draft", body: "한글", kind: .manuscript, mode: .general
        )
    }

    func testNewProjectRejectsPreviousDownloadAndRestoresOriginalConsent() throws {
        let suite = "Purlory.ProjectPolicy.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = CompletionSettings(defaults: defaults)
        settings.modelID = ""
        let controller = CompletionController(settings: settings)
        let a = WritingProjectID(), b = WritingProjectID()
        controller.noteDocumentChange(snapshot(a, generation: 1))
        controller.setAutocompleteEnabled(true)
        XCTAssertTrue(settings.autocompleteEnabled)
        controller.prepareForProjectTransition()
        XCTAssertFalse(settings.autocompleteEnabled)
        controller.noteDocumentChange(snapshot(b, generation: 2))
        controller.noteLoadProgress(0.7, modelID: settings.modelID)
        XCTAssertEqual(controller.engineState, .idle)
        XCTAssertFalse(settings.autocompleteEnabled)
        controller.noteEdit(prefix: "한글", caretLocation: 2, isComposing: false, caretAtParagraphEnd: true)
        XCTAssertFalse(controller.isPredicting)
        controller.noteDocumentChange(snapshot(a, generation: 3))
        XCTAssertTrue(settings.autocompleteEnabled)
        controller.prepareForProjectTransition()
    }

    func testLegacyChoiceOnlyMigratesPreviouslyKnownProjectsOnce() throws {
        let suite = "Purlory.ProjectPolicy.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = WritingProjectID(), b = WritingProjectID()
        defaults.set([a.rawValue.uuidString], forKey: "purlory.recentProjects")
        defaults.set("enabled", forKey: "completion.authorization")
        defaults.set("", forKey: "completion.modelID")
        let settings = CompletionSettings(defaults: defaults)
        let controller = CompletionController(settings: settings)
        controller.noteDocumentChange(snapshot(a, generation: 1))
        XCTAssertTrue(settings.autocompleteEnabled)
        defaults.set([b.rawValue.uuidString, a.rawValue.uuidString], forKey: "purlory.recentProjects")
        controller.prepareForProjectTransition()
        let restored = CompletionSettings(defaults: defaults)
        let reopened = CompletionController(settings: restored)
        reopened.noteDocumentChange(snapshot(b, generation: 2))
        XCTAssertFalse(restored.autocompleteEnabled)
        reopened.setAutocompleteEnabled(true)
        reopened.noteDocumentChange(snapshot(a, generation: 3))
        reopened.setAutocompleteEnabled(false)
        reopened.noteDocumentChange(snapshot(b, generation: 4))
        XCTAssertTrue(restored.autocompleteEnabled)
        reopened.noteDocumentChange(snapshot(a, generation: 5))
        XCTAssertFalse(restored.autocompleteEnabled)
        reopened.prepareForProjectTransition()
    }
}
