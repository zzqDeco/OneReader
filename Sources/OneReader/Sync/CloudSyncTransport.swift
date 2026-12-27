import CloudKit
import Foundation
#if os(macOS)
import Security
#endif

protocol CloudSyncTransport: Sendable {
    func checkAvailability() async -> SyncAvailability
    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws
    func stop() async
    func notifyPendingLocalChanges() async
    func syncNow() async throws
    func resetState() async throws
}

/// Inert production-safe transport used for isolated test/preview Libraries that must
/// never touch real iCloud containers unless a test injects a custom transport factory.
struct DisabledCloudSyncTransport: CloudSyncTransport {
    let availability: SyncAvailability

    func checkAvailability() async -> SyncAvailability {
        availability
    }

    func start(
        onRemoteBatch: @escaping @Sendable (SyncRemoteBatch) async throws -> SyncApplyResult,
        onStatusEvent: @escaping @Sendable (SyncPhase, Date?, String?) async -> Void
    ) async throws {
        throw SyncError.missingEntitlement(availability.summary)
    }

    func stop() async {}
    func notifyPendingLocalChanges() async {}

    func syncNow() async throws {
        throw SyncError.missingEntitlement(availability.summary)
    }

    func resetState() async throws {}
}

enum CloudKitEntitlementChecker {
    /// Safely verifies whether the running signed binary carries CloudKit entitlements
    /// for `containerID` BEFORE ever instantiating `CKContainer` (which throws an
    /// uncatchable ObjC exception when entitlements are missing).
    static func checkEntitlement(containerID: String) -> SyncAvailability {
#if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else {
            return .missingEntitlement(
                reason: "当前 macOS 构建未包含 iCloud CloudKit 签名能力；需使用付费 Apple 开发者账号启用 CloudKit 签名后开启同步。"
            )
        }
        let services = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-services" as CFString,
            nil
        ) as? [String] ?? []
        let containers = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-container-identifiers" as CFString,
            nil
        ) as? [String] ?? []
        let appIdentifier = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.application-identifier" as CFString,
            nil
        ) as? String ?? ""
        let hasCloudKit = services.contains("CloudKit") || services.contains("CloudKit-Anonymous")
        let hasContainer = containers.contains(containerID)
        let hasAppIdentifier = !appIdentifier.isEmpty
        if hasCloudKit && hasContainer && hasAppIdentifier {
            return .available(containerID: containerID)
        }
        return .missingEntitlement(
            reason: "当前为 ad-hoc / 未配置 CloudKit 容器的 macOS 构建；需使用付费 Apple 开发者账号并开启容器 \(containerID) 后启用原生 iCloud 同步。"
        )
#else
        let infoEnabled = parsePlistBooleanFlag(
            Bundle.main.object(forInfoDictionaryKey: "OneReaderCloudKitEnabled")
        )
        return evaluateIOSAvailability(
            infoEnabled: infoEnabled,
            embeddedProfile: loadEmbeddedProvisioningProfile(),
            containerID: containerID
        )
#endif
    }

    enum EmbeddedProvisioningProfile: Equatable, Sendable {
        /// No `embedded.mobileprovision` in bundle (standard for App Store downloads per
        /// Apple TN3125, where App Store Connect validates and re-signs entitlements).
        case absent
        /// An `embedded.mobileprovision` file exists in the bundle but could not be read.
        case unreadable
        /// Decoded contents of `embedded.mobileprovision` (Development / Personal Team / Ad-Hoc / TestFlight).
        case present(String)
    }

    static func evaluateIOSAvailability(
        infoEnabled: Bool,
        embeddedProfile: EmbeddedProvisioningProfile,
        containerID: String
    ) -> SyncAvailability {
        let missing = SyncAvailability.missingEntitlement(
            reason: "当前 iOS 构建未包含付费 Apple 开发者团队的 iCloud CloudKit 授权；使用付费团队签名并启用容器 \(containerID) 后即可开启同步。"
        )
        guard infoEnabled else {
            return missing
        }
        switch embeddedProfile {
        case .absent:
            // Per Apple TN3125, App Store downloads strip `embedded.mobileprovision` and
            // rely on Apple's ingestion signing against the build's CloudKit entitlements.
            return .available(containerID: containerID)
        case .unreadable:
            return missing
        case .present(let content):
            let authorized = Self.provisioningProfileAuthorizesCloudKit(
                content,
                containerID: containerID
            )
            return authorized ? .available(containerID: containerID) : missing
        }
    }

    private static func provisioningProfileAuthorizesCloudKit(
        _ content: String,
        containerID: String
    ) -> Bool {
        guard let startRange = content.range(of: "<plist"),
              let endRange = content.range(of: "</plist>", range: startRange.lowerBound..<content.endIndex) else {
            return false
        }
        let plistXML = String(content[startRange.lowerBound..<endRange.upperBound])
        guard let data = plistXML.data(using: .utf8),
              let raw = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any] else {
            return false
        }
        let entitlements = (raw["Entitlements"] as? [String: Any]) ?? raw
        let services = stringList(entitlements["com.apple.developer.icloud-services"])
        let hasCloudKit = services.contains { service in
            let lowered = service.lowercased()
            return lowered == "cloudkit" || lowered == "cloudkit-anonymous" || lowered == "*"
        }
        guard hasCloudKit else { return false }
        let containers = stringList(entitlements["com.apple.developer.icloud-container-identifiers"])
        return containers.contains(containerID) || containers.contains("iCloud.*") || containers.contains("*")
    }

    private static func stringList(_ rawValue: Any?) -> [String] {
        if let array = rawValue as? [String] {
            return array
        }
        if let single = rawValue as? String {
            return [single]
        }
        return []
    }

    /// Parses boolean feature flags stored in `Info.plist` either as native `<true/>`/`<false/>`
    /// booleans or Xcode build-setting string expansions (`"YES"` / `"NO"` / `"true"` / `"1"`).
    static func parsePlistBooleanFlag(_ rawValue: Any?) -> Bool {
        if let boolValue = rawValue as? Bool {
            return boolValue
        }
        if let numberValue = rawValue as? NSNumber {
            return numberValue.boolValue
        }
        if let stringValue = rawValue as? String {
            switch stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "yes", "true", "1":
                return true
            default:
                return false
            }
        }
        return false
    }

#if os(iOS)
    private static func loadEmbeddedProvisioningProfile() -> EmbeddedProvisioningProfile {
#if targetEnvironment(simulator)
        return .unreadable
#else
        guard let profileURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else {
            return .absent
        }
        guard let rawData = try? Data(contentsOf: profileURL),
              let content = String(data: rawData, encoding: .isoLatin1) else {
            return .unreadable
        }
        return .present(content)
#endif
    }
#endif
}
