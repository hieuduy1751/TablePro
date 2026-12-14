import Foundation

/// Only the editor infers boundaries. Explicit selections, scripts and the server's statement
/// classifier still use the dialect's real terminators.
public enum SQLEditorStatements {
    public typealias Statement = SQLStatementScanner.LocatedStatement

    public static func current(_ statement: Statement, at cursor: Int, grammar: SQLLexicalGrammar) -> Statement {
        let queries = split(statement, grammar: grammar)
        return queries.last { $0.offset <= cursor } ?? statement
    }

    public static func split(_ statement: Statement, grammar: SQLLexicalGrammar) -> [Statement] {
        guard statement.hasContent, !statement.isClientLine, statement.clientDelimiter == nil,
              statement.copyRows == nil, statement.delimiterLength == 0,
              statement.sql.utf8.contains(10) || statement.sql.utf8.contains(13) else { return [statement] }
        let text = statement.sql as NSString
        // Executable comments can contain SELECT tokens that cannot run outside their wrapper.
        if grammar.contains(.executableComments), statement.sql.contains("/*") { return [statement] }
        var tokens = SQLTokenCursor(text, grammar: grammar)
        let first = tokens.next()?.word
        guard first == "SELECT" || first == "WITH" else { return [statement] }
        var hasSelect = first == "SELECT"
        var start = 0
        var queries: [Statement] = []
        while let token = tokens.next() {
            guard tokens.parenDepth == 0, let word = token.word else { continue }
            switch word {
            case "UNION", "INTERSECT", "EXCEPT", "MINUS":
                hasSelect = false
            case "SELECT", "WITH":
                if word == "WITH", !startsCTE(tokens) { continue }
                if hasSelect, let boundary = lineStart(before: tokens.tokenStart, in: text) {
                    let range = NSRange(location: start, length: boundary - start)
                    queries.append(Statement(sql: text.substring(with: range), offset: statement.offset + start))
                    start = boundary
                    hasSelect = false
                }
                if word == "SELECT" { hasSelect = true }
            default:
                continue
            }
        }
        guard start > 0 else { return [statement] }
        queries.append(Statement(sql: text.substring(from: start), offset: statement.offset + start,
                                 terminator: statement.terminator, acceptsBindParameters: statement.acceptsBindParameters))
        return queries
    }

    private static func startsCTE(_ tokens: SQLTokenCursor) -> Bool {
        var lookahead = tokens
        if lookahead.peek()?.word == "RECURSIVE" { _ = lookahead.next() }
        guard lookahead.next()?.identifier != nil else { return false }
        if lookahead.peek()?.isSymbol(SQLTokenCursor.openParen) == true {
            repeat { guard lookahead.next() != nil else { return false } } while lookahead.parenDepth > 0
        }
        return lookahead.next()?.word == "AS"
    }

    // Include the indentation so a caret at column zero runs the line it is on.
    private static func lineStart(before offset: Int, in text: NSString) -> Int? {
        var index = offset
        while index > 0 {
            switch text.character(at: index - 1) {
            case 9, 32: index -= 1
            case 10, 13: return index
            default: return nil
            }
        }
        return nil
    }
}
