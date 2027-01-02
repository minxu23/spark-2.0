import Foundation

/// Pictures that the person took out of articles, known by their contents, and by their address where the text named one on the web.
/// A new article comes without them.
/// The list lies in the library. A phone keeps beside its own the one of its Mac, which it takes anew each time.
public enum RemovedPictures {
    static let own = ".removed-pictures.json", mac = ".removed-pictures-mac.json"
    /// The newest ones, so that the list stays small enough to travel.
    static let most = 2000
    private static let lock = NSLock()

    /// What the person took out here, the newest last.
    public static func own(in folder: URL) -> [String] { read(folder.appending(path: own)) }

    /// Everything that a new article comes without.
    public static func known(in folder: URL) -> Set<String> { Set(own(in: folder) + read(folder.appending(path: mac))) }

    /// Returns those that were not known before, which are the ones that taking back forgets again.
    @discardableResult public static func add(_ digests: [String], in folder: URL) -> [String] {
        lock.withLock {
            var all = own(in: folder)
            let new = digests.filter { !all.contains($0) }
            guard !new.isEmpty else { return [] }
            all += new
            write(all.suffix(most), to: folder.appending(path: own))
            return new
        }
    }

    /// The text without the pictures on the web that are not to come in: those of advertising networks,
    /// and those whose address the person took out before. Nothing is fetched for this.
    public static func unwelcome(_ text: String, in folder: URL) -> String {
        let all = PictureRemoval.references(in: text)
        guard !all.isEmpty else { return text }
        let known = known(in: folder), networks = AdPictures.places(in: text, of: nil) { _ in nil }
        let places = all.enumerated().filter { networks.contains($0.element.target) || known.contains(PictureRemoval.plain($0.element.target)) }.map(\.offset)
        return places.isEmpty ? text : PictureRemoval.removing(at: Set(places), from: text)
    }

    public static func remove(_ digests: [String], in folder: URL) {
        guard !digests.isEmpty else { return }
        lock.withLock { write(own(in: folder).filter { !digests.contains($0) }[...], to: folder.appending(path: own)) }
    }

    static func keepMac(_ digests: [String], in folder: URL) {
        guard digests != read(folder.appending(path: mac)) else { return }
        lock.withLock { write(digests[...], to: folder.appending(path: mac)) }
    }

    private static func read(_ file: URL) -> [String] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    /// A list that cannot be written costs only that a picture comes once more.
    private static func write(_ digests: ArraySlice<String>, to file: URL) {
        try? JSONEncoder().encode(Array(digests)).write(to: file, options: .atomic)
    }
}
