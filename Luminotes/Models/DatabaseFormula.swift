import Foundation

/// A small, safe expression evaluator for database formula properties.
///
/// Supported syntax:
/// - property references: `prop("Price")`, `prop(Price)`
/// - arithmetic: `+ - * / %`
/// - comparisons: `== != > < >= <=`
/// - boolean logic: `&& || !`, `and(...)`, `or(...)`, `not(...)`
/// - functions: `if`, `concat`, `round`, `floor`, `ceil`, `abs`, `min`,
///   `max`, `length`, `upper`, `lower`, `trim`, `contains`, `startsWith`,
///   `endsWith`, `empty`, `notEmpty`, `toNumber`, `toString`, `year`,
///   `month`, `day`, `dateFormat`, `today`, `now`
///
/// Formulas never throw to the caller; parse or evaluation failures render as
/// `#ERROR` so a broken formula cannot take down the database view.
///
/// Parsed formulas are cached by source string, and deterministic results are
/// cached per (formula, row contents, property definitions). Both caches are
/// thread-safe, so callers may evaluate from any thread.
enum DatabaseFormula {
    static func evaluate(
        property: DatabaseProperty,
        row: DatabaseRow,
        config: DatabaseConfig
    ) -> String {
        let source = property.formula.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return "" }
        guard let program = FormulaProgramCache.program(for: source) else {
            return "#ERROR"
        }

        let cacheKey = FormulaResultCacheKey(
            property: property,
            source: source,
            row: row,
            properties: config.properties
        )
        if let cached = FormulaResultCache.shared.value(for: cacheKey) {
            return cached
        }

        let context = FormulaEvaluationContext()
        let evaluator = FormulaEvaluator(
            row: row,
            config: config,
            currentPropertyID: property.id,
            depth: 0,
            context: context
        )

        do {
            let text = try evaluator.evaluate(program).displayString
            // `today()`/`now()` results would go stale, so they are never
            // memoized (including when reached through a nested formula).
            if context.isDeterministic {
                FormulaResultCache.shared.insert(text, for: cacheKey)
            }
            return text
        } catch {
            if context.isDeterministic {
                FormulaResultCache.shared.insert("#ERROR", for: cacheKey)
            }
            return "#ERROR"
        }
    }

    static func validate(_ source: String) -> String? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            guard let program = FormulaProgramCache.program(for: trimmed) else {
                throw FormulaError()
            }
            let evaluator = FormulaEvaluator(
                row: .placeholder,
                config: .defaultConfig(),
                currentPropertyID: nil,
                depth: 0,
                context: FormulaEvaluationContext()
            )
            _ = try evaluator.evaluate(program)
            return nil
        } catch {
            return "Check the formula syntax."
        }
    }
}

// MARK: - Values

private enum FormulaValue: Equatable {
    case number(Double)
    case string(String)
    case boolean(Bool)
    case null

    var displayString: String {
        switch self {
        case .number(let value):
            return FormulaValue.formatNumber(value)
        case .string(let value):
            return value
        case .boolean(let value):
            return value ? "Yes" : "No"
        case .null:
            return ""
        }
    }

    var stringValue: String {
        switch self {
        case .number(let value):
            return FormulaValue.formatNumber(value)
        case .string(let value):
            return value
        case .boolean(let value):
            return value ? "true" : "false"
        case .null:
            return ""
        }
    }

    var numberValue: Double? {
        switch self {
        case .number(let value):
            return value
        case .string(let value):
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        case .boolean(let value):
            return value ? 1 : 0
        case .null:
            return 0
        }
    }

    var boolValue: Bool {
        switch self {
        case .number(let value):
            return value != 0
        case .string(let value):
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return false }
            if trimmed.caseInsensitiveCompare("false") == .orderedSame { return false }
            if trimmed == "0" { return false }
            return true
        case .boolean(let value):
            return value
        case .null:
            return false
        }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var isText: Bool {
        if case .string = self { return true }
        return false
    }

    static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if value == value.rounded(), abs(value) < 1e15 {
            return String(Int64(value))
        }
        var text = String(
            format: "%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            value
        )
        while text.hasSuffix("0") {
            text.removeLast()
        }
        if text.hasSuffix(".") {
            text.removeLast()
        }
        return text
    }
}

private struct FormulaError: Error {}

// MARK: - Tokenizer

private enum FormulaToken: Equatable {
    case number(Double)
    case string(String)
    case identifier(String)
    case symbol(String)
}

private struct FormulaLexer {
    private let characters: [Character]
    private var index = 0

    init(_ source: String) {
        characters = Array(source)
    }

    mutating func tokenize() throws -> [FormulaToken] {
        var tokens: [FormulaToken] = []

        while index < characters.count {
            let character = characters[index]

            if character.isWhitespace {
                index += 1
                continue
            }

            if character.isNumber || (character == "." && isNextNumber) {
                tokens.append(.number(try readNumber()))
                continue
            }

            if character == "\"" || character == "'" {
                tokens.append(.string(try readString(quote: character)))
                continue
            }

            if character.isLetter || character == "_" {
                tokens.append(.identifier(readIdentifier()))
                continue
            }

            if let symbol = readSymbol() {
                tokens.append(.symbol(symbol))
                continue
            }

            throw FormulaError()
        }

        return tokens
    }

    private var isNextNumber: Bool {
        guard index + 1 < characters.count else { return false }
        return characters[index + 1].isNumber
    }

    private mutating func readNumber() throws -> Double {
        var text = ""
        var hasDot = false
        var hasExponent = false

        while index < characters.count {
            let character = characters[index]
            if character.isNumber {
                text.append(character)
                index += 1
            } else if character == ".", !hasDot, !hasExponent {
                hasDot = true
                text.append(character)
                index += 1
            } else if (character == "e" || character == "E"), !hasExponent {
                hasExponent = true
                text.append(character)
                index += 1
                if index < characters.count,
                   characters[index] == "+" || characters[index] == "-" {
                    text.append(characters[index])
                    index += 1
                }
            } else {
                break
            }
        }

        guard let value = Double(text) else { throw FormulaError() }
        return value
    }

    private mutating func readString(quote: Character) throws -> String {
        index += 1
        var text = ""

        while index < characters.count {
            let character = characters[index]
            if character == quote {
                index += 1
                return text
            }
            if character == "\\", index + 1 < characters.count {
                index += 1
                let escaped = characters[index]
                switch escaped {
                case "n": text.append("\n")
                case "t": text.append("\t")
                case "\\": text.append("\\")
                case "\"": text.append("\"")
                case "'": text.append("'")
                default: text.append(escaped)
                }
                index += 1
                continue
            }
            text.append(character)
            index += 1
        }

        throw FormulaError()
    }

    private mutating func readIdentifier() -> String {
        var text = ""
        while index < characters.count {
            let character = characters[index]
            if character.isLetter || character.isNumber || character == "_" {
                text.append(character)
                index += 1
            } else {
                break
            }
        }
        return text
    }

    private mutating func readSymbol() -> String? {
        let character = characters[index]
        let twoCharacter = index + 1 < characters.count
            ? String(characters[index...(index + 1)])
            : nil

        if let twoCharacter,
           ["==", "!=", ">=", "<=", "&&", "||"].contains(twoCharacter) {
            index += 2
            return twoCharacter
        }

        if "+-*/%(),<>!".contains(character) {
            index += 1
            return String(character)
        }

        return nil
    }
}

// MARK: - Compiled program

private enum FormulaUnaryOperator {
    case not
    case negate
}

private enum FormulaBinaryOperator {
    case or
    case and
    case equal
    case notEqual
    case greaterThan
    case greaterThanOrEqual
    case lessThan
    case lessThanOrEqual
    case add
    case subtract
    case multiply
    case divide
    case remainder
}

private indirect enum FormulaExpression {
    case number(Double)
    case string(String)
    case boolean(Bool)
    case null
    case property(String)
    case unary(FormulaUnaryOperator, FormulaExpression)
    case binary(FormulaBinaryOperator, FormulaExpression, FormulaExpression)
    case call(name: String, arguments: [FormulaExpression])
}

private struct FormulaProgram {
    let expression: FormulaExpression
}

private struct FormulaCompiler {
    static func compile(_ source: String) throws -> FormulaProgram {
        var lexer = FormulaLexer(source)
        let tokens = try lexer.tokenize()
        guard !tokens.isEmpty else {
            return FormulaProgram(expression: .null)
        }
        var parser = FormulaParser(tokens: tokens)
        return FormulaProgram(expression: try parser.parse())
    }
}

/// Parsed programs keyed by their trimmed source string. `NSCache` is
/// thread-safe and evicts under memory pressure; failed parses are cached too
/// so a broken formula is not re-parsed for every cell.
private enum FormulaProgramCache {
    private final class Box {
        let program: FormulaProgram?

        init(program: FormulaProgram?) {
            self.program = program
        }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 512
        return cache
    }()

    static func program(for source: String) -> FormulaProgram? {
        let key = NSString(string: source)
        if let box = cache.object(forKey: key) {
            return box.program
        }
        let program = try? FormulaCompiler.compile(source)
        cache.setObject(Box(program: program), forKey: key)
        return program
    }
}

// MARK: - Result cache

private struct FormulaResultCacheKey: Hashable {
    let propertyID: String
    let source: String
    let rowID: String
    let title: String
    let fileExtension: String
    let createdAt: Date
    let modifiedAt: Date
    let values: [String: String]
    let properties: [DatabaseProperty]

    init(
        property: DatabaseProperty,
        source: String,
        row: DatabaseRow,
        properties: [DatabaseProperty]
    ) {
        self.propertyID = property.id
        self.source = source
        self.rowID = row.id
        self.title = row.title
        self.fileExtension = row.fileExtension
        self.createdAt = row.createdAt
        self.modifiedAt = row.modifiedAt
        self.values = row.values
        self.properties = properties
    }
}

/// Bounded, thread-safe memo of deterministic formula results. The key carries
/// every input that can affect a formula (property definition, row values, row
/// metadata and the property list used for nested formulas), so a change in any
/// input misses the cache instead of returning a stale value.
private final class FormulaResultCache: @unchecked Sendable {
    static let shared = FormulaResultCache()

    private let lock = NSLock()
    private var storage: [FormulaResultCacheKey: String] = [:]
    private let limit = 2048

    func value(for key: FormulaResultCacheKey) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func insert(_ value: String, for key: FormulaResultCacheKey) {
        lock.lock()
        defer { lock.unlock() }
        if storage.count >= limit {
            storage.removeAll(keepingCapacity: true)
        }
        storage[key] = value
    }
}

// MARK: - Evaluator

private final class FormulaEvaluationContext {
    /// Cleared when `today()`/`now()` runs so the result is not memoized.
    var isDeterministic = true
}

private struct FormulaEvaluator {
    let row: DatabaseRow
    let config: DatabaseConfig
    let currentPropertyID: String?
    let depth: Int
    let context: FormulaEvaluationContext

    private static let calendar = Calendar.current

    func evaluate(_ program: FormulaProgram) throws -> FormulaValue {
        try evaluate(program.expression)
    }

    private func evaluate(_ expression: FormulaExpression) throws -> FormulaValue {
        switch expression {
        case .number(let value):
            return .number(value)
        case .string(let value):
            return .string(value)
        case .boolean(let value):
            return .boolean(value)
        case .null:
            return .null
        case .property(let name):
            return propertyValue(named: name)
        case .unary(let op, let operand):
            let value = try evaluate(operand)
            switch op {
            case .not:
                return .boolean(!value.boolValue)
            case .negate:
                return .number(-(value.numberValue ?? 0))
            }
        case .binary(let op, let left, let right):
            let leftValue = try evaluate(left)
            let rightValue = try evaluate(right)
            return apply(op, leftValue, rightValue)
        case .call(let name, let arguments):
            let values = try arguments.map { try evaluate($0) }
            return try apply(function: name, arguments: values)
        }
    }

    func propertyValue(named name: String) -> FormulaValue {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let property = config.properties.first(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame || $0.id == trimmed
        }) else {
            return .null
        }

        if property.type == .formula {
            guard property.id != currentPropertyID,
                  depth < 8,
                  !property.formula.isEmpty else {
                return .null
            }
            let source = property.formula.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let program = FormulaProgramCache.program(for: source) else {
                return .null
            }
            do {
                let nested = FormulaEvaluator(
                    row: row,
                    config: config,
                    currentPropertyID: property.id,
                    depth: depth + 1,
                    context: context
                )
                return try nested.evaluate(program)
            } catch {
                return .null
            }
        }

        let raw = row.rawValue(for: property)
        if raw.isEmpty { return .null }

        switch property.type {
        case .number:
            return Double(raw).map(FormulaValue.number) ?? .string(raw)
        case .checkbox:
            return .boolean(raw == "true")
        default:
            return .string(raw)
        }
    }

    private func apply(
        _ op: FormulaBinaryOperator,
        _ left: FormulaValue,
        _ right: FormulaValue
    ) -> FormulaValue {
        switch op {
        case .or:
            return .boolean(left.boolValue || right.boolValue)
        case .and:
            return .boolean(left.boolValue && right.boolValue)
        case .equal:
            return .boolean(equal(left, right))
        case .notEqual:
            return .boolean(!equal(left, right))
        case .greaterThan:
            return .boolean(compare(left, right) == .orderedDescending)
        case .greaterThanOrEqual:
            return .boolean(compare(left, right) != .orderedAscending)
        case .lessThan:
            return .boolean(compare(left, right) == .orderedAscending)
        case .lessThanOrEqual:
            return .boolean(compare(left, right) != .orderedDescending)
        case .add:
            if left.isText || right.isText {
                return .string(left.stringValue + right.stringValue)
            }
            return .number((left.numberValue ?? 0) + (right.numberValue ?? 0))
        case .subtract:
            return .number((left.numberValue ?? 0) - (right.numberValue ?? 0))
        case .multiply:
            return .number((left.numberValue ?? 0) * (right.numberValue ?? 0))
        case .divide:
            let divisor = right.numberValue ?? 0
            return divisor == 0 ? .null : .number((left.numberValue ?? 0) / divisor)
        case .remainder:
            let divisor = right.numberValue ?? 0
            return divisor == 0
                ? .null
                : .number((left.numberValue ?? 0).truncatingRemainder(dividingBy: divisor))
        }
    }

    private func apply(function: String, arguments: [FormulaValue]) throws -> FormulaValue {
        let name = function.lowercased()
        let first = arguments.first ?? .null

        switch name {
        case "if":
            guard arguments.count >= 2 else { throw FormulaError() }
            if first.boolValue {
                return arguments[1]
            }
            return arguments.count > 2 ? arguments[2] : .null

        case "and":
            return .boolean(arguments.allSatisfy(\.boolValue))

        case "or":
            return .boolean(arguments.contains(where: \.boolValue))

        case "not":
            return .boolean(!first.boolValue)

        case "concat":
            return .string(arguments.map(\.stringValue).joined())

        case "round":
            let value = first.numberValue ?? 0
            let digits = Int(arguments.count > 1 ? (arguments[1].numberValue ?? 0) : 0)
            let factor = pow(10, Double(max(-6, min(6, digits))))
            return .number((value * factor).rounded() / factor)

        case "floor":
            return .number(floor(first.numberValue ?? 0))

        case "ceil":
            return .number(ceil(first.numberValue ?? 0))

        case "abs":
            return .number(abs(first.numberValue ?? 0))

        case "min":
            let values = arguments.compactMap(\.numberValue)
            return values.min().map(FormulaValue.number) ?? .null

        case "max":
            let values = arguments.compactMap(\.numberValue)
            return values.max().map(FormulaValue.number) ?? .null

        case "length":
            return .number(Double(first.stringValue.count))

        case "upper":
            return .string(first.stringValue.uppercased())

        case "lower":
            return .string(first.stringValue.lowercased())

        case "trim":
            return .string(first.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))

        case "contains":
            guard arguments.count >= 2 else { return .boolean(false) }
            return .boolean(
                first.stringValue.localizedCaseInsensitiveContains(arguments[1].stringValue)
            )

        case "startswith":
            guard arguments.count >= 2 else { return .boolean(false) }
            return .boolean(
                first.stringValue.lowercased().hasPrefix(arguments[1].stringValue.lowercased())
            )

        case "endswith":
            guard arguments.count >= 2 else { return .boolean(false) }
            return .boolean(
                first.stringValue.lowercased().hasSuffix(arguments[1].stringValue.lowercased())
            )

        case "empty":
            return .boolean(first.isNull || first.stringValue.isEmpty)

        case "notempty":
            return .boolean(!(first.isNull || first.stringValue.isEmpty))

        case "tonumber":
            return first.numberValue.map(FormulaValue.number) ?? .null

        case "tostring":
            return .string(first.stringValue)

        case "year", "month", "day":
            guard let date = Self.parseDate(first.stringValue) else { return .null }
            let component: Calendar.Component = name == "year"
                ? .year
                : (name == "month" ? .month : .day)
            let value = Self.calendar.component(component, from: date)
            return .number(Double(value))

        case "dateformat":
            guard let date = Self.parseDate(first.stringValue) else { return .null }
            let format = arguments.count > 1 && !arguments[1].stringValue.isEmpty
                ? arguments[1].stringValue
                : "yyyy-MM-dd"
            return .string(FormulaDateFormatters.formatter(for: format).string(from: date))

        case "today":
            context.isDeterministic = false
            return .string(FormulaDateFormatters.isoDay.string(from: Date()))

        case "now":
            context.isDeterministic = false
            return .string(DatabaseRow.isoFormatter.string(from: Date()))

        default:
            throw FormulaError()
        }
    }

    private func equal(_ left: FormulaValue, _ right: FormulaValue) -> Bool {
        if let leftNumber = left.numberValue,
           let rightNumber = right.numberValue,
           (left.isText == false || Double(left.stringValue) != nil),
           (right.isText == false || Double(right.stringValue) != nil) {
            return leftNumber == rightNumber
        }
        return left.stringValue.localizedCaseInsensitiveCompare(right.stringValue) == .orderedSame
    }

    private func compare(_ left: FormulaValue, _ right: FormulaValue) -> ComparisonResult {
        if let leftNumber = left.numberValue,
           let rightNumber = right.numberValue,
           (left.isText == false || Double(left.stringValue) != nil),
           (right.isText == false || Double(right.stringValue) != nil) {
            if leftNumber == rightNumber { return .orderedSame }
            return leftNumber < rightNumber ? .orderedAscending : .orderedDescending
        }
        return left.stringValue.localizedStandardCompare(right.stringValue)
    }

    private static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = DatabaseRow.isoFormatter.date(from: trimmed) {
            return date
        }
        return FormulaDateFormatters.isoDay.date(from: trimmed)
    }
}

// MARK: - Formatters

/// Date formatters are comparatively expensive to create, so they are hoisted
/// into shared instances. `DateFormatter` is thread-safe once configured, and
/// the format cache is lock-protected for lookups from any thread.
private enum FormulaDateFormatters {
    static let isoDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let lock = NSLock()
    private static var formatters: [String: DateFormatter] = [:]
    private static let limit = 32

    static func formatter(for format: String) -> DateFormatter {
        lock.lock()
        defer { lock.unlock() }
        if let formatter = formatters[format] {
            return formatter
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        if formatters.count >= limit {
            formatters.removeAll(keepingCapacity: true)
        }
        formatters[format] = formatter
        return formatter
    }
}

// MARK: - Parser

private struct FormulaParser {
    let tokens: [FormulaToken]
    var index = 0

    mutating func parse() throws -> FormulaExpression {
        let expression = try orExpression()
        guard index == tokens.count else { throw FormulaError() }
        return expression
    }

    private var current: FormulaToken? {
        index < tokens.count ? tokens[index] : nil
    }

    private mutating func advance() -> FormulaToken? {
        guard index < tokens.count else { return nil }
        defer { index += 1 }
        return tokens[index]
    }

    private mutating func match(_ symbol: String) -> Bool {
        guard case .symbol(let value)? = current, value == symbol else {
            return false
        }
        index += 1
        return true
    }

    private mutating func matchWord(_ word: String) -> Bool {
        guard case .identifier(let value)? = current,
              value.caseInsensitiveCompare(word) == .orderedSame else {
            return false
        }
        index += 1
        return true
    }

    private mutating func expect(_ symbol: String) throws {
        guard match(symbol) else { throw FormulaError() }
    }

    private mutating func expression() throws -> FormulaExpression {
        try orExpression()
    }

    private mutating func orExpression() throws -> FormulaExpression {
        var expression = try andExpression()
        while true {
            if match("||") || matchWord("or") {
                expression = .binary(.or, expression, try andExpression())
            } else {
                return expression
            }
        }
    }

    private mutating func andExpression() throws -> FormulaExpression {
        var expression = try equalityExpression()
        while true {
            if match("&&") || matchWord("and") {
                expression = .binary(.and, expression, try equalityExpression())
            } else {
                return expression
            }
        }
    }

    private mutating func equalityExpression() throws -> FormulaExpression {
        var expression = try comparisonExpression()
        while true {
            if match("==") {
                expression = .binary(.equal, expression, try comparisonExpression())
            } else if match("!=") {
                expression = .binary(.notEqual, expression, try comparisonExpression())
            } else {
                return expression
            }
        }
    }

    private mutating func comparisonExpression() throws -> FormulaExpression {
        var expression = try additiveExpression()
        while true {
            if match(">=") {
                expression = .binary(
                    .greaterThanOrEqual,
                    expression,
                    try additiveExpression()
                )
            } else if match("<=") {
                expression = .binary(
                    .lessThanOrEqual,
                    expression,
                    try additiveExpression()
                )
            } else if match(">") {
                expression = .binary(.greaterThan, expression, try additiveExpression())
            } else if match("<") {
                expression = .binary(.lessThan, expression, try additiveExpression())
            } else {
                return expression
            }
        }
    }

    private mutating func additiveExpression() throws -> FormulaExpression {
        var expression = try multiplicativeExpression()
        while true {
            if match("+") {
                expression = .binary(.add, expression, try multiplicativeExpression())
            } else if match("-") {
                expression = .binary(.subtract, expression, try multiplicativeExpression())
            } else {
                return expression
            }
        }
    }

    private mutating func multiplicativeExpression() throws -> FormulaExpression {
        var expression = try unaryExpression()
        while true {
            if match("*") {
                expression = .binary(.multiply, expression, try unaryExpression())
            } else if match("/") {
                expression = .binary(.divide, expression, try unaryExpression())
            } else if match("%") {
                expression = .binary(.remainder, expression, try unaryExpression())
            } else {
                return expression
            }
        }
    }

    private mutating func unaryExpression() throws -> FormulaExpression {
        if match("!") || matchWord("not") {
            return .unary(.not, try unaryExpression())
        }
        if match("-") {
            return .unary(.negate, try unaryExpression())
        }
        return try primaryExpression()
    }

    private mutating func primaryExpression() throws -> FormulaExpression {
        guard let token = advance() else { throw FormulaError() }

        switch token {
        case .number(let value):
            return .number(value)
        case .string(let value):
            return .string(value)
        case .identifier(let name):
            if case .symbol("(")? = current {
                return try functionCall(name: name)
            }
            switch name.lowercased() {
            case "true": return .boolean(true)
            case "false": return .boolean(false)
            case "null", "empty": return .null
            default: return .property(name)
            }
        case .symbol("("):
            let expression = try expression()
            try expect(")")
            return expression
        default:
            throw FormulaError()
        }
    }

    private mutating func functionCall(name: String) throws -> FormulaExpression {
        try expect("(")

        if name.caseInsensitiveCompare("prop") == .orderedSame {
            let propertyName = try propertyNameArgument()
            try expect(")")
            return .property(propertyName)
        }

        var arguments: [FormulaExpression] = []
        if !match(")") {
            repeat {
                arguments.append(try expression())
            } while match(",")
            try expect(")")
        }

        return .call(name: name, arguments: arguments)
    }

    private mutating func propertyNameArgument() throws -> String {
        guard let token = advance() else { throw FormulaError() }
        switch token {
        case .string(let value):
            return value
        case .identifier(let value):
            return value
        default:
            throw FormulaError()
        }
    }
}

private extension DatabaseRow {
    static var placeholder: DatabaseRow {
        DatabaseRow(
            id: "",
            url: URL(fileURLWithPath: "/"),
            relativePath: "",
            title: "Untitled",
            fileExtension: "md",
            isMarkdown: true,
            createdAt: Date(),
            modifiedAt: Date(),
            values: [:]
        )
    }
}
