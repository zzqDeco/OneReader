import Foundation

enum AgentJSONValue: Codable, Hashable, Sendable {
    case object([String: AgentJSONValue])
    case array([AgentJSONValue])
    case string(String)
    case int(Int64)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([AgentJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: AgentJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    func encodedJSONString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }
}

struct NamedJSONSchema: Codable, Hashable, Sendable {
    let name: String
    let schema: AgentJSONValue
    let strict: Bool

    init(name: String, schema: AgentJSONValue, strict: Bool = true) {
        self.name = name
        self.schema = schema
        self.strict = strict
    }
}

struct GeneratedContent: Codable, Hashable, Sendable, CustomStringConvertible {
    let jsonString: String

    var text: String { jsonString }
    var description: String { jsonString }

    init(json: String) throws {
        guard let data = json.data(using: .utf8) else {
            throw ReadingAgentError.invalidStructuredOutput("invalid-utf8")
        }
        do {
            _ = try JSONDecoder().decode(AgentJSONValue.self, from: data)
        } catch {
            throw ReadingAgentError.invalidStructuredOutput("invalid-json")
        }
        self.jsonString = json
    }

    func decodeValue() throws -> AgentJSONValue {
        guard let data = jsonString.data(using: .utf8) else {
            throw ReadingAgentError.invalidStructuredOutput("invalid-utf8")
        }
        return try JSONDecoder().decode(AgentJSONValue.self, from: data)
    }
}

struct GenerationOptions: Codable, Hashable, Sendable {
    var temperature: Double?
    var maximumResponseTokens: Int?
    var responseSchema: NamedJSONSchema?

    init(
        temperature: Double? = nil,
        maximumResponseTokens: Int? = nil,
        responseSchema: NamedJSONSchema? = nil
    ) {
        self.temperature = temperature
        self.maximumResponseTokens = maximumResponseTokens
        self.responseSchema = responseSchema
    }
}

protocol AgentTool: Sendable {
    var name: String { get }
    var description: String { get }
    var parametersSchema: AgentJSONValue { get }

    func call(argumentsJSON: String) async throws -> String
}

struct Transcript: Codable, Hashable, Sendable, RandomAccessCollection {
    typealias Index = Int
    typealias Element = Entry

    let entries: [Entry]

    init(entries: [Entry] = []) {
        self.entries = entries
    }

    var startIndex: Int { entries.startIndex }
    var endIndex: Int { entries.endIndex }

    subscript(position: Int) -> Entry {
        entries[position]
    }

    /// Drops any `.toolCalls` entry whose call IDs are not completely satisfied
    /// by immediately following `.toolOutput` entries, along with orphaned
    /// `.toolOutput` entries that have no matching preceding `.toolCalls`.
    func sanitizingUnpairedToolEntries() -> Transcript {
        var result: [Entry] = []
        result.reserveCapacity(entries.count)
        var index = 0
        while index < entries.count {
            switch entries[index] {
            case .instructions, .prompt, .response:
                result.append(entries[index])
                index += 1

            case .toolCalls(let toolCalls):
                let requiredIDs = Set(toolCalls.calls.map(\.id))
                var scan = index + 1
                var outputsByCallID: [String: Entry] = [:]
                var orderedMatched: [Entry] = []
                while scan < entries.count,
                      case .toolOutput(let output) = entries[scan] {
                    if requiredIDs.contains(output.callID),
                       outputsByCallID[output.callID] == nil {
                        outputsByCallID[output.callID] = entries[scan]
                        orderedMatched.append(entries[scan])
                    }
                    scan += 1
                }
                if !requiredIDs.isEmpty, outputsByCallID.count == requiredIDs.count {
                    result.append(entries[index])
                    result.append(contentsOf: orderedMatched)
                }
                index = scan

            case .toolOutput:
                // Orphaned tool output without a preceding toolCalls entry.
                index += 1
            }
        }
        return Transcript(entries: result)
    }

    struct TextSegment: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let content: String

        init(id: String = UUID().uuidString.lowercased(), content: String) {
            self.id = id
            self.content = content
        }
    }

    struct StructuredSegment: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let source: String
        let content: GeneratedContent

        init(
            id: String = UUID().uuidString.lowercased(),
            source: String = "",
            content: GeneratedContent
        ) {
            self.id = id
            self.source = source
            self.content = content
        }
    }

    struct ImageSegment: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let mediaType: String
        let data: Data

        init(
            id: String = UUID().uuidString.lowercased(),
            mediaType: String,
            data: Data
        ) {
            self.id = id
            self.mediaType = mediaType
            self.data = data
        }
    }

    enum Segment: Codable, Hashable, Sendable {
        case text(TextSegment)
        case structure(StructuredSegment)
        case reasoning(TextSegment)
        case image(ImageSegment)

        var renderedText: String {
            switch self {
            case .text(let segment): segment.content
            case .structure(let segment): segment.content.text
            case .reasoning(let segment): segment.content
            case .image(let segment): "[image:\(segment.mediaType)]"
            }
        }
    }

    struct ToolDefinition: Codable, Hashable, Sendable {
        let name: String
        let description: String
        let parameters: AgentJSONValue

        init(name: String, description: String, parameters: AgentJSONValue) {
            self.name = name
            self.description = description
            self.parameters = parameters
        }

        init(tool: any AgentTool) {
            self.name = tool.name
            self.description = tool.description
            self.parameters = tool.parametersSchema
        }
    }

    struct Instructions: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let segments: [Segment]
        let toolDefinitions: [ToolDefinition]

        init(
            id: String = UUID().uuidString.lowercased(),
            segments: [Segment],
            toolDefinitions: [ToolDefinition] = []
        ) {
            self.id = id
            self.segments = segments
            self.toolDefinitions = toolDefinitions
        }
    }

    struct Prompt: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let segments: [Segment]

        init(
            id: String = UUID().uuidString.lowercased(),
            segments: [Segment]
        ) {
            self.id = id
            self.segments = segments
        }
    }

    struct Response: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let assetIDs: [String]
        let segments: [Segment]

        init(
            id: String = UUID().uuidString.lowercased(),
            assetIDs: [String] = [],
            segments: [Segment]
        ) {
            self.id = id
            self.assetIDs = assetIDs
            self.segments = segments
        }
    }

    struct ToolCall: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let toolName: String
        let arguments: GeneratedContent

        init(
            id: String = UUID().uuidString.lowercased(),
            toolName: String,
            arguments: GeneratedContent
        ) {
            self.id = id
            self.toolName = toolName
            self.arguments = arguments
        }
    }

    struct ToolCalls: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let calls: [ToolCall]

        init(
            id: String = UUID().uuidString.lowercased(),
            _ calls: [ToolCall]
        ) {
            self.id = id
            self.calls = calls
        }
    }

    struct ToolOutput: Identifiable, Codable, Hashable, Sendable {
        let id: String
        let callID: String
        let toolName: String
        let segments: [Segment]

        init(
            id: String = UUID().uuidString.lowercased(),
            callID: String = "",
            toolName: String,
            segments: [Segment]
        ) {
            self.id = id
            self.callID = callID.isEmpty ? id : callID
            self.toolName = toolName
            self.segments = segments
        }
    }

    enum Entry: Identifiable, Codable, Hashable, Sendable, CustomStringConvertible {
        case instructions(Instructions)
        case prompt(Prompt)
        case response(Response)
        case toolCalls(ToolCalls)
        case toolOutput(ToolOutput)

        var id: String {
            switch self {
            case .instructions(let value): value.id
            case .prompt(let value): value.id
            case .response(let value): value.id
            case .toolCalls(let value): value.id
            case .toolOutput(let value): value.id
            }
        }

        var description: String {
            switch self {
            case .instructions(let value):
                value.segments.map(\.renderedText).joined(separator: "\n")
            case .prompt(let value):
                value.segments.map(\.renderedText).joined(separator: "\n")
            case .response(let value):
                value.segments.map(\.renderedText).joined()
            case .toolCalls(let value):
                value.calls.map { call in
                    "\(call.toolName)(\(call.arguments.jsonString))"
                }.joined(separator: "\n")
            case .toolOutput(let value):
                value.segments.map(\.renderedText).joined(separator: "\n")
            }
        }
    }
}

protocol LanguageModel: Sendable {
    var isAvailable: Bool { get }
    func supports(locale: Locale) -> Bool
    func generate(
        transcript: Transcript,
        options: GenerationOptions?
    ) async throws -> Transcript.Entry
    func stream(
        transcript: Transcript,
        options: GenerationOptions?
    ) -> AsyncThrowingStream<Transcript.Entry, Error>
}

enum NativeToolLoop {
    static func runStructured<Output: Decodable & Sendable>(
        model: any LanguageModel,
        tools: [any AgentTool],
        initialTranscript: Transcript,
        prompt: String,
        responseSchema: NamedJSONSchema,
        outputType: Output.Type,
        options: GenerationOptions? = nil,
        maxIterations: Int = 64
    ) async throws -> Output {
        var entries = Array(initialTranscript)
        entries.append(.prompt(Transcript.Prompt(
            segments: [.text(Transcript.TextSegment(content: prompt))]
        )))
        let toolsByName = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })
        var effectiveOptions = options ?? GenerationOptions()
        effectiveOptions.responseSchema = responseSchema

        let iterations = max(1, maxIterations)
        for _ in 0..<iterations {
            try Task.checkCancellation()
            let entry = try await model.generate(
                transcript: Transcript(entries: entries),
                options: effectiveOptions
            )
            entries.append(entry)

            switch entry {
            case .toolCalls(let toolCalls):
                guard !toolCalls.calls.isEmpty else {
                    throw ReadingAgentError.invalidStructuredOutput("empty-tool-calls")
                }
                for call in toolCalls.calls {
                    guard toolsByName[call.toolName] != nil else {
                        throw ReadingAgentError.unknownTool(call.toolName)
                    }
                }
                let outputs = try await executeToolCalls(
                    toolCalls.calls,
                    toolsByName: toolsByName
                )
                entries.append(contentsOf: outputs)

            case .response(let response):
                let payload = extractStructuredText(from: response)
                return try decodeStructuredOutput(payload, as: outputType)

            case .instructions, .prompt, .toolOutput:
                throw ReadingAgentError.invalidStructuredOutput("unexpected-model-entry")
            }
        }
        throw ReadingAgentError.modelRoundBudgetExceeded(iterations)
    }

    static func streamText(
        model: any LanguageModel,
        instructions: String,
        prompt: String,
        options: GenerationOptions? = nil,
        maximumAccumulatedBytes: Int? = nil
    ) async throws -> String? {
        let transcript = Transcript(entries: [
            .instructions(Transcript.Instructions(
                segments: [.text(Transcript.TextSegment(content: instructions))],
                toolDefinitions: []
            )),
            .prompt(Transcript.Prompt(
                segments: [.text(Transcript.TextSegment(content: prompt))]
            )),
        ])
        var accumulated = ""
        var receivedAnyEntry = false
        for try await entry in model.stream(transcript: transcript, options: options) {
            try Task.checkCancellation()
            guard case .response(let response) = entry else { continue }
            receivedAnyEntry = true
            let chunk = extractDeltaText(from: response)
            if !chunk.isEmpty {
                accumulated += chunk
            }
            if let maximumAccumulatedBytes, accumulated.utf8.count > maximumAccumulatedBytes {
                throw ReadingAgentError.responseBudgetExceeded(maximumAccumulatedBytes)
            }
        }
        return receivedAnyEntry ? accumulated : nil
    }

    private static func executeToolCalls(
        _ calls: [Transcript.ToolCall],
        toolsByName: [String: any AgentTool]
    ) async throws -> [Transcript.Entry] {
        try await withThrowingTaskGroup(of: (Int, Transcript.Entry).self) { group in
            for (index, call) in calls.enumerated() {
                guard let tool = toolsByName[call.toolName] else {
                    throw ReadingAgentError.unknownTool(call.toolName)
                }
                group.addTask {
                    try Task.checkCancellation()
                    let output = try await tool.call(argumentsJSON: call.arguments.jsonString)
                    return (
                        index,
                        .toolOutput(Transcript.ToolOutput(
                            callID: call.id,
                            toolName: call.toolName,
                            segments: [.text(Transcript.TextSegment(content: output))]
                        ))
                    )
                }
            }
            var ordered: [(Int, Transcript.Entry)] = []
            ordered.reserveCapacity(calls.count)
            for try await item in group {
                ordered.append(item)
            }
            return ordered.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func extractStructuredText(from response: Transcript.Response) -> String {
        for segment in response.segments {
            if case .structure(let structured) = segment {
                return structured.content.text
            }
        }
        return response.segments.compactMap { segment in
            switch segment {
            case .text(let text): text.content
            case .structure(let structured): structured.content.text
            case .reasoning, .image: nil
            }
        }.joined()
    }

    private static func extractDeltaText(from response: Transcript.Response) -> String {
        response.segments.compactMap { segment in
            switch segment {
            case .text(let text): text.content
            case .structure(let structured): structured.content.text
            case .reasoning, .image: nil
            }
        }.joined()
    }

    static func stripMarkdownFences(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        if let newline = trimmed.firstIndex(where: \.isNewline) {
            trimmed = String(trimmed[trimmed.index(after: newline)...])
        } else {
            trimmed = String(trimmed.dropFirst(3))
        }
        if trimmed.hasSuffix("```") {
            trimmed = String(trimmed.dropLast(3))
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeStructuredOutput<Output: Decodable>(
        _ raw: String,
        as type: Output.Type
    ) throws -> Output {
        let cleaned = stripMarkdownFences(raw)
        guard let data = cleaned.data(using: .utf8) else {
            throw ReadingAgentError.invalidStructuredOutput("invalid-utf8")
        }
        do {
            return try JSONDecoder().decode(Output.self, from: data)
        } catch let error as DecodingError {
            throw ReadingAgentError.invalidStructuredOutput(
                NativeAgentModelDriver.decodingReasonCode(for: error)
            )
        } catch {
            throw ReadingAgentError.invalidStructuredOutput("envelope-schema")
        }
    }
}
