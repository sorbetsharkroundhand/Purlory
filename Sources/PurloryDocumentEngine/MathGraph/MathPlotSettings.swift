import Foundation

package struct MathAxisSpan: Equatable {
    package let lower: Double
    package let upper: Double

    package init(lower: Double, upper: Double) {
        self.lower = lower
        self.upper = upper
    }

    package static let standard = Self(lower: -5, upper: 5)

    package var isValid: Bool {
        let width = upper - lower
        return lower.isFinite && upper.isFinite && lower < upper && width.isFinite && width > 1e-9
            && abs(lower) <= 1e6 && abs(upper) <= 1e6
    }

    fileprivate static func parse(_ text: Substring) throws(MathPlotDiagnostic) -> Self {
        guard text.hasPrefix("["), text.hasSuffix("]") else { throw .invalidRange }
        let parts = text.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw .invalidRange }
        let span = try Self(lower: number(parts[0]), upper: number(parts[1]))
        guard span.isValid else { throw .invalidRange }
        return span
    }

    fileprivate var encoded: String {
        "[\(decimal(lower)),\(decimal(upper))]"
    }
}

package struct MathParameterSetting: Equatable {
    package let name: String
    package let value: Double
    package let range: MathAxisSpan
    package let hasCustomRange: Bool

    package init(name: String, value: Double, range: MathAxisSpan, hasCustomRange: Bool) {
        self.name = name
        self.value = value
        self.range = range
        self.hasCustomRange = hasCustomRange
    }
}

package enum MathPlotDiagnostic: Error, Equatable {
    case malformed, invalidNumber, invalidRange
    case duplicateKey(String), unknownParameter(String)

    package var message: String {
        switch self {
        case .malformed: "그래프 설정 형식을 확인하세요"
        case .invalidNumber: "그래프 설정의 숫자를 확인하세요"
        case .invalidRange: "그래프 설정의 범위와 값을 확인하세요"
        case .duplicateKey(let name): "중복된 그래프 설정입니다 (\(name))"
        case .unknownParameter(let name): "알 수 없는 그래프 매개변수입니다 (\(name))"
        }
    }
}

/// Reading or binding settings never replaces the author's original directive.
package struct MathPlotSettings: Equatable {
    package let version = 1
    package let xSpan: MathAxisSpan
    package let ySpan: MathAxisSpan
    package let gridEnabled: Bool
    package let parameters: [MathParameterSetting]

    package init(xSpan: MathAxisSpan, ySpan: MathAxisSpan, gridEnabled: Bool, parameters: [MathParameterSetting]) {
        self.xSpan = xSpan
        self.ySpan = ySpan
        self.gridEnabled = gridEnabled
        self.parameters = parameters
    }

    package static func scalar(_ text: String) -> Double? {
        try? number(text[...])
    }

    package static let standard = Self(xSpan: .standard, ySpan: .standard, gridEnabled: true, parameters: [])

    package func binding(to parameterNames: [String]) -> Result<[MathParameterSetting], MathPlotDiagnostic> {
        let names = Set(parameterNames)
        if let unknown = parameters.first(where: { !names.contains($0.name) }) {
            return .failure(.unknownParameter(unknown.name))
        }
        let values = Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0) })
        return .success(parameterNames.map {
            values[$0] ?? MathParameterSetting(name: $0, value: 1, range: .standard, hasCustomRange: false)
        })
    }

    package func encodedDirective() -> String {
        var fields = ["v=\(version)", "x=\(xSpan.encoded)", "y=\(ySpan.encoded)"]
        if !gridEnabled { fields.append("grid=0") }
        for setting in parameters {
            let range = setting.hasCustomRange ? setting.range.encoded : ""
            fields.append("\(setting.name)=\(decimal(setting.value))\(range)")
        }
        return "% plot: " + fields.joined(separator: ", ")
    }

    static func parse(_ payload: Substring) -> MathGraphSource.DirectiveStatus {
        do {
            let fields = try splitFields(payload)
            if let version = fields["v"] {
                guard version.utf8.allSatisfy({ (48 ... 57).contains($0) }),
                      let value = Int(version), value > 0 else { return .invalid(MathPlotDiagnostic.malformed.message) }
                if value != 1 { return .unsupportedVersion(value) }
            }
            var x = standard.xSpan, y = standard.ySpan, grid = standard.gridEnabled
            var parameters: [MathParameterSetting] = []
            for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
                switch key {
                case "v": continue
                case "x": x = try MathAxisSpan.parse(value[...])
                case "y": y = try MathAxisSpan.parse(value[...])
                case "grid":
                    guard value == "0" || value == "1" else { return .invalid(MathPlotDiagnostic.malformed.message) }
                    grid = value == "1"
                default:
                    guard key.utf8.count == 1, key.first?.isLetter == true else {
                        return .invalid(MathPlotDiagnostic.unknownParameter(key).message)
                    }
                    let bracket = value.firstIndex(of: "[") ?? value.endIndex
                    let scalar = try number(value[..<bracket])
                    let custom = bracket != value.endIndex
                    let span = custom ? try MathAxisSpan.parse(value[bracket...]) : .standard
                    guard (span.lower ... span.upper).contains(scalar) else {
                        return .invalid(MathPlotDiagnostic.invalidRange.message)
                    }
                    parameters.append(.init(name: key, value: scalar, range: span, hasCustomRange: custom))
                }
            }
            return .supported(Self(xSpan: x, ySpan: y, gridEnabled: grid, parameters: parameters))
        } catch {
            return .invalid(error.message)
        }
    }

    private static func splitFields(_ payload: Substring) throws(MathPlotDiagnostic) -> [String: String] {
        var inside = false, fields: [String: String] = [:]
        var start = payload.startIndex
        for end in Array(payload.indices) + [payload.endIndex] {
            if end == payload.endIndex || (payload[end] == "," && !inside) {
                let parts = payload[start ..< end].split(separator: "=", omittingEmptySubsequences: false)
                guard parts.count == 2, !inside else { throw .malformed }
                let key = parts[0].trimmingCharacters(in: .whitespaces)
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty, !value.isEmpty else { throw .malformed }
                guard fields.updateValue(value, forKey: key) == nil else { throw .duplicateKey(key) }
                if end != payload.endIndex { start = payload.index(after: end) }
            } else if payload[end] == "[" {
                guard !inside else { throw .malformed }
                inside = true
            } else if payload[end] == "]" {
                guard inside else { throw .malformed }
                inside = false
            }
        }
        return fields
    }
}

private func number(_ source: Substring) throws(MathPlotDiagnostic) -> Double {
    let text = source.trimmingCharacters(in: .whitespaces)
    guard text.wholeMatch(of: /[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?/) != nil,
          let value = Double(text), value.isFinite else { throw .invalidNumber }
    let significand = text.prefix { $0 != "e" && $0 != "E" }
    guard value != 0 || !significand.contains(where: { ("1" ... "9").contains($0) }) else { throw .invalidNumber }
    return value
}

private func decimal(_ value: Double) -> String {
    if value == 0 { return "0" }
    let text = String(value)
    return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
}
