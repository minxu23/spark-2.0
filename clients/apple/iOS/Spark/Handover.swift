import SparkCore
import SparkMobile
import SwiftUI

extension View {
    /// Offers what is on the screen to the other Apple devices nearby. Nothing of its content travels, not even the title.
    /// `id` is nil while there is nothing to offer.
    func handsOver(_ id: String?, issue: @escaping @MainActor () async -> SparkHandoffPayload?) -> some View {
        modifier(HandingOver(id: id, issue: issue))
    }
}

private struct HandingOver: ViewModifier {
    let id: String?
    let issue: @MainActor () async -> SparkHandoffPayload?
    @State private var handoff: SparkHandoffPayload?
    @Environment(\.scenePhase) private var phase

    private struct Wish: Equatable {
        let id: String?
        let active: Bool
    }

    func body(content: Content) -> some View {
        content
            .task(id: Wish(id: id, active: phase == .active)) {
                guard id != nil else { return handoff = nil }
                // The last one stays while the phone is locked, because that is when people change devices.
                guard phase == .active else { return }
                while !Task.isCancelled {
                    let new = await issue()
                    guard !Task.isCancelled else { return }
                    handoff = new
                    // A reference lasts five minutes.
                    try? await Task.sleep(for: .seconds(new == nil ? 60 : 240))
                }
            }
            .userActivity(SparkHandoffPayload.activityType, element: handoff) { handoff, activity in
                activity.title = "在 Spark 里接着看"
                activity.userInfo = handoff.toUserInfo()
                activity.requiredUserInfoKeys = ["version", "workspace", "ref"]
                activity.isEligibleForHandoff = true
                activity.isEligibleForSearch = false
                activity.isEligibleForPrediction = false
            }
    }
}
