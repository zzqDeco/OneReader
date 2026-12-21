import Foundation

struct ManagedRemovalPlan: Sendable, Equatable {
    let sourceID: String
    let exclusiveManagedRelativePaths: [String]
    let snapshotIDs: [String]
}

struct AnnotationRevisionMigration: Sendable, Equatable {
    let annotationID: String
    let state: AnnotationAnchorState
}

struct SourcePositionRevisionMigration: Sendable, Equatable {
    let spaceID: String
    let sourceID: String
    let resolvedLocator: Locator?
}

struct SourceRevisionMigrationBatch: Sendable, Equatable {
    let annotations: [AnnotationRevisionMigration]
    let positions: [SourcePositionRevisionMigration]

    static let empty = SourceRevisionMigrationBatch(annotations: [], positions: [])
}

#if DEBUG
protocol SourceRevisionCommitInterlock: Sendable {
    func beforeSnapshotCommit(sourceID: String) async
}
#endif

struct SourceRevisionCoordinator: Sendable {
    let database: LibraryDatabase
    let agentRuntime: ReadingAgentRuntime
#if DEBUG
    let commitInterlock: (any SourceRevisionCommitInterlock)?

    init(
        database: LibraryDatabase,
        agentRuntime: ReadingAgentRuntime,
        commitInterlock: (any SourceRevisionCommitInterlock)? = nil
    ) {
        self.database = database
        self.agentRuntime = agentRuntime
        self.commitInterlock = commitInterlock
    }
#else
    init(
        database: LibraryDatabase,
        agentRuntime: ReadingAgentRuntime
    ) {
        self.database = database
        self.agentRuntime = agentRuntime
    }
#endif

    func refresh(to snapshot: SourceSnapshot) async throws {
        // Install per-Space barriers before cancellation. Existing Session
        // references and new Runtime lookups cannot start a Run in the gap
        // between cancellation and the atomic Snapshot transaction.
        let lease = try await agentRuntime.beginSourceRevisionRefresh(
            sourceID: snapshot.sourceID
        )
        do {
#if DEBUG
            await commitInterlock?.beforeSnapshotCommit(sourceID: snapshot.sourceID)
#endif
            let generations = try database.commitSnapshotRefreshAndInvalidateRuns(snapshot)
            await agentRuntime.completeSourceRevisionRefresh(
                lease: lease,
                generations: generations
            )
        } catch {
            await agentRuntime.abortSourceRevisionRefresh(lease: lease)
            throw error
        }
    }
}
