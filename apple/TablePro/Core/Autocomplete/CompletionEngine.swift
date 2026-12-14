import Foundation
import TableProAutocomplete
import TableProPluginKit
import TableProSQLGrammar

struct CompletionContext {
    let items: [SQLCompletionItem]
    // The wider ranked pool an open popup re-ranks against as the prefix grows; `items` is the slice it shows.
    let candidates: [SQLCompletionItem]
    let candidatesTruncated: Bool
    let replacementRange: NSRange
    let sqlContext: SQLContext
}

final class CompletionEngine {
    private let provider: SQLCompletionProvider
    private let identifierRules: SQLIdentifierRules?
    private let schemaProvider: SQLSchemaProvider?
    private let databaseType: DatabaseType?

    init(
        schemaProvider: SQLSchemaProvider?,
        databaseType: DatabaseType? = nil,
        dialect: SQLDialectDescriptor? = nil,
        statementCompletions: [CompletionEntry] = [],
        grammar: SQLLexicalGrammar? = nil
    ) {
        self.provider = SQLCompletionProvider(
            schemaProvider: schemaProvider,
            databaseType: databaseType,
            dialect: dialect,
            statementCompletions: statementCompletions,
            grammar: grammar
        )
        self.identifierRules = databaseType?.identifierRules
        self.schemaProvider = schemaProvider
        self.databaseType = databaseType
    }

    func updateFavoriteKeywords(_ keywords: [String: (name: String, query: String)]) {
        provider.updateFavoriteKeywords(keywords)
    }

    // Every SQL completion item passes through the engine on its way to a surface, so both case policies apply here.
    func rank(
        _ items: [SQLCompletionItem],
        prefix: String,
        context: SQLContext,
        keywordCase: SQLKeywordCase,
        identifierCase: SQLIdentifierCase = .default
    ) -> [SQLCompletionItem] {
        spelled(
            provider.filterRankAndLimit(items, prefix: prefix, context: context),
            typedPrefix: prefix,
            context: context,
            keywordCase: keywordCase,
            identifierCase: identifierCase
        )
    }

    private func spelled(
        _ items: [SQLCompletionItem],
        typedPrefix: String,
        context: SQLContext,
        keywordCase: SQLKeywordCase,
        identifierCase: SQLIdentifierCase
    ) -> [SQLCompletionItem] {
        let cased = SQLCompletionCasing.applied(to: items, typedPrefix: typedPrefix, policy: keywordCase)
        guard let identifierRules else { return cased }
        return SQLIdentifierSpelling(rules: identifierRules, policy: identifierCase).applied(
            to: cased,
            typedPrefix: typedPrefix,
            quoting: SQLIdentifierTokenQuoting(context.quotedName)
        )
    }

    // A bare filter fragment completes as the WHERE clause it denotes; ranges come back relative to `fragment`.
    func filterCompletions(
        fragment: String,
        cursorPosition: Int,
        tableName: String,
        keywordCase: SQLKeywordCase = .default,
        identifierCase: SQLIdentifierCase = .default
    ) async -> CompletionContext? {
        let clausePrefix = "WHERE "
        let prefixLength = (clausePrefix as NSString).length
        let references = [TableReference(tableName: tableName, alias: nil)]

        guard let context = await getCompletions(
            text: clausePrefix + fragment,
            cursorPosition: cursorPosition + prefixLength,
            keywordCase: keywordCase,
            identifierCase: identifierCase,
            forcedTableReferences: references
        ), context.replacementRange.location >= prefixLength else {
            return nil
        }

        let sqlContext = context.sqlContext.offset(by: -prefixLength)
        return CompletionContext(
            items: context.items,
            candidates: context.candidates,
            candidatesTruncated: context.candidatesTruncated,
            replacementRange: NSRange(sqlContext.prefixRange),
            sqlContext: sqlContext
        )
    }

    // Ranges are relative to `text`; a caller that hands in a window shifts the context back with `offset(by:)`.
    func getCompletions(
        text: String,
        cursorPosition: Int,
        keywordCase: SQLKeywordCase = .default,
        identifierCase: SQLIdentifierCase = .default,
        forcedTableReferences: [TableReference]? = nil,
        suppressesEmptyPrefix: Bool = false
    ) async -> CompletionContext? {
        let session = await provider.completionSession(
            text: text,
            cursorPosition: cursorPosition,
            forcedTableReferences: forcedTableReferences,
            suppressesEmptyPrefix: suppressesEmptyPrefix
        )
        guard !session.items.isEmpty else { return nil }

        let groups = await insertGroups(for: session.context, identifierCase: identifierCase)
        return CompletionContext(
            items: groups + spelled(
                session.items,
                typedPrefix: session.context.prefix,
                context: session.context,
                keywordCase: keywordCase,
                identifierCase: identifierCase
            ),
            candidates: session.candidates,
            candidatesTruncated: session.candidatesTruncated,
            replacementRange: NSRange(session.context.prefixRange),
            sqlContext: session.context
        )
    }

    // Build groups from the full catalog in table order, not from the ranked, capped popup.
    // They only belong to an empty slot; typing a prefix re-ranks the individual columns.
    private func insertGroups(for context: SQLContext, identifierCase: SQLIdentifierCase) async -> [SQLCompletionItem] {
        guard let listed = context.insertColumnSlot, let schemaProvider, let databaseType,
              let target = context.targetTable ?? context.tableReferences.first else { return [] }
        let columns = await schemaProvider.getColumns(for: target.tableName, schema: target.schema)
        let primaryKey = columns.filter(\.isPrimaryKey).map(\.name)
        let family = SQLTypeFamily.of(databaseType)
        let existing = Set(listed.compactMap { part -> String? in
            guard case .statement(let name, let quoted) = part else { return nil }
            if quoted { return name }
            return identifierRules?.folding == .upper ? name.uppercased() : name.lowercased()
        })
        let writable = columns.filter { column in
            let extra = column.extra?.uppercased() ?? ""
            guard !existing.contains(column.name), !extra.contains("AUTO_INCREMENT"), extra != "IDENTITY" else { return false }
            return RowGenerationColumnReader.ownership(
                of: column, family: family, primaryKey: primaryKey, hasRowID: true
            ) == .none
        }
        let names = writable.map { SQLCompletionItem(label: $0.name, kind: .column, identifier: .catalog($0.name)) }
        let written = spelled(names, typedPrefix: "", context: context, keywordCase: .default, identifierCase: identifierCase)
        var mandatory: [String] = []
        var optional: [String] = []
        for (column, item) in zip(writable, written) {
            if column.isNullable || RowGenerationColumnReader.hasDefault(column) {
                optional.append(item.insertText)
            } else {
                mandatory.append(item.insertText)
            }
        }
        var groups: [SQLCompletionItem] = []
        func add(_ label: String, _ fields: [String]) {
            guard !fields.isEmpty else { return }
            let sql = fields.joined(separator: ", ")
            let preview = fields.prefix(4).joined(separator: ", ") + (fields.count > 4 ? ", …" : "")
            groups.append(SQLCompletionItem(label: label, kind: .column, insertText: sql,
                                            detail: "\(fields.count) · \(preview)", documentation: sql))
        }
        add(String(localized: "Mandatory columns"), mandatory)
        if !mandatory.isEmpty, !optional.isEmpty {
            add(String(localized: "Mandatory + optional columns"), written.map(\.insertText))
        }
        add(String(localized: "Optional columns"), optional)
        return groups
    }
}
