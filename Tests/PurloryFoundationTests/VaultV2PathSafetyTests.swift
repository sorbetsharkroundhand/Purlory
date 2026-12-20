@testable import PurloryFoundation
import XCTest

final class VaultV2PathSafetyTests: XCTestCase {
    func testValidateRelativeRejectsTraversalAbsoluteBackslashAndControlChars() {
        let unsafePaths = [
            "",
            "/",
            "/etc/passwd",
            "../outside.md",
            "folder/../../outside.md",
            "folder/./file.md",
            ".",
            "..",
            "folder//file.md",
            "folder\\file.md",
            "file\0.md",
            "file\n.md",
            "file\r.md",
            "file\t.md",
            "file\u{001B}.md",
            "file\u{007F}.md"
        ]

        for path in unsafePaths {
            XCTAssertThrowsError(
                try VaultV2PathSafety.validateRelative(path),
                "Expected unsafe path to fail: \(path.debugDescription)"
            ) { error in
                guard case ProjectStoreError.unsafePath = error else {
                    XCTFail("Expected ProjectStoreError.unsafePath for \(path.debugDescription), got \(error)")
                    return
                }
            }
        }
    }

    func testValidateFilenameComponentRejectsIllegalNamesAndLongUTF8() {
        let invalidNames = [
            "",
            "   ",
            ".",
            "..",
            "a/b",
            "a\\b",
            "a:b",
            "bad\0name",
            "bad\nname",
            String(repeating: "가", count: 86) // 258 UTF-8 bytes > 255
        ]

        for name in invalidNames {
            XCTAssertThrowsError(
                try VaultV2PathSafety.validateFilenameComponent(name),
                "Expected invalid filename: \(name.debugDescription)"
            ) { error in
                switch error {
                case ProjectStoreError.invalidFilename, ProjectStoreError.unsafePath:
                    break
                default:
                    XCTFail("Unexpected error for \(name.debugDescription): \(error)")
                }
            }
        }

        XCTAssertNoThrow(try VaultV2PathSafety.validateFilenameComponent("1장 - 시작.md"))
        XCTAssertNoThrow(try VaultV2PathSafety.validateFilenameComponent("Chapter 1 (2).md"))
    }

    func testSanitizeFilenamePreservesUnicodeAndRemovesReservedOrIllegalCharacters() {
        XCTAssertEqual(
            VaultV2PathSafety.sanitizeFilename("제1장: 비 오는 날 / 초안*?\"<>|"),
            "제1장- 비 오는 날 - 초안"
        )
        XCTAssertEqual(VaultV2PathSafety.sanitizeFilename("   "), "Untitled")
        XCTAssertEqual(VaultV2PathSafety.sanitizeFilename("..."), "Untitled")
        XCTAssertEqual(VaultV2PathSafety.sanitizeFilename(".purlory"), "purlory")
        XCTAssertEqual(VaultV2PathSafety.sanitizeFilename(".git"), "git")
        XCTAssertEqual(VaultV2PathSafety.sanitizeFilename("../escape"), "escape")

        let longKorean = String(repeating: "한", count: 60) // 180 bytes
        let sanitized = VaultV2PathSafety.sanitizeFilename(longKorean, maxUTF8Bytes: 100)
        XCTAssertLessThanOrEqual(sanitized.utf8.count, 100)
        XCTAssertFalse(sanitized.isEmpty)
        XCTAssertNoThrow(try VaultV2PathSafety.validateFilenameComponent(sanitized + ".md"))
    }

    func testCheckedContainmentRejectsSymlinksBrokenSymlinksAndOutsideURLs() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-path-safety-\(UUID())", isDirectory: true)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("purlory-path-outside-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let validChild = canonicalRoot.appendingPathComponent("Part 1/Scene.md")
        try FileManager.default.createDirectory(
            at: validChild.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("# Scene".utf8).write(to: validChild)

        let relative = try VaultV2PathSafety.checkedRelativePath(for: validChild, under: canonicalRoot)
        XCTAssertEqual(relative, "Part 1/Scene.md")

        // Outside file must fail
        let outsideFile = outside.appendingPathComponent("secret.md")
        try Data("secret".utf8).write(to: outsideFile)
        XCTAssertThrowsError(try VaultV2PathSafety.checkedRelativePath(
            for: outsideFile,
            under: canonicalRoot
        )) { error in
            guard case ProjectStoreError.unsafePath = error else {
                XCTFail("Expected unsafePath, got \(error)")
                return
            }
        }

        // Symlink file pointing outside must fail
        let symlinkFile = canonicalRoot.appendingPathComponent("escape.md")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: outsideFile)
        XCTAssertThrowsError(try VaultV2PathSafety.checkedRelativePath(
            for: symlinkFile,
            under: canonicalRoot
        )) { error in
            guard case ProjectStoreError.unsafePath = error else {
                XCTFail("Expected unsafePath, got \(error)")
                return
            }
        }

        // Symlink directory pointing outside must fail
        let symlinkDir = canonicalRoot.appendingPathComponent("linked-dir")
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: outside)
        let nestedThroughLink = symlinkDir.appendingPathComponent("secret.md")
        XCTAssertThrowsError(try VaultV2PathSafety.checkedRelativePath(
            for: nestedThroughLink,
            under: canonicalRoot
        )) { error in
            guard case ProjectStoreError.unsafePath = error else {
                XCTFail("Expected unsafePath, got \(error)")
                return
            }
        }

        // Broken symlink must also fail
        let brokenLink = canonicalRoot.appendingPathComponent("broken.md")
        try FileManager.default.createSymbolicLink(
            atPath: brokenLink.path,
            withDestinationPath: "/nonexistent/purlory-broken-target"
        )
        XCTAssertThrowsError(try VaultV2PathSafety.checkedRelativePath(
            for: brokenLink,
            under: canonicalRoot
        )) { error in
            guard case ProjectStoreError.unsafePath = error else {
                XCTFail("Expected unsafePath, got \(error)")
                return
            }
        }
    }
}
