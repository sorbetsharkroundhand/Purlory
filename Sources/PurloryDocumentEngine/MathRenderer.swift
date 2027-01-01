import AppKit
import SwiftMath

// MARK: - LaTeX renderer (SwiftMath)

/// Renders and caches LaTeX images on the main actor alongside editor updates and drawing (#45).
@MainActor
package enum MathRenderer {
    /// Byte-bounded LRU eviction avoids clearing the entire cache during math-heavy typing (#53).
    private static var cache = ImageLRU(budgetBytes: mathCacheBudgetBytes)
    private nonisolated static let mathCacheBudgetBytes = 64 * 1024 * 1024

    /// Tests can exercise eviction with a smaller byte budget (#53).
    package static func _testResetCache(budgetBytes: Int? = nil) {
        cache = ImageLRU(budgetBytes: budgetBytes ?? mathCacheBudgetBytes)
    }

    /// Returns nil for invalid LaTeX so the editor can retain its source text.
    /// Display blocks use `.display`; inline atoms use `.text` (#20).
    package static func image(
        latex: String, color: NSColor, fontSize: CGFloat,
        labelMode: MTMathUILabelMode = .display, isCompleteDisplay: Bool = true
    ) -> NSImage? {
        render(
            latex: latex,
            color: color,
            fontSize: fontSize,
            labelMode: labelMode,
            isCompleteDisplay: isCompleteDisplay
        ).image
    }

    /// Returns an image or a parsing error for the editor to display (#22).
    package static func render(
        latex: String, color: NSColor, fontSize: CGFloat,
        labelMode: MTMathUILabelMode = .display, isCompleteDisplay: Bool = true
    ) -> (image: NSImage?, error: String?) {
        let equation = project(latex, labelMode: labelMode, isCompleteDisplay: isCompleteDisplay)
        return render(equation: equation, color: color, fontSize: fontSize, labelMode: labelMode)
    }

    /// Already projected by the editor. A header without a formula must leave raw source visible.
    package static func render(
        equation: String, color: NSColor, fontSize: CGFloat, labelMode: MTMathUILabelMode = .display
    ) -> (image: NSImage?, error: String?) {
        guard !equation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (nil, nil) }
        let key = "\(labelMode == .display ? "D" : "T")|\(fontSize)|\(color.description)|\(equation)"
        if let hit = cache.find(key) { return (hit, nil) }
        let adapted = adapt(equation, labelMode: labelMode)
        let (error, image) = typeset(adapted, color: color, fontSize: fontSize, labelMode: labelMode)
        guard error == nil, let image, image.size.width > 0 else {
            return (nil, error?.localizedDescription ?? "수식을 해석하지 못했어요")
        }
        // Estimate RGBA storage with a 2x allowance for LRU accounting.
        let bytes = max(1, Int(image.size.width) * Int(image.size.height) * 4 * 2)
        cache.insert(key: key, image: image, bytes: bytes)
        return (image, nil)
    }

    /// Shared by editor display and background EPUB export without touching the main-actor cache.
    package nonisolated static func uncachedImage(
        latex: String, color: NSColor, fontSize: CGFloat, labelMode: MTMathUILabelMode = .display,
        isCompleteDisplay: Bool = true
    ) -> (NSError?, NSImage?) {
        typeset(
            renderingSource(latex, labelMode: labelMode, isCompleteDisplay: isCompleteDisplay),
            color: color,
            fontSize: fontSize,
            labelMode: labelMode
        )
    }

    private nonisolated static func typeset(
        _ adapted: String, color: NSColor, fontSize: CGFloat, labelMode: MTMathUILabelMode
    ) -> (NSError?, NSImage?) {
        let renderer = MTMathImage(
            latex: adapted,
            fontSize: fontSize,
            textColor: color,
            labelMode: labelMode
        )
        if labelMode == .display {
            // Leave room for antialiased glyph overhangs at the image boundary.
            // Inline atoms keep their existing metrics and baseline alignment.
            renderer.contentInsets = .init(top: 2, left: 2, bottom: 2, right: 2)
        }
        let (error, image) = renderer.asImage()
        guard let image, image.size.width > renderer.contentInsets.left + renderer.contentInsets.right else {
            return (error, nil)
        }
        return (error, image)
    }

    /// Parses and validates LaTeX into a SwiftMath AST for native EPUB MathML export,
    /// requiring the same non-empty typeset bounds as visual rendering.
    package nonisolated static func parsedMathList(
        equation: String, labelMode: MTMathUILabelMode = .display
    ) -> MTMathList? {
        let adapted = adapt(equation, labelMode: labelMode)
        guard !adapted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var error: NSError?
        guard let list = MTMathListBuilder.build(fromString: adapted, error: &error),
              error == nil,
              typeset(adapted, color: .black, fontSize: 16, labelMode: labelMode).1 != nil
        else {
            return nil
        }
        return list
    }

    /// Adapts display/inline LaTeX for SwiftMath rendering without mutating the user's source.
    ///
    /// 1. TeX treats an escaped physical newline (`\` + newline) as a control space. SwiftMath's
    ///    command reader accepts `\ ` but not a physical newline, so adapt only that token.
    /// 2. For display blocks (`labelMode == .display`), plain multi-line equations without an
    ///    explicit LaTeX environment (`\begin{...}`) or explicit row breaks (`\\`, `\cr`, `\newline`)
    ///    are wrapped in `\begin{gather}...\end{gather}` (or joined with `\\` when `&` is present)
    ///    so lines stack vertically instead of silently collapsing into a single horizontal run.
    ///    Explicit environments, explicit `\\`, and multi-line single expressions with braces
    ///    spanning lines (such as `\frac{\n...\n}{\n...\n}`) are preserved verbatim.
    package nonisolated static func renderingSource(
        _ latex: String,
        labelMode: MTMathUILabelMode = .display, isCompleteDisplay: Bool = true
    ) -> String {
        let equation = project(latex, labelMode: labelMode, isCompleteDisplay: isCompleteDisplay)
        return adapt(equation, labelMode: labelMode)
    }

    private nonisolated static func project(
        _ latex: String, labelMode: MTMathUILabelMode, isCompleteDisplay: Bool
    ) -> String {
        guard labelMode == .display, isCompleteDisplay else { return latex }
        return MathGraphSource.extract(rawSource: latex, isCompleteDisplay: true).equationSource
    }

    private nonisolated static func adapt(_ equation: String, labelMode: MTMathUILabelMode) -> String {
        let escapedNewlinesAdapted = adaptEscapedPhysicalNewlines(equation)
        guard labelMode == .display else { return escapedNewlinesAdapted }
        if equation.drop(while: \.isWhitespace).prefix(3).lowercased() == "csv",
           equation.utf16.prefix(4097).count <= 4096,
           case .compiled(let data) = EngineeringData.compile(equation), let first = data.observations.first {
            return "\\mathrm{CSV}\\cdot \(data.observations.count)\\quad(x,y)\\quad(\(decimal(first.x)),\(decimal(first.y)))"
        }
        var display = escapedNewlinesAdapted
        if display.contains("θ") {
            // SwiftMath silently drops a literal Greek theta from both image and AST.
            display = display.replacingOccurrences(of: "θ", with: "\\theta ")
        }
        if display.contains("^(") {
            display = groupExponents(display)
        }
        return normalizePlainMultilineDisplaySource(display)
    }

    /// The engineering grammar allows ^(expression). SwiftMath otherwise
    /// treats just the opening parenthesis as the entire superscript.
    private nonisolated static func groupExponents(_ equation: String) -> String {
        var result = ""
        var groups: [Bool] = []
        for character in equation {
            if character == "(" {
                let exponent = result.last == "^"
                groups.append(exponent)
                result.append(exponent ? "{" : "(")
            } else if character == ")", let exponent = groups.popLast() {
                result.append(exponent ? "}" : ")")
            } else {
                result.append(character)
            }
        }
        return groups.isEmpty ? result : equation
    }

    private nonisolated static func adaptEscapedPhysicalNewlines(_ latex: String) -> String {
        var result = "", backslashes = 0
        for character in latex {
            if character == "\\" { backslashes += 1
                continue
            }
            if backslashes > 0 {
                result += String(repeating: "\\", count: backslashes)
                if character.isNewline, backslashes % 2 == 1 { result += " " }
                backslashes = 0
            }
            result.append(character)
        }
        result += String(repeating: "\\", count: backslashes)
        return result
    }

    private nonisolated static func normalizePlainMultilineDisplaySource(_ latex: String) -> String {
        let lines = latex
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else { return latex }

        // Preserve any explicit LaTeX environment (`\begin{aligned}`, `gather`, `cases`, `matrix`, etc.).
        if latex.contains("\\begin{") || latex.contains("\\end{") {
            return latex
        }
        // Preserve explicit TeX row breaks (`\\`, `\cr`, `\newline`).
        if containsExplicitRowBreak(latex) {
            return latex
        }

        // Preserve single expressions formatted across multiple lines with unbalanced per-line
        // braces or trailing script/argument starters (e.g. `\frac{\n a\n}{\n b\n}`).
        for (index, line) in lines.enumerated() {
            guard hasBalancedBracesPerLine(line) else { return latex }
            if index < lines.count - 1, line.hasSuffix("^") || line.hasSuffix("_") {
                return latex
            }
            if index > 0, line.hasPrefix("{") || line.hasPrefix("[") {
                return latex
            }
        }

        let joined = lines.joined(separator: " \\\\ ")
        if lines.contains(where: containsUnescapedAmpersand) {
            // SwiftMath's `gather` requires 1 column; default table via `\\` handles alignment tabs.
            return joined
        }
        return "\\begin{gather}\(joined)\\end{gather}"
    }

    private nonisolated static func containsExplicitRowBreak(_ latex: String) -> Bool {
        let chars = Array(latex)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\" {
                var slashCount = 0
                while i < chars.count, chars[i] == "\\" {
                    slashCount += 1
                    i += 1
                }
                if slashCount >= 2 {
                    return true
                }
                // Check for `\cr` or `\newline` command token.
                let cmdStart = i
                while i < chars.count, chars[i].isASCII, chars[i].isLetter {
                    i += 1
                }
                if i > cmdStart {
                    let cmd = String(chars[cmdStart ..< i])
                    if cmd == "cr" || cmd == "newline" {
                        return true
                    }
                }
            } else {
                i += 1
            }
        }
        return false
    }

    private nonisolated static func hasBalancedBracesPerLine(_ line: String) -> Bool {
        var depth = 0
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth < 0 { return false }
            }
        }
        return depth == 0
    }

    private nonisolated static func containsUnescapedAmpersand(_ line: String) -> Bool {
        var escaped = false
        for ch in line {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "&" { return true }
        }
        return false
    }

    /// Draws the error and original LaTeX with a dashed red outline distinct from valid math (#22).
    package static func failurePlaceholder(
        message: String, latex: String, color: NSColor
    ) -> NSImage {
        let width = max(260, min(560, CGFloat(latex.count) * fontSize0 * 0.42))
        let height: CGFloat = 58
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        defer { image.unlockFocus() }

        let box = NSRect(x: 1, y: 1, width: width - 2, height: height - 2)
        let rounded = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        NSColor.systemRed.withAlphaComponent(0.06).setFill()
        rounded.fill()
        let dashed: [CGFloat] = [4, 4]
        NSColor.systemRed.withAlphaComponent(0.55).setStroke()
        rounded.setLineDash(dashed, count: 2, phase: 0)
        rounded.lineWidth = 1.5
        rounded.stroke()

        let text = NSMutableAttributedString()
        text.append(NSAttributedString(string: "⚠︎  수식을 해석하지 못했어요", attributes: [
            .font: PurloryFonts.ui(12, weight: .semibold),
            .foregroundColor: color
        ]))
        text.append(NSAttributedString(string: "\n\(message)", attributes: [
            .font: PurloryFonts.ui(10.5),
            .foregroundColor: NSColor.systemRed.withAlphaComponent(0.9)
        ]))
        let trimmedLatex = latex.replacingOccurrences(of: "\n", with: " ⏎ ")
        text.append(NSAttributedString(string: "\n\(trimmedLatex)", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: color.withAlphaComponent(0.75)
        ]))
        let bounds = text.boundingRect(
            with: NSSize(width: width - 24, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin]
        )
        text.draw(with: NSRect(
            x: 12, y: (height - bounds.height) / 2,
            width: width - 24, height: bounds.height
        ),
        options: [.usesLineFragmentOrigin])
        return image
    }

    /// Converts a rendered image to PDF data for the copy action (#22).
    package static func pdfData(from image: NSImage) -> Data? {
        var box = CGRect(origin: .zero, size: image.size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return nil }
        let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        image.draw(in: box)
        NSGraphicsContext.restoreGraphicsState()
        context.closePDF()
        return data as Data
    }

    private static let fontSize0: CGFloat = 14
}
