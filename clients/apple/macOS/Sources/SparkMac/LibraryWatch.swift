import CoreServices
import Foundation

/// Tells when another program writes into the library while Spark is open. The system reports the changed files, so
/// nothing is looked through while nothing happens.
final class LibraryWatch {
    private final class Sink: Sendable {
        let prefix: String
        let changed: @Sendable () -> Void
        init(prefix: String, changed: @escaping @Sendable () -> Void) { (self.prefix, self.changed) = (prefix, changed) }
    }
    private let stream: FSEventStreamRef

    /// An article, a picture or an attachment. Hidden files and task logs, which Spark 1.0 writes all the time, do not count.
    static func matters(_ relative: String) -> Bool {
        let names = relative.split(separator: "/")
        guard let last = names.last, !names.contains(where: { $0.hasPrefix(".") }) else { return false }
        let kind = (String(last) as NSString).pathExtension.lowercased()
        return ["md", "markdown"].contains(kind) || LibraryAsset.types[kind] != nil
    }

    /// Changes that follow each other within `latency` seconds are told once. `ignoringSelf` leaves out what Spark
    /// wrote: it has read that already.
    init?(_ folder: URL, latency: TimeInterval = 5, ignoringSelf: Bool = true, changed: @escaping @Sendable () -> Void) {
        // The system reports real paths.
        guard let real = realpath(folder.path, nil) else { return nil }
        let path = String(cString: real)
        free(real)
        let sink = Sink(prefix: path + "/", changed: changed)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(sink).toOpaque(), retain: nil,
            release: { info in if let info { Unmanaged<Sink>.fromOpaque(info).release() } }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let sink = Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue()
            let changed = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            if changed.contains(where: { $0.hasPrefix(sink.prefix) && LibraryWatch.matters(String($0.dropFirst(sink.prefix.count))) }) {
                sink.changed()
            }
        }
        var flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        if ignoringSelf { flags |= kFSEventStreamCreateFlagIgnoreSelf }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags)) else {
            Unmanaged<Sink>.fromOpaque(context.info!).release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
