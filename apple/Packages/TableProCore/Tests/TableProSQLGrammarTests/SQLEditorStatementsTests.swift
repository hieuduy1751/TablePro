import Foundation
import TableProSQLGrammar
import Testing

struct SQLEditorStatementsTests {
    private let grammar: SQLLexicalGrammar = [.untaggedDollarQuotes, .taggedDollarQuotes, .nestedBlockComments]

    @Test("Run at either caret selects just that query and preserves UTF-16 offsets")
    func cursorQueries() {
        let first = "select '🍎' from campaigns where id = 'a'"
        let second = "select * from smart_links where campaign_id = 'a'"
        for gap in ["\n\n", "\n", "\r\n \r\n  "] {
            let text = "SELECT 0;\n" + first + gap + second
            var index = SQLStatementCursorIndex(grammar: grammar)
            for query in [first, second] {
                let range = (text as NSString).range(of: query)
                for caret in [range.location, range.upperBound] {
                    let raw = index.statementAtCursor(caret, in: text)
                    let current = SQLEditorStatements.current(raw, at: caret, grammar: grammar)
                    #expect(current.contentRange == range)
                    #expect(current.sql.trimmingCharacters(in: .whitespacesAndNewlines) == query)
                }
            }
        }
    }

    @Test("Do not split nested SQL, set operations, literals, comments or INSERT SELECT")
    func continuations() {
        for sql in [
            "SELECT *\nFROM t\n\nWHERE id IN (\nSELECT id FROM u\n)",
            "SELECT 1\nUNION ALL\n\nSELECT 2\nEXCEPT\nSELECT 3",
            "WITH t AS (\nSELECT 1\n)\nSELECT * FROM t",
            "SELECT 'x\nSELECT y', $$a\nSELECT b$$ /*\nSELECT z\n*/",
            "INSERT INTO t\nSELECT 1",
            "SELECT * FROM t\nWITH (NOLOCK)"
        ] {
            let statement = SQLStatementScanner.LocatedStatement(sql: sql, offset: 0)
            #expect(SQLEditorStatements.split(statement, grammar: grammar).map(\.sql) == [sql])
        }
    }

    @Test("An indented CTE owns its main SELECT and the final semicolon")
    func followingCTE() {
        let sql = "SELECT 1\n\n  WITH t(x) AS (SELECT 2)\nSELECT * FROM t;"
        let raw = SQLStatementScanner.navigableStatements(in: sql, grammar: grammar)
        #expect(raw.count == 1)
        let queries = raw.flatMap { SQLEditorStatements.split($0, grammar: grammar) }
        #expect(queries.map { (sql as NSString).substring(with: $0.contentRange) } == [
            "SELECT 1", "WITH t(x) AS (SELECT 2)\nSELECT * FROM t;"
        ])
    }
}
