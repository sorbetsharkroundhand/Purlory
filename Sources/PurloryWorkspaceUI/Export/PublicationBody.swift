import AppKit
import PurloryDocumentEngine
import PurloryFoundation

/// Project the frozen manuscript once. Keep the original document for Markdown and EPUB.
struct PublicationBody {
    private enum Block {
        case prose(String)
        case display(MathGraphSource)
    }

    private var blocks: [Block] = []
    private(set) var mathCount = 0
    private(set) var media: Set<String> = []

    init(_ body: String) throws {
        let definitions = ImageReferenceParser.collectDefinitions(in: body)
        var fence = MarkdownFenceTracker()
        var prose: [String] = [], math: [String] = []
        for line in body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            try Task.checkCancellation()
            if !math.isEmpty {
                math.append(line)
                guard BlockTextView.isMultilineMathCloserLine(line) else { continue }
                let raw = math.joined(separator: "\n")
                let display = MathGraphSource.extract(
                    rawSource: raw,
                    isCompleteDisplay: true,
                    delimiterForm: .multiline
                )
                mathCount += 1
                if display.directiveRange != nil {
                    if !prose.isEmpty { blocks.append(.prose(prose.joined(separator: "\n"))) }
                    prose.removeAll()
                    blocks.append(.display(display))
                } else { prose.append(raw) }
                math.removeAll()
                continue
            }
            if !fence.consumeLine(line) {
                if BlockTextView.isMultilineMathOpenerLine(line) {
                    math.append(line)
                    continue
                }
                if let image = ImageReferenceParser.parse(line, definitions: definitions) {
                    media.insert(image.destinationRaw)
                } else { mathCount += MathScanner.regions(in: line).count }
            }
            prose.append(line)
        }
        prose += math // Unclosed input remains literal.
        if !prose.isEmpty { blocks.append(.prose(prose.joined(separator: "\n"))) }
    }

    enum Piece {
        case text(String)
        case formula(Data, String)
        case plot(Data, String)
    }

    /// Preview and print use the same equations and fixed publication palette.
    /// Only the preview is limited to the first 4,000 characters.
    func pieces(limit: Int = .max) throws -> [Piece] {
        var result: [Piece] = []
        var remaining = limit
        var plots: [String: Data] = [:]
        for block in blocks {
            try Task.checkCancellation()
            guard remaining > 0 else { break }
            switch block {
            case .prose(let text):
                let prefix = String(text.prefix(remaining))
                result.append(.text(prefix))
                remaining -= prefix.count
            case .display(let display):
                remaining -= display.rawSource.count
                let equation = display.equationSource
                guard let formula = autoreleasepool(invoking: { EpubExporter.mathPNG(equation) }) else {
                    result.append(.text(equation))
                    continue
                }
                result.append(.formula(formula, equation))
                guard let plot = SavedMathPlot(display) else { continue }
                let key = plot.publicationKey
                if let bytes = try plots[key] ?? plot.publicationPNG() {
                    plots[key] = bytes
                    result.append(.plot(bytes, plot.altText))
                }
            }
        }
        return result
    }

    @MainActor static func printText(_ pieces: [Piece], width: CGFloat) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        let output = NSMutableAttributedString()
        func append(_ text: String) {
            output.append(NSAttributedString(string: text, attributes: [
                .font: PurloryFonts.serif(12), .foregroundColor: NSColor.black, .paragraphStyle: style
            ]))
        }
        for (index, piece) in pieces.enumerated() {
            if index > 0 { append("\n") }
            switch piece {
            case .text(let text): append(text)
            case .formula(let bytes, let label), .plot(let bytes, let label):
                guard let image = NSImage(data: bytes), image.size.width > 0 else {
                    append(label)
                    continue
                }
                let attachment = NSTextAttachment()
                let scale = min(1, width / image.size.width)
                image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
                image.accessibilityDescription = label
                attachment.image = image
                attachment.bounds = NSRect(origin: .zero, size: image.size)
                output.append(NSAttributedString(attachment: attachment))
            }
        }
        if output.length == 0 { append("(빈 원고)") }
        return output
    }
}
