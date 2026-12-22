import Foundation

struct PerformanceDiagnosticsRetentionPolicy: Equatable, Sendable {
    static let retentionDaysBounds = 1...30
    static let maxLogSizeMBBounds = 1...100
    static let bytesPerMiB = 1_024 * 1_024

    static let defaultPolicy = PerformanceDiagnosticsRetentionPolicy(
        retentionDays: 3,
        maxLogSizeMB: 5
    )

    let retentionDays: Int
    let maxBytes: Int

    init(retentionDays: Int, maxBytes: Int) {
        self.retentionDays = Self.normalizedRetentionDays(retentionDays)
        self.maxBytes = max(1, maxBytes)
    }

    init(retentionDays: Int, maxLogSizeMB: Int) {
        self.init(
            retentionDays: retentionDays,
            maxBytes: Self.normalizedMaxLogSizeMB(maxLogSizeMB) * Self.bytesPerMiB
        )
    }

    static func normalizedRetentionDays(_ value: Int) -> Int {
        min(max(value, retentionDaysBounds.lowerBound), retentionDaysBounds.upperBound)
    }

    static func normalizedMaxLogSizeMB(_ value: Int) -> Int {
        min(max(value, maxLogSizeMBBounds.lowerBound), maxLogSizeMBBounds.upperBound)
    }
}

struct PerformanceDiagnosticsStore {
    let databaseURL: URL
    private let fileManager: FileManager
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(databaseURL: URL, fileManager: FileManager = .default) throws {
        self.databaseURL = databaseURL
        self.fileManager = fileManager
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        try initialize()
    }

    init(fileManager: FileManager = .default) throws {
        try self.init(
            databaseURL: ClipEaseStoragePaths.diagnosticsStoreURL(fileManager: fileManager),
            fileManager: fileManager
        )
    }

    func append(_ event: PerformanceDiagnosticEvent) throws {
        try append([event])
    }

    func append(_ events: [PerformanceDiagnosticEvent]) throws {
        guard !events.isEmpty else {
            return
        }
        let database = try SQLiteDatabase(url: databaseURL)
        defer { database.close() }
        try database.execute("BEGIN IMMEDIATE")
        do {
            for event in events {
                let payload = try encoder.encode(event)
                let payloadText = String(data: payload, encoding: .utf8) ?? "{}"
                try database.execute(
                    """
                    INSERT INTO performance_events (
                        id, timestamp, name, category, duration_ms, item_count, result_count,
                        payload, payload_bytes
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    values: [
                        .text(event.id.uuidString),
                        .double(event.timestamp.timeIntervalSince1970),
                        .text(event.name),
                        .text(event.category),
                        .double(event.durationMS),
                        .optionalInt(event.itemCount),
                        .optionalInt(event.resultCount),
                        .text(payloadText),
                        .int(payload.count)
                    ]
                )
            }
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    func recentEvents(limit: Int) throws -> [PerformanceDiagnosticEvent] {
        let database = try SQLiteDatabase(url: databaseURL)
        defer { database.close() }
        let rows = try database.query(
            """
            SELECT payload
            FROM performance_events
            ORDER BY timestamp DESC, rowid DESC
            LIMIT ?
            """,
            values: [.int(max(0, limit))]
        )

        return rows.compactMap { row in
            guard let data = row.requiredText("payload").data(using: .utf8) else {
                return nil
            }
            return try? decoder.decode(PerformanceDiagnosticEvent.self, from: data)
        }
    }

    func cleanup(policy: PerformanceDiagnosticsRetentionPolicy, now: Date = Date()) throws {
        let database = try SQLiteDatabase(url: databaseURL)
        defer { database.close() }

        let cutoff = now.addingTimeInterval(-TimeInterval(policy.retentionDays) * 24 * 60 * 60)
        try database.execute(
            "DELETE FROM performance_events WHERE timestamp < ?",
            values: [.double(cutoff.timeIntervalSince1970)]
        )
        var didDeleteRows = try database.queryInt("SELECT changes()") > 0

        let rows = try database.query(
            """
            SELECT id, payload_bytes
            FROM performance_events
            ORDER BY timestamp ASC, rowid ASC
            """
        )
        var remainingBytes = rows.reduce(0) { $0 + $1.requiredInt("payload_bytes") }
        var idsToDelete: [String] = []
        var deleteCursor = 0
        while deleteCursor < rows.count, remainingBytes > policy.maxBytes {
            idsToDelete.append(rows[deleteCursor].requiredText("id"))
            remainingBytes -= rows[deleteCursor].requiredInt("payload_bytes")
            deleteCursor += 1
        }
        if !idsToDelete.isEmpty {
            try deleteEvents(withIDs: idsToDelete, in: database)
            didDeleteRows = true
        }

        if policy.maxBytes >= PerformanceDiagnosticsRetentionPolicy.bytesPerMiB,
           physicalFootprintBytes > policy.maxBytes {
            let excessBytes = physicalFootprintBytes - policy.maxBytes
            var physicalIDsToDelete: [String] = []
            var reclaimedPayloadBytes = 0
            while deleteCursor < rows.count, reclaimedPayloadBytes < excessBytes {
                physicalIDsToDelete.append(rows[deleteCursor].requiredText("id"))
                reclaimedPayloadBytes += rows[deleteCursor].requiredInt("payload_bytes")
                deleteCursor += 1
            }
            if physicalIDsToDelete.isEmpty, deleteCursor < rows.count {
                let fallbackCount = min(32, rows.count - deleteCursor)
                for index in deleteCursor..<(deleteCursor + fallbackCount) {
                    physicalIDsToDelete.append(rows[index].requiredText("id"))
                }
                deleteCursor += fallbackCount
            }
            if !physicalIDsToDelete.isEmpty {
                try deleteEvents(withIDs: physicalIDsToDelete, in: database)
                didDeleteRows = true
            }
        }

        guard didDeleteRows else {
            return
        }
        try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        try database.execute("VACUUM")
        try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")

        // In rare cases SQLite page/WAL overhead can keep the file just over maxBytes
        // after one pass; trim one extra batch and vacuum at most once more.
        if policy.maxBytes >= PerformanceDiagnosticsRetentionPolicy.bytesPerMiB,
           physicalFootprintBytes > policy.maxBytes,
           deleteCursor < rows.count {
            let excessBytes = physicalFootprintBytes - policy.maxBytes
            var extraIDs: [String] = []
            var extraBytes = 0
            while deleteCursor < rows.count, extraBytes < excessBytes {
                extraIDs.append(rows[deleteCursor].requiredText("id"))
                extraBytes += rows[deleteCursor].requiredInt("payload_bytes")
                deleteCursor += 1
            }
            if !extraIDs.isEmpty {
                try deleteEvents(withIDs: extraIDs, in: database)
                try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
                try database.execute("VACUUM")
                try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            }
        }
    }

    private func deleteEvents(withIDs ids: [String], in database: SQLiteDatabase) throws {
        let batchSize = 400
        var offset = 0
        while offset < ids.count {
            let end = min(offset + batchSize, ids.count)
            let batch = ids[offset..<end]
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            try database.execute(
                "DELETE FROM performance_events WHERE id IN (\(placeholders))",
                values: batch.map { .text($0) }
            )
            offset = end
        }
    }

    var fileSize: UInt64 {
        guard let attributes = try? fileManager.attributesOfItem(atPath: databaseURL.path),
              let size = attributes[.size] as? NSNumber else {
            return 0
        }
        return size.uint64Value
    }

    var physicalFootprintBytes: Int {
        [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm")
        ].reduce(0) { total, url in
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            let size = attributes?[.size] as? NSNumber
            return total + (size?.intValue ?? 0)
        }
    }

    private func initialize() throws {
        try fileManager.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let database = try SQLiteDatabase(url: databaseURL)
        defer { database.close() }
        try database.execute("PRAGMA journal_mode = WAL")
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS performance_events (
                id TEXT PRIMARY KEY,
                timestamp REAL NOT NULL,
                name TEXT NOT NULL,
                category TEXT NOT NULL,
                duration_ms REAL NOT NULL,
                item_count INTEGER,
                result_count INTEGER,
                payload TEXT NOT NULL,
                payload_bytes INTEGER NOT NULL
            )
            """
        )
        try database.execute(
            """
            CREATE INDEX IF NOT EXISTS idx_performance_events_timestamp
            ON performance_events(timestamp)
            """
        )
    }
}
