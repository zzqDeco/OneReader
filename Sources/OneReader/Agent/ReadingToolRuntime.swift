import Foundation

struct GeneratedReadingToolArguments: Codable, Hashable, Sendable {
    let sourceID: String
    let snapshotID: String
    let adapterID: String
    let locatorJSON: String
    let query: String
    let limit: Int
    let artifactID: String
    let offset: Int

    init(
        sourceID: String = "",
        snapshotID: String = "",
        adapterID: String = "",
        locatorJSON: String = "",
        query: String = "",
        limit: Int = 0,
        artifactID: String = "",
        offset: Int = 0
    ) {
        self.sourceID = sourceID
        self.snapshotID = snapshotID
        self.adapterID = adapterID
        self.locatorJSON = locatorJSON
        self.query = query
        self.limit = limit
        self.artifactID = artifactID
        self.offset = offset
    }

    enum CodingKeys: String, CodingKey {
        case sourceID
        case snapshotID
        case adapterID
        case locatorJSON
        case query
        case limit
        case artifactID
        case offset
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID) ?? ""
        snapshotID = try container.decodeIfPresent(String.self, forKey: .snapshotID) ?? ""
        adapterID = try container.decodeIfPresent(String.self, forKey: .adapterID) ?? ""
        if let stringValue = try? container.decodeIfPresent(String.self, forKey: .locatorJSON) {
            locatorJSON = stringValue
        } else if let objectValue = try container.decodeIfPresent(
            AgentJSONValue.self,
            forKey: .locatorJSON
        ), objectValue != .null {
            locatorJSON = try objectValue.encodedJSONString()
        } else {
            locatorJSON = ""
        }
        query = try container.decodeIfPresent(String.self, forKey: .query) ?? ""
        limit = try container.decodeIfPresent(Int.self, forKey: .limit) ?? 0
        artifactID = try container.decodeIfPresent(String.self, forKey: .artifactID) ?? ""
        offset = try container.decodeIfPresent(Int.self, forKey: .offset) ?? 0
    }

    static let parametersSchema: AgentJSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "sourceID": .object([
                "type": .string("string"),
                "description": .string("Source identifier from listSources; empty when not needed"),
            ]),
            "snapshotID": .object([
                "type": .string("string"),
                "description": .string("Exact snapshot identifier from listSources; empty when not needed"),
            ]),
            "adapterID": .object([
                "type": .string("string"),
                "description": .string("Registered adapter identifier; empty when not needed"),
            ]),
            "locatorJSON": .object([
                "type": .string("string"),
                "description": .string("A complete OneReader Locator encoded as JSON; empty when not needed"),
            ]),
            "query": .object([
                "type": .string("string"),
                "description": .string("Search query; empty when not needed"),
            ]),
            "limit": .object([
                "type": .string("integer"),
                "description": .string("Requested item count, never above documented limits"),
            ]),
            "artifactID": .object([
                "type": .string("string"),
                "description": .string("Artifact handle returned by a previous tool; empty when not needed"),
            ]),
            "offset": .object([
                "type": .string("integer"),
                "description": .string("Byte offset when reading an artifact handle"),
            ]),
        ]),
        "additionalProperties": .bool(false),
    ])
}

extension GeneratedReadingToolArguments {
    var domainArguments: ReadingToolArguments {
        ReadingToolArguments(
            sourceID: sourceID.nilIfEmpty,
            snapshotID: snapshotID.nilIfEmpty,
            adapterID: adapterID.nilIfEmpty,
            locatorJSON: locatorJSON.nilIfEmpty,
            query: query.nilIfEmpty,
            limit: limit > 0 ? limit : nil,
            artifactID: artifactID.nilIfEmpty,
            offset: max(0, offset)
        )
    }
}

struct ReadingToolPromptOutput: Sendable {
    let value: String
}

actor ReadingToolRuntime {
    let host: ReadingToolHost
    let request: AgentRunRequest
    let runID: String
    let generation: Int
    let limits: AgentRuntimeLimits
    let clock: AgentGenerationClock
    let budget: AgentRunBudget
    let gate: ToolConcurrencyGate
    let recorder: AgentEventRecorder

    init(
        host: ReadingToolHost,
        request: AgentRunRequest,
        runID: String,
        generation: Int,
        limits: AgentRuntimeLimits,
        clock: AgentGenerationClock,
        budget: AgentRunBudget,
        gate: ToolConcurrencyGate,
        recorder: AgentEventRecorder
    ) {
        self.host = host
        self.request = request
        self.runID = runID
        self.generation = generation
        self.limits = limits
        self.clock = clock
        self.budget = budget
        self.gate = gate
        self.recorder = recorder
    }

    func execute(
        tool: ReadingToolName,
        arguments: GeneratedReadingToolArguments
    ) async throws -> ReadingToolPromptOutput {
        try await clock.check(generation)
        guard request.task != .translateFragments else {
            throw ReadingAgentError.invalidToolArguments("translation-has-no-reading-tools")
        }
        let callNumber = try await budget.consumeToolCall()
        let requestMetadata = auditMetadata(
            tool: tool,
            arguments: arguments,
            callNumber: callNumber
        )
        try await recorder.emit(
            .toolStarted,
            phase: phase(for: tool),
            message: "读取工具开始：\(tool.rawValue)",
            metadata: requestMetadata
        )

        let result: ReadingToolResult
        do {
            result = try await gate.withPermit { [host, request, runID, limits] in
                try await host.execute(
                    tool,
                    arguments: arguments.domainArguments,
                    spaceID: request.spaceID,
                    snapshotManifest: request.snapshotManifest,
                    runID: runID,
                    limits: limits
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ReadingAgentError where error == .runNotCurrent {
            throw error
        } catch {
            let category = AgentRedactor.category(for: error)
            _ = try? await recorder.emit(
                .toolFinished,
                phase: phase(for: tool),
                message: "读取工具未能完成：\(tool.rawValue)",
                metadata: requestMetadata.merging(["category": category]) { current, _ in current }
            )
            throw ReadingAgentError.toolExecutionFailed(category)
        }
        try await clock.check(generation)

        let encoded = try Self.encoder.encode(result)
        try await recorder.appendTranscript(role: .tool, content: encoded)
        if let artifactID = result.artifactID {
            try await recorder.emit(
                .artifactCreated,
                phase: phase(for: tool),
                message: "较大读取结果已保存为可分段读取的 Artifact。",
                metadata: [
                    "tool": tool.rawValue,
                    "artifactID": artifactID,
                    "digest": result.digest,
                    "byteCount": String(result.byteCount),
                ]
            )
        }
        try await recorder.emit(
            .toolFinished,
            phase: phase(for: tool),
            message: "读取工具完成：\(tool.rawValue)",
            metadata: requestMetadata.merging([
                "tool": tool.rawValue,
                "digest": result.digest,
                "byteCount": String(result.byteCount),
                "truncated": String(result.truncated),
                "sentByteRange": sentByteRange(arguments: arguments, result: result),
            ]) { current, _ in current }
        )
        return ReadingToolPromptOutput(value: result.content)
    }

    private func phase(for tool: ReadingToolName) -> String {
        switch tool {
        case .listSources, .inspectCapabilities: "probe"
        case .listContent, .readFragment, .searchContent: "scout"
        case .resolveLocator: "resolve"
        case .inspectPresentation: "presentation"
        }
    }

    private func auditMetadata(
        tool: ReadingToolName,
        arguments: GeneratedReadingToolArguments,
        callNumber: Int
    ) -> [String: String] {
        var metadata = [
            "tool": tool.rawValue,
            "call": String(callNumber),
        ]
        let locator = arguments.locatorJSON.nilIfEmpty.flatMap { encoded -> Locator? in
            guard let data = encoded.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(Locator.self, from: data)
        }
        let sourceID = arguments.sourceID.nilIfEmpty ?? locator?.sourceID
        let snapshotID = arguments.snapshotID.nilIfEmpty ?? locator?.snapshotID
        let adapterID = arguments.adapterID.nilIfEmpty ?? locator?.adapterID
        if let sourceID { metadata["sourceID"] = sourceID }
        if let snapshotID { metadata["snapshotID"] = snapshotID }
        if let adapterID { metadata["adapterID"] = adapterID }
        if let locatorJSON = arguments.locatorJSON.nilIfEmpty {
            metadata["locatorDigest"] = AdapterUtilities.sha256(locatorJSON)
        }
        if let artifactID = arguments.artifactID.nilIfEmpty {
            metadata["artifactID"] = artifactID
        }
        if tool == .readFragment {
            metadata["requestedOffset"] = String(max(0, arguments.offset))
            metadata["requestedLimit"] = String(limits.maxReadCharacters)
        } else if arguments.limit > 0 {
            metadata["requestedLimit"] = String(arguments.limit)
        }
        return metadata
    }

    private func sentByteRange(
        arguments: GeneratedReadingToolArguments,
        result: ReadingToolResult
    ) -> String {
        let start = arguments.artifactID.nilIfEmpty == nil ? 0 : max(0, arguments.offset)
        return "\(start)..<\(start + result.byteCount)"
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

protocol RuntimeReadingTool: AgentTool {
    var runtime: ReadingToolRuntime { get }
    var toolName: ReadingToolName { get }
}

extension RuntimeReadingTool {
    var parametersSchema: AgentJSONValue {
        GeneratedReadingToolArguments.parametersSchema
    }

    func call(argumentsJSON: String) async throws -> String {
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let data = Data((trimmed.isEmpty ? "{}" : trimmed).utf8)
        let arguments: GeneratedReadingToolArguments
        do {
            arguments = try JSONDecoder().decode(GeneratedReadingToolArguments.self, from: data)
        } catch {
            throw ReadingAgentError.invalidToolArguments("tool-arguments-schema")
        }
        return try await runtime.execute(tool: toolName, arguments: arguments).value
    }
}

struct ListSourcesTool: RuntimeReadingTool {
    let runtime: ReadingToolRuntime
    let toolName = ReadingToolName.listSources
    let name = ReadingToolName.listSources.rawValue
    let description = "List the sources and exact snapshots already attached to this Reading Space. Read-only."
}

struct InspectCapabilitiesTool: RuntimeReadingTool {
    let runtime: ReadingToolRuntime
    let toolName = ReadingToolName.inspectCapabilities
    let name = ReadingToolName.inspectCapabilities.rawValue
    let description = "Inspect registered adapter descriptors and the deterministic plan installed for a snapshot. Read-only."
}

struct ListContentTool: RuntimeReadingTool {
    let runtime: ReadingToolRuntime
    let toolName = ReadingToolName.listContent
    let name = ReadingToolName.listContent.rawValue
    let description = "List bounded content nodes through the installed adapter plan. Read-only."
}

struct ReadFragmentTool: RuntimeReadingTool {
    let runtime: ReadingToolRuntime
    let toolName = ReadingToolName.readFragment
    let name = ReadingToolName.readFragment.rawValue
    let description = "Read at most 16K characters at an exact Locator, or a bounded segment of an Artifact handle. Read-only."
}

struct SearchContentTool: RuntimeReadingTool {
    let runtime: ReadingToolRuntime
    let toolName = ReadingToolName.searchContent
    let name = ReadingToolName.searchContent.rawValue
    let description = "Search a current snapshot and return at most 20 evidence hits with exact Locators. Read-only."
}

struct ResolveLocatorTool: RuntimeReadingTool {
    let runtime: ReadingToolRuntime
    let toolName = ReadingToolName.resolveLocator
    let name = ReadingToolName.resolveLocator.rawValue
    let description = "Resolve an existing Locator against an explicitly named snapshot without changing it. Read-only."
}

struct InspectPresentationTool: RuntimeReadingTool {
    let runtime: ReadingToolRuntime
    let toolName = ReadingToolName.inspectPresentation
    let name = ReadingToolName.inspectPresentation.rawValue
    let description = "Inspect the bounded, sanitized presentation metadata for a Locator. Read-only."
}

enum ReadingAgentToolRegistry {
    static func tools(runtime: ReadingToolRuntime) -> [any AgentTool] {
        [
            ListSourcesTool(runtime: runtime),
            InspectCapabilitiesTool(runtime: runtime),
            ListContentTool(runtime: runtime),
            ReadFragmentTool(runtime: runtime),
            SearchContentTool(runtime: runtime),
            ResolveLocatorTool(runtime: runtime),
            InspectPresentationTool(runtime: runtime),
        ]
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
