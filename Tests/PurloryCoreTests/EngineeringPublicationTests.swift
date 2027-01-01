import AppKit
@testable import PurloryCore
@testable import PurloryDocumentEngine
@testable import PurloryStorage
import PurloryStorageTestSupport
@testable import PurloryWorkspaceUI
import XCTest

final class EngineeringPublicationTests: XCTestCase {
    private let csv = "csv\nx,y\n0,1\n1,3\n2,4\n3,8"

    @MainActor func testCompactDataLabelKeepsSourceAndGreekSymbols() throws {
        let raw = "% plot: v=2, kind=data\n" + csv
        let image = try XCTUnwrap(MathRenderer.image(latex: raw, color: .black, fontSize: 16))
        XCTAssertLessThan(image.size.height, 36)
        let preview = MathRenderer.renderingSource(raw)
        XCTAssertTrue(preview.contains("CSV"))
        XCTAssertTrue(preview.contains("4"))
        XCTAssertTrue(preview.contains("(x,y)"))
        XCTAssertTrue(preview.contains("(0,1)"))
        XCTAssertEqual(MathGraphSource.extract(rawSource: raw, isCompleteDisplay: true).equationSource, csv)
        XCTAssertEqual(MathRenderer.renderingSource(csv, labelMode: .text), csv)
        XCTAssertFalse(MathRenderer.renderingSource("csv\n0,1\nincomplete").contains("CSV"))
        let polar = try XCTUnwrap(EpubExporter.mathML("r(θ)=cos(3θ)"))
        XCTAssertEqual(polar.components(separatedBy: ">θ</mi>").count, 3, polar)
        let power = try XCTUnwrap(EpubExporter.mathML("z(t)=e^(i*t)"))
        XCTAssertTrue(power.contains("<msup>"))
        XCTAssertTrue(power.contains(">t</mi></mrow></msup>"), power)
    }

    func testEngineeringArchiveRetainsEveryEquationAndSavedPlot() async throws {
        let examples = [
            ("cartesian", "y=x^2"),
            ("surface", #"z=\sin(x)\cos(y)"#),
            ("vector", "F(x,y)=(-y,x)"),
            ("matrix", #"A=\begin{bmatrix}1&2\\0&1\end{bmatrix}"#),
            ("polar", "r(θ)=cos(3θ)"),
            ("parametric", #"(\cos(t),\sin(t))"#),
            ("complex", #"z(t)=\cos(t)+i\sin(t)"#),
            ("data", csv)
        ]
        let body = examples.map { kind, equation in "$$\n% plot: v=2, kind=\(kind)\n\(equation)\n$$" }
            .joined(separator: "\n")
        let root = try temporaryProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let document = WritingDocument(id: .init(), title: "Engineering", body: body, kind: .manuscript)
        let catalog = ProjectAssetCatalog(projectID: .init(), verifiedAssets: [:])
        let archive = root.appendingPathComponent("book.epub")
        try await EpubExporter.exportAsync(document, assets: catalog, to: archive)
        let bytes = try epubMember("OEBPS/chapter0.xhtml", in: archive)
        let chapter = try XMLDocument(data: bytes)
        let manifest = try XMLDocument(data: epubMember("OEBPS/content.opf", in: archive))
        XCTAssertFalse(try XCTUnwrap(String(data: bytes, encoding: .utf8)).contains("% plot:"))
        let figures = try chapter.nodes(forXPath: "//*[local-name()='img']").compactMap { $0 as? XMLElement }
        XCTAssertEqual(figures.count, examples.count)
        let equations = try chapter.nodes(forXPath: "//*[local-name()='math']/@alttext").compactMap(\.stringValue)
        XCTAssertEqual(equations, examples.dropLast().map { "LaTeX: " + $0.1 })
        let data = try chapter.nodes(forXPath: "//*[local-name()='pre']/*[local-name()='code']").first
        XCTAssertEqual(data?.stringValue, csv)
        for (image, example) in zip(figures, examples) {
            let path = try XCTUnwrap(image.attribute(forName: "src")?.stringValue)
            XCTAssertEqual(
                try manifest.nodes(forXPath: "//*[@href='\(path)' and @media-type='image/png']").count,
                1,
                path
            )
            let text = try XCTUnwrap(image.attribute(forName: "alt")?.stringValue)
            XCTAssertTrue(text.contains("kind=" + example.0), text)
            let png = try epubMember("OEBPS/" + path, in: archive)
            XCTAssertNotNil(NSBitmapImageRep(data: png))
        }
        let markdown = root.appendingPathComponent("book.md")
        try MarkdownExporter.export(document, assets: catalog, to: markdown)
        XCTAssertEqual(try Data(contentsOf: markdown), Data(body.utf8))
    }
}
