import Foundation

/// The expression stays in the editor. Only the rounded cents are saved.
struct ExpenseCalculator {
    enum Issue: String, Error {
        case number = "请输入数字"
        case closing = "请补上右括号"
        case opening = "缺少左括号"
        case syntax = "请检查算式"
        case zero = "除数不能为 0"
        case limit = "金额超出范围"
        case precision = "算式过大，请分步计算"
        case length = "算式太长，请先按等号"
        case digits = "每个数字最多 14 位"
        case point = "已有小数点"
        case unsupported = "仅支持数字、小数点、括号和四则运算"
    }

    static let operators = "+−×÷"
    private(set) var expression: String
    private(set) var history: String?
    private(set) var notice: Issue?
    private(set) var settled = false
    private var replaceOnDigit: Bool

    init(cents: Int? = nil) {
        expression = cents.map(Self.display) ?? ""
        replaceOnDigit = cents != nil
    }

    mutating func clear() {
        expression = ""
        history = nil
        notice = nil
        settled = false
        replaceOnDigit = false
    }

    static func display(_ cents: Int) -> String {
        let amount = abs(cents)
        return (cents < 0 ? "−" : "") + String(amount / 100) + String(format: ".%02d", amount % 100)
    }

    var evaluation: Result<Int, Issue> {
        var parser = Parser(tokens: Array(expression))
        do { return .success(try parser.evaluate().roundedCents()) }
        catch let error as Issue { return .failure(error) }
        catch { return .failure(.syntax) }
    }

    var payableCents: Int? {
        guard case let .success(value) = evaluation, value > 0 else { return nil }
        return value
    }

    @discardableResult
    mutating func settle() -> Bool {
        switch evaluation {
        case .failure(let issue):
            notice = issue
            return false
        case .success(let amount):
            let value = Self.display(amount)
            if !settled { history = expression == value ? nil : expression }
            expression = value
            notice = nil
            settled = true
            replaceOnDigit = true
            return true
        }
    }

    /// All accepted characters occupy one UTF-16 unit, matching UITextField offsets.
    /// An empty replacement deletes a selection or the preceding character.
    @discardableResult
    mutating func edit(_ input: String, selection: NSRange? = nil) -> Int? {
        let range = selection ?? NSRange(location: expression.count, length: 0)
        guard let indices = Range(range, in: expression) else { return nil }
        do {
            var prefix = String(expression[..<indices.lowerBound])
            let suffix = String(expression[indices.upperBound...])
            var insert = try Self.normalize(input)
            if input.isEmpty {
                if range.length == 0 && !prefix.isEmpty { prefix.removeLast() }
            } else if insert.isEmpty {
                throw Issue.unsupported
            } else if suffix.isEmpty && range.length == 0 {
                if replaceOnDigit && (insert.first?.isNumber == true || insert.first == "." || insert.first == "(") {
                    prefix = ""
                }
                if insert.count == 1, let key = insert.first {
                    try Self.prepare(key, prefix: &prefix, insert: &insert)
                }
            }
            let next = prefix + insert + suffix
            guard next.count <= 72 else { throw Issue.length }
            for number in next.split(whereSeparator: { Self.operators.contains($0) || $0 == "(" || $0 == ")" }) {
                let dots = number.filter { $0 == "." }.count
                guard dots <= 1 else { throw Issue.point }
                guard number.count - dots <= 14 else { throw Issue.digits }
            }
            clear()
            expression = next
            return prefix.count + insert.count
        } catch let issue as Issue {
            notice = issue
        } catch {
            notice = .syntax
        }
        return nil
    }

    private static func normalize(_ input: String) throws -> String {
        guard input.utf8.count <= 512 else { throw Issue.length }
        var result = ""
        for c in input.trimmingCharacters(in: .whitespacesAndNewlines) {
            switch c {
            case "-", "－": result.append("−")
            case "*", "＊": result.append("×")
            case "/", "／": result.append("÷")
            case "＋": result.append("+")
            case "（": result.append("(")
            case "）": result.append(")")
            case "。", "．": result.append(".")
            case "0"..."9", ".", "(", ")", "+", "−", "×", "÷":
                guard c.utf16.count == 1 else { throw Issue.unsupported }
                result.append(c)
            default: throw Issue.unsupported
            }
        }
        return result
    }

    private static func prepare(_ key: Character, prefix: inout String, insert: inout String) throws {
        let last = prefix.last
        let hasValue = last?.isNumber == true || last == "." || last == ")"
        if operators.contains(key) {
            if prefix.isEmpty || last == "(" {
                guard key == "−" else { throw Issue.number }
            } else if !hasValue {
                guard prefix != "−", !prefix.hasSuffix("(−") else { throw Issue.number }
                prefix.removeLast()
            }
        } else if key == "(" {
            if hasValue { insert = "×(" }
        } else if key == ")" {
            guard prefix.filter({ $0 == "(" }).count > prefix.filter({ $0 == ")" }).count else { throw Issue.opening }
            guard hasValue else { throw Issue.number }
        } else if key == "." {
            if last == ")" { insert = "×0." }
            else if !hasValue { insert = "0." }
        } else if last == ")" {
            insert = "×" + insert
        } else if prefix.reversed().prefix(while: { $0.isNumber || $0 == "." }).elementsEqual("0") {
            prefix.removeLast()
        }
    }
}

private extension ExpenseCalculator {
    struct Parser {
        let tokens: [Character]
        var index = 0
        var next: Character? { index < tokens.count ? tokens[index] : nil }

        mutating func evaluate() throws -> Fraction {
            let result = try sum()
            guard next == nil else { throw next == ")" ? Issue.opening : Issue.syntax }
            return result
        }

        mutating func sum() throws -> Fraction {
            var value = try product()
            while let op = next, op == "+" || op == "−" {
                index += 1
                value = try value.combine(op, product())
            }
            return value
        }

        mutating func product() throws -> Fraction {
            var value = try atom()
            while let op = next, op == "×" || op == "÷" {
                index += 1
                value = try value.combine(op, atom())
            }
            return value
        }

        mutating func atom() throws -> Fraction {
            let sign: Int128 = next == "−" ? -1 : 1
            if sign < 0 { index += 1 }
            if next == "(" {
                index += 1
                let inner = try sum()
                guard next == ")" else { throw Issue.closing }
                index += 1
                return Fraction(sign * inner.n, inner.d)
            }
            // edit() bounds each operand to at most 15 digits before parsing.
            var digits: Int128 = 0, scale: Int128 = 1
            var decimal = false, found = false
            while let c = next {
                if c == "." && !decimal {
                    decimal = true
                } else if let digit = c.wholeNumberValue {
                    found = true
                    digits = digits * 10 + Int128(digit)
                    if decimal { scale *= 10 }
                } else { break }
                index += 1
            }
            guard found else { throw Issue.number }
            return Fraction(sign * digits, scale)
        }
    }

    // Exact intermediates avoid rounding a division before a later operation.
    struct Fraction {
        let n: Int128
        let d: Int128

        init(_ numerator: Int128, _ denominator: Int128) {
            var a = abs(numerator), b = abs(denominator)
            while b != 0 { (a, b) = (b, a % b) }
            n = denominator < 0 ? -(numerator / a) : numerator / a
            d = abs(denominator) / a
        }

        func combine(_ op: Character, _ other: Self) throws -> Self {
            func checked(_ result: (partialValue: Int128, overflow: Bool)) throws -> Int128 {
                guard !result.overflow, result.partialValue != .min else { throw Issue.precision }
                return result.partialValue
            }
            func multiply(_ a: Int128, _ b: Int128) throws -> Int128 {
                try checked(a.multipliedReportingOverflow(by: b))
            }
            switch op {
            case "×": return try Self(multiply(n, other.n), multiply(d, other.d))
            case "÷":
                guard other.n != 0 else { throw Issue.zero }
                return try Self(multiply(n, other.d), multiply(d, other.n))
            default:
                let left = try multiply(n, other.d)
                let right = try multiply(other.n, d)
                let total = try checked(left.addingReportingOverflow(op == "+" ? right : -right))
                return try Self(total, multiply(d, other.d))
            }
        }

        func roundedCents() throws -> Int {
            let amount = abs(n)
            let limit: Int128 = 999_999_999
            guard amount / d <= limit / 100 else { throw Issue.limit }
            let (whole, remainder) = d.dividingFullWidth(amount.multipliedFullWidth(by: 100))
            let units = whole + (remainder >= d - remainder ? 1 : 0)
            guard units <= limit else { throw Issue.limit }
            return Int(n < 0 ? -units : units)
        }
    }
}
