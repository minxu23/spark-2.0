import SwiftUI

struct ManagementSubscriptions: View {
    let workspace: Workspace
    let route: ManagementRoute
    let backTitle: String
    let navigate: (ManagementRoute) -> Void
    let back: () -> Void

    var body: some View {
        PublicSubscriptionViews(workspace: workspace, management: self)
    }
}
