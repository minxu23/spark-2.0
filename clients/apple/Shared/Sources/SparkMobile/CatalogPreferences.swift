import Foundation
import SparkCore

extension Connection {
    /// Account-specific UI preferences. Never use an access token or a transient connection ID.
    public var catalogPreferenceKey: String {
        let joined = isLocal ? session?.connection?.identity.file ?? "" : ""
        return "spark.catalog.pins." + SparkTransport.fingerprint(Data((identity.file + "/" + joined).utf8))
    }
}
