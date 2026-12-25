import Foundation

/// The encrypted files that a person chose for this device.
public protocol VaultSource: Sendable {
    /// Throws a `Vault.Problem` when there is no vault.
    func names() throws -> [String]
    /// May wait for a download.
    func read(_ name: String, limit: Int) throws -> Data
    /// Ends such a waiting. The reading throws then.
    func cancel()
}

/// The folder that was chosen: the library of Spark 1.0, its `Spark` folder, or the vault itself. It is only read.
public final class PickedVault: VaultSource, @unchecked Sendable {
    private let place: URL
    private let hasAccess: Bool
    /// Used by one reading after the other. Only `cancel` may come from elsewhere.
    private let coordinator = NSFileCoordinator()
    /// Set by `names`, which comes first.
    private var folder: URL

    public init(_ place: URL) {
        (self.place, folder) = (place, place)
        hasAccess = place.startAccessingSecurityScopedResource()
    }

    deinit { if hasAccess { place.stopAccessingSecurityScopedResource() } }

    public func cancel() { coordinator.cancel() }

    public func names() throws -> [String] {
        var hasArticles = false
        for path in ["Spark/" + VaultFormat.folderName, VaultFormat.folderName, ""] {
            let candidate = path.isEmpty ? place : place.appending(path: path, directoryHint: .isDirectory)
            guard let names = try? list(candidate) else { continue }
            if names.contains(VaultFormat.header) {
                folder = candidate
                return names
            }
            if names.contains(where: { VaultFormat.id(of: $0) != nil }) { hasArticles = true }
        }
        throw Vault.Problem(hasArticles ? "里面有加密文章，但缺少隐藏文件 .vault.json，没有它打不开。请把整个「保险箱」文件夹重新传一次。"
                                        : "没有找到保险箱。请选 1.0 资料库里的「保险箱」文件夹，或包含它的资料库文件夹。")
    }

    private func list(_ folder: URL) throws -> [String] {
        // Without this option the system would first download all of a folder in iCloud.
        try coordinated(folder, .immediatelyAvailableMetadataOnly) { place in
            try FileManager.default.contentsOfDirectory(atPath: place.path(percentEncoded: false)).map { name in
                // What iCloud shows for a file that is not here yet.
                name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(".icloud".count)) : name
            }
        }
    }

    public func read(_ name: String, limit: Int) throws -> Data {
        try coordinated(folder.appending(path: name, directoryHint: .notDirectory), .withoutChanges) { file in
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            // A link could lead anywhere.
            guard values.isRegularFile == true else { throw Vault.Problem("「\(name)」不是普通文件，没有放进来。") }
            guard values.fileSize ?? 0 <= limit else { throw Vault.Problem("「\(name)」太大，没有放进来。") }
            return try Data(contentsOf: file)
        }
    }

    private func coordinated<T>(_ url: URL, _ options: NSFileCoordinator.ReadingOptions, _ body: (URL) throws -> T) throws -> T {
        var problem: NSError?, result: Result<T, any Error>?
        coordinator.coordinate(readingItemAt: url, options: options, error: &problem) { place in result = Result { try body(place) } }
        guard let result else { throw problem ?? CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
