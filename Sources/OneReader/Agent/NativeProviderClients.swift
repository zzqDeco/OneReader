import Foundation

struct SSEEvent: Equatable, Sendable {
    let event: String?
    let data: String
}

enum SSEEventReader {
    static func events<S: AsyncSequence>(
        from bytes: S
    ) -> AsyncThrowingStream<SSEEvent, Error> where S.Element == UInt8, S: Sendable {
        AsyncThrowingStream { continuation in
            let task = Task {
                var lineBuffer: [UInt8] = []
                var currentEvent: String?
                var dataLines: [String] = []
                do {
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if byte == UInt8(ascii: "\n") {
                            if lineBuffer.last == UInt8(ascii: "\r") {
                                lineBuffer.removeLast()
                            }
                            try processLine(
                                lineBuffer,
                                currentEvent: &currentEvent,
                                dataLines: &dataLines,
                                yield: { continuation.yield($0) }
                            )
                            lineBuffer.removeAll(keepingCapacity: true)
                        } else {
                            lineBuffer.append(byte)
                        }
                    }
                    if !lineBuffer.isEmpty {
                        if lineBuffer.last == UInt8(ascii: "\r") {
                            lineBuffer.removeLast()
                        }
                        try processLine(
                            lineBuffer,
                            currentEvent: &currentEvent,
                            dataLines: &dataLines,
                            yield: { continuation.yield($0) }
                        )
                    }
                    if !dataLines.isEmpty {
                        continuation.yield(SSEEvent(
                            event: currentEvent,
                            data: dataLines.joined(separator: "\n")
                        ))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private static func processLine(
        _ lineBytes: [UInt8],
        currentEvent: inout String?,
        dataLines: inout [String],
        yield: (SSEEvent) -> Void
    ) throws {
        if lineBytes.isEmpty {
            if !dataLines.isEmpty {
                yield(SSEEvent(
                    event: currentEvent,
                    data: dataLines.joined(separator: "\n")
                ))
                currentEvent = nil
                dataLines.removeAll(keepingCapacity: true)
            } else {
                currentEvent = nil
            }
            return
        }
        if lineBytes.first == UInt8(ascii: ":") {
            return
        }
        guard let line = String(bytes: lineBytes, encoding: .utf8) else {
            throw ReadingAgentError.providerUnavailable("sse-invalid-utf8")
        }
        let field: String
        let value: String
        if let colonIndex = line.firstIndex(of: ":") {
            field = String(line[..<colonIndex])
            let afterColon = line.index(after: colonIndex)
            if afterColon < line.endIndex, line[afterColon] == " " {
                value = String(line[line.index(after: afterColon)...])
            } else {
                value = String(line[afterColon...])
            }
        } else {
            field = line
            value = ""
        }
        switch field {
        case "event":
            currentEvent = value
        case "data":
            dataLines.append(value)
        default:
            break
        }
    }
}

private enum ProviderEndpointTarget {
    case openAIResponses
    case anthropicMessages
}

private func canonicalProviderEndpointURL(
    baseURL: URL,
    target: ProviderEndpointTarget
) -> URL {
    guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
        return baseURL
    }
    var path = components.path
    while path.count > 1, path.hasSuffix("/") {
        path.removeLast()
    }
    let normalizedPath = path == "/" ? "" : path
    switch target {
    case .openAIResponses:
        if normalizedPath.hasSuffix("/responses") {
            components.path = normalizedPath
        } else if normalizedPath.isEmpty {
            components.path = "/v1/responses"
        } else {
            components.path = normalizedPath + "/responses"
        }
    case .anthropicMessages:
        if normalizedPath.hasSuffix("/v1/messages") || normalizedPath.hasSuffix("/messages") {
            components.path = normalizedPath
        } else if normalizedPath.hasSuffix("/v1") {
            components.path = normalizedPath + "/messages"
        } else if normalizedPath.isEmpty {
            components.path = "/v1/messages"
        } else {
            components.path = normalizedPath + "/v1/messages"
        }
    }
    return components.url ?? baseURL
}

private func nonEmptyID(_ candidates: String?...) -> String {
    for candidate in candidates {
        if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            return trimmed
        }
    }
    return UUID().uuidString.lowercased()
}

final class OpenAIResponsesClient: LanguageModel, @unchecked Sendable {
    private let endpointURL: URL
    private let apiKey: String
    private let modelID: String
    private let session: URLSession

    var isAvailable: Bool { true }

    init(
        baseURL: URL,
        apiKey: String,
        modelID: String,
        session: URLSession
    ) {
        self.endpointURL = canonicalProviderEndpointURL(
            baseURL: baseURL,
            target: .openAIResponses
        )
        self.apiKey = apiKey
        self.modelID = modelID
        self.session = session
    }

    deinit {
        session.invalidateAndCancel()
    }

    func supports(locale: Locale) -> Bool { true }

    func generate(
        transcript: Transcript,
        options: GenerationOptions?
    ) async throws -> Transcript.Entry {
        let request = try buildRequest(
            transcript: transcript,
            options: options,
            stream: false
        )
        let (data, response) = try await session.data(for: request)
        try Self.validateHTTPResponse(response)
        return try Self.parseNonStreamingResponse(
            data,
            modelID: modelID,
            expectsStructuredJSON: options?.responseSchema != nil
        )
    }

    func stream(
        transcript: Transcript,
        options: GenerationOptions?
    ) -> AsyncThrowingStream<Transcript.Entry, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try self.buildRequest(
                        transcript: transcript,
                        options: options,
                        stream: true
                    )
                    let (bytes, response) = try await self.session.bytes(for: request)
                    try Self.validateHTTPResponse(response)

                    var pendingToolCalls: [Int: (id: String, name: String, arguments: String)] = [:]
                    var pendingToolCallsByItemID: [String: Int] = [:]

                    for try await event in SSEEventReader.events(from: bytes) {
                        try Task.checkCancellation()
                        if event.event == "error" || event.event == "response.failed" {
                            throw ReadingAgentError.providerUnavailable("openai-stream-error")
                        }
                        if event.event == "response.incomplete" {
                            throw ReadingAgentError.providerUnavailable("openai-stream-incomplete")
                        }
                        let trimmed = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty || trimmed == "[DONE]" { continue }
                        guard let data = trimmed.data(using: .utf8),
                              let payload = try? JSONDecoder().decode(
                                OpenAIStreamEvent.self,
                                from: data
                              ) else {
                            continue
                        }
                        let eventType = payload.type ?? event.event ?? ""
                        switch eventType {
                        case "response.output_text.delta":
                            if let delta = payload.delta, !delta.isEmpty {
                                continuation.yield(.response(Transcript.Response(
                                    segments: [.text(Transcript.TextSegment(content: delta))]
                                )))
                            }
                        case "response.output_item.added":
                            if let item = payload.item, item.type == "function_call" {
                                let index = payload.outputIndex ?? pendingToolCalls.count
                                let callID = nonEmptyID(item.callID, item.id)
                                let name = item.name ?? ""
                                pendingToolCalls[index] = (
                                    id: callID,
                                    name: name,
                                    arguments: item.arguments ?? ""
                                )
                                if let itemID = item.id, !itemID.isEmpty {
                                    pendingToolCallsByItemID[itemID] = index
                                }
                            }
                        case "response.function_call_arguments.delta":
                            if let delta = payload.delta,
                               let index = payload.outputIndex
                                ?? payload.itemID.flatMap({ pendingToolCallsByItemID[$0] }),
                               var current = pendingToolCalls[index] {
                                current.arguments += delta
                                pendingToolCalls[index] = current
                            }
                        case "response.function_call_arguments.done":
                            if let arguments = payload.arguments,
                               let index = payload.outputIndex
                                ?? payload.itemID.flatMap({ pendingToolCallsByItemID[$0] }),
                               var current = pendingToolCalls[index] {
                                current.arguments = arguments
                                pendingToolCalls[index] = current
                            }
                        case "response.incomplete":
                            throw ReadingAgentError.providerUnavailable("openai-stream-incomplete")
                        case "response.failed", "error":
                            throw ReadingAgentError.providerUnavailable("openai-stream-error")
                        default:
                            break
                        }
                    }

                    if !pendingToolCalls.isEmpty {
                        let calls = try pendingToolCalls.keys.sorted().map { key in
                            let call = pendingToolCalls[key]!
                            let args = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                            return Transcript.ToolCall(
                                id: call.id,
                                toolName: call.name,
                                arguments: try GeneratedContent(json: args.isEmpty ? "{}" : args)
                            )
                        }
                        continuation.yield(.toolCalls(Transcript.ToolCalls(calls)))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    func buildRequest(
        transcript: Transcript,
        options: GenerationOptions?,
        stream: Bool
    ) throws -> URLRequest {
        let sanitized = transcript.sanitizingUnpairedToolEntries()
        var instructionsParts: [String] = []
        var toolDefinitions: [Transcript.ToolDefinition] = []
        var inputItems: [AgentJSONValue] = []

        for entry in sanitized {
            switch entry {
            case .instructions(let instructions):
                let text = instructions.segments.map(\.renderedText)
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                if !text.isEmpty {
                    instructionsParts.append(text)
                }
                toolDefinitions.append(contentsOf: instructions.toolDefinitions)

            case .prompt(let prompt):
                let text = prompt.segments.map(\.renderedText).joined(separator: "\n")
                inputItems.append(.object([
                    "type": .string("message"),
                    "role": .string("user"),
                    "content": .array([
                        .object([
                            "type": .string("input_text"),
                            "text": .string(text),
                        ]),
                    ]),
                ]))

            case .response(let response):
                let text = response.segments.compactMap { segment -> String? in
                    switch segment {
                    case .text(let value): value.content
                    case .structure(let value): value.content.text
                    case .reasoning, .image: nil
                    }
                }.joined()
                if !text.isEmpty {
                    inputItems.append(.object([
                        "type": .string("message"),
                        "role": .string("assistant"),
                        "content": .array([
                            .object([
                                "type": .string("output_text"),
                                "text": .string(text),
                            ]),
                        ]),
                    ]))
                }

            case .toolCalls(let toolCalls):
                for call in toolCalls.calls {
                    inputItems.append(.object([
                        "type": .string("function_call"),
                        "call_id": .string(call.id),
                        "name": .string(call.toolName),
                        "arguments": .string(call.arguments.jsonString),
                    ]))
                }

            case .toolOutput(let output):
                let rendered = output.segments.map(\.renderedText).joined(separator: "\n")
                inputItems.append(.object([
                    "type": .string("function_call_output"),
                    "call_id": .string(output.callID),
                    "output": .string(rendered),
                ]))
            }
        }

        var body: [String: AgentJSONValue] = [
            "model": .string(modelID),
            "input": .array(inputItems),
            "stream": .bool(stream),
        ]
        if !instructionsParts.isEmpty {
            body["instructions"] = .string(instructionsParts.joined(separator: "\n\n"))
        }
        if !toolDefinitions.isEmpty {
            body["tools"] = .array(toolDefinitions.map { def in
                .object([
                    "type": .string("function"),
                    "name": .string(def.name),
                    "description": .string(def.description),
                    "parameters": def.parameters,
                    "strict": .bool(false),
                ])
            })
        }
        if let maxTokens = options?.maximumResponseTokens {
            // OpenAI Responses API enforces a minimum max_output_tokens of 16;
            // the host still enforces its exact byte budget independently.
            body["max_output_tokens"] = .int(Int64(max(16, maxTokens)))
        }
        if let temperature = options?.temperature {
            body["temperature"] = .number(temperature)
        }
        if let schema = options?.responseSchema {
            body["text"] = .object([
                "format": .object([
                    "type": .string("json_schema"),
                    "name": .string(schema.name),
                    "schema": schema.schema,
                    "strict": .bool(schema.strict),
                ]),
            ])
        }

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = session.configuration.timeoutIntervalForRequest
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(
            stream ? "text/event-stream" : "application/json",
            forHTTPHeaderField: "Accept"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(AgentJSONValue.object(body))
        return request
    }

    private static func validateHTTPResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ReadingAgentError.providerUnavailable("invalid-http-response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ReadingAgentError.providerUnavailable("http-\(http.statusCode)")
        }
    }

    private static func parseNonStreamingResponse(
        _ data: Data,
        modelID: String,
        expectsStructuredJSON: Bool
    ) throws -> Transcript.Entry {
        let decoded: OpenAIResponsesPayload
        do {
            decoded = try JSONDecoder().decode(OpenAIResponsesPayload.self, from: data)
        } catch {
            throw ReadingAgentError.providerUnavailable("openai-response-decode")
        }

        if decoded.error != nil || decoded.status == "failed" {
            throw ReadingAgentError.providerUnavailable("openai-response-failed")
        }
        if decoded.status == "incomplete" {
            throw ReadingAgentError.providerUnavailable("openai-response-incomplete")
        }

        var calls: [Transcript.ToolCall] = []
        var textChunks: [String] = []
        for item in decoded.output ?? [] {
            switch item.type {
            case "function_call":
                guard let name = item.name, !name.isEmpty else { continue }
                let rawArguments = (item.arguments ?? "{}").trimmingCharacters(in: .whitespacesAndNewlines)
                let arguments = try GeneratedContent(json: rawArguments.isEmpty ? "{}" : rawArguments)
                calls.append(Transcript.ToolCall(
                    id: nonEmptyID(item.callID, item.id),
                    toolName: name,
                    arguments: arguments
                ))
            case "message":
                for part in item.content ?? [] {
                    if let text = part.text, !text.isEmpty {
                        textChunks.append(text)
                    }
                }
            default:
                break
            }
        }

        if !calls.isEmpty {
            return .toolCalls(Transcript.ToolCalls(calls))
        }

        let combinedText = textChunks.isEmpty
            ? (decoded.outputText ?? "")
            : textChunks.joined()
        if expectsStructuredJSON {
            let cleaned = NativeToolLoop.stripMarkdownFences(combinedText)
            if let structured = try? GeneratedContent(json: cleaned) {
                return .response(Transcript.Response(
                    segments: [.structure(Transcript.StructuredSegment(
                        source: modelID,
                        content: structured
                    ))]
                ))
            }
        }
        return .response(Transcript.Response(
            segments: [.text(Transcript.TextSegment(content: combinedText))]
        ))
    }
}

final class AnthropicMessagesClient: LanguageModel, @unchecked Sendable {
    private static let anthropicVersion = "2023-06-01"

    private let endpointURL: URL
    private let apiKey: String
    private let modelID: String
    private let session: URLSession

    var isAvailable: Bool { true }

    init(
        baseURL: URL,
        apiKey: String,
        modelID: String,
        session: URLSession
    ) {
        self.endpointURL = canonicalProviderEndpointURL(
            baseURL: baseURL,
            target: .anthropicMessages
        )
        self.apiKey = apiKey
        self.modelID = modelID
        self.session = session
    }

    deinit {
        session.invalidateAndCancel()
    }

    func supports(locale: Locale) -> Bool { true }

    func generate(
        transcript: Transcript,
        options: GenerationOptions?
    ) async throws -> Transcript.Entry {
        let request = try buildRequest(
            transcript: transcript,
            options: options,
            stream: false
        )
        let (data, response) = try await session.data(for: request)
        try Self.validateHTTPResponse(response)
        return try Self.parseNonStreamingResponse(
            data,
            modelID: modelID,
            expectsStructuredJSON: options?.responseSchema != nil
        )
    }

    func stream(
        transcript: Transcript,
        options: GenerationOptions?
    ) -> AsyncThrowingStream<Transcript.Entry, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try self.buildRequest(
                        transcript: transcript,
                        options: options,
                        stream: true
                    )
                    let (bytes, response) = try await self.session.bytes(for: request)
                    try Self.validateHTTPResponse(response)

                    var activeToolUses: [Int: (id: String, name: String, inputJSON: String)] = [:]

                    for try await event in SSEEventReader.events(from: bytes) {
                        try Task.checkCancellation()
                        if event.event == "error" {
                            throw ReadingAgentError.providerUnavailable("anthropic-stream-error")
                        }
                        let trimmed = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty { continue }
                        guard let data = trimmed.data(using: .utf8),
                              let payload = try? JSONDecoder().decode(
                                AnthropicStreamEvent.self,
                                from: data
                              ) else {
                            continue
                        }
                        let eventType = payload.type ?? event.event ?? ""
                        switch eventType {
                        case "content_block_start":
                            if let block = payload.contentBlock,
                               block.type == "tool_use",
                               let index = payload.index {
                                let initialInput: String
                                if let input = block.input,
                                   case .object(let dict) = input,
                                   !dict.isEmpty {
                                    initialInput = try input.encodedJSONString()
                                } else {
                                    initialInput = ""
                                }
                                activeToolUses[index] = (
                                    id: nonEmptyID(block.id),
                                    name: block.name ?? "",
                                    inputJSON: initialInput
                                )
                            }
                        case "content_block_delta":
                            guard let delta = payload.delta else { continue }
                            if delta.type == "text_delta",
                               let text = delta.text,
                               !text.isEmpty {
                                continuation.yield(.response(Transcript.Response(
                                    segments: [.text(Transcript.TextSegment(content: text))]
                                )))
                            } else if delta.type == "input_json_delta",
                                      let partial = delta.partialJSON,
                                      let index = payload.index,
                                      var current = activeToolUses[index] {
                                current.inputJSON += partial
                                activeToolUses[index] = current
                            }
                        case "error":
                            throw ReadingAgentError.providerUnavailable("anthropic-stream-error")
                        default:
                            break
                        }
                    }

                    if !activeToolUses.isEmpty {
                        let calls = try activeToolUses.keys.sorted().map { key in
                            let call = activeToolUses[key]!
                            let raw = call.inputJSON.trimmingCharacters(in: .whitespacesAndNewlines)
                            return Transcript.ToolCall(
                                id: call.id,
                                toolName: call.name,
                                arguments: try GeneratedContent(json: raw.isEmpty ? "{}" : raw)
                            )
                        }
                        continuation.yield(.toolCalls(Transcript.ToolCalls(calls)))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    func buildRequest(
        transcript: Transcript,
        options: GenerationOptions?,
        stream: Bool
    ) throws -> URLRequest {
        let sanitized = transcript.sanitizingUnpairedToolEntries()
        var systemParts: [String] = []
        var toolDefinitions: [Transcript.ToolDefinition] = []
        var rawTurns: [(role: String, blocks: [AgentJSONValue])] = []

        for entry in sanitized {
            switch entry {
            case .instructions(let instructions):
                let text = instructions.segments.map(\.renderedText)
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                if !text.isEmpty {
                    systemParts.append(text)
                }
                toolDefinitions.append(contentsOf: instructions.toolDefinitions)

            case .prompt(let prompt):
                let text = prompt.segments.map(\.renderedText).joined(separator: "\n")
                if !text.isEmpty {
                    rawTurns.append((
                        role: "user",
                        blocks: [.object(["type": .string("text"), "text": .string(text)])]
                    ))
                }

            case .response(let response):
                let text = response.segments.compactMap { segment -> String? in
                    switch segment {
                    case .text(let value): value.content
                    case .structure(let value): value.content.text
                    case .reasoning, .image: nil
                    }
                }.joined()
                if !text.isEmpty {
                    rawTurns.append((
                        role: "assistant",
                        blocks: [.object(["type": .string("text"), "text": .string(text)])]
                    ))
                }

            case .toolCalls(let toolCalls):
                let blocks: [AgentJSONValue] = try toolCalls.calls.map { call in
                    let decodedInput = try call.arguments.decodeValue()
                    let inputObject: AgentJSONValue
                    if case .object = decodedInput {
                        inputObject = decodedInput
                    } else {
                        inputObject = .object([:])
                    }
                    return .object([
                        "type": .string("tool_use"),
                        "id": .string(call.id),
                        "name": .string(call.toolName),
                        "input": inputObject,
                    ])
                }
                if !blocks.isEmpty {
                    rawTurns.append((role: "assistant", blocks: blocks))
                }

            case .toolOutput(let output):
                let rendered = output.segments.map(\.renderedText).joined(separator: "\n")
                rawTurns.append((
                    role: "user",
                    blocks: [
                        .object([
                            "type": .string("tool_result"),
                            "tool_use_id": .string(output.callID),
                            "content": .string(rendered),
                        ]),
                    ]
                ))
            }
        }

        if let schema = options?.responseSchema {
            let schemaJSON = try schema.schema.encodedJSONString()
            systemParts.append(
                "When producing your final answer (not calling tools), return ONLY a single valid raw JSON object matching this JSON Schema (no Markdown fences or extra prose): \(schemaJSON)"
            )
        }

        // Coalesce consecutive turns with the same role to satisfy Anthropic's
        // alternating user/assistant turn invariant.
        var coalesced: [(role: String, blocks: [AgentJSONValue])] = []
        for turn in rawTurns {
            if let last = coalesced.last, last.role == turn.role {
                coalesced[coalesced.count - 1].blocks.append(contentsOf: turn.blocks)
            } else {
                coalesced.append(turn)
            }
        }
        guard !coalesced.isEmpty else {
            throw ReadingAgentError.providerUnavailable("empty-messages")
        }
        // Anthropic Messages API strictly requires messages[0].role == "user".
        // When context projection produces a leading compacted-history assistant
        // entry, anchor it with a synthetic user turn rather than elevating
        // untrusted evidence into the system prompt.
        if coalesced.first?.role == "assistant" {
            coalesced.insert(
                (
                    role: "user",
                    blocks: [.object([
                        "type": .string("text"),
                        "text": .string("Prior session context:"),
                    ])]
                ),
                at: 0
            )
        }
        let messages: [AgentJSONValue] = coalesced.map { turn in
            .object([
                "role": .string(turn.role),
                "content": .array(turn.blocks),
            ])
        }

        var body: [String: AgentJSONValue] = [
            "model": .string(modelID),
            "max_tokens": .int(Int64(max(1, options?.maximumResponseTokens ?? 4_096))),
            "messages": .array(messages),
            "stream": .bool(stream),
        ]
        if !systemParts.isEmpty {
            body["system"] = .string(systemParts.joined(separator: "\n\n"))
        }
        if !toolDefinitions.isEmpty {
            body["tools"] = .array(toolDefinitions.map { def in
                .object([
                    "name": .string(def.name),
                    "description": .string(def.description),
                    "input_schema": def.parameters,
                ])
            })
        }
        if let temperature = options?.temperature {
            body["temperature"] = .number(temperature)
        }

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = session.configuration.timeoutIntervalForRequest
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(
            stream ? "text/event-stream" : "application/json",
            forHTTPHeaderField: "Accept"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(AgentJSONValue.object(body))
        return request
    }

    private static func validateHTTPResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ReadingAgentError.providerUnavailable("invalid-http-response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ReadingAgentError.providerUnavailable("http-\(http.statusCode)")
        }
    }

    private static func parseNonStreamingResponse(
        _ data: Data,
        modelID: String,
        expectsStructuredJSON: Bool
    ) throws -> Transcript.Entry {
        let decoded: AnthropicMessagesPayload
        do {
            decoded = try JSONDecoder().decode(AnthropicMessagesPayload.self, from: data)
        } catch {
            throw ReadingAgentError.providerUnavailable("anthropic-response-decode")
        }

        var calls: [Transcript.ToolCall] = []
        var textChunks: [String] = []
        for block in decoded.content {
            switch block.type {
            case "tool_use":
                guard let name = block.name, !name.isEmpty else { continue }
                let inputValue = block.input ?? .object([:])
                let argumentsJSON = try inputValue.encodedJSONString()
                calls.append(Transcript.ToolCall(
                    id: nonEmptyID(block.id),
                    toolName: name,
                    arguments: try GeneratedContent(json: argumentsJSON)
                ))
            case "text":
                if let text = block.text, !text.isEmpty {
                    textChunks.append(text)
                }
            default:
                break
            }
        }

        if !calls.isEmpty {
            return .toolCalls(Transcript.ToolCalls(calls))
        }

        let combinedText = textChunks.joined()
        if expectsStructuredJSON {
            let cleaned = NativeToolLoop.stripMarkdownFences(combinedText)
            if let structured = try? GeneratedContent(json: cleaned) {
                return .response(Transcript.Response(
                    segments: [.structure(Transcript.StructuredSegment(
                        source: modelID,
                        content: structured
                    ))]
                ))
            }
        }
        return .response(Transcript.Response(
            segments: [.text(Transcript.TextSegment(content: combinedText))]
        ))
    }
}

private struct OpenAIResponsesPayload: Decodable {
    let status: String?
    let error: AgentJSONValue?
    let output: [OpenAIOutputItem]?
    let outputText: String?

    enum CodingKeys: String, CodingKey {
        case status
        case error
        case output
        case outputText = "output_text"
    }
}

private struct OpenAIOutputItem: Decodable {
    let type: String
    let id: String?
    let callID: String?
    let name: String?
    let arguments: String?
    let content: [OpenAIOutputContent]?

    enum CodingKeys: String, CodingKey {
        case type
        case id
        case callID = "call_id"
        case name
        case arguments
        case content
    }
}

private struct OpenAIOutputContent: Decodable {
    let type: String?
    let text: String?
}

private struct OpenAIStreamEvent: Decodable {
    let type: String?
    let delta: String?
    let arguments: String?
    let itemID: String?
    let outputIndex: Int?
    let item: OpenAIOutputItem?

    enum CodingKeys: String, CodingKey {
        case type
        case delta
        case arguments
        case itemID = "item_id"
        case outputIndex = "output_index"
        case item
    }
}

private struct AnthropicMessagesPayload: Decodable {
    let content: [AnthropicContentBlock]
}

private struct AnthropicContentBlock: Decodable {
    let type: String
    let id: String?
    let name: String?
    let text: String?
    let input: AgentJSONValue?
}

private struct AnthropicStreamEvent: Decodable {
    let type: String?
    let index: Int?
    let contentBlock: AnthropicContentBlock?
    let delta: AnthropicStreamDelta?

    enum CodingKeys: String, CodingKey {
        case type
        case index
        case contentBlock = "content_block"
        case delta
    }
}

private struct AnthropicStreamDelta: Decodable {
    let type: String?
    let text: String?
    let partialJSON: String?

    enum CodingKeys: String, CodingKey {
        case type
        case text
        case partialJSON = "partial_json"
    }
}
