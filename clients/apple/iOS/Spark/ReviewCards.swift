import SparkCore
import SparkMobile
import SwiftUI

extension Connection {
    /// The reports of the last days that were not opened yet.
    var freshReports: Int {
        let lately = Int(Date().timeIntervalSince1970) - 7 * 86_400
        return reports.items.count { $0.updated >= lately && merged($0).read != true }
    }
}
