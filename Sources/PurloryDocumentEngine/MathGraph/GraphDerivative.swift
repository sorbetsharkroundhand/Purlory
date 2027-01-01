import Foundation

/// Retain a finite primal even when the real derivative is unavailable.
/// An exponent with a zero derivative at a single x is not a constant exponent.
struct GraphDual {
    let value: Double
    var slope: Double = 0
    var variable = false

    private func chain(_ op: MathUnaryOperation, result: Double) -> Double {
        switch op {
        case .sin: cos(value)
        case .cos: -sin(value)
        case .tan: 1 + result * result
        case .arcsin: 1 / sqrt(1 - value * value)
        case .arccos: -1 / sqrt(1 - value * value)
        case .arctan: 1 / (1 + value * value)
        case .exp: result
        case .ln: 1 / value
        case .log: 1 / (value * log(10))
        case .sqrt: 0.5 / result
        case .absolute: value == 0 ? .nan : (value < 0 ? -1 : 1)
        }
    }

    func applying(_ op: MathUnaryOperation) -> Self {
        let result = op.apply(value)
        return .init(value: result, slope: variable ? slope * chain(op, result: result) : 0, variable: variable)
    }

    func applying(_ op: MathInstruction, _ rhs: Self) -> Self {
        let result = op.apply(value, rhs.value)
        let tangent: Double = switch op {
        case .add: slope + rhs.slope
        case .subtract: slope - rhs.slope
        case .multiply: slope * rhs.value + value * rhs.slope
        case .divide: (slope - result * rhs.slope) / rhs.value
        case .power:
            if !rhs.variable, rhs.value.rounded() == rhs.value {
                rhs.value == 0 ? 0 : rhs.value * pow(value, rhs.value - 1) * slope
            } else if value > 0 {
                result * (rhs.slope * log(value) + rhs.value * slope / value)
            } else { .nan }
        default: .nan
        }
        return .init(value: result, slope: tangent, variable: variable || rhs.variable)
    }
}

extension MathCompiledRow {
    func differential(_ x: Double, parameters: [String: Double]) -> GraphDual {
        let invalid = GraphDual(value: .nan, slope: .nan)
        guard x.isFinite else { return invalid }
        return withUnsafeTemporaryAllocation(of: GraphDual.self, capacity: 128) { stack in
            var top = -1
            for instruction in instructions {
                switch instruction {
                case .constant(let value):
                    top += 1
                    stack[top] = .init(value: value)
                case .parameter(let index):
                    top += 1
                    stack[top] = .init(value: parameters[parameterNames[index]] ?? .nan)
                case .x:
                    top += 1
                    stack[top] = .init(value: x, slope: 1, variable: true)
                case .negate:
                    let v = stack[top]
                    stack[top] = .init(value: -v.value, slope: -v.slope, variable: v.variable)
                case .unary(let op): stack[top] = stack[top].applying(op)
                case .add, .subtract, .multiply, .divide, .power:
                    top -= 1
                    stack[top] = stack[top].applying(instruction, stack[top + 1])
                }
                guard stack[top].value.isFinite else { return invalid }
                if !stack[top].slope.isFinite { stack[top].slope = .nan }
            }
            return stack[0]
        }
    }
}
