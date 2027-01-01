import Foundation

package enum MathCompileResult: Equatable {
    case compiled(MathCompiledProgram)
    case unsupported(reason: MathCompileDiagnostic)
}

/// Offsets are in the original equation projection, including indentation and CRLF.
package struct MathCompileDiagnostic: LocalizedError, Equatable {
    package enum Code: Equatable {
        case sourceLength, tokenCount, rowCount, parameterCount, depth
        case invalidDefinition, duplicateDefinition, reservedName, unsupportedToken
        case missingOperand, missingDelimiter, visibleGrouping, ambiguousDivision, ambiguousPower
        case functionArgument, inverseFunction(String), invalidCSV, invalidGraph
    }

    package let code: Code
    package let range: NSRange

    package var errorDescription: String? {
        switch code {
        case .sourceLength: "그래프 수식은 4,096자 이내로 입력하세요"
        case .tokenCount: "수식 기호를 512개 이하로 줄이세요"
        case .rowCount: "수식은 네 줄까지 지원합니다"
        case .parameterCount: "매개변수는 여섯 개까지 지원합니다"
        case .depth: "수식의 중첩을 32단계 이하로 줄이세요"
        case .invalidDefinition: "y= 또는 f(x)= 형식으로 입력하세요"
        case .duplicateDefinition: "같은 함수 이름을 두 번 사용할 수 없습니다"
        case .reservedName: "예약된 문자나 다른 함수 이름은 사용할 수 없습니다"
        case .unsupportedToken: "그래프에서 지원하지 않는 수식 기호입니다"
        case .missingOperand: "수식의 항을 입력하세요"
        case .missingDelimiter: "수식의 괄호와 절댓값 기호를 확인하세요"
        case .visibleGrouping: "식을 묶으려면 소괄호 ( )를 사용하세요"
        case .ambiguousDivision: "나눗셈 순서를 소괄호로 표시하세요"
        case .ambiguousPower: "거듭제곱 범위를 명확하게 표시하세요"
        case .invalidCSV: "csv 다음 줄부터 x,y 형식으로 유한한 좌표를 2개 이상 입력하세요"
        case .invalidGraph: "그래프 수식의 좌표, 변수와 성분 개수를 확인하세요"
        case .functionArgument: "함수 인수를 소괄호로 묶으세요"
        case .inverseFunction(let name): "역함수는 \\arc\(name)(x)로 입력하세요"
        }
    }
}

package struct MathCompiledProgram: Equatable {
    package let rows: [MathCompiledRow]
    package let sharedParameters: [String]
    package var kind: MathGraphKind = .cartesian
    package var observations: [MathPlotPoint] = []
}

package struct MathCompiledRow: Equatable {
    package let label: String
    package let expressionSource: String
    package let parameterNames: [String]
    /// The sampler can inspect the exact operands of domain-sensitive operations
    /// and charge instructions without reparsing or scanning expression strings.
    let instructions: [MathInstruction]

    /// A nonfinite intermediate result invalidates the whole sample, even if a
    /// later operation (e.g. raising it to the zeroth power) could hide the gap.
    package func evaluate(x: Double, parameters: [String: Double]) -> Double {
        guard x.isFinite else { return .nan }
        // At most one pending sum, product and base per level, plus the leaf.
        // The parser bounds nesting at 32 before descending.
        return withUnsafeTemporaryAllocation(of: Double.self, capacity: 128) { stack in
            var top = -1
            for instruction in instructions {
                switch instruction {
                case .constant(let number):
                    top += 1
                    stack[top] = number
                case .x:
                    top += 1
                    stack[top] = x
                case .parameter(let index):
                    top += 1
                    stack[top] = parameters[parameterNames[index]] ?? .nan
                case .negate: stack[top] = -stack[top]
                case .unary(let op): stack[top] = op.apply(stack[top])
                case .add, .subtract, .multiply, .divide, .power:
                    top -= 1
                    stack[top] = instruction.apply(stack[top], stack[top + 1])
                }
                guard stack[top].isFinite else { return .nan }
            }
            return stack[0]
        }
    }
}

enum MathInstruction: Equatable {
    case constant(Double), x, parameter(Int)
    case negate, unary(MathUnaryOperation)
    case add, subtract, multiply, divide, power

    func apply(_ lhs: Double, _ rhs: Double) -> Double {
        switch self {
        case .add: lhs + rhs
        case .subtract: lhs - rhs
        case .multiply: lhs * rhs
        case .divide: rhs == 0 ? .nan : lhs / rhs
        case .power:
            // Real-valued pow: 0^0 and zero to a negative exponent are holes.
            // Negative bases require an integer exponent; no rational inference.
            if lhs == 0 && rhs <= 0 || lhs < 0 && rhs.rounded() != rhs { .nan }
            else { pow(lhs, rhs) }
        default: .nan
        }
    }
}

enum MathUnaryOperation: String {
    case sin, cos, tan, arcsin, arccos, arctan, exp, ln, log, sqrt, absolute

    /// Reconstruct the nearest odd half-turn of the tangent period. Reducing
    /// modulo π loses low bits for higher multiples. An epsilon would also
    /// erase representable finite values immediately beside the pole.
    private static func isTangentPole(_ value: Double) -> Bool {
        let halfPeriod = Double.pi / 2
        let multiple = (value / halfPeriod).rounded()
        return abs(multiple.remainder(dividingBy: 2)) == 1 && value == multiple * halfPeriod
    }

    func apply(_ value: Double) -> Double {
        switch self {
        case .sin: Foundation.sin(value)
        case .cos: Foundation.cos(value)
        case .tan:
            Self.isTangentPole(value) ? .nan : Foundation.tan(value)
        case .arcsin: asin(value)
        case .arccos: acos(value)
        case .arctan: atan(value)
        case .exp: Foundation.exp(value)
        case .ln: Foundation.log(value)
        case .log: log10(value)
        case .sqrt: Foundation.sqrt(value)
        case .absolute: abs(value)
        }
    }
}

/// Per-owner LRU. Oversized source is rejected before hashing or retaining it.
/// Swift String equality normalizes Unicode, which would conflate diagnostic spans.
package struct MathExpressionCache {
    private struct Entry {
        let key: EquationKey
        let graph: Bool
        let result: MathCompileResult
    }

    private var entries: [Entry] = []
    private let capacity: Int

    package init(capacity: Int = 8) {
        self.capacity = min(32, max(1, capacity))
    }

    package func cachedResult(for source: String) -> MathCompileResult? {
        guard let key = EquationKey(source) else { return nil }
        return entries.last(where: { $0.key == key })?.result
    }

    package mutating func compileCartesian(_ source: String) -> MathCompileResult {
        compile(source, graph: false)
    }

    package mutating func compileGraph(_ source: String) -> MathCompileResult {
        compile(source, graph: true)
    }

    private mutating func compile(_ source: String, graph: Bool) -> MathCompileResult {
        guard let key = EquationKey(source) else { return .tooLong(source) }
        if let index = entries.firstIndex(where: { $0.key == key && $0.graph == graph }) {
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.result
        }
        let result = MathExpressionCompiler.compile(key, graph: graph ? source : nil)
        if entries.count == capacity { entries.removeFirst() }
        entries.append(Entry(key: key, graph: graph, result: result))
        return result
    }
}

private struct EquationKey: Equatable {
    static let limit = 4096
    let grammarVersion: Int
    let units: [UInt16]

    init?(_ source: String) {
        grammarVersion = MathExpressionCompiler.grammarVersion
        units = Array(source.utf16.prefix(Self.limit + 1))
        guard units.count <= Self.limit else { return nil }
    }

    func text(in range: NSRange) -> String {
        String(decoding: units[range.location ..< NSMaxRange(range)], as: UTF16.self)
    }
}

private extension MathCompileResult {
    static func tooLong(_ source: String) -> Self {
        let units = source.utf16
        let limit = EquationKey.limit
        let unit = units[units.index(units.startIndex, offsetBy: limit)]
        let first = UTF16.isTrailSurrogate(unit) ? limit - 1 : limit
        let length = UTF16.isLeadSurrogate(unit) || UTF16.isTrailSurrogate(unit) ? 2 : 1
        return .unsupported(reason: .init(code: .sourceLength, range: NSRange(location: first, length: length)))
    }
}

package enum MathExpressionCompiler {
    package static let grammarVersion = 3

    package static func compileGraph(_ text: String) -> MathCompileResult {
        guard let key = EquationKey(text) else { return .tooLong(text) }
        return compile(key, graph: text)
    }

    package static func compileCartesian(_ equationSource: String) -> MathCompileResult {
        guard let key = EquationKey(equationSource) else { return .tooLong(equationSource) }
        return compile(key)
    }

    fileprivate static func compile(_ key: EquationKey, graph: String? = nil) -> MathCompileResult {
        do {
            var lexer = Lexer(source: key)
            let definitions = try lexer.definitions()
            let names = Set(definitions.map(\.label))
            var rows: [MathCompiledRow] = []
            var shared: [String] = []
            for definition in definitions {
                var parser = Parser(tokens: definition.body, reserved: names, shared: shared)
                try parser.parse()
                shared = parser.shared
                rows.append(MathCompiledRow(
                    label: definition.label, expressionSource: key.text(in: definition.expressionRange),
                    parameterNames: parser.parameters, instructions: parser.instructions
                ))
            }
            return .compiled(MathCompiledProgram(rows: rows, sharedParameters: shared))
        } catch {
            if let graph, let result = EngineeringLanguage.compile(graph) ?? EngineeringData.compile(graph) {
                return result
            }
            return .unsupported(reason: error)
        }
    }

    /// Each component keeps its original UTF-16 positions. The budget and free
    /// parameter slots belong to the whole equation rather than to each row.
    static func components(_ parts: [Substring], labels: [String], kind: MathGraphKind,
                           input: String, reserved: Set<String>) throws(MathCompileDiagnostic) -> MathCompiledProgram {
        var shared: [String] = []
        var rows: [MathCompiledRow] = []
        var remaining = 512
        for (part, label) in zip(parts, labels) {
            let offset = part.startIndex.utf16Offset(in: part.base)
            let range = NSRange(location: offset, length: part.utf16.count)
            guard let key = EquationKey(String(part)) else { throw Diagnostic(code: .sourceLength, range: range) }
            do throws(Diagnostic) {
                var lexer = Lexer(source: key, engineering: true)
                let body = try lexer.scalar()
                remaining -= body.count - 1
                guard remaining >= 0 else { throw Diagnostic(
                    code: .tokenCount,
                    range: NSRange(location: 0, length: range.length)
                ) }
                var parser = Parser(tokens: body, reserved: reserved, shared: shared, input: input, mode: kind)
                try parser.parse()
                shared = parser.shared
                rows.append(MathCompiledRow(label: label, expressionSource: String(part),
                                            parameterNames: parser.parameters, instructions: parser.instructions))
            } catch {
                var bad = error.range
                bad.location += offset
                throw Diagnostic(code: error.code, range: bad)
            }
        }
        return MathCompiledProgram(rows: rows, sharedParameters: shared, kind: kind)
    }
}

private typealias Diagnostic = MathCompileDiagnostic

private struct Token {
    enum Kind: Equatable {
        case letter(String), number(Double), pi, function(MathUnaryOperation), fraction
        case equals, plus, minus, times, slash, caret, thinSpace
        case open, close, brace, endBrace, bar, left, right, end

        var startsFactor: Bool {
            switch self {
            case .letter, .number, .pi, .function, .fraction, .open, .bar, .left: true
            default: false
            }
        }
    }

    let kind: Kind
    let range: NSRange

    func error(_ code: Diagnostic.Code) -> Diagnostic {
        Diagnostic(code: code, range: range)
    }
}

private struct Definition {
    let label: String
    let body: ArraySlice<Token>
    let expressionRange: NSRange

    init(_ line: [Token]) throws(Diagnostic) {
        let first = line[0]
        guard case .letter(let name) = first.kind else { throw first.error(.invalidDefinition) }
        var rest = line.dropFirst()
        if name != "y" {
            guard !["x", "e", "t"].contains(name),
                  rest.prefix(3).map(\.kind) == [.open, .letter("x"), .close]
            else { throw first.error(.invalidDefinition) }
            rest = rest.dropFirst(3)
        }
        guard let equals = rest.first, equals.kind == .equals else {
            throw (rest.first ?? first).error(.invalidDefinition)
        }
        rest = rest.dropFirst()
        guard let start = rest.first, let end = rest.last else { throw equals.error(.missingOperand) }
        label = name
        expressionRange = NSUnionRange(start.range, end.range)
        rest.append(Token(kind: .end, range: NSRange(location: NSMaxRange(end.range), length: 0)))
        body = rest
    }
}

private struct Lexer {
    let source: EquationKey
    private var cursor = 0
    private var start = 0
    private var tokenCount = 0
    private var line: [Token] = []
    private var rows: [Definition] = []

    let engineering: Bool

    init(source: EquationKey, engineering: Bool = false) {
        self.source = source
        self.engineering = engineering
    }

    mutating func scalar() throws(Diagnostic) -> ArraySlice<Token> {
        try scan()
        line.append(Token(kind: .end, range: NSRange(location: cursor, length: 0)))
        return line[...]
    }

    private var span: NSRange {
        NSRange(location: start, length: cursor - start)
    }

    private var current: UInt16 {
        cursor < source.units.count ? source.units[cursor] : 0
    }

    private var isLetter: Bool {
        (65 ... 90).contains(current) || (97 ... 122).contains(current)
    }

    private var isDigit: Bool {
        (48 ... 57).contains(current)
    }

    mutating func definitions() throws(Diagnostic) -> [Definition] {
        try scan()
        try finishLine()
        guard !rows.isEmpty else {
            throw Diagnostic(code: .invalidDefinition, range: NSRange(location: cursor, length: 0))
        }
        return rows
    }

    private mutating func scan() throws(Diagnostic) {
        var braces = 0
        while cursor < source.units.count {
            start = cursor
            switch Unicode.Scalar(current) {
            case "\t", " ":
                cursor += 1
                continue
            case "\n", "\r":
                cursor += 1
                if braces == 0 {
                    if engineering { throw Diagnostic(code: .invalidGraph, range: span) }
                    try finishLine()
                }
                continue
            default: break
            }
            tokenCount += 1
            guard tokenCount <= 512 else {
                let length = UTF16.isLeadSurrogate(current) ? 2 : 1
                throw Diagnostic(code: .tokenCount, range: NSRange(location: start, length: length))
            }
            let kind = try nextKind()
            if kind == .brace { braces += 1 }
            if kind == .endBrace { braces -= 1 }
            line.append(Token(kind: kind, range: span))
        }
    }

    private mutating func finishLine() throws(Diagnostic) {
        guard let first = line.first else { return }
        guard rows.count < 4 else { throw first.error(.rowCount) }
        let definition = try Definition(line)
        guard definition.label == "y" || !rows.contains(where: { $0.label == definition.label }) else {
            throw first.error(.duplicateDefinition)
        }
        rows.append(definition)
        line.removeAll(keepingCapacity: true)
    }

    private mutating func nextKind() throws(Diagnostic) -> Token.Kind {
        if isDigit || Unicode.Scalar(current) == "." {
            while isDigit {
                cursor += 1
            }
            if Unicode.Scalar(current) == "." {
                cursor += 1
                while isDigit {
                    cursor += 1
                }
            }
            guard let value = Double(source.text(in: span)), value.isFinite else {
                throw Diagnostic(code: .unsupportedToken, range: span)
            }
            return .number(value)
        }
        let letter = isLetter
        let unit = current
        cursor += 1
        if letter {
            if engineering {
                while isLetter, cursor - start < 8 {
                    cursor += 1
                }
                let word = source.text(in: span)
                if let op = MathUnaryOperation(rawValue: word), op != .absolute,
                   Unicode.Scalar(current) == "(" { return .function(op) }
                if word == "pi" { return .pi }
                cursor = start + 1
            }
            return .letter(source.text(in: span))
        }
        switch Unicode.Scalar(unit) {
        case "θ" where engineering: return .letter("θ")
        case "=": return .equals
        case "+": return .plus
        case "-": return .minus
        case "*": return .times
        case "/": return .slash
        case "^": return .caret
        case "(": return .open
        case ")": return .close
        case "{": return .brace
        case "}": return .endBrace
        case "|": return .bar
        case "\\":
            if Unicode.Scalar(current) == "," {
                cursor += 1
                return .thinSpace
            }
            while isLetter {
                cursor += 1
            }
            let command = String(source.text(in: span).dropFirst())
            switch command {
            case "theta" where engineering: return .letter("θ")
            case "left": return .left
            case "right": return .right
            case "cdot", "times": return .times
            case "pi": return .pi
            case "frac": return .fraction
            default:
                if let op = MathUnaryOperation(rawValue: command), op != .absolute {
                    return .function(op)
                }
            }
        default:
            if UTF16.isLeadSurrogate(unit) { cursor += 1 }
        }
        throw Diagnostic(code: .unsupportedToken, range: span)
    }
}

/// Parse each precedence level left to right, emitting postfix bytecode. Only
/// groups and function arguments descend. Check the limit before every descent.
private struct Parser {
    var tokens: ArraySlice<Token>
    let reserved: Set<String>
    var shared: [String]
    var input = "x"
    var mode: MathGraphKind = .cartesian
    var parameters: [String] = []
    var instructions: [MathInstruction] = []

    private var current: Token {
        tokens[tokens.startIndex]
    }

    private var kind: Token.Kind {
        current.kind
    }

    private mutating func take(_ expected: Token.Kind) -> Bool {
        guard kind == expected else { return false }
        tokens.removeFirst()
        return true
    }

    private func deeper(_ depth: Int) throws(Diagnostic) -> Int {
        guard depth < 32 else { throw current.error(.depth) }
        return depth + 1
    }

    mutating func parse() throws(Diagnostic) {
        try expression(0)
        guard kind == .end else { throw current.error(.unsupportedToken) }
    }

    private mutating func expression(_ depth: Int, inBars: Bool = false) throws(Diagnostic) {
        try product(depth, inBars: inBars)
        while kind == .plus || kind == .minus {
            let op: MathInstruction = tokens.removeFirst().kind == .plus ? .add : .subtract
            try product(depth, inBars: inBars)
            instructions.append(op)
        }
    }

    private mutating func product(_ depth: Int, inBars: Bool) throws(Diagnostic) {
        var bareFunction = try factor(depth)
        var hasDivision = false
        while true {
            let implicit = kind.startsFactor && !(inBars && kind == .bar)
            guard implicit || kind == .times || kind == .slash || kind == .thinSpace else { return }
            guard !bareFunction else { throw current.error(.functionArgument) }
            let op: MathInstruction
            if take(.times) {
                op = .multiply
            } else if kind == .slash {
                guard !hasDivision else { throw current.error(.ambiguousDivision) }
                tokens.removeFirst()
                hasDivision = true
                op = .divide
            } else {
                guard !hasDivision else { throw current.error(.ambiguousDivision) }
                if kind == .thinSpace {
                    let spacing = tokens.removeFirst()
                    guard kind.startsFactor, !(inBars && kind == .bar) else { throw spacing.error(.unsupportedToken) }
                }
                if case .number = kind { throw current.error(.unsupportedToken) }
                op = .multiply
            }
            bareFunction = try factor(depth)
            instructions.append(op)
        }
    }

    /// Returns whether the next factor could belong to a bare argument.
    private mutating func factor(_ depth: Int) throws(Diagnostic) -> Bool {
        var level = depth
        var negative = false
        while kind == .plus || kind == .minus {
            level = try deeper(level)
            if tokens.removeFirst().kind == .minus { negative.toggle() }
        }
        var bare = false
        var allowsPower = true
        switch kind {
        case .left, .open, .bar:
            try group(try deeper(level))
        case .fraction:
            tokens.removeFirst()
            let child = try deeper(level)
            try braced(child)
            try braced(child)
            instructions.append(.divide)
        case .function(.sqrt):
            tokens.removeFirst()
            if mode != .cartesian, kind == .open {
                try group(try deeper(level))
            } else {
                try braced(try deeper(level))
            }
            instructions.append(.unary(.sqrt))
        case .function(let op):
            tokens.removeFirst()
            let result = try function(op, depth: try deeper(level))
            bare = result.bare
            allowsPower = !result.powered
        case .brace: throw current.error(.visibleGrouping)
        default: try atom()
        }
        if kind == .caret {
            guard allowsPower else { throw current.error(.ambiguousPower) }
            try power(level)
        }
        if negative { instructions.append(.negate) }
        return bare
    }

    private mutating func group(_ depth: Int) throws(Diagnostic) {
        let scaled = take(.left)
        let bars = take(.bar)
        guard bars || take(.open) else { throw current.error(.missingDelimiter) }
        try expression(depth, inBars: bars)
        if scaled, !take(.right) { throw current.error(.missingDelimiter) }
        guard take(bars ? .bar : .close) else { throw current.error(.missingDelimiter) }
        if bars { instructions.append(.unary(.absolute)) }
    }

    private mutating func braced(_ depth: Int) throws(Diagnostic) {
        guard take(.brace) else { throw current.error(.missingDelimiter) }
        try expression(depth)
        guard take(.endBrace) else { throw current.error(.missingDelimiter) }
    }

    private mutating func power(_ depth: Int) throws(Diagnostic) {
        tokens.removeFirst()
        if kind == .brace {
            try braced(try deeper(depth))
        } else if mode != .cartesian, kind == .open {
            try group(try deeper(depth))
        } else {
            // An unbraced superscript consumes one TeX atom. Never interpret
            // x^12 as x^{12}, or x^-2 as x^{-2}.
            if case .number = kind, current.range.length != 1 { throw current.error(.ambiguousPower) }
            try atom()
        }
        if kind == .caret { throw current.error(.ambiguousPower) }
        instructions.append(.power)
    }

    private mutating func function(_ op: MathUnaryOperation, depth: Int) throws(Diagnostic)
        -> (bare: Bool, powered: Bool) {
        var exponent: Double?
        if take(.caret) {
            let grouped = take(.brace)
            if kind == .minus, [.sin, .cos, .tan].contains(op) {
                throw current.error(.inverseFunction(op.rawValue))
            }
            guard case .number(let value) = kind, grouped || current.range.length == 1 else {
                throw current.error(.ambiguousPower)
            }
            tokens.removeFirst()
            if grouped, !take(.endBrace) { throw current.error(.missingDelimiter) }
            exponent = value
        }
        // A thin space may separate a function from its argument, but cannot
        // replace a TeX argument (e.g. an unbraced superscript).
        _ = take(.thinSpace)
        let bare = kind != .open && kind != .left
        if bare {
            try atom()
            if kind == .caret { try power(depth) }
        } else {
            try group(depth)
        }
        instructions.append(.unary(op))
        if let exponent {
            instructions.append(.constant(exponent))
            instructions.append(.power)
        }
        return (bare, exponent != nil)
    }

    private mutating func atom() throws(Diagnostic) {
        let token = current
        switch kind {
        case .number(let value): instructions.append(.constant(value))
        case .pi: instructions.append(.constant(.pi))
        case .letter(let name):
            let bound = name == "y" && (mode == .surface || mode == .vector) || name == "i" && mode == .complex
            if name != input, !bound, reserved.contains(name) || ["x", "y", "t", "θ"].contains(name) {
                throw token.error(.reservedName)
            }
            try validateLetter()
            if name == input { instructions.append(.x) }
            else if name == "e" { instructions.append(.constant(exp(1))) }
            else {
                try parameter(name, bound: bound)
            }
        case .brace: throw token.error(.visibleGrouping)
        default: throw token.error(.missingOperand)
        }
        tokens.removeFirst()
    }

    /// A missing backslash must not turn sin(x) into three parameters. Check
    /// this before dispatching even e and x, as in exp x and max(x).
    private func validateLetter() throws(Diagnostic) {
        var word = ""
        for token in tokens.prefix(6) {
            if token.kind == .open || token.kind == .left {
                guard word == input else { throw token.error(.functionArgument) }
            }
            guard case .letter(let letter) = token.kind else { break }
            word += letter
            if MathUnaryOperation(rawValue: word) != nil || word == "pi" {
                throw current.error(.unsupportedToken)
            }
        }
    }

    private mutating func parameter(_ name: String, bound: Bool) throws(Diagnostic) {
        if !bound, !shared.contains(name) {
            guard shared.count < 6 else { throw current.error(.parameterCount) }
            shared.append(name)
        }
        if let index = parameters.firstIndex(of: name) {
            instructions.append(.parameter(index))
        } else {
            instructions.append(.parameter(parameters.count))
            parameters.append(name)
        }
    }
}
