import Foundation

/// Zero-leak Apple Handoff payload. Strictly forbids tokens, URLs, titles, bodies, or drafts.
public struct SparkHandoffPayload: Hashable, Codable, Sendable {
    public static let activityType = "com.minxu.spark.continue.v1"
    private static let allowedKeys: Set<String> = ["version", "workspace", "ref"]

    public let version: Int
    public let workspace: String
    public let ref: String

    public init?(workspace: String, ref: String, version: Int = 1) {
        guard version == 1,
              !workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !ref.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        self.version = version
        self.workspace = workspace
        self.ref = ref
    }

    public func toUserInfo() -> [AnyHashable: Any] {
        [
            "version": version,
            "workspace": workspace,
            "ref": ref
        ]
    }

    public init?(userInfo: [AnyHashable: Any]) {
        guard userInfo.count == Self.allowedKeys.count else { return nil }
        for key in userInfo.keys {
            guard let name = key as? String, Self.allowedKeys.contains(name) else {
                return nil
            }
        }
        guard let version = userInfo["version"] as? Int,
              let workspace = userInfo["workspace"] as? String,
              let ref = userInfo["ref"] as? String
        else {
            return nil
        }
        self.init(workspace: workspace, ref: ref, version: version)
    }
}

/// Layout-independent reading state preserved across iPhone, iPad, Mac, and iPhone Duo fold transitions.
public struct NavigationRestoreState: Hashable, Codable, Sendable {
    public var space: SpaceIdentity?
    public var material: MaterialKey?
    public var section: ReadingSection
    public var paragraph: Int
    public var anchor: TextAnchor?
    public var hasUnsavedDraft: Bool

    public init(
        space: SpaceIdentity? = nil,
        material: MaterialKey? = nil,
        section: ReadingSection = .body,
        paragraph: Int = 0,
        anchor: TextAnchor? = nil,
        hasUnsavedDraft: Bool = false
    ) {
        self.space = space
        self.material = material
        self.section = section
        self.paragraph = max(0, paragraph)
        self.anchor = anchor
        self.hasUnsavedDraft = hasUnsavedDraft
    }
}
