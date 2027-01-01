import AppKit
import Foundation
@testable import PurloryCore
import PurloryStorageTestSupport
@testable import PurloryWorkspaceUI
import XCTest

final class EpubArchiveValidationTests: XCTestCase {
    func testNavigationNestsRealHeadingsAndResolvesEachFragmentInReadingOrder() async throws {
        let body = """
        # First & <A>
        ## **중복**
        ```md
        # Code
        ## Example
        ```
        $$
        ## Formula
        $$
        #### [Part & <B>](https://example.test/a?x=1&y=2)
        ##### Child
        ###### Detail
        ### Next
        ## 중복
        ####### Literal
        ##NoSpace
        # Second
        <p align="center">### Finale</p>
        """
        try await withExport(body: body, kind: .manuscript) { archive in
            let nav = try XMLDocument(data: epubMember("OEBPS/nav.xhtml", in: archive))
            let links = try nav.nodes(forXPath: "//*[local-name()='nav']//*[local-name()='a']")
            XCTAssertEqual(links.compactMap(\.stringValue), [
                "First & <A>", "중복", "Part & <B>", "Child", "Detail", "Next", "중복", "Second", "Finale"
            ])
            XCTAssertEqual(try links.map { try $0.nodes(forXPath: "ancestor::*[local-name()='ol']").count },
                           [1, 2, 3, 4, 5, 3, 2, 1, 2])

            var targets: [String] = []
            for (index, levels) in [[2, 4, 5, 6, 3, 2], [3]].enumerated() {
                let page = "chapter\(index).xhtml"
                targets.append(page)
                let chapter = try XMLDocument(data: epubMember("OEBPS/\(page)", in: archive))
                let headings = try chapter.nodes(forXPath: "//*[@id]")
                XCTAssertEqual(headings.compactMap(\.localName), levels.map { "h\($0)" })
                for heading in headings {
                    let id = try XCTUnwrap((heading as? XMLElement)?.attribute(forName: "id")?.stringValue)
                    XCTAssertFalse(id.isEmpty)
                    targets.append("\(page)#\(id)")
                }
                if index == 0 {
                    let link = try chapter.nodes(forXPath: "//*[local-name()='h4']/*[local-name()='a']/@href")
                    XCTAssertEqual(link.first?.stringValue, "https://example.test/a?x=1&y=2")
                }
            }
            XCTAssertEqual(Set(targets).count, targets.count)
            XCTAssertEqual(links.compactMap { ($0 as? XMLElement)?.attribute(forName: "href")?.stringValue }, targets)
        }
    }

    func testNavigationKeepsLiteralMarkdownInsideHeadingCode() async throws {
        let body = """
        # Code and examples
        ## **Literal** `**bold**` and `[x](url)`
        ### [Link with `x==1`](https://example.test) and `<font color="#333333">a</font>`
        """
        try await withExport(body: body, kind: .manuscript) { archive in
            let nav = try XMLDocument(data: epubMember("OEBPS/nav.xhtml", in: archive))
            let data = try epubMember("OEBPS/chapter0.xhtml", in: archive)
            // XMLDocument drops whitespace-only text between inline elements.
            let chapter = try XCTUnwrap(String(data: data, encoding: .utf8))
            XCTAssertTrue(chapter.contains("<strong>Literal</strong> <code>**bold**</code> and <code>[x](url)</code>"))
            XCTAssertTrue(chapter.contains(##"<code>&lt;font color="#333333"&gt;a&lt;/font&gt;</code>"##))
            let labels = try nav.nodes(forXPath: "//*[local-name()='a']").compactMap(\.stringValue)
            XCTAssertEqual(labels, [
                "Code and examples",
                "Literal **bold** and [x](url)",
                ##"Link with x==1 and <font color="#333333">a</font>"##
            ])
        }
    }

    func testNavigationUsesDocumentTitleForNotesWithoutLevelOneHeadings() async throws {
        try await withExport(body: "Intro\n### Detail\n## C# & x=2", kind: .note) { archive in
            let nav = try XMLDocument(data: epubMember("OEBPS/nav.xhtml", in: archive))
            let links = try nav.nodes(forXPath: "//*[local-name()='a']")
            XCTAssertEqual(links.compactMap(\.stringValue), ["Export & compatibility", "Detail", "C# & x=2"])
            XCTAssertEqual(try links.map { try $0.nodes(forXPath: "ancestor::*[local-name()='ol']").count },
                           [1, 2, 2])
        }
    }

    func testSavedPlotArchiveContainsAccessibleDeduplicatedPNGAndEquationOnlyMathML() async throws {
        let pin = "$$\n% plot: v=1, x=[-4,4], y=[-4,4], grid=0, a=2\ny=ax\n$$"
        let body = [pin, pin, pin.replacingOccurrences(of: "a=2", with: "a=1")].joined(separator: "\n")
        try await withExport(body: body, kind: .manuscript) { archive in
            let page = "OEBPS/chapter0.xhtml"
            try assertValidXML(page, in: archive)
            try assertValidXML("OEBPS/content.opf", in: archive)
            let chapter = try XCTUnwrap(String(bytes: epubMember(page, in: archive), encoding: .utf8))
            let opf = try XCTUnwrap(String(bytes: epubMember("OEBPS/content.opf", in: archive), encoding: .utf8))
            XCTAssertTrue(opf.contains(#"properties="mathml""#))
            XCTAssertFalse(chapter.contains("plot:"))
            XCTAssertEqual(chapter.components(separatedBy: #"alttext="LaTeX: y=ax""#).count, 4)
            let paths = chapter.matches(of: /<img src="(images\/plot-[a-f0-9]+\.png)"/).map { String($0.1) }
            XCTAssertEqual(paths.count, 3, chapter)
            XCTAssertEqual(Set(paths).count, 2)
            XCTAssertEqual(paths.first, paths.dropFirst().first)
            XCTAssertNotEqual(paths.first, paths.last)
            XCTAssertEqual(opf.components(separatedBy: #"media-type="image/png""#).count, 3)
            XCTAssertTrue(chapter.contains("a=2"))
            XCTAssertTrue(chapter.contains("x=[-4,4]"))
            for path in Set(paths) {
                XCTAssertEqual(opf.components(separatedBy: "href=\"\(path)\"").count, 2)
                let data = try epubMember("OEBPS/" + path, in: archive)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
                XCTAssertEqual(bitmap.pixelsWide * 2, bitmap.pixelsHigh * 5)
                XCTAssertGreaterThanOrEqual(bitmap.pixelsWide, 1200)
                // x = 1 projects to 5/8 across this viewport, and y = a to 1/4 or 3/8 down.
                let y = path == paths.first ? bitmap.pixelsHigh / 4 : bitmap.pixelsHigh * 3 / 8
                let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide * 5 / 8, y: y)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(color.blueComponent, color.redComponent + 0.2)
                XCTAssertGreaterThan(
                    try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB)).redComponent,
                    0.95
                )
            }
        }
    }

    func testOnlyCompleteSupportedPinsPublishFigures() async throws {
        let pin = "$$\n% plot: v=1\ny=x\n$$"
        let body = [
            "$x$",
            "$$y=x$$",
            "```latex\n\(pin)\n```",
            "$$\n% plot: v=8\ny=x\n$$",
            "$$\n% plot: a=3\ny=x\n$$",
            "$$\n% plot: v=1\ny=x"
        ].joined(separator: "\n")
        try await withExport(body: body, kind: .manuscript) { archive in
            try assertValidXML("OEBPS/chapter0.xhtml", in: archive)
            let bytes = try epubMember("OEBPS/chapter0.xhtml", in: archive)
            let chapter = try XCTUnwrap(String(bytes: bytes, encoding: .utf8))
            XCTAssertFalse(chapter.contains("<img"))
            XCTAssertTrue(chapter.contains("<math"))
            XCTAssertTrue(chapter.contains("plot: v=1"))
            let opf = try XCTUnwrap(String(bytes: epubMember("OEBPS/content.opf", in: archive), encoding: .utf8))
            XCTAssertFalse(opf.contains("image/png"))
        }
    }

    func testManuscriptAndNoteArchivesPreserveContentWithWellFormedXML() async throws {
        let body = """
        # First chapter
        A & B < C
        [link](https://example.test/?q="word"&page=1)
        `**literal** $x$`
        ```swift
        let comparison = a < b
        ```
        앞 $x^2$ 뒤
        # Second chapter
        마지막 문장입니다.
        """
        for kind in [WritingDocument.Kind.manuscript, .note] {
            try await withExport(body: body, kind: kind) { archive in
                for member in [
                    "META-INF/container.xml",
                    "OEBPS/content.opf",
                    "OEBPS/nav.xhtml",
                    "OEBPS/chapter0.xhtml",
                    "OEBPS/chapter1.xhtml"
                ] {
                    try assertValidXML(member, in: archive)
                }
                XCTAssertEqual(try epubMember("mimetype", in: archive), Data("application/epub+zip".utf8))
                let first = try XCTUnwrap(String(
                    bytes: epubMember("OEBPS/chapter0.xhtml", in: archive),
                    encoding: .utf8
                ))
                XCTAssertTrue(first.contains("A &amp; B &lt; C"))
                XCTAssertTrue(first.contains("<code>**literal** $x$</code>"))
                XCTAssertTrue(first.contains("<pre><code class=\"language-swift\">let comparison = a &lt; b"))
                XCTAssertTrue(first.contains("<msup>"))
                let last = try XCTUnwrap(String(
                    bytes: epubMember("OEBPS/chapter1.xhtml", in: archive),
                    encoding: .utf8
                ))
                XCTAssertTrue(last.contains("마지막 문장입니다."))
            }
        }
    }

    /// In-progress Markdown is valid editor input; an open fence must not leave
    /// the exported chapter's pre/code elements open and make the book unreadable.
    func testUnclosedCodeFenceStillProducesWellFormedXHTMLForBothDocumentKinds() async throws {
        for kind in [WritingDocument.Kind.manuscript, .note] {
            try await withExport(body: "Before\n```swift\nlet value = a < b && b > c", kind: kind) { archive in
                try assertValidXML("OEBPS/chapter0.xhtml", in: archive)
                let chapter = try XCTUnwrap(String(
                    bytes: epubMember("OEBPS/chapter0.xhtml", in: archive),
                    encoding: .utf8
                ))
                XCTAssertTrue(chapter.contains("let value = a &lt; b &amp;&amp; b &gt; c"))
            }
        }
    }

    private func withExport(
        body: String, kind: WritingDocument.Kind, inspect: (URL) throws -> Void
    ) async throws {
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var project = projectFixture()
        project.documents[0].title = "Export & compatibility"
        project.documents[0].body = body
        project.documents[0].kind = kind
        try await store.save(project)
        let catalog = try await store.assetCatalog(id: project.id)
        let archive = root.appendingPathComponent("book.epub")
        try await EpubExporter.exportAsync(project.documents[0], assets: catalog, to: archive)
        try inspect(archive)
    }

    private func assertValidXML(
        _ member: String, in archive: URL, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let parser = XMLParser(data: try epubMember(member, in: archive))
        XCTAssertTrue(parser.parse(), "\(member): \(parser.parserError?.localizedDescription ?? "Invalid XML")",
                      file: file, line: line)
    }
}
