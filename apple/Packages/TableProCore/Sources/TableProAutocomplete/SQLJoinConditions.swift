import Foundation

public struct SQLJoinColumn: Sendable {
    public let name: String
    public let type: String?
    public let isPrimaryKey: Bool

    public init(name: String, type: String? = nil, isPrimaryKey: Bool = false) {
        self.name = name
        self.type = type
        self.isPrimaryKey = isPrimaryKey
    }
}

// One foreign key, its column pairs in key order.
public struct SQLCompletionForeignKey: Sendable, Hashable {
    public let name: String
    public let columns: [String]
    public let referencedTable: String
    public let referencedSchema: String?
    public let referencedColumns: [String]

    public init(
        name: String,
        columns: [String],
        referencedTable: String,
        referencedSchema: String? = nil,
        referencedColumns: [String]
    ) {
        self.name = name
        self.columns = columns
        self.referencedTable = referencedTable
        self.referencedSchema = referencedSchema
        self.referencedColumns = referencedColumns
    }

    // A driver reports one row per column pair.
    public struct Row: Sendable {
        public let name: String
        public let column: String
        public let referencedTable: String
        public let referencedSchema: String?
        public let referencedColumn: String

        public init(name: String, column: String, referencedTable: String, referencedSchema: String?, referencedColumn: String) {
            self.name = name
            self.column = column
            self.referencedTable = referencedTable
            self.referencedSchema = referencedSchema
            self.referencedColumn = referencedColumn
        }
    }

    // A composite key's rows share its name and target. Keys keep the order the driver read them in.
    public static func grouping(_ rows: [Row]) -> [SQLCompletionForeignKey] {
        struct Identity: Hashable {
            let name: String
            let table: String
            let schema: String?
        }
        var order: [Identity] = []
        var pairs: [Identity: [(column: String, referenced: String)]] = [:]
        for row in rows {
            let identity = Identity(name: row.name, table: row.referencedTable, schema: row.referencedSchema)
            if pairs[identity] == nil { order.append(identity) }
            let pair = (column: row.column, referenced: row.referencedColumn)
            guard pairs[identity]?.contains(where: { $0 == pair }) != true else { continue }
            pairs[identity, default: []].append(pair)
        }
        return order.map { identity in
            let keyPairs = pairs[identity] ?? []
            return SQLCompletionForeignKey(
                name: identity.name,
                columns: keyPairs.map { $0.column },
                referencedTable: identity.table,
                referencedSchema: identity.schema,
                referencedColumns: keyPairs.map { $0.referenced }
            )
        }
    }
}

// The table whose ON the cursor follows, and the tables that ON may name, nearest first.
public struct SQLJoinScope: Sendable, Equatable {
    public let joined: TableReference
    public let earlier: [TableReference]

    public init(joined: TableReference, earlier: [TableReference]) {
        self.joined = joined
        self.earlier = earlier
    }
}

struct SQLJoinComparison: Sendable {
    let scope: SQLJoinScope
    let reference: TableReference
    private let column: String
    private let isQuoted: Bool

    init?(scope: SQLJoinScope, in stream: SQLTokenStream, before cursor: Int) {
        guard let equals = stream.tokens.lastIndex(where: { $0.range.location < cursor }), stream.text(equals) == "=",
              stream.isName(equals - 1), stream.kind(equals - 2) == .dot, stream.isName(equals - 3) else { return nil }
        let qualifier = stream.name(equals - 3)
        let quotedQualifier = stream.kind(equals - 3) == .quoted
        let references = (scope.earlier + [scope.joined]).filter {
            quotedQualifier ? $0.identifier == qualifier : $0.identifier.caseInsensitiveCompare(qualifier) == .orderedSame
        }
        guard references.count == 1, let reference = references.first else { return nil }
        self.scope = scope
        self.reference = reference
        self.column = stream.name(equals - 1)
        self.isQuoted = stream.kind(equals - 1) == .quoted
    }

    func matches(_ name: String) -> Bool {
        isQuoted ? column == name : column.caseInsensitiveCompare(name) == .orderedSame
    }
}

enum SQLJoinConditions {
    struct Side {
        let reference: TableReference
        let keys: [SQLCompletionForeignKey]
        let columns: [SQLJoinColumn]
    }

    struct ColumnPair: Equatable {
        let earlier: String
        let joined: String
    }

    struct Condition: Equatable {
        let earlier: TableReference
        let constraintName: String?
        let columns: [ColumnPair]
    }

    // Per earlier table, nearest first: its keys to the joined table, then the joined table's keys to it. The earlier
    // table's column goes first either way, and a self-join yields both orientations.
    static func conditions(joined: Side, earlier: [Side]) -> [Condition] {
        let joinedNames = joined.columns.map(\.name)
        return earlier.flatMap { side -> [Condition] in
            let earlierNames = side.columns.map(\.name)
            let outgoing = side.keys.filter { targets($0, from: side.reference, joined.reference) }.map { key in
                Condition(earlier: side.reference, constraintName: key.name, columns: zip(key.columns, key.referencedColumns).map {
                    ColumnPair(earlier: spelling($0.0, in: earlierNames), joined: spelling($0.1, in: joinedNames))
                })
            }
            let incoming = joined.keys.filter { targets($0, from: joined.reference, side.reference) }.map { key in
                Condition(earlier: side.reference, constraintName: key.name, columns: zip(key.columns, key.referencedColumns).map {
                    ColumnPair(earlier: spelling($0.1, in: earlierNames), joined: spelling($0.0, in: joinedNames))
                })
            }
            let declared = outgoing + incoming
            return declared.isEmpty ? inferredConditions(earlier: side, joined: joined) : declared
        }
    }

    private static func inferredConditions(earlier: Side, joined: Side) -> [Condition] {
        // Two unaliased tables with the same name cannot be identified by the qualifiers this completion writes.
        guard earlier.reference.identifier.caseInsensitiveCompare(joined.reference.identifier) != .orderedSame else { return [] }
        let forward = inferredPair(from: earlier, to: joined).map { ColumnPair(earlier: $0.source, joined: $0.target) }
        let reverse = inferredPair(from: joined, to: earlier).map { ColumnPair(earlier: $0.target, joined: $0.source) }
        return [forward, reverse].compactMap { $0 }.map {
            Condition(earlier: earlier.reference, constraintName: nil, columns: [$0])
        }
    }

    // A conventional reference can name a whole primary key only when the target has a single key column.
    private static func inferredPair(from source: Side, to target: Side) -> (source: String, target: String)? {
        let primaryKey = target.columns.filter(\.isPrimaryKey)
        guard primaryKey.count == 1, let key = primaryKey.first, let type = comparableType(key.type) else { return nil }

        let stems = tableStems(target.reference.tableName)
        let keyName = normalizedName(key.name)
        var expected = Set(stems.map { $0 + keyName })
        // A key such as user_id already includes the table name.
        if stems.contains(where: { keyName.hasPrefix($0) && keyName != $0 }) { expected.insert(keyName) }
        let matches = source.columns.filter { expected.contains(normalizedName($0.name)) && comparableType($0.type) == type }
        guard matches.count == 1, let column = matches.first else { return nil }
        return (column.name, key.name)
    }

    private static func normalizedName(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "_", with: "")
    }

    private static func tableStems(_ table: String) -> [String] {
        let name = normalizedName(table)
        guard !name.isEmpty else { return [] }
        var stems = [name]
        if name.count > 2, name.hasSuffix("s"), !name.hasSuffix("ss") { stems.append(String(name.dropLast())) }
        if name.count > 3, name.hasSuffix("ies") { stems.append(String(name.dropLast(3)) + "y") }
        if ["ches", "shes", "sses", "xes", "zes"].contains(where: { name.hasSuffix($0) }) {
            stems.append(String(name.dropLast(2)))
        }
        return stems
    }

    private static func comparableType(_ declared: String?) -> String? {
        guard var type = declared?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        // Length, precision and scale do not make these scalar values incomparable. Keep array and custom type names intact.
        if type.hasSuffix(")"), let open = type.firstIndex(of: "(") {
            let arguments = type[type.index(after: open)..<type.index(before: type.endIndex)]
            if arguments.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "," || $0 == " ") }) {
                type = type[..<open].trimmingCharacters(in: .whitespaces)
            }
        }
        switch type {
        case "tinyint", "smallint", "mediumint", "int", "integer", "bigint", "int2", "int4", "int8": return "integer"
        case "varchar", "nvarchar", "varchar2", "nvarchar2", "character varying", "text": return "text"
        case "numeric", "decimal", "number": return "decimal"
        case "uuid", "uniqueidentifier", "char", "nchar", "character", "binary", "varbinary", "bytea": return type
        default: return nil
        }
    }

    // A key with no target schema points into its own table's namespace. The catalog keeps only keys that stay in the
    // namespace they were read in, so with the owner unqualified a key reaches the unqualified tables, and with the
    // owner qualified it reaches only tables qualified the same way.
    private static func targets(
        _ key: SQLCompletionForeignKey,
        from owner: TableReference,
        _ reference: TableReference
    ) -> Bool {
        guard key.referencedTable.caseInsensitiveCompare(reference.tableName) == .orderedSame,
              !key.columns.isEmpty, key.columns.count == key.referencedColumns.count else { return false }
        switch (key.referencedSchema ?? owner.schema, reference.schema) {
        case (nil, nil):
            return true
        case let (keySchema?, schema?):
            return keySchema.caseInsensitiveCompare(schema) == .orderedSame
        case (.some, nil):
            return owner.schema == nil
        case (nil, .some):
            return false
        }
    }

    // SQLite reports a key's columns as its REFERENCES clause spells them, which may differ in case from the table's.
    private static func spelling(_ column: String, in columns: [String]) -> String {
        guard !columns.contains(column) else { return column }
        let matches = columns.filter { $0.caseInsensitiveCompare(column) == .orderedSame }
        return matches.count == 1 ? matches[0] : column
    }
}
