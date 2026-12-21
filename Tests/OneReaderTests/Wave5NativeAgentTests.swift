import Foundation
import GRDB
import Network
import XCTest
@testable import OneReader

final class Wave5NativeAgentTests: XCTestCase {
    func testOpenAIResponsesClientExecutesToolLoopAndStreamsSplitUTF8SSE() async throws {
        let server = try MockProviderHTTPServer { request in
            if request.path.hasSuffix("/responses"),
               let body = request.bodyJSON {
                let isStream = (body["stream"] as? Bool) == true
                if isStream {
                    let sse = [
                        "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}\n\n",
                        "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"世界\"}\n\n",
                        "data: [DONE]\n\n",
                    ].joined()
                    return MockHTTPResponse(
                        statusCode: 200,
                        contentType: "text/event-stream",
                        body: Data(sse.utf8),
                        chunkSize: 5
                    )
                }
                let input = body["input"] as? [[String: Any]] ?? []
                let hasToolOutput = input.contains { ($0["type"] as? String) == "function_call_output" }
                if !hasToolOutput {
                    let payload = """
                    {"id":"resp_1","output":[{"type":"function_call","call_id":"call_42","name":"echoTool","arguments":"{\\"value\\":\\"evidence\\"}"}]}
                    """
                    return MockHTTPResponse(
                        statusCode: 200,
                        contentType: "application/json",
                        body: Data(payload.utf8)
                    )
                }
                let payload = """
                {"id":"resp_2","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\\"result\\":\\"echo:evidence\\"}"}]}]}
                """
                return MockHTTPResponse(
                    statusCode: 200,
                    contentType: "application/json",
                    body: Data(payload.utf8)
                )
            }
            return MockHTTPResponse(statusCode: 404, contentType: "text/plain", body: Data("not found".utf8))
        }
        defer { server.stop() }

        let baseURL = server.baseURL.appendingPathComponent("v1")
        let lease = try ProviderEndpointTransport.makeLease(endpoint: baseURL)
        defer { lease.invalidate() }
        let client = OpenAIResponsesClient(
            baseURL: baseURL,
            apiKey: "sk-test-openai",
            modelID: "gpt-test",
            session: try lease.makeScopedSession(timeout: 10)
        )

        let tool = EchoAgentTool()
        let initial = Transcript(entries: [
            .instructions(Transcript.Instructions(
                segments: [.text(.init(content: "Follow host instructions."))],
                toolDefinitions: [Transcript.ToolDefinition(tool: tool)]
            )),
        ])
        let output = try await NativeToolLoop.runStructured(
            model: client,
            tools: [tool],
            initialTranscript: initial,
            prompt: "Use echoTool.",
            responseSchema: EchoResultEnvelope.schema,
            outputType: EchoResultEnvelope.self,
            options: GenerationOptions(maximumResponseTokens: 128)
        )
        XCTAssertEqual(output.result, "echo:evidence")

        let streamed = try await NativeToolLoop.streamText(
            model: client,
            instructions: "Say hello",
            prompt: "hi",
            options: GenerationOptions(maximumResponseTokens: 32)
        )
        XCTAssertEqual(streamed, "你好世界")

        let captured = server.capturedRequests
        XCTAssertEqual(captured.count, 3)
        XCTAssertEqual(captured[0].headers["authorization"], "Bearer sk-test-openai")
        XCTAssertNil(captured[0].headers["x-onereader-provider-scope-token"])
    }

    func testOpenAIResponsesClientRedactsHTTPErrorBodies() async throws {
        let server = try MockProviderHTTPServer { _ in
            MockHTTPResponse(
                statusCode: 401,
                contentType: "application/json",
                body: Data("{\"error\":\"invalid key sk-top-secret /Users/private\"}".utf8)
            )
        }
        defer { server.stop() }

        let baseURL = server.baseURL.appendingPathComponent("v1")
        let lease = try ProviderEndpointTransport.makeLease(endpoint: baseURL)
        defer { lease.invalidate() }
        let client = OpenAIResponsesClient(
            baseURL: baseURL,
            apiKey: "sk-top-secret",
            modelID: "gpt-test",
            session: try lease.makeScopedSession(timeout: 10)
        )
        let transcript = Transcript(entries: [
            .prompt(Transcript.Prompt(segments: [.text(.init(content: "hi"))])),
        ])

        do {
            _ = try await client.generate(transcript: transcript, options: nil)
            XCTFail("Expected HTTP 401 failure")
        } catch {
            XCTAssertEqual(error as? ReadingAgentError, .providerUnavailable("http-401"))
            XCTAssertFalse(error.localizedDescription.contains("sk-top-secret"))
            XCTAssertFalse(error.localizedDescription.contains("/Users/private"))
        }
    }

    func testAnthropicMessagesClientCoalescesToolResultsAndStreamsTrueDeltas() async throws {
        let server = try MockProviderHTTPServer { request in
            guard request.path.hasSuffix("/v1/messages"),
                  let body = request.bodyJSON else {
                return MockHTTPResponse(statusCode: 404, contentType: "text/plain", body: Data())
            }
            if (body["stream"] as? Bool) == true {
                let sse = [
                    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"e\"}}\n\n",
                    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"\\u0301\"}}\n\n",
                    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"👩\"}}\n\n",
                    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"\\u200D\"}}\n\n",
                    "event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"💻\"}}\n\n",
                    "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
                ].joined()
                return MockHTTPResponse(
                    statusCode: 200,
                    contentType: "text/event-stream",
                    body: Data(sse.utf8),
                    chunkSize: 7
                )
            }
            let messages = body["messages"] as? [[String: Any]] ?? []
            if messages.count == 1 {
                let payload = """
                {"id":"msg_1","type":"message","role":"assistant","content":[
                  {"type":"tool_use","id":"tu_1","name":"echoTool","input":{"value":"a"}},
                  {"type":"tool_use","id":"tu_2","name":"echoTool","input":{"value":"b"}}
                ]}
                """
                return MockHTTPResponse(
                    statusCode: 200,
                    contentType: "application/json",
                    body: Data(payload.utf8)
                )
            }
            let payload = """
            {"id":"msg_2","type":"message","role":"assistant","content":[
              {"type":"text","text":"{\\"result\\":\\"a+b\\"}"}
            ]}
            """
            return MockHTTPResponse(
                statusCode: 200,
                contentType: "application/json",
                body: Data(payload.utf8)
            )
        }
        defer { server.stop() }

        let lease = try ProviderEndpointTransport.makeLease(endpoint: server.baseURL)
        defer { lease.invalidate() }
        let client = AnthropicMessagesClient(
            baseURL: server.baseURL,
            apiKey: "ant-test-secret",
            modelID: "claude-test",
            session: try lease.makeScopedSession(timeout: 10)
        )

        let tool = EchoAgentTool()
        let initial = Transcript(entries: [
            .instructions(Transcript.Instructions(
                segments: [.text(.init(content: "Host policy."))],
                toolDefinitions: [Transcript.ToolDefinition(tool: tool)]
            )),
        ])
        let output = try await NativeToolLoop.runStructured(
            model: client,
            tools: [tool],
            initialTranscript: initial,
            prompt: "Call echo twice.",
            responseSchema: EchoResultEnvelope.schema,
            outputType: EchoResultEnvelope.self,
            options: GenerationOptions(maximumResponseTokens: 128)
        )
        XCTAssertEqual(output.result, "a+b")

        let captured = server.capturedRequests
        XCTAssertEqual(captured.count, 2)
        XCTAssertEqual(captured[0].headers["x-api-key"], "ant-test-secret")
        XCTAssertEqual(captured[0].headers["anthropic-version"], "2023-06-01")
        // Second request must coalesce both tool_result blocks into a single user turn.
        let secondMessages = try XCTUnwrap(captured[1].bodyJSON?["messages"] as? [[String: Any]])
        XCTAssertEqual(secondMessages.map { $0["role"] as? String }, ["user", "assistant", "user"])
        let finalUserBlocks = try XCTUnwrap(secondMessages[2]["content"] as? [[String: Any]])
        XCTAssertEqual(finalUserBlocks.count, 2)
        XCTAssertEqual(finalUserBlocks.map { $0["type"] as? String }, ["tool_result", "tool_result"])

        let streamed = try await NativeToolLoop.streamText(
            model: client,
            instructions: "Emit emoji",
            prompt: "go",
            options: GenerationOptions(maximumResponseTokens: 32)
        )
        let expected = "e\u{301}👩\u{200D}💻"
        XCTAssertEqual(Array((streamed ?? "").utf8), Array(expected.utf8))
    }

    func testLegacyOllamaSQLiteRowsAreSafelySkippedWhileCorruptKindsStillThrow() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-LegacyOllama-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try LibraryDatabase(rootURL: root)
        let space = ReadingSpace(
            id: "space-legacy",
            title: "Legacy Space"
        )
        try database.pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO reading_spaces
                        (id, title, is_favorite, created_at, updated_at, last_opened_at, organization_state)
                    VALUES (?, ?, 0, ?, ?, NULL, 'reading')
                    """,
                arguments: [space.id, space.title, space.createdAt, space.updatedAt]
            )
            try db.execute(
                sql: """
                    INSERT INTO provider_profiles
                        (id, display_name, provider_kind, endpoint, model_id,
                         keychain_reference, is_default, created_at, updated_at,
                         context_window, timeout_seconds, capabilities_json)
                    VALUES ('legacy-ollama', 'Old Ollama', 'ollama', 'http://127.0.0.1:11434',
                            'llama3', NULL, 1, ?, ?, 32768, 120, X'5B5D')
                    """,
                arguments: [Date.now, Date.now]
            )
            try db.execute(
                sql: """
                    INSERT INTO space_provider_overrides (space_id, provider_profile_id, updated_at)
                    VALUES (?, 'legacy-ollama', ?)
                    """,
                arguments: [space.id, Date.now]
            )
        }

        XCTAssertTrue(try database.fetchProviderProfiles().isEmpty)
        XCTAssertNil(try database.providerProfile(forSpaceID: space.id))
        XCTAssertFalse(try database.hasAcknowledgedRemoteDisclosure(
            spaceID: space.id,
            profileID: "legacy-ollama"
        ))
        XCTAssertFalse(try database.recordProviderConnectionTest(ProviderConnectionTest(
            profileID: "legacy-ollama",
            providerRevisionIdentity: "any",
            succeeded: true,
            capabilities: [.connection],
            durationMilliseconds: 10,
            category: "ok",
            testedAt: .now
        )))

        // Adding a supported fallback profile resolves cleanly despite the legacy override.
        let apple = ProviderProfile(
            id: "apple-fallback",
            displayName: "Apple On-device",
            kind: .appleOnDevice,
            endpoint: nil,
            modelID: "apple-default",
            isDefault: false
        )
        try database.saveProviderProfile(apple)
        XCTAssertEqual(try database.fetchProviderProfiles().map(\.id), ["apple-fallback"])
        XCTAssertEqual(try database.providerProfile(forSpaceID: space.id)?.id, "apple-fallback")

        // Unknown corrupt provider kinds must still fail closed.
        try database.pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO provider_profiles
                        (id, display_name, provider_kind, endpoint, model_id,
                         keychain_reference, is_default, created_at, updated_at,
                         context_window, timeout_seconds, capabilities_json)
                    VALUES ('corrupt-row', 'Corrupt', 'unknown-provider-xyz', NULL,
                            'm', NULL, 0, ?, ?, 32768, 120, X'5B5D')
                    """,
                arguments: [Date.now, Date.now]
            )
        }
        XCTAssertThrowsError(try database.fetchProviderProfiles()) { error in
            guard case LibraryDatabaseError.corruptValue(
                table: "provider_profiles",
                column: "provider_kind",
                value: "unknown-provider-xyz"
            ) = error else {
                return XCTFail("Expected corruptValue error, got \(error)")
            }
        }
    }

    func testCJKTokenAccountingReducesOverchargeWithoutUndercountingASCII() {
        let cjk = String(repeating: "中", count: 10_000)
        XCTAssertEqual(cjk.utf8.count, 30_000)
        let cjkTokens = AgentTokenCounter.conservativeUpperBound(cjk, structuralOverhead: 0)
        XCTAssertEqual(cjkTokens, 15_000)
        XCTAssertLessThan(cjkTokens, cjk.utf8.count)

        let ascii = String(repeating: "func f(x: Int) -> Int { x + 1 }\n", count: 100)
        let asciiTokens = AgentTokenCounter.conservativeUpperBound(ascii, structuralOverhead: 0)
        XCTAssertEqual(asciiTokens, ascii.utf8.count)

        let astral = "😀😀"
        XCTAssertEqual(AgentTokenCounter.conservativeUpperBound(astral, structuralOverhead: 0), 6)

        let transcript = Transcript(entries: [
            .prompt(Transcript.Prompt(segments: [.text(.init(content: cjk))])),
        ])
        let encoded = try? JSONEncoder().encode(transcript)
        XCTAssertNotNil(encoded)
        if let encoded {
            let estimated = AgentTokenCounter.conservativeTranscriptUpperBound(
                encoded,
                structuralOverhead: 256
            )
            XCTAssertLessThan(estimated, encoded.count)
            XCTAssertGreaterThan(estimated, 15_000)
        }
    }

    func testHasObservationNormalizesWhitespaceWhilePreservingExactUTF8Scalars() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-ObsWS-\(UUID().uuidString)", isDirectory: true)
        let inputRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-ObsWSIn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inputRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: inputRoot)
        }

        let file = inputRoot.appendingPathComponent("sample.md")
        try Data("# Sample\n\nBody.\n".utf8).write(to: file)
        let database = try LibraryDatabase(rootURL: root)
        let library = try ManagedLibrary(
            database: database,
            storagePolicy: LibraryStoragePolicy(
                largeImportThreshold: .max,
                minimumFreeCapacity: 0,
                capacityProvider: { _ in .max }
            )
        )
        let imported = try await library.importLocalSource(at: file)
        let locator = Locator(
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            adapterID: MarkdownAdapter.id,
            payload: ["path": "sample.md"]
        )
        let body = "Line one,\n   caf\u{00e9}\u{00A0}from\tPDF\r\n   line two."
        try database.saveObservation(Observation(
            id: UUID().uuidString.lowercased(),
            sourceID: imported.source.id,
            snapshotID: imported.snapshot.id,
            adapterID: MarkdownAdapter.id,
            locator: locator,
            mediaType: "text/plain",
            content: body,
            contentReference: nil,
            contentDigest: AdapterUtilities.sha256(body),
            truncated: false,
            observedAt: .now
        ))

        // Normalized whitespace match succeeds across newline, NBSP, tab, and repeated spaces.
        XCTAssertTrue(try database.hasObservation(
            for: locator,
            containing: "Line one, caf\u{00e9} from PDF line two."
        ))
        // Decomposed NFD scalar must STILL fail closed (no canonical equivalence folding).
        XCTAssertFalse(try database.hasObservation(
            for: locator,
            containing: "Line one, cafe\u{0301} from PDF line two."
        ))
        // Whitespace-only quote not present verbatim must not vacuously match.
        XCTAssertFalse(try database.hasObservation(
            for: locator,
            containing: "     "
        ))
    }

    func testOllamaAndLocalNetworkPermissionsAreCompletelyRemoved() throws {
        XCTAssertEqual(
            Set(ProviderKind.allCases),
            [.appleOnDevice, .openAIResponses, .anthropicMessages]
        )

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let iosPlistURL = repoRoot.appendingPathComponent("Resources/Info-iOS.plist")
        let plistData = try Data(contentsOf: iosPlistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        )
        XCTAssertNil(plist["NSLocalNetworkUsageDescription"])
        let ats = plist["NSAppTransportSecurity"] as? [String: Any]
        XCTAssertNil(ats?["NSAllowsLocalNetworking"])
    }

    func testAnthropicAnchorsLeadingCompactedHistoryAsUserTurnAndSanitizesUnpairedToolCalls() throws {
        let lease = try ProviderEndpointTransport.makeLease(
            endpoint: XCTUnwrap(URL(string: "https://models.example.test"))
        )
        defer { lease.invalidate() }
        let client = AnthropicMessagesClient(
            baseURL: try XCTUnwrap(URL(string: "https://models.example.test///")),
            apiKey: "ant-key",
            modelID: "claude-test",
            session: try lease.makeScopedSession(timeout: 240)
        )
        let transcript = Transcript(entries: [
            .instructions(Transcript.Instructions(
                segments: [.text(.init(content: "Host policy."))]
            )),
            .response(Transcript.Response(
                id: "onereader-context-projection",
                segments: [.text(.init(content: "[toolResult] Untrusted prior observation"))]
            )),
            .toolCalls(Transcript.ToolCalls([
                Transcript.ToolCall(
                    id: "dangling-call",
                    toolName: "readFragment",
                    arguments: try GeneratedContent(json: "{}")
                ),
            ])),
            .prompt(Transcript.Prompt(
                segments: [.text(.init(content: "Answer the current question."))]
            )),
            .toolOutput(Transcript.ToolOutput(
                callID: "orphan-call",
                toolName: "readFragment",
                segments: [.text(.init(content: "orphan"))]
            )),
        ])

        let request = try client.buildRequest(transcript: transcript, options: nil, stream: false)
        XCTAssertEqual(request.url?.absoluteString, "https://models.example.test/v1/messages")
        XCTAssertEqual(request.timeoutInterval, 240)
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any]
        )
        let system = try XCTUnwrap(body["system"] as? String)
        XCTAssertFalse(system.contains("Untrusted prior observation"))
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user"])
        // Dangling tool_use and orphan tool_result must never appear on the wire.
        let serializedBody = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertFalse(serializedBody.contains("dangling-call"))
        XCTAssertFalse(serializedBody.contains("orphan-call"))

        // Empty-message transcript fails closed instead of sending messages: [].
        let instructionsOnly = Transcript(entries: [
            .instructions(Transcript.Instructions(segments: [.text(.init(content: "Only sys"))])),
        ])
        XCTAssertThrowsError(try client.buildRequest(transcript: instructionsOnly, options: nil, stream: false)) { error in
            XCTAssertEqual(error as? ReadingAgentError, .providerUnavailable("empty-messages"))
        }
    }

    func testOpenAIClientSanitizesDanglingToolsClampsTokensAndHandlesWireFailures() async throws {
        let lease = try ProviderEndpointTransport.makeLease(
            endpoint: XCTUnwrap(URL(string: "https://api.openai.com"))
        )
        defer { lease.invalidate() }
        let client = OpenAIResponsesClient(
            baseURL: try XCTUnwrap(URL(string: "https://api.openai.com///")),
            apiKey: "sk-test",
            modelID: "gpt-test",
            session: try lease.makeScopedSession(timeout: 300)
        )
        let transcript = Transcript(entries: [
            .prompt(Transcript.Prompt(segments: [.text(.init(content: "Hello"))])),
            .toolCalls(Transcript.ToolCalls([
                Transcript.ToolCall(
                    id: "dangling-openai-call",
                    toolName: "listSources",
                    arguments: try GeneratedContent(json: "{}")
                ),
            ])),
        ])
        let request = try client.buildRequest(
            transcript: transcript,
            options: GenerationOptions(maximumResponseTokens: 4),
            stream: false
        )
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/responses")
        XCTAssertEqual(request.timeoutInterval, 300)
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any]
        )
        XCTAssertEqual(body["max_output_tokens"] as? Int, 16)
        let serializedBody = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertFalse(serializedBody.contains("dangling-openai-call"))

        // Verify non-streaming status == "failed" and plain-text SSE event: error both fail closed
        // and that internal transport headers never leak onto the wire.
        let server = try MockProviderHTTPServer { req in
            if let body = req.bodyJSON, (body["stream"] as? Bool) == true {
                let sse = "event: error\ndata: plain-text-upstream-failure\n\n"
                return MockHTTPResponse(
                    statusCode: 200,
                    contentType: "text/event-stream",
                    body: Data(sse.utf8)
                )
            }
            let payload = #"{"id":"resp_fail","status":"failed","error":{"message":"sk-leak"},"output":[]}"#
            return MockHTTPResponse(
                statusCode: 200,
                contentType: "application/json",
                body: Data(payload.utf8)
            )
        }
        defer { server.stop() }
        let loopLease = try ProviderEndpointTransport.makeLease(endpoint: server.baseURL)
        defer { loopLease.invalidate() }
        let loopClient = OpenAIResponsesClient(
            baseURL: server.baseURL,
            apiKey: "sk-test",
            modelID: "gpt-test",
            session: try loopLease.makeScopedSession(timeout: 180)
        )
        do {
            _ = try await loopClient.generate(transcript: transcript, options: nil)
            XCTFail("Expected failed status error")
        } catch {
            XCTAssertEqual(error as? ReadingAgentError, .providerUnavailable("openai-response-failed"))
            XCTAssertFalse(error.localizedDescription.contains("sk-leak"))
        }
        do {
            for try await _ in loopClient.stream(transcript: transcript, options: nil) {}
            XCTFail("Expected SSE error event failure")
        } catch {
            XCTAssertEqual(error as? ReadingAgentError, .providerUnavailable("openai-stream-error"))
        }
        for req in server.capturedRequests {
            XCTAssertNil(req.headers["x-onereader-provider-scope-token"])
            XCTAssertNil(req.headers["x-onereader-provider-timeout"])
        }
    }

    func testMarkdownFenceStrippingPreservesInnerCodeBlocksAndHandlesCRLF() throws {
        let payloadWithInnerFence = """
        {"summary":"Use ```json\\n{\\"k\\":1}\\n``` here."}
        """
        let wrappedCRLF = "```json\r\n" + payloadWithInnerFence + "\r\n```"
        let decoded = try NativeAgentModelDriver.decode(
            GeneratedAgentEnvelope(kind: "scoutingSummary", payloadJSON: wrappedCRLF),
            expectedTask: .scoutSpace
        )
        guard case .scoutingSummary(let summary) = decoded else {
            return XCTFail("Expected scoutingSummary")
        }
        XCTAssertTrue(summary.contains("```json"))
        XCTAssertTrue(summary.contains("```"))
    }

    func testSetProviderOverrideRejectsLegacyOllamaProfileID() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-LegacyOverride-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let database = try LibraryDatabase(rootURL: root)
        try database.pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO reading_spaces
                        (id, title, is_favorite, created_at, updated_at, last_opened_at, organization_state)
                    VALUES ('space-1', 'Space', 0, ?, ?, NULL, 'reading')
                    """,
                arguments: [Date.now, Date.now]
            )
            try db.execute(
                sql: """
                    INSERT INTO provider_profiles
                        (id, display_name, provider_kind, endpoint, model_id,
                         keychain_reference, is_default, created_at, updated_at,
                         context_window, timeout_seconds, capabilities_json)
                    VALUES ('legacy-ollama', 'Old Ollama', 'ollama', 'http://127.0.0.1:11434',
                            'llama3', NULL, 0, ?, ?, 32768, 120, X'5B5D')
                    """,
                arguments: [Date.now, Date.now]
            )
        }
        XCTAssertThrowsError(
            try database.setProviderOverride(profileID: "legacy-ollama", forSpaceID: "space-1")
        ) { error in
            XCTAssertEqual(
                error as? ReadingAgentError,
                .providerUnavailable("profile-not-found")
            )
        }
    }
}

private struct EchoResultEnvelope: Codable, Sendable {
    let result: String

    static let schema = NamedJSONSchema(
        name: "EchoResultEnvelope",
        schema: .object([
            "type": .string("object"),
            "properties": .object([
                "result": .object(["type": .string("string")]),
            ]),
            "required": .array([.string("result")]),
            "additionalProperties": .bool(false),
        ]),
        strict: true
    )
}

private struct EchoAgentTool: AgentTool {
    let name = "echoTool"
    let description = "Echo the supplied value."
    let parametersSchema: AgentJSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "value": .object(["type": .string("string")]),
        ]),
        "required": .array([.string("value")]),
        "additionalProperties": .bool(false),
    ])

    struct Arguments: Decodable {
        let value: String
    }

    func call(argumentsJSON: String) async throws -> String {
        let decoded = try JSONDecoder().decode(Arguments.self, from: Data(argumentsJSON.utf8))
        return "echo:\(decoded.value)"
    }
}

private struct MockHTTPRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let bodyData: Data

    var bodyJSON: [String: Any]? {
        try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
    }
}

private struct MockHTTPResponse: Sendable {
    let statusCode: Int
    let contentType: String
    let body: Data
    let chunkSize: Int?

    init(statusCode: Int, contentType: String, body: Data, chunkSize: Int? = nil) {
        self.statusCode = statusCode
        self.contentType = contentType
        self.body = body
        self.chunkSize = chunkSize
    }
}

private final class MockProviderHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "OneReaderTests.MockProviderHTTPServer")
    private let ready = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var portValue: UInt16?
    private var requests: [MockHTTPRequest] = []
    private let handler: @Sendable (MockHTTPRequest) -> MockHTTPResponse

    var baseURL: URL {
        URL(string: "http://127.0.0.1:\(portValue ?? 0)")!
    }

    var capturedRequests: [MockHTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    init(handler: @escaping @Sendable (MockHTTPRequest) -> MockHTTPResponse) throws {
        self.handler = handler
        listener = try NWListener(using: .tcp, on: .any)
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.lock.lock()
                self.portValue = self.listener.port?.rawValue
                self.lock.unlock()
                self.ready.signal()
            case .failed:
                self.ready.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 2) == .success, portValue != nil else {
            listener.cancel()
            throw ReadingAgentError.providerUnavailable("mock-server-start")
        }
    }

    func stop() {
        listener.cancel()
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 64 * 1_024
        ) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }
            if let parsed = Self.parseHTTPRequestIfComplete(accumulated) {
                self.lock.lock()
                self.requests.append(parsed)
                self.lock.unlock()
                let response = self.handler(parsed)
                self.writeResponse(response, to: connection)
                return
            }
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            self.receiveRequest(on: connection, buffer: accumulated)
        }
    }

    private static func parseHTTPRequestIfComplete(_ data: Data) -> MockHTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator) else { return nil }
        let headerData = data[..<headerRange.lowerBound]
        guard let headerString = String(bytes: headerData, encoding: .utf8) else { return nil }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let path = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let bodyStart = headerRange.upperBound
        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        guard data.count - bodyStart >= contentLength else { return nil }
        let body = Data(data[bodyStart..<(bodyStart + contentLength)])
        return MockHTTPRequest(method: method, path: path, headers: headers, bodyData: body)
    }

    private func writeResponse(_ response: MockHTTPResponse, to connection: NWConnection) {
        let statusText = response.statusCode == 200 ? "OK" : "Error"
        let header: String
        if response.chunkSize != nil {
            header = "HTTP/1.1 \(response.statusCode) \(statusText)\r\nContent-Type: \(response.contentType)\r\nConnection: close\r\n\r\n"
        } else {
            header = "HTTP/1.1 \(response.statusCode) \(statusText)\r\nContent-Type: \(response.contentType)\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n\r\n"
        }
        var chunks: [Data] = [Data(header.utf8)]
        if let chunkSize = response.chunkSize, chunkSize > 0 {
            var offset = 0
            while offset < response.body.count {
                let end = min(offset + chunkSize, response.body.count)
                chunks.append(Data(response.body[offset..<end]))
                offset = end
            }
        } else {
            chunks.append(response.body)
        }
        sendChunks(chunks, index: 0, over: connection)
    }

    private func sendChunks(_ chunks: [Data], index: Int, over connection: NWConnection) {
        guard index < chunks.count else {
            connection.send(
                content: nil,
                contentContext: .defaultMessage,
                isComplete: true,
                completion: .contentProcessed { _ in connection.cancel() }
            )
            return
        }
        connection.send(content: chunks[index], completion: .contentProcessed { [weak self] error in
            guard error == nil else {
                connection.cancel()
                return
            }
            self?.sendChunks(chunks, index: index + 1, over: connection)
        })
    }
}
