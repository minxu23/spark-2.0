#if os(macOS)
import Foundation

/// Where the share extension of the Mac leaves things for Spark. It runs in a sandbox and Spark does not,
/// and without a developer account they have no app group, so both name this folder of the home directory.
public enum ShareFolder {
    public struct Missing: Error {
        public init() {}
    }

    /// The kinds of files that the library can keep.
    public static func keeps(_ name: String) -> Bool {
        ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "bmp", "pdf", "mp4", "m4v", "mov", "webm"].contains(URL(filePath: name).pathExtension.lowercased())
    }

    /// Each copy of the app, such as the Beta, has a folder of its own.
    public static func inbox(app: String? = nil) -> InboxFolder? {
        var id = app ?? Bundle.main.bundleIdentifier ?? ""
        if id.hasSuffix(".share") { id.removeLast(6) }
        // In a sandbox the home of the system is the container. The account knows the real one.
        guard !id.isEmpty, let account = getpwuid(getuid()), let home = String(validatingCString: account.pointee.pw_dir) else { return nil }
        return InboxFolder(URL(filePath: home).appending(path: "Library/Application Support/Spark2/Share/\(id)/Inbox"))
    }
}
#endif
