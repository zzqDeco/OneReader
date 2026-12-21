import Foundation

private struct ProviderProbeArguments: Codable, Sendable {
    let nonce: String

    static let parametersSchema: AgentJSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "nonce": .object([
                "type": .string("string"),
                "description": .string("The exact nonce supplied by the host"),
            ]),
        ]),
        "required": .array([.string("nonce")]),
        "additionalProperties": .bool(false),
    ])
}

private actor ProviderProbeState {
    private var observedNonce: String?
    private var callCount = 0

    func observe(_ nonce: String) throws {
        callCount += 1
        guard callCount == 1 else {
            throw ReadingAgentError.providerUnavailable("probe-tool-call-budget")
        }
        observedNonce = nonce
    }

    func exactlyOnce(with nonce: String) -> Bool {
        callCount == 1 && observedNonce == nonce
    }
}

private struct ProviderCapabilityProbeTool: AgentTool {
    let state: ProviderProbeState
    let name = "providerCapabilityProbe"
    let description = "Connection-test-only tool. Echo the exact nonce once."
    let parametersSchema = ProviderProbeArguments.parametersSchema

    func call(argumentsJSON: String) async throws -> String {
        let data = Data(argumentsJSON.utf8)
        let arguments = try JSONDecoder().decode(ProviderProbeArguments.self, from: data)
        try await state.observe(arguments.nonce)
        return "provider-probe-ok:\(arguments.nonce)"
    }
}

private actor ProviderProbeCallBudget {
    private var structuredResponses = 0
    private var streamingResponses = 0

    func consumeStructuredResponse() throws {
        structuredResponses += 1
        guard structuredResponses <= 2 else {
            throw ReadingAgentError.providerUnavailable("probe-model-call-budget")
        }
    }

    func consumeStreamingResponse() throws {
        streamingResponses += 1
        guard streamingResponses <= 1,
              structuredResponses <= 2,
              structuredResponses + streamingResponses <= 3 else {
            throw ReadingAgentError.providerUnavailable("probe-model-call-budget")
        }
    }
}

private final class BoundedProviderProbeLanguageModel: LanguageModel,
    @unchecked Sendable
{
    let base: any LanguageModel
    let budget: ProviderProbeCallBudget

    var isAvailable: Bool { base.isAvailable }

    init(
        base: any LanguageModel,
        budget: ProviderProbeCallBudget
    ) {
        self.base = base
        self.budget = budget
    }

    func supports(locale: Locale) -> Bool {
        base.supports(locale: locale)
    }

    func generate(
        transcript: Transcript,
        options: GenerationOptions?
    ) async throws -> Transcript.Entry {
        try await budget.consumeStructuredResponse()
        return try await base.generate(transcript: transcript, options: options)
    }

    func stream(
        transcript: Transcript,
        options: GenerationOptions?
    ) -> AsyncThrowingStream<Transcript.Entry, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.budget.consumeStreamingResponse()
                    for try await entry in self.base.stream(
                        transcript: transcript,
                        options: options
                    ) {
                        try Task.checkCancellation()
                        continuation.yield(entry)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
}

private struct ProviderProbeEnvelope: Codable, Sendable {
    let nonce: String
    let status: String

    static let responseSchema = NamedJSONSchema(
        name: "ProviderProbeEnvelope",
        schema: .object([
            "type": .string("object"),
            "properties": .object([
                "nonce": .object([
                    "type": .string("string"),
                    "description": .string("The exact host nonce"),
                ]),
                "status": .object([
                    "type": .string("string"),
                    "description": .string("The literal value ok"),
                ]),
            ]),
            "required": .array([.string("nonce"), .string("status")]),
            "additionalProperties": .bool(false),
        ]),
        strict: true
    )
}

struct ProviderConnectionTester: Sendable {
    let database: LibraryDatabase
    let factory: any ProviderLanguageModelFactory
    let limits: AgentRuntimeLimits

    init(
        database: LibraryDatabase,
        factory: any ProviderLanguageModelFactory = DefaultProviderLanguageModelFactory(),
        limits: AgentRuntimeLimits = .standard
    ) {
        self.database = database
        self.factory = factory
        self.limits = limits
    }

    static func matchesStreamProbeAck(_ content: String?) -> Bool {
        guard let content else { return false }
        var normalized = content.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = normalized.last, last == "." || last == "!" {
            normalized.removeLast()
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "ok"
    }

    static func shouldPersistResult(
        draft: ProviderProfile,
        saved: ProviderProfile?,
        hasUnsavedSecret: Bool
    ) -> Bool {
        guard !hasUnsavedSecret,
              let saved,
              let savedRevision = try? ProviderPolicy.revisionIdentity(saved),
              let draftRevision = try? ProviderPolicy.revisionIdentity(draft) else {
            return false
        }
        return savedRevision == draftRevision
    }

    func test(
        profile: ProviderProfile,
        secret: String?,
        persistResult: Bool = true
    ) async -> ProviderConnectionTest {
        let started = ContinuousClock.now
        let testedAt = Date.now
        var capabilities = Set<ProviderCapability>()
        var category = "ok"
        var succeeded = false
        let providerRevisionIdentity = (try? (persistResult
            ? ProviderPolicy.revisionIdentity(profile)
            : ProviderPolicy.probeRevisionIdentity(profile, secret: secret)))
            ?? "invalid-provider-revision"
        var transportLease: ProviderEndpointTransportLease?
        do {
            try ProviderPolicy.validateProbe(profile, secret: secret)
            let deadline = started.advanced(by: .seconds(profile.timeoutSeconds))
            let instance = try factory.makeModel(
                profile: profile,
                secret: secret,
                maximumResponseBytes: limits.maxTransportResponseBytes,
                maximumCumulativeResponseBytes: limits.maxTransportResponseBytes
            )
            transportLease = instance.transportLease
            guard instance.model.isAvailable else {
                throw ReadingAgentError.providerUnavailable("model-unavailable")
            }
            let model = BoundedProviderProbeLanguageModel(
                base: instance.model,
                budget: ProviderProbeCallBudget()
            )
            let nonce = UUID().uuidString.lowercased()
            let state = ProviderProbeState()
            let tool = ProviderCapabilityProbeTool(state: state)
            let probeTranscript = Transcript(entries: [
                .instructions(Transcript.Instructions(
                    segments: [.text(Transcript.TextSegment(
                        content: "This is a connection and tool-capability test. Call providerCapabilityProbe exactly once with the supplied nonce, then return the requested structured response. Do not include secrets."
                    ))],
                    toolDefinitions: [Transcript.ToolDefinition(tool: tool)]
                )),
            ])
            let envelope = try await withTimeout(
                seconds: try remainingSeconds(until: deadline)
            ) {
                try await NativeToolLoop.runStructured(
                    model: model,
                    tools: [tool],
                    initialTranscript: probeTranscript,
                    prompt: "Call providerCapabilityProbe with nonce \(nonce). Then return nonce \(nonce) and status ok.",
                    responseSchema: ProviderProbeEnvelope.responseSchema,
                    outputType: ProviderProbeEnvelope.self,
                    options: GenerationOptions(maximumResponseTokens: 256),
                    maxIterations: 3
                )
            }
            guard envelope.nonce == nonce, envelope.status.lowercased() == "ok" else {
                throw ReadingAgentError.providerUnavailable("structured-probe-mismatch")
            }
            capabilities.formUnion([.connection, .structuredGeneration])
            guard await state.exactlyOnce(with: nonce) else {
                throw ReadingAgentError.providerUnavailable("tool-probe-mismatch")
            }
            capabilities.insert(.toolCalling)

            let finalStreamContent = try await withTimeout(
                seconds: try remainingSeconds(until: deadline)
            ) {
                try await NativeToolLoop.streamText(
                    model: model,
                    instructions: "Return only the word ok. Do not include reasoning.",
                    prompt: "ok",
                    options: GenerationOptions(maximumResponseTokens: 32),
                    maximumAccumulatedBytes: 4_096
                )
            }
            guard Self.matchesStreamProbeAck(finalStreamContent) else {
                throw ReadingAgentError.providerUnavailable("stream-probe-mismatch")
            }
            capabilities.insert(.streaming)
            succeeded = true
        } catch {
            if transportLease?.responseLimitViolation() != nil {
                category = "response-budget"
            } else {
                category = AgentRedactor.category(for: error)
            }
        }

        let elapsed = started.duration(to: .now)
        let components = elapsed.components
        let milliseconds = max(
            0,
            Int(components.seconds * 1_000)
                + Int(components.attoseconds / 1_000_000_000_000_000)
        )
        let result = ProviderConnectionTest(
            profileID: profile.id,
            providerRevisionIdentity: providerRevisionIdentity,
            succeeded: succeeded,
            capabilities: capabilities,
            durationMilliseconds: milliseconds,
            category: category,
            testedAt: testedAt
        )
        guard persistResult else { return result }
        do {
            guard try database.recordProviderConnectionTest(result) else {
                return ProviderConnectionTest(
                    profileID: profile.id,
                    providerRevisionIdentity: providerRevisionIdentity,
                    succeeded: false,
                    capabilities: [],
                    durationMilliseconds: milliseconds,
                    category: "stale-provider-revision",
                    testedAt: testedAt
                )
            }
            return result
        } catch {
            return ProviderConnectionTest(
                profileID: profile.id,
                providerRevisionIdentity: providerRevisionIdentity,
                succeeded: false,
                capabilities: [],
                durationMilliseconds: milliseconds,
                category: "persistence-failed",
                testedAt: testedAt
            )
        }
    }

    private func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let pair = AsyncThrowingStream<T, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        let operationTask = Task {
            do {
                pair.continuation.yield(try await operation())
                pair.continuation.finish()
            } catch {
                pair.continuation.finish(throwing: error)
            }
        }
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: .seconds(max(0.001, seconds)))
                pair.continuation.finish(
                    throwing: ReadingAgentError.providerUnavailable("timeout")
                )
            } catch is CancellationError {
                // The provider completed before the deadline.
            } catch {
                pair.continuation.finish(throwing: error)
            }
        }
        defer {
            operationTask.cancel()
            timeoutTask.cancel()
        }
        var iterator = pair.stream.makeAsyncIterator()
        guard let first = try await iterator.next() else {
            try Task.checkCancellation()
            throw ReadingAgentError.providerUnavailable("empty-probe")
        }
        return first
    }

    private func remainingSeconds(
        until deadline: ContinuousClock.Instant
    ) throws -> Double {
        let components = ContinuousClock.now.duration(to: deadline).components
        let seconds = Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
        guard seconds > 0 else {
            throw ReadingAgentError.providerUnavailable("timeout")
        }
        return seconds
    }
}
