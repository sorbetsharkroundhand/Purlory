import Foundation
import PurloryDocumentEngine

/// Keep partial decimal input out of the live plot until the entire form validates.
struct GraphSettingsDraft {
    struct Row {
        let name: String
        var lower: String
        var upper: String
        var value: String?
        let custom: Bool

        init(_ name: String, span: MathAxisSpan, value: Double? = nil, custom: Bool = false) {
            self.name = name
            lower = String(span.lower)
            upper = String(span.upper)
            self.value = value.map { String($0) }
            self.custom = custom
        }
    }

    struct Invalid: LocalizedError {
        let errorDescription: String?
        init(_ message: String) {
            errorDescription = message
        }
    }

    var rows: [Row]
    var options: EngineeringOptions
    var grid: Bool
    var curveStyles: [Int: MathCurveStyle]

    @MainActor init(_ graph: MathGraphSession) {
        rows = [Row("x", span: graph.xSpan), Row("y", span: graph.ySpan)]
        rows += graph.parameterSettings.map {
            Row($0.name, span: $0.range, value: graph.values[$0.name] ?? $0.value, custom: $0.hasCustomRange)
        }
        options = graph.options
        grid = graph.gridEnabled
        curveStyles = graph.curveStyles
    }

    func validated() throws -> MathPlotSettings {
        var spans: [MathAxisSpan] = []
        var parameters: [MathParameterSetting] = []
        for row in rows {
            guard let lower = MathPlotSettings.scalar(row.lower), let upper = MathPlotSettings.scalar(row.upper)
            else { throw Invalid("\(row.name) 범위에 숫자를 입력하세요.") }
            let span = MathAxisSpan(lower: lower, upper: upper)
            guard lower < upper else {
                throw Invalid("\(row.name) 최솟값을 최댓값보다 작게 입력하세요.")
            }
            guard abs(lower) <= 1e6, abs(upper) <= 1e6 else {
                throw Invalid("\(row.name) 범위를 −100만에서 100만 사이로 입력하세요.")
            }
            guard span.isValid else {
                throw Invalid("\(row.name) 최댓값과 최솟값의 차이가 0.000000001보다 커야 합니다.")
            }
            spans.append(span)
            if let text = row.value {
                guard let value = MathPlotSettings.scalar(text), (lower ... upper).contains(value) else {
                    throw Invalid("\(row.name) 현재값을 최솟값과 최댓값 사이로 입력하세요.")
                }
                parameters.append(.init(name: row.name, value: value, range: span,
                                        hasCustomRange: row.custom || span != .standard))
            }
        }
        var options = options
        if options.kind == nil, options != EngineeringOptions() { options.kind = .cartesian }
        if (options.logX || options.logY), options.analysis != .none {
            throw Invalid("함수 분석은 선형 축에서 사용할 수 있습니다.")
        }
        guard options.valid(x: spans[0], y: spans[1]) else {
            throw Invalid("로그 축은 양수 범위로, 카메라와 구간은 표시된 범위 안으로 지정하세요.")
        }
        return .init(xSpan: spans[0], ySpan: spans[1], gridEnabled: grid, parameters: parameters,
                     curveStyles: curveStyles, options: options)
    }
}
