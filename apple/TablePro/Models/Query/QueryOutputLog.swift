import Foundation
import TableProPluginKit
import TableProUtilities

// The transcript follows the open tab. It is separate from the saved query history and does not store result rows.
struct QueryOutputLog: Equatable {
    private static let capacity = 100
    private static let maximumSQLLength = 4_000
    private var connectionOpenedAt: Date?
    private var entries: [String] = []

    var text: String {
        let connection = connectionOpenedAt.map { "\(Self.stamp($0)) \(String(localized: "Connected"))" }
        return ([connection].compactMap { $0 } + entries).joined(separator: "\n")
    }

    mutating func append(
        _ request: QueryHistoryRecordRequest,
        finishedAt: Date,
        connectedAt: Date?,
        rowsAffected: Int?,
        serverOutput: PluginServerOutput
    ) {
        if entries.isEmpty { connectionOpenedAt = connectedAt }
        let elapsed = max(0, request.timing?.total ?? request.executionTime)
        let start = Self.stamp(finishedAt.addingTimeInterval(-elapsed))
        let end = Self.stamp(finishedAt)
        let scope = [request.databaseName, request.schemaName ?? ""].filter { !$0.isEmpty }.joined(separator: ".")
        let prompt = scope.isEmpty ? ">" : "\(scope)>"
        let statement = Self.bounded(request.query)
        var lines = ["\(start) \(prompt) \(statement)", "\(end) \(Self.outcome(request, elapsed: elapsed, rowsAffected: rowsAffected))"]
        lines += serverOutput.lines.prefix(20).map { "\(end) \(Self.bounded($0, limit: 500))" }
        if serverOutput.isTruncated || serverOutput.lines.count > 20 {
            lines.append("\(end) \(String(localized: "The output was cut short."))")
        }
        entries.append(lines.joined(separator: "\n"))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    private static func outcome(_ request: QueryHistoryRecordRequest, elapsed: TimeInterval, rowsAffected: Int?) -> String {
        guard request.wasSuccessful else {
            let error = bounded(request.errorMessage ?? String(localized: "Query failed."))
            return String(localized: "Error: \(error)")
        }
        let count = max(0, rowsAffected ?? request.rowCount)
        let summary = rowsAffected != nil
            ? (count == 1 ? String(localized: "1 row affected") : String(localized: "\(count) rows affected"))
            : (count == 1 ? String(localized: "1 row retrieved") : String(localized: "\(count) rows retrieved"))
        let duration = QueryDurationFormatter.string(from: elapsed)
        var detail: [String] = []
        if let server = request.timing?.server {
            detail.append(String(localized: "execution: \(QueryDurationFormatter.string(from: server))"))
        } else if let firstRow = request.timing?.firstRow {
            detail.append(String(localized: "first row: \(QueryDurationFormatter.string(from: firstRow))"))
        }
        if let transfer = request.timing?.transfer {
            detail.append(String(localized: "fetching: \(QueryDurationFormatter.string(from: transfer))"))
        }
        let result = String(localized: "\(summary) in \(duration)")
        return detail.isEmpty ? result : "\(result) (\(detail.joined(separator: ", ")))"
    }

    private static func stamp(_ date: Date) -> String {
        let style = Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeZone: .current)
            .year().month().day().time(includingFractionalSeconds: false)
        return "[\(date.formatted(style))]"
    }

    private static func bounded(_ text: String, limit: Int = maximumSQLLength) -> String {
        let prefix = text.prefix(limit)
        return prefix.endIndex == text.endIndex ? text : String(prefix) + "…"
    }
}
