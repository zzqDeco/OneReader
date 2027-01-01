#if os(iOS) && DEBUG
import Foundation
import XCTest
@testable import OneReader

@MainActor
final class LiveCloudKitCrossDeviceTests: XCTestCase {
    func testLiveCloudKitCrossDevicePullMutateAndPush() async throws {
        let runID = ProcessInfo.processInfo.environment["ONEREADER_LIVE_CLOUDKIT_RUN_ID"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try XCTSkipUnless(
            !runID.isEmpty,
            "Set ONEREADER_LIVE_CLOUDKIT_RUN_ID via scripts/verify-live-cloudkit-sync.sh to run live Mac <-> iPhone CloudKit sync verification."
        )

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OneReader-iOS-LiveCloudKit-\(runID)", isDirectory: true)
        try await LiveCloudKitAcceptanceHarness.pullMutateAndPushOnDevice(
            runID: runID,
            libraryRootURL: root
        )
    }
}
#endif
