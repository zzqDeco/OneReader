import Foundation
import GRDB

extension LibraryDatabase {
    func saveAdapterPlan(_ plan: AdapterPlan) throws {
        let payload = try JSONEncoder.databaseEncoder.encode(plan)
        try pool.write { db in
            try Self.validateOCRPlanBinding(plan, db: db)
            try db.execute(
                sql: """
                    INSERT INTO adapter_plans
                        (id, source_id, snapshot_id, schema_version, payload_json,
                         confidence, is_user_override, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        payload_json = excluded.payload_json,
                        confidence = excluded.confidence,
                        is_user_override = excluded.is_user_override,
                        created_at = excluded.created_at
                    """,
                arguments: [
                    plan.id,
                    plan.sourceID,
                    plan.snapshotID,
                    plan.schemaVersion,
                    payload,
                    plan.confidence,
                    plan.isUserOverride,
                    plan.createdAt,
                ]
            )
            try db.execute(
                sql: """
                    INSERT INTO active_adapter_plans (snapshot_id, plan_id, updated_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT(snapshot_id) DO UPDATE SET
                        plan_id = excluded.plan_id,
                        updated_at = excluded.updated_at
                    """,
                arguments: [plan.snapshotID, plan.id, Date.now]
            )
        }
    }

    /// Probe results are only a candidate. Activation and index publication must compare
    /// their derived revision with the current OCR layer in the same database transaction.
    static func validateOCRPlanBinding(_ plan: AdapterPlan, db: Database) throws {
        let bindings = Set(plan.evidence.filter { $0.adapterID == OCRAdapter.id && $0.rule == "ocr-revision" }.map(\.detail))
        guard bindings.count <= 1 else { throw LibraryDatabaseError.staleOCRPlan }
        let current = try String.fetchOne(db, sql: "SELECT revision_id FROM ocr_active WHERE snapshot_id = ?", arguments: [plan.snapshotID])
        guard current == bindings.first else { throw LibraryDatabaseError.staleOCRPlan }
        let selectsOCR = plan.primaryAdapterID == OCRAdapter.id || plan.auxiliaryAdapterIDs.contains(OCRAdapter.id)
            || plan.capabilityRoutes.values.contains(OCRAdapter.id)
        guard !selectsOCR || current != nil else { throw LibraryDatabaseError.staleOCRPlan }
    }

    func validateCurrentOCRPlan(_ plan: AdapterPlan) throws {
        try pool.read { try Self.validateOCRPlanBinding(plan, db: $0) }
    }

    private static func storedIndexPlan(snapshotID: String, planID: String, db: Database) throws -> AdapterPlan {
        guard let data = try Data.fetchOne(db, sql: "SELECT payload_json FROM adapter_plans WHERE id = ? AND snapshot_id = ?", arguments: [planID, snapshotID]) else {
            throw CancellationError()
        }
        let plan = try JSONDecoder.databaseDecoder.decode(AdapterPlan.self, from: data)
        try validateOCRPlanBinding(plan, db: db)
        return plan
    }

    func invalidateStaleOCRPlans() throws {
        try pool.write { db in
            let rows = try Row.fetchAll(db, sql: "SELECT p.payload_json FROM adapter_plans p JOIN active_adapter_plans a ON a.plan_id = p.id")
            for row in rows {
                let plan = try JSONDecoder.databaseDecoder.decode(AdapterPlan.self, from: row["payload_json"])
                do { try Self.validateOCRPlanBinding(plan, db: db) }
                catch LibraryDatabaseError.staleOCRPlan {
                    try db.execute(sql: "DELETE FROM active_adapter_plans WHERE snapshot_id = ? AND plan_id = ?", arguments: [plan.snapshotID, plan.id])
                }
            }
        }
    }

    func fetchAdapterPlan(snapshotID: String) throws -> AdapterPlan? {
        try pool.read { db in
            guard let data = try Data.fetchOne(
                db,
                sql: """
                    SELECT adapter_plans.payload_json
                    FROM active_adapter_plans
                    JOIN adapter_plans ON adapter_plans.id = active_adapter_plans.plan_id
                    WHERE active_adapter_plans.snapshot_id = ?
                    """,
                arguments: [snapshotID]
            ) else { return nil }
            let plan = try JSONDecoder.databaseDecoder.decode(AdapterPlan.self, from: data)
            do { try Self.validateOCRPlanBinding(plan, db: db) }
            catch LibraryDatabaseError.staleOCRPlan { return nil }
            return plan
        }
    }

    func adapterPlansRequiringSearchIndex() throws -> [AdapterPlan] {
        try pool.read { db in
            let payloads = try Data.fetchAll(
                db,
                sql: """
                    SELECT adapter_plans.payload_json
                    FROM active_adapter_plans
                    JOIN adapter_plans
                      ON adapter_plans.id = active_adapter_plans.plan_id
                    JOIN sources
                      ON sources.id = adapter_plans.source_id
                     AND sources.latest_snapshot_id = adapter_plans.snapshot_id
                    LEFT JOIN observation_index_runs
                      ON observation_index_runs.snapshot_id = adapter_plans.snapshot_id
                     AND observation_index_runs.plan_id = adapter_plans.id
                    WHERE sources.managed_state != 'removed'
                      AND (
                        observation_index_runs.state IS NULL
                        OR observation_index_runs.state != 'completed'
                      )
                    ORDER BY sources.updated_at DESC, adapter_plans.id
                    """
            )
            return try payloads
                .map { try JSONDecoder.databaseDecoder.decode(AdapterPlan.self, from: $0) }
                .filter { $0.capabilityRoutes[.search] != nil }
        }
    }

    func saveObservation(_ observation: Observation, title: String? = nil) throws {
        let locatorJSON = try JSONEncoder.databaseEncoder.encode(observation.locator)
        try pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO observations
                        (id, source_id, snapshot_id, adapter_id, locator_json,
                         media_type, title, body, content_reference, digest,
                         truncated, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        locator_json = excluded.locator_json,
                        media_type = excluded.media_type,
                        title = excluded.title,
                        body = excluded.body,
                        content_reference = excluded.content_reference,
                        digest = excluded.digest,
                        truncated = excluded.truncated,
                        created_at = excluded.created_at
                    """,
                arguments: [
                    observation.id,
                    observation.sourceID,
                    observation.snapshotID,
                    observation.adapterID,
                    locatorJSON,
                    observation.mediaType,
                    title,
                    observation.content,
                    observation.contentReference,
                    observation.contentDigest,
                    observation.truncated,
                    observation.observedAt,
                ]
            )
        }
    }

    func beginObservationIndex(snapshotID: String, planID: String) throws -> String {
        let generationID = UUID().uuidString.lowercased()
        try pool.write { db in
            _ = try Self.storedIndexPlan(snapshotID: snapshotID, planID: planID, db: db)
            guard try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(
                        SELECT 1
                        FROM active_adapter_plans
                        JOIN adapter_plans ON adapter_plans.id = active_adapter_plans.plan_id
                        WHERE active_adapter_plans.plan_id = ?
                          AND active_adapter_plans.snapshot_id = ?
                    )
                    """,
                arguments: [planID, snapshotID]
            ) ?? false else {
                throw AdapterError.unsupportedContent("索引计划与 Snapshot 不匹配")
            }
            if let previousGeneration = try String.fetchOne(
                db,
                sql: """
                    SELECT generation_id FROM observation_index_runs
                    WHERE snapshot_id = ? AND plan_id = ?
                    """,
                arguments: [snapshotID, planID]
            ) {
                try db.execute(
                    sql: "DELETE FROM observation_index_staging WHERE generation_id = ?",
                    arguments: [previousGeneration]
                )
            }
            try db.execute(
                sql: """
                    INSERT INTO observation_index_runs
                        (snapshot_id, plan_id, generation_id, state,
                         observation_count, started_at, completed_at, error_category)
                    VALUES (?, ?, ?, 'running', 0, ?, NULL, NULL)
                    ON CONFLICT(snapshot_id, plan_id) DO UPDATE SET
                        generation_id = excluded.generation_id,
                        state = 'running',
                        observation_count = 0,
                        started_at = excluded.started_at,
                        completed_at = NULL,
                        error_category = NULL
                    """,
                arguments: [snapshotID, planID, generationID, Date.now]
            )
        }
        return generationID
    }

    func stageObservation(
        _ observation: Observation,
        title: String?,
        generationID: String
    ) throws {
        let locatorJSON = try JSONEncoder.databaseEncoder.encode(observation.locator)
        try pool.write { db in
            guard let planID = try String.fetchOne(
                db,
                sql: "SELECT plan_id FROM observation_index_runs WHERE snapshot_id = ? AND generation_id = ? AND state = 'running'",
                arguments: [observation.snapshotID, generationID]
            ) else { throw CancellationError() }
            let plan = try Self.storedIndexPlan(snapshotID: observation.snapshotID, planID: planID, db: db)
            guard plan.sourceID == observation.sourceID else { throw CancellationError() }
            if observation.adapterID == OCRAdapter.id {
                guard observation.locator.payload["ocrRevisionID"] == plan.evidence.first(where: { $0.adapterID == OCRAdapter.id && $0.rule == "ocr-revision" })?.detail else {
                    throw LibraryDatabaseError.staleOCRPlan
                }
            }
            guard try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM observation_index_runs
                        WHERE snapshot_id = ? AND generation_id = ? AND state = 'running'
                    )
                    """,
                arguments: [observation.snapshotID, generationID]
            ) ?? false else {
                throw CancellationError()
            }
            try db.execute(
                sql: """
                    INSERT INTO observation_index_staging
                        (generation_id, observation_id, source_id, snapshot_id, adapter_id,
                         locator_json, media_type, title, body, content_reference,
                         digest, truncated, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(generation_id, observation_id) DO UPDATE SET
                        locator_json = excluded.locator_json,
                        media_type = excluded.media_type,
                        title = excluded.title,
                        body = excluded.body,
                        content_reference = excluded.content_reference,
                        digest = excluded.digest,
                        truncated = excluded.truncated,
                        created_at = excluded.created_at
                    """,
                arguments: [
                    generationID,
                    observation.id,
                    observation.sourceID,
                    observation.snapshotID,
                    observation.adapterID,
                    locatorJSON,
                    observation.mediaType,
                    title,
                    observation.content,
                    observation.contentReference,
                    observation.contentDigest,
                    observation.truncated,
                    observation.observedAt,
                ]
            )
        }
    }

    func completeObservationIndex(
        snapshotID: String,
        planID: String,
        generationID: String
    ) throws {
        try pool.write { db in
            _ = try Self.storedIndexPlan(snapshotID: snapshotID, planID: planID, db: db)
            guard try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(
                        SELECT 1
                        FROM observation_index_runs
                        JOIN active_adapter_plans
                          ON active_adapter_plans.snapshot_id = observation_index_runs.snapshot_id
                         AND active_adapter_plans.plan_id = observation_index_runs.plan_id
                        WHERE observation_index_runs.snapshot_id = ?
                          AND observation_index_runs.plan_id = ?
                          AND observation_index_runs.generation_id = ?
                          AND observation_index_runs.state = 'running'
                    )
                    """,
                arguments: [snapshotID, planID, generationID]
            ) ?? false else { throw CancellationError() }
            try db.execute(
                sql: "DELETE FROM search_document_fts WHERE plan_id = ?",
                arguments: [planID]
            )
            try db.execute(
                sql: "DELETE FROM search_documents WHERE plan_id = ?",
                arguments: [planID]
            )
            try db.execute(
                sql: """
                    INSERT INTO search_documents
                        (document_key, plan_id, observation_id, source_id,
                         snapshot_id, adapter_id, locator_json,
                         media_type, title, body, content_reference, digest,
                         truncated, created_at)
                    SELECT ? || ':' || observation_id, ?, observation_id, source_id,
                           snapshot_id, adapter_id, locator_json,
                           media_type, title, body, content_reference, digest,
                           truncated, created_at
                    FROM observation_index_staging
                    WHERE generation_id = ? AND snapshot_id = ?
                    ORDER BY observation_id
                    """,
                arguments: [planID, planID, generationID, snapshotID]
            )
            try db.execute(
                sql: """
                    INSERT INTO search_document_fts
                        (document_key, plan_id, source_id, snapshot_id, title, body)
                    SELECT document_key, plan_id, source_id, snapshot_id,
                           COALESCE(title, ''), COALESCE(body, '')
                    FROM search_documents
                    WHERE plan_id = ?
                    ORDER BY created_at, document_key
                    """,
                arguments: [planID]
            )
            let count = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM search_documents WHERE plan_id = ?",
                arguments: [planID]
            ) ?? 0
            try db.execute(
                sql: """
                    UPDATE observation_index_runs
                    SET state = 'completed', observation_count = ?,
                        completed_at = ?, error_category = NULL
                    WHERE snapshot_id = ? AND plan_id = ?
                      AND generation_id = ? AND state = 'running'
                    """,
                arguments: [count, Date.now, snapshotID, planID, generationID]
            )
            guard db.changesCount == 1 else { throw CancellationError() }
            try db.execute(
                sql: "DELETE FROM observation_index_staging WHERE generation_id = ?",
                arguments: [generationID]
            )
        }
    }

    func failObservationIndex(
        snapshotID: String,
        planID: String,
        generationID: String,
        category: String
    ) throws {
        try pool.write { db in
            try db.execute(
                sql: """
                    UPDATE observation_index_runs
                    SET state = 'failed', completed_at = ?, error_category = ?
                    WHERE snapshot_id = ? AND plan_id = ?
                      AND generation_id = ? AND state = 'running'
                    """,
                arguments: [Date.now, category, snapshotID, planID, generationID]
            )
            try db.execute(
                sql: "DELETE FROM observation_index_staging WHERE generation_id = ?",
                arguments: [generationID]
            )
        }
    }

    func isObservationIndexComplete(snapshotID: String, planID: String) throws -> Bool {
        try pool.read { db in
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(
                        SELECT 1
                        FROM observation_index_runs
                        JOIN active_adapter_plans
                          ON active_adapter_plans.snapshot_id = observation_index_runs.snapshot_id
                         AND active_adapter_plans.plan_id = observation_index_runs.plan_id
                        WHERE observation_index_runs.snapshot_id = ?
                          AND observation_index_runs.plan_id = ?
                          AND observation_index_runs.state = 'completed'
                    )
                    """,
                arguments: [snapshotID, planID]
            ) ?? false
        }
    }

    func recoverInterruptedObservationIndexes() throws {
        try pool.write { db in
            try db.execute(
                sql: """
                    UPDATE observation_index_runs
                    SET state = 'failed', completed_at = ?, error_category = 'interrupted'
                    WHERE state = 'running'
                    """,
                arguments: [Date.now]
            )
            try db.execute(sql: "DELETE FROM observation_index_staging")
        }
    }

    func searchObservations(
        query: String,
        snapshotID: String? = nil,
        planID: String? = nil,
        limit: Int = 20
    ) throws -> [ContentSearchHit] {
        let terms = query.split(whereSeparator: \.isWhitespace).map { term in
            "\"\(term.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        guard !terms.isEmpty else { return [] }
        let matchQuery = terms.joined(separator: " AND ")
        let resultLimit = min(max(1, limit), 20)
        return try pool.read { db in
            var sql = """
                SELECT search_documents.locator_json,
                       search_documents.source_id,
                       search_documents.snapshot_id,
                       search_documents.adapter_id,
                       COALESCE(search_documents.title, '') AS title,
                       COALESCE(search_documents.body, '') AS body,
                       snippet(search_document_fts, 5, char(30), char(31), ' … ', 24) AS context,
                       bm25(search_document_fts) AS score
                FROM search_document_fts
                JOIN search_documents
                  ON search_documents.document_key = search_document_fts.document_key
                 AND search_documents.plan_id = search_document_fts.plan_id
                JOIN active_adapter_plans
                  ON active_adapter_plans.snapshot_id = search_documents.snapshot_id
                 AND active_adapter_plans.plan_id = search_documents.plan_id
                JOIN observation_index_runs
                  ON observation_index_runs.snapshot_id = search_documents.snapshot_id
                 AND observation_index_runs.plan_id = search_documents.plan_id
                 AND observation_index_runs.state = 'completed'
                JOIN sources
                  ON sources.id = search_documents.source_id
                 AND sources.latest_snapshot_id = search_documents.snapshot_id
                WHERE search_document_fts MATCH ?
                  AND sources.managed_state != 'removed'
                """
            var arguments: StatementArguments = [matchQuery]
            if let snapshotID {
                sql += " AND search_documents.snapshot_id = ?"
                arguments += [snapshotID]
            }
            if let planID {
                sql += " AND search_documents.plan_id = ?"
                arguments += [planID]
            }
            sql += " ORDER BY score, search_documents.document_key"
            let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
            var hits: [ContentSearchHit] = []
            var seen: Set<String> = []
            while hits.count < resultLimit, let row = try rows.next() {
                try Task.checkCancellation()
                let locatorData: Data = row["locator_json"]
                let rootLocator = try JSONDecoder.databaseDecoder.decode(
                    Locator.self,
                    from: locatorData
                )
                let sourceID: String = row["source_id"]
                let rowSnapshotID: String = row["snapshot_id"]
                let adapterID: String = row["adapter_id"]
                let title: String = row["title"]
                let body: String = row["body"]
                let indexedContext: String = row["context"]
                let score: Double = row["score"]
                let anchored = Self.searchAnchor(
                    rootLocator: rootLocator,
                    body: body,
                    query: query
                )
                let locator = anchored?.locator ?? rootLocator
                let context = anchored?.context ?? indexedContext
                guard seen.insert(Self.searchHitKey(locator)).inserted else { continue }
                hits.append(ContentSearchHit(
                    id: "fts:\(locator.stableID):\(anchored?.utf16Offset ?? -1)",
                    sourceID: sourceID,
                    snapshotID: rowSnapshotID,
                    adapterID: adapterID,
                    locator: locator,
                    title: title,
                    context: context,
                    rank: -score
                ))
            }
            if !hits.isEmpty { return hits }

            var fallbackSQL = """
                SELECT search_documents.locator_json,
                       search_documents.source_id,
                       search_documents.snapshot_id,
                       search_documents.adapter_id,
                       COALESCE(search_documents.title, '') AS title,
                       COALESCE(search_documents.body, '') AS body
                FROM search_documents
                JOIN active_adapter_plans
                  ON active_adapter_plans.snapshot_id = search_documents.snapshot_id
                 AND active_adapter_plans.plan_id = search_documents.plan_id
                JOIN observation_index_runs
                  ON observation_index_runs.snapshot_id = search_documents.snapshot_id
                 AND observation_index_runs.plan_id = search_documents.plan_id
                 AND observation_index_runs.state = 'completed'
                JOIN sources
                  ON sources.id = search_documents.source_id
                 AND sources.latest_snapshot_id = search_documents.snapshot_id
                WHERE sources.managed_state != 'removed'
                  AND (
                    instr(lower(COALESCE(search_documents.title, '')), lower(?)) > 0
                    OR instr(lower(COALESCE(search_documents.body, '')), lower(?)) > 0
                  )
                """
            var fallbackArguments: StatementArguments = [query, query]
            if let snapshotID {
                fallbackSQL += " AND search_documents.snapshot_id = ?"
                fallbackArguments += [snapshotID]
            }
            if let planID {
                fallbackSQL += " AND search_documents.plan_id = ?"
                fallbackArguments += [planID]
            }
            fallbackSQL += " ORDER BY search_documents.created_at DESC, search_documents.document_key"
            let fallbackRows = try Row.fetchCursor(
                db,
                sql: fallbackSQL,
                arguments: fallbackArguments
            )
            while hits.count < resultLimit, let row = try fallbackRows.next() {
                try Task.checkCancellation()
                let locatorData: Data = row["locator_json"]
                let rootLocator = try JSONDecoder.databaseDecoder.decode(
                    Locator.self,
                    from: locatorData
                )
                let sourceID: String = row["source_id"]
                let rowSnapshotID: String = row["snapshot_id"]
                let adapterID: String = row["adapter_id"]
                let title: String = row["title"]
                let body: String = row["body"]
                let anchored = Self.searchAnchor(
                    rootLocator: rootLocator,
                    body: body,
                    query: query
                )
                let locator = anchored?.locator ?? rootLocator
                let context = anchored?.context ?? title
                guard seen.insert(Self.searchHitKey(locator)).inserted else { continue }
                hits.append(ContentSearchHit(
                    id: "substring:\(locator.stableID):\(anchored?.utf16Offset ?? -1)",
                    sourceID: sourceID,
                    snapshotID: rowSnapshotID,
                    adapterID: adapterID,
                    locator: locator,
                    title: title,
                    context: context,
                    rank: 0.5 / Double(hits.count + 1)
                ))
            }
            return hits
        }
    }

    private static func searchHitKey(_ locator: Locator) -> String {
        Locator(
            sourceID: locator.sourceID,
            snapshotID: locator.snapshotID,
            adapterID: locator.adapterID,
            schemaVersion: locator.schemaVersion,
            payload: locator.payload,
            structuralPath: locator.structuralPath,
            textQuote: locator.textQuote.map {
                TextQuote(prefix: nil, exact: $0.exact, suffix: nil)
            },
            fingerprint: locator.fingerprint
        ).stableID
    }

    private static func searchAnchor(
        rootLocator: Locator,
        body: String,
        query: String
    ) -> (locator: Locator, context: String, utf16Offset: Int)? {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, !body.isEmpty else { return nil }
        let candidates = [normalized] + normalized
            .split(whereSeparator: \Character.isWhitespace)
            .map(String.init)
            .filter { $0 != normalized }
        guard let match = candidates.lazy.compactMap({ candidate in
            body.range(
                of: candidate,
                options: [.caseInsensitive, .diacriticInsensitive]
            )
        }).first else { return nil }
        let composed = (body as NSString).rangeOfComposedCharacterSequences(
            for: NSRange(match, in: body)
        )
        guard let range = Range(composed, in: body) else { return nil }

        let exact = String(body[range])
        let prefixStart = body.index(
            range.lowerBound,
            offsetBy: -48,
            limitedBy: body.startIndex
        ) ?? body.startIndex
        let suffixEnd = body.index(
            range.upperBound,
            offsetBy: 48,
            limitedBy: body.endIndex
        ) ?? body.endIndex
        let prefix = String(body[prefixStart..<range.lowerBound])
        let suffix = String(body[range.upperBound..<suffixEnd])
        let utf16Range = NSRange(range, in: body)
        let baseUTF16 = max(0, Int(rootLocator.payload["startUTF16"] ?? "") ?? 0)
        let baseLine = max(1, rootLocator.lineRange?.lowerBound ?? 1)
        let startLine = baseLine + TextAdapterCore.lineBreakCount(body[..<range.lowerBound])
        let endLine = startLine + TextAdapterCore.lineBreakCount(body[range])
        var payload = rootLocator.payload
        payload["startUTF16"] = String(baseUTF16 + utf16Range.location)
        payload["endUTF16"] = String(baseUTF16 + NSMaxRange(utf16Range))
        payload["startLine"] = String(startLine)
        payload["endLine"] = String(endLine)
        let locator = Locator(
            sourceID: rootLocator.sourceID,
            snapshotID: rootLocator.snapshotID,
            adapterID: rootLocator.adapterID,
            schemaVersion: rootLocator.schemaVersion,
            payload: payload,
            structuralPath: rootLocator.structuralPath,
            textQuote: TextQuote(
                prefix: prefix.isEmpty ? nil : prefix,
                exact: exact,
                suffix: suffix.isEmpty ? nil : suffix
            ),
            fingerprint: AdapterUtilities.sha256(exact)
        )
        let excerptLower = body.index(
            range.lowerBound,
            offsetBy: -90,
            limitedBy: body.startIndex
        ) ?? body.startIndex
        let excerptUpper = body.index(
            range.upperBound,
            offsetBy: 90,
            limitedBy: body.endIndex
        ) ?? body.endIndex
        let leading = String(body[excerptLower..<range.lowerBound])
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{001E}", with: "")
            .replacingOccurrences(of: "\u{001F}", with: "")
        let matched = String(body[range])
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{001E}", with: "")
            .replacingOccurrences(of: "\u{001F}", with: "")
        let trailing = String(body[range.upperBound..<excerptUpper])
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{001E}", with: "")
            .replacingOccurrences(of: "\u{001F}", with: "")
        let highlightedContext = "\(leading)\u{001E}\(matched)\u{001F}\(trailing)"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            locator,
            highlightedContext,
            baseUTF16 + utf16Range.location
        )
    }

    func rebuildObservationIndex() throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM search_document_fts")
            try db.execute(sql: """
                INSERT INTO search_document_fts
                    (document_key, plan_id, source_id, snapshot_id, title, body)
                SELECT document_key, plan_id, source_id, snapshot_id,
                       COALESCE(title, ''), COALESCE(body, '')
                FROM search_documents
                ORDER BY created_at, document_key
                """)
        }
    }

    func searchDocumentCount(
        planID: String? = nil,
        adapterID: String? = nil
    ) throws -> Int {
        try pool.read { db in
            var sql = "SELECT COUNT(*) FROM search_documents WHERE 1 = 1"
            var arguments = StatementArguments()
            if let planID {
                sql += " AND plan_id = ?"
                arguments += [planID]
            }
            if let adapterID {
                sql += " AND adapter_id = ?"
                arguments += [adapterID]
            }
            return try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0
        }
    }

    func observationCount(sourceID: String? = nil) throws -> Int {
        try pool.read { db in
            if let sourceID {
                return try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM observations WHERE source_id = ?",
                    arguments: [sourceID]
                ) ?? 0
            }
            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM observations") ?? 0
        }
    }

    func observationCount(snapshotID: String) throws -> Int {
        try pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM observations WHERE snapshot_id = ?",
                arguments: [snapshotID]
            ) ?? 0
        }
    }
}
