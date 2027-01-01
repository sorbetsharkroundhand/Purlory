import Foundation

package enum MathGraphKind: String, CaseIterable {
    case cartesian, polar, parametric, complex, surface, vector, matrix, data
}

/// Recognize explicit graph forms only. Substrings keep the offsets of the
/// authored equation while the scalar compiler handles all arithmetic.
enum EngineeringLanguage {
    static func compile(_ text: String) -> MathCompileResult? {
        let source = text[...].trimmedGraphPart
        let invalid = MathCompileDiagnostic(
            code: .invalidGraph,
            range: NSRange(source.startIndex ..< source.endIndex, in: text)
        )
        let components = MathExpressionCompiler.components
        do {
            if source.hasPrefix("(") || source.hasPrefix(#"\left("#) {
                guard let pair = pair(source) else { return nil }
                return try parametric(pair, invalid)
            }
            guard let (label, body) = assignment(source) else { return nil }
            switch label {
            case "x(t)":
                let lines = source.split(whereSeparator: \.isNewline)
                guard lines.count == 2, let (_, x) = assignment(lines[0]), let (yLabel, y) = assignment(lines[1]),
                      yLabel == "y(t)" else { throw invalid }
                return try parametric([x, y], invalid)
            case "r(t)", "r(θ)", #"r(\theta)"#:
                return try .compiled(components([body], [label], .polar, label == "r(t)" ? "t" : "θ", ["r"]))
            case "z(t)":
                let program = try components([body], [label], .complex, "t", ["z"])
                guard let row = program.rows.first, row.instructions.contains(.x),
                      let parts = ComplexComponents.lower(row) else { throw invalid }
                return .compiled(MathCompiledProgram(
                    rows: parts,
                    sharedParameters: program.sharedParameters,
                    kind: .complex
                ))
            case "z":
                return try .compiled(components([body], [label], .surface, "x", ["z"]))
            case "F(x,y)", #"\vec{F}(x,y)"#:
                guard let parts = pair(body) else { throw invalid }
                return try .compiled(components(parts, [label, "Q"], .vector, "x", ["F"]))
            case "A":
                guard let cells = matrix(body) else { throw invalid }
                return try .compiled(components(cells, ["A11", "A12", "A21", "A22"], .matrix, "", ["A"]))
            default: return nil
            }
        } catch let diagnostic as MathCompileDiagnostic {
            return .unsupported(reason: diagnostic)
        } catch {
            return .unsupported(reason: invalid)
        }
    }

    private static func parametric(_ parts: [Substring],
                                   _ invalid: MathCompileDiagnostic) throws(MathCompileDiagnostic)
        -> MathCompileResult {
        let program = try MathExpressionCompiler.components(parts, labels: ["x(t)", "y(t)"], kind: .parametric,
                                                            input: "t", reserved: [])
        guard program.rows.contains(where: { $0.instructions.contains(.x) }) else { throw invalid }
        return .compiled(program)
    }

    private static func assignment(_ source: Substring) -> (String, Substring)? {
        guard let equals = source.firstIndex(of: "=") else { return nil }
        let name = String(source[..<equals].filter { !$0.isWhitespace })
        return (name, source[equals...].dropFirst().trimmedGraphPart)
    }

    private static func pair(_ body: Substring) -> [Substring]? {
        let inner: Substring
        if body.hasPrefix(#"\left("#), body.hasSuffix(#"\right)"#) {
            inner = body.dropFirst(6).dropLast(7)
        } else if body.first == "(", body.last == ")" {
            inner = body.dropFirst().dropLast()
        } else { return nil }
        var depth = 0
        var separator: String.Index?
        for index in inner.indices {
            switch inner[index] {
            case "(", "{": depth += 1
            case ")", "}": depth -= 1
            case "," where depth == 0 && inner[..<index].last != "\\":
                guard separator == nil else { return nil }
                separator = index
            default: break
            }
            guard depth >= 0 else { return nil }
        }
        guard let separator, depth == 0 else { return nil }
        return [inner[..<separator].trimmedGraphPart, inner[separator...].dropFirst().trimmedGraphPart]
    }

    private static func matrix(_ body: Substring) -> [Substring]? {
        let start = #"\begin{bmatrix}"#
        let end = #"\end{bmatrix}"#
        let rows: [Substring]
        let separator: Character
        if body.hasPrefix(start), body.hasSuffix(end) {
            let inner = body.dropFirst(start.count).dropLast(end.count)
            guard let split = inner.range(of: #"\\"#) else { return nil }
            rows = [inner[..<split.lowerBound], inner[split.upperBound...]]
            separator = "&"
        } else {
            guard body.first == "[", body.last == "]" else { return nil }
            let inner = body.dropFirst().dropLast().trimmedGraphPart
            guard inner.first == "[", inner.last == "]", let close = inner.firstIndex(of: "]") else { return nil }
            let tail = inner[close...].dropFirst().trimmedGraphPart
            guard tail.first == "," else { return nil }
            let second = tail.dropFirst().trimmedGraphPart
            guard second.first == "[" else { return nil }
            rows = [inner[..<close].dropFirst(), second.dropFirst().dropLast()]
            separator = ","
        }
        var cells: [Substring] = []
        for row in rows {
            let parts = row.split(separator: separator, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            cells += parts.map(\.trimmedGraphPart)
        }
        return cells
    }
}

private extension Substring {
    var trimmedGraphPart: Substring {
        let head = drop(while: \.isWhitespace)
        guard let last = head.lastIndex(where: { !$0.isWhitespace }) else { return head }
        return head[...last]
    }
}

/// Lower complex arithmetic to two bounded scalar programs. This keeps the
/// existing evaluation, discontinuity checks and instruction budgets intact.
private struct ComplexComponents {
    typealias Code = [MathInstruction]
    let real: Code
    let imaginary: Code?

    static func lower(_ row: MathCompiledRow) -> [MathCompiledRow]? {
        var stack: [Self] = []
        let names = row.parameterNames.filter { $0 != "i" }
        for op in row.instructions {
            let value: Self
            switch op {
            case .constant, .x: value = Self(real: [op], imaginary: nil)
            case .parameter(let index):
                let name = row.parameterNames[index]
                if let slot = names.firstIndex(of: name) {
                    value = Self(real: [.parameter(slot)], imaginary: nil)
                } else {
                    value = Self(real: [.constant(0)], imaginary: [.constant(1)])
                }
            case .negate, .unary:
                guard let operand = stack.popLast(), let result = operand.unary(op) else { return nil }
                value = result
            default:
                guard let rhs = stack.popLast(), let lhs = stack.popLast(),
                      let result = lhs.binary(op, rhs) else { return nil }
                value = result
            }
            guard value.real.count + (value.imaginary?.count ?? 0) <= 1024 else { return nil }
            stack.append(value)
        }
        guard let pair = stack.last, let imaginary = pair.imaginary else { return nil }
        var rows: [MathCompiledRow] = []
        for (label, code) in [("Re z(t)", pair.real), ("Im z(t)", imaginary)] {
            var depth = 0
            for instruction in code {
                switch instruction {
                case .x, .constant, .parameter: depth += 1
                case .negate, .unary: break
                default: depth -= 1
                }
                guard (1 ... 128).contains(depth) else { return nil }
            }
            rows.append(MathCompiledRow(label: label, expressionSource: row.expressionSource,
                                        parameterNames: names, instructions: code))
        }
        return rows
    }

    private func unary(_ op: MathInstruction) -> Self? {
        guard let imaginary else { return Self(real: real + [op], imaginary: nil) }
        switch op {
        case .negate: return Self(real: real + [op], imaginary: imaginary + [op])
        case .unary(.exp):
            let magnitude = real + [op]
            return Self(real: magnitude + imaginary + [.unary(.cos), .multiply],
                        imaginary: magnitude + imaginary + [.unary(.sin), .multiply])
        default: return nil
        }
    }

    private func binary(_ op: MathInstruction, _ rhs: Self) -> Self? {
        if imaginary == nil, rhs.imaginary == nil {
            return Self(real: real + rhs.real + [op], imaginary: nil)
        }
        let a = real
        let b = imaginary ?? [.constant(0)]
        let c = rhs.real
        let d = rhs.imaginary ?? [.constant(0)]
        switch op {
        case .add, .subtract: return Self(real: a + c + [op], imaginary: b + d + [op])
        case .multiply:
            if rhs.imaginary == nil { return Self(real: a + c + [op], imaginary: b + c + [op]) }
            if imaginary == nil { return Self(real: a + c + [op], imaginary: a + d + [op]) }
            let ac = a + c + [op]
            let bc = b + c + [op]
            return Self(real: ac + b + d + [op, .subtract], imaginary: bc + a + d + [op, .add])
        case .divide:
            if rhs.imaginary == nil { return Self(real: a + c + [op], imaginary: b + c + [op]) }
            let norm = c + [.constant(2), .power] + d + [.constant(2), .power, .add]
            let ac = a + c + [.multiply]
            let bc = b + c + [.multiply]
            let numerator = ac + b + d + [.multiply, .add]
            let other = bc + a + d + [.multiply, .subtract]
            return Self(real: numerator + norm + [op], imaginary: other + norm + [op])
        case .power where imaginary == nil && a == [.constant(exp(1))]:
            return rhs.unary(.unary(.exp))
        case .power where rhs.imaginary == nil && c == [.constant(2)]:
            return binary(.multiply, self)
        default: return nil
        }
    }
}
